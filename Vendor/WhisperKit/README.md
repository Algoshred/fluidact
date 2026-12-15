# WhisperKit

Copied from https://github.com/argmaxinc/WhisperKit, branch `main`, commit `e9c583783b1e1d4e01b283b426401392f0bac47e`.

Only `Sources/WhisperKit` and `Sources/ArgmaxCore` are here, unmodified. The rest of the package (command line tool, TTSKit, SpeakerKit, tests) is left out, so FluidAct needs no outside packages. The targets are defined in FluidAct's `Package.swift`.

WhisperKit is under the MIT License (`LICENSE`). `Sources/ArgmaxCore/External` comes from Hugging Face's swift-transformers, under the Apache License 2.0 (`NOTICES`).

To update, replace both source folders, `LICENSE` and `NOTICES` with those from a newer commit, and change the commit above.
