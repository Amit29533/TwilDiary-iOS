import SwiftUI

/// A `ForEach` for inside `ViewThatFits`. While a page animates, iOS may choose what fits on a thread of its own and asks
/// `ForEach` for its views there; a closure of ours (which belongs to the main thread) then stops the app. Here they're made
/// beforehand and only handed over. (A voice actor's page quit 7 times in 8: found 25 Dec 2026, and on any page with the
/// underlined words it could have.)
struct MadeView: Identifiable {
    let id: String
    let view: AnyView
    init(_ id: String, _ view: some View) { self.id = id; self.view = AnyView(view) }
}
nonisolated func eachMade(_ views: [MadeView]) -> some View { ForEach(views) { $0.view } }
