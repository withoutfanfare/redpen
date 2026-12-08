import SwiftUI
import AppKit
import RedpenBarCore

/// A disputed finding opens for inspection before the default hand-off is offered.
struct ActionBar: View {
    let review: Review
    let previewing: Bool
    let showingDecision: Bool
    let keyboardTarget: Bool
    let onReviewDecision: () -> Void
    let onTogglePreview: () -> Void
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        HStack(spacing: Space.xs) {
            if review.verificationAttention == .disputedHigh {
                Button("Review Decision", action: onReviewDecision)
                    .font(.menuAction).buttonStyle(MenuButtonStyle(kind: .prominent, keyboardTarget: keyboardTarget))
                if showingDecision { handoffButton }
            } else {
                handoffButton
            }
            Button(action: onTogglePreview) {
                Text(previewing ? "Hide Preview" : "Preview").font(.menuAction)
            }
            .buttonStyle(.menuFilled)
            .help(previewing ? "Hide the report" : "Read the report here")
            Button { Task { await store.archive(review) } } label: {
                Text("Dismiss").font(.menuAction)
            }
            .buttonStyle(.menuFilled)
            .help("Move this review to History. You can undo the dismissal.")
            Spacer(minLength: Space.s)
            OverflowMenu(label: "More for this review") {
                if review.verificationAttention != .disputedHigh || showingDecision {
                    handoffChoices
                    CopyFixPromptAction(reviews: [review])
                    Divider()
                }
                ShowInFinderAction(url: review.url)
                Button("Open Report") { NSWorkspace.shared.open(review.url) }
                Button("Copy Report Path") {
                    let copied = TerminalLauncher.copy(review.url.path)
                    store.post(copied ? "Report path copied" : "Couldn’t copy to the clipboard", ok: copied)
                }
            }
        }
    }

    private var handoffButton: some View {
        let h = store.handoffSettings
        let sent = store.isWithAgent(review)
        return Button {
            handOff(backend: h.backend, delivery: h.delivery, again: sent)
        } label: {
            Text(sent ? "Hand Off Again" : "Hand Off").font(.menuAction)
        }
        .buttonStyle(MenuButtonStyle(kind: showingDecision ? .filled : .prominent, keyboardTarget: keyboardTarget && !showingDecision))
        .help("Send to \(h.backend.name) — \(h.delivery == .copy ? "copies a command to paste" : "opens \(h.terminal.displayName)")")
    }

    /// Overrides for one dispatch: any assistant, either delivery.
    @ViewBuilder
    private var handoffChoices: some View {
        let h = store.handoffSettings
        Menu("Hand Off With") {
            ForEach(h.backends) { b in
                Menu(b.name) {
                    Button("Copy Command") { handOff(backend: b, delivery: .copy, again: true) }
                    Button("Open in Terminal") { handOff(backend: b, delivery: .terminal, again: true) }
                }
            }
        }
    }

    private func handOff(backend: Backend, delivery: Delivery, again: Bool = false) {
        Task { await store.handoff(reviews: [review], backend: backend, delivery: delivery, again: again) }
    }
}

struct ShowInFinderAction: View {
    let url: URL
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        Button("Show in Finder") {
            if !NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "") {
                store.post("Finder couldn’t show this review file.", ok: false)
            }
        }
    }
}
