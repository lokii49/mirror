# MirrorNotes roadmap

**The single roadmap.** Day-to-day work for a branch lives in that branch's backlog (latest: `3.1.10-backlog.md`, plus the audit `audit-2026-12-09.md`). This file keeps what is open across releases, the gates and the settled decisions. Consolidated 2026-10-11 from `3.1.0-roadmap.md`, `3.0.9-product-plan.md`, `platform-roadmap.md`, `macos-design-plan.md` and `mac-parity-audit.md`, which were then deleted. Read them in git history (before the deleting commit) if a detail is missing here. Open work refreshed 2026-12-15 against 3.1.10/3.1.11; status and First session on 2026-12-28 against 3.1.13.

**Legend.** **[owner]** needs the owner's hands (signed build, device, App Store Connect, a decision). **[rig]** needs an llmrig round first (N ≥ 10, rubric written before running). **[unverified]** comes from earlier notes.

---

## Where it stands (2026-12-28)

| | Status |
|---|---|
| iOS 3.1.13 (64) / Mac 1.1.13 (64) | iOS live (App Store, released 2026-12-17). Merged to `main` (ed1d018, 2026-12-28). Free gets one reflection a week, a trial opens Ask at 3 entries, Entries shows the way to the first reflection. |
| iOS 3.1.14 (65) / Mac 1.1.14 (65) | Submitted 2026-12-30 from 862ecbff, released automatically on approval. The first reflection no longer stops when you leave Insights, the paywall fix under First session, and import from Day One. Mac goes from 1.1.12 to 1.1.14 (1.1.13 was never released). |
| 3.1.15 | Next: import from Apple Journal, Journey and Daylio (local branch `3.1.15-import-apps`). |
| Paid tiers | On since 3.1.8 (15 Nov 2026). Tier from RevenueCat only. |
| Owner check due | First real Sunday-evening weekly digest (13 Dec 2026): look at it. |
| Downloads | Unknown. Pull App Analytics before growth spend. |

---

## Open work

Shipped in 3.1.10/3.1.11 and removed from this list: collection icon/colour pickers, Ask in a collection, Mac sidebar collections and saved views, Mac Today streak/week mood/Log Mood, Mac timed check-in, Mac hover/keyboard/focus pass, one New Entry window, Japanese search split, the 2026-12-09 audit fixes and mockup batch (paywall when plans can't load, trial line, quiet purchases, Ask tile, large text, backup times, lapsed Ask). Mac daily word goal shipped in 3.1.8; Brain View has trackpad pinch and pan (`BrainSceneView.magnify(with:)`, `scrollWheel(with:)`); the Daily Reflection widget says "DAILY REFLECTION" (`mirror/Widget/DailyNudgeWidget.swift`; the old "DAILY NUDGE" catalog keys are unused).

### Code, unblocked
- Mac tests: `macNightlyIsDue`, `MacQuickCaptureModel`, `MacGlobalHotKey`, the Mac reader and PDF export are untested (`mirrorTests` is iOS-only).
- `DailyReflectionTimingTests` skip silently without a model; five screenshot-only tests assert nothing; `DocumentScannerTests` hangs when the phone locks.
- `NoteEditorRenderCostTests` stops at 10k characters; reader and Mac thumbnails for unreadable photos unchecked.
- Retrieval rig: measure it/pt/ru/ko/zh. To replace the hosted embedding model, publish a new path and SHA, never the same URL.

### First session (found 2026-12-15, a read of the Free first-run path)
Fixed in 3.1.12: the first reflection waited for the reminder time (8 PM by default); nothing started after the Gemma download finished; the first-reflection notice came a day late.
Fixed in 3.1.13: a Free user's reflection stays on the Today card for its Monday–Sunday week (and Free gets one a week), so the paywall can still follow it; Entries counts down to the first reflection, offers the model download and shows the reflection; a first generation that throws offers Try Again.
In 3.1.14: leaving Insights while the first reflection was being written cancelled it ("didn't finish"; reproduced on the Mac 2 of 2, fixed 3 of 3; on the iPhone simulator 2 of 3 without the fix, 0 of 3 with it). Also in 3.1.14 (`FirstReflectionPaywall`): the paywall also follows a first reflection read on Entries (5 s on screen), and on Insights it waits for another sheet, a pushed page or a tab change instead of being lost.
Still open:
- `FirstReflectionUITests` covers the paywall on Entries and Insights, once per device, one opened by hand, and waiting for an open entry (iPad, an opened Duo), search typing, an Undo toast, What's New, and leaving and returning. App Lock is covered by the waiting rule's unit tests only. An entry open beside the list has no close button on iPad, an opened Duo and the Mac, so the paywall then usually follows on Insights (the Mac's Today), or on Entries once a save or a delete closes the reader.
- Still no paywall for someone who neither opens Insights nor stays on Entries for 5 s within 3 days of the first reflection.
- **Fixed in 3.1.12 (59): the model download was about 80 times slower than the connection.** iOS ran the background session's transfer at about 0.15 MB/s over the internet on an iPhone 14 Pro (two runs from models.mirrornotes.org, one from another server; about 90 minutes for Gemma), while an ordinary session on the same phone and Wi-Fi got 11 to 13 MB/s. The download now uses an ordinary session while the app is on screen and moves to the background session, with its resume data, when the app leaves. Checked on the 14 Pro against the real server: full download about 65 s; leave and return; pause and resume; finish in the background; ended in the background and reopened. The owner saw the slow download by hand on an iPhone 13 (2026-12-15). Build 60 adds: the screen stays awake during an on-screen download (hands-off run on the 14 Pro finished in under 100 s; an automated run may not auto-lock, so repeat by hand), and a network drop carries on in the background session instead of stopping at Try Again (not tested: needs airplane mode by hand). Not checked: the fix in a TestFlight build on a second phone, mobile data, the Mac (unchanged, never measured).
- Left open from the 3.1.12 review (2026-12-15), both unconfirmed: a network drop at the moment the download moves between its two sessions may restart it from zero (about a minute at the new speed); a reinstall whose entries sync before its old reflections can get one more first reflection at once.
- `EntryFiltersUITests.testClassicCombinedFilters` still fails at the pinned switch on the iPhone 17e simulator. "Pinned only" works when tapped alone in a one-switch test (2026-12-15), so the failure is in the test's long sequence, not in the filter.

### Reflections and AI (every item here is [rig])
- FM quoting the prompt's `Mood: X. Source: written entry.` line (19% fallback on round 12's held-out cases vs 3.6% in CLAUDE.md).
- Hospital-day wording: two variants got through 10/10 where the shipped prompt was refused 10/10.
- `SecondQuoteTests` fails on iOS 27.1 (NLTagger treats sentence-initial "Exam" as a name → `FMDailyGuard.restoreNames`).
- Model-written reflection styles: Plain and Question FAILED round 12; nothing new without a passing round.
- Deferred [owner]: FM daily reflection with today-only context (the rig never tested the background brief).

### Owner
- Device checks: drop a photo from another app on iPhone/iPad (3.1.10 8b); iCloud import and Siri while the app is open, two devices (9); Apple Watch app on a real watch (10).
- Leftovers from the 2026-12-09 audit: L7 (sandbox purchase offline), W9 (on device), M11 and App Lock on Mac widgets (on a Mac).
- Siri phrases and the nudge notification in a non-English system language.
- Native review of `needs_review` strings (app ~426, widgets 95, watch 33, notification 13 as of 2026-12-04).
- Apple Watch App Store screenshots; Mac App Store screenshots and new Mac string translations.
- Bump `PhotoMarkerRepair.flag` to `.v2` in the first release after most devices are off 3.0.9.
- Export: open the exported package in Obsidian and Notion and document fidelity limits. No compatibility claims before that.
- Website Core list still says "Home screen widgets" (Quick Write is now Free): reword or keep.
- Portfolio integration (MirrorNotes + TinyAct + Timer): 5 decisions open (doc outside the repo: `mirror-workspace/.claude/portfolio-integration.md`).
- Import from other journals. Day One's JSON export is in 3.1.14: checked against a third-party importer's sample export and through the real folder picker (iPhone simulator); the import unlocked the first reflection, which quoted the entry written that day. A reflection made only from old imported entries is covered by a unit test, not yet seen in the app. Limits: the export must be unzipped first; bold, italic and highlights become plain words; videos, PDFs, locations, weather and entries dated after today are left out (the preview says so). Undoing an import now shows its result (the message never appeared before). Apple Journal, Journey and Daylio (CSV) readers are planned for 3.1.15 (owner, 2026-12-30); a re-import must keep Day One's ids and digests, pinned in `DayOneImportTests`. Diarium and Diaro: no sample export yet.

### Stretch
- Source citations for Ask, digest and report (audit existing source metadata first; quotes must match the source).
- Related moments (entry links, backlinks and custom templates have shipped).

### Won't do now
- Incremental editor read-back (11.2 ms per keystroke at 50k is inside a frame; revisit only if real entries get much longer).

### Platform
- visionOS: start with the "Designed for iPad" availability toggle (no code), then a native target sharing the Mac abstractions. Brain View is the spatial candidate. llama.cpp has the `xros-arm64` slice; add `.visionOS(.v1)` to `SwiftLlama/Package.swift` when needed.

---

## Verify in production [owner]
- Install over the previous version; sheet layout on iOS 17/18.
- Restore offer and local backup (`LocalJournalBackup`, `JournalRestoreCopy`); whether `JournalSafety`'s `eventChangedNotification` fires under SwiftData (if not, "Not backed up" never shows).
- Widget and lock screen never show the second quote.
- Hospital-day `refusedDayNudge` on an Apple Intelligence device.
- Two devices plus a 3.0.8 client keeping `collectionID`; cross-device Delete Everything.
- Real ja/zh/ko keyboards; shake, three-finger undo and iPad ⌘Z; VoiceOver pass and accessibility text sizes; manual kill-and-relaunch draft check.
- Mac signed build: Touch ID, ⌥⌘J under the sandbox, a real check-in notification click, widgets on hardware, backup on resign-active, the app-switcher cover, What's New, widget window reuse.
- Notification Content Extension on a real device (the 3.1.2 build was checked on the 14 Pro in English).

---

## Growth (owner-led, parallel)
Order, measuring after each step (impressions → page views → installs → trials) before stacking channels:
1. Apple Search Ads, $10/day for two weeks.
2. Show HN, Thursday 9 AM–12 PM ET ("on-device AI journal, now on Mac, never invents what you didn't write").
3. Product Hunt relaunch with the Mac app as the news.
4. Promo-allowed subreddits: r/SideProject, r/iosapps, r/BuildInPublic, r/indiehackers.
5. Mac channels: Mac App Store editorial nomination, MacStories / 9to5Mac tips.
6. Housekeeping:
   - Four awesome-list PRs are still open as of 2026-10-11: tehtbl/awesome-note-taking#89, dreamingechoes/awesome-mental-health#78, pluja/awesome-privacy#879, janhq/awesome-local-ai#131. Bump or close them.
   - The mirrornotes.app name collision can't be fixed: win on mirrornotes.org SEO and App Store search.

App Store title "MirrorNotes: AI Journal, Diary" and the "adhd" keyword are live in all 10 locales (checked 2026-10-07). The 24/7 marketing routine is disabled (2026-09-20).

---

## Acceptance gates (carried from the 3.0.9 product plan)
- **Search:** combined filters, quotes/exclusions, diacritics, CJK, empty queries, unavailable keys, edits/deletes/sync and transcript updates behave the same on both platforms. Highlights stay accurate after Unicode normalization. Warm search p95 ≤ 150 ms at 2,000 entries and ≤ 300 ms at 5,000 (measured 2026-10-09: 39 / 98 ms).
- **Saved views:** survive restart and sync, keep Any/All semantics and sort, handle timezone and day changes. Concurrent edits need a documented conflict policy and a real two-device test.
- **Writing:** force-quit and backgrounding during edits or media saves never lose acknowledged draft content. Failed writes never show Saved. IME text never duplicates or disappears. Long-entry typing p95 ≤ 50 ms input-to-frame.
- **Collections:** moving, deleting and renaming work offline and sync. Missing collection references resolve visibly without hiding entries. Collections and saved views take part in Delete Everything, backup/restore and export/import. Test sync arrival order and concurrent deletion vs movement.
- **Export/import:** round-trip text, formatting, dates, moods, tags, collection membership, photos, audio and transcripts (synthetic fixtures). Duplicate filenames and Unicode are safe. Interrupted or low-storage runs preserve the journal. UUID collisions, path traversal and size limits are tested.
- **Links (if built):** rename/preview changes, target deletion, sync order, partial export, cyclic links and round-trip imports work. Backlinks are authored references only, never inferred.
- **Paid release:**
  - live product configuration checked;
  - signed iOS/Mac purchase lifecycle passed;
  - free access confirmed;
  - migration and restore passed;
  - transition policy final;
  - store text and paywall truthful.
  - `allFeaturesFree` flips only as part of that release. Never infer entitlement failure from a network error. No journal text in analytics.

## Sync and CloudKit notes (carried from the platform roadmap)
- Sync needs the same container (`iCloud.com.lokesh.mirror`) in every target's entitlements, the same Apple ID with iCloud on, and the **same CloudKit environment**. TestFlight and App Store builds use Production; Xcode-run builds use Development and won't see App Store data.
- New `@Model` types or fields need the schema deploy to Production before any TestFlight/App Store build (seed with `--seedCloudKitSchema` on a simulator signed into iCloud, then delete the seed rows).
- Sync is eventual and rides on silent push.
- Insights stay in the one synced store (decision 2026-10-01): the Ask cap and the 24h cache count `Insight` rows. If duplicate reflections ever appear across devices, de-duplicate on `periodIdentifier` rather than splitting the store.
- Mac has no `BGTaskScheduler`. Generation runs on app-active plus a 3–6 AM `NSBackgroundActivityScheduler` pass while the app is open; a closed Mac catches up at the next launch.

---

## Standing rules
- CLAUDE.md security rules apply; fixtures and rig cases use synthetic text only.
- Any prompt, `@Guide`, guard or grammar change needs an llmrig round first (N ≥ 10, rubric first).
- New CloudKit record types need the schema-deploy gate.
- Device tests run on the iPhone 14 Pro with a separate bundle id (`tools/testing/`), never the real app; ask before using the iPhone 13.
- New features are standalone surfaces (own sheet, storage, entry point) unless asked otherwise.

## Settled: don't reopen without new evidence
- Longer FM reflection (2–3 sentences, V1f): FAILED rig round 10.
- Extra app-built lines (mood trend, theme, streak): declined; only the second quote shipped.
- Loosening the Gemma grammar back to free prose: measured ~0/40 faithful.
- "Practical" reflection style (a tip every day): rejected; good and neutral days get no tip.
- Save keeps switching to Entries (Write view UX item 7, owner 2026-10-09).
- Journal key stays `WhenUnlocked` (owner 2026-10-11): background generation while locked is a no-op.
- Native macOS, not Catalyst (llama.cpp has no Catalyst slice).

**Never:** Android, web, social features.
