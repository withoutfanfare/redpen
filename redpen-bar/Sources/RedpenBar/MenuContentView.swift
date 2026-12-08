import SwiftUI
import AppKit
import UserNotifications
import RedpenBarCore

private let expandedProjectsKey = "expandedProjectKeys"

/// The whole panel: a fixed header, one scrolling list and a transient notice.
/// Everything the user must act on is in the list; everything else sits behind
/// an overflow menu, so the panel stays calm until something needs them.
struct MenuContentView: View {
    var checkout: String? = nil
    var waitingWindow = false
    var openAllWaiting: (() -> Void)?
    @EnvironmentObject var store: ReviewStore
    @State private var expandedID: String?
    // Review whose inline report preview is open (at most one at a time,
    // matching expandedID — the preview only renders inside an expanded row).
    @State private var previewID: String?
    @State private var decisionID: String?
    // Which project groups are expanded. Persisted as a raw [String] of project
    // keys so state survives menu opens and app restarts; stale keys (projects
    // with no waiting reviews) are simply never rendered, so no pruning needed.
    @State private var expandedProjects: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: expandedProjectsKey) ?? [])
    @State private var waitingQuery = ""
    @FocusState private var searchingWaiting: Bool
    @State private var historyQuery = ""
    @FocusState private var searchingHistory: Bool
    @State private var showHistory = false
    @State private var showSent = false
    @State private var listHeight: CGFloat = 240
    @FocusState private var focused: Bool

    private var waiting: [Review] { store.reviews(in: .waitingForYou, checkout: checkout) }
    private var searchTerm: String { waitingQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var unsent: [Review] { store.waitingForYou(checkout: checkout, matching: searchTerm) }
    private var sent: [Review] { waiting.filter { store.isWithAgent($0) } }
    private var inProgress: [Review] { store.reviews(in: .inProgress) }
    private var queued: [Review] { store.reviews(in: .queued).sorted { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) } }
    private var deferred: [Review] { store.reviews(in: .deferred).sorted { ($0.eligibleAfter ?? .distantFuture) < ($1.eligibleAfter ?? .distantFuture) } }
    private var failed: [Review] { store.reviews(in: .failed).sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let checkout {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let openAllWaiting {
                        Button("Show All Waiting Reviews", action: openAllWaiting)
                    }
                    Text(verbatim: checkout).font(.menuMeta).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l).padding(.top, Space.s)
            } else if !waitingWindow {
                header
            }
            if waitingWindow {
                HStack {
                    Button { searchingWaiting = true } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(.plain).keyboardShortcut("f").accessibilityLabel("Find waiting reviews")
                    TextField("Search by project, branch or finding", text: $waitingQuery)
                        .textFieldStyle(.plain).focused($searchingWaiting)
                        .accessibilityLabel("Search waiting reviews")
                        .onSubmit { focused = true }
                    if !waitingQuery.isEmpty {
                        Button("Clear search") { waitingQuery = ""; searchingWaiting = true }
                            .buttonStyle(.borderless)
                    }
                    AppMenu(openAllWaiting: nil)
                }
                .padding(.horizontal, Space.l).padding(.vertical, Space.s)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if !waitingWindow { list }
                        else if unsent.isEmpty {
                            Text(searchTerm.isEmpty
                                 ? (checkout == nil ? "No reviews waiting." : "No reviews waiting for this checkout.")
                                 : "No matching waiting reviews.").padding()
                        }
                        else { waitingSection }
                    }
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: ListHeightKey.self, value: geometry.size.height)
                        })
                }
                .frame(height: waitingWindow ? nil : min(listHeight, Metrics.maxListHeight))
                .onPreferenceChange(ListHeightKey.self) { listHeight = $0 }
                .onChange(of: decisionID) { _, id in
                    if let id { proxy.scrollTo("decision:" + id, anchor: .center) }
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onKeyPress(keys: [.upArrow, .downArrow, .return, .space]) { press in
                    handleKey(press.key, proxy: proxy)
                }
            }
            if let notice = store.notice {
                NoticeBar(notice: notice).id(notice)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: waitingWindow ? nil : Metrics.panelWidth)
        .animation(.easeOut(duration: 0.18), value: store.notice)
        .background { if !waitingWindow { PanelSizer() } }
        .onAppear {
            if checkout != nil { expandedProjects.formUnion(unsent.map(\.project)) }
        }
        .onChange(of: searchTerm) { _, _ in
            expandedID = nil
            previewID = nil
            decisionID = nil
        }
        // If the window is ever taller than the content, keep the content at
        // the top rather than centred with a gap above it.
        .frame(maxHeight: .infinity, alignment: .top)
        // Take the keyboard each time the panel opens, so the arrows work at once.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if !searchingHistory && !searchingWaiting { focused = true }
        }
    }

    // MARK: - Keyboard

    /// Up and down step through the reviews still to do, opening each one's
    /// project. Return takes the row’s primary action and Space previews the report.
    private func handleKey(_ key: KeyEquivalent, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !searchingHistory && !searchingWaiting else { return .ignored }
        let order = ReviewGrouping.byProject(unsent).flatMap { group in group.reviews.map { (group.project, $0) } }
        let current = order.firstIndex { $0.1.id == expandedID }
        switch key {
        case .upArrow, .downArrow:
            guard !order.isEmpty else { return .ignored }
            let step = key == .downArrow ? 1 : -1
            let index = current.map { min(max($0 + step, 0), order.count - 1) } ?? (step > 0 ? 0 : order.count - 1)
            let (project, review) = order[index]
            withAnimation(.easeOut(duration: 0.15)) {
                if searchTerm.isEmpty && !expandedProjects.contains(project) { toggle(project) }
                expandedID = review.id
                previewID = nil
                decisionID = nil
            }
            proxy.scrollTo(review.id)
            return .handled
        case .return:
            guard let review = current.map({ order[$0].1 }) else { return .ignored }
            if review.verificationAttention == .disputedHigh {
                openDecision(review)
                return .handled
            }
            let h = store.handoffSettings
            Task { await store.handoff(reviews: [review], backend: h.backend, delivery: h.delivery) }
            return .handled
        case .space:
            guard let review = current.map({ order[$0].1 }) else { return .ignored }
            togglePreview(review)
            return .handled
        default:
            return .ignored
        }
    }

    private func openDecision(_ review: Review) {
        decisionID = review.id
        previewID = review.id
    }

    private func togglePreview(_ review: Review) {
        previewID = previewID == review.id && decisionID == nil ? nil : review.id
        decisionID = nil
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text("RedPen").font(.menuTitle)
                Text(statusLine).font(.menuMeta).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Space.m)
            if store.isHandingOff || store.isWorking || store.isTidying || !store.consolidatingProjects.isEmpty {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Working")
            }
            AppMenu(openAllWaiting: openAllWaiting)
        }
        .padding(.horizontal, Space.l + Space.xs)
        .padding(.top, Space.l)
        .padding(.bottom, Space.s)
    }

    private var statusLine: String {
        var parts: [String] = []
        if !unsent.isEmpty { parts.append("\(unsent.count) waiting") }
        if !sent.isEmpty { parts.append("\(sent.count) handed off") }
        if !inProgress.isEmpty { parts.append("\(inProgress.count) reviewing") }
        if !queued.isEmpty { parts.append("\(queued.count) ready") }
        if !deferred.isEmpty { parts.append("\(deferred.count) cooling down") }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return store.idleStatusLine
    }

    // MARK: - List

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            let captures = store.captureDiagnostics
            let idle = waiting.isEmpty && inProgress.isEmpty && queued.isEmpty && deferred.isEmpty && failed.isEmpty
            if !captures.isEmpty {
                CaptureBanner(entries: captures)
            }
            if let attention = store.healthAttention {
                if idle {
                    VStack(alignment: .leading, spacing: Space.s) {
                        ForEach(attention.lines, id: \.self) { line in
                            Text(line).font(.menuSubrow).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(Space.l)
                } else if captures.isEmpty {
                    HealthBanner(attention: attention)
                }
            } else if idle && captures.isEmpty && store.health?.status == "ready_idle" {
                EmptyState()
            }
            if !unsent.isEmpty { waitingSection }
            if !sent.isEmpty { sentSection }
            if !inProgress.isEmpty || !queued.isEmpty || !deferred.isEmpty { activitySection }
            if !failed.isEmpty { failedSection }
            if store.reviews.contains(where: { $0.stage == .implemented }) { historySection }
        }
        .padding(.horizontal, Space.s)
        .padding(.bottom, Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waitingSection: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            SectionTitle(title: "Waiting for you", count: unsent.count)
            projectGroups(unsent, handedOff: false)
        }
    }

    /// Reviews already with an agent: kept out of the to-do list, one click away.
    private var sentSection: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showSent.toggle() }
            } label: {
                HStack(spacing: Space.s) {
                    Text("Handed off").font(.menuSection).foregroundStyle(.secondary)
                    Text("\(sent.count)").font(.menuMeta).monospacedDigit().foregroundStyle(.tertiary)
                    Disclosure(expanded: showSent)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Space.rowInset)
            .padding(.top, Space.l)
            .padding(.bottom, Space.xs)
            .accessibilityLabel("Handed off, \(sent.count)")
            .accessibilityValue(showSent ? "Expanded" : "Collapsed")
            if showSent {
                // Own keys, so opening a project here doesn't open it above too.
                projectGroups(sent, handedOff: true)
            }
        }
    }

    @ViewBuilder
    private func projectGroups(_ reviews: [Review], handedOff: Bool) -> some View {
        ForEach(ReviewGrouping.byProject(reviews)) { group in
            let key = handedOff ? "sent:" + group.project : group.project
            if searchTerm.isEmpty {
                ProjectRow(group: group, handedOff: handedOff,
                           expanded: expandedProjects.contains(key),
                           onToggle: { toggle(key) }, checkoutScoped: checkout != nil)
            } else {
                SectionTitle(title: projectDisplayName(group.project), count: group.reviews.count)
            }
            if !searchTerm.isEmpty || expandedProjects.contains(key) {
                ForEach(group.reviews) { review in
                    ReviewRow(review: review,
                              expanded: expandedID == review.id,
                              previewing: previewID == review.id,
                              showingDecision: decisionID == review.id,
                              keyboardTarget: focused && !handedOff && expandedID == review.id,
                              onReviewDecision: { openDecision(review) },
                              onTapRow: {
                                  withAnimation(.easeOut(duration: 0.15)) {
                                      expandedID = expandedID == review.id ? nil : review.id
                                      if expandedID != previewID {
                                          previewID = nil
                                          decisionID = nil
                                      }
                                  }
                              },
                              onTogglePreview: { togglePreview(review) })
                        .padding(.leading, Space.childIndent)
                        .id(review.id)
                }
            }
        }
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            SectionTitle(title: "Review queue", count: inProgress.count + queued.count + deferred.count)
            ForEach(inProgress + queued + deferred) { ActivityRow(review: $0) }
        }
    }

    private var failedSection: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            SectionTitle(title: "Failed", count: failed.count)
            ForEach(failed) { FailedRow(review: $0) }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: Metrics.rowGap) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { showHistory.toggle() }
            } label: {
                HStack(spacing: Space.s) {
                    Text("History").font(.menuSection).foregroundStyle(.secondary)
                    Disclosure(expanded: showHistory)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Space.rowInset)
            .padding(.top, Space.l)
            .padding(.bottom, Space.xs)
            .accessibilityLabel("History")
            .accessibilityValue(showHistory ? "Expanded" : "Collapsed")
            if showHistory {
                TextField("Search by project or branch", text: $historyQuery)
                    .focused($searchingHistory)
                    .accessibilityLabel("Search history by project or branch")
                    .padding(.horizontal, Space.rowInset)
                let results = store.history(matching: historyQuery)
                if results.isEmpty {
                    Text("No matching reviews").font(.menuMeta).padding(.horizontal, Space.rowInset)
                }
                LazyVStack(spacing: Metrics.rowGap) {
                    ForEach(results) { HistoryRow(review: $0) }
                }
            }
        }
    }

    private func toggle(_ key: String) {
        withAnimation(.easeOut(duration: 0.15)) {
            if expandedProjects.contains(key) { expandedProjects.remove(key) }
            else { expandedProjects.insert(key) }
        }
        UserDefaults.standard.set(Array(expandedProjects), forKey: expandedProjectsKey)
    }
}

/// The panel's window grows with its content but never shrinks back on its
/// own, so closing a section left the content centred in an oversized window,
/// well below the menu bar. This sizes the window to the content every time
/// the content changes, hanging from just below the status item.
private struct PanelSizer: NSViewRepresentable {
    func makeNSView(context: Context) -> SizerView { SizerView() }
    func updateNSView(_ view: SizerView, context: Context) {}

    /// As a background, this view is laid out at exactly the content's size,
    /// so its own height is the height the window should have.
    final class SizerView: NSView {
        private var observers: [NSObjectProtocol] = []
        private var fitting = false
        private var contentHeight: CGFloat { frame.height }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize.height != frame.height
            super.setFrameSize(newSize)
            if changed { fit() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification] {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main) { [weak self] _ in self?.fit() })
            }
            fit()
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        private func fit() {
            guard !fitting, let window, window.isVisible, contentHeight > 0 else { return }
            let target = PanelGeometry.frame(for: window, contentHeight: contentHeight,
                                             top: PanelGeometry.menuBarBottom(for: window))
            guard abs(target.minY - window.frame.minY) > 0.5
                    || abs(target.height - window.frame.height) > 0.5 else { return }
            fitting = true
            window.setFrame(target, display: true)
            fitting = false
        }
    }
}

enum PanelGeometry {
    /// Space between the menu bar and the panel, as system menu bar panels leave.
    static let gap: CGFloat = 4

    /// A window frame whose content is exactly `contentHeight` tall and whose
    /// top edge sits at `top`, keeping the window's current x and width.
    static func frame(for window: NSWindow, contentHeight: CGFloat, top: CGFloat) -> NSRect {
        let height = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 1, height: contentHeight)).height
        return NSRect(x: window.frame.minX, y: top - height, width: window.frame.width, height: height)
    }

    /// Where the panel's top belongs: just below the status item's own window,
    /// which also holds when the menu bar auto-hides; else below the menu bar.
    static func menuBarBottom(for window: NSWindow) -> CGFloat {
        let statusBar = NSApp.windows.first {
            $0 !== window && String(describing: type(of: $0)).contains("StatusBarWindow")
        }
        if let statusBar { return statusBar.frame.minY - gap }
        return ((window.screen ?? NSScreen.main)?.visibleFrame.maxY ?? window.frame.maxY) - gap
    }
}

private struct ListHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - App menu

/// Housekeeping and app-level commands. None of them is needed day to day, so
/// they live behind one control instead of a row of footer buttons.
private struct AppMenu: View {
    let openAllWaiting: (() -> Void)?
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        OverflowMenu(label: "RedPen menu") {
            if let openAllWaiting {
                Button("Open Waiting Reviews", action: openAllWaiting)
            }
            Button("Statistics…") { StatisticsWindow.show(store: store) }
            Button("Refresh") { Task { await store.refresh() } }
                .keyboardShortcut("r")
            Button(store.isTidying ? "Tidying…" : "Tidy Up Old Reviews") { store.runTidy() }
                .disabled(store.isTidying)
                .help("Archive reviews older than 14 days and clear spent files")
            if store.canUndoArchive {
                Button("Undo Dismiss") { Task { await store.undoArchive() } }
                    .keyboardShortcut("z")
            }
            Divider()
            if !store.pausedProjects.isEmpty {
                Menu("Resume Project Reviews") {
                    ForEach(store.pausedProjects.sorted(), id: \.self) { project in
                        Button(project) { store.setPaused(false, project: project) }
                    }
                }
            }
            LeaseAlertMenu(alerts: store.leaseAlerts)
            Button("Settings…") { SettingsWindowController.shared.show(reviewStore: store) }
                .keyboardShortcut(",")
            Button("Quit RedPen") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

// MARK: - Banners

/// Capture problems in plain words, grouped per project. Collapsed to one line
/// by default; the detail is one click away rather than always on screen.
struct CaptureBanner: View {
    let entries: [CaptureDiagnostic]
    @EnvironmentObject var store: ReviewStore
    @State var expanded = false

    private var title: String {
        let projects = Set(entries.compactMap(\.project))
        if projects.count > 1 { return "Couldn’t capture changes in \(projects.count) projects" }
        if let project = projects.first, projects.count == entries.count { return "Couldn’t capture \(project)" }
        return entries.count == 1 ? "A change couldn’t be captured" : "\(entries.count) changes couldn’t be captured"
    }

    var body: some View {
        Banner(title: title, expanded: $expanded) {
            Button("Clear") { Task { await store.clearHookErrors() } }
                .font(.menuMeta).buttonStyle(.menuQuiet)
                .help("Clear these messages. Failed reviews stay available to retry.")
        } detail: {
            ForEach(entries.prefix(6)) { entry in
                VStack(alignment: .leading, spacing: Space.xxs) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        if let project = entry.project {
                            Text(project).fontWeight(.medium)
                        }
                        Text(entry.title).foregroundStyle(.secondary)
                        Spacer(minLength: Space.s)
                        Text(entry.count > 1 ? "\(entry.count)× · \(shortTime(entry.date))" : shortTime(entry.date))
                            .foregroundStyle(.tertiary).monospacedDigit()
                    }
                    if let advice = entry.advice {
                        Text(advice).foregroundStyle(.tertiary)
                    }
                }
                .font(.menuMeta)
                .fixedSize(horizontal: false, vertical: true)
                .help(entry.checkout ?? "")
            }
            if entries.count > 6 {
                Text("and \(entries.count - 6) more").font(.menuMeta).foregroundStyle(.tertiary)
            }
        }
    }
}

private struct HealthBanner: View {
    let attention: HealthAttention
    @State private var expanded = false

    var body: some View {
        Banner(title: attention.title, expanded: $expanded) {
            EmptyView()
        } detail: {
            ForEach(attention.lines, id: \.self) { line in
                Text(line).font(.menuMeta).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }
}

/// A single softly tinted callout: one line of what is wrong, detail on demand.
private struct Banner<Action: View, Detail: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder var action: () -> Action
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    HStack(spacing: Space.s) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.statusWarn)
                        Text(title).font(.menuSubrowEmphasis).lineLimit(1)
                        Disclosure(expanded: expanded)
                        Spacer(minLength: Space.s)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hides details" : "Shows details")
                action()
            }
            if expanded {
                VStack(alignment: .leading, spacing: Space.s) { detail() }
                    .padding(.leading, Space.xl + Space.xs)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background(RoundedRectangle(cornerRadius: Metrics.corner + 2, style: .continuous)
            .fill(Color.statusWarn.opacity(0.10)))
        .padding(.top, Space.xs)
        .padding(.bottom, Space.xs)
    }
}

// MARK: - Empty state

struct EmptyState: View {
    var body: some View {
        VStack(spacing: Space.s) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Nothing to review").font(.menuSubrowEmphasis)
            Text("Reviews of your coding sessions will appear here.")
                .font(.menuMeta).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.xxl + Space.s)
    }
}

// MARK: - Rows

/// The chevron that opens a group. Fixed width so every name starts on the
/// same left edge whether its group is open or closed.
struct Disclosure: View {
    let expanded: Bool
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(expanded ? 90 : 0))
            .frame(width: 10, alignment: .center)
            .animation(.easeOut(duration: 0.15), value: expanded)
    }
}

/// One project: name, count and findings, with every project-level action in
/// its overflow menu.
struct ProjectRow: View {
    let group: ProjectGroup
    let handedOff: Bool
    let expanded: Bool
    let onToggle: () -> Void
    var checkoutScoped = false
    @EnvironmentObject var store: ReviewStore
    @State private var hovering = false

    @State private var leaseCheck = 0
    private var menuID: String { "project-actions-\(handedOff)-\(group.project)" }

    private var name: String { projectDisplayName(group.project) }

    var accessibilitySummary: String {
        "\(name), \(group.reviews.count) \(handedOff ? "handed off" : "waiting"), \(group.rollup.high) high and \(group.rollup.medium) medium severity findings"
    }

    private var folders: [String] {
        Array(Set(group.reviews.map { $0.resolvedCwd() })).sorted()
    }

    /// A disputed High waits for its Review Decision, opened from its own row.
    private var ready: [Review] { group.reviews.filter { $0.verificationAttention != .disputedHigh } }

    func handoffTitle(records: [String: DispatchRecord], backend: Backend) -> String {
        let held = group.reviews.count - ready.count
        let note = held > 0 ? " (\(held) Disputed Held Back)" : ""
        if handedOff { return held > 0 ? "Hand Off Again" + note : "Hand Off All Again" }
        let count = ready.filter { records[$0.url.path]?.isWithAgent != true }.count
        let amount = count == 1 ? "Review" : "\(count) Reviews"
        return "Hand Off \(amount) to \(backend.name)" + note
    }

    private var canConsolidate: Bool {
        // Consolidation runs across the whole project, including other checkouts.
        !checkoutScoped && ReviewGrouping.canConsolidate(group.reviews, sentPaths: Set(store.dispatchRecords.keys))
    }

    var body: some View {
        HStack(spacing: Space.s) {
            // The name is the expand-collapse control — a real button so it
            // works from the keyboard and VoiceOver. The overflow menu stays
            // outside it so no control nests inside another.
            Button(action: onToggle) {
                HStack(spacing: Space.s) {
                    Disclosure(expanded: expanded)
                    Text(name).font(.menuRowEmphasis).lineLimit(1).truncationMode(.middle)
                    Text("\(group.reviews.count)").font(.menuMeta).monospacedDigit()
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: Space.m)
                    SeveritySummary(high: group.rollup.high, medium: group.rollup.medium)
                }
                .frame(height: Metrics.headerRow)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(group.project)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Collapses reviews" : "Expands reviews")

            OverflowMenu(label: "Actions for \(name)") { menuItems }
        }
        .padding(.horizontal, Space.rowInset)
        .background(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
            .fill(Color.primary.opacity(hovering ? 0.06 : 0)))
        // SwiftUI keeps the native menu alive between openings, so onAppear alone would keep an old holder.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { notification in
            guard let menu = notification.object as? NSMenu,
                  menu.items.contains(where: { $0.accessibilityIdentifier() == menuID }) else { return }
            leaseCheck += 1
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder
    private var menuItems: some View {
        let h = store.handoffSettings
        let checkouts = folders
        let prompts = HandoffPrompt.perCheckout(ready, implementedDir: store.reportImplementedDir.path)
        ForEach(checkouts, id: \.self) { cwd in
            let branches = HandoffPrompt.branchLabel(for: group.reviews.filter { $0.resolvedCwd() == cwd })
            if checkouts.count > 1 { Text(verbatim: "\(branches) · \(cwd)") }
            ProjectLeaseItem(cwd: cwd, branches: branches, refresh: leaseCheck, prompt: prompts.first { $0.cwd == cwd })
        }
        Divider()
        let title = handoffTitle(records: store.dispatchRecords, backend: h.backend)
        if prompts.count > 1 && (h.delivery == .copy || h.terminal == .warp) {
            handoffChoices(title, prompts: prompts, backend: h.backend, delivery: h.delivery)
                .accessibilityIdentifier(menuID)
        } else {
            Button(title) {
                Task { await store.handoff(reviews: ready, backend: h.backend, delivery: h.delivery, again: handedOff) }
            }
            .disabled(ready.isEmpty)
            .accessibilityIdentifier(menuID)
        }
        if prompts.count > 1 && h.delivery == .terminal && h.terminal != .warp {
            handoffChoices("Copy Command for Checkout", prompts: prompts, backend: h.backend, delivery: .copy)
        }
        if !ready.isEmpty { CopyFixPromptAction(reviews: ready) }
        CaptureNowAction(reviews: group.reviews)
        if canConsolidate {
            Button(store.consolidatingProjects.contains(group.project) ? "Consolidating…" : "Consolidate Reviews") {
                consolidate()
            }
            .disabled(!store.consolidatingProjects.isEmpty)
        }
        PauseProjectAction(project: group.project)
        if !handedOff {
            Button("Dismiss All") { Task { await store.dismissAll(in: group) } }
        }
        Divider()
        Button("Open in \(h.terminal.displayName)") { Task { await openFolders(in: h.terminal) } }
        Button(folders.count == 1 ? "Copy Folder Path" : "Copy Folder Paths") {
            let copied = TerminalLauncher.copy(folders.joined(separator: "\n"))
            store.post(copied ? (folders.count == 1 ? "Path copied" : "Paths copied")
                              : "Couldn’t copy to the clipboard", ok: copied)
        }
    }

    private func handoffChoices(_ title: String, prompts: [HandoffPrompt], backend: Backend, delivery: Delivery) -> some View {
        Menu(title) {
            ForEach(prompts) { prompt in
                Button("\(prompt.branches) · \(prompt.cwd)") {
                    let selected = ready.filter { prompt.reviewPaths.contains($0.url.path) }
                    Task { await store.handoff(reviews: selected, backend: backend, delivery: delivery, again: handedOff) }
                }
            }
        }
    }

    private func consolidate() {
        Task {
            guard let result = await store.consolidate(group: group) else { return }
            if result.succeeded {
                store.post(result.output.contains("nothing to consolidate")
                           ? "Nothing to consolidate in \(name)" : "Consolidated \(name)", ok: true)
            } else {
                store.post("Couldn’t consolidate \(name) · \(result.conciseOutput ?? result.detail)", ok: false)
            }
        }
    }

    private func openFolders(in terminal: TerminalKind) async {
        var outcomes: [FolderOutcome] = []
        for folder in folders { outcomes.append(await TerminalLauncher.openFolder(path: folder, terminal: terminal)) }
        if folders.count > 1, !outcomes.contains(.terminalFailed) {
            store.post("Opened \(folders.count) folders", ok: true)
            return
        }
        let confirmation = (outcomes.first(where: { $0 == .terminalFailed }) ?? outcomes.first ?? .copiedPath).confirmation
        store.post(confirmation.text, ok: confirmation.ok)
    }
}

private struct ProjectLeaseItem: View {
    let cwd: String
    let branches: String
    let refresh: Int
    let prompt: HandoffPrompt?
    @EnvironmentObject var store: ReviewStore
    @State private var lease: WorktreeLease?

    var body: some View {
        Text(verbatim: lease?.summary ?? "Checking worktree lease…")
            .task(id: refresh) {
                guard refresh > 0 else { return }
                lease = nil
                let result = await TerminalLauncher.worktreeLease(for: cwd)
                if !Task.isCancelled { lease = result }
            }
        if case .held = lease {
            LeaseWatchAction(cwd: cwd, branches: branches, alerts: store.leaseAlerts)
        }
        if case let .held(owner, _) = lease, owner.canOpenLocally, let prompt {
            Button("Copy Fix Prompt and Open Session · \(prompt.branches)") {
                Task {
                    let notice = await LeaseSessionOpener.copyAndOpen(prompt, owner: owner)
                    store.post(notice.text, ok: notice.ok)
                }
            }
        }
    }
}

private struct PauseProjectAction: View {
    let project: String
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        let paused = store.pausedProjects.contains(project)
        Button(paused ? "Resume Project Reviews" : "Pause Project Reviews") {
            store.setPaused(!paused, project: project)
        }
    }
}

private struct LeaseWatchAction: View {
    let cwd: String
    let branches: String
    @ObservedObject var alerts: LeaseAlerts
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        let watching = alerts.watched.contains(cwd)
        Button((watching ? "Cancel Lease Alert" : "Notify When Checkout Is Free") + " · " + branches) {
            if watching { alerts.setWatched(cwd, false) }
            else {
                Task {
                    if (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true {
                        alerts.setWatched(cwd, true)
                        store.post("Watching the lease for \(projectDisplayName(cwd))", ok: true)
                    } else {
                        store.post("Allow RedPen notifications in System Settings to receive lease alerts.", ok: false)
                    }
                }
            }
        }
    }
}

private struct LeaseAlertMenu: View {
    @ObservedObject var alerts: LeaseAlerts

    var body: some View {
        if !alerts.watched.isEmpty {
            Menu("Cancel Lease Alert") {
                if let problem = alerts.deliveryProblem { Text(problem) }
                ForEach(alerts.watched.sorted(), id: \.self) { cwd in
                    Button(cwd) { alerts.setWatched(cwd, false) }
                }
            }
        }
    }
}

/// A review being worked on now, or waiting its turn.
private struct ActivityRow: View {
    @EnvironmentObject var store: ReviewStore
    let review: Review

    private var status: String {
        if review.stage == .inProgress { return "Reviewing" }
        if review.stage == .deferred {
            guard let eligible = review.eligibleAfter else { return "Cooling down" }
            return eligible > Date() ? "Eligible at \(shortTime(eligible))" : "Awaiting queue check"
        }
        return "Ready"
    }

    var body: some View {
        HStack(spacing: Space.s) {
            Group {
                if review.stage == .inProgress {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: 10)
            Text(projectDisplayName(review.project)).font(.menuSubrowEmphasis).lineLimit(1)
            Text(review.branch).font(.menuSubrow).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Space.m)
            Text(status)
                .font(.menuMeta).foregroundStyle(.tertiary)
            if review.stage == .deferred {
                Button("Review Now") { Task { await store.captureNow(review: review) } }
                    .controlSize(.small)
                    .disabled(store.isWorking)
                    .help("Skip the cooldown for this checkout")
            }
        }
        .frame(height: Metrics.reviewSummary)
        .padding(.horizontal, Space.rowInset)
        .help("\(review.cwd) · \(fullTime(review.created))")
        .accessibilityElement(children: .contain)
    }
}

/// A failed review: what failed, why, and a direct Retry. Rarer actions sit in
/// the overflow menu.
private struct FailedRow: View {
    let review: Review
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color.statusWarn)
                .frame(width: 10)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(spacing: Space.s) {
                    Text(projectDisplayName(review.project)).font(.menuSubrowEmphasis).lineLimit(1)
                    Text(review.branch).font(.menuSubrow).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let reason = review.failureReason {
                    Text(reason).font(.menuMeta).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .help(reason)
                }
            }
            Spacer(minLength: Space.s)
            Button("Retry") { Task { await store.retryFailed(review) } }
                .font(.menuMeta).buttonStyle(.menuFilled)
                .disabled(store.isWorking)
            OverflowMenu(label: "More for this failed review") {
                Button("Show Details") { NSWorkspace.shared.open(review.url) }
                ShowInFinderAction(url: review.url)
                CaptureNowAction(reviews: [review])
                Divider()
                Button("Dismiss") { Task { await store.dismissFailed(review) } }
                    .disabled(store.isWorking)
            }
        }
        .padding(.vertical, Space.xs)
        .rowHoverHighlight()
    }
}

/// A finished review: how it ended and when. Click to open the report.
private struct HistoryRow: View {
    let review: Review
    @State private var previewing = false

    private var outcome: String {
        switch review.disposition ?? (review.clean ? "clean" : "archived") {
        case "clean": return "No issues"
        case "low_only": return "Low only"
        case "expired": return "Expired"
        case "superseded": return "Superseded"
        case "dismissed": return "Dismissed"
        default: return "Archived"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(spacing: Space.s) {
                Button {
                    previewing.toggle()
                } label: {
                    Image(systemName: previewing ? "chevron.down" : "chevron.right")
                        .frame(width: 20, height: Metrics.reviewSummary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Preview report for \(projectDisplayName(review.project)), \(review.branch)")
                .accessibilityValue(previewing ? "Expanded" : "Collapsed")
                .help(previewing ? "Hide preview" : "Preview report")
                Button { NSWorkspace.shared.open(review.url) } label: {
                    HStack(spacing: Space.s) {
                        Text(projectDisplayName(review.project)).font(.menuSubrow).lineLimit(1)
                        Text(review.branch).font(.menuSubrow).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: Space.m)
                        Text(outcome).font(.menuMeta)
                            .foregroundStyle(review.clean ? AnyShapeStyle(Color.statusGood) : AnyShapeStyle(.tertiary))
                        Text(shortTime(review.created)).font(.menuMeta).foregroundStyle(.tertiary)
                            .frame(minWidth: 56, alignment: .trailing)
                    }
                    .frame(height: Metrics.reviewSummary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .rowHoverHighlight()
                .contextMenu {
                    ShowInFinderAction(url: review.url)
                    PauseProjectAction(project: review.project)
                }
                .help(review.withheldFiles.isEmpty ? "Open report" : "Open report · \(review.withheldFiles.count) files were withheld from this review")
            }
            if previewing {
                ReviewPreview(review: review, showingDecision: false)
            }
        }
    }
}

struct CopyFixPromptAction: View {
    let reviews: [Review]
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        let prompts = HandoffPrompt.perCheckout(reviews, implementedDir: store.reportImplementedDir.path)
        if prompts.count == 1, let prompt = prompts.first {
            Button("Copy Fix Prompt") { copy(prompt) }
        } else {
            Menu("Copy Fix Prompt") {
                ForEach(prompts) { prompt in
                    Button("\(prompt.branches) · \(prompt.cwd)") { copy(prompt) }
                }
            }
        }
    }

    private func copy(_ prompt: HandoffPrompt) {
        let copied = TerminalLauncher.copy(prompt.text)
        store.post(copied ? "Fix prompt copied for \(prompt.branches)" : "Couldn’t copy to the clipboard", ok: copied)
    }
}

/// Capturing a project must keep the exact checkout and branch recorded by the review.
struct CaptureNowAction: View {
    let reviews: [Review]
    @EnvironmentObject var store: ReviewStore

    private var targets: [Review] {
        var seen = Set<String>()
        return reviews.filter { seen.insert($0.cwd + "\0" + $0.branch).inserted }
    }

    var body: some View {
        Group {
            if targets.count == 1, let review = targets.first {
                Button("Review Again Now") { capture(review) }
                    .help("Capture \(review.branch) at \(review.cwd)")
            } else {
                Menu("Review Again Now") {
                    ForEach(targets) { review in
                        Button("\(review.branch) · \(projectDisplayName(review.cwd))") { capture(review) }
                    }
                }
            }
        }.disabled(store.isWorking || targets.isEmpty)
    }

    private func capture(_ review: Review) {
        Task { await store.captureNow(review: review) }
    }
}

// MARK: - Notice

/// Keep actionable failures and expandable checkout details available until dismissed.
private struct NoticeBar: View {
    let notice: TidyNotice
    @State private var expanded = false
    @EnvironmentObject var store: ReviewStore

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: notice.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(notice.ok ? Color.statusGood : Color.statusWarn)
            VStack(alignment: .leading, spacing: Space.s) {
                Text(friendly(notice.text)).font(.menuMeta)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !notice.details.isEmpty {
                    DisclosureGroup("Details", isExpanded: $expanded) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: Space.s) {
                                ForEach(notice.details, id: \.self) { Text($0).textSelection(.enabled) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: Metrics.preview)
                    }
                    .font(.menuMeta)
                }
            }
            Spacer(minLength: Space.s)
            if notice.retry != nil {
                Button("Retry Hand-off") { Task { await store.retryHandoff(notice) } }
                    .font(.menuMeta).buttonStyle(.menuFilled)
                    .disabled(store.isHandingOff || !store.consolidatingProjects.isEmpty)
            }
            if notice.undo && store.canUndoArchive {
                Button("Undo") { Task { await store.undoArchive() } }
                    .font(.menuMeta).buttonStyle(.menuFilled)
            }
            Button { store.dismissNotice() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.menuQuiet)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Space.l + Space.xs)
        .padding(.vertical, Space.m)
        .background(Color.primary.opacity(0.04))
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(notice.ok ? "Done" : "Problem")
        .task(id: notice) {
            guard notice.ok, notice.details.isEmpty else { return }
            try? await Task.sleep(nanoseconds: notice.undo ? 8_000_000_000 : 4_000_000_000)
            if store.notice == notice { store.dismissNotice() }
        }
    }

    /// Tidy reports raw counters; say what happened instead.
    private func friendly(_ text: String) -> String {
        guard text.hasPrefix("archived "),
              let archived = Int(text.dropFirst(9).prefix { $0.isNumber }) else { return text }
        let deleted = text.range(of: "deleted ").flatMap { Int(text[$0.upperBound...].prefix { $0.isNumber }) } ?? 0
        if archived == 0 && deleted == 0 { return "Tidy: nothing old enough to tidy" }
        var parts: [String] = []
        if archived > 0 { parts.append("\(archived) old review\(archived == 1 ? "" : "s") archived") }
        if deleted > 0 { parts.append("\(deleted) deleted") }
        return "Tidy: " + parts.joined(separator: ", ")
    }
}
