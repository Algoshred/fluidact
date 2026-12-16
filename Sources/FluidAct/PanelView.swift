import FluidActCore
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: Model
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            notices
            conversation
            if let p = model.pending { ApprovalCard(model: model, request: p.request).padding(.horizontal, 14).padding(.bottom, 10) }
            composer
            footer
        }
        .frame(minWidth: 380, minHeight: 380)
        .background(.regularMaterial)
        .ignoresSafeArea()
        .tint(Theme.accent)
        .onAppear { focused = true }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Mark(model: model, size: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.name).font(.headline)
                Text(model.state.text).font(.caption).foregroundStyle(.secondary).contentTransition(.opacity)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if !model.lines.isEmpty { IconButton(symbol: "square.and.pencil", label: "New conversation") { model.newChat() }.disabled(model.busy) }
            IconButton(symbol: "gearshape", label: "Settings") { model.openSettings(nil) }
            Menu {
                Button(model.listening ? "Send What I Said" : "Talk  (⌥⇧Space)") { model.talk() }
                Button("Stop Everything  (Esc Esc)") { model.stop() }
                Divider()
                Toggle("Listen for “Hey \(model.name)”", isOn: Binding { model.wakeOn } set: { model.setWake($0) })
                Toggle("Preview Only", isOn: Binding { model.preview } set: { model.setPreview($0) })
                Toggle("YOLO Mode", isOn: Binding { model.yolo } set: { $0 ? (model.confirmingYolo = true) : model.setYolo(false) })
                Divider()
                Button("Settings…") { model.openSettings(nil) }
                Button("Quit FluidAct") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).tint(.secondary).fixedSize().frame(width: 28, height: 28)
            .help("More").accessibilityLabel("More")
            IconButton(symbol: "minus", label: "Minimize") { model.minimize() }
            IconButton(symbol: "xmark", label: "Hide (⌥Space)") { model.hide() }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.top, 12).padding(.bottom, 10)
    }

    // MARK: Notices

    @ViewBuilder private var notices: some View {
        VStack(spacing: 6) {
            if !model.missing.isEmpty {
                notice("hand.raised.fill", "\(model.name) needs \(model.missing.joined(separator: " and ")) to control apps.", Theme.caution, "Allow") { Mac.requestPermissions() }
            }
            if model.yolo { notice("bolt.fill", model.settings.yoloLevel == .everything
                ? "YOLO mode: everything runs without asking, except deleting and posting." : "YOLO mode: routine actions run without asking.", Theme.caution, "Turn off") { model.setYolo(false) } }
            if model.preview { notice("eye", "Preview only: nothing will be changed.", Theme.accent, "Turn off") { model.setPreview(false) } }
            if let status = model.whisperStatus {
                VStack(alignment: .leading, spacing: 5) {
                    Text(status).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if let done = model.whisperProgress { ProgressView(value: done) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
    }

    private func notice(_ symbol: String, _ text: String, _ color: Color, _ action: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action, action: run).buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(color)
        }
        .font(.caption).padding(.horizontal, 10).padding(.vertical, 8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Conversation

    /// Something to set up before, or instead of, talking.
    private var card: AnyView? {
        if model.confirmingYolo { return AnyView(YoloCard(model: model)) }
        if model.naming { return AnyView(NameCard(model: model)) }
        if model.choosingProvider {
            return AnyView(VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Choose the AI behind \(model.name)").font(.title3.weight(.semibold))
                    Spacer()
                    if model.settings.provider != nil { IconButton(symbol: "xmark", label: "Close") { model.choosingProvider = false } }
                }
                ProviderChooser(model: model)
            })
        }
        if model.training != nil || model.offeringWake { return AnyView(WakeCard(model: model)) }
        if model.planNotice {
            return AnyView(VStack(alignment: .leading, spacing: 10) {
                Text("You're using your ChatGPT plan").font(.title3.weight(.semibold))
                Text("Requests in FluidAct use your ChatGPT plan. You can see usage and set limits in ChatGPT settings.").font(.callout).foregroundStyle(.secondary)
                Button("Got it") { model.planNotice = false }.buttonStyle(FilledButton())
            }.card())
        }
        return nil
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Block.group(model.lines)) { block in
                        switch block {
                        case .line(let l): LineView(line: l)
                        case .steps(let steps): StepsView(steps: steps, live: model.busy && steps.last?.id == model.lines.last?.id)
                        }
                    }
                    if let card { card }
                    else if model.lines.isEmpty { welcome }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .onChange(of: model.lines.last?.text) { DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: model.lines.count) { DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) } }
            .onChange(of: model.pending?.id) { DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .frame(maxHeight: .infinity)
    }

    private static let ideas = [
        ("calendar", "What's on my calendar tomorrow?"), ("checklist", "Remind me to call the bank at 5 pm"),
        ("plus.forwardslash.minus", "Open Calculator and work out 18% of 2,450"), ("chevron.left.forwardslash.chevron.right", "Which projects did I change today?"),
    ]

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What can I do for you?").font(.title2.weight(.semibold))
            Text("I can use your apps, run commands and hand off coding work.").font(.callout).foregroundStyle(.secondary).padding(.bottom, 10)
            ForEach(PanelView.ideas, id: \.1) { symbol, text in IdeaRow(symbol: symbol, text: text) { model.submit(text, false) } }
        }
        .padding(.top, 6)
    }

    // MARK: Input

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(model.listening ? model.transcribing ? "Transcribing…" : "Listening…" : model.busy ? "Working…" : model.waiting ? "Type here, or say “Hey \(model.name)”" : "Ask \(model.name) to do something", text: $model.draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...5).focused($focused).disabled(model.busy || model.listening).onSubmit(send)
                .padding(.vertical, 6)
            Button { model.talk() } label: {
                round(model.listening ? model.transcribing ? "waveform" : "mic.fill" : "mic", model.listening && !model.transcribing ? Theme.listening : nil)
            }
            .buttonStyle(.plain).help("Talk (⌥⇧Space)").accessibilityLabel(model.listening ? "Send what I said" : "Talk")
            if model.busy {
                Button { model.stop() } label: { round("stop.fill", Theme.listening) }
                    .buttonStyle(.plain).help("Stop (press Esc twice)").accessibilityLabel("Stop")
            } else {
                Button(action: send) { round("arrow.up", empty ? nil : Theme.accent) }
                    .buttonStyle(.plain).disabled(empty || model.listening).help("Send (Return)").accessibilityLabel("Send")
            }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18)
            .strokeBorder(model.listening ? Theme.listening.opacity(0.7) : focused ? Theme.accent.opacity(0.6) : Color.primary.opacity(0.1)))
        .padding(.horizontal, 14)
    }

    @Environment(\.colorScheme) private var scheme
    private func round(_ symbol: String, _ fill: Color?) -> some View {
        Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            .foregroundStyle(fill == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(scheme == .dark ? Color.black.opacity(0.85) : .white))
            .frame(width: 28, height: 28).background(fill ?? .clear, in: Circle()).contentShape(Circle())
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Button { model.openSettings(.ai) } label: {
                HStack(spacing: 4) {
                    Text(model.providerName)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help("Change the AI")
            if model.usingPlan { Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!).padding(.leading, 6) }
            Spacer()
            if !model.wakeOn, !model.busy, !model.listening, !model.conversing, model.training == nil {
                Button("Turn on “Hey \(model.name)”") { model.setWake(true) }.buttonStyle(.plain).foregroundStyle(Theme.accent).lineLimit(1)
                    .help("Wake \(model.name) by voice. You can also press ⌥⇧Space to talk.")
            } else { Text(model.busy ? "Esc twice to stop" : model.listening && model.conversing && model.pending == nil ? "Say “stop listening” to end" : "⌥⇧Space to talk") }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 7).padding(.bottom, 12)
    }

    private var empty: Bool { model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard !empty, !model.busy, !model.listening else { return }
        let t = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        model.draft = ""
        model.submit(t, false)
    }
}

private struct IdeaRow: View {
    let symbol: String, text: String, action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(Theme.accent)
                Text(text)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color.primary.opacity(over ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over = $0 }.padding(.horizontal, -10)
    }
}

/// Consecutive actions are shown together, so they don't drown out the conversation.
enum Block: Identifiable {
    case line(Model.Line), steps([Model.Line])
    var id: UUID {
        switch self {
        case .line(let l): return l.id
        case .steps(let s): return s[0].id
        }
    }
    static func group(_ lines: [Model.Line]) -> [Block] {
        var out: [Block] = []
        for l in lines where !l.text.allSatisfy(\.isWhitespace) {
            if l.kind == .activity, case .steps(let s)? = out.last { out[out.count - 1] = .steps(s + [l]) }
            else { out.append(l.kind == .activity ? .steps([l]) : .line(l)) }
        }
        return out
    }
}

private struct LineView: View {
    let line: Model.Line
    var body: some View {
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch line.kind {
        case .user:
            Text(text).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 50)
        case .assistant: Text(text).lineSpacing(2).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .activity: EmptyView()
        case .error:
            Label { Text(text).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.circle.fill") }
                .font(.callout).foregroundStyle(Theme.listening).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct StepsView: View {
    let steps: [Model.Line]
    let live: Bool
    @State private var all = false
    private let shown = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if steps.count > shown + 1 {
                Button(all ? "Show fewer" : "\(steps.count - shown) earlier steps") { all.toggle() }.buttonStyle(.plain).foregroundStyle(Theme.accent).padding(.leading, 22)
            }
            ForEach(all || steps.count == shown + 1 ? steps : steps.suffix(shown)) { s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: StepsView.symbol(s.text)).frame(width: 14)
                    Text(s.text).font(s.text.hasPrefix("$ ") ? .caption.monospaced() : .caption).lineLimit(2).textSelection(.enabled)
                }
                .foregroundStyle(live && s.id == steps.last?.id ? .primary : .secondary)
            }
        }
        .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }

    static func symbol(_ t: String) -> String {
        for (start, symbol) in [("$ ", "terminal"), ("Reading", "macwindow"), ("Taking", "camera"), ("Opening http", "globe"), ("Opening", "arrow.up.forward.app"),
                                ("Clicking", "cursorarrow"), ("Typing", "keyboard"), ("Pressing", "keyboard"), ("Doing", "list.bullet"), ("Scroll", "arrow.up.arrow.down"),
                                ("Wait", "clock"), ("Starting coding", "hammer"), ("Coding", "hammer"), ("Stop", "stop.circle"), ("Would do", "eye"),
                                ("Checking Calendar", "calendar"), ("Checking Reminders", "checklist"), ("Adding the reminder", "checklist"),
                                ("Adding the note", "note.text"), ("Adding", "calendar.badge.plus"), ("Remembering", "brain"), ("Forgetting", "brain"), ("Looking up", "person.crop.circle"),
                                ("Searching Notes", "note.text"), ("Choosing", "filemenu.and.selection"), ("Settings changed", "gearshape"),
                                ("Approved", "checkmark.circle"), ("Declined", "xmark.circle"), ("Not approved", "xmark.circle")] where t.hasPrefix(start) { return symbol }
        return "info.circle"
    }
}

// No keyboard shortcuts here: approval must be a deliberate click or a clear spoken phrase.
private struct ApprovalCard: View {
    @ObservedObject var model: Model
    let request: ApprovalRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.caution)
                Text(request.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            }
            if !request.detail.isEmpty {
                ScrollView { Text(request.detail).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                    .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            if request.clickOnly { Text("This one can't be approved by voice.").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Deny") { model.answer(.deny) }.buttonStyle(QuietButton())
                Spacer()
                if request.allowsSession { Button("Allow for session") { model.answer(.session) }.buttonStyle(QuietButton()) }
                Button("Allow once") { model.answer(.once) }.buttonStyle(FilledButton(color: Theme.caution))
            }
        }
        .card(Theme.caution)
    }
}
