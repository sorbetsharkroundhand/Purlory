import AppKit
import Combine
import PurloryDocumentEngine

/// The worker sees bounded values only. It cannot retain the editor, write storage or measure a view.
struct MathGraphSampleInput {
    let program: MathCompiledProgram
    let xSpan: MathAxisSpan
    let ySpan: MathAxisSpan
    let parameters: [String: Double]
    let pixelWidth: Int
    let pixelHeight: Int
    let quality: SamplingQuality
    var options = EngineeringOptions()
    var meshCache: SpatialMeshCache?

    func sample() throws -> MathSampledScene {
        try options.sample(program: program, x: xSpan, y: ySpan, parameters: parameters,
                           width: pixelWidth, height: pixelHeight, quality: quality, cache: meshCache)
    }
}

private actor MathGraphWorker {
    private let meshCache = SpatialMeshCache()
    private var cache = MathExpressionCache(capacity: 32)

    func compile(_ equation: String, recorder: EditorInputTraceRecorder?) async -> MathCompileResult? {
        guard !Task.isCancelled else { return nil }
        let miss = recorder != nil && cache.cachedResult(for: equation) == nil
        let token = miss ? await recorder?.beginPhase(.graphCompile) : nil
        let result = Task.isCancelled ? nil : cache.compileGraph(equation)
        if let token { await recorder?.endPhase(token) }
        return result
    }

    func render(_ input: MathGraphSampleInput, recorder: EditorInputTraceRecorder?,
                sample: MathGraphSession.Sampler) async -> MathSampledScene? {
        guard !Task.isCancelled else { return nil }
        let token = await recorder?.beginPhase(.graphSample)
        var request = input
        request.meshCache = meshCache
        let scene = Task.isCancelled ? nil : try? await sample(request)
        if let token { await recorder?.endPhase(token) }
        return scene
    }
}

/// SwiftUI can retain a removed host until a later render pass. Observe the
/// session without extending its lifetime or forwarding old controls to a new owner.
final class MathGraphObservation: ObservableObject {
    @MainActor fileprivate(set) weak var session: MathGraphSession?
    let objectWillChange: ObservableObjectPublisher

    @MainActor init(_ session: MathGraphSession) {
        self.session = session
        objectWillChange = session.objectWillChange
    }
}

/// One active occurrence per native text view, independent of SwiftUI preview root replacements.
@MainActor
final class MathGraphSession: ObservableObject {
    typealias Sampler = @Sendable (MathGraphSampleInput) async throws -> MathSampledScene

    private struct Owner: Equatable {
        let document: EditorDocumentIdentity?
        let occurrence: UUID
        let range: NSRange
        let revision: UInt64
    }

    let savedPlots = SavedPlotSnapshots()
    let occurrenceID = UUID()
    private(set) lazy var observation = MathGraphObservation(self)
    private(set) weak var editor: BlockTextView?
    private var owner: Owner?
    private var transition: AnyCancellable?
    private var worker = MathGraphWorker()
    private let waitForFrame: @MainActor (Duration) async -> Void
    private let sample: Sampler
    private let underPressure: @MainActor () -> Bool
    private var generation: UInt64 = 0
    private var work: Task<Void, Never>?
    private var cadence: Task<Void, Never>?
    private var pending: SamplingQuality?
    private var foregroundBusy = false
    private var equation = ""
    private var status = MathGraphSource.DirectiveStatus.absent
    private var settings = MathPlotSettings.standard
    private var width = 0
    private var height = 0

    @Published private(set) var program: MathCompiledProgram?
    @Published private(set) var diagnostic: String?
    private(set) var explaining = false
    @Published private(set) var isExpanded = false
    @Published private(set) var scene: MathSampledScene?
    @Published private(set) var values: [String: Double] = [:]
    @Published private(set) var xSpan = MathAxisSpan.standard
    @Published private(set) var ySpan = MathAxisSpan.standard
    private(set) var parameterSettings: [MathParameterSetting] = []
    @Published private(set) var curveStyles: [Int: MathCurveStyle] = [:]
    @Published private(set) var options = EngineeringOptions()
    @Published private(set) var gridEnabled = true
    private(set) var editingSettings = false
    weak var settingsForm: GraphSettingsForm?

    var pinned: Bool {
        if case .supported = status { return true }
        return false
    }

    private var snapshot: MathPlotSettings {
        let parameters = parameterSettings.map {
            MathParameterSetting(name: $0.name, value: values[$0.name] ?? $0.value,
                                 range: $0.range, hasCustomRange: $0.hasCustomRange)
        }
        return .init(xSpan: xSpan, ySpan: ySpan, gridEnabled: gridEnabled, parameters: parameters,
                     curveStyles: curveStyles, options: options)
    }

    var canSave: Bool {
        guard isExpanded, let program, editor?.isEditable == true else { return false }
        guard pinned else { return true }
        guard case .success(let bound) = settings.binding(to: program) else { return false }
        return options != settings.options || xSpan != settings.xSpan || ySpan != settings
            .ySpan || gridEnabled != settings.gridEnabled
            || curveStyles != settings.curveStyles || snapshot.parameters != bound
    }

    func showSettings(_ visible: Bool) {
        guard isExpanded, let owner, current(owner), let editor,
              (editor.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        let keyboardEntry = visible && editor.window?.firstResponder is GraphControl.View
        editor.restoreGraphFocus()
        editingSettings = visible
        editor.layoutGraphPreview()
        if keyboardEntry {
            // The representable must join the window before AppKit can install its field editor.
            editor.mediaState.mathPreviewHost?.layoutSubtreeIfNeeded()
            settingsForm?.focusFirstField()
        }
    }

    func applySettings(_ update: MathPlotSettings) -> Bool {
        guard isExpanded, let owner, current(owner), update.xSpan.isValid, update.ySpan.isValid,
              update.options.valid(x: update.xSpan, y: update.ySpan),
              let program, update.parameters.map(\.name) == program.sharedParameters,
              update.curveStyles.keys.allSatisfy(program.rows.indices.contains),
              update.parameters
              .allSatisfy({ $0.range.isValid && ($0.range.lower ... $0.range.upper).contains($0.value) })
        else { return false }
        if editingSettings { showSettings(false) }
        guard !editingSettings else { return false }
        use(update, parameters: update.parameters)
        editor?.layoutGraphPreview()
        settle()
        return true
    }

    @discardableResult
    func savePlot() -> Bool {
        guard let owner, current(owner), let editor, isExpanded,
              (editor.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if editingSettings, settingsForm?.apply() != true { return false }
        editor.restoreGraphFocus()
        guard current(owner), canSave else { return false }
        return commit(snapshot.encodedDirective(), in: editor)
    }

    func unpin() -> Bool {
        guard let owner, current(owner), let editor, pinned,
              (editor.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        editor.restoreGraphFocus()
        guard current(owner) else { return false }
        return commit(nil, in: editor)
    }

    private func commit(_ directive: String?, in editor: BlockTextView) -> Bool {
        guard editor.commitMathPlot(directive) else { return false }
        if let pending = editor.mediaState.mathPreviewPending {
            editor.cancelMathPreview()
            editor.presentMathPreview(source: pending.source, in: pending.para)
        }
        return true
    }

    init(waitForFrame: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         underPressure: @escaping @MainActor () -> Bool = {
             let process = ProcessInfo.processInfo
             let thermal = process.thermalState
             return process.isLowPowerModeEnabled || thermal == .serious || thermal == .critical
         },
         sample: @escaping Sampler = { try $0.sample() }) {
        self.waitForFrame = waitForFrame
        self.underPressure = underPressure
        self.sample = sample
    }

    deinit {
        work?.cancel()
        cadence?.cancel()
    }

    func selectionMoved(to range: NSRange) {
        if let owner, owner.range != range { cancel() }
    }

    func prepare(_ source: MathGraphSource, in range: NSRange, editor: BlockTextView) {
        guard source.isCompleteDisplay, !editor.hasMarkedText(), !editor.isSourceMode,
              editor.window?.attachedSheet == nil, editor.peerRegistry?.registeredSession?.isTransitioning != true
        else {
            cancel()
            return
        }
        let next = Owner(document: editor.writingDocumentIdentity, occurrence: occurrenceID,
                         range: range, revision: editor.storageEditGeneration)
        let oversized = source.equationSource.utf16.prefix(4097).count > 4096
        if next == owner, status == source.status, !oversized,
           equation.utf16.elementsEqual(source.equationSource.utf16) {
            if work == nil, program == nil, diagnostic == nil { compile() }
            return
        }
        cancel()
        self.editor = editor
        owner = next
        transition = editor.peerRegistry?.registeredSession?.isTransitioningChanges.sink { [weak editor] changing in
            if changing { editor?.cancelGraphPreview() }
        }
        status = source.status
        if !oversized { equation = source.equationSource }
        if let reason = status.diagnostic {
            diagnostic = reason
            return
        }
        guard !oversized else {
            diagnostic = "그래프 수식은 4,096자 이내로 입력하세요"
            return
        }
        if case .supported(let custom) = status { settings = custom }
        compile()
    }

    func cancel() {
        guard owner != nil else { return }
        stopWork()
        transition = nil
        owner = nil
        editor = nil
        observation.session = nil
        observation = MathGraphObservation(self)
        equation = ""
        status = .absent
        settings = .standard
        options = .init()
        gridEnabled = true
        curveStyles = [:]
        editingSettings = false
        settingsForm = nil
        parameterSettings = []
        explaining = false
        xSpan = .standard
        ySpan = .standard
        isExpanded = false
        scene = nil
        program = nil
        diagnostic = nil
        values = [:]
    }

    func documentChanged() {
        cancel()
        worker = MathGraphWorker()
    }

    private func stopWork() {
        generation &+= 1
        work?.cancel()
        work = nil
        cadence?.cancel()
        cadence = nil
        pending = nil
    }

    private func current(_ expected: Owner) -> Bool {
        guard expected == owner, let editor, editor.mediaState.graphSession === self,
              expected.document == editor.writingDocumentIdentity, expected.revision == editor.storageEditGeneration,
              !editor.hasMarkedText(), !editor.isSourceMode, editor.window?.attachedSheet == nil,
              editor.ownsMathFocus, let storage = editor.textStorage, expected.range.length > 0,
              expected.range.upperBound <= storage.length, editor.blockInfo(in: expected.range).block == .math
        else { return false }
        // Check only the live occurrence. Sampling must not materialize the manuscript string.
        let selection = editor.selectedRange()
        return NSLocationInRange(selection.location, expected.range)
            ||
            (selection.length == 0 && selection.location == expected.range.upperBound && selection
                .location == storage.length)
    }

    func foregroundChanged(_ busy: Bool) {
        guard foregroundBusy != busy else { return }
        foregroundBusy = busy
        savedPlots.foregroundChanged(busy)
        guard let owner, current(owner) else { return }
        if busy {
            stopWork()
        } else if isExpanded {
            settle()
        } else if program == nil, diagnostic == nil {
            compile()
        }
    }

    private func compile() {
        guard !foregroundBusy, let owner, current(owner) else { return }
        generation &+= 1
        let request = generation
        let recorder = editor?.inputTraceRecorder
        // Require a longer quiet interval under pressure without disabling Graph for an entire battery session.
        let deferEligibility = underPressure()
        work = Task(priority: deferEligibility ? .background : .utility) { [weak self, worker, equation] in
            if deferEligibility { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled, let result = await worker.compile(equation, recorder: recorder),
                  !Task.isCancelled, let self, generation == request else { return }
            work = nil
            guard current(owner) else { return }
            switch result {
            case .unsupported(let reason):
                let token = Range(reason.range, in: equation).map { String(equation[$0].prefix(24)) } ?? ""
                diagnostic = reason.localizedDescription + (token.isEmpty ? "" : " (\(token))")
            case .compiled(let compiled):
                switch settings.binding(to: compiled) {
                case .failure(let reason):
                    diagnostic = reason.message
                case .success(let bound):
                    if compiled.kind != .cartesian {
                        settings.options.kind = compiled.kind
                    }
                    use(settings, parameters: bound)
                    program = compiled
                    if pinned { toggle() }
                }
            }
            editor?.layoutGraphPreview()
        }
    }

    func open(pixelWidth: Int, pixelHeight: Int) {
        guard !isExpanded, program != nil, let owner, current(owner), pixelWidth > 0, pixelHeight > 0 else { return }
        width = pixelWidth
        height = pixelHeight
        isExpanded = true
        settle()
    }

    func close() {
        guard isExpanded else { return }
        stopWork()
        isExpanded = false
        editingSettings = false
        if pinned { restoreDefaults() }
        scene = nil
    }

    func resize(pixelWidth: Int, pixelHeight: Int) {
        guard isExpanded, pixelWidth > 0, pixelHeight > 0, width != pixelWidth || height != pixelHeight else { return }
        width = pixelWidth
        height = pixelHeight
        settle()
    }

    func setParameter(_ name: String, value: Double, quality: SamplingQuality) {
        guard isExpanded, value.isFinite, let setting = parameterSettings.first(where: { $0.name == name }),
              (setting.range.lower ... setting.range.upper).contains(value) else { return }
        values[name] = value
        enqueue(quality)
    }

    func setViewport(xSpan: MathAxisSpan, ySpan: MathAxisSpan, quality: SamplingQuality) {
        guard isExpanded, xSpan.isValid, ySpan.isValid, options.valid(x: xSpan, y: ySpan) else { return }
        self.xSpan = xSpan
        self.ySpan = ySpan
        enqueue(quality)
    }

    private func restoreDefaults() {
        guard let program, case .success(let bound) = settings.binding(to: program) else { return }
        use(settings, parameters: bound)
    }

    private func use(_ settings: MathPlotSettings, parameters: [MathParameterSetting]) {
        options = settings.options
        parameterSettings = parameters
        gridEnabled = settings.gridEnabled
        curveStyles = settings.curveStyles
        values = Dictionary(uniqueKeysWithValues: parameterSettings.map { ($0.name, $0.value) })
        xSpan = settings.xSpan
        ySpan = settings.ySpan
    }

    func toggle() {
        guard let owner, current(owner), let editor, let host = editor.mediaState.mathPreviewHost,
              host.superview === editor else { return }
        if diagnostic != nil {
            explaining.toggle()
        } else if isExpanded {
            guard (editor.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
            editor.restoreGraphFocus()
            close()
        } else {
            let scale = editor.window?.backingScaleFactor ?? 1
            open(pixelWidth: Int((host.rootView.plotWidth * scale).rounded()),
                 pixelHeight: Int(MathGraphCanvasView.height * scale))
        }
        editor.layoutGraphPreview()
    }

    func fit() {
        if program?.kind == .surface {
            options.yaw = settings.options.yaw
            options.pitch = settings.options.pitch
            options.zoom = settings.options.zoom
        }
        let positive = MathAxisSpan(lower: 0.1, upper: 10)
        setViewport(xSpan: options.logX && settings.xSpan.lower <= 0 ? positive : settings.xSpan,
                    ySpan: options.logY && settings.ySpan.lower <= 0 ? positive : settings.ySpan, quality: .settled)
    }

    /// Fractions are measured in the flipped plot frame, with (0, 0) at upper left.
    func pan(dx: Double, dy: Double, quality: SamplingQuality = .settled) {
        guard dx.isFinite, dy.isFinite else { return }
        if program?.kind == .surface {
            options.yaw = (options.yaw + dx * 360).truncatingRemainder(dividingBy: 360)
            options.pitch = min(85, max(-85, options.pitch + dy * 180))
            enqueue(quality)
            return
        }
        let visible = options.displayed(x: xSpan, y: ySpan, width: width, height: height)
        func shifted(_ span: MathAxisSpan, _ display: MathAxisSpan, by fraction: Double) -> MathAxisSpan {
            let offset = (display.upper - display.lower) * fraction
            return .init(lower: span.lower + offset, upper: span.upper + offset)
        }
        setViewport(xSpan: shifted(xSpan.display(options.logX), visible.0, by: -dx).linear(options.logX),
                    ySpan: shifted(ySpan.display(options.logY), visible.1, by: dy).linear(options.logY),
                    quality: quality)
    }

    func zoom(by factor: Double, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5), quality: SamplingQuality = .settled) {
        guard factor.isFinite, factor > 0 else { return }
        if program?.kind == .surface {
            options.zoom = min(8, max(0.25, options.zoom * factor))
            enqueue(quality)
            return
        }
        let visible = options.displayed(x: xSpan, y: ySpan, width: width, height: height)
        func scaled(_ span: MathAxisSpan, _ display: MathAxisSpan, at fraction: Double) -> MathAxisSpan {
            let width = span.upper - span.lower
            let anchorOffset = (fraction - 0.5) * (display.upper - display.lower)
            let lower = span.lower + (width / 2 + anchorOffset) * (1 - 1 / factor)
            return .init(lower: lower, upper: lower + width / factor)
        }
        setViewport(xSpan: scaled(xSpan.display(options.logX), visible.0, at: anchor.x).linear(options.logX),
                    ySpan: scaled(ySpan.display(options.logY), visible.1, at: 1 - anchor.y).linear(options.logY),
                    quality: quality)
    }

    func reset() {
        guard program != nil else { return }
        restoreDefaults()
        editor?.layoutGraphPreview()
        settle()
    }

    func settle() {
        enqueue(.settled)
    }

    /// Moving input replaces one pending value. Let one bounded moving pass finish so a continuous
    /// drag still gets feedback. Release supersedes that pass and drains one final exact snapshot.
    private func enqueue(_ quality: SamplingQuality) {
        guard isExpanded, !foregroundBusy else { return }
        pending = quality
        if quality == .settled {
            cadence?.cancel()
            cadence = nil
            work?.cancel()
            drain()
        } else if cadence == nil {
            let refreshRate = editor?.window?.screen?.maximumFramesPerSecond ?? 60
            let delay = Duration.seconds(1 / Double(max(60, min(120, refreshRate))))
            cadence = Task { [weak self, waitForFrame] in
                await waitForFrame(delay)
                guard !Task.isCancelled, let self else { return }
                cadence = nil
                drain()
            }
        }
    }

    private func drain() {
        guard work == nil, cadence == nil, let quality = pending, let program,
              let owner, current(owner), !foregroundBusy else { return }
        pending = nil
        generation &+= 1
        let request = generation
        let recorder = editor?.inputTraceRecorder
        let input = MathGraphSampleInput(program: program, xSpan: xSpan, ySpan: ySpan, parameters: values,
                                         pixelWidth: width, pixelHeight: height, quality: quality, options: options)
        work = Task(priority: .utility) { [weak self, worker, sample] in
            let frame = await worker.render(input, recorder: recorder, sample: sample)
            guard let self, generation == request else { return }
            work = nil
            guard current(owner), isExpanded else { return }
            if !Task.isCancelled, let frame { scene = frame }
            drain()
        }
    }
}

extension MathGraphSession {
    static func focusedEditor(in window: NSWindow?) -> BlockTextView? {
        var view = window?.firstResponder as? NSView
        if let field = view as? NSTextView, field.isFieldEditor {
            view = field.delegate as? NSView
        }
        while let candidate = view {
            if let editor = candidate as? BlockTextView { return editor }
            view = candidate.superview
        }
        return nil
    }
}
