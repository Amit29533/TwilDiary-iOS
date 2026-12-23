import SwiftUI
import UIKit
import TwilDiaryCore

struct RandomPickScope: Identifiable {
    let id = UUID()
    /// nil is the whole collection; an empty list is deliberately empty.
    let titleIDs: [String]?
    func candidates(in workspace: Workspace) -> [MediaTitle] {
        guard let titleIDs else { return workspace.titles }
        let ids = Set(titleIDs)
        return workspace.titles.filter { ids.contains($0.id) }
    }
}

struct RandomPickDialog: View {
    let titles: [MediaTitle]
    let onClose: () -> Void
    let onOpen: (String, Namespace.ID) -> Void
    @Namespace private var pickSource
    let onAdd: () -> Void
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedID: String?
    @State private var sequence = 0
    @State private var rolling = false
    @State private var panelHeight: CGFloat?
    @GestureState private var swipe = CGSize.zero
    private var active: [MediaTitle] { titles.filter { $0.deletedAt == nil } }
    private var picked: MediaTitle? { active.first { $0.id == selectedID } }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(themed: "#020106bf").background(.ultraThinMaterial).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { }.accessibilityHidden(true)
                ScrollView {
                    panel(compact: proxy.size.width < 359).fixedSize(horizontal: false, vertical: true)
                }.scrollIndicators(.hidden)
                    .scrollDisabled((panelHeight ?? 380) <= max(0, proxy.size.height - 32))
                    .tint(theme.accent)
                    .frame(width: min(480, max(0, proxy.size.width - 38)), height: min(panelHeight ?? 380, max(0, proxy.size.height - 32)))
                    .padding(.vertical, 16)
                    .offset(x: swipe.width * 0.65, y: swipe.height * 0.65)
                    .rotationEffect(.degrees(reduceMotion ? 0 : Double(swipe.width / 70)))
                    .animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.8), value: swipe)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .simultaneousGesture(DragGesture(minimumDistance: 18)
                    .updating($swipe) { value, state, _ in if !reduceMotion { state = value.translation } }
                    .onEnded { value in
                        let distance = hypot(value.translation.width, value.translation.height)
                        let projected = hypot(value.predictedEndTranslation.width, value.predictedEndTranslation.height)
                        if distance > 55 || projected > 140 { onClose() }
                    })
        }.onAppear { choose() }
            .onChange(of: active.map(\.id)) { _, _ in if picked == nil { rolling = false; choose() } }
            .task(id: sequence) {
                guard rolling else { return }
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                rolling = false
            }.accessibilityAction(.escape) { onClose() }
    }
    private func panel(compact: Bool) -> some View {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            DiaryIcon(name: "sparkles", size: 17)
                            Text("A little surprise").font(.app(size: 14)).accessibilityHidden(true)
                            Spacer(minLength: 0)
                            Button(action: onClose) {
                                DiaryIcon(name: "x", size: 15).frame(width: 30, height: 30).background(Color.primary.opacity(0.1), in: Circle())
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("Close random pick")
                        }.foregroundStyle(theme.accent).padding(.bottom, 7)
                        if let picked {
                            pickCard(picked, compact: compact).id(sequence).posterSource(pickSource)
                                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 14)))
                            HStack(spacing: 10) {
                                // Two buttons of one kind and one size (owner): the app's capsule buttons, 44 pt.
                                Button { choose() } label: { HStack(spacing: 6) { DiaryIcon(name: "shuffle", size: 15); Text("Pick again") }.frame(maxWidth: .infinity) }
                                    .buttonStyle(.diarySecondary)
                                    .disabled(active.count < 2 || rolling).accessibilityIdentifier("random-pick-again")
                                Button { onOpen(picked.id, pickSource) } label: { HStack(spacing: 6) { Text("Open title"); DiaryIcon(name: "arrow-up-right", size: 15) }.frame(maxWidth: .infinity) }
                                    .buttonStyle(.diaryPrimary).accessibilityIdentifier("random-pick-open")
                            }.font(.app(size: 14, weight: .semibold)).padding(.top, 16)
                        } else {
                            VStack(spacing: 14) {
                                DiaryIcon(name: "sparkles", size: 32).foregroundStyle(theme.accent)
                                Text("Your next story starts here").font(.app(size: 20, weight: .bold)).foregroundStyle(.primary)
                                Text("Add some titles to your collection for a surprise pick.").font(.app(size: 14)).foregroundStyle(.secondary)
                                Button("Add a title", action: onAdd).buttonStyle(.diaryPrimary).controlSize(.large)
                            }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 12).padding(.vertical, 28)
                        }
                    }.padding(16)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                        .background { RandomPickSurface(accent: UIColor(theme.accent)) }
                        .shadow(color: .black.opacity(0.6), radius: 30, y: 15)

    }

    private func pickCard(_ title: MediaTitle, compact: Bool) -> some View {
        HStack(spacing: compact ? 12 : 18) {
            Artwork(path: title.poster, title: title.name, initialsOnly: false).frame(width: compact ? 85 : 115, height: compact ? 128 : 173)
                .clipShape(RoundedRectangle(cornerRadius: 11)).shadow(color: .black.opacity(0.53), radius: 13, y: 10).rotationEffect(.degrees(-3))
            VStack(alignment: .leading, spacing: 10) {
                Text("FROM YOUR COLLECTION").font(.app(size: 11)).tracking(0.77).foregroundStyle(theme.accent)
                Text(title.name).font(.app(size: 19.2, weight: .bold)).tracking(-0.5).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("random-picked-name")
                Text([title.year.map(String.init), title.categoryName].compactMap { $0 }.joined(separator: " · ")).font(.app(size: 13)).foregroundStyle(Color(themed: "#c5c0cf"))
                Text(title.status.capitalized).font(.app(size: 12)).foregroundStyle(theme.accent)
                    .padding(.horizontal, 9).padding(.vertical, 4).background(theme.accent.opacity(0.0784), in: Capsule()).overlay(Capsule().strokeBorder(theme.accent.opacity(0.2667)))
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, compact ? 12 : 18).padding(.vertical, compact ? 20 : 26).frame(minHeight: 240)
            .background {
                ZStack {
                    theme.pickBase
                    if let backdrop = title.backdrop { Artwork(path: backdrop).opacity(0.6) }
                    LinearGradient(colors: [theme.pickVeil, Color(themed: "#0a090df2")], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(colors: [Color(themed: "#08080d"), .clear], startPoint: .bottom, endPoint: .top)
                }.allowsHitTesting(false)
            }.clipShape(RoundedRectangle(cornerRadius: 17)).overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(HomeStyle.outline(0.125)))
    }
    private func choose() {
        guard !rolling else { return }
        #if DEBUG
        let sample = ProcessInfo.processInfo.arguments.contains("--ui-testing") ? 0.45 : Double.random(in: 0..<1)
        #else
        let sample = Double.random(in: 0..<1)
        #endif
        let next = RandomPick.choose(titles, previousID: selectedID, sample: sample)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.5)) { selectedID = next?.id; sequence += 1; rolling = next != nil }
    }
}

/// This is the actual rounded panel surface, with a heading for VoiceOver.
/// A non-element hosting-container group is promoted to the whole modal viewport by iOS.
/// Keeping the native surface as an element preserves its real rendered bounds without
/// overriding accessibility frames or hiding any of the SwiftUI action buttons.
private struct RandomPickSurface: UIViewRepresentable {
    let accent: UIColor
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isAccessibilityElement = true
        view.accessibilityLabel = "A little surprise"
        view.accessibilityTraits = .header
        view.accessibilityIdentifier = "random-pick-dialog"
        view.layer.cornerRadius = 26
        view.layer.borderWidth = 1
        view.backgroundColor = ThemeStore.current.native ? .secondarySystemGroupedBackground : UIColor(red: 13 / 255, green: 13 / 255, blue: 18 / 255, alpha: 1)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        view.layer.borderColor = accent.withAlphaComponent(0.3137).cgColor
    }
}
