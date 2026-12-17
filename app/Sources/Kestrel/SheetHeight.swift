import AppKit
import SwiftUI

extension View {
    /// Keeps a sheet inside the window it is attached to. macOS makes a sheet as tall as its content, also when that
    /// runs past the bottom of a low window; this caps the content at the window's height below its toolbar, less
    /// `margin`. The sheet then needs a part that can give way, such as a `ScrollView`.
    func fitsInParentWindow(margin: CGFloat = 16) -> some View {
        modifier(FitsInParentWindow(margin: margin))
    }
}

private struct FitsInParentWindow: ViewModifier {
    var margin: CGFloat
    @State private var room: CGFloat?

    func body(content: Content) -> some View {
        content
            .frame(maxHeight: room.map { max($0 - margin, 0) })
            .background(ParentWindowRoom { room = $0 })
    }
}

/// Reports the height below the toolbar of the window the sheet hangs from, and again whenever that window is resized.
private struct ParentWindowRoom: NSViewRepresentable {
    var onChange: (CGFloat) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker(onChange: onChange) }

    func updateNSView(_ view: Tracker, context: Context) { view.onChange = onChange }

    final class Tracker: NSView {
        var onChange: (CGFloat) -> Void
        private weak var parent: NSWindow?
        private var observer: NSObjectProtocol?

        init(onChange: @escaping (CGFloat) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            follow()
            // The sheet window gets its view before it is attached to its parent.
            DispatchQueue.main.async { [weak self] in self?.follow() }
        }

        /// Observes the parent the sheet hangs from now; none (and no observer) once the view leaves its window.
        private func follow() {
            let parent = window?.sheetParent
            guard parent !== self.parent else { return }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            self.parent = parent
            guard let parent else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: parent, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            guard let parent else { return }
            onChange(parent.contentLayoutRect.height)
        }
    }
}
