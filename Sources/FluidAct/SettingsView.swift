import FluidActCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", ai = "AI", voice = "Voice", memory = "Memory", safety = "Safety", projects = "Projects"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .ai: return "sparkles"
        case .voice: return "waveform"
        case .memory: return "brain"
        case .safety: return "hand.raised"
        case .projects: return "folder"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    let on = model.settingsTab == tab
                    Button { model.settingsTab = tab } label: {
                        Label { Text(tab.rawValue) } icon: { Image(systemName: tab.symbol).foregroundStyle(on ? Theme.accent : .secondary).frame(width: 20) }
                            .fontWeight(on ? .medium : .regular)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 7)
                            .background(Color.primary.opacity(on ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer()
            }
            .padding(10).frame(width: 160).background(Color.primary.opacity(0.03))
            Divider()
            VStack(spacing: 0) {
                if let why = model.settingsProblem {
                    HStack {
                        Label(why, systemImage: "exclamationmark.circle").foregroundStyle(Theme.listening)
                        Spacer()
                        IconButton(symbol: "xmark", label: "Dismiss") { model.settingsProblem = nil }
                    }.font(.callout).padding(.horizontal, 20).padding(.top, 12)
                }
                Form { pane }.formStyle(.grouped).scrollContentBackground(.hidden)
            }
        }
        .frame(minWidth: 640, minHeight: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Theme.accent)
    }

    @ViewBuilder private var pane: some View {
        switch model.settingsTab {
        case .general: general
        case .ai: ai
        case .voice: voice
        case .memory: memory
        case .safety: safety
        case .projects: projects
        }
    }

    private func bind<V>(_ path: WritableKeyPath<Config, V>) -> Binding<V> {
        Binding { model.settings[keyPath: path] } set: { v in model.change { $0[keyPath: path] = v } }
    }

    // MARK: General

    @State private var name = ""
    @ViewBuilder private var general: some View {
        Section {
            HStack {
                TextField("Assistant's name", text: $name, prompt: Text(model.name)).onSubmit(rename)
                Button("Save", action: rename).disabled(Config.cleanName(name) == nil || Config.cleanName(name) == model.name)
            }
        } footer: { note("Changing the name starts a new conversation, and turns “Hey \(model.name)” off until you teach the new one.") }
        .onAppear { name = model.name }
        Section { Toggle("Open FluidAct when you log in", isOn: Binding { model.opensAtLogin } set: { model.setOpensAtLogin($0) }) }
        Section {
            permission("Accessibility", "To read windows, click and type")
            permission("Screen Recording", "To take screenshots. Reopen FluidAct after allowing it")
        } header: { Text("Permissions") } footer: {
            if model.missing.contains("Screen Recording") {
                note("Allow… opens System Settings. If FluidAct is already listed there but still shows Allow…, select it, click −, then reopen FluidAct and click Allow… again. This can happen after rebuilding FluidAct without a signing certificate.")
            }
        }
        Section("Shortcuts") {
            LabeledContent("Show or hide", value: "⌥Space")
            LabeledContent("Talk", value: "⌥⇧Space")
            LabeledContent("Stop everything", value: "Esc twice")
        }
        Section {
            LabeledContent("FluidAct") { Button("Quit FluidAct") { NSApp.terminate(nil) } }
        } footer: { note("FluidAct also has an icon in the menu bar. It may be hidden behind the camera notch when the menu bar is full.") }
    }
    private func rename() { if let n = Config.cleanName(name), n != model.name { model.rename(n); name = model.name } }

    private func permission(_ title: String, _ why: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) { Text(title); Text(why).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if model.missing.contains(title) { Button("Allow…") { Mac.requestPermissions() } }
            else { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
        }
    }
    private func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }

    // MARK: AI

    @ViewBuilder private var ai: some View {
        Section { ProviderChooser(model: model) }
        Section {
            if model.settings.provider == .gemini {
                Picker("Model", selection: bind(\.geminiModel)) {
                    Text("Newest Flash (recommended)").tag(String?.none)
                    ForEach(model.geminiModels, id: \.id) { Text("\($0.name)  ·  \($0.id)").tag(String?.some($0.id)) }
                    if let m = model.settings.geminiModel, !model.geminiModels.contains(where: { $0.id == m }) { Text(m).tag(String?.some(m)) }
                }
            } else if model.settings.provider == .chatgpt {
                Picker("Model", selection: bind(\.chatgptModel)) {
                    Text("Recommended by OpenAI").tag(String?.none)
                    ForEach(model.chatModels, id: \.slug) { Text($0.name).tag(String?.some($0.slug)) }
                    if let m = model.settings.chatgptModel, !model.chatModels.contains(where: { $0.slug == m }) { Text(m).tag(String?.some(m)) }
                }
            } else {
                Picker("Model", selection: bind(\.model)) {
                    Text("Opus (recommended)").tag("opus")
                    Text("Sonnet").tag("sonnet")
                    Text("Haiku (cheapest)").tag("haiku")
                    Text("Fable (most capable)").tag("fable")
                    if !["opus", "sonnet", "haiku", "fable"].contains(model.settings.model) { Text(model.settings.model).tag(model.settings.model) }
                }
            }
            Picker("Thinking", selection: bind(\.effort)) {
                Text("Low (fastest)").tag("low")
                Text("Medium").tag("medium")
                Text("High").tag("high")
                if !["low", "medium", "high"].contains(model.settings.effort) { Text(model.settings.effort).tag(model.settings.effort) }
            }
        } footer: { note("More thinking is slower and uses more of your plan or credit. Changes start a new conversation.") }
        .task(id: model.settings.provider) { model.loadChatModels() }
    }

    // MARK: Voice

    @ViewBuilder private var voice: some View {
        if model.training != nil || model.wakeProblem != nil { Section { WakeCard(model: model) } }
        Section {
            Toggle("Listen for “Hey \(model.name)”", isOn: Binding { model.wakeOn } set: { model.setWake($0) })
            if model.wakeOn {
                LabeledContent("Your voice") { Button("Teach again") { model.train() } }
            }
        } footer: { note("While this is listening the microphone is open, and macOS shows an orange dot. Speech is recognised on this Mac, and nothing is sent until the phrase is heard.") }
        if model.wakeOn {
            Section {
                Picker("When I'm away for", selection: bind(\.wakeAwayMinutes)) {
                    Text("Never").tag(0)
                    ForEach([1, 2, 5, 10, 15, 30, 60], id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                    if ![0, 1, 2, 5, 10, 15, 30, 60].contains(model.settings.wakeAwayMinutes) { Text("\(model.settings.wakeAwayMinutes) minutes").tag(model.settings.wakeAwayMinutes) }
                }
                Toggle("While another app uses the microphone", isOn: bind(\.wakePausesForCalls))
                Toggle("On battery power", isOn: bind(\.wakePausesOnBattery))
            } header: { Text("Turn the microphone off") } footer: {
                note((model.wakePause.map { "Right now “Hey \(model.name)” is \($0.text). " } ?? "") + "It turns back on when you use the mouse or keyboard, the other app stops recording, or the Mac is plugged in. You can always press ⌥⇧Space to talk.")
            }
        }
        Section {
            Picker("Turn speech into text with", selection: Binding { model.settings.recognizer } set: { model.setRecognizer($0) }) {
                Text("Apple").tag(Recognizer.apple)
                Text("Whisper").tag(Recognizer.whisper)
            }
            if let status = model.whisperStatus {
                VStack(alignment: .leading) {
                    Text(status).font(.callout).foregroundStyle(.secondary)
                    if let done = model.whisperProgress { ProgressView(value: done) }
                }
            }
        } footer: { note("Both work on this Mac. Whisper needs a download first. “Hey \(model.name)” always uses Apple's.") }
    }

    // MARK: Memory

    @State private var notes = ""
    @State private var savedNotes = ""
    @State private var confirmingForget = false
    @ViewBuilder private var memory: some View {
        Section {
            Toggle("Remember what helps next time", isOn: bind(\.memory))
        } footer: {
            note("\(model.name) keeps short notes between conversations, such as which buttons worked or which Chrome profile is for work, so familiar tasks take fewer steps. They stay in ~/.fluidact/memory.md on this Mac, and go to the AI with each request.")
        }
        Section {
            TextEditor(text: $notes).font(.callout).frame(minHeight: 180)
                .overlay(alignment: .topLeading) {
                    if notes.isEmpty { Text("No notes yet.").font(.callout).foregroundStyle(.tertiary).padding(.top, 1).padding(.leading, 6).allowsHitTesting(false) }
                }
            HStack {
                Button("Save") { saveNotes(notes) }.disabled(notes == savedNotes)
                Button("Revert") { notes = savedNotes }.buttonStyle(.borderless).disabled(notes == savedNotes)
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Memory.url]) }.buttonStyle(.borderless)
                Button("Delete all…") { confirmingForget = true }.disabled(savedNotes.isEmpty)
            }
        } header: { Text("Notes") } footer: {
            note("One note per line. Edit or delete any you don't want. \(model.name) only saves notes from your own requests; if one looks like an instruction you didn't give, delete it.")
        }
        .onAppear(perform: loadNotes)
        .confirmationDialog("Delete all of \(model.name)'s notes?", isPresented: $confirmingForget) {
            Button("Delete all", role: .destructive) { saveNotes("") }
        } message: { Text("This can't be undone.") }
    }
    private func loadNotes() {
        savedNotes = Memory.notes().map { "- " + $0 }.joined(separator: "\n")
        notes = savedNotes
    }
    private func saveNotes(_ text: String) {
        do { try Memory.save(text); loadNotes() }
        catch { model.settingsProblem = "Could not save the notes: \(error.localizedDescription)" }
    }

    // MARK: Safety

    @ViewBuilder private var safety: some View {
        if model.confirmingYolo { Section { YoloCard(model: model) } }
        Section {
            Toggle("YOLO mode", isOn: Binding { model.yolo } set: { $0 ? (model.confirmingYolo = true) : model.setYolo(false) })
            if model.yolo {
                Picker("Run without asking", selection: Binding { model.settings.yoloLevel } set: { level in model.change { $0.yoloLevel = level } }) {
                    Text("Routine actions").tag(YoloLevel.routine)
                    Text("Everything except deleting and posting").tag(YoloLevel.everything)
                }
                .pickerStyle(.radioGroup)
            }
        } footer: {
            note(model.yolo && model.settings.yoloLevel == .everything
                 ? "Runs everything without asking, except deleting, sending, posting, buying, passwords and accounts, pressing Return, and full-access commands."
                 : "Runs routine actions without asking. Deleting, sending, buying and full-access commands still ask.")
        }
        Section {
            Toggle("Preview only", isOn: Binding { model.preview } set: { model.setPreview($0) })
        } footer: { note("\(model.name) reads the screen and says what it would do, but changes nothing.") }
        Section {
            ForEach(model.settings.blockedApps, id: \.self) { id in
                HStack {
                    Text(SettingsView.appName(id))
                    Spacer()
                    Button("Remove") { model.change { $0.blockedApps.removeAll { $0 == id } } }
                }
            }
            Button("Block an app…") { model.pickBlockedApp() }
        } header: { Text("Blocked apps") } footer: {
            note("\(model.name) can't read or control these. Password managers, terminals and System Settings are always blocked.")
        }
        Section { LabeledContent("Record of every action") { Button("Show in Finder") { model.showLog() } } }
    }

    private static func appName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { $0.deletingPathExtension().lastPathComponent } ?? id
    }

    // MARK: Projects

    @ViewBuilder private var projects: some View {
        Section {
            ForEach(model.settings.projectRoots, id: \.self) { path in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { model.change { $0.projectRoots.removeAll { $0 == path } } }
                }
            }
            if model.settings.projectRoots.isEmpty { Text("None yet. Add the folder where you keep your code.").foregroundStyle(.secondary) }
            Button("Add a folder…") { model.pickProjectFolder() }
        } header: { Text("Project folders") } footer: { note("Commands and coding agents can change files only in these folders, unless you allow a full-access command.") }
        Section {
            Picker("Write code with", selection: bind(\.codingAgent)) {
                Text("Claude Code").tag("claude")
                Text("Codex").tag("codex")
            }
        } footer: { note("It must be installed and signed in on this Mac.") }
    }
}
