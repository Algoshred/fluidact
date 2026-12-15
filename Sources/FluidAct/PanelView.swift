import FluidActCore
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: Model
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            if !model.missing.isEmpty {
                HStack {
                    Text("Needs permission: \(model.missing.joined(separator: ", "))").font(.caption)
                    Spacer()
                    Button("Grant") { Mac.requestPermissions() }.controlSize(.small)
                }
            }
            if model.preview {
                Text("Preview only: \(model.name) says what it would do and changes nothing.").font(.caption).frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.yolo {
                Label("YOLO mode: routine actions run without asking", systemImage: "bolt.fill")
                    .font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.confirmingYolo { yoloCard }
            if let status = model.whisperStatus {
                VStack(alignment: .leading, spacing: 4) {
                    Text(status).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if let done = model.whisperProgress { ProgressView(value: done) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.naming { NameCard(model: model) } else if model.offeringWake, model.training == nil { wakeCard }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if model.lines.isEmpty { Text("Ask \(model.name) to do something.").foregroundStyle(.secondary) }
                        ForEach(model.lines) { row($0).id($0.id) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.lines.last?.text) { if let id = model.lines.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            }
            if let t = model.training {
                HStack {
                    Text("Say “Hey \(model.name)” now (\(t.count + 1) of 3)").fontWeight(.semibold)
                    Spacer()
                    Button("Cancel") { model.cancelTraining() }
                }
                .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            if let p = model.pending { approval(p.request) }
            if model.listening, model.transcribing {
                Text("Working out what you said…").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else if model.pending != nil, model.listening {
                Text("Listening. Say “approved” or “no”.").font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            } else if model.conversing {
                Text(model.pending != nil ? "Waiting for your approval." : model.listening ? "Listening. Say “stop listening” to end."
                     : model.busy ? "Working. I'll listen again after I reply." : "Replying…")
                    .font(.caption).foregroundStyle(model.listening ? .red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.waiting {
                Text("Waiting for “Hey \(model.name)”").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                TextField(model.listening ? model.transcribing ? "Transcribing…" : "Listening…" : "What should I do?", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($focused).disabled(model.busy || model.listening).onSubmit(send)
                Button { model.talk() } label: {
                    Image(systemName: model.listening ? model.transcribing ? "waveform" : "mic.fill" : "mic")
                        .foregroundStyle(model.listening && !model.transcribing ? .red : .primary)
                }
                .buttonStyle(.plain).help("Talk (⌥⇧Space)").accessibilityLabel(model.listening ? "Send what I said" : "Talk")
                if model.busy { Button("Stop", role: .destructive) { model.stop() } }
            }
            .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(14).padding(.top, 18)
        .frame(minWidth: 340, minHeight: 260)
        .background(.regularMaterial)
        .ignoresSafeArea()
        .onAppear { focused = true }
    }

    private var wakeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Wake me by saying “Hey \(model.name)”?").fontWeight(.semibold)
            if let why = model.wakeProblem { Text(why).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            Text("Say it three times, after each sound, so I learn your voice. The microphone then stays on, and speech is recognised on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(model.wakeProblem == nil ? "Set Up" : "Try Again") { model.train() }.buttonStyle(.borderedProminent)
                if model.wakeProblem != nil { Button("Change Name") { model.naming = true } }
                Button("Not Now") { model.declineWake() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    // No keyboard shortcuts, like approvals: turning this on must be a deliberate click.
    private var yoloCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Turn on YOLO mode?").fontWeight(.semibold)
            Text("\(model.name) will no longer ask before opening ordinary web pages, pasting, using common shortcuts, running everyday commands in the sandbox, or letting a coding agent edit your project folders.")
                .font(.caption)
            Text("It can change code and Git settings in your project folders without asking. Review them before you allow a full-access command or run the project yourself, because the sandbox won't contain them then.")
                .font(.caption).foregroundStyle(.orange)
            Text("It still asks before every full-access command, and before deleting, sending, sharing, buying, installing, git push, changing accounts or passwords, and anything it can't judge. Its checks can miss things.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Turn On") { model.setYolo(true) }
                Button("Cancel") { model.setYolo(false) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
    }

    private func send() {
        let t = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !model.busy else { return }
        model.draft = ""
        model.submit(t, false)
    }

    @ViewBuilder private func row(_ l: Model.Line) -> some View {
        switch l.kind {
        case .user: Text(l.text).fontWeight(.semibold).textSelection(.enabled)
        case .assistant: Text(l.text).textSelection(.enabled)
        case .activity: Text(l.text).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
        case .error: Text(l.text).foregroundStyle(.red).textSelection(.enabled)
        }
    }

    // No keyboard shortcuts here: approval must be a deliberate click or a clear spoken phrase.
    private func approval(_ r: ApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(r.title).fontWeight(.semibold)
            ScrollView { Text(r.detail).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 110)
            HStack {
                Button("Deny") { model.answer(.deny) }
                Spacer()
                if r.allowsSession { Button("Allow for session") { model.answer(.session) } }
                Button("Allow once") { model.answer(.once) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(10).background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Asks what to call the assistant, on first launch and from the menu.
private struct NameCard: View {
    @ObservedObject var model: Model
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What would you like to call me?").fontWeight(.semibold)
            HStack {
                TextField(Config.defaultName, text: $text).textFieldStyle(.roundedBorder).focused($focused).onSubmit(save)
                Button("Save", action: save).buttonStyle(.borderedProminent)
            }
            Text("You can change this later from the menu bar icon. Leave it empty for \(Config.defaultName).").font(.caption).foregroundStyle(.secondary)
        }
        .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .onAppear { focused = true }
    }

    private func save() { model.rename(Config.cleanName(text) ?? Config.defaultName) }
}
