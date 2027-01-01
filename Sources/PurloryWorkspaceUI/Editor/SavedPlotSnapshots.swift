import AppKit
import PurloryDocumentEngine

/// A plot owns its height even before a bitmap exists. Its closing line fragment
/// covers the entire plot so TextKit can scroll to and invalidate it even at EOF.
final class SavedPlot {
    let source: MathGraphSource
    let size: NSSize

    init?(source: MathGraphSource, width: CGFloat) {
        guard case .supported = source.status else { return nil }
        self.source = source
        size = Self.size(for: width)
    }

    static func size(for width: CGFloat) -> NSSize {
        let measure = max(1, floor(width - 32))
        return NSSize(width: measure, height: ceil(measure / 2.5))
    }

    var reservedHeight: CGFloat {
        size.height + BlockTextView.mathPreviewGap
    }

    func rect(in row: NSRect) -> NSRect {
        NSRect(x: row.midX - size.width / 2, y: row.maxY - size.height, width: size.width, height: size.height)
    }
}

struct MathRender {
    let range: NSRange
    let image: NSImage
    var plot: SavedPlot?

    func equationRect(in row: NSRect) -> NSRect {
        var size = image.size
        let maxWidth = max(40, row.width - 32)
        if size.width > maxWidth {
            size.height *= maxWidth / size.width
            size.width = maxWidth
        }
        let midY = row.midY - (plot?.reservedHeight ?? 0) / 2
        return NSRect(x: row.midX - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height)
    }
}

struct SavedPlotKey: Hashable {
    let grammar = MathExpressionCompiler.grammarVersion
    let renderer = 1
    let equation: [UInt16]
    let directive: String
    let palette: MathPlotPalette
    let scale: CGFloat
    let width: Int
    let height: Int

    init?(_ plot: SavedPlot, palette: MathPlotPalette, scale: CGFloat) {
        guard case .supported(let settings) = plot.source.status else { return nil }
        equation = Array(plot.source.equationSource.utf16.prefix(4097))
        guard equation.count <= 4096 else { return nil }
        directive = settings.encodedDirective()
        self.palette = palette
        self.scale = scale
        width = Int(min(4096, ceil(plot.size.width * scale)))
        height = max(1, Int((CGFloat(width) / 2.5).rounded()))
    }
}

@MainActor
final class SavedPlotCache {
    enum Snapshot {
        case rendered(CGImage)
        case unavailable

        var bytes: Int {
            if case .rendered(let image) = self { return image.bytesPerRow * image.height }
            return 0
        }
    }

    private var entries: [(SavedPlotKey, Snapshot)] = []
    private(set) var bytes = 0
    private let budget: Int
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    init(budget: Int = 32 * 1024 * 1024) {
        self.budget = budget
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.removeAll() }
        }
        pressure.resume()
    }

    func removeAll() {
        entries.removeAll()
        bytes = 0
    }

    func lookup(_ key: SavedPlotKey) -> Snapshot? {
        guard let index = entries.lastIndex(where: { $0.0 == key }) else { return nil }
        if index != entries.count - 1 { entries.append(entries.remove(at: index)) }
        return entries.last?.1
    }

    func insert(_ image: CGImage?, for key: SavedPlotKey) {
        if let previous = lookup(key) {
            bytes -= previous.bytes
            entries.removeLast()
        }
        let result = image.map(Snapshot.rendered) ?? .unavailable
        let value = result.bytes <= budget ? result : .unavailable
        while entries.count >= 128 || bytes + value.bytes > budget {
            bytes -= entries.removeFirst().1.bytes
        }
        entries.append((key, value))
        bytes += value.bytes
    }
}

@MainActor
final class SavedPlotSnapshots {
    struct Request {
        let key: SavedPlotKey
        let range: NSRange
        let source: MathGraphSource
    }

    private(set) var started = 0
    private(set) var visible: [Request] = []
    private(set) lazy var cache = SavedPlotCache()
    private var refreshQueued = false
    private var foregroundBusy = false
    private weak var editor: BlockTextView?
    private var task: Task<Void, Never>?
    private var active: SavedPlotKey?
    private var queue: [Request] = []
    var isBusy: Bool {
        task != nil || !queue.isEmpty
    }

    deinit { task?.cancel() }

    /// A scene can become visible without an edit or a change to its own scroll view.
    /// Defer viewport queries until TextKit has returned from drawing.
    func requestRefresh(in editor: BlockTextView) {
        guard !refreshQueued, !foregroundBusy, !editor.hasMarkedText(), !editor.isLiveReflowAnimating else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self, weak editor] in
            self?.refreshQueued = false
            editor?.refreshPlotSnapshots()
        }
    }

    func foregroundChanged(_ busy: Bool) {
        foregroundBusy = busy
        if busy { task?.cancel() }
        else if let editor { editor.refreshPlotSnapshots() }
    }

    func cancel() {
        task?.cancel()
        visible = []
        queue = []
    }

    func update(_ requests: [Request], editor: BlockTextView) {
        self.editor = editor
        visible = requests
        if let active, !requests.contains(where: { $0.key == active }) { task?.cancel() }
        var seen = Set<SavedPlotKey>()
        queue = requests.filter { seen.insert($0.key).inserted && cache.lookup($0.key) == nil }
        advance()
    }

    private func advance() {
        guard task == nil, !foregroundBusy, let editor, !editor.hasMarkedText() else { return }
        while !queue.isEmpty {
            let request = queue.removeFirst()
            let key = request.key
            guard cache.lookup(key) == nil else { continue }
            active = key
            let recorder = editor.inputTraceRecorder
            task = Task { [weak self] in
                let process = ProcessInfo.processInfo
                let thermal = process.thermalState
                if process.isLowPowerModeEnabled || thermal == .serious || thermal == .critical {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard !Task.isCancelled, self?.editor?.hasMarkedText() == false else {
                    self?.finish(key, image: nil, cancelled: true)
                    return
                }
                self?.started += 1
                let token = recorder?.beginPhase(.graphSnapshot)
                let worker = Task.detached(priority: .utility) {
                    try? MathPlotRasterizer.render(source: request.source, width: key.width, height: key.height,
                                                   palette: key.palette)
                }
                let image = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                if let token { recorder?.endPhase(token) }
                self?.finish(key, image: image, cancelled: Task.isCancelled)
            }
            return
        }
    }

    private func finish(_ key: SavedPlotKey, image: CGImage?, cancelled: Bool) {
        task = nil
        active = nil
        defer { advance() }
        guard !cancelled, let editor, !editor.hasMarkedText(), !editor.isSourceMode,
              editor.window != nil, editor.plotPalette == key.palette, editor.plotScale == key.scale else { return }
        var accepted = false
        for request in visible where request.key == key {
            guard let render = editor.mathRender(at: request.range.location), render.range == request.range,
                  let plot = render.plot, SavedPlotKey(plot, palette: key.palette, scale: key.scale) == key,
                  let rect = editor.plotDrawnRect(forParagraphAt: request.range.location) else { continue }
            if !accepted { cache.insert(image, for: key) }
            accepted = true
            editor.setNeedsDisplay(rect)
        }
    }
}
