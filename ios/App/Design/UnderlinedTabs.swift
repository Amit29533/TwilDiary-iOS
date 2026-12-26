import SwiftUI

/// What a page shows, chosen from a row of words: the chosen one is lit, over a line (owner's choice for every page,
/// 25 Dec 2026, in place of four kinds of grey and blue boxes). Pills are left to filters and sorting.
struct UnderlinedTabs<Value: Hashable>: View {
    let tabs: [NativeSegment<Value>]
    @Binding var selection: Value
    /// Inside a page (a season's episodes, a chart's range): a size smaller than the page's own.
    var small = false
    /// Over a picture's colours: the other words brighter than on a plain page, to read on a pale one.
    var onPicture = false
    /// What a word offers when it's held (nothing, unless its page says so).
    var held: (Value) -> UnderlinedTabAction? = { _ in nil }
    @Namespace private var line
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size: CGFloat = small ? 15 : 17
        // Closer together where the row nearly fits (Search with its counts); past that (large text) it scrolls.
        ViewThatFits(in: .horizontal) {
            row(size: size, gap: small ? 20 : 24)
            row(size: 15, gap: 14)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) { row(size: size, gap: 24) }.scrollIndicators(.hidden).scrollClipDisabled(!small)
                    .onChange(of: selection, initial: true) { _, chosen in
                        if let tab = tabs.first(where: { $0.value == chosen }) { proxy.scrollTo(tab.id, anchor: .center) }
                    }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.12), value: selection)
            .haptic(.selection, trigger: selection)
    }
    func row(size: CGFloat, gap: CGFloat) -> some View {
        // (Made here, not in a ForEach's closure: see MadeView.)
        let words = tabs.map { MadeView($0.id, word($0, size: size, gap: gap)) }
        return HStack(spacing: 0) { eachMade(words) }.padding(.horizontal, -gap / 2)
    }
    private func word(_ tab: NativeSegment<Value>, size: CGFloat, gap: CGFloat) -> some View {
        let rest = onPicture ? HomeStyle.primary.opacity(0.82) : HomeStyle.secondary
        let on = tab.value == selection
        return Button { if !on { selection = tab.value } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(tab.title).font(.app(size: size, weight: .semibold)).foregroundStyle(on ? HomeStyle.primary : tab.dimmed ? HomeStyle.muted : rest)
                if let count = tab.count {
                    Text(count.formatted()).font(.app(size: size - 3, weight: .medium)).monospacedDigit().contentTransition(.numericText())
                        .foregroundStyle(tab.dimmed && !on ? HomeStyle.muted : HomeStyle.secondary)
                }
            }.lineLimit(1).fixedSize().padding(.vertical, 11).frame(minHeight: 44)
                .overlay(alignment: .bottom) {
                    if on { Capsule().fill(ThemeStore.accent).frame(height: 3).padding(.bottom, 2).matchedGeometryEffect(id: "line\(size)-\(gap)", in: line) }
                }
                // The room between the words is theirs to tap too.
                .padding(.horizontal, gap / 2).frame(minWidth: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).modifier(UnderlinedTabHeld(action: held(tab.value))).id(tab.id)
            .accessibilityLabel([tab.title, tab.count?.formatted()].compactMap { $0 }.joined(separator: " "))
            .accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier(tab.id)
    }
}

/// "Hide library", from a word that's held.
struct UnderlinedTabAction {
    let title: String
    let symbol: String
    let run: () -> Void
}
private struct UnderlinedTabHeld: ViewModifier {
    let action: UnderlinedTabAction?
    func body(content: Content) -> some View {
        if let action { content.contextMenu { Button(action.title, systemImage: action.symbol, action: action.run) } } else { content }
    }
}

extension View {
    /// Takes a tap in at least 44 points each way (Apple's least), in the room its smaller drawing had.
    func tapArea(_ width: CGFloat, _ height: CGFloat) -> some View {
        let across = max(0, 44 - width) / 2, down = max(0, 44 - height) / 2
        return frame(width: width + across * 2, height: height + down * 2).contentShape(Rectangle()).padding(.horizontal, -across).padding(.vertical, -down)
    }
}
