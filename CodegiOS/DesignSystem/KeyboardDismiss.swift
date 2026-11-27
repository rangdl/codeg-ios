import SwiftUI
import UIKit

/// Closes the keyboard for a screen that is being left.
///
/// A single `resignFirstResponder` is not enough on iOS 16: during a navigation
/// pop the first responder is re-established by the layout that runs after the
/// pop begins, so the keyboard reappears and rides into the screen behind it —
/// "返回上一页后键盘还留在列表上". This resigns, then re-checks on the next two
/// runloop turns and once after the transition would have finished, which covers
/// the re-assert without a timer or a repeating poll.
@MainActor
enum KeyboardDismiss {
    /// Bumped by `cancelPendingClose()`. Deferred resigns scheduled by an
    /// earlier `close()` check this and no-op once it moves — so handing focus
    /// back after an aborted swipe isn't undone by a stale deferred resign.
    private static var generation = 0

    /// Resign now and again on the next two runloop turns.
    static func close() {
        generation += 1
        let token = generation
        endEditing()
        DispatchQueue.main.async {
            guard token == generation else { return }
            endEditing()
            DispatchQueue.main.async {
                guard token == generation else { return }
                endEditing()
            }
        }
        // A transition is ~0.35 s; one more pass after it covers a re-assert that
        // happened mid-animation. Cheap (one send to nil) and self-cancelling.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard token == generation else { return }
            endEditing()
        }
    }

    /// Voids every deferred resign scheduled by an earlier `close()`, for the
    /// case where the keyboard is raised again before that last pass fires (an
    /// aborted swipe-back hands focus back right away).
    static func cancelPendingClose() {
        generation += 1
    }

    private static func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
        // Belt and braces: a field that ignores the action (a `UITextView` inside
        // a hosting controller does not always be first responder at the time the
        // action is sent) is reached through its window instead.
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.isKeyWindow {
                window.endEditing(true)
            }
        }
    }
}

extension View {
    /// Runs `onBegin` when an interactive swipe-back *begins*, and `onAbort`
    /// when it ends without actually popping the screen (the drag springs back).
    ///
    /// `onDisappear` only fires after the transition, but on iOS 16 the keyboard
    /// has already ridden into the screen behind by then. Watching the enclosing
    /// navigation controller's pop gesture catches the exact moment the user
    /// starts dragging, while the composer is still on screen to drop focus —
    /// and catches an aborted swipe so the keyboard can be handed back.
    func onInteractivePopGesture(onBegin: @escaping () -> Void,
                                 onAbort: @escaping () -> Void) -> some View {
        background(InteractivePopProbe(onBegin: onBegin, onAbort: onAbort)
            .frame(width: 0, height: 0))
    }
}

private struct InteractivePopProbe: UIViewRepresentable {
    let onBegin: () -> Void
    let onAbort: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onBegin: onBegin, onAbort: onAbort)
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.coordinator = context.coordinator
        context.coordinator.probe = view
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.onBegin = onBegin
        context.coordinator.onAbort = onAbort
    }

    final class Coordinator: NSObject {
        var onBegin: () -> Void
        var onAbort: () -> Void
        weak var probe: ProbeView?
        init(onBegin: @escaping () -> Void, onAbort: @escaping () -> Void) {
            self.onBegin = onBegin
            self.onAbort = onAbort
        }

        @objc func gestureChanged(_ gesture: UIGestureRecognizer) {
            switch gesture.state {
            case .began:
                onBegin()
            case .ended:
                // iOS 16's pop gesture reports `.ended` for a cancelled
                // spring-back too — it never sends `.cancelled` (verified on
                // device: two swipes, zero cancelled). Decide by outcome
                // instead: a real pop tears this probe out of its window, an
                // aborted one leaves it in place. Check once the pop animation
                // would have finished.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard let self, let probe = self.probe, probe.window != nil else { return }
                    self.onAbort()
                }
            case .cancelled, .failed:
                onAbort()
            default:
                break
            }
        }
    }

    final class ProbeView: UIView {
        weak var coordinator: Coordinator?
        private weak var observed: UIGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard observed == nil, let coordinator,
                  let nav = enclosingNavigationController() else { return }
            let gesture = nav.interactivePopGestureRecognizer
            gesture?.addTarget(coordinator, action: #selector(Coordinator.gestureChanged(_:)))
            observed = gesture
        }

        /// Walks the responder chain: the probe sits inside the hosting
        /// controller, whose chain reaches the `UINavigationController`.
        private func enclosingNavigationController() -> UINavigationController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let nav = current as? UINavigationController { return nav }
                responder = current.next
            }
            return nil
        }
    }
}
