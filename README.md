# MirrorNotes

A private journal for iPhone and Mac where the AI runs on the device. After you write, it gives you a short daily reflection that quotes a sentence from your own entry, word for word. No account, no sign-in, and no AI step uses the network.

- App Store: https://apps.apple.com/app/id6769007201
- Website: https://mirrornotes.org
- How the AI is kept to what you wrote, with every test result: https://mirrornotes.org/how-it-works.html

## How the AI works

`LocalLLMService` picks an engine per request:

- **Apple Foundation Models** (iOS 26+, Apple Intelligence devices) when it is available.
- **Gemma 3 1B** (Q4_K_M GGUF) through llama.cpp otherwise. The model file is downloaded once from `models.mirrornotes.org`; it is not in git.

Small models invent details about someone's day, so the daily reflection doesn't let the model paraphrase facts:

- **Gemma:** a GBNF grammar, built per reflection, only allows a verbatim sentence from the entry as the quote, followed by one short lowercase feeling line.
- **Foundation Models:** structured output (a quote field and an insight field). The app checks the quote is in the entry and runs each insight sentence through `FMDailyGuard` (`mirror/Core/Services/FMDailyGuard.swift`). Up to 3 attempts, then a fixed fallback line.
- Outside English, the model only picks the quoted sentence and the app adds fixed translated text.

Prompts and grammars live in `mirror/Core/Services/InsightService.swift`.

## The test rig

`tools/llmrig` runs the app's exact Gemma path on a Mac (same GGUF, same vendored llama.cpp package), and `tools/llmrig/fm` does the same for Foundation Models. Every prompt change is measured there on synthetic cases before it ships, with the plan and pass rule written down before the run:

- `tools/llmrig/README.md`: Gemma method, cases and results
- `tools/llmrig/fm/RUBRIC_FM.md`: Foundation Models rubric and every round, including the failures

No real journal text is used in the rig, fixtures or tests.

## Features

- Unlimited entries, typed or voice, with photos; full history and local full-text search
- Daily reflection, starting after 3 entries
- Ask your journal questions, answered on the device (from 7 entries)
- Weekly digest on Sundays, monthly report in the last week of the month
- Mood check-ins, mood timeline, and a mood alert when your 3 most recent days with a mood reading are negative
- Widgets, Control Center controls, Siri / Shortcuts quick capture, Apple Watch app, Mac app
- iCloud sync through CloudKit (your own private iCloud database)
- UI in 10 languages: English, Spanish, Japanese, Simplified Chinese, German, French, Brazilian Portuguese, Korean, Italian, Russian

## Pricing

Writing, reading, search and iCloud backup are free, forever. The AI features are a subscription (Core or Deep, monthly or yearly), with a 7-day free trial for new subscribers. US prices: Core $7.99/mo or $49.99/yr, Deep $11.99/mo or $69.99/yr; other storefronts have their own local prices. Reflections, digests and reports you already have stay readable on every plan. Subscriptions go through Apple IAP via RevenueCat.

## What the app contacts

- `models.mirrornotes.org`: model file downloads (Gemma, and the optional search model)
- Apple and RevenueCat: subscriptions
- Your own iCloud account, if sync is on

Journal text goes only to your own iCloud (when sync is on). None of the others receives it, and generating a reflection never uses the network.

## Building

- Xcode 27, iOS 17.6+ (Foundation Models needs iOS 26+), macOS 14+, watchOS 10+
- Open `mirror.xcodeproj` (no workspace; Swift packages resolve inside the project)
- llama.cpp wrapper: local package `Packages/SwiftLlama` (patched; see its `PATCHES.md`)
- Subscription testing: `mirror/Products.storekit`

```bash
xcodebuild build -project mirror.xcodeproj -scheme mirror \
  -destination 'generic/platform=iOS Simulator' -configuration Debug
```

Without the Gemma model file and on a device without Apple Intelligence, AI features show their fallback card.

## Layout

```
mirror/            iOS app: App/, Features/ (Write, Entries, Insights, Settings, …), Core/ (Models, Services, …)
Mac/               Mac app
MirrorWatch/       Apple Watch app
MirrorWidgetExtension/   widgets and controls
tools/llmrig/      off-device model test rig
mirrorTests/, mirrorUITests/
```

## Built with Claude Code

Much of this code was written with Claude Code (the co-authored commits say so). `CLAUDE.md` and `.claude/` are the working notes it reads. Some of them describe older plans and are kept as history.

## License

Copyright (C) 2026 Pudari Lokesh

Licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)**. You can use, study and modify the source; a modified version you distribute or run as a service must also be released under AGPL-3.0. See [LICENSE](LICENSE).
