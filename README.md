# Jarvis

A Mac assistant that controls apps, runs terminal commands and delegates coding to Claude Code or Codex.

    ./scripts/build.sh
    open dist/Jarvis.app

On first launch, choose **Grant** and enable Jarvis under Accessibility and Screen Recording. Restart Jarvis after enabling Screen Recording.

- **⌥Space** shows or hides the panel.
- **⌥⇧Space** or the microphone button starts listening. Jarvis sends your request when you pause, or when you press it again. Pressing it while Jarvis is working interrupts it, but leaves coding tasks running.
- **Esc twice** stops everything, including coding tasks.
- `dist/Jarvis.app/Contents/MacOS/Jarvis --ask "..."` runs one request in the terminal.

## How it works

- `Brain` runs Claude Code as the planner, using your existing sign-in, with its built-in tools off.
- `MCPServer` gives the planner Jarvis's tools over a private Unix socket.
- `Policy` decides what runs, what asks and what is refused. These are fixed rules, not model output.
- `Mac` reads windows through Accessibility and falls back to screenshots.
- `RunningProcess` runs commands and coding agents in their own process group.

## Safety

- **Commands are sandboxed.** They can write only to project folders and caches, and can't use the internet, read common secrets (SSH keys, browser data, keychains) or control other apps. A command can ask for full access, which always needs a click.
- **Some commands are refused outright,** such as `sudo`, wiping your home folder, or piping a download into a shell. This list is a backstop; the sandbox does the real work.
- **Only simple reads in project folders run without asking.** Links, coding tasks, Return, paste, unfamiliar shortcuts, unlabelled or non-Latin buttons, and buttons like Send all ask.
- **Hard-to-undo actions need a click,** not a spoken yes: deleting, paying, `git push`, full access. No answer within 2 minutes means no.
- **Esc twice stops everything.** If Jarvis can't hear Esc, such as while a password field is active, it sends no input.
- **Your input wins.** Jarvis waits while you use the Mac, and drops the rest of a batch if you click, type or scroll.
- **Preview Only** in the menu makes Jarvis say what it would do without doing it.
- Password managers, System Settings, terminals and Jarvis itself are blocked, and left out of screenshots.

Limits: button checks rely on labels, so a misleading label can get past them. Sandboxed commands can still read most of your other files, and their output goes to the planner's model provider, as does what Jarvis reads from the screen. Coding agents use their own sandboxes.

The stop-key check, preview mode, paste check and timeout rule were inspired by [Freefall](https://github.com/walidboulanouar/freefall) (MIT). No code was copied.

## Voice

Speech is recognised on this Mac; audio is not sent anywhere, but the recognised text goes to the planner like typed text. Spoken requests get spoken replies. After each spoken reply Jarvis listens again, until you say "stop listening", stay quiet for 8 seconds or press Esc twice. It plays a sound and shows a microphone in the menu bar while listening. There is no wake word.

You can answer an approval by saying "approved" or "I confirm", or "no". Outside a conversation, press ⌥⇧Space first. "Yes" alone is not enough, hard-to-undo actions still need a click, and a spoken approval covers that one action only. Jarvis cannot tell whose voice it hears. macOS may require Dictation to be on in System Settings > Keyboard.

Settings are in `~/.jarvis/config.json`, and the action log is `~/.jarvis/audit.jsonl`.
