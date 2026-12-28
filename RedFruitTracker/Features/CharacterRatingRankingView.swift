import SwiftData
import SwiftUI

private struct CharacterRatingRankingEntry: Identifiable {
    let series: SeriesRecord
    let character: CharacterReview

    var id: String { "\(series.sourceSeriesID)-\(character.id)" }
}

struct CharacterRatingRankingView: View {
    @Environment(\.dismiss) private var dismiss
    let onOpenSeries: (String) -> Void

    @Query(sort: [
        SortDescriptor(\SeriesRecord.createdAt, order: .reverse),
        SortDescriptor(\SeriesRecord.sourceSeriesID)
    ])
    private var series: [SeriesRecord]

    @Query(sort: \PersonalRecord.updatedAt, order: .reverse)
    private var personalRecords: [PersonalRecord]

    @State private var selectedIdentity = "全部身份"

    private var rankedEntries: [CharacterRatingRankingEntry] {
        let seriesByID = Dictionary(
            series.map { ($0.sourceSeriesID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        return personalRecords
            .flatMap { personal in
                CharacterRatings.decode(personal.characterRatingsJSON).ratedCharacters.compactMap { character in
                    guard selectedIdentity == "全部身份" || identityLabel(for: character) == selectedIdentity,
                          let series = seriesByID[personal.sourceSeriesID] else {
                        return nil
                    }
                    return CharacterRatingRankingEntry(series: series, character: character)
                }
            }
            .sorted {
                let left = $0.character.rating ?? 0
                let right = $1.character.rating ?? 0
                if left != right { return left > right }
                let titleOrder = $0.series.title.localizedStandardCompare($1.series.title)
                if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
                return $0.character.name.localizedStandardCompare($1.character.name) == .orderedAscending
            }
    }

    private var identityOptions: [String] {
        let identities = Set(
            personalRecords.flatMap {
                CharacterRatings.decode($0.characterRatingsJSON).ratedCharacters.map { identityLabel(for: $0) }
            }
        )
        return ["全部身份"] + identities.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    private func identityLabel(for character: CharacterReview) -> String {
        character.identity.isEmpty ? "未设置身份" : character.identity
    }

    var body: some View {
        List {
            Section {
                Picker("筛选身份", selection: $selectedIdentity) {
                    ForEach(identityOptions, id: \.self) { identity in
                        Text(identity).tag(identity)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("character-rating-identity-filter")
            }

            if rankedEntries.isEmpty {
                ContentUnavailableView(
                    "暂无角色评分",
                    systemImage: "person.text.rectangle",
                    description: Text("为角色填写评分后，作品会按分数从高到低显示。")
                )
                .listRowBackground(Color.clear)
            } else {
                Section("按角色评分从高到低") {
                    ForEach(rankedEntries) { entry in
                        Button {
                            dismiss()
                            onOpenSeries(entry.series.sourceSeriesID)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(entry.series.title)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        Text(entry.character.name.isEmpty ? "未命名角色" : entry.character.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(identityLabel(for: entry.character))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(.quaternary, in: Capsule())
                                    }
                                    if !entry.character.review.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(entry.character.review)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(String(format: "%.1f", entry.character.rating ?? 0))
                                    .font(.title3.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.tint)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 5)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("character-rating-result-\(entry.id)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("角色评分排行")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .performancePage("统计｜角色评分排行")
    }
}
