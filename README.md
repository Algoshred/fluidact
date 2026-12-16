<p align="center"><img src="docs/images/banner.png" alt="FluidAct, the open-source alternative to OpenAI Skydive for macOS, with its panel showing a calendar question and a new reminder"></p>

<h1 align="center">FluidAct</h1>

<p align="center"><b>An open-source alternative to OpenAI Skydive for macOS.</b><br>A voice assistant that uses your apps, runs terminal commands and hands coding work to Claude Code or Codex.<br>From the makers of <a href="https://fluidgrids.ai">FluidGrids</a>.</p>

<p align="center">
<a href="https://github.com/BurdenOff/fluidAct/actions/workflows/ci.yml"><img src="https://github.com/BurdenOff/fluidAct/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<img src="https://img.shields.io/badge/macOS-14%2B-black" alt="macOS 14 or later">
<a href="LICENSE"><img src="https://img.shields.io/badge/licence-Apache%202.0-blue" alt="Apache 2.0 licence"></a>
</p>

Give your assistant a name, then ask it to do things, by typing or by saying "Hey" and its name:

- "What's on my calendar tomorrow?"
- "Remind me to call the bank at 5 pm"
- "Open Calculator and work out 18% of 2,450"
- "Find the email from Priya about the invoice and open the PDF"
- "Fix the failing test in my website project"

It reads the screen through macOS Accessibility, clicks and types like you would, runs commands in a sandbox, and asks you before anything risky.

> **Early software.** FluidAct controls your Mac. Its safety rules catch a lot, but not everything: read [Safety](#safety) before you use it with anything important.

## An open-source alternative to OpenAI Skydive

If you want an assistant that operates your Mac, like OpenAI's Skydive, but one you can read, change and run your own way, FluidAct is built for that:

- **Open source** under Apache 2.0. Every safety rule is in the code, with tests.
- **Your choice of AI:** your ChatGPT plan, your own Claude or Gemini API key, or Claude Code on your Mac.
- **Beyond the screen:** it runs commands in a sandbox, hands coding tasks to Claude Code or Codex, and works with Calendar, Reminders, Contacts and Notes directly.
- **Your name for it:** call it whatever you like, and wake it with "Hey" and that name.
- **Runs on your Mac,** with speech recognised on the device and nothing sent to us.

## Requirements

- macOS 14 Sonoma or later
- Xcode 16 or later, to build it (the full Xcode app, or just its command line tools: `xcode-select --install`)
- One of: a ChatGPT Plus or Pro account, a Claude API key, a Google Gemini API key, or Claude Code installed on your Mac
- For coding tasks: Claude Code or Codex, installed and signed in

## Install

There is no ready-made download yet, so you build FluidAct on your Mac. It takes a few minutes.

### Ask your coding agent

If you use Claude Code, Codex or another coding agent, paste this into it:

```text
Install FluidAct, a macOS voice assistant, from https://github.com/BurdenOff/fluidAct.

1. Check that this Mac runs macOS 14 or later and that `swift --version` works.
   If Swift is missing, tell me to run `xcode-select --install` and stop.
2. Clone the repository into ~/Developer/fluidact, unless I name another folder.
3. Run `swift test` in it, then `scripts/build.sh --install`.
4. Open /Applications/FluidAct.app.
5. Tell me what to do next: allow Accessibility and Screen Recording when asked,
   allow the microphone and speech recognition when I first talk to it,
   and choose an AI in Settings > AI.

Don't change any code, don't use sudo, and stop and tell me if a step fails.
```

### Or build it yourself

```sh
git clone https://github.com/BurdenOff/fluidAct.git
cd fluidAct
scripts/build.sh --install
open /Applications/FluidAct.app
```

`scripts/build.sh` on its own builds `dist/FluidAct.app` without installing it. To update later, run `git pull` and `scripts/build.sh --install` again; it quits the running copy first.

If you have an Apple Development certificate, builds are signed with it and macOS keeps FluidAct's permissions between builds. Otherwise you may have to allow them again after each build (see [Troubleshooting](#troubleshooting)).

## First steps

<p align="center"><img src="docs/images/welcome-dark.png" width="340" alt="The FluidAct panel, ready for a request, with example requests"></p>

1. **Name it.** FluidAct asks what to call your assistant. The default is Fia.
2. **Allow access.** Click **Allow** in the panel and turn on FluidAct under **Accessibility** and **Screen Recording** in System Settings. Reopen FluidAct after allowing Screen Recording.
3. **Choose the AI** behind it: ChatGPT, a Claude or Gemini API key, or Claude Code.
4. **Teach it your voice**, if you want to wake it by name. Say "Hey" and its name three times.
5. **Add a project folder** in **Settings > Projects**, if you want it to run commands or write code.

## Using it

<p align="center"><img src="docs/images/chat.png" width="340" alt="A conversation: FluidAct checks the calendar and adds a reminder"> <img src="docs/images/pill.png" width="340" alt="The minimized pill while waiting, listening, working, replying and paused"></p>

- **⌥Space** shows or hides the panel.
- **⌥⇧Space**, the microphone button or "Hey …" starts listening. FluidAct sends your request when you pause. Talking while it works interrupts it, but leaves coding tasks running.
- **Esc twice** stops everything, including coding tasks.
- **Minimize** (–) leaves a small pill on screen that shows what it is doing. Click it to open the panel, or drag it anywhere. The panel opens by itself when something needs your approval.
- **⋯** has Talk, Stop, the wake phrase, Preview Only, YOLO mode, Settings and Quit. The menu bar icon has the same.
- **Settings** (the gear) has the name, AI, voice, safety and project folders.
- `/Applications/FluidAct.app/Contents/MacOS/FluidAct --ask "…"` runs one request in the terminal.

Settings are in `~/.fluidact/config.json`. Every action is recorded in `~/.fluidact/audit.jsonl`, with how long it took (`ms`); the gaps between entries are the AI deciding what to do next.

### Calendar, Reminders, Contacts and Notes

FluidAct works with these directly instead of clicking through their windows, which takes a second instead of half a minute. It can list events, add an event, list and add reminders, look up a person's phone number or email, and find and add notes. It never changes or deletes anything already there. macOS asks for permission the first time each is used. Adding something asks you first, unless YOLO mode is on.

### Other apps

FluidAct reads windows as text, which takes milliseconds in most apps. In Chrome and other Chromium browsers it turns on the browser's accessibility mode so it can read web pages; the browser may use a little more memory until it restarts. When reading isn't enough, it takes a screenshot.

It can also choose commands from the menu bar, such as **File > New Note**, which is often quicker than finding a button. It never uses the Apple menu.

### Instant commands

Simple requests run at once, without asking the AI: "scroll down" (or "a little", "a lot"), "go to the top", "zoom in", "undo", "copy", "paste", "select all", "save", "open Safari" (an exact app name), "press command shift t", "type hello", and "again" or "a little more" to repeat the last one. In a browser, "next tab", "new tab", "close tab", "go back", "reload" and "find" work too. They go through the same safety checks as everything else. Anything longer goes to the AI, which is told what was already done. Listening also ends after a shorter pause once what you said is a whole command like these.

To save more time, FluidAct connects to the AI as soon as it hears its name, while you are still speaking, and keeps Claude Code started between requests, even after you stop one.

### Memory

FluidAct keeps short notes between conversations, so familiar tasks take fewer steps. When a task works, the assistant can save a sentence such as the buttons that worked, in order, or a fact you told it, such as which Chrome profile is for work. It reads the notes at the start of each request and treats them as hints, not instructions. It is told never to save secrets or anything from a web page, email, message or file.

The notes are in `~/.fluidact/memory.md`, at most 60 of them. Read, edit or delete them in **Settings > Memory**, or turn memory off there. Say "forget …" to have the assistant delete a note. Commands can't change the file.

## Choosing the AI

Open **Settings > AI** and click the one you want. Once you've signed in or saved a key, switching back is one click.

- **ChatGPT.** Sign in with a Plus or Pro account and requests use your plan. This uses OpenAI's Sign in with ChatGPT for open-source apps, which is a preview.
- **Claude API key.** Anthropic bills the key for what you use.
- **Google Gemini API key**, from [Google AI Studio](https://aistudio.google.com/apikey). Google bills the key for what you use, or applies its free tier's limits. FluidAct uses the newest stable Gemini Flash model your key can use; you can choose another, such as Pro, in Settings > AI.
- **Claude Code**, if it is installed and signed in on this Mac.

The same page sets the model and how much it thinks. A faster model and less thinking make each step quicker.

Keys and sign-ins are kept in your login keychain, not in the settings file, and are not passed to commands or coding agents. Coding tasks always use Claude Code or Codex, with their own sign-in.

## Safety

<p align="center"><img src="docs/images/approval.png" width="340" alt="FluidAct asking before running a command with full access"></p>

- **Commands are sandboxed.** They can write only to project folders and caches, and can't use the internet, read common secrets (SSH keys, browser data, keychains) or control other apps. A command can ask for full access, which always needs a click.
- **Some commands are refused outright,** such as `sudo`, wiping your home folder, or piping a download into a shell. This list is a backstop; the sandbox does the real work.
- **Only simple reads in project folders run without asking,** unless you turn on YOLO mode (below). Links, coding tasks, adding events, reminders and notes, Return, paste, unfamiliar shortcuts, unlabelled or non-Latin buttons, and buttons like Send all ask.
- **Hard-to-undo actions need a click,** not a spoken yes: deleting, paying, `git push`, full access. No answer within 2 minutes means no.
- **Esc twice stops everything.** If FluidAct can't hear Esc, such as while a password field is active, it sends no input.
- **Your input wins.** FluidAct waits while you use the Mac, and drops the rest of a batch if you click, type or scroll.
- **Preview Only**, in Settings > Safety or the menu, makes FluidAct say what it would do without doing it.
- Password managers, System Settings, terminals and FluidAct itself are blocked, and left out of screenshots.

### YOLO mode

Off by default. It runs routine actions without asking, and still asks about sensitive or destructive ones. Turn on **YOLO mode** in Settings > Safety, or choose it in the menu, and confirm, or set `"yoloMode": true` in the settings file, restart FluidAct and confirm. The panel shows a notice while it is on. Turn it off there, in Settings or in the menu.

| | With YOLO mode on |
| --- | --- |
| **No longer asks** | Ordinary `https` pages, including searches and pages kept after `?` or `#`, as in Gmail. Paste, cut, formatting and word deletion in text fields. Closing, quitting, switching and reopening tabs and apps. Return in a TextEdit, Notes, Pages or Word document. Typing several lines, such as a post or an email draft; FluidAct types the line breaks as Shift-Return, which adds a line instead of sending, or as spaces in a single-line field. Adding events, reminders and notes. Clicking into text fields, buttons without a label, and buttons the AI marks as important whose label has no risky word. |
| | Sandboxed commands it knows can't delete or overwrite, such as `grep`, `find`, `git diff` and `git commit -m`. Also common builds and tests such as `swift build` and `npm test`, whose code could change or delete project files. |
| | Coding tasks in project folders. |
| **Still asks** | Deleting, overwriting, sending, posting, sharing, buying, installing, `git push`, force options and history rewriting. |
| | Fields and buttons about passwords, accounts, security, privacy or payment. Some of these don't ask in normal mode. |
| | Every full-access command, including builds, tests, `git fetch`, `git status` and plain reads. |
| | Variables, substitutions, background jobs, writing to files with `>`, scripts, and programs it doesn't know. |
| | Return anywhere else, typing in code editors, unfamiliar shortcuts, buttons whose label it can't read (such as non-Latin ones) and unlabelled ones the AI marks as important, links that aren't `https`, redirect to another address or carry what looks like data, such as a long code, an email address or a password, and files whose names suggest secrets. |

**Levels.** While YOLO mode is on, Settings > Safety offers two levels. **Routine actions** is the table above. **Everything except deleting and posting** also lets any other click, shortcut, page and sandboxed command run without asking. It still asks before deleting, sending, posting, replying, sharing, buying or paying, before buttons and fields about passwords or accounts, before pressing Return, before downloads, and before full-access commands, `git push` and commands that delete or overwrite. Set it in the settings file with `"yoloLevel": "everything"`.

Everything refused in normal mode is still refused. Stopping, preview and the action log work as before, and the log marks each action that ran without asking because of this mode.

The assistant can't turn it on. It can't click or type into FluidAct, its commands can't write the settings file, and coding tasks are refused in any folder that contains `~/.fluidact`, in either mode. Changing the file by any other route still needs your click in the panel.

Coding tasks that start without asking ignore the project's own Claude Code or Codex settings, because hooks in them could run commands outside the sandbox. Claude Code is told to read `CLAUDE.md` or `AGENTS.md` instead.

**The main risk:** a mistake, or an instruction hidden in a web page, can change files in your project folders without a question, including code, build scripts and Git settings. The sandbox limits what FluidAct's own commands can do with them. It does not protect you if you then allow a full-access command such as `swift build` or `git fetch`, or build or use Git there yourself. Even `git status` can run a program named in a project's Git settings. The question shows the command, not what changed, so review the changes first. Coding agents run outside FluidAct's sandbox and rely on their own. Leave this mode off when working with content you don't trust.

### Limits

Button checks rely on labels, so a misleading label can get past them. Sandboxed commands can still read most of your other files, and their output goes to the planner's model provider, as does what FluidAct reads from the screen. Coding agents use their own sandboxes.

## Voice

Speech is recognised on this Mac; audio is not sent anywhere, but the recognised text goes to the planner like typed text. Spoken requests get spoken replies. After each spoken reply FluidAct listens again, until you say "stop listening", stay quiet for 8 seconds or press Esc twice. It plays a sound and shows a microphone in the menu bar while listening.

**Wake phrase.** The app offers this after you choose a name, or turn on **Listen for "Hey …"** in Settings > Voice. Say the phrase three times, so the app learns how it hears you. After that, "Hey Fia, open my notes" works in one breath, or say "Hey Fia" and wait for the sound. It is off by default. While it is on, the microphone stays open: only speech is recognised, on this Mac, and nothing is sent or kept unless the phrase is heard. It turns off while the screen is locked, and, as set in **Settings > Voice**, while you're away from the Mac (5 minutes by default), while another app such as a call uses the microphone, and on battery if you choose. It turns back on when you return, the call ends or the Mac is plugged in. Anyone nearby can say the phrase, and some Bluetooth headphones play lower-quality sound while their microphone is in use.

**Whisper.** Apple's recogniser is the default. If it struggles with your accent, choose **Whisper** in Settings > Voice. FluidAct then downloads a Whisper model from huggingface.co (roughly 500 MB for the default, `small`) and shows its progress in the panel. Apple's recogniser is used until the model is ready. After that Whisper works offline, and your recordings stay in memory on this Mac. A few things differ:

- Whisper works on the whole request, so words appear after you pause, not as you speak.
- It goes by loudness to tell when you have finished. In a noisy room, press ⌥⇧Space to send. A request can last up to 2 minutes.
- If Whisper fails or takes too long, Apple's recogniser gets the same recording and FluidAct tells you.
- It expects the same language as Apple's recogniser. The wake phrase always uses Apple's.

To use another model, set `whisperModel` in the settings file, such as `medium` (slower, more accurate), and restart FluidAct. Models are kept in `~/.fluidact/whisper`; delete that folder to free the space. `FluidAct --transcribe <audio file>` tries the chosen recogniser on a recording.

**Spoken approvals.** You can answer an approval by saying "approved" or "I confirm", or "no". Outside a conversation, press ⌥⇧Space first. "Yes" alone is not enough, hard-to-undo actions still need a click, and a spoken approval covers that one action only. FluidAct cannot tell whose voice it hears. macOS may require Dictation to be on in System Settings > Keyboard.

## Troubleshooting

- **Allow does nothing, or FluidAct keeps asking for Screen Recording or Accessibility after a rebuild.** macOS ties permissions to the app's signature, and builds without a certificate get a new one each time. In System Settings > Privacy & Security, select FluidAct, click −, then reopen FluidAct and click **Allow** again. Or run `tccutil reset ScreenCapture ai.fluidgrids.fluidact` and `tccutil reset Accessibility ai.fluidgrids.fluidact`.
- **The menu bar icon is missing.** On Macs with a camera notch, icons can hide behind it when the menu bar is full. Everything in its menu is also in the panel's **⋯** menu, and **⌥Space** opens the panel.
- **Speech recognition doesn't work, or says Dictation is off.** Turn on Dictation in System Settings > Keyboard, and let it download the language for your region.
- **"Hey …" doesn't respond.** Check the panel's status: it may be paused because you were away, during a call or on battery, as set in Settings > Voice. Touching the mouse or keyboard turns it back on. If it never wakes, choose **Teach again** in Settings > Voice.
- **It's slow.** Choose a faster model or less thinking in Settings > AI, and Apple's recogniser in Settings > Voice. The action log shows where the time goes.

## Uninstall

Quit FluidAct, then delete `/Applications/FluidAct.app` and the `~/.fluidact` folder. To remove its saved key and sign-in first, use **Remove saved key** and **Sign out** in Settings > AI.

## How it works

The code is a Swift package. `Sources/FluidActCore` holds everything that can be tested without a screen, and `Sources/FluidAct` the app.

- `APIPlanner` runs the conversation over the ChatGPT, Claude or Gemini API. `Brain` uses Claude Code instead, with its built-in tools off.
- `MCPServer` gives Claude Code FluidAct's tools over a private Unix socket.
- `Policy` decides what runs, what asks and what is refused. These are fixed rules, not model output.
- `Tools` carries out each action, and `Mac` reads windows and menus through Accessibility, falling back to screenshots.
- `AppData` works with Calendar, Reminders, Contacts and Notes.
- `RunningProcess` runs commands and coding agents in their own process group, and `Sandbox` limits what they can touch.

See [CONTRIBUTING.md](CONTRIBUTING.md) to build, test and change it.

## Credits

Whisper runs through [WhisperKit](https://github.com/argmaxinc/WhisperKit) (MIT), copied into `Vendor/WhisperKit`. It includes code from [swift-transformers](https://github.com/huggingface/swift-transformers) (Apache 2.0).

The stop-key check, preview mode, paste check and timeout rule were inspired by [Freefall](https://github.com/walidboulanouar/freefall) (MIT). No code was copied.

## Privacy

FluidAct sends no data to Algoshred. Your requests, and what it reads to carry them out, go to the AI you choose. Speech is recognised on your Mac, and keys stay in your keychain. Details are in [PRIVACY.md](PRIVACY.md).

## Contributing

Bug reports, ideas and pull requests are welcome. Issues labelled [good first issue](https://github.com/BurdenOff/fluidAct/labels/good%20first%20issue) are a good place to start, and questions are welcome in [Discussions](https://github.com/BurdenOff/fluidAct/discussions). Changes are listed in [CHANGELOG.md](CHANGELOG.md). See [CONTRIBUTING.md](CONTRIBUTING.md), and please report security problems privately, as described in [SECURITY.md](SECURITY.md).

## Licence

Copyright 2026 Algoshred Technologies Private Limited. Licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for included software.

OpenAI, ChatGPT, Codex and Skydive are trademarks of OpenAI. Claude and Claude Code are trademarks of Anthropic. Google and Gemini are trademarks of Google. FluidAct is not affiliated with or endorsed by any of them.
