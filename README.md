# FluidAct

An open-source voice assistant for macOS, from the makers of [FluidGrids](https://fluidgrids.ai). It controls apps, runs terminal commands and delegates coding to Claude Code or Codex.

    ./scripts/build.sh
    open dist/FluidAct.app

On first launch, choose **Grant** and enable FluidAct under Accessibility and Screen Recording. Restart FluidAct after enabling Screen Recording.

- **⌥Space** shows or hides the panel.
- **⌥⇧Space** or the microphone button starts listening. FluidAct sends your request when you pause, or when you press it again. Pressing it while FluidAct is working interrupts it, but leaves coding tasks running.
- **Change Name…** in the menu sets what you call your assistant. It asks on first launch; the default is Barnaby.
- **Esc twice** stops everything, including coding tasks.
- `dist/FluidAct.app/Contents/MacOS/FluidAct --ask "..."` runs one request in the terminal.

## How it works

- `Brain` runs Claude Code as the planner, using your existing sign-in, with its built-in tools off.
- `MCPServer` gives the planner FluidAct's tools over a private Unix socket.
- `Policy` decides what runs, what asks and what is refused. These are fixed rules, not model output.
- `Mac` reads windows through Accessibility and falls back to screenshots.
- `RunningProcess` runs commands and coding agents in their own process group.

## Safety

- **Commands are sandboxed.** They can write only to project folders and caches, and can't use the internet, read common secrets (SSH keys, browser data, keychains) or control other apps. A command can ask for full access, which always needs a click.
- **Some commands are refused outright,** such as `sudo`, wiping your home folder, or piping a download into a shell. This list is a backstop; the sandbox does the real work.
- **Only simple reads in project folders run without asking.** Links, coding tasks, Return, paste, unfamiliar shortcuts, unlabelled or non-Latin buttons, and buttons like Send all ask.
- **Hard-to-undo actions need a click,** not a spoken yes: deleting, paying, `git push`, full access. No answer within 2 minutes means no.
- **Esc twice stops everything.** If FluidAct can't hear Esc, such as while a password field is active, it sends no input.
- **Your input wins.** FluidAct waits while you use the Mac, and drops the rest of a batch if you click, type or scroll.
- **Preview Only** in the menu makes FluidAct say what it would do without doing it.
- Password managers, System Settings, terminals and FluidAct itself are blocked, and left out of screenshots.

Limits: button checks rely on labels, so a misleading label can get past them. Sandboxed commands can still read most of your other files, and their output goes to the planner's model provider, as does what FluidAct reads from the screen. Coding agents use their own sandboxes.

The stop-key check, preview mode, paste check and timeout rule were inspired by [Freefall](https://github.com/walidboulanouar/freefall) (MIT). No code was copied.

## Voice

Speech is recognised on this Mac; audio is not sent anywhere, but the recognised text goes to the planner like typed text. Spoken requests get spoken replies. After each spoken reply FluidAct listens again, until you say "stop listening", stay quiet for 8 seconds or press Esc twice. It plays a sound and shows a microphone in the menu bar while listening. 

**Wake phrase.** The app offers this after you choose a name, or turn on **Listen for "Hey …"** in the menu. Say the phrase three times, so the app learns how it hears you. After that, "Hey Barnaby, open my notes" works in one breath, or say "Hey Barnaby" and wait for the sound. It is off by default. While it is on, the microphone stays open: only speech is recognised, on this Mac, and nothing is sent or kept unless the phrase is heard. It pauses while the screen is locked. Anyone nearby can say the phrase, and some Bluetooth headphones play lower-quality sound while their microphone is in use.

**Whisper.** Apple's recogniser is the default. If it struggles with your accent, choose **Speech Recognition > Whisper** in the menu. FluidAct then downloads a Whisper model from huggingface.co (roughly 500 MB for the default, `small`) and shows its progress in the panel. Apple's recogniser is used until the model is ready. After that Whisper works offline, and your recordings stay in memory on this Mac. A few things differ:

- Whisper works on the whole request, so words appear after you pause, not as you speak.
- It goes by loudness to tell when you have finished. In a noisy room, press ⌥⇧Space to send. A request can last up to 2 minutes.
- If Whisper fails or takes too long, Apple's recogniser gets the same recording and FluidAct tells you.
- It expects the same language as Apple's recogniser. The wake phrase always uses Apple's.

To use another model, set `whisperModel` in the settings file, such as `medium` (slower, more accurate), and restart FluidAct. Models are kept in `~/.fluidact/whisper`; delete that folder to free the space. `FluidAct --transcribe <audio file>` tries the chosen recogniser on a recording.

You can answer an approval by saying "approved" or "I confirm", or "no". Outside a conversation, press ⌥⇧Space first. "Yes" alone is not enough, hard-to-undo actions still need a click, and a spoken approval covers that one action only. FluidAct cannot tell whose voice it hears. macOS may require Dictation to be on in System Settings > Keyboard.

Settings are in `~/.fluidact/config.json`, and the action log is `~/.fluidact/audit.jsonl`.

Whisper runs through [WhisperKit](https://github.com/argmaxinc/WhisperKit) (MIT), copied into `Vendor/WhisperKit`. It includes code from [swift-transformers](https://github.com/huggingface/swift-transformers) (Apache 2.0).
