import Foundation
import Observation
import SwiftUI

@Observable
final class ReviewMentionSession {
    private(set) var matches: [CharacterReview] = []
    private var editorID: String?
    private var onSelect: ((CharacterReview) -> Void)?

    func show(_ characters: [CharacterReview], editorID: String, onSelect: @escaping (CharacterReview) -> Void) {
        self.editorID = editorID
        self.onSelect = onSelect
        if matches != characters { matches = characters }
    }

    func hide(editorID: String) {
        guard self.editorID == editorID else { return }
        self.editorID = nil
        onSelect = nil
        matches = []
    }

    func select(_ character: CharacterReview) {
        onSelect?(character)
    }
}

extension View {
    func reviewMentionSuggestions(_ session: ReviewMentionSession) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            ReviewMentionSuggestions(session: session)
        }
    }
}

private struct ReviewMentionSuggestions: View {
    let session: ReviewMentionSession

    var body: some View {
        if !session.matches.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(session.matches) { character in
                        Button {
                            session.select(character)
                        } label: {
                            HStack(spacing: 8) {
                                Text("@\(character.name)")
                                    .foregroundStyle(.blue)
                                if !character.identity.isEmpty {
                                    Text(character.identity)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("review-mention-\(character.id)")
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(session.matches.count, 3)) * 44)
            .background(.regularMaterial)
        }
    }
}

enum ReviewMentionText {
    struct Query {
        let range: NSRange
        let matches: [CharacterReview]
    }

    static func query(in text: String, selection: NSRange, characters: [CharacterReview]) -> Query? {
        let source = text as NSString
        guard selection.length == 0, selection.location <= source.length else { return nil }
        let prefix = source.substring(to: selection.location)
        guard let marker = prefix.lastIndex(where: { $0 == "@" || $0 == "＠" }),
              !prefix[prefix.index(after: marker)...].contains(where: \.isNewline) else { return nil }
        if marker != prefix.startIndex {
            let preceding = prefix[prefix.index(before: marker)]
            if preceding.isASCII && (preceding.isLetter || preceding.isNumber || "._%+-".contains(preceding)) {
                return nil
            }
        }

        let search = String(prefix[prefix.index(after: marker)...])
        let matches = characters.filter { character in
            !character.name.isEmpty
                && (search.isEmpty || character.name.range(of: search, options: [.anchored, .caseInsensitive]) != nil)
        }
        guard !matches.isEmpty else { return nil }
        return Query(range: NSRange(marker..<prefix.endIndex, in: prefix), matches: matches)
    }

    static func links(in text: String, characters: [CharacterReview]) -> [(NSRange, CharacterReview)] {
        guard text.contains("@") else { return [] }
        let named = characters.filter { !$0.name.isEmpty }.sorted { $0.name.count > $1.name.count }
        guard !named.isEmpty else { return [] }
        let names = named.map { NSRegularExpression.escapedPattern(for: $0.name) }.joined(separator: "|")
        guard let pattern = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9._%+\\-])@(\(names))(?=$|[\\s\\p{P}])")
        else { return [] }

        let charactersByName = Dictionary(named.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            guard let character = charactersByName[source.substring(with: match.range(at: 1))] else { return nil }
            return (match.range, character)
        }
    }
}
