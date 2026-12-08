import SwiftUI
import RedpenBarCore

func reportMarkdown(_ line: String) -> AttributedString {
    var formatted = (try? AttributedString(markdown: line)) ?? AttributedString(line)
    formatted.link = nil
    return formatted
}

struct ReviewRow: View {
    let review: Review
    let expanded: Bool
    let previewing: Bool
    let showingDecision: Bool
    let keyboardTarget: Bool
    let onReviewDecision: () -> Void
    let onTapRow: () -> Void
    let onTogglePreview: () -> Void
    @EnvironmentObject var store: ReviewStore

    var accessibilitySummary: String {
        "\(projectDisplayName(review.project)) \(review.branch), \(review.findings?.high ?? 0) high and \(review.findings?.medium ?? 0) medium severity findings\(review.verificationAttention.map { ". \($0.label)" } ?? "")\(review.headline.map { ". \($0)" } ?? "")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // The summary line is a real button (plain-styled) so the row's
            // actions can be revealed from the keyboard and VoiceOver.
            Button(action: onTapRow) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: Space.s) {
                        // No project here: a review row only ever renders inside its
                        // own project group, whose header names it. The branch is
                        // what tells one row from another, so it leads.
                        Text(review.branch).font(.menuSubrowEmphasis)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: Space.m)
                        if let f = review.findings {
                            SeveritySummary(high: f.high, medium: f.medium)
                        }
                        sentMark
                        age
                    }
                    .frame(height: Metrics.reviewSummary)
                    if let attention = review.verificationAttention {
                        Text(attention.label).font(.menuMeta.weight(.medium)).foregroundStyle(Color.statusWarn)
                            .padding(.bottom, Space.xs)
                    }
                    if review.verificationAttention != .disputedHigh, let headline = review.headline {
                        Text(reportMarkdown(headline)).font(.menuMeta).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                            .padding(.bottom, Space.xs)
                            .help(headline)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Hides review actions" : "Shows review actions")

            if expanded {
                ActionBar(review: review, previewing: previewing && !showingDecision,
                          showingDecision: showingDecision, keyboardTarget: keyboardTarget,
                          onReviewDecision: onReviewDecision, onTogglePreview: onTogglePreview)
                if !details.isEmpty {
                    Text(details).font(.menuMeta).foregroundStyle(.tertiary)
                        .help(review.withheldFiles.isEmpty ? "" : "Withheld: " + review.withheldFiles.joined(separator: ", "))
                }
                if previewing {
                    ReviewPreview(review: review, showingDecision: showingDecision)
                        .id((showingDecision ? "decision:" : "preview:") + review.id)
                }
            }
        }
        .padding(.bottom, expanded ? Space.s : 0)
        .rowHoverHighlight()
    }

    /// Who reviewed it and what it covered, in one quiet line.
    private var details: String {
        var parts: [String] = []
        if let reviewer = review.routineReviewer {
            let name = reviewer == "mixed" ? "Codex and Claude" : reviewer.prefix(1).uppercased() + reviewer.dropFirst()
            parts.append(review.routineFallback ? "Reviewed by \(name) (Codex unavailable)" : "Reviewed by \(name)")
        }
        if review.securityReviewed { parts.append("security review") }
        if !review.withheldFiles.isEmpty {
            parts.append("\(review.withheldFiles.count) sensitive file\(review.withheldFiles.count == 1 ? "" : "s") withheld")
        }
        return parts.joined(separator: " · ")
    }

    /// When it was written. After a week it turns amber, as tidy expires
    /// unanswered reviews at 14 days.
    @ViewBuilder
    private var age: some View {
        let days = review.daysWaiting() ?? 0
        let stale = days >= 7
        HStack(spacing: Space.xxs) {
            if stale { Image(systemName: "clock").font(.system(size: 9)) }
            Text(shortTime(review.created)).monospacedDigit()
        }
        .font(.menuMeta)
        .foregroundStyle(stale ? AnyShapeStyle(Color.statusWarn) : AnyShapeStyle(.tertiary))
        .frame(minWidth: 56, alignment: .trailing)
        .help(stale ? "Waiting \(days) days · tidy archives it after 14 · \(fullTime(review.created))"
                    : fullTime(review.created))
    }

    /// A small mark for reviews already handed off; the detail is in the tooltip.
    @ViewBuilder
    private var sentMark: some View {
        if let record = store.dispatchRecords[review.url.path] {
            Image(systemName: "paperplane")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .help("\(record.displayLabel) \(relativeTime(record.at))")
                .accessibilityLabel("\(record.displayLabel) \(relativeTime(record.at))")
        }
    }
}

/// Scrollable inline preview of a review report, frontmatter stripped.
/// The bounded preview keeps the full report available through Open Report.
struct ReviewPreview: View {
    let review: Review
    let showingDecision: Bool
    @State private var text = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxs) {
                ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()),
                        id: \.offset) { _, line in
                    PreviewLine(line: String(line))
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.l)
        }
        .task(id: review) {
            let content = await Task.detached { [review, showingDecision] in
                showingDecision ? review.decisionText : review.previewText
            }.value
            if !Task.isCancelled { text = content ?? "Couldn’t read the review file." }
        }
        .frame(height: Metrics.preview)
        .background(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// One line of a report: headings stand out, findings lead with their
/// severity, lists get bullets and indented detail stays indented.
private struct PreviewLine: View {
    let line: String

    private var trimmed: String { line.trimmingCharacters(in: .whitespaces) }
    private var indent: CGFloat { CGFloat(line.prefix { $0 == " " }.count) * 4 }

    private static let severities: [(String, Color)] = [
        ("Critical", .sevHigh), ("High", .sevHigh), ("Medium", .sevMedium), ("Low", .secondary),
    ]

    var body: some View {
        if trimmed.isEmpty {
            Spacer().frame(height: Space.s)
        } else if trimmed.hasPrefix("#") {
            inline(String(trimmed.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                .font(.menuSubrowEmphasis)
                .padding(.top, Space.s)
        } else if let severity = Self.severities.first(where: { trimmed.hasPrefix($0.0 + " [") }) {
            // Markdown parsing trims leading spaces, so the gap after the word is added here.
            (Text(severity.0 + " ").foregroundColor(severity.1) + inline(String(trimmed.dropFirst(severity.0.count + 1))))
                .font(.menuMeta.weight(.medium))
                .padding(.top, Space.xs)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text("•")
                inline(String(trimmed.dropFirst(2)))
            }
            .font(.menuMeta)
            .padding(.leading, indent)
        } else {
            inline(trimmed).font(.menuMeta).padding(.leading, indent)
        }
    }

    /// Bold, italic and code within the line.
    private func inline(_ s: String) -> Text {
        Text(reportMarkdown(s))
    }
}
