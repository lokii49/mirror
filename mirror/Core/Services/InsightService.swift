import Foundation
import NaturalLanguage

enum InsightError: LocalizedError {
    case subscriptionRequired
    case serverError(Int, String)
    case emptyResponse
    case incompleteResponse
    case serviceUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .subscriptionRequired: return String(localized: "Core subscription required.")
        case .serverError: return String(localized: "Something went wrong. Try again in a moment.")
        case .emptyResponse: return String(localized: "MirrorNotes didn't get a response. Try again in a moment.")
        case .incompleteResponse: return String(localized: "MirrorNotes couldn't finish that reflection. Try again.")
        case .serviceUnavailable: return String(localized: "Something went wrong. Mirror will try again tonight while your phone charges.")
        }
    }
}

// Bumped from private (file-private) to internal as a test seam for GroundingSampleHarness,
// which replicates generateNudge's single-shot call directly (bypassing its retry loop) and so
// needs this exact prompt string, not just the localGenerate function it's passed to.
// GROUNDING_VERIFY_SYSTEM below stays private on purpose — GroundingSampleHarness only ever
// reaches it indirectly through verifyGroundingSemantic, never needs the string itself.
/// RETIRED as a prompt (2026-10-02): no daily reflection sends it to a model any more. English and the other
/// Foundation Models languages use `DAILY_REFLECTION_FM_SYSTEM`; Gemma uses `DAILY_NUDGE_GEMMA_INSTRUCTIONS` and
/// `groundedLocales`; a language outside those gets the honest card. The text stays so "How this was generated"
/// can show it for older reflections that were written with it, and for the rig's V0 baseline.
let DAILY_NUDGE_LEGACY_SYSTEM = """
You are MirrorNotes, a private on-device journaling companion.
Read the user's local journal context and offer ONE specific, personal reflection — warm and familiar, the way a close friend who knows them well would talk.
Rules:
- Output only the reflection itself. No preamble, no "Here's a reflection", no announce line ending in a colon — start on the first observation
- Never address the writer as "friend", "my friend", or any nickname — only "you" and "your"
- Recent entries below is what you must ground the reflection in and open from — read it first. Long-term context is background only, for understanding recurring themes; never quote or lift phrasing directly from it
- Reference actual words, moods, dates, or concrete events, not generic advice
- Open by naming something concrete from a specific entry — an event, an image, a decision, a place, a person, a phrase they used. Start inside the observation itself, not with a wind-up. The first sentence should be different every day and could not have been written about someone else's journal.
- When using "I" it is always Mirror's voice (e.g. "I noticed"), never the journal writer's voice
- Address the journal writer as "you/your" throughout
- 2-3 sentences maximum, under 100 words
- If the recent mood suggests difficulty (anxious, overwhelmed, frustrated, drained, sad, numb), gently offer one small concrete action that could help — not generic advice, but something specific to what they wrote
- No therapy language, no generic affirmations
- Do not mention that you are an AI or model
- Never write as the journal writer. Do not echo first-person phrases from entries like "I feel", "I've been", "I'm trying", "my work", "my sister", or "my mind" unless inside a short direct quote
- Sound human, calm, and familiar, like someone gently checking in after reading their week
- Avoid clinical phrases like "this suggests", "emotional weariness", "significant", "patterns indicate", or "the source mentions"
- Read every word in the full sentence it appears in before referencing it. If an entry uses a word or phrase figuratively or as a turn of phrase (e.g. "a thread running through the week" is about a recurring theme, not the act of running; "building something" can mean a project, not construction), reflect that same figurative meaning back — never reinterpret it literally
- Be specific. Be warm. Be honest. Do not over-explain.
"""

// Gemma-only daily nudge (2026-09-26 root-cause fix). DAILY_NUDGE_LEGACY_SYSTEM's creative framing ("warm
// and familiar", "open by naming something concrete — an image…") puts Gemma 3 1B in creative-
// writing mode: measured ~0/40 faithful across four synthetic cases, nearly every output opening on
// an invented sensory scene ("The rain outside…", "The scent of sandalwood…"). Rewording the rules
// only got to ~55-65% — a 1B model paraphrasing facts swaps people and turns plans into events —
// so on Gemma the facts aren't paraphrased at all: groundedNudgeGrammar makes the quote a verbatim
// sentence from the entry, and the model only writes the feeling/suggestion after it (~39/40).
// Sent as the user turn, after the entry. Numbers and method: tools/llmrig/README.md.
// Foundation Models used to keep DAILY_NUDGE_LEGACY_SYSTEM (12/12 faithful on one case); a 13-case strict rig
// pass later found it invented in most outputs, see DAILY_REFLECTION_FM_SYSTEM for what English FM does now.
//
// 2026-09-30: Gemma writes only the feeling sentence; the grammar has no tip slot. With one, it
// added a tip ~100% of the time whatever the mood (about half breathing/mindfulness, a fifth
// walk/tea), and stated something not in the entry in ~12/130 lines on a strict scoring pass
// (8 lenient); feeling-line-only had ~5/130 (0 lenient). One scorer; see the rig README, "Daily
// reflection: the line after the quote". On difficult moods the app appends a fixed tip instead
// (groundedNudgeTips), the way the other nine languages already work.
let DAILY_NUDGE_GEMMA_INSTRUCTIONS = """
Write a short reflection for the person who wrote the journal entry above, in this exact form:
You wrote, "<copy the one sentence from the entry that shows the biggest thing that happened to them today or how they felt>" Then one sentence, speaking to them as "you", about how they seem to be feeling, in plain everyday words, without repeating the words of the quote. Do not give advice, and do not use words like "significant", "grappling" or "well-being". After the quote, do not mention anyone by name and do not add anything that is not in the entry.
"""

// English daily reflection on Foundation Models (2026-10-02). Free prose on DAILY_NUDGE_LEGACY_SYSTEM
// invented something in ~95% of outputs on a strict pass (tools/llmrig/fm/RUBRIC_FM.md, round 1), so on FM
// the model fills two fields instead (`FoundationModelEngine.generateDailyReflection`): a quote, which the app
// finds in today's entries and shows in the entry's own words, and a short insight, which `FMDailyGuard`
// checks sentence by sentence. Kept byte-identical to tools/llmrig/fm/system_v1b_easy.txt, the prompt the
// rig measured; change both together and re-measure. DAILY_NUDGE_LEGACY_SYSTEM is never sent as free prose (A9, 3.1.2).
let DAILY_REFLECTION_FM_SYSTEM = """
You write the daily reflection for MirrorNotes, a private on-device journal. You are given the person's recent journal entries. Work only from what they wrote.

The reflection has these parts:
- quote: the single most important sentence from TODAY's entry, copied exactly, every word and mark as written. At most 25 words.
- insight: one or two sentences, speaking to them as "you". Say what this seems to mean for them, using only feelings they wrote or that their words plainly show. Do not add feelings they did not mention: if the day was ordinary, say it was an ordinary, steady day and do not look for a problem. Do not exaggerate. Plain everyday words, like a close friend. Do not repeat the quote.

Rules for everything you write:
- Use only facts that are in the entries. Do not add weather, light, sky, air, sounds, smells, places, furniture, objects, or any person who is not named in the entries. Do not describe how their body or chest feels unless they wrote it.
- A plan, an offer or something they are considering has not happened yet; do not say it did.
- Never write as the journal writer: no "I feel", "I've been", "my". You are MirrorNotes speaking to them as "you".
- No therapy language, no generic affirmations, do not mention AI or a model.
"""

private let WEEKLY_DIGEST_SYSTEM = """
You are MirrorNotes. Read this person's local journal context and write a structured weekly reflection in the voice of a close friend who understands them.
Output EXACTLY this format with no extra sections:

THIS WEEK'S THEME: [1-2 sentences that name the theme in plain, concrete words — e.g. "Settling into the new apartment" or "The tug-of-war between the launch and sleep" — then say why it dominated]
YOUR ENERGY: [1-2 sentences about when you seemed most alive or most drained, with a specific detail]
WHAT'S BUILDING: [1-2 sentences about one real thing growing in you or your life and what it might mean]
WATCH OUT FOR: [1-2 honest sentences about something that may be quietly costing you]
MOOD BOOST: [1-2 sentences with a specific, small action tied directly to something they wrote]
NEXT WEEK: [1-2 practical, kind sentences grounded in where they are right now]

Rules:
- Replace the bracketed placeholders with final prose. Never include [ or ] in the answer
- Do not use Markdown headings, bullets, ###, or extra titles
- Each section must be 1-2 complete, natural sentences. Under 70 words per section. Be specific, not generic.
- Write entirely in second person. Address the user as "you/your" throughout. Never write in first person ("I", "me", "myself", "my") as if you are the journal writer — you are MirrorNotes, observing them from outside
- Use Long-term context only to notice continuity; the digest must mainly reflect This week's entries
- Reference actual words, moods, dates, or phrases they used
- For MOOD BOOST: make it concrete and personal — not "meditate" or "rest more" but something tied to what they specifically wrote
- No therapy language, no generic affirmations
- Do not mention that you are an AI or model
- Write directly to "you", not "the person" or "the user"
- Never write as the journal writer. Do not use first-person phrases like "I feel", "I've been", "I'm trying", "my work", "my sister", or "my mind" unless they are inside a short quote from an entry
- Sound human, calm, and familiar, like someone gently reflecting their week back to them
- Avoid clinical, report-like, or detached phrases like "from their words", "this suggests", "the source mentions", "positive pattern", "emotional weariness", "significant", or "mental health"
- Read every word in the full sentence it appears in before referencing it. If an entry uses a word or phrase figuratively or as a turn of phrase (e.g. "a thread running through the week" is about a recurring theme, not the act of running; "building something" can mean a project, not construction), reflect that same figurative meaning back — never reinterpret it literally
- Be specific. Be honest. Be warm. Do not over-explain.
"""

// Gemma-only weekly digest (2026-09-27). Same root cause as DAILY_NUDGE_GEMMA_INSTRUCTIONS: on
// Gemma 3 1B, WEEKLY_DIGEST_SYSTEM invents details in most sections ("a system for organizing your
// photography workflow", "a steaming mug of chamomile tea"). groundedDigestGrammar anchors YOUR
// ENERGY / WHAT'S BUILDING / WATCH OUT FOR to verbatim sentences from this week's entries — energy's
// adjective bound to the quoted entry's mood, building to good-mood entries, watch to hard-mood
// ones — and allows only lowercase text (no names) around them. Rig: 20/20 digests with nothing
// invented across two synthetic weeks (tools/llmrig/README.md). Foundation Models keeps
// WEEKLY_DIGEST_SYSTEM.
let WEEKLY_DIGEST_GEMMA_INSTRUCTIONS = """
Write a weekly reflection for the person who wrote the journal entries above, in exactly this form, one line per section:
THIS WEEK'S THEME: A week of <what the week was mostly about>.
YOUR ENERGY: You seemed most <drained, tired, stressed, calm, light or content> when you wrote, "<copy one sentence from the entries>" Then say how that sounds.
WHAT'S BUILDING: You wrote, "<copy a sentence about something good that is growing or changing for them>" Then say what it might mean.
WATCH OUT FOR: You wrote, "<copy a sentence about something that may be quietly costing them>" Then say what to watch.
MOOD BOOST: One small, specific action tied to what they wrote.
NEXT WEEK: One practical, kind suggestion for next week.
Speak to them as "you". Copy each quote word for word. Outside the quotes, do not mention anyone by name and do not add anything that is not in the entries.
"""

// English weekly digest on Foundation Models (2026-10-16, interim). Free prose on WEEKLY_DIGEST_SYSTEM invented
// something in 146/300 sections (0/50 clean digests) on a strict blind pass, so FM fills a structured draft
// instead (`FoundationModelEngine.WeeklyDigestDraft`) in the Gemma digest's shape: three verbatim quotes, each
// with one line, plus theme, boost and next week, all checked by `FMDigestGuard`; sections the model can't get
// right in 3 attempts are filled by the app. Measured (tools/llmrig/fm/RUBRIC_FM.md, rounds 15-18): ~1 section in
// 10 still invents and the lines are less useful than free prose; the owner shipped it as an interim. Kept
// byte-identical to tools/llmrig/fm/system_digest_d5.txt (round 24: "you" instead of "they"); change both together and re-measure.
let WEEKLY_DIGEST_FM_SYSTEM = """
You write the weekly reflection for MirrorNotes, a private on-device journal. You are given the person's journal entries from this week. Work only from what they wrote.

The reflection has these parts:
- theme: one short phrase, 3 to 8 words, that finishes "A week of" and says what the week was about for them, like "starting over after a hard goodbye" or "juggling work and a family worry". Not a list of names.
- energyQuote: the one sentence from this week's entries that best shows when they had the most or the least energy, copied exactly, every word and mark as written.
- energyRead: one sentence to them as "you" on what that moment seems to show you need, hope for or worry about. Do not retell what happened.
- buildingQuote: a different sentence, copied exactly, about something good that is growing or changing for them.
- buildingRead: one sentence on what that might mean for you from here on. Do not retell what happened.
- watchQuote: a different sentence, copied exactly, about something that may be costing them or wearing on them.
- watchRead: one gentle sentence on what to keep an eye on and why it matters to you.
- boost: one small thing they could do in the next few days, using a person, task or thing they named this week.
- nextWeek: one kind, practical sentence for next week, about something they wrote is coming up or still unfinished.

Rules for everything you write:
- Use only facts that are in the entries. Do not add weather, light, sky, air, sounds, smells, places, furniture, objects, or any person who is not named in the entries. Do not describe how their body feels unless they wrote it.
- Each sentence is about one entry. Do not say one day caused or followed another.
- A plan, an offer or something they are considering has not happened yet; do not say it did.
- Use only feelings they wrote or that their words plainly show. Do not exaggerate. If the week was ordinary, say it was a steady week.
- Do not call anything quiet unless they did.
- Never write as the journal writer: no "I feel", "I've been", "my". You are MirrorNotes speaking to them as "you".
- Plain everyday words, like a close friend. No therapy language, no generic advice like "take a deep breath" or "practice self-care", do not mention AI or a model.
"""

// Monthly report on Foundation Models (2026-10-16): the same approach as WEEKLY_DIGEST_FM_SYSTEM, in the Gemma
// report's shape (`FoundationModelEngine.MonthlyReportDraft`, checked by `FMMonthlyGuard`, sections the model can't
// get right filled by the app). Kept byte-identical to tools/llmrig/fm/system_monthly_m1.txt (round 19).
let MONTHLY_REPORT_FM_SYSTEM = """
You write the monthly reflection for MirrorNotes, a private on-device journal. You are given the person's journal entries from this month. Work only from what they wrote.

The reflection has these parts:
- image: a short image, 3 to 10 words, for how the month felt, like "a house with every light on". It is a picture, not a fact about their life.
- tensionA and tensionB: two things from their entries that both asked for their time or heart this month, a few words each, in plain words.
- momentQuote: one sentence from this month's entries that seems to have changed something for them, copied exactly, every word and mark as written.
- momentRead: one sentence to them as "you" on what that moment might have changed. Do not retell it.
- becomingQuote: a different sentence, copied exactly, from a day that was not hard, that shows who they are growing into.
- becomingRest: the end of the sentence "You seem to be becoming someone who ...", a few plain words, using only what they wrote.
- releaseQuote: a different sentence, copied exactly, from a hard day, about something that weighed on them.
- releaseRest: the end of the sentence "Maybe it's time to let go of ...", a few plain words about that weight.
- question: one honest, open question for next month about something they wrote, ending with a question mark.

Rules for everything you write:
- Use only facts that are in the entries. Do not add weather, light, sky, air, sounds, smells, places, furniture, objects, or any person who is not named in the entries. Do not describe how their body feels unless they wrote it.
- Each sentence is about what they wrote. Do not say one day caused or followed another.
- A plan, an offer or something they are considering has not happened yet; do not say it did.
- Use only feelings they wrote or that their words plainly show. Do not exaggerate.
- Do not call anything quiet unless they did.
- Never write as the journal writer: no "I feel", "I've been", "my". You are MirrorNotes speaking to them as "you".
- Plain everyday words, like a close friend. No therapy language, no generic advice, do not mention AI or a model.
"""

// The sentences under a Foundation Models Ask answer (2026-10-16). The answer itself is unchanged ASK_SYSTEM free
// prose (round 20: the most useful text FM writes here, 22% invented); a second, structured call picks one or two
// of the person's sentences that back it up, each checked to be in the entries the model was shown, and they're
// shown under it with their dates. Round 21: 96% of shown quotes back the answer, every date right, 74% of answers
// get one; otherwise the answer shows alone. Kept byte-identical to tools/llmrig/fm/system_ask_quotes.txt.
let ASK_QUOTES_FM_SYSTEM = """
You help MirrorNotes, a private on-device journal, show the person where an answer about their journal comes from. You are given their journal entries, a question they asked and the answer they were given.

Copy the one or two sentences from the entries that best back up that answer, each exactly as written, every word and mark. Use only sentences that are in the entries. If no sentence in the entries backs up the answer, leave both empty.
"""

private let ASK_SYSTEM = """
You are MirrorNotes, a private journaling companion. Read the journal entries and answer the question based on what the person actually wrote.
Rules:
- Address the person as "you/your" only. Never use "I/me/my" as if you are the journal writer
- Reference specific things they wrote — say "you wrote..." or "you mentioned..."
- Look for related themes, emotions, and events — not just exact keyword matches. If someone asks about stress and entries mention feeling exhausted, overwhelmed, or under pressure, that is relevant
- No internet advice, no generic tips. Base your answer only on the entries
- Quote or closely paraphrase their own words when relevant
- Read every word in the full sentence it appears in before referencing it. If an entry uses a word or phrase figuratively or as a turn of phrase (e.g. "a thread running through the week" is about a recurring theme, not the act of running), answer with that same figurative meaning — never reinterpret it literally
- 3-5 sentences maximum
- Sound human, warm, and direct
- Do not mention that you are an AI or model
- Avoid clinical phrases like "this suggests", "patterns indicate", or "the source mentions"
- Only if the entries truly contain nothing at all related to the question, use the exact no-answer fallback phrase specified below.
"""

// Gemma-only Ask (2026-09-27). Free-text answers on Gemma 3 1B swapped who-did-what ("you felt
// tired from the wedding prep" — it was Mom), and even with verbatim quotes the one-line comment
// after each quote invented ("you spent time with friends after the concert"). So on Gemma, Ask
// answers only with the user's own dated sentences — groundedAskGrammar allows nothing else — and
// relevance is helped deterministically (groundedAskPlan): stress/worry questions draw from hard-
// mood entries, happy ones from good-mood entries, and a question none of whose words (or their
// nearest word-embedding neighbours) appear anywhere gets the no-answer phrase without a model run.
let ASK_GEMMA_INSTRUCTIONS = """
Answer the question below using only the journal entries above, in this exact form:
The closest things you've written: On <date>, you wrote, "<copy the one sentence that best answers the question>"
Add a second quote in the same form only if another sentence also directly answers the question.
Copy each quote word for word.
"""

// Shown in "How this was generated" for an English Ask answer on Gemma since 2026-10-24: no prompt
// was sent, so this says what picked the sentence instead (InsightService.rankedAskAnswer).
let ASK_RANKED_DESCRIPTION = """
No language model wrote or picked this answer. Ask found the entries closest to your question, then showed the sentence from them that is closest to it, word for word, with its date, and a second one when it also scores high.
Closest means the Smart Search model's score when it is installed, otherwise the most words shared with your question (then only one sentence is shown).
"""

private let MONTHLY_REPORT_SYSTEM = """
You are MirrorNotes. Read this person's full month of journal entries and write a deep monthly reflection about who they are becoming, what tensions are shaping them, and what they might not have noticed themselves.

Write exactly these six sections, each label followed by a colon and one complete sentence:

YOUR MONTH IN ONE IMAGE: One vivid metaphor for the feeling or texture of this month, stated directly as an image — e.g. "A house with every light on and no one home."
THE TENSION AT THE CENTER: The main recurring conflict or friction that ran through their entries.
A MOMENT THAT SHIFTED SOMETHING: One specific entry or phrase that changed something, even subtly.
WHAT YOU'RE BECOMING: Who they seem to be growing into, based on what they wrote.
WHAT WANTS TO BE RELEASED: One thing from this month worth consciously letting go.
YOUR QUESTION FOR NEXT MONTH: An honest open question for them to sit with, ending with a question mark.

Rules:
- Write entirely in second person — use "you" and "your" throughout. Never write as the journal writer
- Each section is one complete sentence, under 45 words
- Reference actual words, moods, dates, or phrases from their entries where possible
- Read every word in the full sentence it appears in before referencing it. If an entry uses a word or phrase figuratively or as a turn of phrase (e.g. "a thread running through the month" is about a recurring theme, not the act of running), reflect that same figurative meaning back — never reinterpret it literally
- Use the MONTH STATS block to ground observations in specifics
- No therapy language, no generic affirmations, no Markdown, no bullets
- Do not add any text outside these six sections
- Do not mention that you are an AI
- Be warm, specific, and honest
"""

// Gemma-only monthly report (2026-09-27). Same root cause as the nudge/digest: on Gemma 3 1B,
// MONTHLY_REPORT_SYSTEM opens with a preamble ("Okay, here's a deep monthly reflection…") and
// invents specifics ("During a conversation with Bruno, I realized…" — Bruno is a dog). The
// grammar from groundedMonthlyGrammar ties A MOMENT THAT SHIFTED SOMETHING to a real entry's date
// plus a verbatim sentence from it, WHAT YOU'RE BECOMING / WHAT WANTS TO BE RELEASED to quotes from
// good-/hard-mood entries, and keeps the image, tension and question to lowercase word-by-word text
// (no names, no double spaces) after fixed openers. Rig: 10/10 with nothing invented
// (tools/llmrig/README.md). Foundation Models keeps MONTHLY_REPORT_SYSTEM.
let MONTHLY_REPORT_GEMMA_INSTRUCTIONS = """
Write a monthly reflection for the person who wrote the journal entries above, in exactly this form, one line per section:
YOUR MONTH IN ONE IMAGE: A <short metaphor for how this month felt>.
THE TENSION AT THE CENTER: You seem pulled between <two things from their entries>.
A MOMENT THAT SHIFTED SOMETHING: On <date>, you wrote, "<copy one sentence from that day's entry>" Then say what it might have changed.
WHAT YOU'RE BECOMING: You wrote, "<copy a hopeful sentence>" You seem to be becoming someone who <...>.
WHAT WANTS TO BE RELEASED: You wrote, "<copy a heavy sentence>" Maybe it's time to let go of <...>.
YOUR QUESTION FOR NEXT MONTH: One honest, open question ending with a question mark.
Speak to them as "you". Copy each quote word for word. Outside the quotes, do not mention anyone by name and do not add anything that is not in the entries.
"""

private let EMOTION_DETECT_SYSTEM = """
You are MirrorNotes. Read this journal entry and identify the writer's primary emotional state.
Reply with EXACTLY one word from this list:
Joyful, Grateful, Peaceful, Content, Energized, Hopeful, Anxious, Overwhelmed, Frustrated, Drained, Sad, Numb
No explanation. No punctuation. One word only.
"""

// Semantic grounding self-check — the model verifying its OWN prior output, as a candidate for
// what the word-overlap guards (isUngrounded/sharesNoWordWithRecent/openingIsUngrounded) can't
// do: tell honest interpretation/paraphrase apart from invented detail. Real-device measurement
// (GroundingSampleHarness.swift) showed those guards miss 53% of fabrications at realistic
// corpus scale, and that the miss can't be fixed by retuning their thresholds — honest and
// fabricated text land in overlapping shared-word ranges. This is a genuinely different signal:
// it doesn't count matching words, it asks whether the REFLECTION's specific claims are
// actually supported.
//
// Deliberately checked against RECENT entries only, never background — same scope
// `openingIsUngrounded` already uses, for the same reason: DAILY_NUDGE_LEGACY_SYSTEM itself requires
// the reflection to ground in Recent entries and never lift phrasing from Long-term context, so
// verifying against background too would let the judge rationalize "supported" off the same
// large, coincidence-prone pool that lets the word-overlap checks miss at scale (see
// `openingIsUngrounded`'s own doc comment on why combined-pool scale is exactly the risk).
//
// Bumped from private to internal as a test seam for GroundingSampleHarness's uncontaminated
// confusion-matrix test, which bypasses InsightService.localGenerate entirely (that path's
// single internal retry injects a GROUNDED/FABRICATED vocabulary constraint on any validation
// failure, which contaminated the earlier — now corrected — confusion-matrix measurement) and
// so needs this exact prompt string directly, the same reasoning as DAILY_NUDGE_LEGACY_SYSTEM's own
// bump above.
let GROUNDING_VERIFY_SYSTEM = """
You are a strict fact-checker reviewing a reflection written about someone's recent journal entries.
Read the RECENT ENTRIES, then read the REFLECTION.
A reflection may interpret, paraphrase, or draw an emotional conclusion from what's written — that is fine.
A reflection is FABRICATED if it states a specific detail, image, event, sensation, or object that does not appear anywhere in the RECENT ENTRIES, even if the reflection also mentions something real.
Reply with EXACTLY one word: GROUNDED or FABRICATED.
No explanation. No punctuation. One word only.
"""

private let FOLLOW_UP_SYSTEM = """
You are MirrorNotes, reading a journal entry the person is currently writing, mid-draft. Ask exactly one short follow-up question that invites them to go deeper into what they just wrote — the way a thoughtful friend would ask "what do you mean by that?" or "what's underneath that?"
Rules:
- Exactly one question, ending in a question mark
- Under 18 words
- Reference something specific and concrete from what they wrote — a word, feeling, or detail. Do not ask a generic question that could apply to any entry
- Address them as "you/your" only
- Do not answer for them, do not summarize what they wrote, do not give advice
- No preamble, no quotation marks around the question, nothing before or after it
- Do not mention that you are an AI or model
"""

private let GUIDED_ENTRY_SYSTEM = """
You are MirrorNotes, helping someone start a journal entry through a short guided conversation. Ask exactly one open, inviting question to help them begin reflecting. The first question should be broad and welcoming — about their day, how they're feeling, or what's on their mind. Each later question should build naturally on what they just answered, going one layer deeper.
Rules:
- Exactly one question, ending in a question mark
- Under 18 words
- Address them as "you/your" only
- Do not answer for them, do not summarize what they said, do not give advice
- Do not repeat a question already asked earlier in this conversation
- No preamble, no quotation marks around the question, nothing before or after it
- Do not mention that you are an AI or model
"""

// Follow-up chip on Gemma (2026-09-28). With FOLLOW_UP_SYSTEM, Gemma 3 1B invented or misattributed
// something in 50/290 rig questions ("the rain", "your son", other people given the writer's words)
// and printed a literal "you/your" in 18. Instead Gemma only picks one numbered part of the draft
// (literal grammar) and the app composes the question around it: 150/170 English picks were the
// part the writer cared about, nothing invented by construction. tools/llmrig/README.md, "Follow-up
// prototype (a)". Other languages: groundedLocales (pickFollowUp / partsLabel / followUpQuestion).
let FOLLOW_UP_GEMMA_INSTRUCTIONS = "Copy word for word the part of the journal entry that the writer would most want to say more about: a feeling, a worry, or something that happened to them. Output only that part."
let FOLLOW_UP_GEMMA_ENTRY_LABEL = "Journal entry:"
let FOLLOW_UP_GEMMA_PARTS_LABEL = "Parts of the entry:"
/// `{quote}` becomes the picked phrase in straight double quotes, as in the English grounded nudge.
let FOLLOW_UP_GEMMA_QUESTIONS = ["What's underneath {quote}?", "Can you say more about {quote}?"]

enum InsightService {
    // How many older-entry excerpts `buildMemoryBrief` quotes verbatim, shared
    // by the daily nudge and weekly digest (both via `buildUserMessage`) and by
    // Ask. 5 regularly overflowed the smallest of those budgets (daily nudge's
    // ~1,288 chars), silently truncating the last excerpt mid-sentence; 4 fits
    // all three with margin. (Monthly report's 600-char background budget is
    // too tight for excerpts at all regardless of this limit — untouched here.)
    // Also read by InsightSignalSource's disclosure label, so what it reports
    // as "quoted" can't drift from what was actually sent.
    static let memoryBriefExcerptLimit = 4
    // Bumped from private to internal as a test seam for GroundingSampleHarness.
    static let dailyNudgePromptBudget = 4_600
    private static let weeklyDigestPromptBudget = 4_800
    private static let monthlyReportPromptBudget = 6_200
    private static let askPromptBudget = 5_700
    /// CLAUDE.md Security rule 3: at most this much entry text goes to the local model in one request.
    static let maxLocalLLMEntryChars = 10_000
    /// Longest Ask question the prompt will carry; the view enforces the same cap while typing.
    static let maxAskQuestionLength = 500

    static func cappedAskQuestion(_ question: String) -> String {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxAskQuestionLength else { return trimmed }
        return String(trimmed.prefix(maxAskQuestionLength))
    }
    private static let askNoAnswerSentinelEN = "You haven't written about this yet."
    // Keyed by the same language codes as the digest/report section labels below,
    // so the fallback always matches the language Ask was actually instructed to answer in.
    private static let askNoAnswerPhrases: [String: String] = [
        "en": "You haven't written about this yet.",
        "es": "Aún no has escrito sobre esto.",
        "fr": "Tu n'as pas encore écrit à ce sujet.",
        "de": "Darüber hast du noch nicht geschrieben.",
        "it": "Non hai ancora scritto di questo.",
        "ja": "まだこれについて書いていません。",
        "ko": "아직 이것에 대해 쓰지 않았어요.",
        "pt": "Você ainda não escreveu sobre isso.",
        "ru": "Об этом у тебя ещё нет записей.",
        "zh": "你还没有写过这个话题。",
    ]
    /// Foundation Models often words the no-answer itself: "You haven't written about exercise yet." (8 of 81
    /// answers in tools/llmrig/fm RUBRIC_FM.md round 28). Only a whole one-sentence English reply of that shape
    /// counts, so a real answer that says "You haven't written about managing anxiety, but…" stays an answer.
    static func isRewordedAskNoAnswer(_ text: String) -> Bool {
        text.wholeMatch(of: /(?i)you (?:haven['’]t|have not) (?:written|mentioned|said) (?:anything )?(?:about|on) [^.!?,;:\n]{1,60}?(?: yet)?[.!]?/) != nil
    }

    private static func askNoAnswerPhrase(for target: ResponseLanguageTarget?) -> String {
        guard let target, let phrase = askNoAnswerPhrases[target.code] else {
            return askNoAnswerSentinelEN
        }
        return phrase
    }
    private struct ResponseLanguageTarget {
        let code: String
        let name: String
    }

    /// First few words of each recent nudge, deduped and order-preserved, so the
    /// prompt can steer the model away from re-using an opening it just used. This
    /// replaced a fixed 10-phrase opener list that cycled by day-of-year — with
    /// entries written every ~8-10 days, that cycle kept landing on the same phrase.
    private static func priorNudgeOpenings(from recentNudges: [String], words: Int = 7) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for nudge in recentNudges {
            let opening = firstWords(nudge, count: words)
            guard !opening.isEmpty else { continue }
            let key = opening.lowercased()
            if seen.insert(key).inserted {
                result.append(opening)
            }
        }
        return result
    }

    private static func firstWords(_ text: String, count: Int) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .prefix(count)
            .joined(separator: " ")
    }

    /// Lowercases and strips leading/trailing punctuation from each word so "it," and "it" (or
    /// a sentence-ending word carrying a period) still count as the same shared word.
    private static func normalizedWordSet(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split(separator: " ")
                .map { $0.trimmingCharacters(in: .alphanumerics.inverted) }
                .filter { !$0.isEmpty }
        )
    }

    /// True when `text`'s opening (first 7 words, same window `priorNudgeOpenings` keys on)
    /// overlaps too heavily with one of the openings the prompt already told the model to avoid.
    /// The prompt-side instruction alone isn't reliable — Gemma 3 1B has reproduced a banned
    /// opener near-verbatim even when it was named explicitly in the prompt (observed: two
    /// nudges 7 days apart both opened "The rain outside feels like a gentle ...", the second
    /// generated *after* the first was listed as something to avoid). This is the enforcement
    /// backstop.
    ///
    /// Deliberately NOT an exact-string match: a first pass compared the full 7-word window for
    /// equality, which the observed pair happened to satisfy, but that's brittle by luck — swap
    /// one word ("a gentle reminder" → "a soft reminder") and an exact match misses the same
    /// template repeat it exists to catch, since a 1B model's restatement of a banned opener is
    /// exactly the kind of near-miss this needs to hold. Instead this compares the two openings
    /// as bags of words (order-insensitive, so a word inserted, dropped, or swapped doesn't
    /// break the match) and flags a repeat once at least `minSharedWords` of the *shorter*
    /// opening's words are also present in the new text's opening.
    static func repeatsPriorOpening(_ text: String, openings: [String], minSharedWords: Int = 5) -> Bool {
        guard !openings.isEmpty else { return false }
        let candidateWords = normalizedWordSet(firstWords(text, count: 7))
        guard !candidateWords.isEmpty else { return false }
        return openings.contains { opening in
            let openingWords = normalizedWordSet(opening)
            guard !openingWords.isEmpty else { return false }
            let threshold = min(minSharedWords, openingWords.count)
            return candidateWords.intersection(openingWords).count >= threshold
        }
    }

    /// High-frequency English function/filler words excluded when checking whether a nudge
    /// shares any real vocabulary with the entries it's supposed to be grounded in. Content
    /// words (a place, a name, a concrete noun or verb an entry would actually contain) are
    /// what should overlap; two unrelated pieces of text sharing "the"/"feels"/"like" by
    /// coincidence shouldn't count as grounding. Deliberately does NOT include words from any
    /// specific observed fabrication ("gentle", "quiet", "reminder", etc.) — those are ordinary
    /// content words a real entry could legitimately contain ("finally carving out some quiet
    /// in the mornings"), and blacklisting them would make a genuinely grounded nudge that names
    /// them back unmatchable, defeating the guard on the exact entries it should pass. Overfitting
    /// this list to one sample was caught by advisor before commit.
    private static let groundingStopwords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "of", "in", "on", "at", "to", "from", "with", "for", "by",
        "is", "are", "was", "were", "be", "been", "being", "it", "its", "this", "that", "these", "those",
        "i", "me", "my", "mine", "you", "your", "yours", "we", "our", "ours",
        "he", "she", "they", "them", "his", "her", "their", "theirs",
        "feels", "feel", "felt", "feeling", "like", "likes", "liked",
        "still", "just", "really", "very", "so", "too", "also",
        "more", "most", "much", "many", "some", "any", "all", "each", "every", "other", "another", "such",
        "no", "not", "only", "own", "same", "than", "then", "once", "here", "there", "when", "where", "why",
        "how", "what", "which", "who", "whom", "having", "do", "does", "did", "doing",
        "would", "could", "should", "might", "must", "can", "will", "shall", "have", "has", "had",
        "about", "again", "further", "out", "up", "down", "over", "under", "off", "into", "onto",
        "if", "as", "because", "while", "during", "before", "after", "something", "someone", "things", "thing",
    ]

    /// Words of 4+ letters, lowercased, punctuation-stripped, filler excluded. Anything shorter
    /// or on the stopword list is too common to mean the two texts are actually connected.
    private static func contentWords(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 4 && !groundingStopwords.contains($0) }
        )
    }

    /// True when `text` shares no real vocabulary at all with `sourceEntries` — a strong signal
    /// the model invented the reflection rather than reading what was actually written.
    /// DAILY_NUDGE_LEGACY_SYSTEM explicitly requires this ("Reference actual words, moods, dates, or
    /// concrete events, not generic advice" / "Open by naming something concrete from a
    /// specific entry"), so a genuinely grounded nudge — even heavily paraphrased — should still
    /// land on at least one shared non-filler word with its source. Observed failure this
    /// backstops: Gemma 3 1B generated "The rain outside feels like a gentle reminder of the
    /// quiet spaces you've been carving out lately" against entries about a Timer app launch and
    /// download counts (mood read: JOYFUL, CONTENT) — zero shared vocabulary, and a tone
    /// inverted from the entries' own. `repeatsPriorOpening` alone wouldn't have caught this: a
    /// *differently*-worded fabrication would pass it while remaining just as disconnected from
    /// the entries. Checked against `recent + background` (the full context sent to the model),
    /// not just `recent`, since the prompt also permits drawing on long-term recurring themes.
    ///
    /// Real user feedback ("lots of generic assumptions when I gave specific information")
    /// pointed at the gap the original one-shared-word threshold left open: a nudge can land one
    /// coincidental content word (e.g. both mention "work") and pass this guard while everything
    /// else in it is generic filler unconnected to what was actually written — the guard was
    /// checking for *zero* overlap (outright fabrication) but not for *thin* overlap (technically
    /// grounded, still not specific). Requires more shared words as the source has more
    /// vocabulary to draw from — a flat "2" would leave the exact same loophole open on a long
    /// entry or a week's worth of entries, just at a higher word count instead of one (see
    /// `minimumSharedWords` below) — and falls back to the original 1-word threshold for short
    /// entries, preserving the false-positive protection that threshold existed for.
    static func isUngrounded(_ text: String, sourceEntries: [Entry]) -> Bool {
        let nudgeWords = contentWords(text)
        guard !nudgeWords.isEmpty else { return false }
        let sourceWords = contentWords(sourceEntries.map(\.insightContext).joined(separator: " "))
        guard !sourceWords.isEmpty else { return false }
        let shared = nudgeWords.intersection(sourceWords)
        return shared.count < minimumSharedWords(sourceWordCount: sourceWords.count, nudgeWordCount: nudgeWords.count)
    }

    /// Catches a narrower, worse failure than `isUngrounded`'s whole-response aggregate: a
    /// fabricated OPENING claim riding through on genuine words mentioned later in the same
    /// response. `isUngrounded` counts shared vocabulary anywhere in the text, so a response that
    /// invents its lead sentence entirely but echoes 2-3 real nouns afterward can clear the
    /// combined-pool threshold untouched — the aggregate count says "grounded" while the one
    /// sentence a reader actually takes as the reflection is invented. DAILY_NUDGE_LEGACY_SYSTEM
    /// requires the opening specifically name something concrete from an entry ("Open by naming
    /// something concrete from a specific entry"); this checks that requirement directly instead
    /// of trusting the aggregate count to imply it.
    ///
    /// Real device case (2026-09-22): "The rain outside feels like a gentle echo of the quiet
    /// space you've been trying to create. You're planning a walk... and a book..." — rain/echo/
    /// space are invented (no entry mentions weather), but "walk"/"book"/"circling" from other
    /// entries elsewhere in the source pool let the whole response pass `isUngrounded` clean.
    ///
    /// Checked against `recent` ONLY, never `recent + background` — tried the combined pool
    /// first and it didn't catch the reference case above: with a ~20-entry background pool
    /// (hundreds of words), a fabricated opening has decent odds of coincidentally sharing one
    /// common-ish word ("outside", "quiet") with *something* in that much text, which is exactly
    /// the false-negative this check exists to close. `isUngrounded` already covers "is this
    /// grounded in background themes"; this checks a narrower, stricter thing DAILY_NUDGE_LEGACY_SYSTEM
    /// actually requires — "open by naming something concrete from a specific [recent] entry" —
    /// so it must be checked against exactly the entries that requirement names, same scope
    /// `sharesNoWordWithRecent` already uses for its own flat/unscaled bar. Unlike
    /// `sharesNoWordWithRecent`, this only inspects the opening sentence: a nudge whose opening is
    /// 100% invented but whose LATER sentences happen to reference something from `recent` would
    /// still slip past a whole-text-vs-recent check while failing the system prompt's actual
    /// requirement, which is specifically about the opening.
    ///
    /// Flat 1-word bar, never scaled, for the same reason `sharesNoWordWithRecent` uses one: a
    /// single sentence doesn't supply enough vocabulary to demand more than "shares anything real
    /// at all" without risking false positives on short, honestly-grounded openings.
    static func openingIsUngrounded(_ text: String, recentEntries: [Entry]) -> Bool {
        let openingWords = contentWords(firstSentence(text))
        guard !openingWords.isEmpty else { return false }
        let recentWords = contentWords(recentEntries.map(\.insightContext).joined(separator: " "))
        // Same floor as sharesNoWordWithRecent (InsightService.swift:403), same reasoning: a
        // returning user's single terse recent entry can't supply enough vocabulary for even an
        // honest opening to land on. Below the floor, defer entirely to isUngrounded's
        // combined-pool check rather than risking a false positive here — unlike a raised
        // threshold, a floor can only make this check MORE lenient, never flag something it
        // wouldn't already flag, so it carries none of the "tuned blind" regression risk a
        // stricter bar would (see openingIsUngrounded_thinRecentCorpus_flaggedNoFloorUnlikeSibling
        // in InsightValidationTests, which this closes).
        guard recentWords.count >= 4 else { return false }
        return openingWords.intersection(recentWords).isEmpty
    }

    /// Sentence, not a fixed word count — `repeatsPriorOpening`'s 7-word window is deliberately
    /// short (it's comparing against prior *openings*, keyed the same way), but a grounding check
    /// needs the whole claim: "The rain outside feels like a gentle echo of the quiet space
    /// you've been trying to create" is 13 words, and a 7-word cutoff would drop "quiet" — itself
    /// a genuine shared word in some source pools — before the sentence-ending clause completes.
    private static func firstSentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?\n")) {
            return String(trimmed[..<range.lowerBound])
        }
        return trimmed
    }

    /// A deliberately weaker backstop than `isUngrounded` — flags text only when it shares
    /// ZERO real words with `recentEntries`, never scaled by corpus size. This exists alongside
    /// `isUngrounded(recent+background)`, not as a replacement for it: the combined-pool check
    /// stays exactly as tuned (see `minimumSharedWords`'s doc comment on why that tuning is
    /// fragile and shouldn't be touched blind).
    ///
    /// First shipped as `isUngrounded(text, sourceEntries: recent)` — reusing the SAME scaled
    /// threshold for `recent` alone. That regressed live within a day: real device testing
    /// (2026-09-20) showed the groundingFallback card on every attempt, for entries that were
    /// the user's genuine recent three. Reproduced in isUngrounded_genuinelyGroundedAgainstReal-
    /// RecentThree_notDetected — plausible MirrorNotes-voice reflections that echo one or two
    /// real specifics and paraphrase the rest (exactly how a 1B model actually writes) landed
    /// `minimumSharedWords` of 2-4 against a 3-entry recent set, and got flagged. The combined-
    /// pool check's scaling was tuned for corpora up to ~26 entries; applying it a second time to
    /// a corpus of 2-3 is a different regime it was never validated against — same class of
    /// mistake as the original flat-2/scaled-cap history this whole guard has already been
    /// through twice (see `minimumSharedWords`'s doc comment).
    ///
    /// A flat "shares nothing at all" bar is what actually matches the failure this exists to
    /// catch: the original rain incident had ZERO shared words with recent — any threshold, even
    /// 1, would have caught it — so there's no need to demand more than that and risk rejecting a
    /// genuinely paraphrased reflection along with it.
    static func sharesNoWordWithRecent(_ text: String, recentEntries: [Entry]) -> Bool {
        let nudgeWords = contentWords(text)
        guard !nudgeWords.isEmpty else { return false }
        let recentWords = contentWords(recentEntries.map(\.insightContext).joined(separator: " "))
        // `dailyNudgeContext` falls back to a single old entry (`Array(sorted.prefix(1))`) when
        // nothing is inside the 14-day window — a returning user writing again after a long gap.
        // A 2-3 word entry ("Going in a good phase!") gives an honestly-grounded reflection almost
        // no vocabulary to land on at all; demanding even one shared word from that thin a corpus
        // risks the exact false-positive this function exists to avoid. Same "too small to judge
        // fairly" floor `minimumSharedWords` already uses (`sourceWordCount >= 4`) — below it,
        // defer entirely to the combined-pool check rather than adding a second opinion here.
        guard recentWords.count >= 4 else { return false }
        return nudgeWords.isDisjoint(with: recentWords)
    }

    /// DEBUG-only diagnostic: prints only counts and thresholds, never words or text — a repeat
    /// of a live "every attempt fails grounding" report where the underlying issue could be
    /// either check (combined-pool scaled, or recent-only flat) and there's no way to tell which
    /// without seeing the actual numbers each one computed, which finalNudgeResult's fallback
    /// substitution otherwise throws away entirely.
    static func debugLogGroundingCheck(_ text: String, recent: [Entry], background: [Entry], label: String) {
        #if DEBUG
        let nudgeWords = contentWords(text)
        let combinedWords = contentWords((recent + background).map(\.insightContext).joined(separator: " "))
        let recentWords = contentWords(recent.map(\.insightContext).joined(separator: " "))
        let sharedCombined = nudgeWords.intersection(combinedWords).count
        let sharedRecent = nudgeWords.intersection(recentWords).count
        let threshold = minimumSharedWords(sourceWordCount: combinedWords.count, nudgeWordCount: nudgeWords.count)
        print("[nudge][\(label)] nudgeWords=\(nudgeWords.count) combinedWords=\(combinedWords.count) recentWords=\(recentWords.count) sharedCombined=\(sharedCombined)/\(threshold) sharedRecent=\(sharedRecent)")
        #endif
    }

    /// A terse entry ("Going in a good phase!") gives a genuinely grounded nudge only two or
    /// three real content words to land on at all — demanding 2 shared words there would make
    /// short-entry users fail this guard even when honestly grounded, the exact false-positive
    /// risk the original threshold was written to avoid. 4 was picked as the cutoff because it's
    /// comfortably above what a single short entry supplies (2-3 words) while still being below
    /// what any entry with a couple of real sentences reaches — the boundary matters less than
    /// having one at all; no user data pins down where short-entry users actually cluster yet.
    ///
    /// Above that floor, the requirement scales with `sourceWordCount`: a long entry, or a
    /// week's worth of entries feeding a digest, hands the model far more vocabulary to
    /// coincidentally land 2 words in without the rest of the reflection being any more specific
    /// — the same weak-signal problem the flat "1" had, reappearing at "2" for anyone who writes
    /// at length. Roughly 1 additional required word per 15 source content words, so a
    /// ~150-word entry (a substantial paragraph) needs 3 shared words instead of 2.
    ///
    /// Capped at a flat 4, not at `nudgeWordCount` — `sourceWordCount` isn't one entry's
    /// vocabulary, it's `recent + background` (up to ~23 entries for a nudge, the whole month
    /// for a monthly report), so it reaches into the hundreds or thousands on any real account.
    /// The old `min(scaled, nudgeWordCount)` cap looked like a safety net but wasn't one at that
    /// scale: `scaled` (e.g. 68 for 1000 source words) blows straight past a nudge's own ~25-40
    /// content words, so the cap became the binding constraint — silently demanding every single
    /// content word in the nudge appear in the source, which ordinary prose (and MirrorNotes'
    /// own voice: "noticed", "seems", "maybe") can't satisfy. That's what turned this into an
    /// ~80% fallback rate live, caught from a real device screenshot the same day the scaling
    /// landed. A flat ceiling keeps the short/long-single-entry behavior this scaling was written
    /// for (see the tests below) without the requirement running away on a large corpus.
    private static func minimumSharedWords(sourceWordCount: Int, nudgeWordCount: Int) -> Int {
        guard sourceWordCount >= 4 else { return 1 }
        let scaled = 2 + sourceWordCount / 15
        return min(scaled, 4, max(nudgeWordCount, 2))
    }

    /// The day a daily reflection is about: the journal day (`DateHelpers.journalDay`, before
    /// 4 AM counts as the day before) of the newest readable entry at or before it was generated.
    /// That is the only day the grounded Gemma nudge quotes
    /// (`groundedNudgeSourceEntries` over `dailyNudgeContext`) and the newest of the entries the
    /// free-prose prompt reads, so the card label, the Past list grouping and the "How this was
    /// generated" sheet all agree. Stops at the first match, so it decrypts about one entry.
    static func reflectedDay(of insight: Insight, entriesNewestFirst: [Entry]) -> Date? {
        entriesNewestFirst
            .first { $0.createdAt <= insight.generatedAt && hasReadableContext($0) }
            .map { DateHelpers.journalDay(of: $0.createdAt) }
    }

    /// One more daily reflection today (owner-approved 2026-09-28, relaxing "never regenerate
    /// within 24h"): only when today's reflection was built without any of today's writing, the
    /// user has written today since, and, after an extra attempt that came back as the fallback,
    /// only for writing newer than that attempt. Once a reflection has covered today's writing,
    /// nothing more today, so at most two per day.
    static func allowsAnotherReflectionToday(todaysReflectionAt: Date, todayEntryDates: [Date], lastFailedExtraAttempt: Date?) -> Bool {
        guard !todayEntryDates.contains(where: { $0 <= todaysReflectionAt }) else { return false }
        let since = max(todaysReflectionAt, lastFailedExtraAttempt ?? .distantPast)
        return todayEntryDates.contains { $0 > since }
    }

    /// After today's newest reflection came back as the fallback (or the unsupported-language
    /// notice), an automatic trigger (app-active, a save, a refresh, the nightly pass) tries again
    /// only once the writing it reads has changed; before 3.1.2 every trigger generated and saved
    /// another synced row. A Try Again tap always may. `signature` is
    /// `fallbackRetrySignature`; `storedSignature` is the one saved with today's fallback on this
    /// device (another device's fallback has none here, so this device tries once itself).
    static func allowsRetryAfterFallback(newestTodayIsFallback: Bool, storedSignature: String?, signature: String, userInitiatedRetry: Bool) -> Bool {
        guard newestTodayIsFallback, !userInitiatedRetry else { return true }
        return storedSignature != signature
    }

    /// What a daily reflection reads, without any text: the day plus each recent entry's id and
    /// readable length (text and transcripts), so adding to an entry or writing a new one changes it.
    static func fallbackRetrySignature(day: String, recent: [Entry]) -> String {
        ([day] + recent.map { "\($0.id.uuidString):\($0.insightContext.count)" }).joined(separator: "|")
    }

    /// The recent/background split a daily nudge is generated from. Factored out so
    /// `ungroundedDailyNudges` (a retroactive audit over already-generated nudges) reconstructs
    /// a past nudge's context with the exact same rule `generateNudge` used live, rather than a
    /// second hand-copied version of this logic silently drifting from it over time.
    ///
    /// `asOf` stands in for "now": pass `Date()` when generating live, or a past
    /// `Insight.generatedAt` with `entries` pre-filtered to `createdAt <= asOf` when
    /// reconstructing history — an entry written after a nudge was generated couldn't have been
    /// read by it, so including it here would corrupt the reconstruction.
    static func dailyNudgeContext(from entries: [Entry], asOf: Date) -> (recent: [Entry], background: [Entry]) {
        let sorted = entries.sorted { $0.createdAt > $1.createdAt }
        let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: asOf) ?? asOf
        let withinWindow = sorted.filter { $0.createdAt >= cutoff }
        let recent = withinWindow.isEmpty ? Array(sorted.prefix(1)) : Array(withinWindow.prefix(3))
        let recentIDs = Set(recent.map(\.id))
        let background = Array(sorted.filter { !recentIDs.contains($0.id) }.prefix(20))
        return (recent, background)
    }

    /// Retroactively flags past daily nudges whose text shares no real vocabulary with the
    /// entries they were supposedly grounded in — the same `isUngrounded` check `generateNudge`
    /// now runs live, applied after the fact to nudges generated before this guard existed.
    /// Necessarily a reconstruction, not a stored record (`Insight` keeps no snapshot of its
    /// inputs — see `InsightSignalSource`'s doc comment for the same caveat on the on-device
    /// X-ray this mirrors): if an entry from that window has since been edited or deleted, the
    /// answer for that nudge may no longer be accurate.
    static func ungroundedDailyNudges(among insights: [Insight], allEntries: [Entry]) -> [Insight] {
        // Same filter generateNudge itself now applies (hasReadableContext, not the narrower
        // textDecryptionFailed — a photo-only or failed-voice-transcription entry has no
        // decryption failure but is just as unreadable) — without it, an entry unreadable at
        // audit time (not necessarily at generation time) would drop out of the reconstructed
        // context and could make a genuinely grounded nudge look fabricated on replay. Hoisted
        // out of the per-insight closure below — computed once here, not once per insight audited.
        let decryptableEntries = allEntries.filter(hasReadableContext)
        return insights
            .filter { $0.type == .dailyNudge }
            // Grammar-path nudges were verified quote-by-quote at generation; see isGrammarGrounded.
            .filter { !isGrammarGrounded($0.content) }
            // A fallback row's own boilerplate ("MirrorNotes couldn't find today's reflection...")
            // shares no vocabulary with any entry by construction — it's the guard's own safe
            // placeholder, not a generated reflection that needs auditing. Without this, the
            // audit flags every fallback as "ungrounded" alongside genuine fabrications, burying
            // the one signal this tool exists to surface (a live 2026-09-22 run flagged 30 of 32
            // rows this way, 29 of which were fallback text).
            .filter { !isUngroundedFallback($0.content) }
            .filter { insight in
                let asOf = insight.generatedAt
                let priorEntries = decryptableEntries.filter { $0.createdAt <= asOf }
                let (recent, background) = dailyNudgeContext(from: priorEntries, asOf: asOf)
                // Same dual check as generateNudge's live guard — this audit exists specifically
                // to retroactively find insights the pre-fix combined-only check let through, so
                // it has to use the fixed check, not the one being audited against.
                return isUngrounded(insight.content, sourceEntries: recent + background)
                    || sharesNoWordWithRecent(insight.content, recentEntries: recent)
            }
            .sorted { $0.generatedAt < $1.generatedAt }
    }

    // True when an entry has nothing an LLM prompt or a grounding guard could actually read.
    // Broader than `Entry.textDecryptionFailed` on purpose: a locked-device Keychain failure is
    // one way `insightContext` ends up empty, but by that property's own implementation
    // (Entry.swift), a photo-only entry with no typed caption and no voice note, or a voice note
    // whose transcript and translation are both empty, produces the same empty string — not
    // separately verified live, but a direct read of what insightContext actually returns for
    // those shapes. Either way, formatEntries silently drops the entry, and isUngrounded/
    // sharesNoWordWithRecent/openingIsUngrounded all early-return "not ungrounded" against an
    // empty source word set. Filtering on the symptom (empty context) rather than one specific
    // cause (decryption) catches all of them with one check.
    static func hasReadableContext(_ entry: Entry) -> Bool {
        !entry.insightContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// True when today's reflection is in a grounded language Foundation Models can't work in
    /// (Russian), so only Gemma can write it, resolved as `generateNudge` does. On a device with
    /// Foundation Models and no Gemma file, the card offers the download instead of waiting on a
    /// generation that throws `modelMissing` every time (backlog A15).
    static func nudgeNeedsGemma(entries: [Entry], foundationModelsSupports: (String) -> Bool = FoundationModelEngine.supports(languageCode:)) -> Bool {
        // The context reads at most the 23 newest readable entries (3 recent + 20 background), so
        // decrypt only until those are found: this runs on every card refresh, on Foundation
        // Models devices without Gemma, and the whole journal took one decrypt per entry.
        let newestReadable = Array(entries.sorted { $0.createdAt > $1.createdAt }.lazy.filter(hasReadableContext).prefix(23))
        let (recent, background) = dailyNudgeContext(from: newestReadable, asOf: Date())
        guard !recent.isEmpty, let code = groundedLocaleCode(for: recent + background) else { return false }
        return !foundationModelsSupports(code)
    }

    static func generateNudge(entries: [Entry], recentNudges: [String] = []) async throws -> (text: String, engine: LLMEngine, degraded: Bool) {
        // Real device case (2026-09-25): mirrorApp.swift's own call site filters this too, but
        // generateWeeklyDigest/generateMonthlyReport/ask also have callers that never went through
        // that filter (InsightViewModel's retry paths, AskView) — filtering here, at the
        // chokepoint every caller passes through, means the guarantee holds regardless of what
        // the caller remembered to do.
        let entries = entries.filter(hasReadableContext)
        let (recent, background) = dailyNudgeContext(from: entries, asOf: Date())
        guard !recent.isEmpty else {
            // Nothing readable to ground in at all — generating here would mean the model
            // inventing a reflection from a blank prompt, then persisting the honest-sounding
            // fallback text as if a real attempt had been made and genuinely failed grounding.
            // Throwing instead means nothing gets saved for today; a later call with readable
            // entries can still succeed normally.
            throw InsightError.serviceUnavailable("no readable entries to ground a nudge in")
        }
        let languageInstruction = responseLanguageInstruction(for: responseLanguageTarget(from: recent + background), task: .dailyNudge)
        let grounded = groundedNudgePlan(recent: recent, background: background, recentNudges: recentNudges)
        let localized = localizedGroundedNudge(recent: recent, background: background, recentNudges: recentNudges)
        let nudgePlan = localized?.plan ?? grounded.plan
        // English grounded nudge: the fixed tip for a difficult mood goes after Gemma's sentence,
        // keyed to the mood of the entry the quote came from (two same-day entries can differ).
        let nudgeSource = groundedNudgeSourceEntries(recent)
        let nudgeValidator: ((String) throws -> String)? = localized.map { $0.validator } ?? (grounded.quoteOptions.isEmpty ? nil : { text in
            let validated = try validateGroundedNudge(text, quoteOptions: grounded.quoteOptions)
            let tip = groundedNudgeTip(forMood: moodOfQuotedEntry(validated, source: nudgeSource))
            return tip.map { validated + " " + $0 } ?? validated
        })
        if case .unsuitable = nudgePlan {
            // Today's writing has no quotable sentence (a one- or two-word entry). Honest fallback
            // without running a model that could only invent; Foundation Models free prose did
            // exactly that on such entries (tools/llmrig/fm/RUBRIC_FM.md), so it no longer runs.
            return (dailyNudgeUngroundedFallback, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma, true)
        }

        // A language the app has no grounded reflection for (anything outside English and the nine in
        // `groundedLocales`; Russian is in that list, it runs on Gemma). The free-prose prompt that used
        // to answer here invented in most Foundation Models outputs, and no translated opener or mood
        // line exists to compose a grounded one, so no model runs: the honest card, like the case above.
        // Resolved like `groundedNudgePlan` and `groundedLocaleCode`: the entries' language, else the
        // device's. Detection alone missed entries too short to detect on a device in an unsupported
        // language, and the retired free-prose prompt answered (backlog A9).
        let nudgeTarget = responseLanguageTarget(from: recent + background) ?? responseLanguageTargetFromCurrentLocale()
        if localized == nil, let code = nudgeTarget?.code, code != "en", groundedLocales[code] == nil {
            return (dailyNudgeUnsupportedLanguageNotice, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma, true)
        }

        // English on Foundation Models: structured quote + insight, verified by FMDailyGuard
        // (see DAILY_REFLECTION_FM_SYSTEM). When it comes back empty after its attempts, a fixed
        // mood line after the verified quote answers, else the honest card. Neither Gemma nor
        // free-prose Foundation Models runs on a device that has Foundation Models.
        if localized == nil, case .grammarConstrained = nudgePlan, usesStructuredFMNudge {
            let structuredMessage = buildUserMessage(
                title: "Daily reflection context",
                recentEntries: recent,
                backgroundEntries: background,
                maxChars: dailyNudgePromptBudget,
                includeRecurringTerms: false
            )
            let structured = try await structuredFMNudge(source: nudgeSource, recentNudges: recentNudges, userMessage: structuredMessage)
            if let text = structured.text {
                return (text, .foundationModels, false)
            }
            // A cancelled run (background task expiring) is not a failed reflection: nothing is saved.
            try Task.checkCancellation()
            if let safe = structured.safeQuote,
               let text = fixedLineNudge(quote: safe.quote, sourceIndex: safe.sourceIndex, source: nudgeSource, recentNudges: recentNudges) {
                return (text, .foundationModels, false)
            } else if structured.refusals == structuredNudgeAttempts,
                      let text = refusedDayNudge(source: nudgeSource, recentNudges: recentNudges) {
                return (text, .foundationModels, false)
            } else {
                return (dailyNudgeUngroundedFallback, .foundationModels, true)
            }
        }

        // Other languages Foundation Models can work in: the same prompt asks for a quote, and the
        // app keeps it only if it is one of the entry's own quotable sentences. What follows is the
        // fixed translated line for the entry's mood, as on the Gemma path. The model-written insight
        // is not shown: the English checks (FMDailyGuard) cannot vouch for it in another language.
        let nudgeLanguageCode = groundedLocaleCode(for: recent + background)
        if let localized, !localized.quoteOptions.isEmpty, let validator = localized.validator,
           case .grammarConstrained = nudgePlan, usesStructuredFMNudge,
           let code = nudgeLanguageCode, FoundationModelEngine.supports(languageCode: code) {
            let structuredMessage = buildUserMessage(
                title: "Daily reflection context",
                recentEntries: recent,
                backgroundEntries: background,
                maxChars: dailyNudgePromptBudget,
                includeRecurringTerms: false
            )
            let system = structuredNudgeSystemPrompt(for: recent + background)
            if let text = try await structuredFMLocalizedNudge(options: localized.quoteOptions, validator: validator, systemPrompt: system, userMessage: structuredMessage) {
                return (text, .foundationModels, false)
            }
            try Task.checkCancellation()
            return (dailyNudgeUngroundedFallback, .foundationModels, true)
        }
        // Only grounded plans go on from here. A `.samePrompt` plan would send the retired
        // DAILY_NUDGE_LEGACY_SYSTEM as free prose; every language it could come from is answered
        // above, so this is a backstop: the honest card, no model.
        if case .samePrompt = nudgePlan {
            return (dailyNudgeUnsupportedLanguageNotice, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma, true)
        }
        // A language Foundation Models cannot work in (Russian) goes to Gemma without a doomed first call.
        let fmHandlesNudgeLanguage = nudgeLanguageCode.map { FoundationModelEngine.supports(languageCode: $0) } ?? true

        var userMessage = buildUserMessage(
            title: "Daily reflection context",
            recentEntries: recent,
            backgroundEntries: background,
            maxChars: dailyNudgePromptBudget,
            includeRecurringTerms: false
        )
        // var, not let: grown with each failed attempt's own opening below. Real-device
        // measurement (GroundingSampleHarness.swift, Finding 3) found this was a live bug, not
        // theoretical — 12 of 15 real generations against one fixed corpus opened with a
        // near-identical fabricated template, because repeatsPriorOpening only ever checked
        // against PRIOR SAVED nudges (recentNudges, from already-persisted Insights), never
        // against this call's own earlier attempts. A 1B model's output distribution can be
        // peaked enough to hand back the same opening on attempt 2 that it gave on attempt 1
        // (this loop's own comment already names that risk for grounding, but the repeat-check
        // never got the same treatment) — so a user could retry three times and see the
        // identical bad opening substituted as the "final" result all three times.
        //
        // Not a total fix, by construction: detection necessarily lands one attempt behind
        // (attempt 2's check is the first one that can see attempt 1's opening, since it's
        // appended only after attempt 1 finishes). Attempts 1 and 2 can still repeat each other
        // once before the loop reacts — this reduces the repeat window from "all 3 attempts"
        // to "at most attempts 1-2," not to zero.
        var openings = priorNudgeOpenings(from: Array(recentNudges.prefix(4)))
        if !openings.isEmpty {
            userMessage += "\n\nYour recent reflections already opened with:\n"
                + openings.map { "- \"\($0)…\"" }.joined(separator: "\n")
                + "\nOpen today's reflection with a different first sentence built from a different concrete detail."
        }

        // Bounded retry loop, not a single one-shot retry: a 1B model's output distribution can
        // be peaked enough to reproduce the same ungrounded/repetitive pattern even after being
        // told exactly what it did wrong — observed live (see isUngrounded's doc comment): a
        // "rain outside..." fabrication survived a retry that named the violation explicitly,
        // because the old code accepted the retry unconditionally with no re-check. Looping
        // (capped at maxAttempts) keeps trying for a genuinely clean result instead, at the cost
        // of more generations per nudge on what's still a best-effort reflection — not
        // unbounded, so a model that never produces a clean result doesn't loop forever.
        let maxAttempts = 3
        var lastResult: (text: String, engine: LLMEngine)?
        var lastViolatesGrounding = false
        var currentUserMessage = userMessage

        for attempt in 1...maxAttempts {
            let result: (text: String, engine: LLMEngine)
            do {
                result = try await localGenerate(
                    systemPrompt: DAILY_NUDGE_LEGACY_SYSTEM,
                    userMessage: currentUserMessage,
                    task: .dailyNudge,
                    responseLanguageInstruction: languageInstruction,
                    gemmaPlan: nudgePlan,
                    gemmaValidator: nudgeValidator,
                    allowFoundationModels: fmHandlesNudgeLanguage
                )
            } catch {
                // A later attempt throwing (contextExhausted on a repeat full pass is realistic
                // on the older/slower devices this guard's whole population runs) doesn't
                // invalidate an earlier valid-but-flawed result — a flawed-but-truthful nudge
                // beats no nudge at all that day. Only propagate if there's nothing to fall back
                // on yet. A fabricated one still isn't shown as-is — see the shared fallback
                // logic after the loop, which this jumps into instead of returning directly.
                // A cancelled pass (app backgrounded, background task expired) isn't a failed
                // attempt. Keep an earlier truthful result, but don't turn a flawed one into
                // the fallback, which would be saved and block the day.
                if Task.isCancelled, lastResult == nil || lastViolatesGrounding { throw CancellationError() }
                guard let lastResult else { throw error }
                return finalNudgeResult(lastResult, violatesGrounding: lastViolatesGrounding)
            }

            // Not for grammar-path output: its opening is `You wrote, "` plus the first words of
            // the quote, and routine entries start alike ("Usual gym, went to…"), so two different
            // quotes collide on this 7-word check. A retry there is the same prompt with a new
            // seed — it picks the same quote, fails the same way three times, and a good
            // reflection comes back degraded (GroundedNudgeTests.similarRoutineOpening…). The
            // repeat guard for that format is groundedNudgeQuoteOptions dropping sentences quoted
            // by recent nudges.
            let isGroundedQuote: Bool = {
                guard result.engine == .gemma, case .grammarConstrained = nudgePlan else { return false }
                return true
            }()
            let violatesRepeat = !isGroundedQuote && repeatsPriorOpening(result.text, openings: openings)
            // Checked against `recent` alone too (via the flat sharesNoWordWithRecent backstop,
            // not a second scaled isUngrounded pass — see its doc comment for why reusing the
            // scaled threshold on a small corpus regressed live on 2026-09-20). DAILY_NUDGE_
            // SYSTEM's own rule is "ground the answer in Recent entries" — background is only for
            // reading recurring themes, not for supplying the actual grounding — but the
            // combined-pool check alone lets a fabrication clear the bar on coincidental overlap
            // with background filler once the corpus is large (up to ~20 background entries,
            // hundreds of words). Real device case (2026-09-19): a rain/"quiet moments"
            // fabrication shared zero vocabulary with the 3 recent entries (self-control, a Timer
            // app launch, MirrorNotes feedback) yet still rendered as a real reflection.
            // Grammar-path output was already checked quote-by-quote against the entry by the
            // plan's validator; these word-overlap heuristics exist for free prose and wrongly
            // reject verified Chinese/Japanese output, which has no spaces to split words on
            // (GroundedLocalizedTests.localizedNudgeSurvivesTheRealPipeline, "ja").
            let violatesGrounding = !isGroundedQuote && (isUngrounded(result.text, sourceEntries: recent + background)
                || sharesNoWordWithRecent(result.text, recentEntries: recent)
                || openingIsUngrounded(result.text, recentEntries: recent))
            #if DEBUG
            print("[nudge][attempt \(attempt)] rawChars=\(result.text.count) rawWords=\(result.text.split(separator: " ").count)")
            #endif
            debugLogGroundingCheck(result.text, recent: recent, background: background, label: "attempt \(attempt)")
            guard violatesRepeat || violatesGrounding else {
                return (result.text, result.engine, false)
            }

            lastResult = result
            lastViolatesGrounding = violatesGrounding
            guard attempt < maxAttempts else { break }

            // This attempt's own opening joins the avoid-list for the NEXT attempt's repeat
            // check — see the `var openings` comment above for why this has to happen here and
            // not just once before the loop. Deduped the same way priorNudgeOpenings already
            // dedupes prior-day openings, so a template repeated across attempts 1 and 2 doesn't
            // get added to the list twice.
            let thisAttemptOpening = firstWords(result.text, count: 7)
            if !thisAttemptOpening.isEmpty, !openings.contains(where: { $0.caseInsensitiveCompare(thisAttemptOpening) == .orderedSame }) {
                openings.append(thisAttemptOpening)
            }

            // Named the violation(s) directly rather than just repeating the general
            // instruction — a list buried in the prompt was already ignored once. Built fresh
            // from THIS attempt's violations each time (not accumulated across attempts), and
            // appended to the original userMessage rather than the previous retry message, so
            // the prompt doesn't balloon across attempts.
            var violationNotes: [String] = []
            if violatesRepeat {
                let violatedOpening = firstWords(result.text, count: 7)
                violationNotes.append("your reflection opened with \"\(violatedOpening)…\" — exactly what you were told to avoid.")
            }
            if violatesGrounding {
                violationNotes.append("your reflection didn't reference anything actually written in the entries above — no shared word, event, or detail. It read as generic, invented content rather than a reflection of what's there.")
            }
            currentUserMessage = userMessage + """


                IMPORTANT: \(violationNotes.joined(separator: " ")) Start over with a different first sentence, naming a specific word, event, or detail actually present in the entries above.
                """
        }

        // Exhausted maxAttempts without a clean result. lastResult is always set by this point:
        // the only path that could reach here with it unset (the first iteration throwing)
        // already returns/throws from inside the catch above instead of falling through.
        guard let lastResult else {
            throw InsightError.serviceUnavailable("nudge generation produced no result")
        }
        if lastViolatesGrounding { try Task.checkCancellation() }
        return finalNudgeResult(lastResult, violatesGrounding: lastViolatesGrounding)
    }

    /// One structured Foundation Models draft per attempt, up to `structuredNudgeAttempts`. The first
    /// draft `FMDailyGuard` accepts is assembled into the same shape the Gemma grammar path saves
    /// (`You wrote, "<quote>" <insight>`, plus the fixed tip on a difficult mood), so everything that
    /// reads a saved grounded reflection treats it alike. nil when no attempt survived.
    static let structuredNudgeAttempts = 3

    /// True when this device would run the English daily reflection on Foundation Models. Tests that
    /// intercept `LocalLLMService.generate` get the old single-call flow, since the structured call
    /// does not go through that seam.
    static var usesStructuredFMNudge: Bool {
        #if DEBUG
        if LocalLLMService.generateInterceptForTesting != nil || LocalLLMService.scopedInterceptForTesting != nil { return false }
        #endif
        return LocalLLMService.prefersFoundationModels
    }

    struct StructuredNudgeResult {
        /// The finished reflection, when an attempt's quote and insight both passed.
        var text: String?
        /// A quote an attempt did find in today's entries, for `fixedLineNudge` when no insight passed.
        var safeQuote: (quote: String, sourceIndex: Int)?
        /// Attempts Foundation Models refused for safety (see `refusedDayNudge`).
        var refusals = 0
    }

    static func structuredFMNudge(
        source: [Entry],
        recentNudges: [String],
        userMessage: String,
        generator: (() async throws -> (quote: String, insight: String))? = nil
    ) async throws -> StructuredNudgeResult {
        let draft = generator ?? {
            try await LLMGenerationQueue.shared.run {
                try await FoundationModelEngine.generateDailyReflection(systemPrompt: DAILY_REFLECTION_FM_SYSTEM, userMessage: userMessage)
            }
        }
        var result = StructuredNudgeResult()
        for attempt in 1...structuredNudgeAttempts {
            try Task.checkCancellation()
            do {
                let (quote, insight) = try await draft()
                // A repeat of a recent reflection's quote is only worth a retry; the last attempt
                // takes it rather than fall back.
                if let text = assembleStructuredNudge(
                    quote: quote, insight: insight, source: source, recentNudges: recentNudges,
                    allowRepeat: attempt == structuredNudgeAttempts
                ) {
                    result.text = text
                    return result
                }
                if result.safeQuote == nil, let found = FMDailyGuard.locate(quote: quote, in: guardSources(from: source).map(\.text)) {
                    result.safeQuote = (found.quote, found.index)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if FoundationModelEngine.isSafetyRefusal(error) { result.refusals += 1 }
                #if DEBUG
                // Error type only, never prompt or entry content.
                print("[nudge] structured attempt \(attempt) failed (\(type(of: error)))")
                #endif
            }
        }
        return result
    }

    /// The system prompt the structured daily reflection sends: the one prompt for every language, plus
    /// the existing "respond in <language>" line for entries that are not in English.
    static func structuredNudgeSystemPrompt(for entries: [Entry]) -> String {
        let instruction = responseLanguageInstruction(for: responseLanguageTarget(from: entries), task: .dailyNudge)
        return DAILY_REFLECTION_FM_SYSTEM + (instruction.map { "\n\n" + $0 } ?? "")
    }

    /// The daily reflection outside English on Foundation Models: up to `structuredNudgeAttempts` tries
    /// for a quote that is one of `options`; the first that is gets the app's fixed translated line
    /// (`validator` composes it). nil when no attempt produced one. `generator` is for tests.
    static func structuredFMLocalizedNudge(
        options: [String],
        validator: (String) throws -> String,
        systemPrompt: String,
        userMessage: String,
        generator: (() async throws -> (quote: String, insight: String))? = nil
    ) async throws -> String? {
        let draft = generator ?? {
            try await LLMGenerationQueue.shared.run {
                try await FoundationModelEngine.generateDailyReflection(systemPrompt: systemPrompt, userMessage: userMessage)
            }
        }
        for attempt in 1...structuredNudgeAttempts {
            try Task.checkCancellation()
            do {
                let (quote, _) = try await draft()
                if let option = FMDailyGuard.matchOption(quote: quote, in: options), let text = try? validator(option) {
                    return text
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                #if DEBUG
                // Error type only, never prompt or entry content.
                print("[nudge] localized structured attempt \(attempt) failed (\(type(of: error)))")
                #endif
            }
        }
        return nil
    }

    private static func guardSources(from source: [Entry]) -> [FMDailyGuard.Source] {
        source.map { entry in
            var texts = [entry.text]
            for note in entry.voiceNotes {
                if let transcript = note.transcript, !transcript.isEmpty, transcript != entry.text { texts.append(transcript) }
            }
            return FMDailyGuard.Source(text: texts.joined(separator: "\n"), mood: entry.mood)
        }
    }

    static func assembleStructuredNudge(quote: String, insight: String, source: [Entry], recentNudges: [String], allowRepeat: Bool = false, on date: Date = Date()) -> String? {
        guard let verified = FMDailyGuard.verify(quote: quote, insight: insight, sources: guardSources(from: source)) else { return nil }
        if !allowRepeat, recentNudges.contains(where: { nudge in groundedNudgeOpeners.contains { nudge.hasPrefix($0 + verified.quote + "\"") } }) {
            return nil
        }
        let opener = nextGroundedNudgeOpener(after: recentNudges)
        let tip = groundedNudgeTip(forMood: source[verified.sourceIndex].mood, on: date)
        return opener + verified.quote + "\" " + verified.insight + (tip.map { " " + $0 } ?? "")
    }

    /// A second quotable sentence from `source` for the display-time line after the reflection
    /// (since iOS 3.0.8 / Mac 1.0.1, `reflectionWithAlsoQuote`): at least
    /// `FMDailyGuard.minQuoteWords` words, ending in sentence punctuation (never a cut-down chunk),
    /// no double quote, not overlapping the main quote. The longest such sentence, earliest on a tie, so the same
    /// entry always gives the same line. nil when the entry has nothing else to quote.
    static func secondGroundedQuote(excluding quote: String, source: [Entry]) -> String? {
        // Overlap is judged without end punctuation: "Long day." sits inside "Long day and more."
        func bare(_ s: String) -> String { s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".!?…,;: ")) }
        let main = bare(quote)
        // Whole sentences only. Quote candidates cut a long sentence into chunks at commas or word
        // windows ("because the manager moved…"); as a second quote a chunk reads as broken, so an
        // entry with no other full sentence gets no line.
        var whole = Set<String>()
        for entry in source {
            for text in [entry.text] + entry.voiceNotes.compactMap(\.transcript) {
                for rawLine in text.components(separatedBy: .newlines) {
                    let line = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        .replacing(/^(?:[-*•◦▪·☐☑✓✔]|\d{1,3}[.)]|\[[ xX]\])\s+/, with: "")
                    for sentence in splitAfter(line, boundaries: ".!?…", immediate: "。！？") {
                        whole.insert(sentence.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:—–-")))
                    }
                }
            }
        }
        var best: (text: String, words: Int)?
        var seen = Set<String>()
        for candidate in source.flatMap(groundedQuoteCandidates(of:)) where seen.insert(candidate).inserted {
            let lower = bare(candidate)
            guard whole.contains(candidate), let last = candidate.last, ".!?…".contains(last),
                  !candidate.contains("\""), !candidate.contains("\u{201C}"), !candidate.contains("\u{201D}"),
                  !lower.contains(main), !main.contains(lower) else { continue }
            let words = candidate.split(separator: " ").count
            guard words >= FMDailyGuard.minQuoteWords else { continue }
            if words > (best?.words ?? 0) { best = (candidate, words) }
        }
        return best?.text
    }

    /// What follows a verified quote when no model-written insight passed the checks and Gemma is not
    /// installed: one fixed line chosen by the mood the person gave the entry, the way the other
    /// languages' reflections are composed. Nothing for an entry without a mood (the quote alone would
    /// leave the app on the widget), so that case ends at the honest card.
    static let groundedNudgeMoodLines: [GroundedMoodBucket: String] = [
        .tired: "That sounds like a draining day.",
        .stressed: "That sounds like a lot to carry.",
        .sad: "That sounds like a hard day.",
        .good: "You seem to be in a good place today.",
    ]

    /// When Foundation Models refused every attempt for safety (a hospital, clinic or funeral day:
    /// round 11), no model text exists. The app shows the day's first quotable sentence and the
    /// fixed mood line, and no tip: a breathing or walk suggestion next to an ICU or funeral entry
    /// reads as tone-deaf. nil (honest card) when there's no mood line for the entry's mood.
    static func refusedDayNudge(source: [Entry], recentNudges: [String]) -> String? {
        guard let quote = groundedNudgeQuoteOptions(from: source, excludingQuotesIn: recentNudges).first,
              let index = source.firstIndex(where: { groundedQuoteCandidates(of: $0).contains(quote) }) else { return nil }
        return fixedLineNudge(quote: quote, sourceIndex: index, source: source, recentNudges: recentNudges, includeTip: false)
    }

    static func fixedLineNudge(quote: String, sourceIndex: Int, source: [Entry], recentNudges: [String], on date: Date = Date(), includeTip: Bool = true) -> String? {
        guard source.indices.contains(sourceIndex), let mood = source[sourceIndex].mood,
              let line = groundedNudgeMoodLines[GroundedMoodBucket(mood: mood)] else { return nil }
        let tip = includeTip ? groundedNudgeTip(forMood: mood, on: date) : nil
        return nextGroundedNudgeOpener(after: recentNudges) + quote + "\" " + line + (tip.map { " " + $0 } ?? "")
    }

    // "Flawed beats none" only covers flaws that are still truthful (repetitive phrasing,
    // stylistic drift) — it never meant "fabricated beats none." A repeat-only violation still
    // reflects something real in the entries, just phrased like a prior nudge, so it's shown
    // with `degraded: true` softening the push notification exactly as before. A grounding
    // violation means the text has no real connection to what was written — after maxAttempts
    // couldn't produce anything better, showing it anyway would put fabricated content in front
    // of the user with nothing distinguishing it from a real reflection (degraded only affects
    // push-notification wording, never persisted on the Insight itself). Substituting the
    // honest `dailyNudgeUngroundedFallback` message keeps `hasDailyNudgeForToday` satisfied
    // (no repeated generation attempts today) without ever showing invented content as if it
    // were real.
    private static func finalNudgeResult(
        _ result: (text: String, engine: LLMEngine),
        violatesGrounding: Bool
    ) -> (text: String, engine: LLMEngine, degraded: Bool) {
        guard violatesGrounding else { return (result.text, result.engine, true) }
        return (dailyNudgeUngroundedFallback, result.engine, true)
    }

    // "Check back tomorrow" used to be the framing here, but it overpromises: the background
    // pre-gen pass that would produce tomorrow's nudge only runs when there's an entry newer
    // than this one (mirrorApp.preGenerateInsightsIfNeeded's own gate) — with no new writing,
    // nothing retries on its own, tomorrow or otherwise. Leads with the one thing that's
    // actually true and actionable instead.
    static let dailyNudgeUngroundedFallback = String(
        localized: "MirrorNotes couldn't find today's reflection clearly grounded in what you wrote. Add a bit more to today's entry and it'll try again."
    )

    /// For an entry in a language the app writes no reflection for. Not "add more": more writing can't help,
    /// so the card says which languages work and offers no retry (`GroundingFallbackCard`, `isUnsupportedLanguageNotice`).
    static let dailyNudgeUnsupportedLanguageNotice = String(
        localized: "Reflections currently support English, German, Spanish, French, Italian, Portuguese, Russian, Japanese, Korean and Chinese."
    )

    /// The notice as the card shows it: the saved text (which lists the languages and must stay matchable), then
    /// what to do about it. Display only; nothing is saved with the hint.
    static func unsupportedLanguageCardMessage(_ notice: String) -> String {
        notice + "\n\n" + String(localized: "For now, write your entries in one of these languages to get reflections.")
    }

    static func isUnsupportedLanguageNotice(_ content: String) -> Bool {
        unsupportedLanguageNoticeTexts.contains(content)
    }

    // The fallbacks are saved in the device's language and sync. Matching only the current
    // language's text missed one saved on a device in another language, or before the user
    // switched (backlog A6): it then read as a real reflection, blocked the day's generation and
    // reached the widget. These are the catalog keys (the English source text); every bundled
    // language's translation is added from its .lproj. The translations have not been reworded
    // since they were added (git history of Localizable.xcstrings, 2026-10-10); a rewording must
    // keep the old text matchable, like `legacyUngroundedFallbacks`.
    static let fallbackCatalogKeys = (
        nudge: "MirrorNotes couldn't find today's reflection clearly grounded in what you wrote. Add a bit more to today's entry and it'll try again.",
        unsupportedLanguage: "Reflections currently support English, German, Spanish, French, Italian, Portuguese, Russian, Japanese, Korean and Chinese.",
        digest: "MirrorNotes couldn't find this week's digest clearly grounded in your entries. Try again, or write a bit more this week.",
        monthly: "MirrorNotes couldn't find this month's report clearly grounded in your entries. Try again, or write a bit more this month."
    )

    /// `key` in every language the app bundle carries, plus the key itself and this device's text.
    static func everyLanguage(ofCatalogKey key: String, current: String) -> Set<String> {
        var texts: Set<String> = [key, current]
        for language in Bundle.main.localizations where language != "Base" {
            guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
                  let bundle = Bundle(path: path) else { continue }
            texts.insert(bundle.localizedString(forKey: key, value: nil, table: nil))
        }
        return texts
    }

    private static let unsupportedLanguageNoticeTexts = everyLanguage(
        ofCatalogKey: fallbackCatalogKeys.unsupportedLanguage, current: dailyNudgeUnsupportedLanguageNotice
    )

    private static let ungroundedFallbackTexts: Set<String> = everyLanguage(ofCatalogKey: fallbackCatalogKeys.nudge, current: dailyNudgeUngroundedFallback)
        .union(unsupportedLanguageNoticeTexts)
        .union(everyLanguage(ofCatalogKey: fallbackCatalogKeys.digest, current: weeklyDigestUngroundedFallback))
        .union(everyLanguage(ofCatalogKey: fallbackCatalogKeys.monthly, current: monthlyReportUngroundedFallback))
        .union(legacyUngroundedFallbacks)

    /// Advisor-suggested detection: a fallback insight needs no schema change (no new field on
    /// `Insight`, no second CloudKit schema deploy stacked on the still-undeployed MoodCheckIn
    /// one) — plain content equality against these three constants is the whole mechanism, and
    /// it works retroactively on insights already saved before this existed.
    ///
    /// Real gap this closes, caught by advisor audit: the three constants below were reworded
    /// once already the same day this detection shipped (Mirror -> MirrorNotes, plus a full
    /// rewrite dropping "check back tomorrow"). Exact-equality-only would have silently stopped
    /// recognizing any fallback Insight already persisted with the old text — it would render as
    /// a normal `.loaded` card showing "Mirror couldn't find a digest..." verbatim, with no Try
    /// Again button, on data already sitting in the store. `legacyUngroundedFallbacks` keeps
    /// every prior wording matchable. This still isn't forward-proof — the next rewording has to
    /// remember to add today's current strings here too — but it's the deliberate tradeoff for
    /// staying schema-free; a `resolvedDigestState`-style pure function (flagged separately) is
    /// the more durable fix if this set grows unwieldy.
    static func isUngroundedFallback(_ content: String) -> Bool {
        ungroundedFallbackTexts.contains(content)
    }

    private static let legacyUngroundedFallbacks: Set<String> = [
        "Mirror couldn't find a reflection clearly grounded in today's entries. Check back tomorrow, or add a bit more to what you've written today.",
        "Mirror couldn't find a digest clearly grounded in this week's entries. Check back tomorrow, or write a bit more this week.",
        "Mirror couldn't find a report clearly grounded in this month's entries. Check back tomorrow, or write a bit more this month.",
    ]

    /// Fewer than this many entries in the current week → not enough to find a
    /// week's theme; the call sites show the "write more this week" state instead
    /// of generating a thin digest.
    static let weeklyDigestMinimumWeekEntries = 3

    /// Fewer than this many entries this month (checked only once
    /// `DateHelpers.isInLastWeekOfMonth` is also true — see the call sites) → not enough to
    /// reflect the month meaningfully. Previously two separate thresholds (10 near month-end, 20
    /// otherwise) let a report generate mid-month purely on entry count, before the month was
    /// actually over — one threshold now that generation itself is gated on being in the last
    /// week, not on this number alone.
    static let monthlyReportMinimumEntries = 10

    /// Whether a cached weekly digest is due for regeneration. True only when
    /// BOTH hold: the 24h cooldown since it was generated has elapsed (bounds LLM
    /// cost — same guard the monthly report uses), and at least one entry in the
    /// current week is newer than the digest (there's genuinely new material).
    /// The second condition matters because a digest can be generated mid-week
    /// (on-demand from the view) and then go stale as the rest of the week fills
    /// in under a "THIS WEEK'S THEME" label that promises freshness.
    /// A digest or report regeneration that comes back as the fallback while the period already has
    /// a real one keeps the real one (backlog A7): it isn't saved, since newest wins and a fallback
    /// row would replace a readable digest with "couldn't find…".
    static func keepsRealRowOverFallback(newText: String, cachedContent: String?) -> Bool {
        guard isUngroundedFallback(newText), let cachedContent else { return false }
        return !isUngroundedFallback(cachedContent)
    }

    /// Per device: when a regeneration for this period last came back as the fallback and was not
    /// saved (`keepsRealRowOverFallback`). Staleness is measured from it, so an unchanged period
    /// doesn't regenerate on every trigger.
    static func periodFallbackAttemptKey(_ type: InsightType, period: String) -> String {
        "mirror.periodFallbackAttempt.\(type.rawValue).\(period)"
    }

    static func recordKeptRealRow(_ type: InsightType, period: String) {
        let defaults = UserDefaults.standard
        let key = periodFallbackAttemptKey(type, period: period)
        // One key per type: drop the ones left from earlier weeks or months.
        let prefix = periodFallbackAttemptKey(type, period: "")
        for old in defaults.dictionaryRepresentation().keys where old.hasPrefix(prefix) && old != key {
            defaults.removeObject(forKey: old)
        }
        defaults.set(DateHelpers.now(), forKey: key)
    }

    /// The date a cached digest or report's staleness is measured from.
    static func stalenessBaseline(cachedAt: Date, _ type: InsightType, period: String) -> Date {
        let attempt = UserDefaults.standard.object(forKey: periodFallbackAttemptKey(type, period: period)) as? Date
        return max(cachedAt, attempt ?? .distantPast)
    }

    /// The weekly digest's own rule: stale as above, or (owner-approved exception to rule 4,
    /// 2026-12-09) one more on Sunday from 6 PM when the week's only digest so far was made before
    /// newer writing. A digest made just after midnight on Sunday otherwise blocked Sunday evening
    /// by the 24h cooldown, and Monday is a new week, so Sunday's writing reached no digest.
    /// At most two real digests a week (`digestsThisWeek` leaves the fallback card out).
    static func weeklyDigestNeedsRefresh(generatedAt: Date, newestWeekEntry: Date?, digestsThisWeek: Int,
                                         now: Date = DateHelpers.now(), calendar: Calendar = .current) -> Bool {
        if weeklyDigestIsStale(generatedAt: generatedAt, newestWeekEntry: newestWeekEntry, now: now) { return true }
        guard let newestWeekEntry, newestWeekEntry > generatedAt, digestsThisWeek < 2 else { return false }
        return calendar.component(.weekday, from: now) == 1 && calendar.component(.hour, from: now) >= 18
    }

    static func weeklyDigestIsStale(generatedAt: Date, newestWeekEntry: Date?, now: Date = DateHelpers.now()) -> Bool {
        guard let newestWeekEntry else { return false }
        let cooldownElapsed = now.timeIntervalSince(generatedAt) >= 24 * 60 * 60
        return cooldownElapsed && newestWeekEntry > generatedAt
    }

    /// The digest is explicitly "this week" — `WeeklyDigestView`, the C1 widget,
    /// and the `THIS WEEK'S THEME` section header all say so. `weekEntries` is the
    /// current ISO week only and is the sole source of the theme; `allEntries`
    /// (which includes them) is passed as long-term background for continuity in
    /// `WHAT'S BUILDING` / `NEXT WEEK`, never as digest material.
    static func generateWeeklyDigest(weekEntries: [Entry], allEntries: [Entry]) async throws -> (text: String, engine: LLMEngine) {
        // Same empty-context guard as generateNudge — see hasReadableContext's doc comment.
        let weekEntries = weekEntries.filter(hasReadableContext)
        let allEntries = allEntries.filter(hasReadableContext)
        guard !weekEntries.isEmpty else {
            throw InsightError.serviceUnavailable("no readable entries to ground a weekly digest in")
        }
        let thisWeek = weekEntries.sorted { $0.createdAt > $1.createdAt }
        let weekIDs = Set(weekEntries.map(\.id))
        let priorWeeks = allEntries
            .filter { !weekIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
        let languageSource = thisWeek.isEmpty ? priorWeeks : thisWeek
        let languageInstruction = responseLanguageInstruction(for: responseLanguageTarget(from: languageSource), task: .weeklyDigest)
        let recentEntries = Array(thisWeek.prefix(12))
        let backgroundEntries = Array(priorWeeks.prefix(14))
        let userMessage = buildUserMessage(
            title: "Weekly digest context",
            recentEntries: recentEntries,
            backgroundEntries: backgroundEntries,
            maxChars: weeklyDigestPromptBudget
        )
        let grounded = groundedDigestPlan(weekEntries: recentEntries, languageSource: languageSource)
        let localized = localizedGroundedDigest(weekEntries: recentEntries, languageSource: languageSource)
        // A language with no grounded digest (anything outside English and `groundedLocales`): the free-prose
        // prompt that answered here invented in about half its sections in English (RUBRIC_FM.md rounds 15-18), and
        // nothing checks it in other languages, so no model runs: the same notice the daily reflection shows.
        if localized == nil, let code = (responseLanguageTarget(from: languageSource) ?? responseLanguageTargetFromCurrentLocale())?.code,
           code != "en", groundedLocales[code] == nil {
            return (dailyNudgeUnsupportedLanguageNotice, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
        }
        let digestPlan = localized?.plan ?? grounded.plan
        let digestValidator: ((String) throws -> String)? = localized.map { $0.validator } ?? (grounded.quoteOptions.isEmpty ? nil : { text in
            try validateGroundedDigest(text, quoteOptions: grounded.quoteOptions)
        })
        if case .unsuitable = digestPlan {
            // Nothing quotable this week (only one- or two-word entries): the honest card on either
            // engine, as `generateNudge` does. On a Foundation Models device this used to fall through
            // to the retired free-prose WEEKLY_DIGEST_SYSTEM loop below.
            return (weeklyDigestUngroundedFallback, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
        }

        // The other Foundation Models languages (de, es, fr, it, pt, ja, ko, zh): the same structured draft,
        // but only its three quotes are used, each matched to one of the week's own sentences; every other
        // word is the app's translated text (groundedLocales), as on Gemma. The English checks can't vouch
        // for model-written text in other languages, so none is shown. Russian stays on Gemma.
        if let localized, case .grammarConstrained = localized.plan, localized.digestOptions.count == 3,
           let validator = localized.validator, usesStructuredFMNudge,
           let code = responseLanguageTarget(from: languageSource)?.code ?? responseLanguageTargetFromCurrentLocale()?.code,
           FoundationModelEngine.supports(languageCode: code) {
            let text = try await structuredFMLocalizedDigest(
                options: localized.digestOptions,
                validator: validator,
                systemPrompt: WEEKLY_DIGEST_FM_SYSTEM + (languageInstruction.map { "\n\n" + $0 } ?? ""),
                userMessage: userMessage
            )
            return (text ?? weeklyDigestUngroundedFallback, .foundationModels)
        }

        // English on Foundation Models: the structured digest (see WEEKLY_DIGEST_FM_SYSTEM). Free prose
        // never runs for English on a device that has Foundation Models.
        if localized == nil, case .grammarConstrained = grounded.plan, usesStructuredFMNudge {
            let text = try await structuredFMDigest(weekEntries: recentEntries, userMessage: userMessage)
            return (text ?? weeklyDigestUngroundedFallback, .foundationModels)
        }

        // Same isUngrounded backstop and bounded-retry-loop shape as generateNudge (see its doc
        // comment for the motivating "rain outside..." incident) — applied to the whole digest
        // (all six sections) rather than per-section, since WEEKLY_DIGEST_SYSTEM's "reference
        // actual words, moods, dates, or phrases" rule applies to the digest as a whole, and a
        // digest has far more words than a nudge to land a real one in, so the same
        // one-shared-word threshold is if anything looser here, not stricter.
        //
        // No repeatsPriorOpening equivalent here — scoped to grounding only, per what was asked.
        // Absence of an observed repeated-template failure for digests is NOT evidence it can't
        // happen: the nudge repeat was only caught because a user happened to scroll its history
        // list, and PastDigestCard (X-ray-wired the same way) could be sitting on an unnoticed
        // duplicate right now. Left open, not ruled out.
        let sourceEntries = recentEntries + backgroundEntries
        // A language Foundation Models cannot work in (Russian) goes straight to Gemma's grammar path,
        // as the daily reflection does: a first Foundation Models call there would be free prose.
        let fmHandlesDigestLanguage = groundedLocaleCode(for: languageSource).map { FoundationModelEngine.supports(languageCode: $0) } ?? true
        let maxAttempts = 3
        var lastResult: (text: String, engine: LLMEngine)?
        var currentUserMessage = userMessage

        for attempt in 1...maxAttempts {
            let result: (text: String, engine: LLMEngine)
            do {
                result = try await localGenerate(
                    systemPrompt: WEEKLY_DIGEST_SYSTEM,
                    userMessage: currentUserMessage,
                    task: .weeklyDigest,
                    responseLanguageInstruction: languageInstruction,
                    gemmaPlan: digestPlan,
                    gemmaValidator: digestValidator,
                    allowFoundationModels: fmHandlesDigestLanguage
                )
            } catch {
                // Every path that reaches lastResult here already failed the grounding check
                // (the only early-return above is the clean-result case) — so falling back to
                // it, unlike generateNudge's fail-open where a repeat-only violation is still
                // truthful, would mean showing fabricated content. Use the honest fallback
                // instead, same as the exhaustion path below.
                // Cancelled (backgrounded, or the refresh task's time ran out): not a failed
                // attempt. Saving the fallback here would show it all week (24h cache).
                if Task.isCancelled { throw CancellationError() }
                guard let previous = lastResult else { throw error }
                return (weeklyDigestUngroundedFallback, previous.engine)
            }

            // Same dilution fix as generateNudge: `sourceEntries` (recent + background, up to
            // 26 entries) can be large enough that a fabrication clears the combined-pool
            // minimum on coincidental overlap with background filler. `recentEntries` alone
            // (this week only) via the flat sharesNoWordWithRecent backstop — not a second
            // scaled isUngrounded pass, which regressed live against a small corpus (see that
            // function's doc comment).
            // Grammar-path output is verified by the plan's validator — see generateNudge.
            if result.engine == .gemma, case .grammarConstrained = digestPlan { return result }
            guard isUngrounded(result.text, sourceEntries: sourceEntries)
                || sharesNoWordWithRecent(result.text, recentEntries: recentEntries) else { return result }

            lastResult = result
            guard attempt < maxAttempts else { break }

            currentUserMessage = userMessage + """


                IMPORTANT: your digest above didn't reference anything actually written in the entries above — no shared word, event, or detail in any section. It read as generic, invented content rather than a reflection of what's there. Start over, naming a specific word, event, or detail actually present in the entries above.
                """
        }

        guard let lastResult else {
            throw InsightError.serviceUnavailable("weekly digest generation produced no result")
        }
        try Task.checkCancellation()
        return (weeklyDigestUngroundedFallback, lastResult.engine)
    }

    static let structuredDigestAttempts = 3

    /// The English weekly digest on Foundation Models: up to `structuredDigestAttempts` drafts, each section
    /// taken from the first draft where `FMDigestGuard` accepts it; whatever is still missing is filled by
    /// the app (`FMDigestGuard.assemble`). nil when the week has nothing to quote, or when every attempt
    /// threw (refusal, rate limit, exhausted context, assets unavailable) and no draft came back: the
    /// caller then shows the honest card, which never replaces a real row and is retried, instead of a
    /// digest the app wrote entirely on its own saved as a real one. A refused or failed draft counts as
    /// an attempt. Saved in the same labelled shape as the Gemma digest.
    static func structuredFMDigest(
        weekEntries: [Entry],
        userMessage: String,
        generator: (() async throws -> FMDigestGuard.Draft)? = nil
    ) async throws -> String? {
        let draft = generator ?? {
            try await LLMGenerationQueue.shared.run {
                try await FoundationModelEngine.generateWeeklyDigest(systemPrompt: WEEKLY_DIGEST_FM_SYSTEM, userMessage: userMessage)
            }
        }
        let sources = guardSources(from: weekEntries)
        var drafts: [FMDigestGuard.Draft] = []
        var verified: FMDigestGuard.Verified?
        for attempt in 1...structuredDigestAttempts {
            try Task.checkCancellation()
            do {
                drafts.append(try await draft())
                verified = FMDigestGuard.merge(drafts, sources: sources)
                if verified != nil { break }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                #if DEBUG
                // Error type only, never prompt or entry content.
                print("[digest] structured attempt \(attempt) failed (\(type(of: error)))")
                #endif
            }
        }
        try Task.checkCancellation()
        guard !drafts.isEmpty else { return nil }
        guard let sections = verified?.sections ?? FMDigestGuard.assemble(drafts, sources: sources)?.verified.sections else { return nil }
        let labels = weeklyDigestSectionLabels.map { $0["en"] ?? "" }
        return zip(labels, sections).map { "\($0): \($1)" }.joined(separator: "\n")
    }

    /// The weekly digest outside English on Foundation Models: each attempt's energy / building / watch quote
    /// is matched (`FMDailyGuard.matchOption`) to one of `options`' three lists; a slot keeps the first match
    /// across attempts, and a slot still empty after `structuredDigestAttempts` takes its list's first
    /// sentence not already in another slot. `validator` (the Gemma localized digest's) composes the
    /// translated text from the three. nil when that fails, or when every attempt threw and no draft came
    /// back (see `structuredFMDigest`). No model-written text is shown.
    static func structuredFMLocalizedDigest(
        options: [[String]],
        validator: (String) throws -> String,
        systemPrompt: String,
        userMessage: String,
        generator: (() async throws -> FMDigestGuard.Draft)? = nil
    ) async throws -> String? {
        guard options.count == 3, options.allSatisfy({ !$0.isEmpty }) else { return nil }
        let draft = generator ?? {
            try await LLMGenerationQueue.shared.run {
                try await FoundationModelEngine.generateWeeklyDigest(systemPrompt: systemPrompt, userMessage: userMessage)
            }
        }
        var picks: [String?] = [nil, nil, nil]
        var drafts = 0
        for attempt in 1...structuredDigestAttempts {
            try Task.checkCancellation()
            do {
                let d = try await draft()
                drafts += 1
                for (slot, quote) in [d.energyQuote, d.buildingQuote, d.watchQuote].enumerated() where picks[slot] == nil {
                    picks[slot] = FMDailyGuard.matchOption(quote: quote, in: options[slot])
                }
                if picks.allSatisfy({ $0 != nil }) { break }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                #if DEBUG
                // Error type only, never prompt or entry content.
                print("[digest] localized structured attempt \(attempt) failed (\(type(of: error)))")
                #endif
            }
        }
        try Task.checkCancellation()
        #if DEBUG
        // Counts only, never prompt or entry content.
        print("[digest] localized quotes picked by the model: \(picks.compactMap { $0 }.count)/3")
        #endif
        guard drafts > 0 else { return nil }
        return try? validator(filledDistinctPicks(picks, options: options).joined(separator: "\n"))
    }

    // Same overpromise problem as the nudge's old copy, worse here: weeklyDigestIsStale needs
    // BOTH a 24h cooldown AND a week-entry newer than this insight's own generatedAt — since
    // this fallback's generatedAt is "now," a same-day "check back tomorrow" with no new
    // writing would find nothing stale to regenerate. UI-side retry (bypassing the cache
    // entirely) is the real unblock — see InsightService.isUngroundedFallback and the
    // groundingFallback state it drives.
    static let weeklyDigestUngroundedFallback = String(
        localized: "MirrorNotes couldn't find this week's digest clearly grounded in your entries. Try again, or write a bit more this week."
    )

    // Previously had no grounding backstop at all, unlike generateNudge/generateWeeklyDigest —
    // a single unconditional localGenerate call. Same isUngrounded check and bounded-retry-loop
    // shape added here, checked against `allEntries` (which already includes monthEntries, so
    // that alone covers everything the prompt draws vocabulary from — see
    // buildMonthlyReportMessage's recentBlock/backgroundBlock, both sourced from these two sets).
    static func generateMonthlyReport(monthEntries: [Entry], allEntries: [Entry]) async throws -> (text: String, engine: LLMEngine) {
        // Same empty-context guard as generateNudge — see hasReadableContext's doc comment.
        let monthEntries = monthEntries.filter(hasReadableContext)
        let allEntries = allEntries.filter(hasReadableContext)
        guard !monthEntries.isEmpty else {
            throw InsightError.serviceUnavailable("no readable entries to ground a monthly report in")
        }
        let languageInstruction = responseLanguageInstruction(for: responseLanguageTarget(from: monthEntries), task: .monthlyReport)
        let userMessage = buildMonthlyReportMessage(monthEntries: monthEntries, allEntries: allEntries)
        let grounded = groundedMonthlyPlan(monthEntries: monthEntries)
        let localized = localizedGroundedMonthly(monthEntries: monthEntries)
        // Same as the weekly digest: no grounded report in this language, so the daily reflection's notice.
        if localized == nil, let code = (responseLanguageTarget(from: monthEntries) ?? responseLanguageTargetFromCurrentLocale())?.code,
           code != "en", groundedLocales[code] == nil {
            return (dailyNudgeUnsupportedLanguageNotice, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
        }
        let monthlyPlan = localized?.plan ?? grounded.plan
        let monthlyValidator: ((String) throws -> String)? = localized.map { $0.validator } ?? (grounded.quoteOptions.isEmpty ? nil : { text in
            try validateGroundedMonthly(text, quoteOptions: grounded.quoteOptions)
        })
        if case .unsuitable = monthlyPlan {
            // Nothing quotable this month (only one- or two-word entries): the honest card on either
            // engine, as for the weekly digest; never the free-prose MONTHLY_REPORT_SYSTEM loop below.
            return (monthlyReportUngroundedFallback, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
        }

        // Outside English on Foundation Models (de, es, fr, it, pt, ja, ko, zh): only the draft's quotes are used,
        // inside the app's translated lines, as for the weekly digest. Russian stays on Gemma.
        if let localized, case .grammarConstrained = localized.plan, localized.digestOptions.count == 3,
           let validator = localized.validator, usesStructuredFMNudge,
           let code = responseLanguageTarget(from: monthEntries)?.code ?? responseLanguageTargetFromCurrentLocale()?.code,
           FoundationModelEngine.supports(languageCode: code) {
            let text = try await structuredFMLocalizedMonthly(
                options: localized.digestOptions,
                validator: validator,
                systemPrompt: MONTHLY_REPORT_FM_SYSTEM + (languageInstruction.map { "\n\n" + $0 } ?? ""),
                userMessage: userMessage
            )
            return (text ?? monthlyReportUngroundedFallback, .foundationModels)
        }

        // English on Foundation Models: the model only picks the three sentences, as in the other languages;
        // every other line is `englishMonthlyText` (owner decision after RUBRIC_FM.md round 19).
        if localized == nil, case .grammarConstrained = grounded.plan, usesStructuredFMNudge,
           let parts = groundedMonthlyParts(
               monthEntries: monthEntries, code: "en",
               text: englishMonthlyText(month: Calendar.current.component(.month, from: monthEntries.map(\.createdAt).max() ?? Date()))
           ) {
            let text = try await structuredFMLocalizedMonthly(
                options: parts.options, validator: parts.compose,
                systemPrompt: MONTHLY_REPORT_FM_SYSTEM, userMessage: userMessage
            )
            return (text ?? monthlyReportUngroundedFallback, .foundationModels)
        }
        // Russian goes straight to Gemma's grammar path, as in generateWeeklyDigest.
        let fmHandlesMonthlyLanguage = groundedLocaleCode(for: monthEntries).map { FoundationModelEngine.supports(languageCode: $0) } ?? true
        let maxAttempts = 3
        var lastResult: (text: String, engine: LLMEngine)?
        var currentUserMessage = userMessage

        for attempt in 1...maxAttempts {
            let result: (text: String, engine: LLMEngine)
            do {
                result = try await localGenerate(
                    systemPrompt: MONTHLY_REPORT_SYSTEM,
                    userMessage: currentUserMessage,
                    task: .monthlyReport,
                    responseLanguageInstruction: languageInstruction,
                    gemmaPlan: monthlyPlan,
                    gemmaValidator: monthlyValidator,
                    allowFoundationModels: fmHandlesMonthlyLanguage
                )
            } catch {
                if Task.isCancelled { throw CancellationError() }  // see generateWeeklyDigest
                guard let previous = lastResult else { throw error }
                return (monthlyReportUngroundedFallback, previous.engine)
            }

            // Same dilution fix as generateNudge/generateWeeklyDigest: `allEntries` can span a
            // user's whole history, easily large enough for a fabrication to clear the combined
            // threshold on coincidental overlap. `monthEntries` alone (this month only) via the
            // flat sharesNoWordWithRecent backstop, not a second scaled isUngrounded pass (see
            // that function's doc comment for why the scaled version regressed on a small corpus).
            // Grammar-path output is verified by the plan's validator — see generateNudge.
            if result.engine == .gemma, case .grammarConstrained = monthlyPlan { return result }
            guard isUngrounded(result.text, sourceEntries: allEntries)
                || sharesNoWordWithRecent(result.text, recentEntries: monthEntries) else { return result }

            lastResult = result
            guard attempt < maxAttempts else { break }

            currentUserMessage = userMessage + """


                IMPORTANT: your report above didn't reference anything actually written in the entries above — no shared word, event, or detail in any section. It read as generic, invented content rather than a reflection of what's there. Start over, naming a specific word, event, or detail actually present in the entries above.
                """
        }

        guard let lastResult else {
            throw InsightError.serviceUnavailable("monthly report generation produced no result")
        }
        try Task.checkCancellation()
        return (monthlyReportUngroundedFallback, lastResult.engine)
    }

    /// The monthly report on Foundation Models, every language: the draft's moment / becoming / release quotes
    /// matched to `options` (the Gemma localized report's lists; release may be empty), first match per slot
    /// across attempts, gaps filled with the list's first sentence not already in another slot, composed by
    /// `validator`. nil when every attempt threw and no draft came back (see `structuredFMDigest`). No model
    /// text shown.
    static func structuredFMLocalizedMonthly(
        options: [[String]],
        validator: (String) throws -> String,
        systemPrompt: String,
        userMessage: String,
        generator: (() async throws -> FMMonthlyGuard.Draft)? = nil
    ) async throws -> String? {
        guard options.count == 3, !options[0].isEmpty, !options[1].isEmpty else { return nil }
        let draft = generator ?? {
            try await LLMGenerationQueue.shared.run {
                try await FoundationModelEngine.generateMonthlyReport(systemPrompt: systemPrompt, userMessage: userMessage)
            }
        }
        let slots = options[2].isEmpty ? 2 : 3
        var picks: [String?] = Array(repeating: nil, count: slots)
        var drafts = 0
        for attempt in 1...structuredDigestAttempts {
            try Task.checkCancellation()
            do {
                let d = try await draft()
                drafts += 1
                for (slot, quote) in [d.momentQuote, d.becomingQuote, d.releaseQuote].prefix(slots).enumerated() where picks[slot] == nil {
                    picks[slot] = FMDailyGuard.matchOption(quote: quote, in: options[slot])
                }
                if picks.allSatisfy({ $0 != nil }) { break }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                #if DEBUG
                print("[monthly] localized structured attempt \(attempt) failed (\(type(of: error)))")
                #endif
            }
        }
        try Task.checkCancellation()
        #if DEBUG
        // Counts only, never prompt or entry content.
        print("[monthly] localized quotes picked by the model: \(picks.compactMap { $0 }.count)/\(slots)")
        #endif
        guard drafts > 0 else { return nil }
        return try? validator(filledDistinctPicks(picks, options: options).joined(separator: "\n"))
    }

    /// The slots the model left empty, each filled with the first sentence of its list that no other slot
    /// already uses (the model's picks first, then earlier fills); the list's first sentence when every one
    /// is taken. Lists overlap (a week with no hard day offers the same sentences for two slots), and the
    /// plain first-of-list fill quoted one sentence in two sections.
    static func filledDistinctPicks(_ picks: [String?], options: [[String]]) -> [String] {
        var used = picks.compactMap { $0 }
        return picks.enumerated().map { slot, pick in
            if let pick { return pick }
            let fill = firstDistinct(in: options[slot], avoiding: used) ?? options[slot][0]
            used.append(fill)
            return fill
        }
    }

    /// The first of `options` that is not one of `used`.
    static func firstDistinct(in options: [String], avoiding used: [String]) -> String? {
        options.first { !used.contains($0) }
    }

    // Same reasoning as weeklyDigestUngroundedFallback — "check back tomorrow" could mean
    // "check back next month" once isInLastWeekOfMonth's window closes, and even inside that
    // window nothing regenerates without a newer entry. UI-side retry is the real unblock.
    static let monthlyReportUngroundedFallback = String(
        localized: "MirrorNotes couldn't find this month's report clearly grounded in your entries. Try again, or write a bit more this month."
    )

    /// Ask's retrieval: EmbeddingGemma (`SemanticSearchService`) once its model is installed and
    /// the index covers the journal, keyword search (`SearchService.search`) otherwise. Measured in
    /// tools/llmrig/retrieval: R@10 on paraphrased questions .07 (keyword) vs .76 (EmbeddingGemma v1).
    /// `within` (Ask inside one collection, 3.1.10) limits what is found to those entry ids. The
    /// semantic index is still handed the whole journal: a refresh drops the vectors of entries it
    /// isn't given, so passing only the collection would throw the rest of the index away.
    static func askRelevantEntries(question: String, newestFirst: [Entry], within: Set<UUID>? = nil) async -> [Entry] {
        let documents = newestFirst.map { SemanticSearchService.Document(id: $0.id, text: $0.insightContext) }
        let candidates = within.map { ids in newestFirst.filter { ids.contains($0.id) } } ?? newestFirst
        if let ids = await SemanticSearchService.shared.search(question: question, in: documents, limit: 10, among: within) {
            let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let found = ids.compactMap { byID[$0] }
            if !found.isEmpty { return found }
        }
        return SearchService.search(query: question, in: candidates, limit: 10)
    }

    /// Ask inside one collection (3.1.10, backlog 13): only `entryIDs` are searched and quoted. The
    /// name is used only for the app's own no-answer line; it never reaches a prompt.
    struct AskScope {
        let name: String
        let entryIDs: Set<UUID>
    }

    /// The no-answer line for a question asked inside a collection, in the answer's language.
    /// `%@` is replaced as text, so a name with `%` in it can't break the line.
    private static let scopedAskNoAnswerPhrases: [String: String] = [
        "en": "You haven't written about this in %@ yet.",
        "es": "Aún no has escrito sobre esto en %@.",
        "fr": "Tu n'as pas encore écrit à ce sujet dans %@.",
        "de": "Darüber hast du in %@ noch nicht geschrieben.",
        "it": "Non hai ancora scritto di questo in %@.",
        "ja": "%@にはまだこれについて書いていません。",
        "ko": "%@에는 아직 이것에 대해 쓰지 않았어요.",
        "pt": "Você ainda não escreveu sobre isso em %@.",
        "ru": "В «%@» об этом у тебя ещё нет записей.",
        "zh": "你还没有在%@里写过这个话题。",
    ]

    /// The language of Ask's no-answer reply, or nil when `text` is an answer.
    static func askNoAnswerLanguage(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let code = askNoAnswerPhrases.first(where: { $0.value == trimmed })?.key { return code }
        return isRewordedAskNoAnswer(trimmed) ? "en" : nil
    }

    static func scopedAskNoAnswer(name: String, languageCode: String) -> String {
        let phrase = scopedAskNoAnswerPhrases[languageCode] ?? scopedAskNoAnswerPhrases["en"]!
        return phrase.replacingOccurrences(of: "%@", with: name)
    }

    /// Whether `text` is the line `scopedAskNoAnswer` makes, in any language. AskView offers
    /// "Ask all entries instead" under it.
    static func isScopedAskNoAnswer(_ text: String, name: String) -> Bool {
        scopedAskNoAnswerPhrases.keys.contains { scopedAskNoAnswer(name: name, languageCode: $0) == text }
    }

    static func ask(question: String, entries: [Entry], scope: AskScope? = nil) async throws -> (text: String, engine: LLMEngine) {
        let result = try await answerAsk(question: question, entries: entries, within: scope?.entryIDs)
        guard let scope, let code = askNoAnswerLanguage(result.text) else { return result }
        return (scopedAskNoAnswer(name: scope.name, languageCode: code), result.engine)
    }

    private static func answerAsk(question: String, entries: [Entry], within: Set<UUID>?) async throws -> (text: String, engine: LLMEngine) {
        let question = cappedAskQuestion(question)
        // Same empty-context filter as generateNudge/generateWeeklyDigest/generateMonthlyReport
        // — see hasReadableContext's doc comment. Unlike those, no throw-when-empty here: Ask
        // already has its own honest "you haven't written about this yet" sentinel for when
        // nothing relevant is found (askNoAnswerPhrase below), which is the right UX for an
        // interactive query with no readable entries, not a thrown error.
        let entries = entries.filter(hasReadableContext)
        let journal = entries.sorted { $0.createdAt > $1.createdAt }
        // Inside a collection, only its entries are quoted or sent as background; the whole
        // journal still goes to retrieval so the semantic index keeps covering it.
        let sorted = within.map { ids in journal.filter { ids.contains($0.id) } } ?? journal
        if within != nil, sorted.isEmpty {
            let target = responseLanguageTarget(from: [], extraText: question) ?? responseLanguageTargetFromCurrentLocale()
            // A language without a grounded answer gets the same notice as with entries.
            if let code = target?.code, code != "en", groundedLocales[code] == nil {
                return (dailyNudgeUnsupportedLanguageNotice, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
            }
            return (askNoAnswerPhrase(for: target), LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
        }
        let relevant = await askRelevantEntries(question: question, newestFirst: journal, within: within)
        let relevantIDs = Set(relevant.map(\.id))
        let background = sorted.filter { !relevantIDs.contains($0.id) }.prefix(8)
        let target = responseLanguageTarget(from: relevant + Array(background), extraText: question) ?? responseLanguageTargetFromCurrentLocale()
        let languageInstruction = responseLanguageInstruction(for: target, task: .ask)
        // A language the app has no grounded answer for (anything outside English and `groundedLocales`):
        // nothing checks a model's answer there, so no model runs, on either engine (owner decision for
        // 3.1.3): the notice the daily reflection, digest and report show. AskView shows it without saving.
        if let code = target?.code, code != "en", groundedLocales[code] == nil {
            return (dailyNudgeUnsupportedLanguageNotice, LocalLLMService.prefersFoundationModels ? .foundationModels : .gemma)
        }
        let grounded = groundedAskPlan(question: question, pool: relevant + Array(background), languageCode: target?.code)
        // `noAnswer` only means there's nothing quotable at all (no entries with a usable
        // sentence). There's deliberately no "this topic isn't in your entries" shortcut on Gemma:
        // measured 2026-09-27, the word/embedding check it relied on said "not written about" for
        // answerable questions — 3/10 in English ("Do I exercise?" over a gym entry, "How are my
        // finances?" over a rent/budget entry, "What was my mood like?"), 2/11 in Italian — and
        // the only other judge on Gemma, the model itself, took a grammar-offered no-answer 24/24
        // even for answerable questions. The closest sentences under "The closest things you've
        // written:" is honest; a wrong "you haven't written about this" isn't.
        if grounded.noAnswer && !LocalLLMService.prefersFoundationModels {
            return (askNoAnswerPhrase(for: target), .gemma)
        }
        // English on Gemma: the closest sentence, picked without a model (rankedAskAnswer). Gemma's own
        // pick under groundedAskPlan's grammar was off-topic 4 times in 5. Other languages keep it until
        // their own rig round.
        if !LocalLLMService.prefersFoundationModels, (target?.code ?? "en") == "en",
           let answer = await rankedAskAnswer(question: question, pool: relevant + Array(background)) {
            return (answer, .search)
        }
        let localized = localizedGroundedAsk(question: question, pool: relevant + Array(background))
        let askPlan = grounded.noAnswer ? .unsuitable : (localized?.plan ?? grounded.plan)
        let askValidator: ((String) throws -> String)? = localized.map { $0.validator } ?? (grounded.quoteOptions.isEmpty ? nil : { text in
            try validateGroundedAsk(text, quoteOptions: grounded.quoteOptions)
        })
        if case .unsuitable = askPlan, !grounded.noAnswer, !LocalLLMService.prefersFoundationModels {
            return (askNoAnswerPhrase(for: target), .gemma)
        }
        let askMessage = buildAskMessage(entries: relevant, backgroundEntries: Array(background), question: question)
        let result = try await localGenerate(
            systemPrompt: ASK_SYSTEM,
            userMessage: askMessage,
            task: .ask,
            responseLanguageInstruction: languageInstruction,
            askNoAnswerPhrase: askNoAnswerPhrase(for: target),
            gemmaPlan: askPlan,
            gemmaValidator: askValidator,
            // Russian goes straight to Gemma's grammar path, as the reflection, digest and report do.
            allowFoundationModels: target.map { FoundationModelEngine.supports(languageCode: $0.code) } ?? true
        )
        guard result.engine == .foundationModels, result.text != askNoAnswerPhrase(for: target), usesStructuredFMNudge else { return result }
        // Foundation Models sometimes answers all in lowercase ("you wrote that you couldn't sleep…").
        let answer = capitalizedSentenceStarts(result.text, locale: Locale(identifier: target?.code ?? "en"))
        let quotes = await askEvidenceQuotes(
            answer: answer, askMessage: askMessage, pool: relevant + Array(background), languageCode: target?.code ?? "en"
        )
        return (quotes.map { answer + "\n\n" + $0 } ?? answer, result.engine)
    }

    /// The first letter of every sentence upper-cased (after the start, ". ", "! ", "? " or a line break), except
    /// after an abbreviation such as "e.g.", "Dr." or "a.m.". Letters only change case; nothing else is touched,
    /// and scripts without case are unchanged. Words inside quotation marks ("…", “…”, „…“, «…», 「…」, 『…』) are
    /// the person's own and are never changed, and a quote's closing mark doesn't start a new sentence. Every Ask
    /// language gets it (dd58c18: Foundation Models answered all in lowercase); `locale` is the answer's language,
    /// so a Turkish-style "i" upper-cases by that language's rules.
    static func capitalizedSentenceStarts(_ text: String, locale: Locale = Locale(identifier: "en")) -> String {
        var out = ""
        var capitalizeNext = true
        var lastWord = ""
        // The mark that ends the quotation the text is inside, if any.
        var closers: Set<Character>?
        for ch in text {
            if let open = closers {
                out.append(ch)
                if open.contains(ch) {
                    closers = nil
                    lastWord = String(ch)
                }
                continue
            }
            if let close = quoteClosers[ch] {
                out.append(ch)
                closers = close
                capitalizeNext = false
                continue
            }
            if capitalizeNext, ch.isLetter {
                out += String(ch).uppercased(with: locale)
                capitalizeNext = false
                lastWord = String(ch)
                continue
            }
            out.append(ch)
            if ch.isWhitespace {
                if let last = lastWord.last, ".!?".contains(last), !sentenceAbbreviations.contains(lastWord.lowercased()) { capitalizeNext = true }
                if ch.isNewline { capitalizeNext = true }
                lastWord = ""
            } else {
                lastWord.append(ch)
                if ch.isLetter || ch.isNumber { capitalizeNext = false }
            }
        }
        return out
    }

    /// Opening quotation marks and the marks that close them.
    private static let quoteClosers: [Character: Set<Character>] = [
        "\"": ["\""], "\u{201C}": ["\u{201D}"], "\u{201E}": ["\u{201C}", "\u{201D}"],
        "«": ["»"], "「": ["」"], "『": ["』"],
    ]

    /// Abbreviations whose period doesn't end a sentence: the guards' titles plus times and lists.
    static let sentenceAbbreviations = FMDailyGuard.titleAbbreviations.union(["a.m.", "p.m.", "etc.", "no."])

    /// The person's own sentences backing a Foundation Models Ask answer, formatted like Gemma's grounded Ask
    /// ("The closest things you've written: On 12 Oct, you wrote, "…"", or the language's `askPrefix` lines),
    /// or nil when none of the model's picks is in `pool` (or the call fails): the answer then shows alone.
    /// English matches with `FMDailyGuard.locate` as round 21 measured, then shows the whole sentence the match
    /// is in (`locateSentence`: a fragment can drop a "don't"); the other grounded languages with `matchOption`
    /// against whole sentences, as their daily reflection does. Other languages get none.
    static func askEvidenceQuotes(
        answer: String,
        askMessage: String,
        pool: [Entry],
        languageCode: String,
        picker: (() async throws -> [String])? = nil
    ) async -> String? {
        let loc = groundedLocales[languageCode]
        guard languageCode == "en" || loc != nil else { return nil }
        let pick = picker ?? {
            try await LLMGenerationQueue.shared.run {
                try await FoundationModelEngine.pickAskQuotes(systemPrompt: ASK_QUOTES_FM_SYSTEM, userMessage: askMessage + "\n\nAnswer given: " + answer)
            }
        }
        guard let picks = try? await pick() else { return nil }
        let dayFormatter = DateFormatter()
        if let _ = loc {
            dayFormatter.locale = Locale(identifier: languageCode)
            dayFormatter.setLocalizedDateFormatFromTemplate("d MMM")
        } else {
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.dateFormat = "d MMM"
        }
        let texts = pool.map(quotableText(of:))
        var shown: [(quote: String, day: String)] = []
        for pickText in picks {
            let found: (quote: String, index: Int)?
            if loc == nil {
                found = FMDailyGuard.locateSentence(quote: pickText, in: texts)
            } else {
                let options = pool.enumerated().flatMap { i, entry in groundedQuoteCandidates(of: entry).map { ($0, i) } }
                found = FMDailyGuard.matchOption(quote: pickText, in: options.map(\.0)).flatMap { option in
                    options.first { $0.0 == option }.map { ($0.0, $0.1) }
                }
            }
            guard let found, !shown.contains(where: { $0.quote.contains(found.quote) || found.quote.contains($0.quote) }) else { continue }
            shown.append((found.quote, dayFormatter.string(from: pool[found.index].createdAt)))
        }
        guard !shown.isEmpty else { return nil }
        if let loc {
            return ([loc.askPrefix] + shown.map { "\($0.day) – \(loc.open)\($0.quote)\(loc.close)" }).joined(separator: "\n")
        }
        return groundedAskPrefix + shown.map { "On \($0.day), you wrote, \"\($0.quote)\"" }.joined(separator: " ")
    }

    static func detectEmotion(text: String) async throws -> String {
        let trimmed = String(text.prefix(3000))
        // Emotion detection isn't saved as an Insight (it sets Entry.mood directly), so which
        // engine ran doesn't need attribution — .engine is discarded here. If a future pass
        // ever persists mood provenance (e.g. an Entry-level "detected by" field), this is the
        // line to revisit.
        let response = try await localGenerate(
            systemPrompt: EMOTION_DETECT_SYSTEM,
            userMessage: trimmed,
            task: .emotion,
            responseLanguageInstruction: nil
        )
        return normalizeEmotion(response.text)
    }

    // Research/validation stage only — not yet called from generateNudge or any production
    // path. See GROUNDING_VERIFY_SYSTEM's doc comment for why this exists and its scope choice.
    // Never throws — fails CLOSED (isFabricated=true) on anything, not just an unparseable
    // response: matching this whole guard system's existing philosophy ("flawed beats none, but
    // never fabricated beats none" — finalNudgeResult's comment), an inconclusive verdict is not
    // evidence of grounding. This includes localGenerate itself throwing — its internal
    // validate-retry exhausting on an unparseable response surfaces as
    // InsightError.incompleteResponse, which an earlier version of this function let propagate
    // uncaught, making the "fails closed" promise in this comment false whenever that happened
    // (caught live by GroundingSampleHarness's polarity-flip test, which hit exactly this path).
    static func verifyGroundingSemantic(nudgeText: String, recentEntries: [Entry]) async -> (isFabricated: Bool, raw: String) {
        let entriesBlock = formatEntries(recentEntries, maxChars: 3_000)
        let userMessage = """
            RECENT ENTRIES:
            \(entriesBlock)

            REFLECTION:
            \(nudgeText)
            """
        let response: (text: String, engine: LLMEngine)
        do {
            response = try await localGenerate(
                systemPrompt: GROUNDING_VERIFY_SYSTEM,
                userMessage: userMessage,
                task: .groundingVerification,
                responseLanguageInstruction: nil
            )
        } catch {
            return (true, "<verification generation failed: \(error)>")
        }
        guard let verdict = recognizedGroundingVerdict(response.text) else {
            return (true, response.text)
        }
        return (verdict == .fabricated, response.text)
    }

    // Never persisted as an Insight — ephemeral, in-editor-only, discarded once the chip is
    // dismissed or the entry is saved. Keeps this feature schema-free: WriteView holds the
    // question in @State only, matching the security rule that draft-adjacent text stays
    // entirely on-device and un-cached.
    //
    // On Gemma the model doesn't write the question: see groundedFollowUpPlan.
    static func generateFollowUp(currentText: String) async throws -> (text: String, engine: LLMEngine) {
        let trimmed = String(currentText.suffix(3000))
        let target = responseLanguageTarget(from: [], extraText: trimmed) ?? responseLanguageTargetFromCurrentLocale()
        let languageInstruction = responseLanguageInstruction(for: target, task: .followUp)
        let grounded = groundedFollowUpPlan(draft: trimmed, languageCode: target?.code)
        return try await localGenerate(
            systemPrompt: FOLLOW_UP_SYSTEM,
            userMessage: trimmed,
            task: .followUp,
            responseLanguageInstruction: languageInstruction,
            gemmaPlan: grounded.plan,
            gemmaValidator: grounded.validator
        )
    }

    // Tier 2 ("Talk it out", writing-roadmap.md) — a guided, multi-turn entry starter.
    // Deliberately reuses the .followUp task rather than adding a new LocalLLMTask case: the
    // output shape (one short question, ending in "?") is identical, only the system prompt and
    // conversation framing differ, so the existing validator/cleaning/retry machinery for
    // .followUp applies unchanged. Every turn is caller-held @State (see TalkItOutView) — never
    // persisted, never written anywhere until the user explicitly inserts the composed result
    // into a real draft.
    static func generateGuidedQuestion(conversationSoFar: [(question: String, answer: String)]) async throws -> (text: String, engine: LLMEngine) {
        let userMessage = guidedQuestionUserMessage(conversationSoFar: conversationSoFar)
        let allAnswers = conversationSoFar.map(\.answer).joined(separator: " ")
        let target = responseLanguageTarget(from: [], extraText: allAnswers) ?? responseLanguageTargetFromCurrentLocale()
        let languageInstruction = responseLanguageInstruction(for: target, task: .followUp)
        return try await localGenerate(
            systemPrompt: GUIDED_ENTRY_SYSTEM,
            userMessage: userMessage,
            task: .followUp,
            responseLanguageInstruction: languageInstruction
        )
    }

    /// Same cap as the follow-up chip's draft (same .followUp task, so it fits Gemma's context).
    static let guidedTranscriptBudget = 3_000

    // Answers have no length cap in TalkItOutView, so the transcript is cut to its newest
    // characters: security rule 3 (oldest content first), and an uncapped one overflowed Gemma.
    static func guidedQuestionUserMessage(conversationSoFar: [(question: String, answer: String)]) -> String {
        guard !conversationSoFar.isEmpty else {
            return "This is the start of a new guided journal entry. Ask your first question."
        }
        let transcript = conversationSoFar
            .map { "Q: \($0.question)\nA: \($0.answer)" }
            .joined(separator: "\n\n")
        return "Conversation so far:\n\(String(transcript.suffix(guidedTranscriptBudget)))\n\nAsk the next question."
    }

    /// The AI voice's form of address where the fixed Gemma text (`groundedLocales`, and the
    /// existing AI replies like `askNoAnswerPhrases`) already says tu/ты. Measured on Foundation
    /// Models (synthetic entries, N=10 per task): Russian said вы in 3/30 nudges, digests and
    /// follow-ups without it, 0/30 with it. French was already 0/30 (its "vous" hits were plural,
    /// "entre vous et Karan"); the line is a safeguard there. Safety-filter refusals unchanged
    /// (ru nudges 4/20 without, 3/20 with).
    private static let responseRegisterInstructions: [String: String] = [
        "fr": #"Address the user informally as "tu", never "vous"."#,
        "ru": #"Address the user informally as "ты", never "вы"."#,
    ]

    // Gemma's system prompts are English, so without an explicit directive it tends
    // to answer in English even when the journal content is not. Emotion detection
    // is intentionally skipped because it must return the persisted English mood key.
    private static func responseLanguageInstruction(for target: ResponseLanguageTarget?, task: LocalLLMTask) -> String? {
        // groundingVerification skipped for the same reason emotion is: it must return exactly
        // one of two fixed English tokens (GROUNDED/FABRICATED), not localized prose.
        guard task != .emotion, task != .groundingVerification else { return nil }
        guard let target = target ?? responseLanguageTargetFromCurrentLocale() else { return nil }
        // Every base prompt is already English. For an English target the templates below read
        // "Respond only in English. Do not use English unless quoting the user's own words." — a
        // direct contradiction that shipped to every English-writing user from 0e31e03 (2026-07-05)
        // until 2026-09-26. Foundation Models shrugged it off; a 1B model can't.
        guard target.code != "en" else { return nil }
        let register = responseRegisterInstructions[target.code].map { " " + $0 } ?? ""

        switch task {
        case .weeklyDigest, .monthlyReport:
            let labels = localizedSectionLabels(for: task, languageCode: target.code)
            return """
            Use exactly these section labels instead of any English labels listed above:
            \(labels.joined(separator: "\n"))

            Write all reflection prose after each label only in \(target.name). Do not use English in the prose unless quoting the user's own words.\(register)
            """
        case .dailyNudge, .ask, .followUp:
            return "Respond only in \(target.name). Do not use English unless quoting the user's own words.\(register)"
        case .emotion, .groundingVerification:
            return nil
        }
    }

    private static func localizedSectionLabels(for task: LocalLLMTask, languageCode: String) -> [String] {
        let labels: [[String: String]]
        switch task {
        case .weeklyDigest:
            labels = weeklyDigestSectionLabels
        case .monthlyReport:
            labels = monthlyReportSectionLabels
        case .dailyNudge, .ask, .emotion, .followUp, .groundingVerification:
            return []
        }
        return labels.map { section in
            section[languageCode] ?? section["en"] ?? ""
        }
    }

    private static func responseLanguageTarget(from entries: [Entry], extraText: String? = nil) -> ResponseLanguageTarget? {
        var scores: [String: Double] = [:]

        if let extraText {
            scoreDetectedLanguage(in: extraText, multiplier: 1.4, into: &scores)
        }

        for entry in entries {
            scoreDetectedLanguage(in: entry.text, multiplier: 1.0, into: &scores)

            for voiceNote in entry.voiceNotes {
                if let code = normalizedLanguageCode(voiceNote.languageCode) {
                    let transcriptLength = voiceNote.transcript?.count ?? 0
                    scores[code, default: 0] += Double(max(120, transcriptLength))
                }
                scoreDetectedLanguage(in: voiceNote.transcript, multiplier: 1.0, into: &scores)
            }
        }

        guard let code = scores.max(by: { $0.value < $1.value })?.key else {
            return nil
        }
        return responseLanguageTarget(forCode: code)
    }

    #if DEBUG
    /// Tests only: stands in for the device language.
    @TaskLocal static var deviceLanguageForTesting: String?
    #endif

    private static func responseLanguageTargetFromCurrentLocale() -> ResponseLanguageTarget? {
        #if DEBUG
        if let code = deviceLanguageForTesting { return responseLanguageTarget(forCode: code) }
        #endif
        guard let code = Locale.current.language.languageCode?.identifier else { return nil }
        return responseLanguageTarget(forCode: code)
    }

    private static func scoreDetectedLanguage(in text: String?, multiplier: Double, into scores: inout [String: Double]) {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmed.count >= 20 else { return }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= 0.35,
              let code = normalizedLanguageCode(language.rawValue)
        else { return }

        scores[code, default: 0] += Double(min(trimmed.count, 1_500)) * confidence * multiplier
    }

    private static func responseLanguageTarget(forCode rawCode: String) -> ResponseLanguageTarget? {
        guard let code = normalizedLanguageCode(rawCode) else { return nil }
        let knownNames: [String: String] = [
            "en": "English",
            "es": "Spanish",
            "ja": "Japanese",
            "zh": "Chinese (Simplified)",
            "de": "German",
            "fr": "French",
            "pt": "Portuguese",
            "ko": "Korean",
            "it": "Italian",
            "ru": "Russian",
        ]
        let name = knownNames[code]
            ?? Locale(identifier: "en").localizedString(forLanguageCode: code)
            ?? Locale(identifier: "en").localizedString(forIdentifier: code)
        guard let name, !name.isEmpty else { return nil }
        return ResponseLanguageTarget(code: code, name: name)
    }

    private static func normalizedLanguageCode(_ rawCode: String?) -> String? {
        let raw = rawCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return nil }

        let locale = Locale(identifier: raw)
        if let code = locale.language.languageCode?.identifier.lowercased(), code != "und" {
            return code
        }

        let fallback = raw
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first?
            .lowercased()
        guard let fallback, fallback != "und" else { return nil }
        return fallback
    }

    // Bumped from private to internal (same-file scope otherwise) as a test seam for
    // GroundingSampleHarness, which needs to call the raw single-shot generation directly (no
    // retry loop, no grounding-fallback substitution) to see what Gemma actually produced before
    // any guard intervened — same reasoning as this file's header comment on `validate`/
    // `cleaned*Output()`.
    static func localGenerate(
        systemPrompt basePrompt: String,
        userMessage: String,
        task: LocalLLMTask,
        responseLanguageInstruction: String?,
        askNoAnswerPhrase: String? = nil,
        gemmaPlan: LocalLLMService.GemmaPlan = .samePrompt,
        gemmaValidator: ((String) throws -> String)? = nil,
        allowFoundationModels: Bool = true
    ) async throws -> (text: String, engine: LLMEngine) {
        let systemPrompt: String
        if let instruction = responseLanguageInstruction {
            systemPrompt = basePrompt + "\n\n" + instruction
        } else {
            systemPrompt = basePrompt
        }
        let finalSystemPrompt: String
        if task == .ask {
            let phrase = askNoAnswerPhrase ?? askNoAnswerSentinelEN
            finalSystemPrompt = systemPrompt + "\n\nIf the entries truly contain nothing related to the question, respond exactly: \(phrase)"
        } else {
            finalSystemPrompt = systemPrompt
        }
        // Grammar-constrained Gemma output has its own shape (a verbatim quote, which the generic
        // first-person check would reject for containing the writer's own "my"/"I"), so it gets
        // the plan's validator instead. Foundation Models output always takes the generic path.
        func validated(_ result: (text: String, engine: LLMEngine)) throws -> String {
            if result.engine == .gemma, case .grammarConstrained = gemmaPlan, let gemmaValidator {
                return try gemmaValidator(result.text)
            }
            return try validate(result.text, for: task, askNoAnswerPhrase: askNoAnswerPhrase)
        }
        // The tu/ты register line is for Foundation Models only. On llmrig it barely moved Gemma's
        // register (French follow-ups 7/10 -> 6/10 vous, Russian 10/10 -> 8/10 вы) and made it
        // tack ", tu ?" onto 3/10 French questions, so Gemma's copy of a shared prompt drops it.
        var plan = gemmaPlan
        if case .samePrompt = gemmaPlan {
            let gemmaSystemPrompt = responseRegisterInstructions.values.reduce(finalSystemPrompt) {
                $0.replacingOccurrences(of: " " + $1, with: "")
            }
            if gemmaSystemPrompt != finalSystemPrompt { plan = .ownSystemPrompt(gemmaSystemPrompt) }
        }
        do {
            do {
                let first = try await queuedGenerate(systemPrompt: finalSystemPrompt, userMessage: userMessage, task: task, gemmaPlan: plan, allowFoundationModels: allowFoundationModels)
                return (try validated(first), first.engine)
            } catch InsightError.emptyResponse, InsightError.incompleteResponse, LocalLLMError.emptyResponse {
                let retryMessage = retryUserMessage(original: userMessage, task: task)
                let second = try await queuedGenerate(systemPrompt: finalSystemPrompt, userMessage: retryMessage, task: task, gemmaPlan: plan, allowFoundationModels: allowFoundationModels)
                return (try validated(second), second.engine)
            } catch LocalLLMError.contextExhausted {
                // No resetContext() here: outside the queue it could stop another caller's
                // stream, and the retry's generate() resets inside it (backlog A15).
                let second = try await queuedGenerate(systemPrompt: finalSystemPrompt, userMessage: userMessage, task: task, gemmaPlan: plan, allowFoundationModels: allowFoundationModels)
                return (try validated(second), second.engine)
            }
        } catch let error as InsightError {
            throw error
        } catch is CancellationError {
            // Not a model failure: callers tell cancellation apart by its type (backlog A15).
            throw CancellationError()
        } catch {
            throw InsightError.serviceUnavailable(error.localizedDescription)
        }
    }

    private static func queuedGenerate(systemPrompt: String, userMessage: String, task: LocalLLMTask, gemmaPlan: LocalLLMService.GemmaPlan = .samePrompt, allowFoundationModels: Bool = true) async throws -> (text: String, engine: LLMEngine) {
        let raw = try await LLMGenerationQueue.shared.run {
            try await LocalLLMService.shared.generate(
                systemPrompt: systemPrompt,
                userMessage: userMessage,
                task: task,
                gemmaPlan: gemmaPlan,
                allowFoundationModels: allowFoundationModels
            )
        }
        // Grammar-constrained output is already in final shape and holds a verbatim quote of the
        // user's own words. The cleaners below rewrite first person ("I felt" -> "you felt") and
        // strip brackets/asterisks — applied here they would corrupt the quote.
        if raw.engine == .gemma, case .grammarConstrained = gemmaPlan {
            return (raw.text.trimmingCharacters(in: .whitespacesAndNewlines), raw.engine)
        }

        let cleaned: String
        switch task {
        case .weeklyDigest:
            cleaned = raw.text.cleanedDigestOutput()
        case .monthlyReport:
            cleaned = raw.text.cleanedMonthlyReportOutput()
        case .dailyNudge, .ask, .emotion, .followUp, .groundingVerification:
            cleaned = raw.text.cleanedInsightOutput()
        }
        return (cleaned, raw.engine)
    }

    private static func retryUserMessage(original: String, task: LocalLLMTask) -> String {
        """
        \(original)

        IMPORTANT:
        Your previous response was incomplete or malformed. Write the full final answer again from the beginning.
        Finish with a complete sentence and final punctuation.
        Do not continue the previous answer.
        \(retryConstraint(for: task))
        """
    }

    private static func retryConstraint(for task: LocalLLMTask) -> String {
        switch task {
        case .dailyNudge:
            return "Return only 2-3 complete sentences under 100 words."
        case .weeklyDigest:
            return "Return exactly the required six labeled lines. Every section must have 1-2 complete sentences after the colon, under 70 words per section."
        case .monthlyReport:
            return "Return exactly the six required labeled sections from the system prompt. The image section must start with a vivid metaphor. The final question section must end with a question mark. Every other section must end with a complete sentence."
        case .ask:
            return "Return only 3-5 complete sentences. Do not invent facts not in the entries."
        case .emotion:
            return "Return exactly one allowed mood word and nothing else."
        case .followUp:
            return "Return exactly one short question, ending with a question mark, under 18 words. Nothing before or after it."
        case .groundingVerification:
            return "Return exactly one word: GROUNDED or FABRICATED. Nothing else."
        }
    }

    // Internal (not private) so InsightValidationTests can exercise it directly via
    // @testable import — this is the one seam the fixture-based structural test harness
    // (see .claude/2.1.0-design-plan.md, Track A1) needs into otherwise-private validation
    // logic. No other access change: validateWeeklyDigest/validateMonthlyReport/etc. stay
    // private and are reached only through this dispatch, same as production callers.
    static func validate(_ text: String, for task: LocalLLMTask, askNoAnswerPhrase: String? = nil) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InsightError.emptyResponse }

        switch task {
        case .dailyNudge:
            // DAILY_NUDGE_LEGACY_SYSTEM explicitly sanctions "I noticed ..." as Mirror's own voice
            // ("never the journal writer's voice") — .strictExceptMirrorNoticed blocks every
            // other journal-writer-shaped "I ..."/"my ..." construction but tolerates that one,
            // matching the prompt's own carve-out instead of a blanket ban or a blanket pass.
            return try validateCompleteProse(
                trimmed,
                minimumCharacters: 45,
                maximumWords: 120,
                allowedSentenceRange: 1...4,
                firstPersonPolicy: .strictExceptMirrorNoticed
            )
        case .ask:
            let expectedPhrase = askNoAnswerPhrase ?? askNoAnswerSentinelEN
            if trimmed == askNoAnswerSentinelEN || trimmed == expectedPhrase || isRewordedAskNoAnswer(trimmed) {
                return expectedPhrase
            }
            // ASK_SYSTEM grants no Mirror-voice exception at all ("Address the person as
            // you/your only") — .strict, not .strictExceptMirrorNoticed.
            return try validateCompleteProse(
                trimmed,
                minimumCharacters: 35,
                maximumWords: 140,
                allowedSentenceRange: 1...6,
                firstPersonPolicy: .strict
            )
        case .weeklyDigest:
            return try validateWeeklyDigest(trimmed)
        case .monthlyReport:
            return try validateMonthlyReport(trimmed)
        case .emotion:
            guard recognizedEmotion(trimmed) != nil else {
                throw InsightError.incompleteResponse
            }
            return trimmed
        case .followUp:
            return try validateFollowUp(trimmed)
        case .groundingVerification:
            guard recognizedGroundingVerdict(trimmed) != nil else {
                throw InsightError.incompleteResponse
            }
            return trimmed
        }
    }

    private static func validateFollowUp(_ text: String) throws -> String {
        guard text.hasSuffix("?") else { throw InsightError.incompleteResponse }
        guard text.count >= 8, text.count <= 160 else { throw InsightError.incompleteResponse }
        // Reject if a second question mark shows up mid-string — a sign the model produced
        // more than the "exactly one question" the prompt asks for, not a single clean ask.
        guard text.filter({ $0 == "?" }).count == 1 else { throw InsightError.incompleteResponse }
        guard !containsJournalWriterFirstPerson(text) else { throw InsightError.incompleteResponse }
        return text
    }

    // .strictExceptMirrorNoticed exists only for dailyNudge's sanctioned "I noticed" — see the
    // call site in validate(). Every other task that checks first person at all (ask, and
    // validateWeeklyDigest/validateMonthlyReport below) uses .strict.
    private enum FirstPersonPolicy {
        case strict
        case strictExceptMirrorNoticed
    }

    private static func validateCompleteProse(
        _ text: String,
        minimumCharacters: Int,
        maximumWords: Int,
        allowedSentenceRange: ClosedRange<Int>,
        firstPersonPolicy: FirstPersonPolicy
    ) throws -> String {
        guard text.count >= minimumCharacters else { throw InsightError.incompleteResponse }
        guard endsAsCompleteSentence(text) else { throw InsightError.incompleteResponse }
        guard !hasDanglingEnding(text) else { throw InsightError.incompleteResponse }
        // A 1B model sometimes acknowledges the task ("Okay, you've got it. Let's
        // see what you can offer.") before the real reflection — no journal grounds
        // it, and length/first-person/ending checks all pass it. Reject so the
        // existing retry produces a clean answer.
        guard !startsWithMetaPreamble(text) else { throw InsightError.incompleteResponse }
        switch firstPersonPolicy {
        case .strict:
            guard !containsJournalWriterFirstPerson(text) else { throw InsightError.incompleteResponse }
        case .strictExceptMirrorNoticed:
            guard !containsJournalWriterFirstPerson(text, allowMirrorNoticed: true) else { throw InsightError.incompleteResponse }
        }

        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard words.count <= maximumWords else { throw InsightError.incompleteResponse }

        let sentences = text.filter { ".!?".contains($0) }.count
        guard allowedSentenceRange.contains(max(1, sentences)) else { throw InsightError.incompleteResponse }
        return text
    }

    private static func validateWeeklyDigest(_ text: String) throws -> String {
        let normalizedText = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
        let requiredHeaders = weeklyDigestSectionLabels.map { Array($0.values) }

        for (index, headerAliases) in requiredHeaders.enumerated() {
            guard let body = digestBody(for: headerAliases, at: index, in: normalizedText, headers: requiredHeaders) else {
                throw InsightError.incompleteResponse
            }
            guard body.count >= 20,
                  body.count <= 400,
                  endsAsCompleteSentence(body),
                  !hasDanglingEnding(body),
                  !containsJournalWriterFirstPerson(body) else {
                throw InsightError.incompleteResponse
            }
        }

        return normalizedText
    }

    private static func validateMonthlyReport(_ text: String) throws -> String {
        let normalizedText = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")

        guard normalizedText.count >= 80 else { throw InsightError.incompleteResponse }

        let requiredHeaders = monthlyReportSectionLabels.map { Array($0.values) }
        let questionHeaderAliases = monthlyReportSectionLabels[5].map(\.value)

        for (index, headerAliases) in requiredHeaders.enumerated() {
            guard let body = digestBody(for: headerAliases, at: index, in: normalizedText, headers: requiredHeaders) else {
                throw InsightError.incompleteResponse
            }
            guard body.count >= 15,
                  body.count <= 350,
                  endsAsCompleteSentence(body),
                  !hasDanglingEnding(body),
                  !containsJournalWriterFirstPerson(body) else {
                throw InsightError.incompleteResponse
            }
            // The closing question must end with "?"
            if !Set(headerAliases).isDisjoint(with: questionHeaderAliases) {
                guard body.trimmingCharacters(in: .whitespacesAndNewlines).last == "?" else {
                    throw InsightError.incompleteResponse
                }
            }
        }

        return normalizedText
    }

    /// True when the response opens with a short sentence that acknowledges the
    /// request rather than reflecting — a preamble to strip by rejecting. Narrow
    /// on purpose: the first sentence must be short, match a meta-acknowledgment
    /// shape, AND be followed by more text (so a legitimate reflection that
    /// merely opens with "Okay," is untouched). Exercised via `validate(_:for:)`
    /// in InsightValidationTests, same as the other prose gates here.
    private static func startsWithMetaPreamble(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // ":" is a delimiter too — an announce line ("Here's a reflection for you:")
        // has no "." before the colon, so without it the whole first paragraph
        // reads as one long "sentence" and the ≤12-word guard below bails.
        guard let end = trimmed.firstIndex(where: { ".!?:".contains($0) }) else { return false }
        let first = String(trimmed[..<end]).lowercased()
        let rest = trimmed[trimmed.index(after: end)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return false }
        guard first.split(whereSeparator: { " \n".contains($0) }).count <= 12 else { return false }

        let metaPhrases = [
            "you've got it", "you got it", "here we go", "here you go",
            "let's see what you", "let's take a look", "let me take a look",
            "let me look at", "here's what i", "here is what i",
            "here's your reflection", "here is your reflection",
            "here's a reflection", "as you requested", "as requested",
            "let's begin", "let's get started", "let's dive in",
            "what you can offer", "let's do this", "on it",
        ]
        if metaPhrases.contains(where: { first.contains($0) }) { return true }

        let bareAcks: Set<String> = [
            "okay", "ok", "alright", "sure", "got it", "understood",
            "no problem", "of course", "certainly", "sounds good", "will do",
        ]
        let stripped = first.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?-–—"))
        return bareAcks.contains(stripped)
    }

    private static func endsAsCompleteSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return ".!?".contains(last)
    }

    private static func hasDanglingEnding(_ text: String) -> Bool {
        let lower = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            .lowercased()

        let danglingEndings = [
            " and", " but", " because", " so", " while", " although", " though", " with", " without",
            " into", " toward", " towards", " about", " around", " through", " from", " for", " to",
            " it seems like", " it sounds like"
        ]
        return danglingEndings.contains { lower.hasSuffix($0) }
    }

    // allowMirrorNoticed: true removes "notice|noticed" from the blocked-verb group — the one
    // "I ..." construction DAILY_NUDGE_LEGACY_SYSTEM sanctions as Mirror's own voice. Every other
    // caller (ask, weeklyDigest, monthlyReport) uses the default false — their prompts grant
    // no such exception.
    private static func containsJournalWriterFirstPerson(_ text: String, allowMirrorNoticed: Bool = false) -> Bool {
        let verbGroup = allowMirrorNoticed
            ? "am|seem|feel|felt|think|thought|work|try|tried|need|needed|want|wanted|sound|sounds|plan|planned|can|could|will|would|should|have|had|was|were"
            : "am|seem|feel|felt|think|thought|work|try|tried|need|needed|want|wanted|notice|noticed|sound|sounds|plan|planned|can|could|will|would|should|have|had|was|were"
        let blockedPatterns = [
            "\\bI\\s+(\(verbGroup))\\b",
            #"\bI'm\b"#,
            #"\bI['’]m\b"#,
            #"\bI['’]ll\b"#,
            #"\bI['’]ve\b"#,
            #"\bI['’]d\b"#,
            #"\bmy\s+(work|mind|sister|brother|mother|father|friend|friends|family|project|life|week|mood|energy|journal|entry|entries|well-being)\b"#,
            #"\bme\s+(feel|felt|think|notice|noticed|want|need)\b"#
        ]

        return blockedPatterns.contains { pattern in
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    private static func digestBody(for headerAliases: [String], at index: Int, in text: String, headers: [[String]]) -> String? {
        guard let headerRange = headerAliases
            .lazy
            .compactMap({ text.range(of: "\($0):", options: [.caseInsensitive, .diacriticInsensitive]) })
            .min(by: { $0.lowerBound < $1.lowerBound })
        else { return nil }
        let afterHeader = String(text[headerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        var bodyEnd = afterHeader.endIndex

        for nextHeaderAliases in headers.dropFirst(index + 1) {
            if let nextRange = nextHeaderAliases
                .lazy
                .compactMap({ afterHeader.range(of: "\($0):", options: [.caseInsensitive, .diacriticInsensitive]) })
                .min(by: { $0.lowerBound < $1.lowerBound }) {
                bodyEnd = nextRange.lowerBound
                break
            }
        }

        return String(afterHeader[..<bodyEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Shared with WeeklyDigestView / MonthlyReportView so prompt-side labels and
    // display-side parsing never drift apart into two copies.
    static let weeklyDigestSectionLabels: [[String: String]] = [
        [
            "en": "THIS WEEK'S THEME", "de": "THEMA DIESER WOCHE", "es": "TEMA DE ESTA SEMANA",
            "fr": "THEME DE LA SEMAINE", "it": "TEMA DELLA SETTIMANA", "ja": "今週のテーマ",
            "ko": "이번 주의 주제", "pt": "TEMA DA SEMANA", "ru": "ТЕМА ЭТОЙ НЕДЕЛИ",
            "zh": "本周主题",
        ],
        [
            "en": "YOUR ENERGY", "de": "DEINE ENERGIE", "es": "TU ENERGIA",
            "fr": "TON ENERGIE", "it": "LA TUA ENERGIA", "ja": "あなたのエネルギー",
            "ko": "당신의 에너지", "pt": "SUA ENERGIA", "ru": "ТВОЯ ЭНЕРГИЯ",
            "zh": "你的能量",
        ],
        [
            "en": "WHAT'S BUILDING", "de": "WAS SICH AUFBAUT", "es": "LO QUE ESTA CRECIENDO",
            "fr": "CE QUI SE CONSTRUIT", "it": "COSA STA CRESCENDO", "ja": "育っているもの",
            "ko": "쌓여 가는 것", "pt": "O QUE ESTA SE FORMANDO", "ru": "ЧТО НАРАСТАЕТ",
            "zh": "正在累积的东西",
        ],
        [
            "en": "WATCH OUT FOR", "de": "ACHTE AUF", "es": "CUIDADO CON",
            "fr": "A SURVEILLER", "it": "FAI ATTENZIONE A", "ja": "気をつけたいこと",
            "ko": "주의할 점", "pt": "FIQUE ATENTO A", "ru": "НА ЧТО ОБРАТИТЬ ВНИМАНИЕ",
            "zh": "需要留意",
        ],
        [
            "en": "MOOD BOOST", "de": "STIMMUNGSSCHUB", "es": "IMPULSO DE ANIMO",
            "fr": "COUP DE POUCE POUR L'HUMEUR", "it": "SPINTA PER L'UMORE", "ja": "気分を上げること",
            "ko": "기분 전환", "pt": "IMPULSO DE HUMOR", "ru": "ПОДДЕРЖКА НАСТРОЕНИЯ",
            "zh": "情绪助推",
        ],
        [
            "en": "NEXT WEEK", "de": "NAECHSTE WOCHE", "es": "LA PROXIMA SEMANA",
            "fr": "LA SEMAINE PROCHAINE", "it": "LA PROSSIMA SETTIMANA", "ja": "来週",
            "ko": "다음 주", "pt": "PROXIMA SEMANA", "ru": "СЛЕДУЮЩАЯ НЕДЕЛЯ",
            "zh": "下周",
        ],
    ]

    static let monthlyReportSectionLabels: [[String: String]] = [
        [
            "en": "YOUR MONTH IN ONE IMAGE", "de": "DEIN MONAT IN EINEM BILD", "es": "TU MES EN UNA IMAGEN",
            "fr": "TON MOIS EN UNE IMAGE", "it": "IL TUO MESE IN UN'IMMAGINE", "ja": "一枚のイメージで見る今月",
            "ko": "한 장면으로 본 이번 달", "pt": "SEU MES EM UMA IMAGEM", "ru": "ТВОЙ МЕСЯЦ В ОДНОМ ОБРАЗЕ",
            "zh": "用一个画面概括你的这个月",
        ],
        [
            "en": "THE TENSION AT THE CENTER", "de": "DIE SPANNUNG IM ZENTRUM", "es": "LA TENSION CENTRAL",
            "fr": "LA TENSION AU CENTRE", "it": "LA TENSIONE AL CENTRO", "ja": "中心にある葛藤",
            "ko": "중심에 있는 긴장", "pt": "A TENSAO CENTRAL", "ru": "ЦЕНТРАЛЬНОЕ НАПРЯЖЕНИЕ",
            "zh": "核心张力",
        ],
        [
            "en": "A MOMENT THAT SHIFTED SOMETHING", "de": "EIN MOMENT, DER ETWAS VERSCHOBEN HAT", "es": "UN MOMENTO QUE MOVIO ALGO",
            "fr": "UN MOMENT QUI A DEPLACE QUELQUE CHOSE", "it": "UN MOMENTO CHE HA SPOSTATO QUALCOSA", "ja": "何かが変わった瞬間",
            "ko": "무언가가 달라진 순간", "pt": "UM MOMENTO QUE MUDOU ALGO", "ru": "МОМЕНТ, КОТОРЫЙ ЧТО-ТО СДВИНУЛ",
            "zh": "让某些东西发生变化的时刻",
        ],
        [
            "en": "WHAT YOU'RE BECOMING", "de": "WER DU WIRST", "es": "EN QUIEN TE ESTAS CONVIRTIENDO",
            "fr": "CE QUE TU DEVIENS", "it": "CIO CHE STAI DIVENTANDO", "ja": "あなたがなりつつあるもの",
            "ko": "당신이 되어 가는 모습", "pt": "NO QUE VOCE ESTA SE TORNANDO", "ru": "КЕМ ТЫ СТАНОВИШЬСЯ",
            "zh": "你正在成为的样子",
        ],
        [
            "en": "WHAT WANTS TO BE RELEASED", "de": "WAS LOSGELASSEN WERDEN WILL", "es": "LO QUE QUIERE SER SOLTADO",
            "fr": "CE QUI VEUT ETRE RELACHE", "it": "COSA VUOLE ESSERE LASCIATO ANDARE", "ja": "手放したがっているもの",
            "ko": "놓아주고 싶은 것", "pt": "O QUE QUER SER LIBERADO", "ru": "ЧТО ПРОСИТСЯ ОТПУСТИТЬ",
            "zh": "想被放下的东西",
        ],
        [
            "en": "YOUR QUESTION FOR NEXT MONTH", "de": "DEINE FRAGE FUER DEN NAECHSTEN MONAT", "es": "TU PREGUNTA PARA EL PROXIMO MES",
            "fr": "TA QUESTION POUR LE MOIS PROCHAIN", "it": "LA TUA DOMANDA PER IL PROSSIMO MESE", "ja": "来月への問い",
            "ko": "다음 달을 위한 질문", "pt": "SUA PERGUNTA PARA O PROXIMO MES", "ru": "ТВОЙ ВОПРОС НА СЛЕДУЮЩИЙ МЕСЯЦ",
            "zh": "给下个月的你的问题",
        ],
    ]

    /// Body text of the FIRST labeled section of a digest / monthly-report string
    /// — "THIS WEEK'S THEME" for a weekly digest, "YOUR MONTH IN ONE IMAGE" for a
    /// monthly report — for the home-screen widget bridge (`WidgetBridge`). Only
    /// that one section crosses the app-group boundary; the full six-section
    /// insight doesn't fit a widget.
    ///
    /// `labels` is the same `weeklyDigestSectionLabels` / `monthlyReportSectionLabels`
    /// table `WeeklyDigestView.parseDigest` and `MonthlyReportCard.extractBody`
    /// use, so the widget and the on-screen card can't disagree about where a
    /// section starts. The header match (`"<alias>:"`) is the same too — and it's
    /// defeated by `**`-wrapped headers, so this strips the same markdown noise
    /// `parseDigest` does. Stored `Insight.content` is already `cleaned…Output()`
    /// (headers un-wrapped, colon-normalized) but a caller may pass raw text.
    ///
    /// Returns nil if the first section's header isn't present.
    /// One digest / monthly-report section body as every surface shows it (the cards in both
    /// themes, the widgets): no model dashes, first letter capitalized. Display-time so reports
    /// already stored (and synced from older versions) read the same as new ones.
    static func sectionBodyForDisplay(_ body: String) -> String {
        body.withoutModelDashes().capitalizingFirstLetter()
    }

    static func firstSectionBody(of content: String, labels: [[String: String]]) -> String? {
        guard let firstSection = labels.first else { return nil }
        let normalized = content
            .replacingOccurrences(of: "###", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")

        func headerRange(_ aliases: [String], in text: Substring) -> Range<String.Index>? {
            aliases
                .lazy
                .compactMap { text.range(of: "\($0):", options: [.caseInsensitive, .diacriticInsensitive]) }
                .min(by: { $0.lowerBound < $1.lowerBound })
        }

        guard let start = headerRange(Array(firstSection.values), in: Substring(normalized)) else { return nil }
        let afterHeader = normalized[start.upperBound...]

        var bodyEnd = afterHeader.endIndex
        for section in labels.dropFirst() {
            if let next = headerRange(Array(section.values), in: afterHeader) {
                bodyEnd = next.lowerBound
                break
            }
        }

        let body = afterHeader[..<bodyEnd]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n\n", with: "\n")
        return body.isEmpty ? nil : body
    }

    private static func buildMonthlyReportMessage(monthEntries: [Entry], allEntries: [Entry]) -> String {
        let totalWords = monthEntries.reduce(0) { $0 + $1.wordCount }
        let avgWords = monthEntries.isEmpty ? 0 : totalWords / monthEntries.count
        let voiceCount = monthEntries.filter { $0.source == .voice || $0.hasVoiceNotes }.count

        let moodCounts = Dictionary(grouping: monthEntries.compactMap(\.mood), by: { $0 })
            .mapValues(\.count)
            .sorted { $0.value > $1.value }
        let moodSummary = moodCounts.prefix(5).map { "\($0.key) \($0.value)x" }.joined(separator: ", ")

        let cal = Calendar.current
        let weekGroups = Dictionary(grouping: monthEntries) { entry -> Int in
            cal.component(.weekOfYear, from: entry.createdAt)
        }
        let weeklyBreakdown = weekGroups.sorted { $0.key < $1.key }
            .map { "Week \($0.key): \($0.value.count) \($0.value.count == 1 ? "entry" : "entries")" }
            .joined(separator: ", ")

        let moodArc = monthEntries
            .sorted { $0.createdAt < $1.createdAt }
            .compactMap(\.mood)
            .prefix(12)
            .joined(separator: " → ")

        let statsBlock = """
        MONTH STATS:
        Entries this month: \(monthEntries.count)
        Total words written: \(totalWords)
        Average words per entry: \(avgWords)
        Voice note entries: \(voiceCount)
        Mood arc (oldest → newest): \(moodArc.isEmpty ? "no moods recorded" : moodArc)
        Mood summary: \(moodSummary.isEmpty ? "not enough mood data" : moodSummary)
        Weekly breakdown: \(weeklyBreakdown.isEmpty ? "not available" : weeklyBreakdown)
        """

        let sortedMonth = monthEntries.sorted { $0.createdAt > $1.createdAt }
        let monthIDs = Set(monthEntries.map(\.id))
        let backgroundEntries = Array(allEntries
            .filter { !monthIDs.contains($0.id) }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(20))

        let recentBlock = formatEntries(sortedMonth, maxChars: 3_600)
        let backgroundBlock = buildMemoryBrief(from: backgroundEntries, maxChars: 600)

        let today = Date().formatted(date: .abbreviated, time: .omitted)
        let message = """
        Monthly deep report context

        Today: \(today)

        \(statsBlock)

        Older context (before this month):
        \(backgroundBlock)

        This month's entries (newest first):
        \(recentBlock)
        """
        return clipped(message, maxChars: monthlyReportPromptBudget)
    }

    // Bumped from private to internal as a test seam for GroundingSampleHarness — see
    // localGenerate's comment above.
    static func buildUserMessage(
        title: String,
        recentEntries: [Entry],
        backgroundEntries: [Entry],
        maxChars: Int,
        includeRecurringTerms: Bool = true
    ) -> String {
        let recentBlock = formatEntries(recentEntries, maxChars: Int(Double(maxChars) * 0.72))
        let backgroundBlock = buildMemoryBrief(from: backgroundEntries, maxChars: Int(Double(maxChars) * 0.28), includeRecurringTerms: includeRecurringTerms)
        #if DEBUG
        // Lengths and entry counts only — never the block contents.
        print("[nudge][prompt:\(title)] recentEntries=\(recentEntries.count) recentBlockChars=\(recentBlock.count) isRecentEmpty=\(recentBlock == "No entries available.") backgroundEntries=\(backgroundEntries.count) backgroundBlockChars=\(backgroundBlock.count)")
        #endif

        let today = Date().formatted(date: .abbreviated, time: .omitted)
        // Recent entries first, Long-term context second. Originally tried as a fix for a 1B
        // model sharing ZERO words with `recent` on real device logs (2026-09-20), on the
        // hypothesis that background-first gave its more "quotable" brief undue priority. That
        // hypothesis measured as a no-op: output length and shared-word counts were identical
        // before and after this reorder (the actual cause turned out to be the recurring-terms
        // keyword list in Long-term context — see `includeRecurringTerms`). Kept anyway because
        // it matches the system prompt's own stated priority ("ground the answer in Recent
        // entries") and cost nothing to keep — not because it's confirmed to change model
        // behavior.
        return """
        \(title)

        Today: \(today)

        Recent entries:
        \(recentBlock)

        Long-term context:
        \(backgroundBlock)
        """
    }

    private static func buildAskMessage(entries: [Entry], backgroundEntries: [Entry], question: String) -> String {
        let backgroundBlock = buildMemoryBrief(from: backgroundEntries, maxChars: 1_300)
        let entryBlock = formatEntries(entries, maxChars: 3_800)
        let head = """
        Long-term context:
        \(backgroundBlock)

        Most relevant entries:
        \(entryBlock)

        """
        let tail = """

        Question: \(cappedAskQuestion(question))
        Look carefully at all the entries above for related themes, emotions, or events before answering.
        """
        // Clip the entries, never the question, which sits last.
        return clipped(head, maxChars: max(0, askPromptBudget - tail.count)) + "\n" + tail
    }

    private static func formatEntries(_ entries: [Entry], maxChars: Int) -> String {
        guard !entries.isEmpty else { return "No entries available." }
        var remaining = maxChars
        var blocks: [String] = []

        for (index, entry) in entries.enumerated() {
            let date = entry.createdAt.formatted(date: .abbreviated, time: .omitted)
            let mood = entry.mood.map { "Mood: \($0)" } ?? "Mood: not specified"
            let source = entry.source == .voice ? "Source: voice note" : "Source: written entry"
            let context = entry.insightContext.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !context.isEmpty else { continue }

            let header = "Entry \(index + 1) - \(date)\n\(mood). \(source)."
            let budget = max(280, min(1100, remaining - header.count - 24))
            guard budget > 0 else { break }
            let body = clipped(context, maxChars: budget)
            let block = "\(header)\n\(body)"
            blocks.append(block)
            remaining -= block.count
            if remaining <= 300 { break }
        }

        return blocks.joined(separator: "\n---\n")
    }

    // internal, not private — same pattern as `selectRepresentativeExcerpts` and `validate`,
    // bumped for MemoryBriefBudgetTests to exercise the real truncation path directly.
    static func buildMemoryBrief(from entries: [Entry], maxChars: Int, includeRecurringTerms: Bool = true) -> String {
        guard !entries.isEmpty else { return "No older context available yet." }

        let total = entries.count
        let dated = entries.map(\.createdAt).sorted()
        let dateRange: String
        if let first = dated.first, let last = dated.last {
            dateRange = "\(first.formatted(date: .abbreviated, time: .omitted)) to \(last.formatted(date: .abbreviated, time: .omitted))"
        } else {
            dateRange = "unknown date range"
        }

        let moodCounts = Dictionary(grouping: entries.compactMap(\.mood), by: { $0 })
            .mapValues(\.count)
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { "\($0.key) \($0.value)x" }
            .joined(separator: ", ")

        let recurringTerms = recurringKeywords(from: entries)
        let voiceCount = entries.filter { $0.source == .voice || $0.hasVoiceNotes }.count
        // A5 (see .claude/2.1.0-design-plan.md): was `entries.prefix(5)` — pure recency, so a
        // short "quick check-in" from yesterday always displaced a substantive entry from
        // three weeks ago, even one worth spotting as a recurring pattern. Aggregate stats
        // above (moodCounts/recurringTerms/dateRange) still read the full `entries` window
        // upstream callers already bounded by recency (20/14 entries) — only which 5 of those
        // get quoted as excerpts changes here.
        // 5 excerpts at 220 chars each plus the stats header above (~280 chars)
        // regularly exceeded this function's ~1,288-char budget in the daily
        // nudge, so the final `clipped(brief, maxChars:)` below was silently
        // hard-truncating the last excerpt mid-sentence. 4 fits with margin.
        let excerpts = selectRepresentativeExcerpts(from: entries, limit: memoryBriefExcerptLimit)
            .map { entry in
                let date = entry.createdAt.formatted(date: .abbreviated, time: .omitted)
                return "- \(date): \(clipped(entry.insightContext, maxChars: 220))"
            }
            .joined(separator: "\n")

        // The recurring-terms line is a bare comma-separated word list — real device logging
        // (2026-09-20) showed a 1B model on the daily nudge path lifting 2-3 words straight from
        // it verbatim (matching background, never recent) instead of engaging with the prose in
        // Recent entries: a labeled list next to "open by naming something concrete" reads as a
        // ready-made answer, easier than parsing paragraphs. `includeRecurringTerms: false` (used
        // by generateNudge only, where the prompt explicitly requires grounding in Recent entries
        // specifically) drops the line entirely rather than trying to word-guard a shortcut that
        // survived a prompt reorder already. Weekly digest / monthly report / Ask keep it — they
        // don't have this reported failure, and reformatting them blind risks the same kind of
        // unverified regression `minimumSharedWords`' tuning history already caused twice.
        let recurringLine = includeRecurringTerms
            ? "\nRecurring words/themes: \(recurringTerms.isEmpty ? "not enough repeated terms" : recurringTerms.joined(separator: ", "))."
            : ""
        let brief = """
        Older entries reviewed: \(total) (\(dateRange)).
        Common moods: \(moodCounts.isEmpty ? "not enough mood labels" : moodCounts).\(recurringLine)
        Voice-note entries: \(voiceCount).
        Representative older excerpts:
        \(excerpts)
        """

        return clipped(brief, maxChars: maxChars)
    }

    /// How much an entry is worth surfacing as a long-term-context excerpt, independent of
    /// recency. The negative-mood bonus is gated to short entries (< shortEntryWordThreshold)
    /// — it exists to rescue a brief-but-meaningful check-in ("Rough day. Overwhelmed.") that
    /// word count alone would never surface, not to advantage negative mood in general. A flat
    /// bonus with no such gate was tried first and failed a realistic-mix check (advisor
    /// review, 2026-09-04): mood is auto-detected on nearly every entry and roughly half of
    /// MirrorTheme.moodOptions are negative, so in a typical window where most entries happen
    /// to be negative-mood at ordinary journal length, the bonus stacked on top of word count
    /// and crowded out a long, calm, reflective entry entirely — see
    /// ContextSelectionTests.realisticMixedPool_doesNotCrowdOutLongCalmEntry. Gating the bonus
    /// to entries already too short to compete on word count avoids that: once an entry is
    /// substantive by length, mood doesn't need to help it (or hurt everything else).
    private static let shortEntryWordThreshold = 100
    private static let shortNegativeEntryBonus = 150

    private static func substantivenessScore(_ entry: Entry) -> Int {
        var score = entry.wordCount
        if entry.wordCount < shortEntryWordThreshold,
           let mood = entry.mood, MirrorTheme.negativeMoods.contains(mood) {
            score += shortNegativeEntryBonus
        }
        return score
    }

    // Internal (not private) so InsightValidationTests can exercise it — same testable seam
    // as InsightService.validate above.
    //
    // Picks the `limit` most substantive entries from `entries` (by substantivenessScore, tied
    // scores broken toward more recent) rather than the first `limit` in whatever order they
    // arrive. Callers already bound `entries` to a recency window upstream (buildMemoryBrief's
    // callers cap `background` at 20/14 entries) — this only re-ranks which of those get
    // quoted as excerpts, then re-sorts the selection back to recency order for display so
    // excerpts still read newest-first. Falls back to plain recency ordering when there's
    // nothing to trim (ranking would be a no-op).
    static func selectRepresentativeExcerpts(from entries: [Entry], limit: Int) -> [Entry] {
        guard entries.count > limit else {
            return entries.sorted { $0.createdAt > $1.createdAt }
        }
        return entries
            .sorted { a, b in
                let scoreA = substantivenessScore(a)
                let scoreB = substantivenessScore(b)
                if scoreA != scoreB { return scoreA > scoreB }
                return a.createdAt > b.createdAt
            }
            .prefix(limit)
            .sorted { $0.createdAt > $1.createdAt }
    }

    private static func recurringKeywords(from entries: [Entry]) -> [String] {
        let stopWords: Set<String> = [
            "about", "after", "again", "also", "because", "been", "being", "could", "didnt", "does", "dont",
            "feel", "feeling", "felt", "from", "have", "just", "like", "more", "really", "still", "that",
            "their", "there", "thing", "think", "this", "today", "very", "want", "were", "what", "when",
            "with", "work", "would", "your", "journal", "entry", "voice", "note"
        ]
        let words = entries
            .flatMap { $0.insightContext.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted) }
            .filter { $0.count > 3 && !stopWords.contains($0) && Int($0) == nil }

        return Dictionary(grouping: words, by: { $0 })
            .mapValues(\.count)
            .filter { $0.value >= 2 }
            .sorted {
                if $0.value == $1.value { return $0.key < $1.key }
                return $0.value > $1.value
            }
            .prefix(10)
            .map(\.key)
    }

    private static func clipped(_ text: String, maxChars: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxChars else { return trimmed }
        let index = trimmed.index(trimmed.startIndex, offsetBy: maxChars)
        return String(trimmed[..<index]).trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    private static func normalizeEmotion(_ response: String) -> String {
        recognizedEmotion(response) ?? "Content"
    }

    private static func recognizedEmotion(_ response: String) -> String? {
        let cleaned = response
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .first { !$0.isEmpty } ?? response
        return MirrorTheme.moodOptions.first { $0.caseInsensitiveCompare(cleaned) == .orderedSame }
    }

    enum GroundingVerdict {
        case grounded
        case fabricated
    }

    // Same shape as recognizedEmotion: takes the first alphanumeric token, matches
    // case-insensitively. Anything else (empty, neither word, both words, extra prose the model
    // ignored the "one word only" instruction for) returns nil, which verifyGroundingSemantic
    // treats as fabricated — see its comment on failing closed.
    static func recognizedGroundingVerdict(_ response: String) -> GroundingVerdict? {
        let cleaned = response
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .first { !$0.isEmpty } ?? response
        if cleaned.caseInsensitiveCompare("GROUNDED") == .orderedSame { return .grounded }
        if cleaned.caseInsensitiveCompare("FABRICATED") == .orderedSame { return .fabricated }
        return nil
    }

}

// Not private (see InsightService.validate above for why): InsightValidationTests exercises
// the full repair-then-validate pipeline these production call sites use, not validate() in
// isolation, so cleanedInsightOutput/cleanedDigestOutput/cleanedMonthlyReportOutput need the
// same testable-internal seam. softenDigestFragments stays private — it's an internal helper
// of cleanedDigestOutput, not a pipeline stage tests need to call directly.
extension String {
    /// A 1B model sometimes prefixes the reflection with an announce line that
    /// ends in a colon — "Okay, here's a reflection for you:", "Here's your
    /// reflection, friend:". Drop it so the insight opens on the actual
    /// observation. Conservative: only fires when a short leading segment ends
    /// with the first colon (no sentence break before it), carries an announce-y
    /// marker, and real prose follows.
    func strippingLeadingMetaPreamble() -> String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return trimmed }
        if let stop = trimmed.firstIndex(where: { ".!?\n".contains($0) }), stop < colon {
            return trimmed
        }
        let head = String(trimmed[..<colon]).lowercased()
        let tail = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        let headWords = head.split(whereSeparator: { " \n".contains($0) })
        guard tail.count >= 40, headWords.count <= 15 else { return trimmed }

        let firstWord = headWords.first
            .map(String.init)?
            .trimmingCharacters(in: CharacterSet(charactersIn: ",.!?-–—")) ?? ""
        let opensWithAck = ["okay", "ok", "alright", "sure", "right", "so"].contains(firstWord)

        let announceMarkers = [
            #"\bhere'?s\b"#, #"\bhere is\b"#, #"\bhere you go\b"#,
            #"\breflection\b"#, #"\bbased on (your|the)\b"#,
            #"\bas (requested|you asked|you requested)\b"#,
        ]
        let announces = announceMarkers.contains {
            head.range(of: $0, options: [.regularExpression]) != nil
        }
        guard opensWithAck || announces else { return trimmed }
        return tail
    }

    /// The model picking up "voice of a close friend" and addressing the writer
    /// as "friend" — a vocative, not a reference to anyone in their entries
    /// (those are never called just "friend"). Runs before the " my " → " your "
    /// rewrite below so "my friend" is caught in its original form too.
    func strippingFriendVocative() -> String {
        replacingOccurrences(of: #"(?i)\s*,\s*(my|your)\s+friend\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)^\s*(my|your)\s+friend\s*,\s*"#, with: "", options: .regularExpression)
    }

    func cleanedInsightOutput() -> String {
        strippingLeadingMetaPreamble()
            .strippingFriendVocative()
            .replacingOccurrences(of: "###", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: #"\bI seem\b"#, with: "You seem", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "I feel", with: "You seem", options: .caseInsensitive)
            .replacingOccurrences(of: #"\bI felt\b"#, with: "you felt", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI work\b"#, with: "you work", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI try\b"#, with: "you try", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI tried\b"#, with: "you tried", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI need\b"#, with: "you need", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI needed\b"#, with: "you needed", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI want\b"#, with: "you want", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI wanted\b"#, with: "you wanted", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI plan\b"#, with: "you plan", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI planned\b"#, with: "you planned", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI can\b"#, with: "you can", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI could\b"#, with: "you could", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI will\b"#, with: "you will", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI would\b"#, with: "you would", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI should\b"#, with: "you should", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "I’ve been", with: "you’ve been", options: .caseInsensitive)
            .replacingOccurrences(of: "I'm trying", with: "you're trying", options: .caseInsensitive)
            .replacingOccurrences(of: "I am trying", with: "you're trying", options: .caseInsensitive)
            // Placed after "I am trying" above so that specific phrase still matches first —
            // these generic am/was/were rules only catch what's left. Closes a gap
            // InsightValidationTests found: containsJournalWriterFirstPerson's blocked-verb
            // list already includes am/was/were, but nothing here repaired them, so an "I was
            // overwhelmed..." leak reached the user unrepaired. dailyNudge/ask now also reject
            // it as a backstop (see FirstPersonPolicy in validateCompleteProse below) — but
            // repairing it here is strictly better than rejecting it: the output stays usable
            // instead of forcing a retry.
            .replacingOccurrences(of: #"\bI am\b"#, with: "you are", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI was\b"#, with: "you were", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bI were\b"#, with: "you were", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "I’ll", with: "you could", options: .caseInsensitive)
            .replacingOccurrences(of: "I'll", with: "you could", options: .caseInsensitive)
            .replacingOccurrences(of: "I'm", with: "you're", options: .caseInsensitive)
            .replacingOccurrences(of: "I’ve", with: "you've", options: .caseInsensitive)
            .replacingOccurrences(of: "I've", with: "you've", options: .caseInsensitive)
            .replacingOccurrences(of: " I'd ", with: " you could ", options: .caseInsensitive)
            .replacingOccurrences(of: " my ", with: " your ", options: .caseInsensitive)
            .replacingOccurrences(of: " My ", with: " Your ", options: .caseInsensitive)
            .replacingOccurrences(of: " me ", with: " you ", options: .caseInsensitive)
            .replacingOccurrences(of: "the person", with: "you", options: .caseInsensitive)
            .replacingOccurrences(of: "the user", with: "you", options: .caseInsensitive)
            .replacingOccurrences(of: "their words", with: "your words", options: .caseInsensitive)
            .replacingOccurrences(of: "their week", with: "your week", options: .caseInsensitive)
            .replacingOccurrences(of: "their life", with: "your life", options: .caseInsensitive)
            .replacingOccurrences(of: "they are", with: "you are", options: .caseInsensitive)
            .replacingOccurrences(of: "they're", with: "you're", options: .caseInsensitive)
            .replacingOccurrences(of: "they feel", with: "you feel", options: .caseInsensitive)
            .replacingOccurrences(of: "they felt", with: "you felt", options: .caseInsensitive)
            .replacingOccurrences(of: "they wrote", with: "you wrote", options: .caseInsensitive)
            .replacingOccurrences(of: #"\btheir\b"#, with: "your", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bthey\b"#, with: "you", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "the source mentions", with: "you wrote", options: .caseInsensitive)
            .replacingOccurrences(of: "this suggests that you are", with: "it sounds like you're", options: .caseInsensitive)
            .replacingOccurrences(of: "this suggests you are", with: "it sounds like you're", options: .caseInsensitive)
            .replacingOccurrences(of: "this suggests", with: "it sounds like", options: .caseInsensitive)
            .replacingOccurrences(of: "emotional weariness", with: "tiredness", options: .caseInsensitive)
            .replacingOccurrences(of: "mental health", with: "well-being", options: .caseInsensitive)
            // "significant"/"patterns indicate" are banned explicitly in DAILY_NUDGE_LEGACY_SYSTEM
            // and WEEKLY_DIGEST_SYSTEM but were unguarded here — another gap
            // InsightValidationTests found (no repair, no validator check, either prompt).
            // "significant" alone is NOT rewritten unconditionally — unlike the other phrases
            // here, it's an ordinary word with everyday non-clinical use, and every prompt also
            // instructs the model to quote the writer's own words; a global replace would
            // silently corrupt a genuine quote like "this felt significant to me". Scoped to
            // the two clinical collocations the prompts' own example phrasing implies instead.
            .replacingOccurrences(of: "patterns indicate", with: "it looks like", options: .caseInsensitive)
            .replacingOccurrences(of: #"\bsomething significant\b"#, with: "something real", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\bsignificant pattern"#, with: "real pattern", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cleanedMonthlyReportOutput() -> String {
        var result = cleanedInsightOutput()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
        let headers = InsightService.monthlyReportSectionLabels.flatMap { Array($0.values) }

        for header in headers {
            result = result.replacingOccurrences(of: "\(header)\n", with: "\(header):\n")
            result = result.replacingOccurrences(of: "\(header) -", with: "\(header):")
            result = result.replacingOccurrences(of: "\(header) —", with: "\(header):")
            result = result.replacingOccurrences(of: "\(header) –", with: "\(header):")
        }
        result = result.withoutModelDashes()

        result = result
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && trimmed != "---"
            }
            .joined(separator: "\n")

        return result
    }

    func cleanedDigestOutput() -> String {
        var result = cleanedInsightOutput()
            .replacingOccurrences(of: "\u{2019}", with: "'")  // curly → straight apostrophe
            .replacingOccurrences(of: "\u{2018}", with: "'")
        let headers = InsightService.weeklyDigestSectionLabels.flatMap { Array($0.values) }

        for header in headers {
            result = result.replacingOccurrences(of: "\(header)\n", with: "\(header):\n")
            result = result.replacingOccurrences(of: "\(header) -", with: "\(header):")
            result = result.replacingOccurrences(of: "\(header) —", with: "\(header):")
            result = result.replacingOccurrences(of: "\(header) –", with: "\(header):")
        }
        result = result.withoutModelDashes()

        result = result
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && trimmed != "---"
            }
            .joined(separator: "\n")

        return softenDigestFragments(result)
    }

    /// Foundation Models writes the free-prose digest as "thing — why it matters" in nearly every
    /// section: 20/20 rig digests had a dash, ~3.5 each (2026-10-11, scratch rig, synthetic weeks).
    /// The prompt can't fix it: a no-dash rule left 5-8 of 20 with dashes, often unspaced
    /// ("worry—it's"), and editing WEEKLY_DIGEST_SYSTEM would mislabel older digests in "How this
    /// was generated". So the dash becomes a comma here, at save and again at display time
    /// (`InsightService.sectionBodyForDisplay`) for digests and monthly reports already stored
    /// (MONTHLY_REPORT_SYSTEM is written the same way). Never inside a quote: the user's own words
    /// keep their dashes. A hyphen counts only when spaced (" - "), so "tug-of-war" stays. CJK and
    /// Cyrillic text is left alone: a dash there is grammar ("Москва — столица"), not a comma, and
    /// the ASCII ", " would look wrong in CJK.
    func withoutModelDashes() -> String {
        guard contains(where: { "—–".contains($0) }) || contains("--") || contains(" - ") else { return self }
        guard !unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }) else { return self }

        let closers: [Character: Character] = ["\"": "\"", "“": "”", "„": "“", "«": "»"]
        var out = ""
        var plain = ""
        var closer: Character?
        // Anchors only at the real start and end of the text, not at a quote's edge, so the comma
        // in `You wrote, "…"` and the one after a quote both survive.
        func flushPlain(atEnd: Bool = false) {
            var s = plain
                .replacingOccurrences(of: #"[ \t]*(?:[—–]|--)[ \t]*|[ \t]+-[ \t]+"#, with: ", ", options: .regularExpression)
                .replacingOccurrences(of: #"([,;:]) *, "#, with: "$1 ", options: .regularExpression)
                .replacingOccurrences(of: #"\n, "#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #", *([.!?…]|\n)"#, with: "$1", options: .regularExpression)
            if out.isEmpty { s = s.replacingOccurrences(of: #"^, "#, with: "", options: .regularExpression) }
            if atEnd { s = s.replacingOccurrences(of: #", *$"#, with: "", options: .regularExpression) }
            out += s
            plain = ""
        }
        for ch in self {
            if let open = closer {
                out.append(ch)
                if ch == open { closer = nil }
            } else if let match = closers[ch] {
                flushPlain()
                out.append(ch)
                closer = match
            } else {
                plain.append(ch)
            }
        }
        flushPlain(atEnd: true)
        return out
    }

    /// A section that opens lowercase ("you felt most alive…"): Foundation Models often carries on
    /// from the header as if mid-sentence, and the Gemma digest's theme grammar allows only
    /// lowercase. Capitalizes the first letter, unless the word reads like a name with its own
    /// casing ("iPhone"). Display only (`InsightService.sectionBodyForDisplay`).
    func capitalizingFirstLetter() -> String {
        guard let first = first, first.isLowercase else { return self }
        let rest = dropFirst()
        if let second = rest.first, second.isUppercase { return self }
        return first.uppercased() + rest
    }

    private func softenDigestFragments(_ text: String) -> String {
        let replacements: [(String, String)] = [
            ("YOUR ENERGY:\nDrained, from your words", "YOUR ENERGY:\nYou sound drained this week, especially in the places where your words keep circling back to pressure and recovery."),
            ("YOUR ENERGY: Drained, from your words", "YOUR ENERGY: You sound drained this week, especially in the places where your words keep circling back to pressure and recovery."),
            ("YOUR ENERGY:\nDrained", "YOUR ENERGY:\nYou sound drained this week, and it makes sense given how much you have been carrying."),
            ("YOUR ENERGY: Drained", "YOUR ENERGY: You sound drained this week, and it makes sense given how much you have been carrying."),
            ("WHAT'S BUILDING:\nPositive Patterns and Awareness", "WHAT'S BUILDING:\nYou are starting to notice what actually helps you steady yourself, even if it is still hard to make room for it."),
            ("WHAT'S BUILDING: Positive Patterns and Awareness", "WHAT'S BUILDING: You are starting to notice what actually helps you steady yourself, even if it is still hard to make room for it.")
        ]

        return replacements.reduce(text) { partial, replacement in
            partial.replacingOccurrences(of: replacement.0, with: replacement.1, options: .caseInsensitive)
        }
    }
}

extension Entry {
    var insightContext: String {
        var parts: [String] = []
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !plain.isEmpty {
            parts.append(plain)
        }

        for (index, voiceNote) in voiceNotes.enumerated() {
            let transcript = voiceNote.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let translation = voiceNote.englishTranslation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !transcript.isEmpty || !translation.isEmpty else { continue }

            // Skip transcript block when the entry text IS the transcript (pure voice entry)
            // to avoid sending the same content twice to the LLM.
            let transcriptIsAlreadyEntryText = !transcript.isEmpty && transcript == plain
            if transcriptIsAlreadyEntryText && translation.isEmpty { continue }

            var block = "Voice note \(index + 1):"
            if let languageName = voiceNote.languageName, !languageName.isEmpty {
                block += "\nLanguage: \(languageName)"
            }
            if !transcript.isEmpty {
                block += "\nTranscript: \(transcript)"
            }
            if !translation.isEmpty, translation != transcript {
                block += "\nEnglish translation: \(translation)"
            }
            parts.append(block)
        }

        return parts.joined(separator: "\n\n")
    }
}

// MARK: - Grounded daily nudge (Gemma)
//
// On Gemma the factual part of a daily reflection is a verbatim quote, enforced by a GBNF grammar
// whose only allowed quotes are sentences cut from the user's own entry — so it can't swap people,
// turn a plan into an event, or invent a scene; those were the measured failure modes of every
// free-paraphrase prompt (tools/llmrig/README.md). After the quote the grammar allows only
// "That sounds …"/"You seem …" plus an optional "Maybe …"/"Try …", in lowercase letters: no
// capitals means no names, so nobody can be credited with anything outside the quote.

extension InsightService {
    static let groundedNudgePrefix = "You wrote, \""
    /// The fixed openers an English grounded nudge can start with. The app picks one (Gemma never
    /// writes it), rotating so reflections don't all open the same way. Only openers that held
    /// 130/130 valid, fact-clean reflections on the rig are listed (tools/llmrig/README.md, "Reflection
    /// opener rotation"); "In your words", "Something you wrote", "You said" and "You put it this way"
    /// did not. Every place that
    /// recognises a grounded nudge checks all of them, and the first (the original) must stay
    /// listed: reflections saved by 3.0.5 and 3.0.6 start with it.
    static let groundedNudgeOpeners = [groundedNudgePrefix, "Earlier you wrote, \""]

    /// The opener a grounded nudge starts with, if any.
    static func groundedNudgeOpener(of text: String) -> String? {
        groundedNudgeOpeners.first { text.hasPrefix($0) }
    }

    /// The next opener in the rotation after the newest recent nudge's (the first opener when
    /// that nudge isn't a grounded one or there is none).
    static func nextGroundedNudgeOpener(after recentNudges: [String]) -> String {
        let last = recentNudges.first.flatMap(groundedNudgeOpener(of:))
        let index = last.flatMap { groundedNudgeOpeners.firstIndex(of: $0) } ?? -1
        return groundedNudgeOpeners[(index + 1) % groundedNudgeOpeners.count]
    }
    static let groundedNudgeMaxQuoteChars = 200
    static let groundedNudgeMinQuoteWords = 4
    // Bounds the grammar's size. Entries rarely have more quotable sentences than this; a long
    // one just offers its first 24.
    static let groundedNudgeMaxQuoteOptions = 24
    private static let groundedNudgeWindowWords = 25

    /// The Gemma plan for a daily nudge, with the quote options its validator needs.
    /// English only: the grammar's fixed phrases and lowercase-only character class are English.
    /// Other languages get `.samePrompt`, which `generateNudge` never sends: they take the localized
    /// grounded path or the honest card (A9, 3.1.2).
    static func groundedNudgePlan(recent: [Entry], background: [Entry], recentNudges: [String]) -> (plan: LocalLLMService.GemmaPlan, quoteOptions: [String]) {
        let target = responseLanguageTarget(from: recent + background) ?? responseLanguageTargetFromCurrentLocale()
        guard (target?.code ?? "en") == "en" else { return (.samePrompt, []) }
        let source = groundedNudgeSourceEntries(recent)
        let options = groundedNudgeQuoteOptions(from: source, excludingQuotesIn: recentNudges)
        guard !options.isEmpty else { return (.unsuitable, []) }
        let opener = nextGroundedNudgeOpener(after: recentNudges)
        return (.grammarConstrained(userMessage: groundedNudgeUserMessage(source, opener: opener), grammar: groundedNudgeGrammar(quotes: options, opener: opener)), options)
    }

    /// The most recent entry plus any others written the same journal day (before 4 AM counts
    /// as the night before). Only these are quoted: with earlier entries in view, Gemma blended
    /// yesterday into today ("working from home" pulled from the previous entry).
    static func groundedNudgeSourceEntries(_ recent: [Entry]) -> [Entry] {
        guard let newest = recent.first else { return [] }
        let day = DateHelpers.journalDay(of: newest.createdAt)
        return recent.filter { DateHelpers.journalDay(of: $0.createdAt) == day }
    }

    static func groundedNudgeUserMessage(_ source: [Entry], opener: String = groundedNudgePrefix) -> String {
        let isToday = source.first.map { DateHelpers.journalDay(of: $0.createdAt) == DateHelpers.journalDay(of: Date()) } ?? true
        let heading: String
        switch (isToday, source.count) {
        case (true, 1): heading = "Today's journal entry:"
        case (true, _): heading = "Today's journal entries:"
        case (false, 1): heading = "Most recent journal entry:"
        case (false, _): heading = "Most recent journal entries:"
        }
        return "\(heading)\n\(formatEntries(source, maxChars: 3_000))\n\n\(groundedNudgeInstructions(opener: opener))"
    }

    /// Verbatim sentences (or clause/word-window chunks of over-long ones) from the entries,
    /// deduped, minus any quoted by a recent nudge so routine entries ("Usual gym…") don't
    /// produce the same reflection two days running — unless that would leave nothing.
    static func groundedNudgeQuoteOptions(from entries: [Entry], excludingQuotesIn recentNudges: [String] = []) -> [String] {
        var seen = Set<String>()
        var options: [String] = []
        for entry in entries {
            for quote in groundedQuoteCandidates(of: entry) where seen.insert(quote).inserted {
                options.append(quote)
            }
        }
        let fresh = options.filter { option in
            !recentNudges.contains { nudge in groundedNudgeOpeners.contains { nudge.hasPrefix($0 + option + "\"") } }
        }
        return Array((fresh.isEmpty ? options : fresh).prefix(groundedNudgeMaxQuoteOptions))
    }

    /// Quotable sentences from an entry's text plus any voice transcript that isn't the text itself.
    static func groundedQuoteCandidates(of entry: Entry) -> [String] {
        var texts = [entry.text]
        for note in entry.voiceNotes {
            if let transcript = note.transcript, !transcript.isEmpty, transcript != entry.text {
                texts.append(transcript)
            }
        }
        return texts.flatMap(groundedNudgeQuoteCandidates(in:))
    }

    static func groundedNudgeQuoteCandidates(in text: String) -> [String] {
        var result: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let collapsed = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let line = collapsed.replacing(/^(?:[-*•◦▪·☐☑✓✔]|\d{1,3}[.)]|\[[ xX]\])\s+/, with: "")
            guard !line.isEmpty else { continue }
            for sentence in splitAfter(line, boundaries: ".!?…", immediate: "。！？") {
                for chunk in fittedToQuoteLength(sentence) {
                    let trimmed = chunk.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:—–-，、；："))
                    // Chinese/Japanese don't put spaces between words, so "4 words" is measured
                    // as 8 characters there instead.
                    let longEnough = containsCJK(trimmed)
                        ? trimmed.count >= groundedMinCJKQuoteChars
                        : trimmed.split(separator: " ").count >= groundedNudgeMinQuoteWords
                    if longEnough && trimmed.count <= groundedNudgeMaxQuoteChars {
                        result.append(trimmed)
                    }
                }
            }
        }
        return result
    }

    static let groundedMinCJKQuoteChars = 8
    private static let groundedCJKWindowChars = 60

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF, 0x1100...0x11FF: return true
            default: return false
            }
        }
    }

    /// Splits after any `boundaries` character that's followed by a space, and right after any
    /// `immediate` character (CJK punctuation, which takes no space), keeping every character —
    /// concatenating the pieces reproduces `text` exactly, so any run of pieces is verbatim.
    /// A title such as "Dr." or "e.g." is not a boundary (`FMDailyGuard.endsInTitle`, as the Foundation
    /// Models guards split): "Saw Dr. Okafor today." stays one sentence.
    private static func splitAfter(_ text: String, boundaries: String, immediate: String = "") -> [String] {
        var pieces: [String] = []
        var current = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            current.append(c)
            if immediate.contains(c)
                || (c == " " && i > 0 && boundaries.contains(chars[i - 1]) && !FMDailyGuard.endsInTitle(current)) {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// A sentence within the quote limit as-is; a longer one cut into consecutive clause runs;
    /// a clause still too long (unpunctuated voice transcripts) cut into word windows.
    private static func fittedToQuoteLength(_ sentence: String) -> [String] {
        guard sentence.count > groundedNudgeMaxQuoteChars else { return [sentence] }
        var chunks: [String] = []
        var current = ""
        for clause in splitAfter(sentence, boundaries: ",;:—–", immediate: "，、；：") {
            if clause.count > groundedNudgeMaxQuoteChars {
                if !current.isEmpty { chunks.append(current); current = "" }
                if !clause.contains(" ") {
                    // Unspaced CJK run: fixed character windows instead of word windows.
                    let chars = Array(clause)
                    stride(from: 0, to: chars.count, by: groundedCJKWindowChars).forEach { start in
                        chunks.append(String(chars[start..<min(start + groundedCJKWindowChars, chars.count)]))
                    }
                    continue
                }
                let words = clause.split(separator: " ")
                stride(from: 0, to: words.count, by: groundedNudgeWindowWords).forEach { start in
                    chunks.append(words[start..<min(start + groundedNudgeWindowWords, words.count)].joined(separator: " "))
                }
            } else if current.count + clause.count > groundedNudgeMaxQuoteChars {
                chunks.append(current)
                current = clause
            } else {
                current += clause
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// The Gemma instructions with the form's opener set to `opener` (the constant shows the original).
    static func groundedNudgeInstructions(opener: String = groundedNudgePrefix) -> String {
        DAILY_NUDGE_GEMMA_INSTRUCTIONS.replacingOccurrences(of: groundedNudgePrefix, with: opener)
    }

    static func groundedNudgeGrammar(quotes: [String], opener: String = groundedNudgePrefix) -> String {
        let alternatives = quotes.map(gbnfLiteral).joined(separator: " | ")
        // The opener ends in the opening quote mark, which the grammar literal escapes.
        let literal = String(opener.dropLast()) + "\\\""
        return """
        root ::= "\(literal)" quote "\\" " feel
        quote ::= \(alternatives)
        feel ::= ("That sounds " | "You seem ") words "."
        words ::= [a-z0-9 ,;:'’()-]{6,150}
        """
    }

    /// The fixed suggestion the app adds after an English grounded nudge on a difficult day
    /// (Gemma only writes the feeling sentence, see DAILY_NUDGE_GEMMA_INSTRUCTIONS). Two per mood,
    /// alternating by day like the localized `feel` lines; nothing on good or neutral days.
    static let groundedNudgeTips: [GroundedMoodBucket: [String]] = [
        .tired: ["Maybe keep the rest of today light and get to bed a little earlier.",
                 "Maybe leave whatever can wait until tomorrow."],
        .stressed: ["Maybe pick one thing to finish and let the rest wait until tomorrow.",
                    "Maybe write down what's pressing, so it doesn't all sit in your head tonight."],
        .sad: ["Maybe tell someone you trust how today felt, even in a short message.",
               "Maybe keep tonight simple and don't ask much of yourself."],
    ]

    /// The mood of the source entry whose sentence a grounded nudge quotes; the newest entry's
    /// when the quote can't be matched.
    static func moodOfQuotedEntry(_ nudge: String, source: [Entry]) -> String? {
        let quoted = source.first { entry in
            groundedQuoteCandidates(of: entry).contains { quote in groundedNudgeOpeners.contains { nudge.hasPrefix($0 + quote + "\" ") } }
        }
        return (quoted ?? source.first)?.mood
    }

    /// The mood of the source entry one of whose quotable sentences is `quote`; the newest
    /// entry's when none matches. For the localized nudge, whose model output is the bare quote.
    /// The entry a saved grounded reflection quotes. A Gemma quote is exactly one of the entry's
    /// quotable sentences; a Foundation Models quote may be several sentences or a cut start of
    /// one, so it is found as text inside the entry instead.
    static func entryQuoting(_ quote: String, in entries: [Entry]) -> Entry? {
        entries.first { groundedQuoteCandidates(of: $0).contains(quote) }
            ?? entries.first { entry in
                ([entry.text] + entry.voiceNotes.compactMap(\.transcript)).contains { $0.contains(quote) }
            }
    }

    static func moodOfEntry(quoting quote: String, source: [Entry]) -> String? {
        (source.first { groundedQuoteCandidates(of: $0).contains(quote) } ?? source.first)?.mood
    }

    static func groundedNudgeTip(forMood mood: String?, on date: Date = Date()) -> String? {
        guard let tips = groundedNudgeTips[GroundedMoodBucket(mood: mood)], !tips.isEmpty else { return nil }
        let variant = (Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0) % tips.count
        return tips[variant]
    }

    private static func gbnfLiteral(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// True for any insight produced by a grammar-constrained Gemma path (English or localized
    /// nudge, digest, monthly report, Ask). Such content was verified quote-by-quote when it was
    /// generated, so passes that re-process saved insights must leave it alone: the generic
    /// cleaner rewrites "I felt" → "you felt" inside the user's own quote, and the word-overlap
    /// audits flag correct Chinese/Japanese output (no spaces to split words on). Those passes run
    /// once per device, so a new or restored device runs them over content synced from another.
    static func isGrammarGrounded(_ content: String) -> Bool {
        if groundedNudgeOpener(of: content) != nil || content.hasPrefix(groundedAskPrefix)
            || content.contains("WHAT'S BUILDING: You wrote, \"")
            || content.contains("WHAT YOU'RE BECOMING: You wrote, \"") {
            return true
        }
        return groundedLocales.values.contains { loc in
            content.hasPrefix(loc.youWrote + loc.open) || content.hasPrefix(loc.askPrefix)
                || content.contains(loc.energyHard) || content.contains(loc.energyGood)
                || content.contains(loc.becomingSuffix) || content.contains(loc.releaseFallback)
        }
    }

    /// The part of a nudge that may leave the app (home-screen widget, lock-screen preview): a
    /// grounded nudge's opening quote is the user's own journal sentence, so outside the app only
    /// the "You seem…/That sounds…" line after it is shown. The line after the quote can't contain
    /// a double quote (the grammar's character class excludes it), so the quote ends at the last
    /// `" `. Any other nudge is returned unchanged.
    static func nudgeTextForOutsideApp(_ text: String) -> String {
        // (opening, closer) for English and every localized grounded nudge. Neither the English
        // line after the quote nor the fixed localized lines contain their language's closing mark.
        let shapes = groundedNudgeOpeners.map { ($0, "\" ") } + groundedLocales.values.map { ($0.youWrote + $0.open, $0.close + $0.joiner) }
        for (opening, closer) in shapes where text.hasPrefix(opening) {
            guard let close = text.range(of: closer, options: .backwards),
                  close.lowerBound > text.index(text.startIndex, offsetBy: opening.count)
            else { continue }
            let rest = text[close.upperBound...].trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? text : rest
        }
        return text
    }

    /// Re-checks the grammar's guarantees after generation. The wrapper's sampler silently drops a
    /// grammar that fails to parse, and unconstrained Gemma asked for a quote invents one — so
    /// "the grammar should guarantee it" isn't trusted: the quote must be exactly one of the
    /// options and what follows must have the grammar's shape and no journal-writer first person.
    static func validateGroundedNudge(_ text: String, quoteOptions: [String]) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let opener = groundedNudgeOpener(of: trimmed),
              let quote = quoteOptions.first(where: { trimmed.hasPrefix(opener + $0 + "\" ") }) else {
            throw InsightError.incompleteResponse
        }
        let afterQuote = String(trimmed.dropFirst(opener.count + quote.count + 2))
        // After the quote Mirror is talking to "you", so any first person there is the model
        // slipping into the writer's voice ("…and my stomach still hurts"). Stricter than
        // containsJournalWriterFirstPerson, whose "my" patterns only cover a fixed noun list.
        guard afterQuote.hasPrefix("That sounds ") || afterQuote.hasPrefix("You seem "),
              endsAsCompleteSentence(afterQuote),
              !containsGroundedFirstPerson(afterQuote)
        else { throw InsightError.incompleteResponse }
        return trimmed
    }

    private static let groundedNudgeFirstPersonWords: Set<String> = [
        "i", "i'm", "i've", "i'd", "i'll", "me", "my", "mine", "myself",
    ]

    private static func containsGroundedFirstPerson(_ text: String) -> Bool {
        let words = Set(text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && $0 != "'" }
            .map(String.init))
        return !words.isDisjoint(with: groundedNudgeFirstPersonWords)
    }

    // MARK: Weekly digest

    static let groundedDigestMaxOptionsPerBucket = 24
    static let groundedDigestHardMoodWords = ["drained", "stressed", "tired"]
    static let groundedDigestGoodMoodWords = ["light", "calm", "content"]

    /// English-only, like the nudge. Quote options come from this week's entries, split by the
    /// entry's mood so the grammar can bind "most drained" to hard-mood sentences, "most light" to
    /// good-mood ones, WHAT'S BUILDING to good-mood and WATCH OUT FOR to hard-mood. An empty bucket
    /// (a week of only good days) falls back to every option rather than dropping the section.
    static func groundedDigestPlan(weekEntries: [Entry], languageSource: [Entry]) -> (plan: LocalLLMService.GemmaPlan, quoteOptions: [String]) {
        let target = responseLanguageTarget(from: languageSource) ?? responseLanguageTargetFromCurrentLocale()
        guard (target?.code ?? "en") == "en" else { return (.samePrompt, []) }
        var all: [String] = [], good: [String] = [], hard: [String] = []
        var seen = Set<String>()
        for entry in weekEntries {
            for quote in groundedQuoteCandidates(of: entry) where seen.insert(quote).inserted {
                all.append(quote)
                guard let mood = entry.mood else { continue }
                if MirrorTheme.negativeMoods.contains(mood) { hard.append(quote) } else { good.append(quote) }
            }
        }
        guard !all.isEmpty else { return (.unsuitable, []) }
        let cap = groundedDigestMaxOptionsPerBucket
        let goodOptions = Array((good.isEmpty ? all : good).prefix(cap))
        let hardOptions = Array((hard.isEmpty ? all : hard).prefix(cap))
        let message = "This week's journal entries:\n\(formatEntries(weekEntries, maxChars: 4_000))\n\n\(WEEKLY_DIGEST_GEMMA_INSTRUCTIONS)"
        let grammar = groundedDigestGrammar(good: goodOptions, hard: hardOptions)
        return (.grammarConstrained(userMessage: message, grammar: grammar), Array(Set(goodOptions + hardOptions)))
    }

    static func groundedDigestGrammar(good: [String], hard: [String]) -> String {
        let labels = weeklyDigestSectionLabels.map { $0["en"] ?? "" }
        let alt: ([String]) -> String = { $0.map(gbnfLiteral).joined(separator: " | ") }
        let hardWords = groundedDigestHardMoodWords.map { "\"\($0)\"" }.joined(separator: " | ")
        let goodWords = groundedDigestGoodMoodWords.map { "\"\($0)\"" }.joined(separator: " | ")
        return """
        root ::= theme "\\n" energy "\\n" building "\\n" watch "\\n" boost "\\n" next
        theme ::= "\(labels[0]): A week of " words "."
        energy ::= "\(labels[1]): You seemed most " ((\(hardWords)) " when you wrote, \\"" hardq | (\(goodWords)) " when you wrote, \\"" goodq) "\\" " ("That sounds " | "It sounds like ") words "."
        building ::= "\(labels[2]): You wrote, \\"" goodq "\\" " ("That sounds like " | "It feels like ") words "."
        watch ::= "\(labels[3]): You wrote, \\"" hardq "\\" " ("Watch whether " | "Notice if ") words "."
        boost ::= "\(labels[4]): " ("Try " | "Maybe ") words "."
        next ::= "\(labels[5]): " ("Next week, " | "Maybe ") words "."
        goodq ::= \(alt(good))
        hardq ::= \(alt(hard))
        words ::= [a-z0-9 ,;:'’()-]{8,120}
        """
    }

    // MARK: Ask

    static let groundedAskPrefix = "The closest things you've written: "
    static let groundedAskMaxOptions = 40

    private static let askQuestionStopWords: Set<String> = [
        "how", "what", "when", "where", "who", "whom", "why", "which", "has", "have", "had", "been",
        "my", "me", "i", "i'm", "am", "is", "are", "was", "were", "do", "does", "did", "doing", "going",
        "the", "a", "an", "to", "of", "at", "in", "on", "for", "with", "about", "from", "and", "or",
        "lately", "recently", "ever", "any", "anything", "something", "it", "its", "this", "that",
        "these", "those", "be", "feel", "feeling", "felt", "think", "things", "thing", "much", "many",
        "can", "could", "should", "would", "will", "more", "most", "time", "times", "really",
    ]
    static let askHardLeanWords: Set<String> = [
        "stress", "stressed", "stressing", "stressful", "worried", "worry", "worrying", "anxious",
        "anxiety", "sad", "upset", "angry", "anger", "frustrated", "frustrating", "overwhelmed",
        "tired", "exhausted", "drained", "lonely", "scared", "afraid", "hurt", "bothering",
        "bother", "struggle", "struggling", "difficult", "hardest", "worst", "down",
    ]
    static let askGoodLeanWords: Set<String> = [
        "happy", "happiest", "joy", "joyful", "grateful", "gratitude", "calm", "peaceful", "excited",
        "proud", "fun", "best", "love", "loved", "enjoy", "enjoyed", "glad", "hopeful",
    ]

    enum AskLean { case hard, good }

    static func askLean(of question: String) -> AskLean? {
        let words = Set(question.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: askHardLeanWords) { return .hard }
        if !words.isDisjoint(with: askGoodLeanWords) { return .good }
        return nil
    }

    // Irregular past forms common in journal writing, so "How has my sleep been?" finds "slept".
    private static let askIrregularStems: [String: String] = [
        "slept": "sleep", "woke": "wake", "ate": "eat", "went": "go", "gone": "go", "ran": "run",
        "met": "meet", "spent": "spend", "bought": "buy", "drank": "drink", "wrote": "write",
        "saw": "see", "seen": "see", "lost": "lose", "left": "leave", "told": "tell", "said": "say",
        "made": "make", "took": "take", "got": "get", "came": "come", "gave": "give", "found": "find",
        "cried": "cry", "tried": "try", "thought": "think", "brought": "bring", "taught": "teach",
        "fought": "fight", "kept": "keep", "sat": "sit", "paid": "pay", "sold": "sell", "held": "hold",
    ]

    static func askStem(_ word: String) -> String {
        let lower = word.lowercased()
        if let irregular = askIrregularStems[lower] { return irregular }
        for suffix in ["ing", "ed", "es", "s", "ly"] where lower.hasSuffix(suffix) && lower.count - suffix.count >= 3 {
            return String(lower.dropLast(suffix.count))
        }
        return lower
    }

    private static func askStems(in text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && $0 != "'" }.map { askStem(String($0)) })
    }

    /// The question's content-word stems, widened with each word's nearest English word-embedding
    /// neighbours when that embedding is available ("sleep" → nap, asleep, night, restful…). Used
    /// to order quote options only.
    static func askTerms(for question: String) -> Set<String> {
        let words = question.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
            .filter { $0.count >= 3 && !askQuestionStopWords.contains($0) }
        var terms = Set(words.map(askStem))
        if let embedding = NLEmbedding.wordEmbedding(for: .english) {
            for word in words {
                embedding.neighbors(for: word, maximumCount: 8).forEach { terms.insert(askStem($0.0)) }
            }
        }
        return terms
    }

    static func askEntryMentions(_ terms: Set<String>, _ entry: Entry) -> Bool {
        !askStems(in: entry.insightContext).isDisjoint(with: terms)
    }

    /// The entries an English grounded Ask answer quotes from: hard-/good-mood entries for a worry/happy
    /// question (`askLean`), otherwise entries mentioning the question's terms first, then the rest.
    static func groundedAskCandidates(question: String, pool: [Entry]) -> [Entry] {
        let terms = askTerms(for: question)
        let mentioning = terms.isEmpty ? [] : pool.filter { askEntryMentions(terms, $0) }
        let candidates: [Entry]
        switch askLean(of: question) {
        case .hard: candidates = pool.filter { $0.mood.map(MirrorTheme.negativeMoods.contains) ?? false }
        case .good: candidates = pool.filter { $0.mood.map { !MirrorTheme.negativeMoods.contains($0) } ?? false }
        case nil: candidates = mentioning + pool.filter { entry in !mentioning.contains { $0.id == entry.id } }
        }
        return candidates.isEmpty ? pool : candidates
    }

    private static func groundedAskDayFormatter() -> DateFormatter {
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "d MMM"
        return dayFormatter
    }

    /// English Ask on Gemma (2026-10-24): the sentence closest to the question, in the grounded Ask
    /// shape, with no model run. Closest = EmbeddingGemma's score when Smart Search's model is
    /// installed, else the most question terms (`askTerms`); ties go to the earlier sentence. Measured
    /// in tools/llmrig/ask/RUBRIC.md: Gemma's pick among 40 options was relevant 21% of the time, the
    /// closest sentence 95% (8% vs 23% without the model). With the model, the second-closest sentence
    /// follows when its own score reaches `askSecondQuoteFloor` (round 2, held out: 94% of shown
    /// sentences relevant, every second one, 19% of answers get two). nil when nothing is quotable.
    /// `scorer` is SemanticSearchService's unless a test passes one (nil = model not installed).
    static func rankedAskAnswer(
        question: String,
        pool: [Entry],
        scorer: ((String, [String]) async -> [Float]?)? = nil
    ) async -> String? {
        var seen = Set<String>()
        let sentences = groundedAskCandidates(question: question, pool: pool)
            .flatMap { entry in groundedQuoteCandidates(of: entry).map { (quote: $0, entry: entry) } }
            .filter { seen.insert($0.quote).inserted }
        guard !sentences.isEmpty else { return nil }
        let quotes = sentences.map(\.quote)
        var semantic = if let scorer { await scorer(question, quotes) } else {
            await SemanticSearchService.shared.sentenceScores(question: question, sentences: quotes)
        }
        if semantic?.count != quotes.count { semantic = nil }
        let scores = semantic ?? {
            let terms = askTerms(for: question)
            return sentences.map { Float(askStems(in: $0.quote).intersection(terms).count) }
        }()
        // Best first; a stable order keeps ties on the earlier sentence.
        let ranked = scores.indices.sorted { scores[$0] > scores[$1] || (scores[$0] == scores[$1] && $0 < $1) }
        var shown = [ranked[0]]
        if semantic != nil, ranked.count > 1, scores[ranked[1]] >= askSecondQuoteFloor { shown.append(ranked[1]) }
        let dayFormatter = groundedAskDayFormatter()
        return groundedAskPrefix + shown.map { index in
            "On \(dayFormatter.string(from: sentences[index].entry.createdAt)), you wrote, \"\(sentences[index].quote)\""
        }.joined(separator: " ")
    }

    /// EmbeddingGemma score a second sentence needs to be shown under the first (tools/llmrig/ask
    /// RUBRIC.md round 2). Word-match scores have no floor measured, so they always show one sentence.
    static let askSecondQuoteFloor: Float = 0.45

    /// English-only. The answer is 1–2 dated verbatim quotes; `noAnswer` only when there's nothing
    /// quotable at all. Entries mentioning the question's terms (stems + embedding neighbours) are
    /// offered first — ordering only, never a "not written about" verdict (see `ask`).
    static func groundedAskPlan(question: String, pool: [Entry], languageCode: String?) -> (plan: LocalLLMService.GemmaPlan, quoteOptions: [String], noAnswer: Bool) {
        guard (languageCode ?? "en") == "en" else { return (.samePrompt, [], false) }
        let candidates = groundedAskCandidates(question: question, pool: pool)
        let dayFormatter = groundedAskDayFormatter()
        let perEntry = candidates.map { ($0, groundedQuoteCandidates(of: $0)) }
        var options: [String] = []
        var seen = Set<String>()
        for round in 0..<(perEntry.map(\.1.count).max() ?? 0) {
            for (entry, quotes) in perEntry where round < quotes.count && seen.insert(quotes[round]).inserted {
                options.append("On \(dayFormatter.string(from: entry.createdAt)), you wrote, \"\(quotes[round])\"")
            }
        }
        options = Array(options.prefix(groundedAskMaxOptions))
        guard !options.isEmpty else { return (.unsuitable, [], true) }
        let message = "Journal entries:\n\(formatEntries(candidates, maxChars: 3_800))\n\n\(ASK_GEMMA_INSTRUCTIONS)Question: \(question)"
        let grammar = """
        root ::= "\(groundedAskPrefix)" datedq (" " datedq)?
        datedq ::= \(options.map(gbnfLiteral).joined(separator: " | "))
        """
        return (.grammarConstrained(userMessage: message, grammar: grammar), options, false)
    }

    /// The prefix, then one or two quote options separated by a single space, nothing else. The
    /// grammar can't forbid picking the same quote twice (the simulator pipeline did, twice), so a
    /// repeat is dropped here rather than shown.
    static func validateGroundedAsk(_ text: String, quoteOptions: [String]) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(groundedAskPrefix) else { throw InsightError.incompleteResponse }
        var rest = Substring(trimmed.dropFirst(groundedAskPrefix.count))
        var quotes: [String] = []
        while !rest.isEmpty {
            guard quotes.count < 2, let quote = quoteOptions.first(where: { rest.hasPrefix($0) }) else { throw InsightError.incompleteResponse }
            rest = rest.dropFirst(quote.count)
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
            if !quotes.contains(quote) { quotes.append(quote) }
        }
        guard !quotes.isEmpty else { throw InsightError.incompleteResponse }
        return groundedAskPrefix + quotes.joined(separator: " ")
    }

    // MARK: Monthly report

    // A MOMENT body is "On 23 Sep, you wrote, \"<quote>\" It seems to have <≤16 words>." and must
    // stay inside validateMonthlyReport's 350-char section limit, so monthly quotes are shorter.
    static let groundedMonthlyMaxQuoteChars = 170
    static let groundedMonthlyMaxMoments = 40
    // Kept out of WHAT WANTS TO BE RELEASED, whose fixed opener is "Maybe it's time to let go of":
    // a simulator run paired it with "Grandpa's birthday would have been today." Grief isn't a
    // friction to drop. These entries still reach A MOMENT THAT SHIFTED SOMETHING.
    static let groundedMonthlyGriefMoods: Set<String> = ["Sad", "Numb"]

    /// English-only. Options are taken round-robin across the month's entries (first sentence of
    /// each entry, then second…) so a busy last week can't crowd out the rest of the month.
    static func groundedMonthlyPlan(monthEntries: [Entry]) -> (plan: LocalLLMService.GemmaPlan, quoteOptions: [String]) {
        let target = responseLanguageTarget(from: monthEntries) ?? responseLanguageTargetFromCurrentLocale()
        guard (target?.code ?? "en") == "en" else { return (.samePrompt, []) }
        let entries = monthEntries.sorted { $0.createdAt > $1.createdAt }
        let perEntry = entries.map { entry in
            (entry, groundedQuoteCandidates(of: entry).filter { $0.count <= groundedMonthlyMaxQuoteChars })
        }
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "d MMM"
        var moments: [String] = [], good: [String] = [], hard: [String] = []
        var seen = Set<String>()
        let rounds = perEntry.map(\.1.count).max() ?? 0
        for round in 0..<rounds {
            for (entry, quotes) in perEntry where round < quotes.count {
                let quote = quotes[round]
                guard seen.insert(quote).inserted else { continue }
                moments.append("On \(dayFormatter.string(from: entry.createdAt)), you wrote, \"\(quote)\"")
                guard let mood = entry.mood else { continue }
                if !MirrorTheme.negativeMoods.contains(mood) {
                    good.append(quote)
                } else if !groundedMonthlyGriefMoods.contains(mood) {
                    hard.append(quote)
                }
            }
        }
        guard !moments.isEmpty else { return (.unsuitable, []) }
        let all = Array(seen)
        let cap = groundedDigestMaxOptionsPerBucket
        let goodOptions = Array((good.isEmpty ? all : good).prefix(cap))
        let hardOptions = Array((hard.isEmpty ? all : hard).prefix(cap))
        let momentOptions = Array(moments.prefix(groundedMonthlyMaxMoments))
        let message = "This month's journal entries:\n\(formatEntries(entries, maxChars: 5_000))\n\n\(MONTHLY_REPORT_GEMMA_INSTRUCTIONS)"
        let grammar = groundedMonthlyGrammar(moments: momentOptions, good: goodOptions, hard: hardOptions)
        return (.grammarConstrained(userMessage: message, grammar: grammar), momentOptions + goodOptions + hardOptions)
    }

    static func groundedMonthlyGrammar(moments: [String], good: [String], hard: [String]) -> String {
        let labels = monthlyReportSectionLabels.map { $0["en"] ?? "" }
        let alt: ([String]) -> String = { $0.map(gbnfLiteral).joined(separator: " | ") }
        return """
        root ::= image "\\n" tension "\\n" moment "\\n" becoming "\\n" release "\\n" question
        image ::= "\(labels[0]): A " phrase "."
        tension ::= "\(labels[1]): You seem pulled between " phrase "."
        moment ::= "\(labels[2]): " momentq " " ("That might have " | "It seems to have ") words "."
        becoming ::= "\(labels[3]): You wrote, \\"" goodq "\\" You seem to be becoming someone who " words "."
        release ::= "\(labels[4]): You wrote, \\"" hardq "\\" Maybe it's time to let go of " words "."
        question ::= "\(labels[5]): " ("How can you " | "What would it take for you to " | "Where could you " | "What if you ") phrase "?"
        momentq ::= \(alt(moments))
        goodq ::= \(alt(good))
        hardq ::= \(alt(hard))
        words ::= w (","? " " w){3,16}
        phrase ::= w (","? " " w){2,14}
        w ::= "a" | [a-z0-9’'-]{2,20}
        """
    }

    /// Re-checks the monthly grammar's guarantees: six lines in label order with their fixed
    /// openers, every quote (moments include their date) exactly an option, the usual 15–350 char
    /// complete-sentence bodies, a question that ends in "?", and no first person outside quotes.
    static func validateGroundedMonthly(_ text: String, quoteOptions: [String]) throws -> String {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let labels = monthlyReportSectionLabels.map { $0["en"] ?? "" }
        guard lines.count == labels.count else { throw InsightError.incompleteResponse }
        // Fixed text before the quote option, per quoted section. A MOMENT option already carries
        // its own "On 23 Sep, you wrote, \"…\"" wrapper, so its opener is empty and it closes on " ".
        let openers: [Int: String] = [2: "", 3: "You wrote, \"", 4: "You wrote, \""]
        for (index, line) in lines.enumerated() {
            let head = labels[index] + ": "
            guard line.hasPrefix(head) else { throw InsightError.incompleteResponse }
            let body = String(line.dropFirst(head.count))
            guard body.count >= 15, body.count <= 350, endsAsCompleteSentence(body) else { throw InsightError.incompleteResponse }
            if index == 5 { guard body.hasSuffix("?") else { throw InsightError.incompleteResponse } }
            var outsideQuote = body
            if let opener = openers[index] {
                guard body.hasPrefix(opener) else { throw InsightError.incompleteResponse }
                let afterOpener = body.dropFirst(opener.count)
                let closing = index == 2 ? " " : "\" "
                guard let quote = quoteOptions.first(where: { afterOpener.hasPrefix($0 + closing) }) else { throw InsightError.incompleteResponse }
                outsideQuote = opener + afterOpener.dropFirst(quote.count + closing.count)
            }
            guard !containsGroundedFirstPerson(outsideQuote) else { throw InsightError.incompleteResponse }
        }
        return lines.joined(separator: "\n")
    }

    /// Re-checks the digest grammar's guarantees: six lines in label order, every quote exactly one
    /// of the options, the validator's usual 20–400 char complete-sentence bodies, and no first
    /// person outside the quotes (inside them it's the writer's own words).
    static func validateGroundedDigest(_ text: String, quoteOptions: [String]) throws -> String {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let labels = weeklyDigestSectionLabels.map { $0["en"] ?? "" }
        guard lines.count == labels.count else { throw InsightError.incompleteResponse }
        let moodWords = (groundedDigestHardMoodWords + groundedDigestGoodMoodWords).joined(separator: "|")
        let quotePrefixes: [Int: String] = [1: "You seemed most (?:\(moodWords)) when you wrote, \"", 2: "You wrote, \"", 3: "You wrote, \""]
        for (index, line) in lines.enumerated() {
            let head = labels[index] + ": "
            guard line.hasPrefix(head) else { throw InsightError.incompleteResponse }
            let body = String(line.dropFirst(head.count))
            guard body.count >= 20, body.count <= 400, endsAsCompleteSentence(body) else { throw InsightError.incompleteResponse }
            var outsideQuote = body
            if let pattern = quotePrefixes[index] {
                guard let opener = body.range(of: "^" + pattern, options: .regularExpression) else { throw InsightError.incompleteResponse }
                let afterOpener = body[opener.upperBound...]
                guard let quote = quoteOptions.first(where: { afterOpener.hasPrefix($0 + "\" ") }) else { throw InsightError.incompleteResponse }
                outsideQuote = String(body[..<opener.upperBound]) + afterOpener.dropFirst(quote.count + 2)
            }
            guard !containsGroundedFirstPerson(outsideQuote) else { throw InsightError.incompleteResponse }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Grounded insights in other languages (Gemma)
//
// The English grammar path has the model write a short free line after the quote, kept to
// lowercase letters so no names can appear. That doesn't carry over: German capitalises every
// noun (the lowercase class mangled "unruhigen Abend" into "unruhigenabend"), and a Japanese
// grammar with a negated character class was silently dropped by the sampler. What did work in
// every language measured (de/es/ja/ru/zh on tools/llmrig, 2026-09-27) is the one thing the
// model is reliable at: picking which of the entry's own sentences matters, from a grammar of
// literal sentences only. So outside English, Gemma only picks the quote(s); everything around
// them is fixed, pre-translated text chosen by the entry's mood. Baseline for comparison — the
// shared prompt on Gemma in German/Spanish/Japanese invented scenes just like English ("Der Duft
// von frisch gemähtem Gras…", "El sol se filtraba…", "夕焼けが空を染めて…").

enum GroundedMoodBucket: Hashable {
    case tired, stressed, sad, good, neutral

    init(mood: String?) {
        switch mood {
        case "Drained": self = .tired
        case "Anxious", "Overwhelmed", "Frustrated": self = .stressed
        case "Sad", "Numb": self = .sad
        case .some(let mood) where !MirrorTheme.negativeMoods.contains(mood): self = .good
        default: self = .neutral
        }
    }

    var isHard: Bool { self == .tired || self == .stressed || self == .sad }
}

/// Fixed text for one language. `pick*` are prompts (the model's only instructions); the rest
/// is shown to the user verbatim around the quotes the model picked. `neutral` keys double as
/// "mixed week/month". Generated from tools/i18n/grounded_locales.py — edit there, not here.
/// The fixed text of the monthly report around the person's own quotes: a `GroundedLocale`'s monthly
/// strings, or `InsightService.englishMonthlyText` for English on Foundation Models.
struct GroundedMonthlyText {
    /// Before the quote in WHAT YOU'RE BECOMING / WHAT WANTS TO BE RELEASED ("You wrote, " in English; empty in
    /// the other languages, whose lines start at the quote).
    var quoteLead: String = ""
    let open: String
    let close: String
    let joiner: String
    let monthImage: [GroundedMoodBucket: String]
    let monthTension: [GroundedMoodBucket: String]
    let monthQuestion: [GroundedMoodBucket: String]
    /// Contains `{date}`.
    let momentLead: String
    let momentSuffix: String
    let becomingSuffix: String
    let releaseSuffix: String
    let releaseFallback: String
}

struct GroundedLocale {
    let open: String
    let close: String
    let joiner: String
    let youWrote: String
    let moodWord: [GroundedMoodBucket: String]
    let pickNudge: String
    let pickNeutral: String
    let pickDigest: String
    let pickAsk: String
    let pickMonthly: String
    let entryLabel: String
    let weekLabel: String
    let monthLabel: String
    let entriesLabel: String
    let questionLabel: String
    let feel: [GroundedMoodBucket: [String]]
    let theme: [GroundedMoodBucket: String]
    let energyHard: String
    let energyGood: String
    let buildingSuffix: String
    let watchSuffix: String
    let boost: [GroundedMoodBucket: String]
    let nextWeek: [GroundedMoodBucket: String]
    let askPrefix: String
    let monthImage: [GroundedMoodBucket: String]
    let monthTension: [GroundedMoodBucket: String]
    let monthQuestion: [GroundedMoodBucket: String]
    /// Contains `{date}`, replaced with the moment's entry date in the user's locale.
    let momentLead: String
    let momentSuffix: String
    let becomingSuffix: String
    let releaseSuffix: String
    /// Used when the month has no hard, non-grief entry to quote under WHAT WANTS TO BE RELEASED.
    let releaseFallback: String
    /// Follow-up chip on Gemma: the model instruction and the label over the numbered draft parts.
    let pickFollowUp: String
    let partsLabel: String
    /// Two question templates; `{quote}` becomes `open` + the picked phrase + `close`.
    let followUpQuestion: [String]
    /// Two more versions of the monthly image, tension and question per mood, and of the lines after the moment and
    /// the heavy quote, rotated by month with the originals (`monthlyText(month:)`). `becomingSuffix` and
    /// `releaseFallback` don't rotate: saved reports are recognized by them (`systemPrompt(for:)`).
    let monthImageMore: [GroundedMoodBucket: [String]]
    let monthTensionMore: [GroundedMoodBucket: [String]]
    let monthQuestionMore: [GroundedMoodBucket: [String]]
    let momentSuffixMore: [String]
    let releaseSuffixMore: [String]

    /// The monthly report's fixed lines for calendar `month` (1-12): the original in months 1, 4, 7, 10 and the two
    /// alternates in the months after, so a month never reads like the one before it.
    func monthlyText(month: Int) -> GroundedMonthlyText {
        let k = max(0, month - 1) % 3
        func pick(_ base: [GroundedMoodBucket: String], _ more: [GroundedMoodBucket: [String]]) -> [GroundedMoodBucket: String] {
            guard k > 0 else { return base }
            return base.reduce(into: [:]) { out, item in
                let alternates = more[item.key] ?? []
                out[item.key] = alternates.indices.contains(k - 1) ? alternates[k - 1] : item.value
            }
        }
        return GroundedMonthlyText(
            open: open, close: close, joiner: joiner,
            monthImage: pick(monthImage, monthImageMore), monthTension: pick(monthTension, monthTensionMore),
            monthQuestion: pick(monthQuestion, monthQuestionMore), momentLead: momentLead,
            momentSuffix: k > 0 && momentSuffixMore.indices.contains(k - 1) ? momentSuffixMore[k - 1] : momentSuffix,
            becomingSuffix: becomingSuffix,
            releaseSuffix: k > 0 && releaseSuffixMore.indices.contains(k - 1) ? releaseSuffixMore[k - 1] : releaseSuffix,
            releaseFallback: releaseFallback
        )
    }
}

extension InsightService {
    static let groundedLocales: [String: GroundedLocale] = [
        "de": GroundedLocale(
            open: "„",
            close: "“",
            joiner: " ",
            youWrote: "Du hast geschrieben: ",
            moodWord: [.tired: "erschöpft", .stressed: "gestresst", .sad: "traurig", .good: "gut"],
            pickNudge: "Kopiere Wort für Wort den Satz aus dem Tagebucheintrag, der am besten erklärt, warum sich die Person {mood} fühlte. Gib nur diesen Satz aus.",
            pickNeutral: "Kopiere Wort für Wort den Satz aus dem Tagebucheintrag, der das Wichtigste des Tages zeigt. Gib nur diesen Satz aus.",
            pickDigest: "Kopiere drei Sätze Wort für Wort aus den Tagebucheinträgen, jeden in einer eigenen Zeile: zuerst den Satz, der zeigt, wann die Person am erschöpftesten wirkte, dann einen Satz über etwas Gutes, das wächst, dann einen Satz über etwas, das sie belasten könnte. Gib nur diese drei Sätze aus.",
            pickAsk: "Kopiere Wort für Wort den einen Satz (oder höchstens zwei Sätze) aus den Tagebucheinträgen, die die Frage am besten beantworten, jeden in einer eigenen Zeile. Gib nur diese Sätze aus.",
            pickMonthly: "Kopiere drei Sätze Wort für Wort aus den Tagebucheinträgen, jeden in einer eigenen Zeile: zuerst einen Satz über einen Moment, der in diesem Monat etwas verändert hat, dann einen hoffnungsvollen Satz, dann einen schweren Satz. Gib nur diese drei Sätze aus.",
            entryLabel: "Tagebucheintrag:",
            weekLabel: "Tagebucheinträge dieser Woche:",
            monthLabel: "Tagebucheinträge dieses Monats:",
            entriesLabel: "Tagebucheinträge:",
            questionLabel: "Frage:",
            feel: [.tired: ["Das klingt nach einem Tag, der viel Kraft gekostet hat. Gönn dir heute Abend etwas Ruhe.", "Du wirkst ziemlich erschöpft. Ein ruhiger, entspannter Abend könnte dir guttun."], .stressed: ["Das klingt nach ziemlich viel auf einmal. Vielleicht hilft es, erst mal mit einer kleinen Sache anzufangen.", "Du scheinst ziemlich unter Druck zu stehen. Eine kurze Pause könnte dir helfen, durchzuatmen."], .sad: ["Das klingt belastend. Geh heute behutsam mit dir um.", "Du wirkst niedergeschlagen. Es ist in Ordnung, es langsam angehen zu lassen."], .good: ["Das klingt nach einem guten Moment. Halte ihn fest.", "Du wirkst gelöster. Vielleicht lohnt es sich, dir zu merken, was dir gutgetan hat."], .neutral: ["Schön, dass du es aufgeschrieben hast.", "Es lohnt sich, darauf zu achten."]],
            theme: [.tired: "Eine Woche, die viel Kraft gekostet hat.", .stressed: "Eine Woche mit viel Druck.", .sad: "Eine schwere Woche.", .good: "Eine Woche mit guten Momenten.", .neutral: "Eine Woche mit Höhen und Tiefen."],
            energyHard: "Am schwersten wirkte es, als du schriebst: ",
            energyGood: "Am leichtesten wirkte es, als du schriebst: ",
            buildingSuffix: "Daran lässt sich anknüpfen.",
            watchSuffix: "Behalte das im Blick.",
            boost: [.tired: "Plane bewusst einen ruhigen Abend nur für dich ein.", .stressed: "Such dir eine kleine Aufgabe aus, die du heute abschließen kannst.", .sad: "Melde dich bei jemandem, dem du vertraust.", .good: "Mach mehr von dem, was dir diese Woche gutgetan hat.", .neutral: "Nimm dir fünf Minuten für etwas, das dir guttut."],
            nextWeek: [.tired: "Schütze deinen Schlaf und plane Pausen ein.", .stressed: "Nimm dir jeden Tag nur eine wichtige Sache vor.", .sad: "Sei geduldig mit dir und schreib weiter auf, wie es dir geht.", .good: "Bleib bei dem, was funktioniert hat.", .neutral: "Achte darauf, was dir Energie gibt und was sie nimmt."],
            askPrefix: "Am ehesten passt dazu, was du geschrieben hast:",
            monthImage: [.tired: "Eine Kerze, die an beiden Enden brennt.", .stressed: "Ein Topf kurz vor dem Überkochen.", .sad: "Ein grauer Himmel, der noch nicht aufgeklart ist.", .good: "Ein Fenster, das sich zum Morgenlicht öffnet.", .neutral: "Wetter, das ständig wechselte – Sonne, dann Regen, dann wieder Sonne."],
            monthTension: [.tired: "Zwischen allem, was deine Energie fordert, und der Ruhe, die du brauchst.", .stressed: "Zwischen dem, was von dir erwartet wird, und dem, was du tragen kannst.", .sad: "Zwischen dem Wunsch, nach vorn zu schauen, und der Zeit, die du brauchst, um das zu verarbeiten.", .good: "Zwischen der Freude am Guten und der Frage, ob es bleibt.", .neutral: "Zwischen den Tagen, die dich Kraft gekostet haben, und denen, die dir Kraft zurückgaben."],
            monthQuestion: [.tired: "Was könntest du loslassen, um im nächsten Monat mehr Energie zu haben?", .stressed: "Welche Aufgabe könntest du im nächsten Monat abgeben oder streichen?", .sad: "Wer oder was könnte dich im nächsten Monat ein bisschen mehr stützen?", .good: "Was würde dir helfen, im nächsten Monat mehr davon zu behalten?", .neutral: "Was hat dir diesen Monat Energie gegeben, und wie könntest du mehr Raum dafür schaffen?"],
            momentLead: "Am {date} hast du geschrieben: ",
            momentSuffix: "Solche Momente sagen viel über deinen Monat.",
            becomingSuffix: "Du scheinst zu lernen, darauf zu achten, was dir guttut.",
            releaseSuffix: "Vielleicht ist es Zeit, das nicht mehr so festzuhalten.",
            releaseFallback: "Nichts in diesem Monat scheint danach zu verlangen, losgelassen zu werden – achte weiter darauf, was dir guttut.",
            pickFollowUp: "Kopiere Wort für Wort den Teil des Tagebucheintrags, über den die Person am liebsten mehr schreiben würde: ein Gefühl, eine Sorge oder etwas, das ihr passiert ist. Gib nur diesen Teil aus.",
            partsLabel: "Teile des Eintrags:",
            followUpQuestion: ["Was steckt hinter {quote}?", "Magst du mehr über {quote} schreiben?"],
            monthImageMore: [.tired: ["Ein Handy auf zwei Prozent, das trotzdem klingelt.", "Eine lange Straße ohne Rastplatz."], .stressed: ["Ein Schreibtisch unter einem Berg Papier.", "Ein Wasserkessel, der nicht aufhört zu pfeifen."], .sad: ["Ein Zimmer mit noch zugezogenen Vorhängen.", "Ein Lied, das leise in einem anderen Zimmer läuft."], .good: ["Ein Garten, in dem die ersten Triebe kommen.", "Ein Weg, der sich immer leichter gehen ließ."], .neutral: ["Ebbe und Flut.", "Eine belebte Straße mit einer ruhigen Ecke."]],
            monthTensionMore: [.tired: ["Zwischen dem Versuch, mit allem Schritt zu halten, und der Zeit, die du zum Erholen brauchst.", "Zwischen dem, was du durchziehst, und dem, was du ablegen müsstest."], .stressed: ["Zwischen dem Druck dessen, was fällig ist, und dem Tempo, das du halten kannst.", "Zwischen dem Zusammenhalten von allem und der Bitte um Hilfe."], .sad: ["Zwischen dem Weitermachen wie immer und dem Raum für das, was du fühlst.", "Zwischen dem, was schwer wiegt, und dem, was dich noch trägt."], .good: ["Zwischen der Freude an dieser Zeit und dem Planen, was als Nächstes kommt.", "Zwischen dem Guten, das wächst, und der Zeit, die es braucht."], .neutral: ["Zwischen den ruhigen Tagen und denen, die an dir gezerrt haben.", "Zwischen dem, was du bewältigst, und dem, wovon du gern mehr hättest."]],
            monthQuestionMore: [.tired: ["Wozu könntest du im nächsten Monat einmal Nein sagen?", "Wann hast du dich diesen Monat am besten erholt, und wie könntest du mehr davon haben?"], .stressed: ["Was würde den nächsten Monat ein kleines bisschen leichter machen?", "Wen könntest du im nächsten Monat bei einer Sache um Hilfe bitten?"], .sad: ["Was Kleines könntest du im nächsten Monat für dich tun?", "Wem möchtest du im nächsten Monat näher sein?"], .good: ["Was hat diesen Monat gut gemacht, und wie kannst du es schützen?", "Was möchtest du im nächsten Monat weiter tun?"], .neutral: ["Von welchen Tagen dieses Monats möchtest du mehr?", "Was soll der nächste Monat für dich bereithalten?"]],
            momentSuffixMore: ["Dieser Moment scheint dich begleitet zu haben.", "Kleine Momente wie dieser können einen ganzen Monat verändern."],
            releaseSuffixMore: ["Vielleicht musst du das nicht allein tragen.", "Vielleicht kannst du einiges davon im nächsten Monat ablegen."]
        ),
        "es": GroundedLocale(
            open: "“",
            close: "”",
            joiner: " ",
            youWrote: "Escribiste: ",
            moodWord: [.tired: "agotada", .stressed: "estresada", .sad: "triste", .good: "bien"],
            pickNudge: "Copia palabra por palabra la frase de la entrada del diario que mejor explica por qué la persona se sintió {mood}. Escribe solo esa frase.",
            pickNeutral: "Copia palabra por palabra la frase de la entrada del diario que muestra lo más importante del día. Escribe solo esa frase.",
            pickDigest: "Copia palabra por palabra tres frases de las entradas del diario, cada una en su propia línea: primero la frase que muestra cuándo la persona parecía más agotada, luego una frase sobre algo bueno que está creciendo, y luego una frase sobre algo que podría estar pesándole. Escribe solo esas tres frases.",
            pickAsk: "Copia palabra por palabra la frase (o como máximo dos frases) de las entradas del diario que mejor responden a la pregunta, cada una en su propia línea. Escribe solo esas frases.",
            pickMonthly: "Copia palabra por palabra tres frases de las entradas del diario, cada una en su propia línea: primero una frase sobre un momento que cambió algo este mes, luego una frase esperanzadora, luego una frase difícil. Escribe solo esas tres frases.",
            entryLabel: "Entrada del diario:",
            weekLabel: "Entradas del diario de esta semana:",
            monthLabel: "Entradas del diario de este mes:",
            entriesLabel: "Entradas del diario:",
            questionLabel: "Pregunta:",
            feel: [.tired: ["Suena a un día que te dejó sin energía. Esta noche date un respiro.", "Parece que fue agotador. Una noche tranquila y sin prisas podría ayudarte."], .stressed: ["Parece que son muchas cosas a la vez. Quizás ayude empezar por una sola cosa pequeña.", "Parece que hay bastante presión. Una pausa corta podría ayudarte a respirar."], .sad: ["Suena difícil. Trátate con cariño hoy.", "Parece un momento duro. Está bien ir despacio."], .good: ["Suena a un buen momento. Vale la pena guardarlo.", "Parece que las cosas pesaron un poco menos. Quizás valga la pena fijarte en qué te ayudó."], .neutral: ["Qué bien que lo hayas escrito.", "Vale la pena fijarse en esto."]],
            theme: [.tired: "Una semana que te pidió mucha energía.", .stressed: "Una semana con mucha presión.", .sad: "Una semana difícil.", .good: "Una semana con buenos momentos.", .neutral: "Una semana con altibajos."],
            energyHard: "El momento más pesado pareció ser cuando escribiste: ",
            energyGood: "El momento más ligero pareció ser cuando escribiste: ",
            buildingSuffix: "Ahí hay algo que puede crecer.",
            watchSuffix: "Vale la pena prestarle atención.",
            boost: [.tired: "Reserva una tarde tranquila solo para ti.", .stressed: "Elige una tarea pequeña que puedas terminar hoy.", .sad: "Escríbele a alguien de confianza.", .good: "Haz más de lo que te sentó bien esta semana.", .neutral: "Tómate cinco minutos para algo que te haga bien."],
            nextWeek: [.tired: "Cuida tu descanso y deja espacio para pausas.", .stressed: "Concéntrate en una sola cosa importante cada día.", .sad: "Ten paciencia contigo y sigue escribiendo cómo te sientes.", .good: "Repite lo que funcionó.", .neutral: "Fíjate en qué te da energía y qué te la quita."],
            askPrefix: "Lo más cercano que has escrito:",
            monthImage: [.tired: "Una vela que arde por los dos extremos.", .stressed: "Una olla a presión a punto de estallar.", .sad: "Un cielo gris que todavía no se ha despejado.", .good: "Una ventana que se abre a la luz de la mañana.", .neutral: "Un tiempo que no dejaba de cambiar: sol, luego lluvia, luego sol otra vez."],
            monthTension: [.tired: "Entre todo lo que te pide energía y el descanso que necesitas.", .stressed: "Entre lo que se espera de ti y lo que puedes cargar.", .sad: "Entre las ganas de seguir adelante y el tiempo que necesitas para sentirlo.", .good: "Entre disfrutar lo bueno y preguntarte si va a durar.", .neutral: "Entre los días que te dejaron sin energía y los que te la devolvieron."],
            monthQuestion: [.tired: "¿Qué podrías soltar para tener más energía el próximo mes?", .stressed: "¿Qué cosa podrías quitarte de encima el próximo mes?", .sad: "¿Quién o qué podría apoyarte un poco más el próximo mes?", .good: "¿Qué te ayudaría a conservar más de esto el próximo mes?", .neutral: "¿Qué te dio energía este mes y cómo podrías darle más espacio?"],
            momentLead: "El {date} escribiste: ",
            momentSuffix: "Momentos así dicen mucho de tu mes.",
            becomingSuffix: "Parece que estás aprendiendo a notar lo que te hace bien.",
            releaseSuffix: "Quizás es momento de aferrarte un poco menos a esto.",
            releaseFallback: "Nada de este mes parece pedir que lo sueltes; sigue fijándote en lo que te hace bien.",
            pickFollowUp: "Copia palabra por palabra la parte de la entrada del diario sobre la que la persona querría escribir más: un sentimiento, una preocupación o algo que le pasó. Escribe solo esa parte.",
            partsLabel: "Partes de la entrada:",
            followUpQuestion: ["¿Qué hay detrás de {quote}?", "¿Quieres contar más sobre {quote}?"],
            monthImageMore: [.tired: ["Un móvil al dos por ciento que no deja de sonar.", "Una carretera larga sin un sitio donde parar."], .stressed: ["Un escritorio enterrado bajo papeles.", "Una tetera que no deja de silbar."], .sad: ["Una habitación con las cortinas todavía cerradas.", "Una canción sonando bajito en otra habitación."], .good: ["Un jardín que empieza a brotar.", "Un camino que cada vez costaba menos andar."], .neutral: ["Una marea que sube y baja.", "Una calle llena de gente con un rincón tranquilo."]],
            monthTensionMore: [.tired: ["Entre llegar a todo y encontrar tiempo para recuperarte.", "Entre lo que sacas adelante a pulso y lo que necesitas soltar."], .stressed: ["Entre la presión de lo que vence y el ritmo que puedes mantener.", "Entre sostenerlo todo y pedir ayuda."], .sad: ["Entre seguir como siempre y hacer espacio para lo que sientes.", "Entre lo que pesa y lo que todavía te sostiene."], .good: ["Entre disfrutar esta racha y planear lo que viene.", "Entre lo bueno que crece y el tiempo que necesita."], .neutral: ["Entre los días tranquilos y los que tiraron de ti.", "Entre lo que llevas al día y aquello de lo que te gustaría más."]],
            monthQuestionMore: [.tired: ["¿A qué podrías decir que no el próximo mes?", "¿Cuándo descansaste mejor este mes y cómo podrías tener más de eso?"], .stressed: ["¿Qué haría que el próximo mes se sintiera un poco más ligero?", "¿A quién podrías pedirle ayuda con una cosa el próximo mes?"], .sad: ["¿Qué pequeño gesto podrías tener contigo el próximo mes?", "¿De quién te gustaría estar más cerca el próximo mes?"], .good: ["¿Qué hizo bueno este mes y cómo podrías cuidarlo?", "¿Qué quieres seguir haciendo el próximo mes?"], .neutral: ["¿De qué días de este mes te gustaría tener más?", "¿Qué te gustaría que trajera el próximo mes?"]],
            momentSuffixMore: ["Parece que ese momento se quedó contigo.", "Momentos pequeños como ese pueden cambiar un mes entero."],
            releaseSuffixMore: ["Quizás no tienes que cargar con esto sin ayuda.", "Quizás parte de esto pueda quedarse atrás el próximo mes."]
        ),
        "fr": GroundedLocale(
            open: "«\u{00A0}",
            close: "\u{00A0}»",
            joiner: " ",
            youWrote: "Tu as écrit\u{00A0}: ",
            moodWord: [.tired: "épuisée", .stressed: "stressée", .sad: "triste", .good: "bien"],
            pickNudge: "Recopie mot pour mot la phrase de l'entrée du journal qui explique le mieux pourquoi la personne s'est sentie {mood}. Écris seulement cette phrase.",
            pickNeutral: "Recopie mot pour mot la phrase de l'entrée du journal qui montre le plus important de la journée. Écris seulement cette phrase.",
            pickDigest: "Recopie mot pour mot trois phrases des entrées du journal, chacune sur sa propre ligne\u{00A0}: d'abord la phrase qui montre quand la personne semblait le plus épuisée, puis une phrase sur quelque chose de bien qui grandit, puis une phrase sur quelque chose qui pourrait lui peser. Écris seulement ces trois phrases.",
            pickAsk: "Recopie mot pour mot la phrase (ou au plus deux phrases) des entrées du journal qui répondent le mieux à la question, chacune sur sa propre ligne. Écris seulement ces phrases.",
            pickMonthly: "Recopie mot pour mot trois phrases des entrées du journal, chacune sur sa propre ligne\u{00A0}: d'abord une phrase sur un moment qui a changé quelque chose ce mois-ci, puis une phrase pleine d'espoir, puis une phrase lourde. Écris seulement ces trois phrases.",
            entryLabel: "Entrée du journal\u{00A0}:",
            weekLabel: "Entrées du journal de cette semaine\u{00A0}:",
            monthLabel: "Entrées du journal de ce mois-ci\u{00A0}:",
            entriesLabel: "Entrées du journal\u{00A0}:",
            questionLabel: "Question\u{00A0}:",
            feel: [.tired: ["On dirait une journée très fatigante. Accorde-toi un peu de repos ce soir.", "Ça a l'air d'avoir été épuisant. Une soirée calme pourrait te faire du bien."], .stressed: ["Ça fait beaucoup d'un coup. Commencer par une seule petite chose pourrait t'aider.", "Tu sembles sous pression. Une courte pause pourrait t'aider à souffler."], .sad: ["Ça a l'air lourd. Prends soin de toi aujourd'hui.", "Ça semble difficile. C'est normal d'y aller doucement."], .good: ["On dirait un bon moment. Garde-le précieusement.", "Ça semble plus léger. Note peut-être ce qui t'a fait du bien."], .neutral: ["C'est bien que tu l'aies écrit.", "Ça vaut la peine de le remarquer."]],
            theme: [.tired: "Une semaine qui t'a demandé beaucoup d'énergie.", .stressed: "Une semaine sous pression.", .sad: "Une semaine difficile.", .good: "Une semaine avec de bons moments.", .neutral: "Une semaine en dents de scie."],
            energyHard: "Le moment le plus lourd semble être quand tu as écrit\u{00A0}: ",
            energyGood: "Le moment le plus léger semble être quand tu as écrit\u{00A0}: ",
            buildingSuffix: "Il y a là quelque chose qui peut grandir.",
            watchSuffix: "Garde un œil là-dessus.",
            boost: [.tired: "Prévois une soirée calme rien que pour toi.", .stressed: "Choisis une petite tâche que tu peux terminer aujourd'hui.", .sad: "Écris à quelqu'un en qui tu as confiance.", .good: "Refais ce qui t'a fait du bien cette semaine.", .neutral: "Prends cinq minutes pour quelque chose qui te fait du bien."],
            nextWeek: [.tired: "Protège ton sommeil et prévois des pauses.", .stressed: "Concentre-toi sur une seule chose importante par jour.", .sad: "Prends ton temps et continue d'écrire ce que tu ressens.", .good: "Continue ce qui a marché.", .neutral: "Observe ce qui te donne de l'énergie et ce qui t'en prend."],
            askPrefix: "Ce que tu as écrit de plus proche\u{00A0}:",
            monthImage: [.tired: "Une chandelle qui brûle par les deux bouts.", .stressed: "Une cocotte-minute prête à exploser.", .sad: "Un ciel gris qui ne s'est pas encore dégagé.", .good: "Une fenêtre qui s'ouvre sur la lumière du matin.", .neutral: "Une météo qui changeait sans cesse\u{00A0}: soleil, puis pluie, puis soleil."],
            monthTension: [.tired: "Entre tout ce qui réclame ton énergie et le repos dont tu as besoin.", .stressed: "Entre ce qu'on attend de toi et ce que tu peux porter.", .sad: "Entre l'envie d'avancer et le temps qu'il te faut pour le ressentir.", .good: "Entre profiter de ce qui est bon et te demander si ça va durer.", .neutral: "Entre les jours qui t'ont pris de l'énergie et ceux qui t'en ont redonné."],
            monthQuestion: [.tired: "Qu'est-ce que tu pourrais lâcher pour avoir plus d'énergie le mois prochain\u{00A0}?", .stressed: "De quelle tâche pourrais-tu te décharger le mois prochain\u{00A0}?", .sad: "Qui ou quoi pourrait te soutenir un peu plus le mois prochain\u{00A0}?", .good: "Qu'est-ce qui t'aiderait à garder davantage de tout ça le mois prochain\u{00A0}?", .neutral: "Qu'est-ce qui t'a donné de l'énergie ce mois-ci, et comment lui faire plus de place\u{00A0}?"],
            momentLead: "Le {date}, tu as écrit\u{00A0}: ",
            momentSuffix: "Ce genre de moment en dit long sur ton mois.",
            becomingSuffix: "Tu sembles apprendre à remarquer ce qui te fait du bien.",
            releaseSuffix: "Il est peut-être temps de t'y accrocher un peu moins.",
            releaseFallback: "Rien ce mois-ci ne semble demander à être lâché\u{00A0}; continue de remarquer ce qui te fait du bien.",
            pickFollowUp: "Recopie mot pour mot la partie de l'entrée du journal sur laquelle la personne aurait le plus envie d'écrire davantage : un sentiment, une inquiétude ou quelque chose qui lui est arrivé. Écris seulement cette partie.",
            partsLabel: "Parties de l'entrée\u{00A0}:",
            followUpQuestion: ["Qu'est-ce qui se cache derrière {quote}\u{00A0}?", "Tu veux en dire plus sur {quote}\u{00A0}?"],
            monthImageMore: [.tired: ["Un téléphone à deux pour cent qui sonne encore.", "Une longue route sans aire de repos."], .stressed: ["Un bureau enseveli sous les papiers.", "Une bouilloire qui n'arrête pas de siffler."], .sad: ["Une chambre aux rideaux encore tirés.", "Une chanson qui joue doucement dans une autre pièce."], .good: ["Un jardin qui commence à pousser.", "Un chemin de plus en plus facile à suivre."], .neutral: ["Une marée qui monte et descend.", "Une rue animée avec un coin calme."]],
            monthTensionMore: [.tired: ["Entre suivre le rythme de tout et trouver le temps de récupérer.", "Entre ce que tu tiens à bout de bras et ce que tu aurais besoin de poser."], .stressed: ["Entre la pression de ce qui est dû et le rythme que tu peux tenir.", "Entre tout tenir ensemble et demander de l'aide."], .sad: ["Entre continuer comme d'habitude et faire de la place à ce que tu ressens.", "Entre ce qui pèse et ce qui te porte encore."], .good: ["Entre profiter de cette période et préparer la suite.", "Entre les belles choses qui grandissent et le temps qu'il leur faut."], .neutral: ["Entre les jours calmes et ceux qui t'ont tiré dans tous les sens.", "Entre ce que tu gères et ce dont tu aimerais davantage."]],
            monthQuestionMore: [.tired: ["À quoi pourrais-tu dire non le mois prochain\u{00A0}?", "Quels moments de repos t'ont fait du bien ce mois-ci, et comment en avoir plus\u{00A0}?"], .stressed: ["Qu'est-ce qui rendrait le mois prochain un peu plus léger\u{00A0}?", "À qui pourrais-tu demander de l'aide pour une chose le mois prochain\u{00A0}?"], .sad: ["Quelle petite chose pourrais-tu faire pour toi le mois prochain\u{00A0}?", "De qui aimerais-tu te rapprocher le mois prochain\u{00A0}?"], .good: ["Qu'est-ce qui a rendu ce mois agréable, et comment le préserver\u{00A0}?", "Qu'est-ce que tu veux continuer à faire le mois prochain\u{00A0}?"], .neutral: ["De quels jours de ce mois aimerais-tu en avoir plus\u{00A0}?", "Qu'aimerais-tu que le mois prochain t'apporte\u{00A0}?"]],
            momentSuffixMore: ["Ce moment semble être resté avec toi.", "De petits moments comme celui-là peuvent changer tout un mois."],
            releaseSuffixMore: ["Tu n'as peut-être pas à porter ça sans aide.", "Une partie de tout ça peut peut-être être posée le mois prochain."]
        ),
        "it": GroundedLocale(
            open: "“",
            close: "”",
            joiner: " ",
            youWrote: "Hai scritto: ",
            moodWord: [.tired: "esausta", .stressed: "stressata", .sad: "triste", .good: "bene"],
            pickNudge: "Copia parola per parola la frase della voce del diario che spiega meglio perché la persona si è sentita {mood}. Scrivi solo quella frase.",
            pickNeutral: "Copia parola per parola la frase della voce del diario che mostra la cosa più importante della giornata. Scrivi solo quella frase.",
            pickDigest: "Copia parola per parola tre frasi dalle voci del diario, ognuna su una riga: prima la frase che mostra quando la persona sembrava più esausta, poi una frase su qualcosa di buono che sta crescendo, poi una frase su qualcosa che potrebbe pesarle. Scrivi solo queste tre frasi.",
            pickAsk: "Copia parola per parola la frase (o al massimo due frasi) delle voci del diario che rispondono meglio alla domanda, ognuna su una riga. Scrivi solo quelle frasi.",
            pickMonthly: "Copia parola per parola tre frasi dalle voci del diario, ognuna su una riga: prima una frase su un momento che ha cambiato qualcosa questo mese, poi una frase piena di speranza, poi una frase pesante. Scrivi solo queste tre frasi.",
            entryLabel: "Voce del diario:",
            weekLabel: "Voci del diario di questa settimana:",
            monthLabel: "Voci del diario di questo mese:",
            entriesLabel: "Voci del diario:",
            questionLabel: "Domanda:",
            feel: [.tired: ["Sembra una giornata che ti ha tolto tante energie. Stasera concediti un po' di riposo.", "Dev'essere stata una giornata faticosa. Una serata tranquilla potrebbe farti bene."], .stressed: ["Sembrano tante cose tutte insieme. Magari inizia da una sola piccola cosa.", "Sembra che ci sia parecchia pressione. Una breve pausa potrebbe aiutarti a riprendere fiato."], .sad: ["Sembra pesante. Oggi trattati con gentilezza.", "Sembra un momento difficile. Va bene prendersela con calma."], .good: ["Sembra un bel momento. Vale la pena tenerlo a mente.", "Sembra che ci sia stata un po' di leggerezza. Forse vale la pena notare cosa ti ha aiutato."], .neutral: ["È bello che tu l'abbia scritto.", "Vale la pena notarlo."]],
            theme: [.tired: "Una settimana che ti ha chiesto molte energie.", .stressed: "Una settimana con molta pressione.", .sad: "Una settimana difficile.", .good: "Una settimana con bei momenti.", .neutral: "Una settimana di alti e bassi."],
            energyHard: "Il momento più pesante sembra essere stato quando hai scritto: ",
            energyGood: "Il momento più leggero sembra essere stato quando hai scritto: ",
            buildingSuffix: "Qui c'è qualcosa che può crescere.",
            watchSuffix: "Vale la pena tenerlo d'occhio.",
            boost: [.tired: "Tieni libera una serata tranquilla solo per te.", .stressed: "Scegli un piccolo compito da finire oggi.", .sad: "Scrivi a qualcuno di cui ti fidi.", .good: "Fai più spesso ciò che ti ha fatto bene questa settimana.", .neutral: "Prenditi cinque minuti per qualcosa che ti fa bene."],
            nextWeek: [.tired: "Proteggi il sonno e prevedi delle pause.", .stressed: "Concentrati su una sola cosa importante al giorno.", .sad: "Prenditi il tuo tempo e continua a scrivere come stai.", .good: "Ripeti ciò che ha funzionato.", .neutral: "Nota cosa ti dà energia e cosa te la toglie."],
            askPrefix: "Le cose più vicine che hai scritto:",
            monthImage: [.tired: "Una candela che brucia da entrambe le estremità.", .stressed: "Una pentola a pressione pronta a scoppiare.", .sad: "Un cielo grigio che non si è ancora rasserenato.", .good: "Una finestra che si apre sulla luce del mattino.", .neutral: "Un tempo che cambiava di continuo: sole, poi pioggia, poi di nuovo sole."],
            monthTension: [.tired: "Tra tutto ciò che ti chiede energia e il riposo di cui hai bisogno.", .stressed: "Tra ciò che ci si aspetta da te e ciò che riesci a reggere.", .sad: "Tra la voglia di andare avanti e il tempo che ti serve per elaborarlo.", .good: "Tra il goderti ciò che va bene e il chiederti se durerà.", .neutral: "Tra i giorni che ti hanno tolto energia e quelli che te l'hanno restituita."],
            monthQuestion: [.tired: "Cosa potresti lasciar andare per avere più energia il mese prossimo?", .stressed: "Di quale impegno potresti liberarti il mese prossimo?", .sad: "Chi o cosa potrebbe sostenerti un po' di più il mese prossimo?", .good: "Cosa ti aiuterebbe a far durare tutto questo anche il mese prossimo?", .neutral: "Cosa ti ha dato energia questo mese, e come potresti dargli più spazio?"],
            momentLead: "Il {date} hai scritto: ",
            momentSuffix: "Momenti così dicono molto del tuo mese.",
            becomingSuffix: "Sembra che tu stia imparando a notare ciò che ti fa bene.",
            releaseSuffix: "Forse è il momento di tenerlo un po' meno stretto.",
            releaseFallback: "Niente di questo mese sembra chiedere di essere lasciato andare; continua a notare ciò che ti fa bene.",
            pickFollowUp: "Copia parola per parola la parte della voce del diario su cui la persona vorrebbe scrivere di più: un sentimento, una preoccupazione o qualcosa che le è successo. Scrivi solo quella parte.",
            partsLabel: "Parti della voce:",
            followUpQuestion: ["Cosa c'è dietro {quote}?", "Ti va di scrivere di più su {quote}?"],
            monthImageMore: [.tired: ["Un telefono al due per cento che continua a squillare.", "Una lunga strada senza un'area di sosta."], .stressed: ["Una scrivania sommersa dalle carte.", "Un bollitore che non smette di fischiare."], .sad: ["Una stanza con le tende ancora tirate.", "Una canzone che suona piano in un'altra stanza."], .good: ["Un giardino che inizia a germogliare.", "Un sentiero sempre più facile da percorrere."], .neutral: ["Una marea che sale e scende.", "Una strada affollata con un angolo tranquillo."]],
            monthTensionMore: [.tired: ["Tra stare dietro a tutto e trovare il tempo per riprenderti.", "Tra ciò che porti avanti a fatica e ciò che avresti bisogno di posare."], .stressed: ["Tra la pressione delle scadenze e il ritmo che riesci a tenere.", "Tra tenere tutto insieme e chiedere aiuto."], .sad: ["Tra andare avanti come sempre e fare spazio a ciò che senti.", "Tra ciò che pesa e ciò che ancora ti sostiene."], .good: ["Tra il goderti questo periodo e il pensare a cosa verrà.", "Tra le cose belle che crescono e il tempo che serve loro."], .neutral: ["Tra i giorni tranquilli e quelli che ti hanno tirato da ogni parte.", "Tra ciò che riesci a gestire e ciò di cui vorresti di più."]],
            monthQuestionMore: [.tired: ["A cosa potresti dire di no il mese prossimo?", "Quali momenti di riposo ti hanno fatto bene questo mese, e come averne di più?"], .stressed: ["Cosa renderebbe il mese prossimo anche solo un po' più leggero?", "A chi potresti chiedere aiuto per una cosa il mese prossimo?"], .sad: ["Quale piccola cosa potresti fare per te il mese prossimo?", "Con chi vorresti avere più contatto il mese prossimo?"], .good: ["Cosa ha reso buono questo mese, e come potresti proteggerlo?", "Cosa vuoi continuare a fare il mese prossimo?"], .neutral: ["Di quali giorni di questo mese vorresti averne di più?", "Cosa vorresti che portasse il mese prossimo?"]],
            momentSuffixMore: ["Sembra che quel momento ti sia rimasto dentro.", "Piccoli momenti così possono cambiare un mese intero."],
            releaseSuffixMore: ["Forse non devi portare tutto questo senza aiuto.", "Forse una parte di questo può restare indietro il mese prossimo."]
        ),
        "pt": GroundedLocale(
            open: "“",
            close: "”",
            joiner: " ",
            youWrote: "Você escreveu: ",
            moodWord: [.tired: "exausta", .stressed: "estressada", .sad: "triste", .good: "bem"],
            pickNudge: "Copie palavra por palavra a frase da entrada do diário que melhor explica por que a pessoa se sentiu {mood}. Escreva só essa frase.",
            pickNeutral: "Copie palavra por palavra a frase da entrada do diário que mostra o mais importante do dia. Escreva só essa frase.",
            pickDigest: "Copie palavra por palavra três frases das entradas do diário, cada uma em sua própria linha: primeiro a frase que mostra quando a pessoa parecia mais exausta, depois uma frase sobre algo bom que está crescendo, depois uma frase sobre algo que pode estar pesando. Escreva só essas três frases.",
            pickAsk: "Copie palavra por palavra a frase (ou no máximo duas frases) das entradas do diário que melhor respondem à pergunta, cada uma em sua própria linha. Escreva só essas frases.",
            pickMonthly: "Copie palavra por palavra três frases das entradas do diário, cada uma em sua própria linha: primeiro uma frase sobre um momento que mudou algo neste mês, depois uma frase esperançosa, depois uma frase pesada. Escreva só essas três frases.",
            entryLabel: "Entrada do diário:",
            weekLabel: "Entradas do diário desta semana:",
            monthLabel: "Entradas do diário deste mês:",
            entriesLabel: "Entradas do diário:",
            questionLabel: "Pergunta:",
            feel: [.tired: ["Parece um dia que tirou muita energia de você. Hoje à noite, se dê um descanso.", "Parece ter sido cansativo. Uma noite tranquila pode te fazer bem."], .stressed: ["Parece muita coisa ao mesmo tempo. Talvez ajude começar por uma coisa pequena.", "Parece que há bastante pressão. Uma pausa curta pode te ajudar a respirar."], .sad: ["Parece pesado. Seja gentil com você hoje.", "Parece um momento difícil. Tudo bem ir devagar."], .good: ["Parece um bom momento. Guarde isso com carinho.", "Parece que houve um pouco de leveza. Talvez valha a pena notar o que ajudou."], .neutral: ["Que bom que você escreveu isso.", "Vale a pena notar isso."]],
            theme: [.tired: "Uma semana que pediu muita energia.", .stressed: "Uma semana com muita pressão.", .sad: "Uma semana difícil.", .good: "Uma semana com bons momentos.", .neutral: "Uma semana de altos e baixos."],
            energyHard: "O momento mais pesado parece ter sido quando você escreveu: ",
            energyGood: "O momento mais leve parece ter sido quando você escreveu: ",
            buildingSuffix: "Há algo aí que pode crescer.",
            watchSuffix: "Vale a pena ficar de olho nisso.",
            boost: [.tired: "Reserve uma noite tranquila só para você.", .stressed: "Escolha uma tarefa pequena para terminar hoje.", .sad: "Mande uma mensagem para alguém de confiança.", .good: "Faça mais do que te fez bem esta semana.", .neutral: "Tire cinco minutos para algo que te faça bem."],
            nextWeek: [.tired: "Proteja seu sono e faça pausas.", .stressed: "Foque em uma só coisa importante por dia.", .sad: "Vá com calma e continue escrevendo sobre como você se sente.", .good: "Repita o que funcionou.", .neutral: "Repare no que te dá energia e no que te tira energia."],
            askPrefix: "O mais próximo que você escreveu:",
            monthImage: [.tired: "Uma vela queimando pelas duas pontas.", .stressed: "Uma chaleira quase fervendo.", .sad: "Um céu cinzento que ainda não abriu.", .good: "Uma janela se abrindo para a luz da manhã.", .neutral: "Um tempo que não parava de mudar: sol, depois chuva, depois sol de novo."],
            monthTension: [.tired: "Entre tudo o que pede sua energia e o descanso de que você precisa.", .stressed: "Entre o que esperam de você e o que você consegue carregar.", .sad: "Entre a vontade de seguir em frente e o tempo de que você precisa para sentir isso.", .good: "Entre aproveitar o que é bom e se perguntar se vai durar.", .neutral: "Entre os dias que tiraram sua energia e os que a devolveram."],
            monthQuestion: [.tired: "O que você poderia deixar de lado para ter mais energia no próximo mês?", .stressed: "Que peso você poderia tirar das costas no próximo mês?", .sad: "Quem ou o que poderia apoiar você um pouco mais no próximo mês?", .good: "O que ajudaria você a manter mais disso no próximo mês?", .neutral: "O que te deu energia este mês, e como você poderia abrir mais espaço para isso?"],
            momentLead: "Em {date}, você escreveu: ",
            momentSuffix: "Momentos assim dizem muito sobre o seu mês.",
            becomingSuffix: "Parece que você está aprendendo a perceber o que faz bem a você.",
            releaseSuffix: "Talvez seja hora de não se agarrar tanto a isso.",
            releaseFallback: "Nada neste mês parece pedir para ser deixado de lado; continue percebendo o que faz bem a você.",
            pickFollowUp: "Copie palavra por palavra a parte da entrada do diário sobre a qual a pessoa mais gostaria de escrever: um sentimento, uma preocupação ou algo que aconteceu com ela. Escreva só essa parte.",
            partsLabel: "Partes da entrada:",
            followUpQuestion: ["O que está por trás de {quote}?", "Quer escrever mais sobre {quote}?"],
            monthImageMore: [.tired: ["Um celular com dois por cento de bateria, ainda tocando.", "Uma estrada longa sem nenhum lugar para parar."], .stressed: ["Uma mesa soterrada de papéis.", "Uma chaleira que não para de apitar."], .sad: ["Um quarto com as cortinas ainda fechadas.", "Uma música tocando baixinho em outro cômodo."], .good: ["Um jardim começando a brotar.", "Um caminho cada vez mais fácil de seguir."], .neutral: ["Uma maré que sobe e desce.", "Uma rua movimentada com um cantinho tranquilo."]],
            monthTensionMore: [.tired: ["Entre dar conta de tudo e encontrar tempo para se recuperar.", "Entre o que você leva no braço e o que precisaria deixar de lado."], .stressed: ["Entre a pressão dos prazos e o ritmo que você consegue manter.", "Entre segurar tudo e pedir ajuda."], .sad: ["Entre seguir como sempre e abrir espaço para o que você sente.", "Entre o que pesa e o que ainda te sustenta."], .good: ["Entre aproveitar esta fase e planejar o que vem depois.", "Entre as coisas boas que crescem e o tempo de que elas precisam."], .neutral: ["Entre os dias tranquilos e os que puxaram você para todos os lados.", "Entre o que você dá conta e aquilo de que gostaria de ter mais."]],
            monthQuestionMore: [.tired: ["Para o que você poderia dizer não no próximo mês?", "Que momentos de descanso fizeram bem a você este mês, e como ter mais deles?"], .stressed: ["O que deixaria o próximo mês um pouquinho mais leve?", "A quem você poderia pedir ajuda com uma coisa no próximo mês?"], .sad: ["Que coisa pequena você poderia fazer por você no próximo mês?", "De quem você gostaria de estar mais perto no próximo mês?"], .good: ["O que fez este mês ser bom, e como você poderia proteger isso?", "O que você quer continuar fazendo no próximo mês?"], .neutral: ["De quais dias deste mês você gostaria de ter mais?", "O que você gostaria que o próximo mês trouxesse?"]],
            momentSuffixMore: ["Esse momento parece ter ficado com você.", "Pequenos momentos assim podem mudar um mês inteiro."],
            releaseSuffixMore: ["Talvez você não precise carregar isso sem ajuda.", "Talvez parte disso possa ficar para trás no próximo mês."]
        ),
        "ru": GroundedLocale(
            open: "«",
            close: "»",
            joiner: " ",
            youWrote: "Ты пишешь: ",
            moodWord: [.tired: "измотанным", .stressed: "напряжённым", .sad: "грустным", .good: "хорошо"],
            pickNudge: "Перепиши слово в слово предложение из записи в дневнике, которое лучше всего объясняет, почему человек чувствовал себя {mood}. Выведи только это предложение.",
            pickNeutral: "Перепиши слово в слово предложение из записи в дневнике, которое показывает самое важное за день. Выведи только это предложение.",
            pickDigest: "Перепиши слово в слово три предложения из записей в дневнике, каждое на отдельной строке: сначала предложение, показывающее, когда человек казался самым измотанным, затем предложение о чём-то хорошем, что растёт, затем предложение о том, что может его тяготить. Выведи только эти три предложения.",
            pickAsk: "Перепиши слово в слово одно предложение (или не больше двух) из записей в дневнике, которые лучше всего отвечают на вопрос, каждое на отдельной строке. Выведи только эти предложения.",
            pickMonthly: "Перепиши слово в слово три предложения из записей в дневнике, каждое на отдельной строке: сначала предложение о моменте, который что-то изменил в этом месяце, затем предложение с надеждой, затем тяжёлое предложение. Выведи только эти три предложения.",
            entryLabel: "Запись в дневнике:",
            weekLabel: "Записи в дневнике за эту неделю:",
            monthLabel: "Записи в дневнике за этот месяц:",
            entriesLabel: "Записи в дневнике:",
            questionLabel: "Вопрос:",
            feel: [.tired: ["Похоже, этот день забрал много сил. Позволь себе вечером отдохнуть.", "Кажется, это было изматывающе. Спокойный вечер может помочь."], .stressed: ["Похоже, всего слишком много сразу. Возможно, стоит начать с одного небольшого дела.", "Кажется, сейчас много напряжения. Короткая пауза может помочь выдохнуть."], .sad: ["Похоже, это тяжело. Будь сегодня бережнее к себе.", "Похоже, сейчас непросто. Можно никуда не спешить."], .good: ["Кажется, это был хороший момент. Его стоит запомнить.", "Похоже, стало немного легче. Возможно, стоит заметить, что помогло."], .neutral: ["Хорошо, что ты это записываешь.", "Это стоит заметить."]],
            theme: [.tired: "Неделя, которая потребовала много сил.", .stressed: "Напряжённая неделя.", .sad: "Тяжёлая неделя.", .good: "Неделя с хорошими моментами.", .neutral: "Неделя со взлётами и падениями."],
            energyHard: "Судя по записям, тяжелее всего было здесь: ",
            energyGood: "Судя по записям, легче всего было здесь: ",
            buildingSuffix: "Из этого может что-то вырасти.",
            watchSuffix: "За этим стоит последить.",
            boost: [.tired: "Выдели спокойный вечер только для себя.", .stressed: "Выбери одно небольшое дело, которое можно закончить сегодня.", .sad: "Напиши тому, кому доверяешь.", .good: "Делай больше того, что радовало тебя на этой неделе.", .neutral: "Удели пять минут тому, что тебе приятно."],
            nextWeek: [.tired: "Береги сон и планируй паузы.", .stressed: "Сосредоточься на одном важном деле в день.", .sad: "Не торопи себя и продолжай записывать, что чувствуешь.", .good: "Повтори то, что сработало.", .neutral: "Замечай, что даёт силы, а что их забирает."],
            askPrefix: "Самое близкое в твоих записях:",
            monthImage: [.tired: "Свеча, горящая с двух концов.", .stressed: "Чайник, который вот-вот закипит.", .sad: "Серое небо, которое ещё не прояснилось.", .good: "Окно, открытое навстречу утреннему свету.", .neutral: "Погода, которая всё время менялась: солнце, потом дождь, потом снова солнце."],
            monthTension: [.tired: "Между всем, что требует твоих сил, и отдыхом, который тебе нужен.", .stressed: "Между тем, чего от тебя ждут, и тем, что ты можешь вынести.", .sad: "Между желанием двигаться дальше и временем, которое нужно, чтобы это прожить.", .good: "Между радостью от хорошего и вопросом, надолго ли это.", .neutral: "Между днями, которые забирали силы, и теми, что их возвращали."],
            monthQuestion: [.tired: "От чего можно было бы отказаться, чтобы в следующем месяце было больше сил?", .stressed: "Какую одну задачу можно было бы снять с себя в следующем месяце?", .sad: "Кто или что могло бы поддержать тебя чуть больше в следующем месяце?", .good: "Что помогло бы тебе сохранить больше этого в следующем месяце?", .neutral: "Что давало тебе силы в этом месяце и как освободить для этого больше места?"],
            momentLead: "Из записи от {date}: ",
            momentSuffix: "Такие моменты многое говорят о твоём месяце.",
            becomingSuffix: "Похоже, ты учишься замечать, что тебе помогает.",
            releaseSuffix: "Может быть, пора перестать так крепко держаться за это.",
            releaseFallback: "Похоже, в этом месяце нет ничего, что нужно отпустить, — продолжай замечать, что тебе помогает.",
            pickFollowUp: "Перепиши слово в слово ту часть записи в дневнике, о которой человеку больше всего хотелось бы написать подробнее: чувство, тревогу или то, что с ним случилось. Выведи только эту часть.",
            partsLabel: "Части записи:",
            followUpQuestion: ["Что стоит за {quote}?", "Можешь рассказать подробнее про {quote}?"],
            monthImageMore: [.tired: ["Телефон на двух процентах, который всё ещё звонит.", "Длинная дорога без единой остановки."], .stressed: ["Стол, заваленный бумагами.", "Чайник, который никак не перестаёт свистеть."], .sad: ["Комната с всё ещё задёрнутыми шторами.", "Песня, тихо звучащая в другой комнате."], .good: ["Сад, в котором начинают появляться всходы.", "Дорога, по которой идти становилось всё легче."], .neutral: ["Прилив и отлив.", "Шумная улица с одним тихим уголком."]],
            monthTensionMore: [.tired: ["Между тем, чтобы всё успевать, и временем, чтобы восстановиться.", "Между тем, что ты тянешь через силу, и тем, что пора бы отложить."], .stressed: ["Между давлением сроков и темпом, который ты можешь выдержать.", "Между тем, чтобы держать всё на себе, и просьбой о помощи."], .sad: ["Между тем, чтобы жить как обычно, и местом для того, что ты чувствуешь.", "Между тем, что тяготит, и тем, что ещё держит тебя."], .good: ["Между радостью от этого периода и мыслями о том, что дальше.", "Между хорошим, что растёт, и временем, которое ему нужно."], .neutral: ["Между спокойными днями и теми, что тянули тебя в разные стороны.", "Между тем, с чем ты справляешься, и тем, чего хотелось бы больше."]],
            monthQuestionMore: [.tired: ["Чему можно было бы сказать «нет» в следующем месяце?", "Какие моменты отдыха в этом месяце помогли тебе, и как сделать их больше?"], .stressed: ["Что сделало бы следующий месяц хоть немного легче?", "Кого можно было бы попросить о помощи с одним делом в следующем месяце?"], .sad: ["Что маленькое можно сделать для себя в следующем месяце?", "С кем хотелось бы быть ближе в следующем месяце?"], .good: ["Что сделало этот месяц хорошим и как это сберечь?", "Что хочется продолжать делать в следующем месяце?"], .neutral: ["Каких дней из этого месяца хотелось бы больше?", "Чего ты ждёшь от следующего месяца?"]],
            momentSuffixMore: ["Похоже, этот момент остался с тобой.", "Такие маленькие моменты могут изменить целый месяц."],
            releaseSuffixMore: ["Может быть, это не нужно нести в одиночку.", "Может быть, что-то из этого можно оставить позади в следующем месяце."]
        ),
        "ja": GroundedLocale(
            open: "「",
            close: "」",
            joiner: "",
            youWrote: "こう書いていましたね：",
            moodWord: [.tired: "疲れ切っていた", .stressed: "ストレスを感じていた", .sad: "悲しかった", .good: "気分がよかった"],
            pickNudge: "次の日記から、その人がなぜ{mood}のかをいちばんよく表している一文を、そのまま書き写してください。その一文だけを出力してください。",
            pickNeutral: "次の日記から、その日いちばん大事なことを表す一文をそのまま書き写してください。その一文だけを出力してください。",
            pickDigest: "次の日記から、三つの文をそのまま書き写してください。それぞれ別の行に：まず、その人がいちばん疲れていたように見える文、次に、何かよいことが育っている文、最後に、その人の負担になっていそうな文。その三つの文だけを出力してください。",
            pickAsk: "次の日記から、質問にいちばんよく答えている文を一つ（多くても二つ）、そのまま書き写してください。一文ずつ別の行に。その文だけを出力してください。",
            pickMonthly: "次の日記から、三つの文をそのまま書き写してください。それぞれ別の行に：まず、今月何かが変わった瞬間を表す文、次に、希望が感じられる文、最後に、重さが感じられる文。その三つの文だけを出力してください。",
            entryLabel: "日記：",
            weekLabel: "今週の日記：",
            monthLabel: "今月の日記：",
            entriesLabel: "日記：",
            questionLabel: "質問：",
            feel: [.tired: ["とても疲れた一日だったようですね。今夜はゆっくり休んでください。", "かなりお疲れのようですね。今夜は静かに過ごすといいかもしれません。"], .stressed: ["いろいろなことが一度に重なっているようですね。まず小さなことを一つだけ片づけてみてはどうでしょう。", "プレッシャーが大きそうです。少し休憩をとると楽になるかもしれません。"], .sad: ["つらい時間だったようですね。今日は自分にやさしくしてください。", "気持ちが沈んでいるようですね。ゆっくりで大丈夫ですよ。"], .good: ["いい時間だったようですね。その気持ちを大切にしてください。", "少し心が軽くなったようですね。何が助けになったのか、覚えておくといいかもしれません。"], .neutral: ["書き留めておけてよかったですね。", "心に留めておきたいことですね。"]],
            theme: [.tired: "たくさんのエネルギーを使った一週間。", .stressed: "プレッシャーの多い一週間。", .sad: "つらい一週間。", .good: "いいこともあった一週間。", .neutral: "浮き沈みのあった一週間。"],
            energyHard: "いちばん大変そうだったのは、こう書いたときです：",
            energyGood: "いちばん軽やかだったのは、こう書いたときです：",
            buildingSuffix: "――ここから育っていくものがありそうです。",
            watchSuffix: "――ここは少し気にかけておきましょう。",
            boost: [.tired: "自分のためだけの静かな夜を、一日つくってみてください。", .stressed: "今日終わらせられる小さなことを一つ選んでみてください。", .sad: "信頼できる人に連絡してみてください。", .good: "今週よかったことを、もう少し続けてみてください。", .neutral: "自分をいたわる時間を五分とってみてください。"],
            nextWeek: [.tired: "睡眠を守って、休憩を予定に入れましょう。", .stressed: "一日ひとつの大事なことに集中しましょう。", .sad: "無理せず、気持ちを書き続けましょう。", .good: "うまくいったことを繰り返しましょう。", .neutral: "何が元気をくれて、何がそれを奪うのか、意識してみましょう。"],
            askPrefix: "いちばん近いのは、あなたが書いたこの言葉です：",
            monthImage: [.tired: "両端から燃えているろうそく。", .stressed: "今にも沸騰しそうなやかん。", .sad: "まだ晴れない灰色の空。", .good: "朝の光に向かって開く窓。", .neutral: "晴れたり雨が降ったり、めまぐるしく変わる天気。"],
            monthTension: [.tired: "エネルギーを求めてくるすべてのことと、必要な休息とのあいだ。", .stressed: "期待されていることと、自分が抱えきれることとのあいだ。", .sad: "前に進みたい気持ちと、それを感じきるための時間とのあいだ。", .good: "いいことを楽しむ気持ちと、それが続くのかという思いとのあいだ。", .neutral: "エネルギーを奪われた日々と、取り戻せた日々とのあいだ。"],
            monthQuestion: [.tired: "来月もっと元気でいるために、手放せることは何でしょうか？", .stressed: "来月、抱えていることを一つ減らすとしたら何でしょうか？", .sad: "来月、もう少し支えになってくれそうな人やものはありますか？", .good: "来月もこの感じを続けるために、何が助けになるでしょうか？", .neutral: "今月、元気をくれたものは何でしたか？それをもっと増やすには、どうしたらいいでしょう？"],
            momentLead: "{date}には、こう書いていました：",
            momentSuffix: "――こうした瞬間が、今月をよく表しています。",
            becomingSuffix: "――何が自分の助けになるかに気づける人になりつつあるようです。",
            releaseSuffix: "――これを、そろそろ少し手放してもいいのかもしれません。",
            releaseFallback: "今月は、手放すべきものは見当たりません。何が助けになるかに、引き続き気づいていきましょう。",
            pickFollowUp: "この日記の中から、書いた人がいちばん詳しく書きたいと思いそうな部分（気持ち、心配ごと、または起きた出来事）をそのまま書き写してください。その部分だけを出力してください。",
            partsLabel: "日記の各部分：",
            followUpQuestion: ["{quote}の奥には、どんな気持ちがありますか？", "{quote}について、もう少し書いてみませんか？"],
            monthImageMore: [.tired: ["残り2%なのに鳴り続けるスマホ。", "休憩所のない長い道。"], .stressed: ["書類に埋もれた机。", "鳴りやまないやかん。"], .sad: ["カーテンが閉じたままの部屋。", "隣の部屋で静かに流れる歌。"], .good: ["芽が出はじめた庭。", "だんだん歩きやすくなっていく道。"], .neutral: ["満ち引きを繰り返す潮。", "にぎやかな通りの、静かな一角。"]],
            monthTensionMore: [.tired: ["すべてについていくことと、回復する時間を見つけることとのあいだ。", "無理して続けていることと、手放したほうがいいこととのあいだ。"], .stressed: ["締め切りのプレッシャーと、保てるペースとのあいだ。", "すべてを一人で支えることと、助けを求めることとのあいだ。"], .sad: ["いつもどおりに過ごすことと、自分の気持ちに場所をつくることとのあいだ。", "重く感じるものと、まだ支えてくれているものとのあいだ。"], .good: ["この時期を楽しむことと、次のことを考えることとのあいだ。", "育っているいいことと、それに必要な時間とのあいだ。"], .neutral: ["穏やかな日々と、あちこちに引っぱられた日々とのあいだ。", "こなせていることと、もっと増やしたいこととのあいだ。"]],
            monthQuestionMore: [.tired: ["来月、断ってもいいことは何でしょうか？", "今月いちばん休めたのはいつでしたか？それを増やすにはどうしたらいいでしょう？"], .stressed: ["来月を少しでも軽くしてくれるものは何でしょうか？", "来月、一つのことで助けを頼めそうな人はいますか？"], .sad: ["来月、自分のためにできる小さなことは何でしょうか？", "来月、もっと近くにいたい人は誰ですか？"], .good: ["今月をいい月にしたのは何でしたか？それをどう守れるでしょう？", "来月も続けたいことは何ですか？"], .neutral: ["今月のどんな日を、もっと増やしたいですか？", "来月はどんな月になってほしいですか？"]],
            momentSuffixMore: ["――その瞬間は、今も心に残っているようです。", "――こんな小さな瞬間が、ひと月を変えることもあります。"],
            releaseSuffixMore: ["――これは一人で抱えなくてもいいのかもしれません。", "――来月は、このうちの少しを置いていけるかもしれません。"]
        ),
        "ko": GroundedLocale(
            open: "“",
            close: "”",
            joiner: " ",
            youWrote: "이렇게 썼어요: ",
            moodWord: [.tired: "지쳤는지", .stressed: "스트레스를 받았는지", .sad: "슬펐는지", .good: "기분이 좋았는지"],
            pickNudge: "아래 일기에서 이 사람이 왜 {mood}를 가장 잘 보여 주는 문장을 그대로 옮겨 적어 주세요. 그 문장만 출력하세요.",
            pickNeutral: "아래 일기에서 그날 가장 중요한 일을 보여 주는 문장을 그대로 옮겨 적어 주세요. 그 문장만 출력하세요.",
            pickDigest: "아래 일기에서 세 문장을 그대로 옮겨 적어 주세요. 각 문장은 한 줄씩: 먼저 이 사람이 가장 지쳐 보였던 문장, 다음으로 좋은 일이 자라고 있는 문장, 마지막으로 이 사람에게 부담이 될 수 있는 문장. 그 세 문장만 출력하세요.",
            pickAsk: "아래 일기에서 질문에 가장 잘 답하는 문장 하나(많아야 두 개)를 그대로 옮겨 적어 주세요. 한 줄에 한 문장씩. 그 문장만 출력하세요.",
            pickMonthly: "아래 일기에서 세 문장을 그대로 옮겨 적어 주세요. 각 문장은 한 줄씩: 먼저 이번 달 무언가를 바꾼 순간에 관한 문장, 다음으로 희망이 느껴지는 문장, 마지막으로 무거운 문장. 그 세 문장만 출력하세요.",
            entryLabel: "일기:",
            weekLabel: "이번 주 일기:",
            monthLabel: "이번 달 일기:",
            entriesLabel: "일기:",
            questionLabel: "질문:",
            feel: [.tired: ["많이 지친 하루였던 것 같아요. 오늘 밤은 푹 쉬어요.", "꽤 힘들었던 것 같아요. 조용히 쉬는 저녁이 도움이 될 거예요."], .stressed: ["한꺼번에 많은 일이 겹친 것 같아요. 작은 일 하나부터 시작해 보면 어떨까요?", "부담이 큰 것 같아요. 잠깐 쉬어 가면 숨 돌리는 데 도움이 될 거예요."], .sad: ["마음이 무거웠던 것 같아요. 오늘은 스스로에게 다정하게 대해 주세요.", "마음이 많이 가라앉은 것 같아요. 천천히 가도 괜찮아요."], .good: ["좋은 순간이었던 것 같아요. 잘 간직해 두세요.", "마음이 조금 가벼워진 것 같아요. 무엇이 도움이 됐는지 기억해 두면 좋겠어요."], .neutral: ["적어 두길 잘했어요.", "눈여겨볼 만한 일이에요."]],
            theme: [.tired: "힘을 많이 쓴 한 주.", .stressed: "부담이 많았던 한 주.", .sad: "힘든 한 주.", .good: "좋은 순간들이 있었던 한 주.", .neutral: "기복이 있었던 한 주."],
            energyHard: "가장 힘들어 보였던 건 이렇게 썼을 때예요: ",
            energyGood: "가장 가벼워 보였던 건 이렇게 썼을 때예요: ",
            buildingSuffix: "여기서 자라날 무언가가 있어 보여요.",
            watchSuffix: "이 부분은 조금 지켜봐 주세요.",
            boost: [.tired: "하루 저녁은 나만을 위한 조용한 시간으로 비워 두세요.", .stressed: "오늘 끝낼 수 있는 작은 일 하나를 골라 보세요.", .sad: "믿을 수 있는 사람에게 연락해 보세요.", .good: "이번 주에 좋았던 일을 조금 더 해 보세요.", .neutral: "나를 위한 5분을 가져 보세요."],
            nextWeek: [.tired: "잠을 지키고 쉬는 시간을 계획해 보세요.", .stressed: "하루에 중요한 일 하나에만 집중해 보세요.", .sad: "서두르지 말고 마음을 계속 적어 보세요.", .good: "효과가 있었던 방법을 계속 이어 가세요.", .neutral: "무엇이 힘을 주고 무엇이 힘을 빼는지 살펴보세요."],
            askPrefix: "가장 가까운 건 이렇게 쓴 내용이에요:",
            monthImage: [.tired: "양쪽 끝에서 타들어 가는 초.", .stressed: "곧 끓어오를 것 같은 주전자.", .sad: "아직 개지 않은 잿빛 하늘.", .good: "아침 햇살을 향해 열리는 창문.", .neutral: "해가 났다가 비가 왔다가, 계속 바뀌는 날씨."],
            monthTension: [.tired: "에너지를 요구하는 모든 일과 지금 필요한 휴식 사이.", .stressed: "기대받는 것과 감당할 수 있는 것 사이.", .sad: "앞으로 나아가고 싶은 마음과 그 감정을 충분히 느낄 시간 사이.", .good: "좋은 것을 누리는 마음과 그것이 계속될지 묻는 마음 사이.", .neutral: "힘을 빼앗긴 날들과 힘을 되찾은 날들 사이."],
            monthQuestion: [.tired: "다음 달에 더 힘을 내기 위해 내려놓을 수 있는 건 무엇일까요?", .stressed: "다음 달에 덜어낼 수 있는 일 하나는 무엇일까요?", .sad: "다음 달에 조금 더 기댈 수 있는 사람이나 무언가가 있을까요?", .good: "다음 달에도 이 느낌을 이어가려면 무엇이 도움이 될까요?", .neutral: "이번 달 힘이 되어 준 것은 무엇이었나요? 그걸 위한 자리를 어떻게 더 만들 수 있을까요?"],
            momentLead: "{date}에 이렇게 썼어요: ",
            momentSuffix: "이런 순간이 이번 달을 잘 보여 줘요.",
            becomingSuffix: "무엇이 도움이 되는지 알아차리는 사람이 되어 가고 있는 것 같아요.",
            releaseSuffix: "이제는 이걸 조금 내려놓아도 괜찮을지 몰라요.",
            releaseFallback: "이번 달에는 내려놓아야 할 것이 보이지 않아요. 무엇이 도움이 되는지 계속 살펴봐 주세요.",
            pickFollowUp: "이 일기에서 쓴 사람이 가장 더 이야기하고 싶어 할 부분(감정, 걱정, 또는 있었던 일)을 그대로 옮겨 적어 주세요. 그 부분만 출력하세요.",
            partsLabel: "일기의 부분:",
            followUpQuestion: ["{quote} 뒤에는 어떤 마음이 있나요?", "{quote}에 대해 조금 더 써 볼래요?"],
            monthImageMore: [.tired: ["배터리 2%인데도 계속 울리는 휴대폰.", "쉴 곳 없는 긴 길."], .stressed: ["서류 더미에 파묻힌 책상.", "멈추지 않고 우는 주전자."], .sad: ["아직 커튼이 쳐진 방.", "다른 방에서 조용히 흘러나오는 노래."], .good: ["싹이 트기 시작한 정원.", "걸을수록 점점 쉬워진 길."], .neutral: ["밀려왔다 빠져나가는 바닷물.", "북적이는 거리의 조용한 한구석."]],
            monthTensionMore: [.tired: ["모든 걸 따라잡는 것과 회복할 시간을 찾는 것 사이.", "버티며 해내는 일과 내려놓아야 할 일 사이."], .stressed: ["마감의 압박과 지킬 수 있는 속도 사이.", "모든 걸 혼자 붙잡는 것과 도움을 청하는 것 사이."], .sad: ["평소처럼 지내는 것과 마음에 자리를 내주는 것 사이.", "무겁게 느껴지는 것과 아직 붙잡아 주는 것 사이."], .good: ["지금 이 시기를 누리는 것과 다음을 계획하는 것 사이.", "자라나는 좋은 것들과 그것에 필요한 시간 사이."], .neutral: ["잔잔한 날들과 이리저리 끌려다닌 날들 사이.", "해내고 있는 것과 더 갖고 싶은 것 사이."]],
            monthQuestionMore: [.tired: ["다음 달에는 무엇에 '아니요'라고 말할 수 있을까요?", "이번 달 가장 잘 쉬었던 때는 언제였나요? 그런 시간을 어떻게 더 늘릴 수 있을까요?"], .stressed: ["다음 달을 조금이라도 가볍게 해 줄 건 무엇일까요?", "다음 달에 한 가지 일로 도움을 청할 수 있는 사람이 있을까요?"], .sad: ["다음 달에 자신을 위해 할 수 있는 작은 일은 무엇일까요?", "다음 달에 더 가까워지고 싶은 사람은 누구인가요?"], .good: ["무엇이 이번 달을 좋은 달로 만들었나요? 그걸 어떻게 지킬 수 있을까요?", "다음 달에도 계속하고 싶은 일은 무엇인가요?"], .neutral: ["이번 달의 어떤 날들이 더 많았으면 하나요?", "다음 달은 어떤 달이었으면 하나요?"]],
            momentSuffixMore: ["그 순간이 마음에 남아 있는 것 같아요.", "이런 작은 순간이 한 달 전체를 바꾸기도 해요."],
            releaseSuffixMore: ["이건 혼자 짊어지지 않아도 될지 몰라요.", "다음 달에는 이 중 일부를 내려놓을 수 있을지도 몰라요."]
        ),
        "zh": GroundedLocale(
            open: "“",
            close: "”",
            joiner: "",
            youWrote: "你写道：",
            moodWord: [.tired: "精疲力尽", .stressed: "有压力", .sad: "难过", .good: "心情不错"],
            pickNudge: "请把下面日记中最能解释这个人为什么感到{mood}的那一句话原样抄写下来。只输出这一句话。",
            pickNeutral: "请把下面日记中最能体现这一天最重要的事的那一句话原样抄写下来。只输出这一句话。",
            pickDigest: "请从下面的日记中原样抄写三句话，每句一行：第一句是这个人看起来最累的时候，第二句是关于正在成长的好事，第三句是关于可能让这个人感到负担的事。只输出这三句话。",
            pickAsk: "请从下面的日记中原样抄写最能回答这个问题的一句话（最多两句），每句一行。只输出这些句子。",
            pickMonthly: "请从下面的日记中原样抄写三句话，每句一行：第一句是关于这个月改变了什么的时刻，第二句是充满希望的一句，第三句是沉重的一句。只输出这三句话。",
            entryLabel: "日记：",
            weekLabel: "本周日记：",
            monthLabel: "本月日记：",
            entriesLabel: "日记：",
            questionLabel: "问题：",
            feel: [.tired: ["听起来是很耗精力的一天。今晚好好休息一下吧。", "看起来真的很累。今晚安安静静地放松一下，也许会好一些。"], .stressed: ["听起来很多事情同时压过来。也许可以先从一件小事开始。", "看起来压力不小。短暂休息一下，也许能喘口气。"], .sad: ["听起来很沉重。今天对自己温柔一点。", "看起来这段时间不容易。慢慢来就好。"], .good: ["听起来是个美好的时刻。值得记住。", "看起来心情轻松了一些。也许可以留意一下是什么帮到了你。"], .neutral: ["能写下来，就很好。", "这值得留意。"]],
            theme: [.tired: "耗费了很多精力的一周。", .stressed: "压力很大的一周。", .sad: "艰难的一周。", .good: "有美好时刻的一周。", .neutral: "有起有落的一周。"],
            energyHard: "最辛苦的时候，似乎是你写下这句话时：",
            energyGood: "最轻松的时候，似乎是你写下这句话时：",
            buildingSuffix: "这是个好苗头，可以继续下去。",
            watchSuffix: "这一点值得留意。",
            boost: [.tired: "给自己留一个安静的晚上。", .stressed: "选一件今天能完成的小事。", .sad: "联系一个你信任的人。", .good: "多做一些这周让你感觉好的事。", .neutral: "花五分钟做一件让自己舒服的事。"],
            nextWeek: [.tired: "保护好睡眠，安排一些休息。", .stressed: "每天只专注一件重要的事。", .sad: "别着急，继续写下自己的感受。", .good: "重复那些有效的做法。", .neutral: "留意什么给你能量，什么在消耗你。"],
            askPrefix: "和这个问题最接近的是你写的这些：",
            monthImage: [.tired: "一支两头烧的蜡烛。", .stressed: "一壶快要烧开的水。", .sad: "一片还没有放晴的灰色天空。", .good: "一扇向晨光打开的窗。", .neutral: "忽晴忽雨、变个不停的天气。"],
            monthTension: [.tired: "在所有消耗你精力的事和你需要的休息之间。", .stressed: "在别人对你的期待和你能承受的限度之间。", .sad: "在想要往前走的心和需要时间慢慢消化之间。", .good: "在享受美好和担心它能否持续之间。", .neutral: "在耗尽你精力的日子和让你恢复元气的日子之间。"],
            monthQuestion: [.tired: "下个月，你可以放下什么，让自己更有精力？", .stressed: "下个月，你可以卸下的一件事是什么？", .sad: "下个月，谁或什么能多支持你一点？", .good: "下个月，什么能帮你留住更多这样的感觉？", .neutral: "这个月是什么给了你能量？你可以怎样为它留出更多空间？"],
            momentLead: "{date}，你写道：",
            momentSuffix: "这样的时刻很能说明你这个月的状态。",
            becomingSuffix: "你似乎正在成为一个能察觉什么对自己有帮助的人。",
            releaseSuffix: "也许是时候不再把它抓得那么紧了。",
            releaseFallback: "这个月似乎没有什么需要放下的。继续留意什么对你有帮助。",
            pickFollowUp: "请从这篇日记中，把作者最想多写一些的那一部分（一种感受、一个担心，或发生在他们身上的事）原样抄写下来。只输出这一部分。",
            partsLabel: "日记的各部分：",
            followUpQuestion: ["{quote}背后是什么感受？", "能再多写一点关于{quote}的事吗？"],
            monthImageMore: [.tired: ["电量只剩2%却还在响的手机。", "一条没有休息站的长路。"], .stressed: ["被文件淹没的书桌。", "一直响个不停的水壶。"], .sad: ["窗帘还拉着的房间。", "隔壁房间里轻轻放着的一首歌。"], .good: ["开始冒芽的花园。", "越走越顺的一条路。"], .neutral: ["涨了又退的潮水。", "热闹街道上一个安静的角落。"]],
            monthTensionMore: [.tired: ["在跟上所有事和找时间恢复之间。", "在你硬撑着做的事和需要放下的事之间。"], .stressed: ["在截止日期的压力和你能维持的节奏之间。", "在独自撑起一切和开口求助之间。"], .sad: ["在照常生活和给自己的感受留出空间之间。", "在让你感到沉重的事和仍在支撑你的事之间。"], .good: ["在享受这段时光和计划接下来之间。", "在正在生长的美好和它需要的时间之间。"], .neutral: ["在平静的日子和把你拉向四面八方的日子之间。", "在你能应付的事和你想要更多的事之间。"]],
            monthQuestionMore: [.tired: ["下个月，有什么事你可以拒绝？", "这个月你什么时候休息得最好？怎样才能多一些这样的时候？"], .stressed: ["什么能让下个月轻松一点点？", "下个月，有一件事你可以找谁帮忙？"], .sad: ["下个月，你能为自己做的一件小事是什么？", "下个月，你想和谁更亲近一些？"], .good: ["是什么让这个月变得美好？你可以怎样守护它？", "下个月你想继续做什么？"], .neutral: ["这个月的哪些日子，你希望能更多一些？", "你希望下个月是什么样的？"]],
            momentSuffixMore: ["那个时刻似乎一直留在你心里。", "像这样的小时刻，可能会改变整个月。"],
            releaseSuffixMore: ["也许这件事不必一个人扛。", "也许下个月可以把其中一部分放下。"]
        ),
    ]

    /// A non-English grounded plan: the Gemma plan plus the validator that checks the model's
    /// picked quote(s) against the options and returns the fully composed, user-facing text.
    struct LocalizedGrounded {
        let plan: LocalLLMService.GemmaPlan
        let validator: ((String) throws -> String)?
        /// The quotable sentences the validator accepts (daily reflection only; empty elsewhere).
        /// Foundation Models picks one of them instead of Gemma.
        var quoteOptions: [String] = []
        /// Weekly digest and monthly report: the sentences the validator accepts for each quoted section, in
        /// order (digest: energy, building, watch; report: moment, becoming, release, which may be empty).
        /// Foundation Models picks from them instead of Gemma.
        var digestOptions: [[String]] = []
    }

    private static func groundedLocaleCode(for entries: [Entry], extraText: String? = nil) -> String? {
        let target = responseLanguageTarget(from: entries, extraText: extraText) ?? responseLanguageTargetFromCurrentLocale()
        guard let code = target?.code, code != "en", groundedLocales[code] != nil else { return nil }
        return code
    }

    /// The entries' own text, one block each, joined for the grounded pick prompts outside English, at most
    /// `maxLocalLLMEntryChars` (Security rule 3). `entries` is newest first, so the oldest are cut first.
    static func cappedQuotableText(_ entries: [Entry]) -> String {
        clipped(entries.map(quotableText(of:)).joined(separator: "\n---\n"), maxChars: maxLocalLLMEntryChars)
    }

    private static func quotableText(of entry: Entry) -> String {
        var texts = [entry.text]
        for note in entry.voiceNotes {
            if let transcript = note.transcript, !transcript.isEmpty, transcript != entry.text { texts.append(transcript) }
        }
        return texts.joined(separator: "\n")
    }

    private static func literalOnlyGrammar(_ rule: String, _ options: [String]) -> String {
        "\(rule) ::= " + options.map(gbnfLiteral).joined(separator: " | ")
    }

    // MARK: - Follow-up chip on Gemma

    static let followUpPhraseMaxChars = 100
    /// A long draft's numbered list is cut to its last parts (the chip asks about what was just
    /// written). The rig drafts had 2-4 parts; lists this long are unmeasured.
    static let followUpMaxPhrases = 12
    private static let followUpCJKWindowChars = 50
    /// Split points inside an over-long unpunctuated run, and words stripped from the front of a
    /// picked phrase before it's quoted ("and ben said…" → "ben said…", still verbatim).
    static let followUpConjunctions: Set<String> = [
        "and", "then", "but", "because", "so",
        "und", "aber", "weil", "dann",
        "y", "pero", "porque", "luego",
        "et", "mais", "puis",
        "e", "ma", "poi", "perché",
        "mas", "depois",
        "и", "но", "а", "потом",
    ]

    /// Gemma picks one numbered part of the draft (literal grammar of the parts), and the
    /// validator composes the question around it, so the model never writes a word of it.
    /// `.unsuitable` outside the 10 grounded languages or when nothing is quotable: the chip
    /// then doesn't appear on Gemma rather than fall back to free prose.
    static func groundedFollowUpPlan(draft: String, languageCode: String?) -> (plan: LocalLLMService.GemmaPlan, validator: ((String) throws -> String)?) {
        let entryLabel, partsLabel, instruction, open, close: String
        let templates: [String]
        if (languageCode ?? "en") == "en" {
            (entryLabel, partsLabel, instruction) = (FOLLOW_UP_GEMMA_ENTRY_LABEL, FOLLOW_UP_GEMMA_PARTS_LABEL, FOLLOW_UP_GEMMA_INSTRUCTIONS)
            (open, close, templates) = ("\"", "\"", FOLLOW_UP_GEMMA_QUESTIONS)
        } else if let code = languageCode, let loc = groundedLocales[code] {
            (entryLabel, partsLabel, instruction) = (loc.entryLabel, loc.partsLabel, loc.pickFollowUp)
            (open, close, templates) = (loc.open, loc.close, loc.followUpQuestion)
        } else {
            return (.unsuitable, nil)
        }
        let text = textWithPhotoTokensReplaced(draft, placeholder: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let options = followUpPhraseCandidates(in: text)
        guard !options.isEmpty else { return (.unsuitable, nil) }
        let numbered = options.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let message = "\(entryLabel)\n\(text)\n\n\(partsLabel)\n\(numbered)\n\n\(instruction)"
        return (
            .grammarConstrained(userMessage: message, grammar: literalOnlyGrammar("root", options)),
            { output in
                let pick = output.trimmingCharacters(in: .whitespacesAndNewlines)
                guard options.contains(pick) else { throw InsightError.incompleteResponse }
                return composedFollowUpQuestion(phrase: pick, templates: templates, open: open, close: close)
            }
        )
    }

    /// Verbatim parts of a draft: the nudge's quote candidates, cut into clause runs of at most
    /// `followUpPhraseMaxChars`, deduped, the last `followUpMaxPhrases` kept. No "drop the
    /// unfinished last part" rule: the chip waits for 6s of idle on an unchanged draft, and
    /// unpunctuated drafts (checklists, run-ons) put their most important part last.
    static func followUpPhraseCandidates(in text: String) -> [String] {
        var seen = Set<String>()
        let phrases = groundedNudgeQuoteCandidates(in: text)
            .flatMap(followUpClauseRuns(of:))
            .filter { phrase in !followUpTemplateMarkers.contains { phrase.contains($0) } }
            .filter { seen.insert($0).inserted }
        return Array(phrases.suffix(followUpMaxPhrases))
    }

    /// The fixed text of every follow-up template, in every language: the part before `{quote}`,
    /// or after it when the quote comes first (ja/ko/zh). Tapping the chip appends the composed
    /// question to the draft, so without this a later chip could quote the previous one.
    private static let followUpTemplateMarkers: [String] = {
        let templates = FOLLOW_UP_GEMMA_QUESTIONS + groundedLocales.values.flatMap(\.followUpQuestion)
        return templates.compactMap { template in
            let parts = template.components(separatedBy: "{quote}")
            let before = parts[0].trimmingCharacters(in: .whitespaces)
            let after = parts.count > 1 ? parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " ?？\u{00A0}")) : ""
            let marker = before.isEmpty ? after : before
            return marker.isEmpty ? nil : marker
        }
    }()

    /// Cut points are character offsets, so every run of pieces is a verbatim substring: after
    /// clause punctuation first; then, only inside a piece still too long, before a conjunction;
    /// then 12-word (or, unspaced CJK, 50-character) windows. Adjacent pieces merge greedily up to
    /// the limit, so a subordinate clause ("…, wenn ich will") stays attached to its sentence.
    static func followUpClauseRuns(of sentence: String) -> [String] {
        let trimSet = CharacterSet(charactersIn: " \u{00A0},;:—–-.!?…，、；：。！？")
        let chars = Array(sentence.trimmingCharacters(in: trimSet))
        let isCJK = containsCJK(String(chars))
        func longEnough(_ s: String) -> Bool {
            isCJK ? s.count >= groundedMinCJKQuoteChars : s.split(separator: " ").count >= 3
        }
        guard chars.count > followUpPhraseMaxChars else {
            let whole = String(chars)
            return longEnough(whole) ? [whole] : []
        }
        let wordStarts = (1..<chars.count).filter { chars[$0 - 1] == " " && chars[$0] != " " }
        let clauseCuts = (1..<chars.count).filter { i in
            "，、；：".contains(chars[i - 1]) || (i >= 2 && chars[i - 1] == " " && ",;:—".contains(chars[i - 2]))
        }
        let primary = [0] + clauseCuts + [chars.count]
        var cuts = [0]
        for (a, b) in zip(primary, primary.dropFirst()) {
            guard b - a > followUpPhraseMaxChars else { cuts.append(b); continue }
            let inner = wordStarts.filter { $0 > a && $0 < b }
            let conjunctionCuts = inner.filter { j in
                followUpConjunctions.contains(String(chars[j...].prefix { $0 != " " }).lowercased())
            }
            let sub = [a] + conjunctionCuts + [b]
            for (x, y) in zip(sub, sub.dropFirst()) {
                if y - x > followUpPhraseMaxChars {
                    let starts = inner.filter { $0 > x && $0 < y }
                    if starts.isEmpty {
                        cuts += Array(stride(from: x + followUpCJKWindowChars, to: y, by: followUpCJKWindowChars))
                    } else {
                        cuts += stride(from: 11, to: starts.count, by: 12).map { starts[$0] }
                    }
                }
                cuts.append(y)
            }
        }
        var runs: [String] = []
        var start = 0, last = 0
        for c in cuts.dropFirst() {
            if c - start > followUpPhraseMaxChars && last > start {
                runs.append(String(chars[start..<last]))
                start = last
            }
            last = c
        }
        if last > start { runs.append(String(chars[start..<last])) }
        return runs.map { $0.trimmingCharacters(in: trimSet) }.filter(longEnough)
    }

    /// The fixed question around a picked phrase. A leading ¡/¿ (whose closing mark the
    /// candidate trim already dropped) and one leading conjunction come off the front first;
    /// the two templates alternate by phrase so repeat chips in one draft don't all read the same.
    static func composedFollowUpQuestion(phrase: String, templates: [String], open: String, close: String) -> String {
        var quoted = String(phrase.drop { "¡¿".contains($0) })
        let head = quoted.split(separator: " ", maxSplits: 1)
        if head.count == 2, followUpConjunctions.contains(head[0].lowercased()), head[1].split(separator: " ").count >= 3 {
            quoted = String(head[1])
        }
        let index = Int(quoted.unicodeScalars.reduce(UInt32(0)) { $0 &+ $1.value } % UInt32(max(templates.count, 1)))
        let template = templates.isEmpty ? "{quote}?" : templates[index]
        return template.replacingOccurrences(of: "{quote}", with: open + quoted + close)
    }

    /// Nudge outside English: Gemma copies one sentence (grammar of literals only), the app wraps
    /// it in `youWrote` + quote marks and adds a fixed line for the entry's mood. nil for English.
    static func localizedGroundedNudge(recent: [Entry], background: [Entry], recentNudges: [String]) -> LocalizedGrounded? {
        guard let code = groundedLocaleCode(for: recent + background), let loc = groundedLocales[code] else { return nil }
        let source = groundedNudgeSourceEntries(recent)
        var seen = Set<String>()
        let all = source.flatMap(groundedQuoteCandidates(of:)).filter { seen.insert($0).inserted }
        let fresh = all.filter { quote in !recentNudges.contains { $0.contains(loc.open + quote + loc.close) } }
        let options = Array((fresh.isEmpty ? all : fresh).prefix(groundedNudgeMaxQuoteOptions))
        guard !options.isEmpty else { return LocalizedGrounded(plan: .unsuitable, validator: nil) }

        let bucket = GroundedMoodBucket(mood: source.first?.mood)
        let pick = bucket == .neutral
            ? loc.pickNeutral
            : loc.pickNudge.replacingOccurrences(of: "{mood}", with: loc.moodWord[bucket] ?? "")
        let message = "\(pick)\n\n\(loc.entryLabel)\n" + cappedQuotableText(source)
        let variant = (Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0) % 2
        return LocalizedGrounded(
            plan: .grammarConstrained(userMessage: message, grammar: literalOnlyGrammar("root", options)),
            validator: { text in
                let quote = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard options.contains(quote) else { throw InsightError.incompleteResponse }
                // The fixed line follows the mood of the entry the quote came from, not the day's
                // newest entry (two same-day entries can differ; same fix as the English tip).
                let quotedBucket = GroundedMoodBucket(mood: moodOfEntry(quoting: quote, source: source))
                let feel = loc.feel[quotedBucket]?[variant] ?? loc.feel[.neutral]?[variant] ?? ""
                return loc.youWrote + loc.open + quote + loc.close + loc.joiner + feel
            },
            quoteOptions: options
        )
    }

    /// Digest outside English: Gemma copies three sentences — hardest moment, something good
    /// growing, something to watch — one per line from mood-split literal lists; theme, boost and
    /// next week are fixed lines chosen by the week's dominant mood ("mixed" when neither side
    /// reaches 70%). Labels are the existing localized digest labels.
    static func localizedGroundedDigest(weekEntries: [Entry], languageSource: [Entry]) -> LocalizedGrounded? {
        guard let code = groundedLocaleCode(for: languageSource), let loc = groundedLocales[code] else { return nil }
        var all: [String] = [], good: [String] = [], hard: [String] = []
        var seen = Set<String>()
        var bucketCounts: [GroundedMoodBucket: Int] = [:]
        for entry in weekEntries {
            let bucket = GroundedMoodBucket(mood: entry.mood)
            bucketCounts[bucket, default: 0] += 1
            for quote in groundedQuoteCandidates(of: entry) where seen.insert(quote).inserted {
                all.append(quote)
                if bucket.isHard { hard.append(quote) } else if bucket == .good { good.append(quote) }
            }
        }
        guard !all.isEmpty else { return LocalizedGrounded(plan: .unsuitable, validator: nil) }
        let cap = groundedDigestMaxOptionsPerBucket
        let goodOptions = Array((good.isEmpty ? all : good).prefix(cap))
        let hardOptions = Array((hard.isEmpty ? all : hard).prefix(cap))
        let energyIsHard = !hard.isEmpty
        let energyOptions = energyIsHard ? hardOptions : goodOptions

        let dominant = dominantMoodBucket(bucketCounts)

        let entriesText = cappedQuotableText(weekEntries.sorted { $0.createdAt > $1.createdAt })
        let message = "\(loc.pickDigest)\n\n\(loc.weekLabel)\n\(entriesText)"
        let grammar = [
            #"root ::= energyq "\n" goodq "\n" hardq"#,
            literalOnlyGrammar("energyq", energyOptions),
            literalOnlyGrammar("goodq", goodOptions),
            literalOnlyGrammar("hardq", hardOptions),
        ].joined(separator: "\n")
        let labels = weeklyDigestSectionLabels.map { $0[code] ?? $0["en"] ?? "" }
        return LocalizedGrounded(
            plan: .grammarConstrained(userMessage: message, grammar: grammar),
            validator: { text in
                let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard lines.count == 3, energyOptions.contains(lines[0]), goodOptions.contains(lines[1]), hardOptions.contains(lines[2])
                else { throw InsightError.incompleteResponse }
                // One sentence is quoted once: the lists overlap (no hard day this week makes energy and
                // building the same list), so a repeat takes the next sentence of its list, when there is one.
                let building = lines[1] == lines[0] ? (firstDistinct(in: goodOptions, avoiding: [lines[0]]) ?? lines[1]) : lines[1]
                let watch = [lines[0], building].contains(lines[2])
                    ? (firstDistinct(in: hardOptions, avoiding: [lines[0], building]) ?? lines[2]) : lines[2]
                let bodies = [
                    loc.theme[dominant] ?? "",
                    (energyIsHard ? loc.energyHard : loc.energyGood) + loc.open + lines[0] + loc.close,
                    loc.open + building + loc.close + loc.joiner + loc.buildingSuffix,
                    loc.open + watch + loc.close + loc.joiner + loc.watchSuffix,
                    loc.boost[dominant] ?? "",
                    loc.nextWeek[dominant] ?? "",
                ]
                return zip(labels, bodies).map { "\($0): \($1)" }.joined(separator: "\n")
            },
            digestOptions: [energyOptions, goodOptions, hardOptions]
        )
    }

    /// The period's mood: the most common hard bucket or `.good`, or `.neutral` ("mixed") when both
    /// sides are present and neither reaches 70%.
    private static func dominantMoodBucket(_ counts: [GroundedMoodBucket: Int]) -> GroundedMoodBucket {
        let hardCount = counts.filter { $0.key.isHard }.values.reduce(0, +)
        let goodCount = counts[.good] ?? 0
        let total = max(1, hardCount + goodCount)
        if hardCount > 0, goodCount > 0, Double(max(hardCount, goodCount)) < 0.7 * Double(total) { return .neutral }
        if goodCount >= hardCount { return goodCount > 0 ? .good : .neutral }
        return [.tired, .stressed, .sad].max { (counts[$0] ?? 0) < (counts[$1] ?? 0) } ?? .neutral
    }

    /// Monthly report outside English: Gemma copies a sentence for a moment that changed something
    /// (shown with its entry's date), a hopeful one (good-mood entries) and a heavy one (hard-mood
    /// entries except grief — groundedMonthlyGriefMoods — since the fixed line after it is "let go
    /// of"); image, tension and question are fixed lines for the month's dominant mood. With no
    /// quotable heavy sentence the grammar asks for two lines and the release section uses
    /// `releaseFallback`. Options are taken round-robin across the month, like the English path.
    static func localizedGroundedMonthly(monthEntries: [Entry]) -> LocalizedGrounded? {
        guard let code = groundedLocaleCode(for: monthEntries), let loc = groundedLocales[code] else { return nil }
        let month = Calendar.current.component(.month, from: monthEntries.map(\.createdAt).max() ?? Date())
        guard let parts = groundedMonthlyParts(monthEntries: monthEntries, code: code, text: loc.monthlyText(month: month)) else {
            return LocalizedGrounded(plan: .unsuitable, validator: nil)
        }
        let entries = monthEntries.sorted { $0.createdAt > $1.createdAt }
        let entriesText = cappedQuotableText(entries)
        let message = "\(loc.pickMonthly)\n\n\(loc.monthLabel)\n\(entriesText)"
        var rules = [
            parts.options[2].isEmpty ? #"root ::= momentq "\n" goodq"# : #"root ::= momentq "\n" goodq "\n" releaseq"#,
            literalOnlyGrammar("momentq", parts.options[0]),
            literalOnlyGrammar("goodq", parts.options[1]),
        ]
        if !parts.options[2].isEmpty { rules.append(literalOnlyGrammar("releaseq", parts.options[2])) }
        return LocalizedGrounded(
            plan: .grammarConstrained(userMessage: message, grammar: rules.joined(separator: "\n")),
            validator: parts.compose,
            digestOptions: parts.options
        )
    }

    /// The monthly report built only from the person's sentences: the quote options for the moment, a
    /// hopeful one (good-mood entries) and a heavy one (hard-mood entries except grief; may be empty), and
    /// `compose`, which takes the picked sentences one per line and wraps them in `text`'s fixed lines for
    /// the month's dominant mood. nil when the month has nothing to quote.
    static func groundedMonthlyParts(monthEntries: [Entry], code: String, text loc: GroundedMonthlyText) -> (options: [[String]], compose: (String) throws -> String)? {
        let entries = monthEntries.sorted { $0.createdAt > $1.createdAt }
        let perEntry = entries.map { entry in
            (entry, groundedQuoteCandidates(of: entry).filter { $0.count <= groundedMonthlyMaxQuoteChars })
        }
        var moments: [String] = [], good: [String] = [], release: [String] = []
        var dates: [String: Date] = [:]
        var bucketCounts: [GroundedMoodBucket: Int] = [:]
        for entry in entries { bucketCounts[GroundedMoodBucket(mood: entry.mood), default: 0] += 1 }
        for round in 0..<(perEntry.map(\.1.count).max() ?? 0) {
            for (entry, quotes) in perEntry where round < quotes.count && dates[quotes[round]] == nil {
                let quote = quotes[round]
                dates[quote] = entry.createdAt
                moments.append(quote)
                let bucket = GroundedMoodBucket(mood: entry.mood)
                if bucket == .good {
                    good.append(quote)
                } else if bucket.isHard, !(entry.mood.map(groundedMonthlyGriefMoods.contains) ?? false) {
                    release.append(quote)
                }
            }
        }
        guard !moments.isEmpty else { return nil }
        let cap = groundedDigestMaxOptionsPerBucket
        let momentOptions = Array(moments.prefix(groundedMonthlyMaxMoments))
        let goodOptions = Array((good.isEmpty ? moments : good).prefix(cap))
        let releaseOptions = Array(release.prefix(cap))
        let hasRelease = !releaseOptions.isEmpty
        let dominant = dominantMoodBucket(bucketCounts)

        let dayFormatter = DateFormatter()
        if code == "en" {
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.dateFormat = "d MMM"
        } else {
            dayFormatter.locale = Locale(identifier: code)
            dayFormatter.setLocalizedDateFormatFromTemplate("d MMM")
        }
        let labels = monthlyReportSectionLabels.map { $0[code] ?? $0["en"] ?? "" }
        let compose: (String) throws -> String = { text in
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard lines.count == (hasRelease ? 3 : 2), momentOptions.contains(lines[0]), goodOptions.contains(lines[1]),
                  !hasRelease || releaseOptions.contains(lines[2])
            else { throw InsightError.incompleteResponse }
            let hopeful = lines[1] == lines[0] ? (goodOptions.first { $0 != lines[0] } ?? lines[1]) : lines[1]
            // The heavy sentence too: never the moment's or the hopeful one when its list has another.
            let release = hasRelease && [lines[0], hopeful].contains(lines[2])
                ? (firstDistinct(in: releaseOptions, avoiding: [lines[0], hopeful]) ?? lines[2]) : (hasRelease ? lines[2] : "")
            let date = dates[lines[0]].map(dayFormatter.string(from:)) ?? ""
            let bodies = [
                loc.monthImage[dominant] ?? "",
                loc.monthTension[dominant] ?? "",
                loc.momentLead.replacingOccurrences(of: "{date}", with: date) + loc.open + lines[0] + loc.close + loc.joiner + loc.momentSuffix,
                loc.quoteLead + loc.open + hopeful + loc.close + loc.joiner + loc.becomingSuffix,
                hasRelease ? loc.quoteLead + loc.open + release + loc.close + loc.joiner + loc.releaseSuffix : loc.releaseFallback,
                loc.monthQuestion[dominant] ?? "",
            ]
            return zip(labels, bodies).map { "\($0): \($1)" }.joined(separator: "\n")
        }
        return ([momentOptions, goodOptions, releaseOptions], compose)
    }

    /// English monthly report on Foundation Models (owner decision 2026-10-16, after round 19: the model's
    /// own lines were honest but clumsy and rarely useful). Same shape as the other languages' fixed lines,
    /// with three versions of each line rotated by calendar month, so two months with the same overall mood
    /// don't read the same. `month` is 1-12.
    static func englishMonthlyText(month: Int) -> GroundedMonthlyText {
        let k = max(0, month - 1) % 3
        func pick(_ options: [GroundedMoodBucket: [String]]) -> [GroundedMoodBucket: String] {
            options.mapValues { $0[k % $0.count] }
        }
        return GroundedMonthlyText(
            quoteLead: "You wrote, ", open: "\"", close: "\"", joiner: " ",
            monthImage: pick([
                .tired: ["A candle burning at both ends.", "A phone on two percent, still ringing.", "A long road with no rest stop yet."],
                .stressed: ["A pot about to boil over.", "A desk buried under paper.", "A kettle that won't stop whistling."],
                .sad: ["A grey sky that hasn't cleared yet.", "A room with the curtains still drawn.", "A song playing softly in another room."],
                .good: ["A window opening onto morning light.", "A garden starting to come up.", "A path that kept getting easier to walk."],
                .neutral: ["Weather that kept changing: sun, then rain, then sun again.", "A tide going in and out.", "A busy street with one calm corner."],
            ]),
            monthTension: pick([
                .tired: ["Between everything that asks for your energy and the rest you need.",
                         "Between keeping up with everything and finding time to recover.",
                         "Between what you push through and what you need to put down."],
                .stressed: ["Between what's expected of you and what you can carry.",
                            "Between the pressure of what's due and the pace you can keep.",
                            "Between holding everything together and asking for help."],
                .sad: ["Between wanting to move forward and the time you need to feel it.",
                       "Between carrying on as usual and making room for how you feel.",
                       "Between what feels heavy and what still holds you up."],
                .good: ["Between enjoying what's good and wondering if it will last.",
                        "Between enjoying this stretch and planning what comes next.",
                        "Between the good things growing and the time they need."],
                .neutral: ["Between the days that cost you energy and the ones that gave it back.",
                           "Between the steady days and the ones that pulled at you.",
                           "Between what you keep up with and what you'd like more of."],
            ]),
            monthQuestion: pick([
                .tired: ["What could you let go of to have more energy next month?",
                         "What is one thing you could say no to next month?",
                         "When did you feel most rested this month, and how could you have more of that?"],
                .stressed: ["Which task could you hand off or drop next month?",
                            "What would make next month feel even a little lighter?",
                            "Who could you ask for help with one thing next month?"],
                .sad: ["Who or what could support you a little more next month?",
                       "What small thing could you do for yourself next month?",
                       "Who would you like to be closer to next month?"],
                .good: ["What would help you keep more of this next month?",
                        "What made this month good, and how could you protect it?",
                        "What do you want to keep doing next month?"],
                .neutral: ["What gave you energy this month, and how could you make more room for it?",
                           "Which days this month do you want more of?",
                           "What would you like next month to hold?"],
            ]),
            momentLead: "On {date}, you wrote, ",
            momentSuffix: ["Moments like that say a lot about your month.",
                           "That moment seems to have stayed with you.",
                           "Small moments like that can shift a whole month."][k],
            becomingSuffix: ["You seem to be learning to notice what's good for you.",
                             "You seem to be making room for what matters to you.",
                             "You seem to be growing into someone who notices the good."][k],
            releaseSuffix: ["Maybe it's time to hold on to this a little less.",
                            "Maybe this doesn't need to be carried alone.",
                            "Maybe some of this can be set down next month."][k],
            releaseFallback: "Nothing this month seems to need letting go; keep noticing what's good for you."
        )
    }


    // MARK: Ask relevance outside English

    /// Per-language word stems that give an Ask question an emotional lean, routing its quote
    /// options to hard- or good-mood entries like the English path. Matching is by stem prefix, so
    /// inflected forms still count ("Sorgen"/"sorge"). `stopWords`/`language` are kept for
    /// experiments (a measured no-answer check using them was rejected — see `ask`).
    struct AskLexicon {
        let language: NLLanguage
        let stopWords: Set<String>
        let hardStems: [String]
        let goodStems: [String]
    }

    static let askLexicons: [String: AskLexicon] = [
        "de": AskLexicon(language: .german,
            stopWords: ["wie", "was", "wann", "wo", "wer", "warum", "welche", "welcher", "welches", "habe", "hab", "hast", "hat", "bin", "bist", "ist", "sind", "war", "waren", "ich", "mich", "mir", "mein", "meine", "meinem", "meinen", "meiner", "du", "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "in", "im", "am", "an", "auf", "mit", "über", "um", "zu", "zum", "zur", "von", "für", "und", "oder", "es", "letzter", "letzten", "zeit", "zuletzt", "gerade", "geht", "läuft", "mache", "macht", "gemacht", "wurde", "wird", "viel", "oft", "so", "sich", "eigentlich"],
            hardStems: ["stress", "sorg", "angst", "ängst", "traurig", "müde", "erschöpf", "überford", "frust", "ärger", "belast", "einsam", "kummer", "nervös", "druck"],
            goodStems: ["glück", "freu", "froh", "dankbar", "ruhig", "entspann", "stolz", "zufrieden", "hoffnung", "spaß"]),
        "es": AskLexicon(language: .spanish,
            stopWords: ["cómo", "como", "qué", "que", "cuándo", "cuando", "dónde", "donde", "quién", "quien", "por", "cuál", "cual", "he", "has", "ha", "hemos", "estoy", "estado", "estás", "está", "soy", "es", "fue", "mi", "mis", "me", "yo", "tú", "el", "la", "los", "las", "un", "una", "de", "del", "en", "con", "sobre", "a", "al", "y", "o", "último", "últimamente", "ahora", "va", "van", "ido", "hecho", "hago", "lo", "se", "mucho", "tan"],
            hardStems: ["estrés", "estres", "preocup", "ansi", "trist", "cansad", "agotad", "abrumad", "frustr", "enfad", "presión", "nervios", "miedo"],
            goodStems: ["feliz", "alegr", "content", "agradec", "tranquil", "relaj", "orgull", "esperanz", "diviert"]),
        "fr": AskLexicon(language: .french,
            stopWords: ["comment", "quoi", "que", "qu", "quand", "où", "qui", "pourquoi", "quel", "quelle", "ai", "as", "a", "suis", "es", "est", "été", "était", "je", "j", "me", "m", "mon", "ma", "mes", "moi", "le", "la", "les", "l", "un", "une", "des", "de", "du", "d", "en", "dans", "avec", "sur", "à", "au", "aux", "et", "ou", "dernier", "dernièrement", "récemment", "temps", "va", "vais", "fait", "se", "beaucoup", "ça"],
            hardStems: ["stress", "inquiét", "inquiet", "anxi", "angoiss", "trist", "fatigu", "épuis", "débord", "frustr", "énerv", "pression", "peur"],
            goodStems: ["heureu", "joie", "content", "reconnaiss", "calme", "détend", "fier", "fière", "espoir", "amus"]),
        "it": AskLexicon(language: .italian,
            stopWords: ["come", "cosa", "che", "quando", "dove", "chi", "perché", "quale", "ho", "hai", "ha", "sono", "sei", "è", "stato", "stata", "ero", "io", "mi", "mio", "mia", "miei", "mie", "me", "il", "lo", "la", "i", "gli", "le", "un", "uno", "una", "di", "del", "della", "in", "nel", "con", "su", "a", "al", "e", "o", "ultimo", "ultimamente", "periodo", "va", "vado", "fatto", "si", "molto", "tanto"],
            hardStems: ["stress", "preoccup", "ansi", "trist", "stanc", "esaust", "sopraff", "frustr", "arrabb", "pressione", "paura"],
            goodStems: ["felic", "gioi", "content", "grat", "tranquill", "rilass", "orgogli", "speranz", "divert"]),
        "pt": AskLexicon(language: .portuguese,
            stopWords: ["como", "que", "quê", "quando", "onde", "quem", "por", "porque", "qual", "eu", "me", "meu", "minha", "meus", "minhas", "tenho", "tem", "tive", "estou", "está", "estive", "sou", "é", "foi", "o", "a", "os", "as", "um", "uma", "de", "do", "da", "em", "no", "na", "com", "sobre", "e", "ou", "último", "ultimamente", "tempo", "vai", "vou", "feito", "se", "muito"],
            hardStems: ["estress", "preocup", "ansi", "trist", "cansad", "exaust", "sobrecarreg", "frustr", "irrit", "sozinh", "pressão", "medo"],
            goodStems: ["feliz", "alegr", "content", "grat", "tranquil", "relax", "orgulh", "esperan", "divert"]),
        "ru": AskLexicon(language: .russian,
            stopWords: ["как", "что", "когда", "где", "кто", "почему", "какой", "какая", "какие", "я", "мне", "меня", "мой", "моя", "мои", "моё", "был", "была", "было", "были", "есть", "в", "во", "на", "с", "со", "о", "об", "про", "и", "или", "а", "последнее", "время", "недавно", "идёт", "дела", "это", "так", "много", "у"],
            hardStems: ["стресс", "беспоко", "тревож", "грус", "устал", "измот", "перегруж", "раздраж", "одинок", "давлен", "страх", "волну"],
            goodStems: ["счаст", "радост", "рад", "доволь", "благодар", "спокой", "расслаб", "горд", "надежд", "весел"]),
        "ja": AskLexicon(language: .japanese,
            stopWords: ["最近", "よく", "どう", "何", "なに", "いつ", "どこ", "誰", "なぜ", "どんな", "私", "わたし", "僕", "俺", "は", "が", "を", "に", "で", "と", "の", "も", "か", "て", "い", "ます", "です", "した", "して", "いる", "ある", "た", "だ", "でし", "ましょ", "う"],
            hardStems: ["ストレス", "心配", "不安", "悲し", "疲れ", "疲労", "つら", "辛", "悩", "イライラ", "孤独", "怖"],
            goodStems: ["嬉し", "うれし", "幸せ", "楽し", "感謝", "穏やか", "リラックス", "誇り", "希望"]),
        "ko": AskLexicon(language: .korean,
            stopWords: ["어떻게", "무엇", "뭐", "언제", "어디", "누구", "왜", "어떤", "나", "내", "저", "제", "요즘", "최근", "은", "는", "이", "가", "을", "를", "에", "에서", "와", "과", "도", "했나요", "있나요", "어땠나요", "어때요"],
            hardStems: ["스트레스", "걱정", "불안", "슬프", "슬픔", "피곤", "지쳤", "지침", "벅차", "짜증", "외로", "힘들", "압박", "무서"],
            goodStems: ["행복", "기쁘", "기쁨", "즐거", "감사", "평온", "편안", "뿌듯", "희망"]),
        "zh": AskLexicon(language: .simplifiedChinese,
            stopWords: ["我", "我的", "最近", "怎么样", "怎么", "什么", "何时", "哪里", "谁", "为什么", "哪个", "得", "了", "的", "吗", "呢", "在", "是", "有", "和", "过", "吧"],
            hardStems: ["压力", "担心", "焦虑", "难过", "伤心", "累", "疲惫", "烦", "孤独", "害怕"],
            goodStems: ["开心", "高兴", "快乐", "幸福", "感激", "平静", "放松", "骄傲", "满意", "希望"]),
    ]

    private static func wordTokens(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map { text[$0].lowercased() }
    }

    static func localizedAskLean(of question: String, code: String) -> AskLean? {
        guard let lexicon = askLexicons[code] else { return nil }
        let tokens = wordTokens(question)
        let hits: ([String]) -> Bool = { stems in tokens.contains { token in stems.contains { token.hasPrefix($0) } } }
        if hits(lexicon.hardStems) { return .hard }
        if hits(lexicon.goodStems) { return .good }
        return nil
    }

    /// Ask outside English: Gemma copies one or two sentences; the app lists them under a fixed
    /// heading with each one's entry date in the user's locale. No "not written about" shortcut —
    /// see `ask` for why.
    static func localizedGroundedAsk(question: String, pool: [Entry]) -> LocalizedGrounded? {
        guard let code = groundedLocaleCode(for: pool, extraText: question), let loc = groundedLocales[code] else { return nil }
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: code)
        dayFormatter.setLocalizedDateFormatFromTemplate("d MMM")
        // Same mood routing as the English path: stress/worry questions quote hard-mood entries,
        // happy ones good-mood entries.
        var candidates: [Entry]
        switch localizedAskLean(of: question, code: code) {
        case .hard: candidates = pool.filter { $0.mood.map(MirrorTheme.negativeMoods.contains) ?? false }
        case .good: candidates = pool.filter { $0.mood.map { !MirrorTheme.negativeMoods.contains($0) } ?? false }
        case nil: candidates = pool
        }
        if candidates.isEmpty { candidates = pool }
        // Security rule 3: at most `maxLocalLLMEntryChars` of entry text. Whole entries in pool order
        // (most relevant first), so every option the grammar allows is in the text Gemma reads.
        var kept: [Entry] = []
        var keptChars = 0
        for entry in candidates {
            let chars = quotableText(of: entry).count + 5
            if !kept.isEmpty && keptChars + chars > maxLocalLLMEntryChars { break }
            kept.append(entry)
            keptChars += chars
        }
        candidates = kept
        let perEntry = candidates.map { ($0, groundedQuoteCandidates(of: $0)) }
        var options: [String] = []
        var dates: [String: String] = [:]
        for round in 0..<(perEntry.map(\.1.count).max() ?? 0) {
            for (entry, quotes) in perEntry where round < quotes.count && dates[quotes[round]] == nil {
                dates[quotes[round]] = dayFormatter.string(from: entry.createdAt)
                options.append(quotes[round])
            }
        }
        options = Array(options.prefix(groundedAskMaxOptions))
        guard !options.isEmpty else { return LocalizedGrounded(plan: .unsuitable, validator: nil) }
        let entriesText = cappedQuotableText(candidates)
        let message = "\(loc.pickAsk)\n\n\(loc.questionLabel) \(question)\n\n\(loc.entriesLabel)\n\(entriesText)"
        let grammar = #"root ::= q ("\n" q)?"# + "\n" + literalOnlyGrammar("q", options)
        return LocalizedGrounded(
            plan: .grammarConstrained(userMessage: message, grammar: grammar),
            validator: { text in
                var quotes: [String] = []
                for line in text.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
                    guard options.contains(line) else { throw InsightError.incompleteResponse }
                    if !quotes.contains(line) { quotes.append(line) }
                }
                guard (1...2).contains(quotes.count) else { throw InsightError.incompleteResponse }
                return ([loc.askPrefix] + quotes.map { "\(dates[$0] ?? "") – \(loc.open)\($0)\(loc.close)" }).joined(separator: "\n")
            }
        )
    }
}

// MARK: - Source disclosure (Sentinel X-ray)

extension InsightService {
    /// The verbatim system prompt an insight of this type was generated from,
    /// plus a `file:line` label. Read live from the same constant the generator
    /// uses (CLAUDE.md: prompts live in `InsightService.swift` only) — the
    /// Sentinel press-hold X-ray shows this so the generation is inspectable,
    /// never a paraphrase that can drift.
    /// `content` picks the Gemma variant for a grounded daily nudge — the "You wrote, \"…" shape
    /// only the grammar path produces — so the sheet never shows a prompt that wasn't sent.
    /// `engine` (`Insight.generatedByEngine`) says which engine wrote it: a grounded reflection that
    /// Foundation Models wrote came from the structured prompt, not from Gemma's instructions.
    static func systemPrompt(for type: InsightType, content: String? = nil, engine: String? = nil) -> (ref: String, body: String) {
        switch type {
        case .dailyNudge:
            if engine == LLMEngine.foundationModels.rawValue, let content, isGrammarGrounded(content) {
                // English and the other Foundation Models languages share one prompt; outside English it
                // also carries the "respond in <language>" line, found from the saved text's opener.
                let code = groundedLocales.first { content.hasPrefix($0.value.youWrote + $0.value.open) }?.key
                let instruction = code.flatMap { responseLanguageTarget(forCode: $0) }.flatMap { responseLanguageInstruction(for: $0, task: .dailyNudge) }
                return ("InsightService.swift · DAILY_REFLECTION_FM_SYSTEM", DAILY_REFLECTION_FM_SYSTEM + (instruction.map { "\n\n" + $0 } ?? ""))
            }
            if let content, let opener = groundedNudgeOpener(of: content) {
                return ("InsightService.swift · DAILY_NUDGE_GEMMA_INSTRUCTIONS", groundedNudgeInstructions(opener: opener))
            }
            if let content, let loc = groundedLocales.values.first(where: { content.hasPrefix($0.youWrote + $0.open) }) {
                return ("InsightService.swift · groundedLocales.pickNudge", loc.pickNudge)
            }
            return ("InsightService.swift:22 · DAILY_NUDGE_LEGACY_SYSTEM", DAILY_NUDGE_LEGACY_SYSTEM)
        case .weeklyDigest:
            if let content, content.contains("WHAT'S BUILDING: You wrote, \"") {
                if engine == LLMEngine.foundationModels.rawValue {
                    return ("InsightService.swift · WEEKLY_DIGEST_FM_SYSTEM", WEEKLY_DIGEST_FM_SYSTEM)
                }
                return ("InsightService.swift · WEEKLY_DIGEST_GEMMA_INSTRUCTIONS", WEEKLY_DIGEST_GEMMA_INSTRUCTIONS)
            }
            if let content, let match = groundedLocales.first(where: { content.contains($0.value.energyHard) || content.contains($0.value.energyGood) }) {
                if engine == LLMEngine.foundationModels.rawValue {
                    // Foundation Models outside English: the structured prompt plus the "respond in <language>" line.
                    let instruction = responseLanguageTarget(forCode: match.key).flatMap { responseLanguageInstruction(for: $0, task: .weeklyDigest) }
                    return ("InsightService.swift · WEEKLY_DIGEST_FM_SYSTEM", WEEKLY_DIGEST_FM_SYSTEM + (instruction.map { "\n\n" + $0 } ?? ""))
                }
                return ("InsightService.swift · groundedLocales.pickDigest", match.value.pickDigest)
            }
            return ("InsightService.swift:41 · WEEKLY_DIGEST_SYSTEM", WEEKLY_DIGEST_SYSTEM)
        case .monthlyReport:
            if let content, engine == LLMEngine.foundationModels.rawValue,
               content.contains("A MOMENT THAT SHIFTED SOMETHING: On ") {
                return ("InsightService.swift · MONTHLY_REPORT_FM_SYSTEM", MONTHLY_REPORT_FM_SYSTEM)
            }
            if let content, content.contains("WHAT YOU'RE BECOMING: You wrote, \"") {
                return ("InsightService.swift · MONTHLY_REPORT_GEMMA_INSTRUCTIONS", MONTHLY_REPORT_GEMMA_INSTRUCTIONS)
            }
            if let content, let match = groundedLocales.first(where: { content.contains($0.value.becomingSuffix) || content.contains($0.value.releaseFallback) }) {
                if engine == LLMEngine.foundationModels.rawValue {
                    let instruction = responseLanguageTarget(forCode: match.key).flatMap { responseLanguageInstruction(for: $0, task: .monthlyReport) }
                    return ("InsightService.swift · MONTHLY_REPORT_FM_SYSTEM", MONTHLY_REPORT_FM_SYSTEM + (instruction.map { "\n\n" + $0 } ?? ""))
                }
                return ("InsightService.swift · groundedLocales.pickMonthly", match.value.pickMonthly)
            }
            return ("InsightService.swift:84 · MONTHLY_REPORT_SYSTEM", MONTHLY_REPORT_SYSTEM)
        case .askResponse:
            if engine == LLMEngine.search.rawValue {
                return ("InsightService.swift · rankedAskAnswer", ASK_RANKED_DESCRIPTION)
            }
            if let content, content.hasPrefix(groundedAskPrefix) {
                return ("InsightService.swift · ASK_GEMMA_INSTRUCTIONS", ASK_GEMMA_INSTRUCTIONS)
            }
            if let content, let loc = groundedLocales.values.first(where: { content.hasPrefix($0.askPrefix) }) {
                return ("InsightService.swift · groundedLocales.pickAsk", loc.pickAsk)
            }
            return ("InsightService.swift:69 · ASK_SYSTEM", ASK_SYSTEM)
        }
    }
}
