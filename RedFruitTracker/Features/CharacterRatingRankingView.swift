import SwiftData
import SwiftUI

private struct CharacterRatingRankingEntry: Identifiable {
    let series: SeriesRecord
    let character: CharacterReview

    var id: String { "\(series.sourceSeriesID)-\(character.id)" }
}

struct CharacterRatingRankingView: View {
    @State private var selectedSeries: SeriesRecord?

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
                            PerformanceDiagnostics.shared.requestPage(
                                "从角色评分排行进入作品", destination: PerformanceDiagnostics.detail(entry.series.title)
                            )
                            selectedSeries = entry.series
                        } label: {
                            HStack(spacing: 8) {
                                CharacterIdentityAvatar(identity: entry.character.identity)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 4) {
                                        Text(entry.character.name.isEmpty ? "未命名角色" : entry.character.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        CharacterIdentityBadge(title: identityLabel(for: entry.character))
                                    }
                                    Text(entry.series.title)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if !entry.character.review.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Text(entry.character.review)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 4)
                                Text(String(format: "%.1f", entry.character.rating ?? 0))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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
        .navigationDestination(item: $selectedSeries) { work in
            SeriesDetailView(series: work)
        }
    }
}
