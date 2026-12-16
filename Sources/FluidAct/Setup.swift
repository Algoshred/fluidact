import FluidActCore
import SwiftUI

/// Asks what to call the assistant, on first launch.
struct NameCard: View {
    @ObservedObject var model: Model
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What would you like to call me?").font(.title3.weight(.semibold))
            TextField(Config.defaultName, text: $text).textFieldStyle(.roundedBorder).controlSize(.large).focused($focused).onSubmit(save)
            HStack {
                Text("You can change it later in Settings.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Continue", action: save).buttonStyle(FilledButton())
            }
        }
        .card().onAppear { focused = true }
    }
    private func save() { model.rename(Config.cleanName(text) ?? Config.defaultName) }
}

/// The AIs to choose from. Used in the panel on first launch, and in Settings.
struct ProviderChooser: View {
    @ObservedObject var model: Model
    @State private var key = ""
    @State private var open: Provider?
    init(model: Model, open: Provider? = nil) { self.model = model; _open = State(initialValue: open) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let why = model.providerProblem {
                Label(why, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.listening).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            row(.chatgpt, "ChatGPT", "Uses your Plus or Pro plan") { chatGPT }
            row(.anthropic, "Claude API key", model.hasKey ? "Key saved. Anthropic bills you for what you use" : "Add your own key. Anthropic bills you for what you use") {
                keyEntry(.anthropic, saved: model.hasKey, link: "https://platform.claude.com/settings/keys")
            }
            row(.gemini, "Google Gemini API key", model.hasGeminiKey ? "Key saved. Google bills you for what you use" : "Add your own key from Google AI Studio") {
                keyEntry(.gemini, saved: model.hasGeminiKey, link: "https://aistudio.google.com/apikey")
            }
            row(.claudeCode, "Claude Code", "Uses the copy installed on this Mac") {
                Button("Use Claude Code") { model.useClaudeCode() }.buttonStyle(FilledButton()).disabled(model.signingIn || model.settings.provider == .claudeCode)
            }
            Text("Your requests, and what is read from the screen to carry them out, go to the AI you choose. Keys and sign-ins stay in your keychain.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row<C: View>(_ p: Provider, _ title: String, _ note: String, @ViewBuilder _ details: () -> C) -> some View {
        let current = model.settings.provider == p, expanded = open == p || (p == .chatgpt && model.signingIn)
        return VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open = open == p ? nil : p } } label: {
                HStack(spacing: 10) {
                    Image(systemName: current ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(current ? Theme.accent : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).fontWeight(.medium)
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if current { Text("In use").font(.caption.weight(.medium)).foregroundStyle(Theme.accent) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(expanded ? 90 : 0))
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(current ? "In use" : "")
            if expanded { details().padding(.leading, 30) }
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(current ? Theme.accent.opacity(0.6) : Color.primary.opacity(0.06)))
    }

    /// Entry for a provider that uses the user's own API key.
    private func keyEntry(_ p: Provider, saved: Bool, link: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if saved, model.settings.provider != p {
                Button(model.checkingKey ? "Checking…" : "Use saved key") { model.useKey(p, "") }.buttonStyle(FilledButton()).disabled(model.checkingKey || model.signingIn)
            }
            HStack {
                SecureField(saved ? "Saved. Paste a new key to replace it" : "Paste your API key", text: $key).textFieldStyle(.roundedBorder).onSubmit { connect(p, saved) }
                Button(saved ? "Replace" : model.checkingKey ? "Checking…" : "Connect") { connect(p, saved) }.buttonStyle(QuietButton()).disabled(model.checkingKey || model.signingIn)
            }
            HStack {
                Link("Get a key", destination: URL(string: link)!)
                Spacer()
                if saved { Button("Remove saved key") { key = ""; model.removeKey(p) }.buttonStyle(.link) }
            }.font(.caption)
        }
    }
    private func connect(_ p: Provider, _ saved: Bool) {
        guard saved ? !key.isEmpty : true else { return }
        model.useKey(p, key); key = ""
    }

    @ViewBuilder private var chatGPT: some View {
        if model.signingIn {
            HStack {
                ProgressView().controlSize(.small)
                Text("Finish signing in from your browser.").font(.callout)
                Spacer()
                Button("Cancel") { model.cancelSignIn() }.buttonStyle(QuietButton())
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if model.chatGPT?.signedIn == true {
                    Button("Use ChatGPT") { model.useChatGPT() }.buttonStyle(FilledButton()).disabled(model.settings.provider == .chatgpt)
                } else {
                Button { model.signIn(false) } label: {
                    Text("Continue with ChatGPT").font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 8).background(.black, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.18)))
                }.buttonStyle(.plain)
                }
                if let a = model.chatGPT, a.known {
                    HStack {
                        Text(a.email ?? "ChatGPT account").foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Use another account") { model.signIn(true) }.buttonStyle(.link)
                        if a.signedIn { Button("Sign out") { model.signOut() }.buttonStyle(.link) }
                    }.font(.caption)
                }
            }
        }
    }
}

/// Offers to learn the wake phrase, and shows how that is going.
struct WakeCard: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = model.training {
                Text("Say “Hey \(model.name)”").font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule().fill(i < t.count ? Theme.accent : Color.primary.opacity(0.12)).frame(height: 5)
                    }
                }.accessibilityLabel("\(t.count) of 3 done")
                HStack {
                    Text(model.transcribing ? "Working out what you said…" : model.listening ? "Listening now" : "Wait for the sound").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.cancelTraining() }.buttonStyle(QuietButton())
                }
            } else {
                Text("Wake me by saying “Hey \(model.name)”?").font(.title3.weight(.semibold))
                if let why = model.wakeProblem { Text(why).font(.callout).foregroundStyle(Theme.listening).textSelection(.enabled) }
                Text("Say it three times so I learn your voice. After that the microphone stays on, and speech is recognised on this Mac.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Not now") { model.declineWake() }.buttonStyle(QuietButton())
                    if model.wakeProblem != nil { Button("Change name") { model.openSettings(.general) }.buttonStyle(QuietButton()) }
                    Spacer()
                    Button(model.wakeProblem == nil ? "Set up" : "Try again") { model.train() }.buttonStyle(FilledButton())
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true).card()
    }
}

// No keyboard shortcuts, like approvals: turning this on must be a deliberate click.
struct YoloCard: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Turn on YOLO mode?", systemImage: "bolt.fill").font(.title3.weight(.semibold))
            Text("\(model.name) will no longer ask before opening ordinary web pages, pasting, using common shortcuts, running everyday commands in the sandbox, or letting a coding agent edit your project folders.")
            Text("It can change code and Git settings in your project folders without asking. Review them before you allow a full-access command or run the project yourself, because the sandbox won't contain them then.")
                .foregroundStyle(Theme.caution)
            Text("It still asks before every full-access command, and before deleting, sending, sharing, buying, installing, git push, changing accounts or passwords, and anything it can't judge. Its checks can miss things.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.setYolo(false) }.buttonStyle(QuietButton())
                Spacer()
                Button("Turn on") { model.setYolo(true) }.buttonStyle(FilledButton(color: Theme.caution))
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true).card(Theme.caution)
    }
}
