import SwiftUI
import TwilDiaryCore

/// Restart the whole delay after a manual swipe, a refresh or returning to the app.
struct HeroRotation: ViewModifier {
    let ids: [String]
    @Binding var selected: String?
    let visible: Bool
    let idle: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase

    private struct Key: Equatable {
        let enabled: Bool
        let ids: [String]
        let selected: String?
    }

    func body(content: Content) -> some View {
        let enabled = visible && idle && !reduceMotion && !voiceOver && scenePhase == .active && ids.count > 1
        return content.task(id: Key(enabled: enabled, ids: ids, selected: selected)) {
            guard enabled else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled,
                  let next = ContinueCarouselPolicy.destination(ids: ids, current: selected, forward: true) else { return }
            withAnimation(.smooth(duration: 0.4)) { selected = next }
        }
    }
}

enum ContinueCarouselPolicy {
    static let automaticKey = "home.continue.autoRotate"
    static func destination(ids: [String], current: String?, forward: Bool) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else { return ids.first }
        return forward ? ids[(index + 1) % ids.count] : ids[index == 0 ? ids.count - 1 : index - 1]
    }
    static func cooldownEnded(at date: Date, lastInteraction: Date) -> Bool {
        let elapsed = date.timeIntervalSince(lastInteraction)
        return elapsed.isFinite && elapsed >= 5
    }
}

/// No timer runs offscreen, behind another tab/page, during a write or with VoiceOver.
struct ContinueWatchingCarousel: View {
    let titles: [MediaTitle]
    /// Owned by Home, which shows the selected title's backdrop behind the page header.
    @Binding var selection: String
    @AppStorage(ContinueCarouselPolicy.automaticKey) private var autoRotate = true
    @Binding var visibleArtwork: String
    var automaticAllowed = true
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var automaticSelection: String?
    @State private var visible = false
    @State private var scrollIdle = true
    @State private var initialized = false
    @State private var lastInteraction = Date.distantPast
    private struct RotationKey: Equatable { let enabled: Bool; let ids: [String]; let session: UUID }
    private var ids: [String] { titles.map(\.id) }
    private var position: Binding<String?> {
        Binding(get: { selection.isEmpty ? nil : selection }, set: { if let value = $0 { selection = value } })
    }
    private var automatic: Bool {
        automaticAllowed && visible && scenePhase == .active && router.selectedTab == .home
            && (router.paths[.home]?.count ?? 0) == 0 && router.randomPick == nil && router.titlePresentation == nil
            && autoRotate && !reduceMotion && !voiceOver && scrollIdle
            && !store.busy && store.cardActions.isEmpty && !store.needsSignIn && titles.count > 1
    }
    var body: some View {
        ZStack(alignment: .topTrailing) {
            track.zIndex(0)
        }
            .accessibilityElement(children: .contain).accessibilityIdentifier("continue-carousel")
            .accessibilityLabel("Continue watching")
            .accessibilityValue(titles.first { $0.id == selection }?.name ?? "")
            .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
            .onAppear {
                if !initialized {
                    initialized = true
                    #if DEBUG
                    if store.isPreview {
                        selection = ids.first ?? ""
                    }
                    #endif
                }
                reconcile()
            }
            .onChange(of: ids) { _, _ in reconcile() }
            .onChange(of: selection) { _, value in
                if value != automaticSelection { lastInteraction = .now }
                automaticSelection = nil
            }
            .onChange(of: store.sessionRevision) { _, _ in
                selection = ids.first ?? ""
            }
            .task(id: RotationKey(enabled: automatic, ids: ids, session: store.sessionRevision)) {
                guard automatic else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    guard automatic, !Task.isCancelled else { return }
                    if ContinueCarouselPolicy.cooldownEnded(at: .now, lastInteraction: lastInteraction) { move(forward: true, automatically: true) }
                }
            }
    }
    private var track: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(titles) { title in
                    ProgressCard(title: title, compact: true)
                        .containerRelativeFrame(.horizontal, count: 1, spacing: 12).id(title.id)
                }
            }.scrollTargetLayout()
        }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
            .scrollPosition(id: position, anchor: .leading)
            .onScrollGeometryChange(for: Int.self) { geometry in
                Int(((geometry.contentOffset.x + geometry.contentInsets.leading) / max(1, geometry.containerSize.width + 12)).rounded())
            } action: { _, page in
                if titles.indices.contains(page) { visibleArtwork = titles[page].id }
            }
            .onChange(of: scrollIdle) { _, idle in if idle { visibleArtwork = "" } }
            .onScrollPhaseChange { _, phase in
                scrollIdle = phase == .idle
                if phase == .tracking || phase == .interacting { lastInteraction = .now }
            }
    }
    private func reconcile() {
        if ids.contains(selection) { return }
        selection = ids.first ?? ""
    }
    private func move(forward: Bool, automatically: Bool = false) {
        guard let next = ContinueCarouselPolicy.destination(ids: ids, current: selection, forward: forward) else { return }
        if automatically { automaticSelection = next } else { lastInteraction = .now }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { selection = next }
    }
}
