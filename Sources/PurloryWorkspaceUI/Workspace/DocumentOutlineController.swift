import Combine
import Foundation
import PurloryFoundation
import PurloryIntelligence

struct PreparedDocumentOutline: Equatable {
    let identity: ProjectRuntimeIdentity
    let projection: DocumentOutlineProjection
}

@MainActor
final class DocumentOutlineController: ObservableObject {
    enum Status { case idle, checking, paused, unavailable }
    @Published private(set) var prepared: PreparedDocumentOutline?
    @Published private(set) var currentHeadingID: Int?
    @Published private(set) var status = Status.idle
    private(set) var workTask: Task<Void, Never>?
    private var snapshot: ProjectDocumentSnapshot?
    private var epoch: UInt64 = 0
    private var foregroundBusy = false
    private var policyPaused = false
    private var observations: Set<AnyCancellable> = []
    private let sleep: @Sendable () async throws -> Void
    private let project: @Sendable (ProjectDocumentSnapshot) async throws -> DocumentOutlineProjection
    init(observeEnergy: Bool = true, sleep: @escaping @Sendable () async throws -> Void = {
        try await Task.sleep(for: .milliseconds(350))
    }, project: (@Sendable (ProjectDocumentSnapshot) async throws -> DocumentOutlineProjection)? = nil) {
        let worker = DocumentOutlineProjector()
        self.project = project ?? { try await worker.project($0) }
        self.sleep = sleep
        if observeEnergy {
            for name in [
                Notification.Name.NSProcessInfoPowerStateDidChange,
                ProcessInfo.thermalStateDidChangeNotification
            ] {
                NotificationCenter.default.publisher(for: name)
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in self?.refreshEnergyPolicy() }
                    .store(in: &observations)
            }
            refreshEnergyPolicy()
        }
    }

    func update(_ next: ProjectDocumentSnapshot?) {
        guard snapshot?.identity != next?.identity else { return }
        snapshot = next
        schedule()
    }

    func setForegroundBusy(_ busy: Bool) {
        guard foregroundBusy != busy else { return }
        foregroundBusy = busy
        schedule()
    }

    func setPolicyPaused(_ paused: Bool) {
        guard policyPaused != paused else { return }
        policyPaused = paused
        schedule()
    }

    private func refreshEnergyPolicy() {
        let info = ProcessInfo.processInfo
        setPolicyPaused(info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical)
    }

    private func invalidate() {
        epoch &+= 1
        workTask?.cancel()
        workTask = nil
        if prepared != nil { prepared = nil }
        if currentHeadingID != nil { currentHeadingID = nil }
    }

    private func setStatus(_ next: Status) {
        if status != next { status = next }
    }

    private func schedule() {
        invalidate()
        guard let snapshot else { setStatus(.idle)
            return
        }
        guard !foregroundBusy, !policyPaused else { setStatus(.paused)
            return
        }
        setStatus(.checking)
        let owned = epoch, sleep = sleep, project = project
        workTask = Task(priority: .utility) { [weak self] in
            do {
                try await sleep()
                try Task.checkCancellation()
                let projection = try await project(snapshot)
                guard let self, !Task.isCancelled, epoch == owned,
                      self.snapshot?.identity == snapshot.identity else { return }
                prepared = .init(identity: snapshot.identity, projection: projection)
                setStatus(.idle)
                workTask = nil
            } catch {
                guard let self, !Task.isCancelled, epoch == owned else { return }
                setStatus(.unavailable)
                workTask = nil
            }
        }
    }

    func stop() {
        snapshot = nil
        invalidate()
        setStatus(.idle)
    }

    func notePosition(_ offset: Int?, identity: ProjectRuntimeIdentity?) {
        let next: Int? = if let prepared, prepared.identity == identity, let offset, offset >= 0 {
            prepared.projection.currentHeading(at: offset)?.id
        } else { nil }
        if currentHeadingID != next { currentHeadingID = next }
    }

    func waitForCurrentWork() async {
        while let task = workTask {
            await task.value
        }
    }
}
