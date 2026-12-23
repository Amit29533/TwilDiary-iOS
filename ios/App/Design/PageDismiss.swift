import SwiftUI

/// SwiftUI hands out a new `dismiss` at every step of a push or a pop, and whatever reads it is drawn
/// again each time. A long page that read it was rebuilt whole four times while it opened and three
/// while it closed. So a page raises a flag instead, and this small modifier, which costs nothing to
/// redraw, is the one that reads `dismiss`.
private struct PageDismiss: ViewModifier {
    @Binding var leaving: Bool
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        content.onChange(of: leaving) { _, now in
            guard now else { return }
            leaving = false
            dismiss()
        }
    }
}

extension View {
    /// Closes this page once `leaving` turns true (instead of the page reading `\.dismiss` itself).
    func dismisses(when leaving: Binding<Bool>) -> some View { modifier(PageDismiss(leaving: leaving)) }
}
