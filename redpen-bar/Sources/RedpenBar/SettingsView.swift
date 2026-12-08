import SwiftUI
import AppKit
import RedpenBarCore

struct SettingsView: View {
    @StateObject var store: SettingsStore
    @State private var launchAtLogin = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var baseBranch = ""
    @State private var prefixes: [String: String] = [:]

    /// Shared with the window: asking the hosting view for its fitting size
    /// returns zero now that it no longer drives the window's constraints.
    static var windowSize: CGSize {
        CGSize(width: 480, height: min(640, max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 140)))
    }

    var body: some View {
        Form {
            Section("Folders") {
                folderRow("Reviews folder", url: store.settings.reportDir) { store.setReportDir($0) }
                LabeledContent("Queue folder") {
                    Text(store.settings.queueDir.path).foregroundStyle(.secondary)
                        .textSelection(.enabled).help(store.settings.queueDir.path)
                }
                Text("Relocating the queue requires reinstalling the CLI service so its watcher follows the new folder. Existing pending work must be handled first.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Reviews") {
                Picker("Routine reviewer", selection: Binding(
                    get: { store.settings.useCodex },
                    set: { store.setUseCodex($0) })) {
                    Text("Claude").tag(false)
                    Text("Codex").tag(true)
                }
                Text("Sensitive or risky changes also receive a frontier security review. If Codex is unavailable, reviews use Claude. Model choices can be changed in config.sh using redpen config.")
                    .font(.caption).foregroundStyle(.secondary)

                Picker("Maximum simultaneous reviews", selection: Binding(
                    get: { store.settings.maxWorkers },
                    set: { store.setMaxWorkers($0) })) {
                    ForEach(ReviewSettings.workerOptions, id: \.self) { count in
                        Text(verbatim: String(count)).tag(count)
                    }
                }

                Picker("Run reviews", selection: Binding(
                    get: { store.settings.trigger },
                    set: { store.setTrigger($0) })) {
                    Text("When a session stops").tag("stop")
                    Text("When a session ends").tag("session-end")
                }
                if let error = store.triggerError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Color.statusWarn)
                        .lineLimit(3)
                        .accessibilityLabel("Trigger change failed")
                        .accessibilityValue(error)
                }

                HStack {
                    TextField("Compare against branch", text: $baseBranch)
                        .onSubmit { store.setBaseBranch(baseBranch) }
                    Button("Save") { store.setBaseBranch(baseBranch) }
                        .disabled(baseBranch == store.settings.baseBranch)
                }
                if let error = store.configError {
                    Text(error).font(.callout).foregroundStyle(Color.statusWarn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Hand off to LLM") {
                Picker("Default assistant", selection: Binding(
                    get: { store.handoff.backend.id },
                    set: { store.setHandoffBackend($0) })) {
                    ForEach(store.handoff.backends) { b in Text(b.name).tag(b.id) }
                }

                Picker("Default delivery", selection: Binding(
                    get: { store.handoff.delivery },
                    set: { store.setHandoffDelivery($0) })) {
                    Text("Copy command").tag(Delivery.copy)
                    Text("Open in terminal").tag(Delivery.terminal)
                }

                DisclosureGroup("Advanced commands") {
                    Text("These shell command prefixes run when you hand off a review.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(store.handoff.backends) { b in
                        HStack {
                            TextField("\(b.name) command", text: Binding(
                                get: { prefixes[b.id] ?? b.prefix },
                                set: { prefixes[b.id] = $0 }))
                                .onSubmit { store.setHandoffPrefix(id: b.id, prefixes[b.id] ?? b.prefix) }
                            Button("Save") { store.setHandoffPrefix(id: b.id, prefixes[b.id] ?? b.prefix) }
                                .disabled((prefixes[b.id] ?? b.prefix) == b.prefix)
                        }
                    }
                }
            }

            Section("Terminal") {
                Picker("Default terminal", selection: Binding(
                    get: { store.handoff.terminal },
                    set: { store.setHandoffTerminal($0) })) {
                    ForEach(TerminalLauncher.installedTerminals(), id: \.self) { t in
                        Text(t.displayName).tag(t)
                    }
                }
            }

            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { on in
                        loginError = LoginItem.set(on)
                        launchAtLogin = LoginItem.isEnabled
                    }))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(Color.statusWarn)
                }
            }
        }
        .disabled(store.isUpdatingTrigger)
        .formStyle(.grouped)   // System Settings-style inset groups
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .onAppear {
            baseBranch = store.settings.baseBranch
            prefixes = Dictionary(uniqueKeysWithValues: store.handoff.backends.map { ($0.id, $0.prefix) })
            launchAtLogin = LoginItem.isEnabled
        }
    }

    @ViewBuilder
    private func folderRow(_ label: String, url: URL, onPick: @escaping (URL) -> Void) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(url.path)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(url.path)
            Button("Change…") {
                if let picked = chooseFolder(startingAt: url) { onPick(picked) }
            }
        }
    }

    private func chooseFolder(startingAt url: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = url
        return panel.runModal() == .OK ? panel.url : nil
    }
}
