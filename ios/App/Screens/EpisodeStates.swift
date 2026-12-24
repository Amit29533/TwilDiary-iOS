import SwiftUI
import TwilDiaryCore

/// The one line an episode list shows when it has loaded and there is nothing in it.
struct EpisodeListNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            .accessibilityIdentifier("episodes-note")
    }
}

/// A season with no episode to mark next: you've seen what's out, or nothing is out yet (that said
/// "caught up" too, of a show nobody could have watched).
struct SeasonWait: Equatable {
    let notOut: Bool
    /// The day its first episode airs, when known ("2026-10-24").
    let starts: String?
    init(airDays: [String?], watched: Int, today: String) {
        let days = airDays.compactMap { $0 }.filter(SeasonAdjustment.validDay)
        notOut = watched == 0 && !airDays.isEmpty && !days.contains { $0 <= today }
        starts = notOut ? days.min() : nil
    }
    var button: String { notOut ? "Not out yet" : "Season caught up" }
    var symbol: String { notOut ? "calendar" : "checkmark" }
    /// When it starts. Nothing once you're caught up: the button says that already (owner).
    func line(calendar: Calendar = DiaryDate.calendar(), locale: Locale = .current) -> String? {
        guard notOut else { return nil }
        let parts = (starts ?? "").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return "No air date yet." }
        var style = Date.FormatStyle.dateTime.day().month(.abbreviated).year().locale(locale)
        style.timeZone = calendar.timeZone
        return "Starts " + date.formatted(style) + "."
    }
}

/// The episode sheet when its episode can't be drawn: loading, failed or gone, never an empty sheet.
struct EpisodeSheetStatus: View {
    let phase: CatalogEpisodeController.Phase
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            switch phase {
            case .loading:
                ProgressView().controlSize(.large)
                Text("Loading episode").font(.app(size: 15)).foregroundStyle(HomeStyle.secondary)
            case .failed(let message):
                Text(message).font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).multilineTextAlignment(.center)
                Button("Retry", action: retry).buttonStyle(.glass).accessibilityIdentifier("episode-sheet-retry")
            case .loaded, .empty:
                Text("Episode unavailable").font(.app(size: 15)).foregroundStyle(HomeStyle.secondary)
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Button(action: close) {
                Image(systemName: "xmark").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                    .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: Circle())
            }.buttonStyle(.plain).accessibilityLabel("Close").accessibilityIdentifier("episode-sheet-close")
                .padding(.horizontal, 16).padding(.top, 26)
        }
        .background(HomeStyle.round.ignoresSafeArea())
        .accessibilityElement(children: .contain).accessibilityIdentifier("episode-sheet-status")
        .presentationDetents([.large]).presentationDragIndicator(.visible)
    }
}
