# Changelog

All notable changes to FluidAct are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [0.1.0] - 2026-12-16

The first public release. There is no ready-made download yet: build it from source as the README describes.

### The assistant
- A voice assistant for macOS that you give a name. Wake it with "Hey" and that name, press ⌥⇧Space, or type.
- Uses your apps by reading windows through Accessibility, including web pages in Chrome and other Chromium browsers, and falls back to screenshots.
- Works with Calendar, Reminders, Contacts and Notes directly: list and add, never change or delete.
- Chooses commands from any app's menu bar.
- Runs terminal commands in a sandbox, and hands coding tasks to Claude Code or Codex.

### Choosing the AI
- Your ChatGPT plan (Sign in with ChatGPT), your own Claude or Google Gemini API key, or Claude Code on your Mac.
- Keys and sign-ins stay in your login keychain.

### Safety
- Fixed rules decide what runs, what asks and what is refused. Hard-to-undo actions need a click.
- Commands run in a macOS sandbox. Some are refused outright.
- Esc twice stops everything. Your own mouse and keyboard always win.
- Preview Only mode, a record of every action, and blocked apps.
- Optional YOLO mode, which runs routine actions without asking and still asks about risky ones.

### Voice
- Speech recognised on your Mac, with Apple's recogniser or Whisper.
- The wake phrase learns how you say the name, and turns the microphone off while you're away, during calls or on battery.
- Spoken replies, and approvals by saying "approved" or "no".

### The app
- A floating panel with a minimized pill that shows what it is doing, and a Settings window.
