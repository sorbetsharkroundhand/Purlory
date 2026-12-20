import CoreServices
import Foundation
import os
import PurloryFoundation

/// Cancellable, project/generation-scoped macOS `FSEvents` watcher for a Vault v2 directory.
///
/// Responsibilities:
/// - Watches human-readable `.md` folders with debounced change coalescing.
/// - Delegates reconciliation to `VaultV2Store`, suppressing Purlory's own writes and rejecting symlinks.
/// - Emits clean `.autoReload`, non-destructive `.conflict`, create/delete/move, and `.securityViolation` events.
public final class VaultV2ExternalWatcher: @unchecked Sendable {
    public let projectID: WritingProjectID
    public let generation: UInt64
    public let debounceInterval: Duration

    private let store: VaultV2Store
    private let bufferStatesProvider: @Sendable () async -> [WritingDocumentID: VaultV2EditorBufferState]
    private let callbackQueue: DispatchQueue
    private let channel = EventChannel()
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    private struct StreamHandle: @unchecked Sendable {
        let raw: FSEventStreamRef
    }

    private enum Lifecycle: Equatable {
        case idle
        case starting(epoch: UInt64)
        case running(epoch: UInt64)
        case stopped
    }

    private struct State {
        var lifecycle: Lifecycle = .idle
        var epoch: UInt64 = 0
        var stream: StreamHandle?
        var pendingDebounceTask: Task<Void, Never>?
        var activeReconcileTask: Task<Void, Never>?
        var needsFollowUpReconcile = false

        var isRunning: Bool {
            if case .running = lifecycle { return true }
            return false
        }
    }

    package var isActiveForTesting: Bool {
        stateLock.withLock { state in
            state.stream != nil || state.isRunning || {
                if case .starting = state.lifecycle { return true }
                return false
            }()
        }
    }

    public init(
        store: VaultV2Store,
        projectID: WritingProjectID,
        generation: UInt64,
        debounceInterval: Duration = .milliseconds(120),
        bufferStatesProvider: @escaping @Sendable () async -> [WritingDocumentID: VaultV2EditorBufferState] = { [:] }
    ) throws {
        try VaultV2PathSafety.rejectSymlink(store.vaultRoot)
        self.store = store
        self.projectID = projectID
        self.generation = generation
        self.debounceInterval = debounceInterval
        self.bufferStatesProvider = bufferStatesProvider
        callbackQueue = DispatchQueue(
            label: "app.purlory.vault-v2.fsevents.\(projectID.rawValue.uuidString)",
            qos: .utility
        )
    }

    deinit {
        stop()
    }

    /// Async event stream backed by a FIFO channel so short-lived consumers never drop or terminate watcher state.
    public var events: AsyncStream<VaultV2ExternalChangeEvent> {
        channel.makeStream()
    }

    public func start() throws {
        try VaultV2PathSafety.rejectSymlink(store.vaultRoot)

        let startEpoch: UInt64? = stateLock.withLock { state in
            guard case .idle = state.lifecycle else { return nil }
            state.epoch &+= 1
            state.lifecycle = .starting(epoch: state.epoch)
            return state.epoch
        }
        guard let startEpoch else { return }

        let resetIfStillStarting: () -> Void = { [stateLock] in
            stateLock.withLock { state in
                if state.lifecycle == .starting(epoch: startEpoch) {
                    state.lifecycle = .idle
                }
            }
        }

        let box = CallbackBox(watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<CallbackBox>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                guard let pointer else { return }
                Unmanaged<CallbackBox>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )

        let pathsToWatch = [store.vaultRoot.path as CFString] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.fsEventsCallback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            if let info = context.info {
                Unmanaged<CallbackBox>.fromOpaque(info).release()
            }
            resetIfStillStarting()
            throw ProjectStoreError.unsafePath(store.vaultRoot.path)
        }

        // Balance passRetained above (FSEventStreamCreate invokes `retain` on context.info).
        if let info = context.info {
            Unmanaged<CallbackBox>.fromOpaque(info).release()
        }

        FSEventStreamSetDispatchQueue(stream, callbackQueue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            resetIfStillStarting()
            throw ProjectStoreError.unsafePath(store.vaultRoot.path)
        }

        let handle = StreamHandle(raw: stream)
        let shouldTearDown: Bool = stateLock.withLock { state in
            guard state.lifecycle == .starting(epoch: startEpoch) else {
                // stop() intervened before start() completed; tear down immediately to prevent leaks.
                return true
            }
            state.stream = handle
            state.lifecycle = .running(epoch: startEpoch)
            return false
        }

        if shouldTearDown {
            FSEventStreamStop(handle.raw)
            FSEventStreamInvalidate(handle.raw)
            FSEventStreamRelease(handle.raw)
        }
    }

    public func stop() {
        let (handle, pending, task) = stateLock.withLock { state -> (
            StreamHandle?,
            Task<Void, Never>?,
            Task<Void, Never>?
        ) in
            let s = state.stream
            let p = state.pendingDebounceTask
            let t = state.activeReconcileTask
            state.lifecycle = .stopped
            state.stream = nil
            state.pendingDebounceTask = nil
            state.activeReconcileTask = nil
            state.needsFollowUpReconcile = false
            return (s, p, t)
        }

        pending?.cancel()
        task?.cancel()

        if let handle {
            FSEventStreamStop(handle.raw)
            FSEventStreamInvalidate(handle.raw)
            FSEventStreamRelease(handle.raw)
        }

        channel.finish()
    }

    /// Triggers an immediate reconciliation pass (useful for explicit refresh or deterministic checks).
    public func triggerReconcileNow() {
        scheduleDebouncedReconcile(delay: .zero)
    }

    // MARK: - FSEvents Handling

    private final class CallbackBox: @unchecked Sendable {
        weak var watcher: VaultV2ExternalWatcher?
        init(watcher: VaultV2ExternalWatcher) {
            self.watcher = watcher
        }
    }

    private static let fsEventsCallback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
        guard let info, numEvents > 0 else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
        guard let watcher = box.watcher else { return }

        let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
        let count = CFArrayGetCount(cfArray)
        var paths: [String] = []
        paths.reserveCapacity(count)
        for index in 0 ..< count {
            if let valuePtr = CFArrayGetValueAtIndex(cfArray, index) {
                let cfString = Unmanaged<CFString>.fromOpaque(valuePtr).takeUnretainedValue()
                paths.append(cfString as String)
            }
        }
        guard !paths.isEmpty else { return }
        watcher.handleRawPaths(paths)
    }

    private func handleRawPaths(_ paths: [String]) {
        let normalizedRoot = Self.normalizePrivatePrefix(store.vaultRoot.path)
        let rootPrefix = normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/"

        var relevant = false
        for rawPath in paths {
            let normalizedPath = Self.normalizePrivatePrefix(rawPath)
            if normalizedPath == normalizedRoot {
                relevant = true
                break
            }
            guard normalizedPath.hasPrefix(rootPrefix) else { continue }
            let relative = String(normalizedPath.dropFirst(rootPrefix.count))
            if relative.isEmpty {
                relevant = true
                break
            }
            if !VaultV2Layout.isIgnoredPath(relative) {
                relevant = true
                break
            }
        }

        guard relevant else { return }
        scheduleDebouncedReconcile(delay: debounceInterval)
    }

    private static func normalizePrivatePrefix(_ path: String) -> String {
        if path.hasPrefix("/private/var/") || path
            .hasPrefix("/private/tmp/") || path == "/private/var" || path == "/private/tmp" {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    private func scheduleDebouncedReconcile(delay: Duration) {
        let debounceTask = Task(priority: .utility) { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            launchReconcileIfIdle()
        }

        let previous: Task<Void, Never>? = stateLock.withLock { state in
            guard state.isRunning else {
                debounceTask.cancel()
                return nil
            }
            let old = state.pendingDebounceTask
            state.pendingDebounceTask = debounceTask
            return old
        }
        previous?.cancel()
    }

    private func launchReconcileIfIdle() {
        stateLock.withLock { state in
            guard state.isRunning else { return }
            if state.activeReconcileTask != nil {
                state.needsFollowUpReconcile = true
                return
            }
            state.activeReconcileTask = Task(priority: .utility) { [weak self] in
                guard let self else { return }
                await runReconcilePass()
            }
        }
    }

    private func runReconcilePass() async {
        defer {
            let shouldFollowUp = stateLock.withLock { state -> Bool in
                state.activeReconcileTask = nil
                let followUp = state.needsFollowUpReconcile && state.isRunning
                state.needsFollowUpReconcile = false
                return followUp
            }
            if shouldFollowUp {
                launchReconcileIfIdle()
            }
        }

        guard stateLock.withLock({ $0.isRunning }), !Task.isCancelled else { return }

        let buffers = await bufferStatesProvider()
        do {
            let result = try await store.reconcileExternalChanges(
                generation: generation,
                editorBuffers: buffers
            )
            guard stateLock.withLock({ $0.isRunning }), !Task.isCancelled else { return }
            guard result.project.id == projectID else { return }
            for event in result.events {
                channel.enqueue(event)
            }
        } catch ProjectStoreError.unsafePath(let path) {
            guard stateLock.withLock({ $0.isRunning }), !Task.isCancelled else { return }
            channel.enqueue(.securityViolation(path: path, reason: "Unsafe path or symbolic link rejected"))
        } catch {
            // Transient I/O errors during external atomic saves will settle on subsequent FSEvents.
        }
    }
}

// MARK: - Multi-Consumer Safe FIFO Event Channel

private final class EventChannel: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<VaultV2ExternalChangeEvent?, Never>
    }

    private struct State {
        var buffer: [VaultV2ExternalChangeEvent] = []
        var waiters: [Waiter] = []
        var isFinished = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func enqueue(_ event: VaultV2ExternalChangeEvent) {
        let waiter: Waiter? = lock.withLock { state in
            guard !state.isFinished else { return nil }
            if !state.waiters.isEmpty {
                return state.waiters.removeFirst()
            }
            state.buffer.append(event)
            return nil
        }
        waiter?.continuation.resume(returning: event)
    }

    func finish() {
        let pendingWaiters: [Waiter] = lock.withLock { state in
            state.isFinished = true
            let w = state.waiters
            state.waiters.removeAll()
            return w
        }
        for waiter in pendingWaiters {
            waiter.continuation.resume(returning: nil)
        }
    }

    func makeStream() -> AsyncStream<VaultV2ExternalChangeEvent> {
        AsyncStream { [weak self] in
            guard let self else { return nil }
            return await nextEvent()
        }
    }

    private func nextEvent() async -> VaultV2ExternalChangeEvent? {
        if let immediate = lock.withLock({ state -> VaultV2ExternalChangeEvent?? in
            if !state.buffer.isEmpty {
                return .some(state.buffer.removeFirst())
            }
            if state.isFinished {
                return .some(nil)
            }
            return nil
        }) {
            return immediate
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enum Decision {
                    case deliver(VaultV2ExternalChangeEvent?)
                    case parked
                }
                let decision: Decision = lock.withLock { state in
                    if !state.buffer.isEmpty {
                        return .deliver(state.buffer.removeFirst())
                    }
                    if state.isFinished || Task.isCancelled {
                        return .deliver(nil)
                    }
                    state.waiters.append(Waiter(id: waiterID, continuation: continuation))
                    return .parked
                }
                if case .deliver(let value) = decision {
                    continuation.resume(returning: value)
                }
            }
        } onCancel: {
            let cancelled: Waiter? = lock.withLock { state in
                guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else { return nil }
                return state.waiters.remove(at: index)
            }
            cancelled?.continuation.resume(returning: nil)
        }
    }
}
