import AppKit
import SwiftUI

/// Intercept only the main window's traffic light. Keep SwiftUI's window delegate
/// and let the existing application termination coordinator own the final save.
struct MainWindowCloseConfirmation: NSViewRepresentable {
    func makeNSView(context: Context) -> CloseButtonTarget {
        CloseButtonTarget()
    }

    func updateNSView(_ view: CloseButtonTarget, context: Context) {
        view.attach()
    }

    final class CloseButtonTarget: NSView {
        private weak var button: NSButton?
        private weak var previousTarget: AnyObject?
        private var previousAction: Selector?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            let next = window?.standardWindowButton(.closeButton)
            guard next !== button else { return }
            if let button, button.target === self {
                button.target = previousTarget
                button.action = previousAction
            }
            button = next
            previousTarget = next?.target
            previousAction = next?.action
            next?.target = self
            next?.action = #selector(confirmQuit)
        }

        @objc private func confirmQuit() {
            guard let window, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "Purlory를 종료하시겠습니까?"
            alert.informativeText = "다음에 실행하면 시작 화면에서 이어서 쓸 수 있습니다."
            alert.addButton(withTitle: "종료")
            alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { NSApp.terminate(nil) }
            }
        }
    }
}
