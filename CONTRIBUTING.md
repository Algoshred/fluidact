# Contributing

Thanks for helping. Bug reports, ideas and pull requests are all welcome.

## Building

You need macOS 14 or later and Xcode 16 or later (or its command line tools).

    swift test               # run the tests
    scripts/build.sh         # build dist/FluidAct.app
    scripts/build.sh --install   # also copy it to /Applications

Sign builds with your own Apple Development certificate if you have one: macOS then keeps FluidAct's permissions between builds. Without one the app is signed ad hoc, and you may have to allow Accessibility and Screen Recording again after each build.

Useful while working:

- `FluidAct --ask "…"` runs one request in the terminal.
- `FluidAct --render <folder>` (debug builds) draws every screen to pictures, so you can check a design change without clicking through the app.
- `FluidAct --transcribe <audio file>` tries speech recognition on a recording.

## Layout

- `Sources/FluidActCore`: everything that can be tested without a screen: the AI providers, the safety rules (`Policy`, `Yolo`, `Sandbox`), tools and settings.
- `Sources/FluidAct`: the app: panel, pill, Settings, voice and the menu bar.
- `Vendor/WhisperKit`: a copy of WhisperKit. Don't change it here; update it from upstream.

## Pull requests

- Keep each one to one change, and explain why it is needed.
- Add or update tests in `Tests/FluidActCoreTests`, especially for anything in the safety rules.
- Changes that make FluidAct ask less, or let it do more without asking, need a clear case for why they are safe. When in doubt, it should ask.
- Run `swift test` before you open the pull request.

By contributing, you agree that your contribution is licensed under the Apache License 2.0, as the rest of the project is.

Please follow our [code of conduct](CODE_OF_CONDUCT.md).
