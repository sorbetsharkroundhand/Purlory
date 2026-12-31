@testable import PurloryIntelligence
@testable import PurloryWorkspaceUI
import XCTest

@MainActor
final class BackgroundEnergyNotificationTests: XCTestCase {
    func testBackgroundEnergyNotificationsRefreshOutlineOnMainActor() async throws {
        let controller = DocumentOutlineController(sleep: {})
        defer { controller.stop() }
        controller.update(outlineSnapshot(body: "# One"))
        try await checkNotifications(setPaused: controller.setPolicyPaused, isPaused: { controller.status == .paused })
    }

    func testBackgroundEnergyNotificationsRefreshWritingDiagnosticsOnMainActor() async throws {
        let runtime = WritingDiagnosticsRuntime()
        defer { runtime.stop() }
        try await checkNotifications(
            setPaused: { runtime.setEnergyPolicy(thermal: .nominal, lowPower: $0) },
            isPaused: { runtime.controller.state.status == .paused }
        )
    }

    private var systemPaused: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    private func checkNotifications(setPaused: (Bool) -> Void, isPaused: () -> Bool) async throws {
        for name in [
            Notification.Name.NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification
        ] {
            // Force the opposite policy so a missing or ignored notification also fails.
            let initial = !systemPaused
            setPaused(initial)
            XCTAssertEqual(isPaused(), initial)
            await Task.detached {
                NotificationCenter.default.post(name: name, object: ProcessInfo.processInfo)
            }.value
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while isPaused() != systemPaused, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(isPaused(), systemPaused)
        }
    }
}
