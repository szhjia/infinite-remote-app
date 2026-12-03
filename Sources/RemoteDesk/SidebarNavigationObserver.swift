import AppKit
import SwiftUI

/// Observe navigation before focus moves, including clicks on an already focused row.
struct SidebarNavigationObserver: NSViewRepresentable {
    @Binding var keyboardNavigation: Bool

    nonisolated static func keyboardIntent(type: NSEvent.EventType, keyCode: UInt16 = 0) -> Bool? {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: false
        case .keyDown where keyCode == 48 || (123 ... 126).contains(keyCode): true
        default: nil
        }
    }

    func makeNSView(context _: Context) -> Observer {
        Observer()
    }

    func updateNSView(_ view: Observer, context _: Context) {
        view.update = { keyboardNavigation = $0 }
    }

    final class Observer: NSView {
        var update: ((Bool) -> Void)?
        private var monitor: Any?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard newWindow != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, let window, event.window === window else { return event }
                if let intent = SidebarNavigationObserver.keyboardIntent(
                    type: event.type, keyCode: event.type == .keyDown ? event.keyCode : 0
                ) {
                    update?(intent)
                }
                return event
            }
        }
    }
}
