import SwiftUI
import UIKit

struct CharacterIdentityAvatar: View {
    let identity: String

    private var appearance: (symbol: String, tint: Color) {
        switch identity {
        case CharacterIdentityPreset.maleLead.title:
            return ("person.fill", .blue)
        case CharacterIdentityPreset.femaleLead.title:
            return ("person.fill", .pink)
        case CharacterIdentityPreset.maleSupporting.title:
            return ("person", .indigo)
        case CharacterIdentityPreset.femaleSupporting.title:
            return ("person", .pink)
        case CharacterIdentityPreset.harem.title:
            return ("person.3.fill", .purple)
        case CharacterIdentityPreset.npc.title:
            return ("person.crop.circle", .gray)
        default:
            return ("person", .gray)
        }
    }

    var body: some View {
        Image(systemName: appearance.symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(appearance.tint)
            .frame(width: 28, height: 28)
            .background(appearance.tint.opacity(0.16), in: Circle())
            .accessibilityHidden(true)
    }
}

struct CharacterIdentityBadge: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
    }
}

struct CharacterReviewSwipeRow<Content: View>: View {
    @Binding var isRevealed: Bool
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat?
    private let actionWidth: CGFloat = 60

    var body: some View {
        content()
            .contentShape(Rectangle())
            .offset(x: dragOffset ?? (isRevealed ? -actionWidth : 0))
            .background(alignment: .trailing) {
                if isRevealed || dragOffset != nil {
                    Button(action: onDelete) {
                        Label("删除角色", systemImage: "trash")
                            .labelStyle(.iconOnly)
                            .frame(width: actionWidth)
                            .frame(maxHeight: .infinity)
                            .foregroundStyle(.white)
                            .background(Color.red)
                    }
                    .buttonStyle(.plain)
                    .allowsHitTesting(isRevealed)
                    .accessibilityHidden(!isRevealed)
                    .accessibilityIdentifier("revealed-delete-character")
                }
            }
            .clipShape(Rectangle())
            .background {
                CharacterReviewRowPan(
                    isRevealed: isRevealed,
                    onChange: { translation in
                        let start: CGFloat = isRevealed ? -actionWidth : 0
                        dragOffset = max(-actionWidth, min(0, start + translation))
                    },
                    onEnd: { translation in
                        withAnimation(.easeOut(duration: 0.18)) {
                            if let translation {
                                let start: CGFloat = isRevealed ? -actionWidth : 0
                                isRevealed = start + translation < -actionWidth / 2
                            }
                            dragOffset = nil
                        }
                    }
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: Text("删除角色"), onDelete)
    }
}

// This recognizer handles only a horizontal left swipe. Vertical movement stays
// with the enclosing scroll view, and an active text field keeps text selection.
private struct CharacterReviewRowPan: UIViewRepresentable {
    let isRevealed: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (CGFloat?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> RowProbe {
        let view = RowProbe()
        view.isUserInteractionEnabled = false
        let coordinator = context.coordinator
        view.windowChanged = { [weak coordinator, weak view] in
            guard let view else { return }
            coordinator?.attach(to: view)
        }
        return view
    }

    func updateUIView(_ view: RowProbe, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attach(to: view)
    }

    static func dismantleUIView(_ view: RowProbe, coordinator: Coordinator) {
        view.windowChanged = nil
        coordinator.detach()
    }

    final class RowProbe: UIView {
        var windowChanged: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: CharacterReviewRowPan
        private weak var row: RowProbe?
        private weak var scrollView: UIScrollView?

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            return recognizer
        }()

        init(_ parent: CharacterReviewRowPan) {
            self.parent = parent
        }

        func attach(to row: RowProbe) {
            guard row.window != nil else {
                detach()
                return
            }

            var ancestor = row.superview
            while let view = ancestor, !(view is UIScrollView) {
                ancestor = view.superview
            }
            guard let scrollView = ancestor as? UIScrollView,
                  self.scrollView !== scrollView else {
                return
            }

            detach()
            self.row = row
            self.scrollView = scrollView
            scrollView.addGestureRecognizer(pan)
        }

        func detach() {
            scrollView?.removeGestureRecognizer(pan)
            scrollView = nil
            row = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let row,
                  let window = row.window,
                  row.bounds.contains(touch.location(in: row)),
                  touch.location(in: window).x > 24 else {
                return false
            }

            var view = touch.view
            while let current = view, current !== scrollView {
                if current is UITextInput, current.isFirstResponder {
                    return false
                }
                view = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: scrollView)
            guard abs(velocity.x) > abs(velocity.y) * 1.5 else {
                return false
            }
            return velocity.x < 0 || parent.isRevealed
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer === scrollView?.panGestureRecognizer
        }

        @objc private func handlePan(_ sender: UIPanGestureRecognizer) {
            let translation = sender.translation(in: scrollView).x
            switch sender.state {
            case .began, .changed:
                parent.onChange(translation)
            case .ended:
                parent.onEnd(translation)
            case .cancelled, .failed:
                parent.onEnd(nil)
            default:
                break
            }
        }
    }
}
