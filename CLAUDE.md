<!-- Copy of the workspace CLAUDE.md (mirror-workspace/CLAUDE.md), committed 2026-10-10 so Claude cloud sessions get the project rules. Paths below are written from the workspace folder: "mirror/tools/...", "mirror/.claude/..." and "mirror/Packages/..." are "tools/...", ".claude/..." and "Packages/..." from this repo root; "mirror/Core/..." and "mirror/Features/..." are the same. Keep both copies in sync. -->

# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Repo Is

**mirror** — a local-first, privacy-first AI journaling iOS app. All AI runs on-device (Gemma 3 1B via `LocalLLMService`). No cloud AI backend.

**Spec docs** (`mirror-technical-spec.md`, `mirror-ios-backend-implementation.md`, `mirror-claude-code-prompts.md`) describe an earlier Cloudflare Worker + Supabase architecture that has been superseded. **CLAUDE.md is now canonical.** Ignore any spec doc references to Cloudflare Worker, Claude API, `worker.ts`, Supabase, or Apple Sign In.

- `mirror-strategic-features.md` is referenced by earlier notes as the product-strategy doc but is not present in this repo — treat any claim sourced to it as unverified until it's found or rewritten.

---

## Architecture

> **UPDATED**: AI runs fully on-device via local LLM (Gemma 3 1B). `worker.ts` and Cloudflare Worker path are retired. Prompts live in `InsightService.swift` only.

```
iOS (SwiftUI + SwiftData)
├── Local storage: SwiftData
├── Cloud sync: CloudKit (automatic, free, private)
└── AI: LocalLLMService (Gemma 3 1B, on-device, no network)
```

**Core privacy guarantee**: Journal entry text NEVER leaves the device. All AI inference is on-device. No server, no logging, no database for journal data. Only the generated insight is saved (on-device via SwiftData).

**SwiftData replaces SQLite** — iOS 17+. CloudKit sync is one line: `ModelConfiguration(cloudKitDatabase: .automatic)`. No custom SyncService needed.

**Local LLM replaces Cloudflare Worker** — `LocalLLMService.swift` runs Gemma 3 1B on-device. All system prompts live in `InsightService.swift`. `worker.ts` is retired.

**RevenueCat** — sits between app and Apple IAP. Handles purchase flow, receipt validation, renewal, cancellation, webhooks.

---

## Subscription Tiers

| Feature | Free | Core ($7.99/mo or $49.99/yr, US) | Deep ($11.99/mo or $69.99/yr, US) |
|---------|------|------------------------------|------------------------------|
| Write entries (unlimited, forever) | ✓ | ✓ | ✓ |
| Read all past entries | ✓ | ✓ | ✓ |
| Full-text search (local) | ✓ | ✓ | ✓ |
| iCloud backup | ✓ | ✓ | ✓ |
| Daily Nudge | ✗ | ✓ | ✓ |
| Ask (15x/month) | ✗ | ✓ | ✗ |
| Ask (unlimited) | ✗ | ✗ | ✓ |
| Weekly Digest | ✗ | ✓ | ✓ |
| Home screen widget | ✗ | ✓ | ✓ |
| Monthly Deep Report | ✗ | ✗ | ✓ |
| Mood Timeline + full analytics | ✗ | ✗ | ✓ |
| Mood Alerts (3 consecutive negatives) | ✗ | ✗ | ✓ |

**Free tier principle**: "Your data is always yours. You pay for the AI layer. Never punish free users for writing." Free users get ALL their entries, ALL history, forever. No 30-day limit.

**Ask cap**: Core = 15/month. Deep = unlimited. Cut immediately — no grandfathering.

**Paid plans are on (since 3.1.8).** Everything was free until 15 November 2026: 3.1.6 and 3.1.7 decided it by date (`allFeaturesFree(now:)`) so the paid build could be installed early. 3.1.8 removed the free period, the cutover switch on app-active, the "Early Access" Settings wording and the paid-plans notice sheet (`PaidPlansNotice`); the `paid-plans-314` and `insights-stay-316` What's New cards stay as history. The tier comes from RevenueCat only. Debug runs can pin a plan instead (`SubscriptionService.pinnedTier`): the unit-test host and `--uitesting` run as Deep, and `--forceTier=free|core|deep` picks another. New subscribers get the 7-day trial (owner, 2026-10-20; plan `mirror/.claude/3.1.6-paid-build.md`). Launch restores with RevenueCat's silent `syncPurchases`, never `restorePurchases`, and Free users don't see Talk It Out. Offer codes (for example a creator's custom code) are redeemed in-app from Redeem Code on the paywall and Settings › Subscription (StoreKit `offerCodeRedemption`; iOS, and the Mac app on macOS 15+ since 3.1.8 through `RedeemCodeSheet`; not the iPhone app running on a Mac); codes are made in App Store Connect, never in the app. **Free keeps reading what was already made** (owner, 2026-10-20): saved daily reflections, weekly digests and monthly reports stay visible on every tier, cards and widgets included; a tier that can't generate an insight sees the saved one or the lock, never a state that promises a new one.

App Store Connect products:
- `mirror_core_monthly` — $7.99/mo, 7-day free trial
- `mirror_core_yearly` — $49.99/yr (~48% savings), 7-day free trial
- `mirror_deep_monthly` — $11.99/mo, 7-day free trial
- `mirror_deep_yearly` — $69.99/yr (~51% savings), 7-day free trial

Those are the US prices, scheduled in App Store Connect to start 2026-10-18 (owner, 2026-10-17; before that: $2.99 / $29.99 / $4.99 / $49.99, which had only a 16% annual discount against the category's 30–55%). **Every other storefront has a custom price, not Apple's equalization**: territories sit in five purchasing-power bands (World Bank price level, capped by income), each band a USD target that Apple's own equalization turns into the local point. B1 (US, UK, DE, CA, AU, …) = the US prices; B5 (India, Nigeria, Egypt, Pakistan, Vietnam, …) = Core $1.99 / $12.99, Deep $2.99 / $17.99, so India is ₹199 / ₹1,299 Core and ₹299 / ₹1,999 Deep. The anchor was chosen so India lands on ₹199 / ₹299 monthly. Apple does **not** auto-adjust custom prices for FX or tax changes, so the table is re-run about yearly. Plan, per-territory table with payouts, and the scripts that regenerate and write it live outside the repo in `mirror-workspace/marketing/pricing/`. Group levels: both Deep = 1, both Core = 2 (fixed 2026-10-17; they had been price-ordered 1–4). **The yearly products' "monthly payment plan" (Apple's pay-the-annual-price-in-12-instalments option, `planType: MONTHLY`) is turned off** (owner, 2026-10-17): it had been on in 173 territories with the instalment set equal to the plain monthly price, and Apple requires instalment × 12 to stay within about 1.0–1.2× the upfront yearly price, which blocked the yearly price change in 231 territories. The plain monthly products cover monthly payers. Re-enabling it is a deliberate product decision (set the instalment near upfront ÷ 12 per band); the territory lists it had are backed up with the pricing scripts.

All four are in one subscription group ("MirrorNotes"), so an upgrade replaces the old plan, and Apple gives **one free trial per Apple ID across all four**: after any trial, no other plan has one. The paywall promises the trial only when RevenueCat says the product is still eligible (`SubscriptionService.trialEligibleProductIDs`); copy anywhere (notice, release notes, App Store description) says "for new subscribers", never "every plan".

RevenueCat setup:
- Entitlement `core` — maps to mirror_core_monthly + mirror_core_yearly
- Entitlement `deep` — maps to mirror_deep_monthly + mirror_deep_yearly
- Offering `core` — contains mirror_core_monthly + mirror_core_yearly
- Offering `deep` — contains mirror_deep_monthly + mirror_deep_yearly

**Prices shown in the UI are never typed in (from the build after 3.1.3 (21); 2026-10-17).** The paywall, Settings, the What's New tier chips (`CardTier.pricingLabel`) and the widgets' locked states show StoreKit's `localizedPriceString` for the user's storefront. Widgets can't run RevenueCat, so `SubscriptionService.loadProducts` publishes the monthly strings to the app group (`widget.price.coreMonthly` / `deepMonthly`, read by `WidgetShared.lockedTierLabel`); until a price arrives they show just "Core"/"Deep". Every one of the 175 storefronts has its own price (India ₹199, Germany 8,99 €, UAE AED 22.99 for Core monthly), so a literal `$7.99` is wrong everywhere but the US. The table above is USD only.

---

## AI Model

`LocalLLMService` routes each generation through `FoundationModelEngine` (Apple's on-device Foundation Models framework, iOS 26+, Apple Intelligence-capable devices only) whenever it is available, and uses bundled **Gemma 3 1B** (llama.cpp) only when it is not — unsupported OS, ineligible device, Apple Intelligence off, or model not ready — or when Foundation Models cannot work in the text's language (Russian today: `FoundationModelEngine.supports(languageCode:)`). **A device that has Foundation Models never falls back to Gemma after a Foundation Models failure** (guardrail refusal, exhausted context): the error reaches the caller, which shows its own honest card (since 2026-10-02). `InsightService` doesn't branch behavior on which engine ran, but `LocalLLMService.generate` does report it (`LLMEngine`, `.foundationModels`/`.gemma`, plus `.search` for English Ask on Gemma, where no model runs) for diagnostic attribution — saved on `Insight.generatedByEngine`, synced, and shown only when Settings › About › "Show how insights are made" is on (`GenerationDetails.key`, off by default: GEMMA/FM engine tags and the "How this was generated" sheet; Sentinel-only until Sentinel was retired in 3.1.8). No cloud API, no cost per user either way.

**System prompts** live in `mirror/Core/Services/InsightService.swift` — `DAILY_REFLECTION_FM_SYSTEM`, `DAILY_NUDGE_GEMMA_INSTRUCTIONS`, `WEEKLY_DIGEST_SYSTEM`, `WEEKLY_DIGEST_GEMMA_INSTRUCTIONS`, `ASK_SYSTEM`, `MONTHLY_REPORT_SYSTEM`, `MONTHLY_REPORT_GEMMA_INSTRUCTIONS`, `EMOTION_DETECT_SYSTEM` (`DAILY_NUDGE_LEGACY_SYSTEM` is retired: never sent, kept so "How this was generated" can show it for older reflections). Edit there, not here.

**Daily nudge, weekly digest and monthly report on Gemma are grammar-constrained (since 2026-09-26/27)**: English ones that run on Gemma use `*_GEMMA_INSTRUCTIONS` plus a GBNF grammar (`groundedNudgeGrammar` / `groundedDigestGrammar` / `groundedMonthlyGrammar`) that forces `You wrote, "<verbatim sentence from the entry>" You seem…/That sounds…`. For the daily reflection, Gemma writes only that one feeling sentence (since 2026-09-30). On difficult moods the app appends a fixed tip (`groundedNudgeTips`); good and neutral days get none. With a tip slot, Gemma added a tip ~100% of the time, whatever the mood. About half were breathing or mindfulness, and about a fifth were walk or tea. Don't loosen it back to free prose: with the old free-prose prompt (now `DAILY_NUDGE_LEGACY_SYSTEM`), Gemma 3 1B measured ~0/40 faithful (invented "The rain outside…" openers), and even a faithful free-prose prompt swaps people/turns plans into events. Outside English (de/es/fr/it/pt/ru/ja/ko/zh), Gemma only *picks* the quoted sentence(s) and the app composes fixed translated text around them (`groundedLocales` in InsightService.swift) — edit those strings there. **Follow-up chip on Gemma is grounded too (since 2026-09-28).** Gemma picks one numbered part of the draft under a literal grammar, and the app composes the question around it (`What's underneath "…"?`). The code is `groundedFollowUpPlan` + `FOLLOW_UP_GEMMA_*` in InsightService.swift. The other languages' strings are `pickFollowUp`/`partsLabel`/`followUpQuestion` in `groundedLocales`, generated from `mirror/tools/i18n/grounded_locales.py`. Languages outside the 10 get no chip on Gemma. Talk It Out's guided questions are still free prose (rig: 67/70 invented nothing).

**English Ask on Gemma runs no model (since 2026-10-24).** It shows the sentence closest to the question from the retrieved entries, word for word with its date, under "The closest things you've written:" (`InsightService.rankedAskAnswer`). "Closest" means EmbeddingGemma's score when Smart Search's model is installed (`SemanticSearchService.sentenceScores`), otherwise the most question terms (`askTerms`). The mood routing of `groundedAskCandidates` still applies, and the answer is saved with engine `search` ("SEARCH · NO LANGUAGE MODEL" in "How this was generated"). It still counts toward Core's Ask cap (owner, 2026-10-24). Why: on `tools/llmrig/ask`, Gemma's pick among the 40 grammar options was relevant 21% of the time, against 95% for the closest sentence; without Smart Search the numbers were 8% against 23%. Other languages on Gemma keep Gemma's grammar pick until they get their own round. With the search model, the second-closest sentence follows when its own score is ≥ `askSecondQuoteFloor` (0.45; held-out round 2: 94% of shown sentences relevant, every second one, 19% of answers get two). Word-match scores always show one. Ask's in-chat Smart Search offer isn't shown where Foundation Models answers (owner, 2026-11-06); Settings › Smart Search still offers the model there, and Ask's retrieval uses it whenever it's installed (keyword R@10 .07 vs .76 on paraphrased questions, on either engine).

**The daily reflection on Foundation Models is structured, one prompt for every language it supports (since 2026-10-02).** Free prose invented something in ~95% of English FM outputs on a strict pass, so FM fills two `@Generable` fields with `DAILY_REFLECTION_FM_SYSTEM` (`FoundationModelEngine.generateDailyReflection`): a quote and a short insight. *English:* the app finds the quote in today's entries and shows it in the entry's own words, and the insight is checked sentence by sentence by `FMDailyGuard` (feeling words from the entry or its mood, no invented names/scenery/"never before", no "feel missing"); up to 3 attempts (`InsightService.structuredFMNudge`), saved as `You wrote, "…" …` with the fixed `groundedNudgeTips` on hard days; if all fail, a fixed mood line after the verified quote, else the honest card; Gemma never answers there. Measured shown PASS 98% (fallback 3.6%), `mirror/tools/llmrig/fm/RUBRIC_FM.md`; on round 12's 10 fresh held-out cases (2026-10-09) fallback was 19% (81/100 shown), with one case at 10/10, where FM quoted the prompt's `Mood: X. Source: written entry.` line. See RUBRIC_FM.md round 12. *de/es/fr/it/pt/ja/ko/zh:* the same prompt plus the "respond in <language>" line; the model's quote is kept only if `FMDailyGuard.matchOption` finds it among the entry's own quotable sentences (characters, not words; a quote that is the whole entry becomes its first sentence), then the app's fixed translated mood line from `groundedLocales` follows (`InsightService.structuredFMLocalizedNudge`). The model-written insight is NOT shown outside English: `FMDailyGuard` is English word lists and cannot vouch for it. Round 9: 240/240 shown, 0 errors. *Russian* (not on Apple's list) stays on Gemma's grammar path. *Any other language* (nl, sv, da, tr, vi …) gets the honest card: no model runs. Change the prompt, the `@Guide` text, `FMDailyGuard` or the matcher only with a new rig round. Digest/monthly/Ask on FM are unchanged. A longer FM insight (2-3 sentences, V1f) FAILED rig round 10 (2026-10-04): it rewrote quotes and the extra sentences were mostly recitation or nonsense, so the guard still keeps at most 2. **FM declines ordinary days set at a hospital, clinic, ICU, funeral home, therapist, court or police station** (round 11; arrives as `LanguageModelError.refusal`, see `FoundationModelEngine.isSafetyRefusal`): when all 3 attempts are declined, `refusedDayNudge` shows the day's first sentence and the fixed mood line, with no tip. Round 12 lead (untested as a fix): two prompts that changed only the insight wording got through on the hospital case 10/10 while the shipped one was refused 10/10.

**English reflections are shown with an app-picked second quote (since iOS 3.0.8 / Mac 1.0.1).** Where the app renders today's reflection (iOS card in both themes, Mac board, "How this was generated"), an English grounded reflection gets `You also wrote, "<sentence>"` before any hard-day tip: another whole sentence from the same day's entries, word for word, chosen by `InsightService.secondGroundedQuote` (longest whole sentence of at least 4 words ending in .!?…, no quote marks, not overlapping the main quote; nothing when there isn't one). No model writes or picks it. **It is never stored in `Insight.content`**: `reflectionWithAlsoQuote` builds it at display time, because reflections sync and 3.0.7 / Mac 1.0 and earlier would read a stored second quote with their old parsers (leaking it to the widget and lock screen). The widget, notifications and past-reflection rows show the stored text unchanged.

**Reflection styles (since 3.1.0, branch `3.1.0`).** Settings > Journal > Reflection (Core only) picks how *today's* reflection reads in the app: Gentle (today's shape), Quiet (the verified quote only, plus the English second quote), Curious (the quote plus the app-built follow-up question; falls back to Gentle when the entry has nothing else to ask about). Nothing is model-written. Like the second quote it is display-time only: `InsightService.reflectionForDisplay` (in `ReflectionStyle.swift`) wraps `reflectionWithAlsoQuote`, `Insight.content` stays in the Gentle shape old versions parse, and the widget, notifications, past-reflection rows and "How this was generated" show the stored text. Per device (`@AppStorage("reflectionStyle")`), no CloudKit schema. A model-written style needs an llmrig round first: Plain and Question both FAILED round 12 (2026-10-09), so none is built; "Practical" (a tip on every day) was rejected because good and neutral days get no tip. Design: `mirror/.claude/3.1.0-reflection-styles.md`.

Measure prompt changes off-device with `mirror/tools/llmrig` (README has method + numbers) before shipping them.

---

## MVP Scope — Do NOT Build

```
❌ Android / Web
(Mac, then visionOS: on the roadmap — see `mirror/.claude/roadmap.md`)
❌ Social features (never — private by design)
❌ Export to Notion/Obsidian (Phase 2)
❌ Multiple journals (Phase 2; one-level collections have shipped, see Data Flow › Kept-out collections)
❌ Custom AI personas (Phase 3)
```

> Mood timeline, Monthly deep report, and Mood alerts are now **shipped** as Deep tier features.

---

## Shipped Beyond This Spec (as of 2.0.9)

The app has grown past what the rest of this doc describes. Not exhaustive, but these are load-bearing and not documented elsewhere in this file:

- **Sentinel mode: retired in 3.1.8 (owner, 2026-11-07).** It was an alternate HUD theme (mono/ember, Comms/Briefing/Log/Transmission). The Display mode picker is gone and engine details moved to Settings › About. **3.1.9 removed the dead Sentinel rendering branches** (classic arms kept, no pixel change; the onboarding theme step and the XP/rank row went with them) and restyled "How this was generated" in Paper & Ink. **3.1.10 removed the plumbing** (no pixel change): the `appDisplayMode` environment value, `UserProfile.displayMode`, every `isSentinel`/`displayMode` parameter (palettes are `HighlightPalette.colors` / `TextColorPalette.colors`), the unused uppercase `sentinelTitle`/`sentinelNote` strings on banners and cards, the dead HUD pieces (`SentinelGridBackground`, `ViewfinderCorners`, `inkDeep`), the widgets' and notification extension's Sentinel chrome (`sentinelBg`, `widget.displayMode` is no longer written or read) and the render harnesses' Sentinel cases. 3.1.10 also deleted `GamificationEngine`/`SentinelRank` (XP and rank; nothing called them after the rank row went) and the 21 uppercase strings this cleanup left unused. The older unused keys went too (128 in the app catalog, 29 in the widgets': retired daily prompts, Sentinel HUD text, keys replaced by newer wording; each checked against the code first). Xcode's "stale" mark is not proof a key is unused: the notification extension's catalog marks all 13 of its keys stale, yet `NudgeContentView` uses every one, so check the code before deleting a stale key. Still there on purpose: the stored `displayModeRaw` (synced; 3.1.7 and earlier still read it and treat nil as Classic, so nothing writes it now), the `DisplayMode` enum, `hadChosenSentinel`, which drives a one-time What's New note (`sentinel-retired-318`, iPhone/iPad only, flagged on first appearance through `DeviceFeature.usedSentinelKey`), and `--forceDisplayMode=` (DEBUG; any value; only creates the onboarded profile when there is none). `ember` is a live Paper & Ink colour (paywall button, mood alert, Mood Map), not Sentinel. Don't add new Sentinel branches.
- **Paper & Ink (3.1.8, owner 2026-11-07)** — the default look. `MirrorTheme.inkBase/inkMid/inkRaised/inkBorder` are the paper ground, sheet, raised sheet and hairline (`paperGround`/`paperLine` alias them; `WidgetTheme` and `MacTokens` mirror them, `WidgetThemeTokenTests` asserts). Cards have one soft shadow; `inkHero` is the one raised surface per screen (today's reflection). Titles are serif: navigation bars through `MirrorNavigationAppearance` (inline + large, Dynamic Type), Entries through `SerifNavigationTitle`, plus Write's day, Insights section headings and the reader's date. Entries rows (option D): flat between hairlines, mood rule at the left edge, serif day numeral, a short first line (≤60 chars, with more after) as a serif title (`EntryRowText.split`), a 56 pt `EntryThumbnail` for entries with photos, tags in the meta line, and Today / Yesterday / This week / Earlier labels in the current month.
- **Brain View** (`Features/Insights/BrainView*.swift`) — a constellation visualization of recurring entry terms, Deep tier only. Backed by `ThemeExtractionService`.
- **Foundation Models engine** — see AI Model section above.
- **Siri App Intent** — `AddJournalEntryIntent` (`Core/AppIntents/`), quick-capture via Siri/Shortcuts.
- **App Store review prompt** — `ReviewRequestManager`, milestone-based, wired into `WriteView+Actions` and `AddJournalEntryIntent`.
- **8 widgets** (Still Open since 3.1.9: unticked checklist items from an app-written snapshot, ticks queued and applied on app-active by `StillOpenWidgetSync`; list Core, add buttons every plan), plus 2 iOS 18 controls (New Entry, Log Mood; `MirrorWidgetExtension/MirrorControls.swift`) — see `MirrorWidgetExtension/MirrorWidgetExtensionBundle.swift`. The controls only open `mirror://write` / `mirror://mood-checkin` and work on every tier.
- **Text size (Dynamic Type, since the 2026-10-24 UI pass).** Interface text uses `.scaledFont(size, weight:, design:)` and reading text `.readingFont(size:)` (both `MirrorTheme.swift`): the size is the default-setting size and it grows with the user's text size. Don't add fixed `.font(.system(size:))` or `.font(MirrorTheme.mono(n))` in app views; the exceptions are `Text` concatenation, chart axis labels, `typeScale`/`toolbarIconSize` sites and widgets. Layouts that must change at accessibility sizes use `ViewThatFits` or `lineLimit` ranges; avoid adding `@Environment(\.dynamicTypeSize)` to small shared views (on `ModelDownloadButton` it made Settings crash in Debug on device).

---

## Staged Onboarding (Critical)

Gated on entries, not days: a weak reflection before there's real writing causes churn.

```
Entry 1:    3 onboarding questions + write first entry
Entry 1-2:  No AI. Insights card: "First reflection unlocks after 3 entries" + "N more entries to go"
Entry 3:    First daily reflection (code: Daily Nudge) unlocks: 3 readable entries, on any days
            (InsightViewModel.resolvedNudgeState + runDailyNudgeIfNeeded)
            → Show paywall AFTER first reflection ("this is what you get every day with Core")
7+ entries: Ask (AskState.minimumEntries = 7); weekly digest on Sundays once the week has 3 entries;
            monthly report in a month's last 7 days once it has 10
```

Paywall conversion is highest right after the user feels the value. Never before.

---

## Security Rules

```
1. NEVER log journal entry text anywhere
2. Journal text never leaves the device — all AI is on-device
3. Max entry text sent to local LLM: 10,000 chars (truncate oldest entries first)
4. Cache all insights — never regenerate within 24h. One owner-approved exception (2026-09-28): a second daily reflection the same day, only when today's first covered earlier days' writing and the user has written today since (`InsightService.allowsAnotherReflectionToday`) — at most two per day. Second owner-approved exception (2026-09-30): the one-time regrade of the latest weekly digest and monthly report written by pre-grammar Gemma (`PreGrammarInsightRegrade`), which inserts a newer row even inside 24h; once per device, latest period only, never Foundation Models output
```

---

## iOS Project Structure

Layout is derivable via `ls`/`find`. Notable additions not obvious from a first pass: `Settings/` has ~9 screens (`ProtocolSettingsView`, `ArchiveSettingsView`, `ManualSettingsView` = About, and the DEBUG-only `DiagnosticsSettingsView` = Developer); `Core/` also has `AppIntents/`, `Services/FoundationModelEngine.swift`.

---

## Data Flow

**Writing**: `WriteView` → `modelContext.insert(Entry)` → SwiftData → CloudKit sync automatic.

**Insight generation**: `InsightService` → `LocalLLMService` (Gemma 3 1B, on-device) → returns insight text → iOS saves `Insight` to SwiftData cache. No network call.

**Search**: `SearchService` — local only, filters SwiftData entries by keyword. Entries search (`EntrySearch`) matches folded substrings. **Japanese and Chinese typed without spaces (3.1.10)**: a word with kanji, kana or hanzi is split with NLTokenizer (`EntrySearch.words(in:)`: 東京旅行 → 東京|旅行; single hiragana and a short list of Chinese function characters such as 很/的/了 left out; fewer than two words, no split). An entry matches the whole string or all its words anywhere; the whole phrase ranks higher; quoted words and excluded `-words` stay whole. The excerpt and the reader highlight the phrase where the entry has it, else the words (`EntrySearch.values(of:in:)`); touching words are one reader match. Chosen on a synthetic table (`3.1.10-backlog.md` item 14). Ask's keyword retrieval is separate and unchanged.

**Photos in entry text (one token per line, always)**: a photo is a `[[mirror-photo-N]]` token on a line of its own. Never put two tokens on one line: 3.1.7's reader (`EntryDetailView`, line by line) and the Mac codec (end-anchored pattern) would show the raw tokens. Rows of pictures are drawn at display time (`PhotoPlacement`): in a run of 2+ photo-only lines, a landscape first picture (a map) stays full width and the rest are square tiles (a row of three in the reader, iPhone and Mac, and in the iOS editor since 3.1.9: `PhotoRowLayout`, the layout manager's delegate, moves each tile line's fragment up beside the one before, layout only, so the text still has one photo per line and every caret, tap and hold reads the moved fragments; photo drag finds its slot between tiles by x; while any tile is drawn the editor turns off UIKit's lazy layout (`allowsNonContiguousLayout`), which otherwise left a later tile at a stale place when the text was set again, and its text container is `PhotoRowTextContainer`, never limited in height: UIKit keeps a non-scrolling text view's container as tall as the view, and TextKit dropped a tile it first tried to stack below that height). Inline style ranges count a photo as one character. **Photo size (3.1.9)**: Small / Medium / Full Width is `InlineStyleRange.photoSize` on the photo's one inline character (`PhotoSize.swift`); the token never changes. A sized photo ("full" included) is drawn alone, out of any row of thumbnails. Thumbnail stores `"thumbnail"` (`PhotoSizes.thumbnail`): in a row it is the row's tile (as no size is), and on a photo alone it draws one square tile. **One rule: `PhotoPlacement` (PhotoSize.swift)** decides, per photo, what is drawn, which menu item is ticked (what is drawn, never what the stored value would mean) and what each choice stores (nothing when no size already draws it that way: an unneeded range makes Mac 1.1.8 read-only). The editor's drawing, the iPhone menu, the reader and the Mac picker all call it; don't re-derive rows anywhere else. Spaces around a token don't break a row; a blank line, a line of spaces or words do; a photo sharing its line with words is full width and has no Thumbnail. The iOS editor keeps each photo on its own line (`keepsPhotoOnItsLine`, one rule for every edit): an edit that would newly put a photo on a line with words or another photo (typing beside it, Backspace over the break, a selection deleted, cut or pasted over) keeps a line break on the photo's side; Backspace over the break itself moves the caret. Keyboards that compose (Japanese, Chinese, Korean) are left to build the word; its line break goes in once the word is finished (`keepPhotoOffComposedLine`, 3.1.10): when marked text is committed (Japanese, Chinese), or, for the Korean keyboard, which uses no marked text and rebuilds the syllable before the caret, at the first character that isn't a letter or digit (space, Return, punctuation), or when the caret leaves the line or editing ends. A break added mid-syllable split 한 into ㅎㅏㄴ. Real keyboards are checked by `PhotoLineInputMethodUITests` (simulator or phone, no setup: the app is launched with Korean, Japanese Romaji and Pinyin offered via `-AppleKeyboards`, each picked from the globe's touch-and-hold list; a simulator pastes a picture, a phone uses `--demoSuggestion=run`, since a test runner can't write a device's pasteboard). Xcode Cloud runs unit tests only, so run these after editor changes. A photo's link (a Suggestion's map) stays on the photo: words typed right after it never take it (`dropPhotoLink` on the typing attributes; `dropPhotoLinkBeforeCaret` after each change, since the phone's Korean keyboard swaps syllables in with the photo's attributes). A selection with photos in it, deleted or typed/pasted over, removes each photo with its picture and its paragraph style (`handleChange`, `removeInlinePhoto`), and a pasted U+FFFC with no photo behind it is dropped: every attachment character is a photo, one token and one picture each. Edits made in code (`insertText`) don't come back through `shouldChangeTextIn`; use `applyAsKeyboardEdit`. **Copy / Cut / Paste with photos (3.1.9, iPhone and iPad)**: a selection with photos in it goes on the clipboard as a `PhotoFragment` (PhotoFragment.swift; private type `org.mirrornotes.editor-fragment`: the lines in order, each words or a photo's picture, size, link and tile look; never token text or photo numbers) beside the words as plain text for other apps (`MirrorEditorTextView.copy/cut/paste`). Paste puts the lines in under the caret's paragraph as lines of their own, words as plain text, pictures appended with the next numbers, in one change (`PhotoFragment.inserted`, `WriteView.pastePhotoFragment`); a selection gives way first. A plain selection still uses the system's Copy. **Mac paste (3.1.10)**: a picture on the clipboard (image data with no text, or image files copied in Finder) attaches to the entry like a drop (`MirrorNSTextView.paste` → `onDropImages`, Write only); anything else pastes as plain text. Paste stays enabled for it (`validateUserInterfaceItem`): the editor is rich text with `importsGraphics` off, so AppKit greyed Paste out for an image-only clipboard and ⌘V did nothing before. Checked by `--macSnapshot --macEditorSelfTest` (section 10, private pasteboard), which Xcode Cloud doesn't run. `PhotoEditSequenceTests` runs random edit sequences (copy, cut and paste included) against these invariants; run it after any change to the editor's delegate. A photo keeps its look until its size is changed: when deleting a neighbour or breaking a row would turn a tile with no size of its own full width, it stores "thumbnail" (`PhotoPlacement.keepingTiles`). **Adding photos (since 3.1.9)**: the paperclip inserts at the caret like paste, drop and Suggestions (`setSuggestionText`); Mac still appends at the end. **Mac 1.1.9 edits entries with photos between lines** (owner option A, 2026-11-15): each such photo is one U+FFFC in the Mac editor carrying its token number and size (`NoteEditorCodec.editorDisplay` / `textFromEditor`), drawn as a fixed tile; `photoLineEdit` keeps it on its own line; Size and Remove stay in the photo strip (`removingPhoto` renumbers tokens wherever they are); `canEditOnMac` allows it only when each photo is alone on its line and the round trip is exact. Trailing photo numbers are kept, not rewritten 0…n-1 (`appendingPhotoTokens(to:numbers:)`). Pictures alone inserted after a photo line join its row with no blank line (`SuggestionInsert.inserted`, `joinsRow`); a Suggestion's block keeps its blank line. 3.1.8 draws such photos full width and drops the size on edit; Mac 1.1.8 makes an entry with a sized or linked trailing photo read-only.

**Suggestions from your day (3.1.8)**: `SuggestionInsert.read` turns a Journaling Suggestion into a Heading title, short lines (🎵 song · 🎧 podcast · 🏃 workout · 📍 place · 👥 people · 👟 steps · 📅 event), up to 4 pictures (a 16:9 route or place map first) and a mood; `WriteView.applySuggestion` inserts it once the pictures are ready (cursor on an empty line below them). Places, songs, podcasts, events and the map carry ordinary inline links (`InlineStyleRange.linkURL`, since 3.1.0) to Apple Maps / Music / Podcasts searches; a route's map links to its middle, never its trimmed ends. Tapping a linked picture opens the link (editor and reader). DEBUG `--demoSuggestion=run|music|place` (with `--scratchDraftStorage`) inserts a synthetic one for captures.

**Entry links (3.1.8)**: links (`mirror://entry/<uuid>`, `EntryLinks`) need 3.1.8 on every device: 3.1.7 / Mac 1.1.7 keep only http(s) links, show them as plain text and drop them from `inlineStyleData` on the first edit of that entry.

**Noticing journal changes (since 3.1.8, audit 2026-11-04)**: views that cache work over the whole journal key their `.task(id:)` on `JournalRevision.shared.value` plus counts (`JournalCacheKey`), never on a hash of every entry computed in `body`. The counter goes up on any model-context save that changed something and on a finished CloudKit import, then once more ~400 ms later for merges. That hash read every entry's stored fields on each body evaluation (67–75 ms at 5,000 entries, 64% of the Entries tab's main-thread time). Edits must still save right away, as they do today; the list's `EntryDecryptCache` re-reads fields once per revision. Measure with `tools/perf/mac_baseline.sh` (`PERF_OPTIMIZED=1`); it launches the Debug binary by path because `xctrace --launch` started the installed App Store app.

**Kept-out collections (Scratch, since 3.1.8)**: a collection can be kept out of reflections and insights (Organize › collection › Keep out of reflections; Organize offers a ready-made Scratch collection with it on until one exists). The flag is `keepOutOfInsights` in the collection's encrypted `Payload` (optional: synthesized Codable can't default a missing key), so no CloudKit schema change. Kept-out entries still count as writing (Entries, search, heatmap counts, streaks, the writing reminder) but never feed a model, a chart, an alert or a widget mood: filter at the source with `InsightScope` (`InsightScope(context:)` in runners, `InsightEntriesMemo` over a view's `@Query`), not inside InsightService. Any new code that reads entries for an insight, mood aggregate or model call must go through it. Mood auto-detection and Write's follow-up question skip them. Reflections already made aren't regenerated. Versions before 3.1.8 ignore the flag, still read those entries for their own reflections, and drop the flag if they rename the collection. Archives carry it. **Scratch Note sheet (3.1.8, 2026-11-07)** uses Write's `NoteEditorTextView` (checklists, numbered and bulleted lists, saved as paragraph styles through `ScratchNotes.save(_:textStyleData:inlineStyleData:in:)`, which trims blank lines and moves the styles with them) and offers **Remind me…** (`ScratchReminders`): permission is asked when a time is picked; on save, one local notification that says only "Scratch note reminder" (never the note's words) and opens `mirror://entry/<id>`. Device-local (not synced), cancelled (pending and delivered) by `EntryTrash.moveToTrash`, Delete Everything (`cancelAll`) and undoing an import; on app-active `ScratchReminders.dropOrphans` drops any whose note is gone (deleted on another device); not re-armed on restore. Settings' Notifications switch leaves them alone. A `mirror://entry/<id>` link whose entry is missing opens the Entries list and is cleared.

**Collection icon and colour (3.1.10, owner 2026-12-06)**: picked on the collection's page and in the **New collection sheet** (`NewCollectionSheet`), which every "New collection…" opens (Organize, Write's collection menu, Move to, the selection bar). Colour shows on the icon, the picked Entries chip, Organize's tile, the active filter pill and Write's collection label; menus stay untinted. `CollectionAppearance` in `Features/Entries/CollectionAppearance.swift`: `colorIndex` in the encrypted `Payload` (already there since collections shipped, so no schema change) indexes a **frozen** list: 0 = no colour (the old grey; picked chip stays plum), 1 Rose, 2 Sand, 3 Olive, 4 Mint, 5 Aqua, 6 Sky, 7 Iris; new colours go on the end; an unknown index draws as none and is kept. The palette was picked away from the mood colours and the plum accent and checked at 4.5:1 in both themes with opaque tints; change it only with that check redone. Orchid was dropped (too close to plum). Older versions keep the colour and never draw it.

**Ask inside one collection (3.1.10, owner picked the top-bar menu 2026-12-06)**: Ask's top-bar menu (Mac: title bar) limits the next question to one collection. It starts at All entries every visit and past answers carry no collection label: both are defaults the owner hasn't decided on, not owner picks. It lists only collections not kept out, and isn't shown in Brain View's sheet. `InsightService.ask(question:entries:scope:)` always gets the whole readable journal: retrieval scores only the collection (`SemanticSearchService.search(…, among:)`) but the index's coverage and refresh still see every entry, because `refresh` drops the vectors of entries it isn't given. Never pass only a collection's entries to Smart Search. The collection's name never reaches a prompt; a no-answer inside a collection becomes the app's own "You haven't written about this in <name> yet." (`scopedAskNoAnswerPhrases`). It is **not saved and costs none of Core's 15** (owner, 2026-12-06): AskView shows it until the next question or a change of collection, with "Ask all entries instead" under it, and only that re-ask counts. Ask's 7-entry gate counts the whole journal.

**Weekly Digest trigger**: generation runs only on Sundays, from app-active, the nightly `BGProcessingTask`, or the single app refresh (`com.lokesh.mirror.dailyNudge`, re-armed ~10 min out on every backgrounding), which also runs the digest and monthly report gates before the nudge (since 3.1.2; the separate weekly/monthly refresh requests were never submitted before, and didn't stay pending beside the daily one on device). The digest's week is `DateHelpers.digestWeekIdentifier` — fixed ISO Monday–Sunday — never the locale week (`weekIdentifier`): in Sunday-first locales the locale week put Sunday in a new empty week and digests silently never generated (fixed 2026-09-27).

**Monthly Report trigger** (Deep only): generates during the last 7 days of the month (`DateHelpers.isInLastWeekOfMonth`) once the month has `monthlyReportMinimumEntries` (10) entries, via app-active + `BGProcessingTask` nightly pass — not on the 1st. User can also manually regenerate (respects 24h cache). `periodIdentifier` = `"2025-05"` format.

**Mood Alert** (Deep only): Checked every app-active + nightly. Fires a notification when the most recent 3 days *with a mood reading* are negative (Anxious/Overwhelmed/Frustrated/Drained/Sad/Numb), counting entry moods and mood check-ins with the day's latest reading winning. Days with no reading are skipped, the lookback is 12 days, and the newest reading must be within 2 days (`MoodLog.recentNegativeMoodDays`). It is not "3 consecutive entries".

**Mood check-in opening by itself**: iPhone/iPad open it on the first launch or return to the foreground after the check-in time (a fresh launch counts, owner 2026-12-07) (Settings › Daily check-in reminder + time); it waits for any root sheet (the Prompt widget's Write sheet included) and for a closing sheet to finish. The Mac (3.1.10, owner option C) opens it at the check-in time when MirrorNotes is in front and free (`MacMoodCheckInTrigger.canShowNow`: active, main window key, not locked, no editable text view holding the keyboard), else the first time it is; never brings the app forward. The Mac holds back the reminder banner exactly when `canShowNow` holds (`MirrorNotificationDelegate.macCheckInHandledInApp`), so each moment gets the sheet or the banner, never neither. Rules in `MoodCheckInPrompt` (due time, mood already logged today, kept-out excluded). **At most once a day across the person's devices** (owner, 2026-12-07): every presentation stamps `MoodCheckInShownDay`: the moment it was shown (`moodCheckInShownAt`, seconds since 1970) on the device and in iCloud key-value storage (entitlement `com.apple.developer.ubiquity-kvstore-identifier` on iOS and Mac), never a day string; each device asks "same day as now?" in its own calendar and time zone (`isShownToday`), so time zones, travel and non-Gregorian calendars work; a moment more than 10 minutes in the future (a clock set ahead) is ignored and replaced. 3.1.9's local day string `moodCheckInShownDay` is read on the upgrade day only. DEBUG `--testMoodCheckInPrompt` lets it run under `--uitesting`; captures: `--macSnapshotCheckInOnly=front|write|back|switch|reopen|logged`.

**Insight caching**: Before generating, check SwiftData for an existing `Insight` with a matching `periodIdentifier` and a `generatedAt` within 24h, and never regenerate inside that window. When today's newest daily reflection is the fallback, automatic triggers retry only after the writing it read changes (a text-free signature in `mirrorApp.fallbackRetrySignatureKey`, since 3.1.2); Try Again always runs. A digest/report regeneration that comes back as the fallback never replaces a real row for its period; the attempt is recorded per device and staleness counts from it (`InsightService.recordKeptRealRow`, 3.1.2).

The one exception is the daily reflection (2026-09-28). If today's reflection used only earlier days' entries and the user writes today, one more is made that day. If that extra attempt comes back as the fallback card, it isn't saved; the next try waits for newer writing (`mirrorApp.extraReflectionFailedAttemptKey`).

How the Today card behaves around this:
- **Next morning.** It keeps showing the latest reflection from yesterday or today while nothing new has been written.
- **Label.** It says "From what you wrote on <day>" when the reflection is about an earlier day (`InsightService.reflectedDay`).
- **Day boundary: 4 AM (since 3.1.7, owner 2026-10-26).** For reflections only, writing before 4 AM belongs to the day before (`DateHelpers.journalDay` / `journalDayStart`). It decides which entries are quoted together (`groundedNudgeSourceEntries`, the second quote), the day a reflection is about, the label, the widget's mood (`mirrorApp.journalDayMood`), and the "today's writing" check for the second reflection. A 12:30 AM entry is that night's writing, so it no longer uses up the next day's reflection. `periodIdentifier` stays the calendar day the reflection was made (synced; older versions read it that way). The entry list, heatmap, digests and mood alerts keep calendar days.
- **Past reflections.** The list keeps one row per (day it was made, day it's about).

---

## Known Gaps in Spec Code

Closed. All four items originally listed here (`VoiceInputManager.swift`, `CalendarHeatmap`, `OnboardingFlow.swift`, `BGAppRefreshTask` setup) are implemented and shipping as of 2.0.9 — `VoiceInputManager.swift`, `Features/Entries/CalendarHeatmap.swift`, `Features/Onboarding/OnboardingFlow.swift`, and the task registration in `mirrorApp.swift` all exist. No open gaps tracked here currently.

---

## Build Order (10 weeks)

Feature ordering rationale: Daily Nudge first (easiest AI, highest emotional impact, creates habit). Ask second (most engineering). Weekly Digest third (premium feel, less urgent).

1. **Weeks 1–2**: WriteView + SwiftData models + CloudKit sync + entry list. No auth.
2. **Week 3**: LocalLLMService (Gemma 3 1B) integrated + Keychain.
3. **Week 4**: Daily Nudge end-to-end — InsightService → LocalLLMService → SwiftData cache. Staged onboarding empty state.
4. **Week 5**: RevenueCat + Apple IAP + PaywallView (shown after first nudge) + subscription gating.
5. **Week 6**: Ask feature — AskView + SearchService (local keyword search) + on-device Ask prompt + usage counter.
6. **Week 7**: Weekly Digest — BGAppRefreshTask Sunday 7AM + on-device digest + digest card UI.
7. **Week 8**: Widgets (WriteWidget + NudgeWidget) + VoiceInputManager + OnboardingFlow + polish.
8. **Weeks 9–10**: TestFlight beta (20 real users). Measure D7 retention + paywall conversion. Fix critical bugs.
9. **Weeks 11–12**: App Store submission — screenshots, description, privacy policy, review.

---

## Commands

**iOS**: Open `mirror.xcodeproj` (there is no `.xcworkspace` — SPM packages resolve inside the `.xcodeproj`). The llama.cpp wrapper is a **local package** at `mirror/Packages/SwiftLlama` (vendored from lokii49/swift-llama-cpp @ a79abb8, patched — see its `PATCHES.md`; never reintroduce a `print` of sampling config or prompts there: grammars contain journal sentences). Build/run via Xcode (iOS 17+ target required for SwiftData; Foundation Models path additionally needs iOS 26+ and an Apple Intelligence-eligible device, else falls back to Gemma).

Command-line build check: `xcodebuild build -project mirror.xcodeproj -scheme mirror -destination 'generic/platform=iOS Simulator' -configuration Debug`

DEBUG launch flags for device and simulator captures (devicectl can launch but not tap): `--initialTab=entries|insights`, `--forceDisplayMode=classic` (any value: it only creates the onboarded profile), `--dynamicTypeSize=<DynamicTypeSize case, e.g. accessibility3>`, `--openBrainView`, `--openMonthlyReport`, `--openMoodTimeline`, `--openAsk`, `--openSettings`, `--openPaywall`, `--focusMode` (Write opens in focus mode), `--initialTab=write`, `--entriesSearch=<text>`, `--seedLongDraft` (with `--scratchDraftStorage`), `--boldText`, `--increaseContrast`, `--showScratchNote`, `--seedScratchListDemo` (+ `--seedScratchReminder`); light/dark through `-mirrorAppearanceMode light|dark`. devicectl: put app arguments after `--`. A launch without an onboarded profile (no `--forceDisplayMode=classic`) holds back queued sheets (`ScratchNotePresenter`, mood check-in).
