import SwiftUI
import UIKit
import TwilDiaryCore

/// Only the small toolbar leaves observe scrolling. Keeping this reference in
/// the detail screen avoids invalidating every episode and cast cell per frame.
@MainActor @Observable final class CompactHeaderState {
    private(set) var progress: CGFloat = 0
    func update(_ value: CGFloat) {
        let next = value.isFinite ? min(1, max(0, value)) : 0
        guard next != progress else { return }
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { progress = next }
    }
}

/// Content-sized identity inside the system navigation bar. The system retains
/// Back/interactive transitions and owns safe-area geometry during scrolling.
struct CompactTitleNavigation: View {
    let name: String
    let poster: String?
    let state: CompactHeaderState
    /// The page's width: the title keeps clear of the bar's buttons on both sides (the bar gives a
    /// centre item all the width it asks for, so a long name ran under the ••• button).
    var pageWidth: CGFloat = 0
    private var progress: CGFloat { state.progress }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 8) {
            Artwork(path: poster, title: name, initialsOnly: false).frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 9))
            Text(name).font(.app(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.tail)
        }.frame(height: 28)
            .frame(maxWidth: pageWidth > 0 ? max(120, pageWidth - 160) : nil)
            .opacity(CompactHeaderTransition.toolbarOpacity(progress))
            .offset(y: reduceMotion ? 0 : (1 - progress) * 6)
            .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityIdentifier("compact-title-navigation")
            .accessibilityHidden(progress < 0.5)
    }
}

/// A page title that hands over to the heading as it scrolls under the bar (Explore, a person's
/// lists): the same scroll-linked fade and small lift as a title page's name, never a swap.
struct ScrollLinkedBarTitle: View {
    let resting: String
    let scrolled: String
    let state: CompactHeaderState
    /// The page's width. The title keeps clear of the bar's buttons, and its room is there from the
    /// start: the bar measures it once.
    let pageWidth: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let progress = state.progress
        ZStack {
            Color.clear.frame(width: max(120, pageWidth - 160), height: 28)
            Text(resting).opacity(Double(1 - progress)).offset(y: reduceMotion ? 0 : -progress * 6)
                .accessibilityHidden(progress >= 0.5)
            // Only once the heading reaches the bar: a bar doesn't honour accessibilityHidden, so the
            // invisible title was still there as a second heading.
            if progress > 0 {
                Text(scrolled).opacity(Double(progress)).offset(y: reduceMotion ? 0 : (1 - progress) * 6)
                    .accessibilityIdentifier("bar-scrolled-title")
            }
        }.font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1).truncationMode(.tail)
            .accessibilityAddTraits(.isHeader)
    }
    /// The browse title is fully visible once its large counterpart passes behind the bar.
    static func browseProgress(titleBottom: CGFloat, barBottom: CGFloat) -> CGFloat {
        guard titleBottom.isFinite, barBottom.isFinite else { return 0 }
        let progress = min(1, max(0, 1 - (titleBottom - barBottom) / 28))
        return (progress * 32).rounded() / 32
    }
    /// From the heading's bottom edge on screen: 0 while it's in view, 1 once it's under the bar.
    static func progress(headingBottom: CGFloat) -> CGFloat {
        guard headingBottom.isFinite else { return 0 }
        let value = min(1, max(0, (130 - headingBottom) / 70))
        return (value * 32).rounded() / 32
    }
}

/// Ignore the crossing band: toolbar layout and a reversing scroll must not
/// repeatedly insert/remove the title at the same single-pixel threshold.
enum CompactHeaderTransition {
    // Finish fading the artwork title before the toolbar title can appear.
    static func heroOpacity(_ progress: CGFloat) -> Double { Double(max(0, 1 - 2 * progress)) }
    static func toolbarOpacity(_ progress: CGFloat) -> Double { Double(max(0, 2 * progress - 1)) }

    static func progress(nameBottom: CGFloat) -> CGFloat {
        guard nameBottom.isFinite else { return 0 }
        // Fade over 80 points of real scroll. Quantization limits body work;
        // there is no animation repeatedly chasing a reversing finger.
        let value = min(1, max(0, (48 - nameBottom) / 80))
        return (value * 32).rounded() / 32
    }
}

struct CompactHeaderBackdrop: View {
    let state: CompactHeaderState
    let topInset: CGFloat
    var body: some View {
        FeatheredHeaderBackdrop(state: state, height: topInset).offset(y: -topInset)
    }
}

/// The title pages' one top-right button (owner's design): a 44 pt dark circle with three white
/// dots. Its menu holds everything else (Sentiments, Favourite, Queue, Notes, Files, Share, Trash).
struct TitleMoreButtonLabel: View {
    /// Title pages: clear Liquid Glass over the artwork (the owner's choice for this button).
    /// Elsewhere (glass: false): the dark round button.
    var glass = true
    var body: some View {
        let icon = Image(systemName: "ellipsis").font(.app(size: 17, weight: .bold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).contentShape(Circle())
        if glass {
            // In the bar, the system's glass (same as the back button) draws around it. White dots, and dark
            // ones where that glass turns light (over a pale picture they were white on white).
            Image(systemName: "ellipsis").font(.app(size: 17, weight: .bold)).foregroundStyle(HomeStyle.primary)
        } else {
            icon.background(Color(themed: "#2b2b30").opacity(0.94), in: Circle())
                .overlay(Circle().strokeBorder(HomeStyle.outline(0.14), lineWidth: 0.67))
        }
    }
}

/// "Share" in a title's menu: its TMDB page, or just its name when it has no TMDB id.
struct TitleShareItem: View {
    let name: String
    let kind: MediaKind
    let id: Int?
    var body: some View {
        if let id, id > 0, let url = URL(string: "https://www.themoviedb.org/\(kind == .tv ? "tv" : "movie")/\(id)") {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }.accessibilityIdentifier("title-share")
        } else {
            ShareLink(item: name) { Label("Share", systemImage: "square.and.arrow.up") }.accessibilityIdentifier("title-share")
        }
    }
}
