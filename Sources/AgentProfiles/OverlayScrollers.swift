import AppKit
import SwiftUI

/// Thin overlay scroll bars for every scroll view in the window, also when
/// macOS is set to always show scroll bars (or a mouse is attached), whose
/// permanent 15 pt track looked heavy next to Settings' short forms. They
/// appear while scrolling and fade out after.
struct OverlayScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> Tuner { Tuner() }

    func updateNSView(_ view: Tuner, context: Context) {
        view.scheduleApply()
    }

    final class Tuner: NSView {
        private var observer: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
                return
            }
            scheduleApply()
            // Scroll views go back to the system style when it changes.
            if observer == nil {
                observer = NotificationCenter.default.addObserver(
                    forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.scheduleApply() }
                }
            }
        }

        /// After SwiftUI has put the pane's scroll view in the window.
        func scheduleApply() {
            DispatchQueue.main.async { [weak self] in
                guard let root = self?.window?.contentView else { return }
                Self.tune(root)
            }
        }

        private static func tune(_ view: NSView) {
            if let scrollView = view as? NSScrollView, scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
                scrollView.autohidesScrollers = true
            }
            view.subviews.forEach(tune)
        }
    }
}
