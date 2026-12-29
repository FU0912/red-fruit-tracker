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

enum CharacterRowReorderEvent {
    case began(contentY: CGFloat, headerHeight: CGFloat)
    case moved(contentY: CGFloat)
    case ended(contentY: CGFloat)
    case cancelled
}

struct CharacterReviewReorderList<Row: View, Preview: View>: View {
    let characters: [CharacterReview]
    let onMove: ([String]) -> Void
    @ViewBuilder let row: (CharacterReview, Bool, ((CharacterRowReorderEvent) -> Void)?) -> Row
    @ViewBuilder let preview: (CharacterReview) -> Preview

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var listSpace
    @State private var frames: [String: CGRect] = [:]
    @State private var drag: Drag?

    private struct Drag {
        let id: String
        let contentOrigin: CGFloat
        let height: CGFloat
        var top: CGFloat
        var order: [String]
    }

    var body: some View {
        let ids = characters.map(\.id)
        let byID = Dictionary(characters.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = drag?.order.compactMap { byID[$0] } ?? characters

        VStack(alignment: .leading, spacing: 0) {
            ForEach(ordered) { character in
                VStack(spacing: 0) {
                    row(character, drag?.id == character.id, reorderAction(for: character.id))
                    Divider()
                        .overlay(Color.white.opacity(0.10))
                        .padding(.leading, 36)
                        .opacity(character.id == ordered.last?.id ? 0 : 1)
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(listSpace))
                } action: { frame in
                    frames[character.id] = frame
                }
                .id(character.id)
            }
        }
        .coordinateSpace(name: listSpace)
        .overlay(alignment: .topLeading) {
            if let drag, let character = byID[drag.id] {
                preview(character)
                    .frame(maxWidth: .infinity, minHeight: drag.height, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.16))
                    }
                    .shadow(color: .black.opacity(0.26), radius: 8, y: 4)
                    .offset(y: drag.top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: ids) { _, updated in
            frames = frames.filter { updated.contains($0.key) }
            if let drag, drag.order != updated, Set(drag.order) != Set(updated) {
                stopDrag()
            }
        }
    }

    private func reorderAction(for id: String) -> ((CharacterRowReorderEvent) -> Void)? {
        guard characters.count > 1 else { return nil }
        return { event in
            switch event {
            case let .began(y, height):
                guard drag == nil, let frame = frames[id] else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                drag = Drag(id: id, contentOrigin: y - frame.minY, height: height,
                            top: frame.minY - 2, order: characters.map(\.id))
            case let .moved(y):
                moveDrag(id, to: y)
            case let .ended(y):
                moveDrag(id, to: y)
                guard let drag, drag.id == id else { return }
                onMove(drag.order)
                guard !reduceMotion else {
                    self.drag = nil
                    return
                }
                let destinationTop = drag.order.prefix(while: { $0 != id })
                    .reduce(CGFloat.zero) { $0 + (frames[$1]?.height ?? 0) }
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    self.drag?.top = destinationTop
                } completion: {
                    if self.drag?.id == id { self.drag = nil }
                }
            case .cancelled:
                if drag?.id == id { stopDrag() }
            }
        }
    }

    private func moveDrag(_ id: String, to contentY: CGFloat) {
        guard let drag, drag.id == id, let first = drag.order.first, let last = drag.order.last,
              let top = frames[first]?.minY, let bottom = frames[last]?.maxY else { return }

        let newTop = min(max(contentY - drag.contentOrigin, top - 6), bottom - drag.height + 6)
        self.drag?.top = newTop
        let center = newTop + drag.height / 2
        var order = drag.order.filter { $0 != id }
        let insertion = order.firstIndex { target in
            guard let frame = frames[target] else { return false }
            return center < frame.midY
        } ?? order.endIndex
        order.insert(id, at: insertion)
        guard order != drag.order else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
            self.drag?.order = order
        }
    }

    private func stopDrag() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
            drag = nil
        }
    }
}

struct CharacterReviewSwipeRow<Content: View>: View {
    @Binding var isRevealed: Bool
    let onReorder: ((CharacterRowReorderEvent) -> Void)?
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
                    onReorder: onReorder,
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

// Swipes begin with horizontal movement. Reordering begins with a stationary
// long press so a regular vertical swipe continues to scroll the detail page.
private struct CharacterReviewRowPan: UIViewRepresentable {
    let isRevealed: Bool
    let onReorder: ((CharacterRowReorderEvent) -> Void)?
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
        private var edgeScrollLink: CADisplayLink?
        private var isReordering = false

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            return recognizer
        }()

        private lazy var longPress: UILongPressGestureRecognizer = {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleReorder(_:)))
            recognizer.delegate = self
            recognizer.minimumPressDuration = 0.36
            recognizer.allowableMovement = 9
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
            scrollView.addGestureRecognizer(longPress)
        }

        func detach() {
            finishEdgeScroll()
            scrollView?.removeGestureRecognizer(pan)
            scrollView?.removeGestureRecognizer(longPress)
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
            if gestureRecognizer === longPress, parent.onReorder == nil || parent.isRevealed {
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
            if gestureRecognizer === longPress { return !isReordering }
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
            gestureRecognizer === pan && otherGestureRecognizer === scrollView?.panGestureRecognizer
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

        @objc private func handleReorder(_ sender: UILongPressGestureRecognizer) {
            guard let scrollView, let row else { return }
            let y = sender.location(in: scrollView).y
            switch sender.state {
            case .began:
                guard let onReorder = parent.onReorder else { return }
                isReordering = true
                onReorder(.began(contentY: y, headerHeight: row.bounds.height))
                let link = CADisplayLink(target: self, selector: #selector(scrollDuringReorder(_:)))
                link.add(to: .main, forMode: .common)
                edgeScrollLink = link
            case .changed where isReordering:
                parent.onReorder?(.moved(contentY: y))
            case .ended where isReordering:
                finishEdgeScroll()
                parent.onReorder?(.ended(contentY: y))
            case .cancelled, .failed:
                guard isReordering else { return }
                finishEdgeScroll()
                parent.onReorder?(.cancelled)
            default:
                break
            }
        }

        @objc private func scrollDuringReorder(_ link: CADisplayLink) {
            guard let scrollView else { return }
            let inset = scrollView.adjustedContentInset
            let fingerY = longPress.location(in: scrollView).y
            let fromTop = fingerY - scrollView.bounds.minY - inset.top
            let fromBottom = scrollView.bounds.maxY - inset.bottom - fingerY
            let edge: CGFloat = 62
            let direction = min(max(edge - fromBottom, 0), edge) - min(max(edge - fromTop, 0), edge)
            guard direction != 0 else { return }
            let minimum = -inset.top
            let maximum = max(minimum, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
            let delta = direction * 5 * CGFloat(link.targetTimestamp - link.timestamp)
            let next = min(max(scrollView.contentOffset.y + delta, minimum), maximum)
            guard abs(next - scrollView.contentOffset.y) > 0.05 else { return }
            scrollView.contentOffset.y = next
            parent.onReorder?(.moved(contentY: longPress.location(in: scrollView).y))
        }

        private func finishEdgeScroll() {
            edgeScrollLink?.invalidate()
            edgeScrollLink = nil
            isReordering = false
        }
    }
}
