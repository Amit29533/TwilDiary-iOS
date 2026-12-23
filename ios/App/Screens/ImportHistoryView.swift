import SwiftUI
import UniformTypeIdentifiers
import TwilDiaryCore

/// Settings → Sync & backup → Import from another app: Letterboxd, IMDb or TV Time. The export
/// is read and matched to TMDB on the phone, you see what was found, then it's added where your
/// diary lives (only what's missing there).
struct ImportHistoryView: View {
    @Environment(DiaryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var source: ImportSource?
    @State private var picking = false
    @State private var phase = Phase.choose
    @State private var work: Task<Void, Never>?

    enum Phase: Equatable {
        case choose
        case reading
        case matching(done: Int, total: Int)
        case ready(found: [ImportEntry], missed: [String])
        case sending
        case finished(String)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content
                }.padding(.horizontal, 20).padding(.vertical, 16)
            }
            .background(Color(themed: "#111116"))
            .navigationTitle("Import your history").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { work?.cancel(); dismiss() }.accessibilityIdentifier("import-close")
                }
            }
        }
        .onDisappear {
            switch phase {
            case .reading, .matching: work?.cancel()
            default: break
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .zip, .plainText, .data], allowsMultipleSelection: true) { result in
            guard let source else { return }
            switch result {
            case .success(let urls):
                if !urls.isEmpty { start(source, urls: urls) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { phase = .failed(error.localizedDescription) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .choose:
            Text("Import watches, ratings and watchlist into \(destination). Existing entries stay unchanged.")
                .font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(ImportSource.allCases) { option in
                Button { source = option; picking = true } label: {
                    HStack(alignment: .top, spacing: 14) {
                        BrandLogo(service: option.logo, size: 44)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(option.name).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                            Text(option.hint).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        .cardSurface(18)
                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                }.buttonStyle(.springPress).accessibilityIdentifier("import-" + option.rawValue)
            }
        case .reading:
            progress("Reading the export…", value: nil)
        case .matching(let done, let total):
            progress("Finding \(done) of \(total) on TMDB…", value: total > 0 ? Double(done) / Double(total) : nil)
        case .ready(let found, let missed):
            let watches = found.reduce(0) { $0 + $1.plays.count }, rated = found.count { $0.rating != nil }, planned = found.count { $0.planned }
            VStack(alignment: .leading, spacing: 10) {
                Text("Found in your \(source?.name ?? "") export").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                line("film.stack", found.count.counted("title", "titles"))
                line("checkmark.circle", watches.counted("watch", "watches"))
                line("star", rated.counted("rating", "ratings"))
                line("bookmark", planned.counted("planned title", "planned titles"))
                if !missed.isEmpty {
                    line("questionmark.circle", "\(missed.count.counted("title", "titles")) without a unique TMDB match: " + missed.prefix(6).joined(separator: ", ") + (missed.count > 6 ? "…" : ""))
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface(18)
            Button { send(found) } label: { Text("Add to \(destination)") }
                .buttonStyle(SettingsPrimaryButtonStyle()).disabled(found.isEmpty).accessibilityIdentifier("import-send")
        case .sending:
            progress("Adding to \(destination)… Large imports may take a few minutes.", value: nil)
        case .finished(let message):
            Label(message, systemImage: "checkmark.circle.fill").font(.app(size: 15)).foregroundStyle(HomeStyle.primary)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("import-result")
            Button("Done") { dismiss() }.buttonStyle(SettingsPrimaryButtonStyle())
        case .failed(let message):
            Text(message).font(.app(size: 15)).foregroundStyle(Color(themed: "#ff8a80")).fixedSize(horizontal: false, vertical: true)
            Button("Try again") { phase = .choose }.buttonStyle(SettingsPrimaryButtonStyle())
        }
    }

    private var destination: String {
        if store.onThisPhone { return "the diary on this phone" }
        return store.diaryService?.name ?? "your diary"
    }
    private func progress(_ text: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).fixedSize(horizontal: false, vertical: true)
            if let value { ProgressView(value: value).tint(HomeStyle.chipText) } else { ProgressView().tint(HomeStyle.chipText) }
        }
    }
    private func line(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.app(size: 15)).foregroundStyle(HomeStyle.soft).lineLimit(3)
    }

    private func start(_ source: ImportSource, urls: [URL]) {
        work?.cancel()
        phase = .reading
        work = Task {
            let entries: [ImportEntry]
            let reader = Task.detached(priority: .userInitiated) {
                let files = try HistoryImport.readFiles(urls)
                let csv = try HistoryImport.csvFiles(files)
                try Task.checkCancellation()
                return HistoryImport.entries(source, files: csv)
            }
            do {
                entries = try await withTaskCancellationHandler {
                    try await reader.value
                } onCancel: { reader.cancel() }
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
                return
            }
            guard !Task.isCancelled else { return }
            guard !entries.isEmpty else {
                phase = .failed("Nothing to import was found in that file. " + source.hint); return
            }
            guard let token = TMDBDirect.token(store) else { phase = .failed("Matching titles needs TMDB, which isn’t set up."); return }
            let result = await HistoryImport.match(entries, token: token) { done, total in
                if !Task.isCancelled { phase = .matching(done: done, total: total) }
            }
            guard !Task.isCancelled else { return }
            phase = .ready(found: result.matched, missed: result.missed)
        }
    }

    private func send(_ found: [ImportEntry]) {
        phase = .sending
        work = Task {
            do {
                let workspace = HistoryImport.workspace(found)
                let message = try await ServerBackups.restore(DiaryExport(workspace: workspace), store: store)
                phase = .finished(message)
            } catch {
                phase = .failed(FriendlyError.message(error))
            }
        }
    }
}
