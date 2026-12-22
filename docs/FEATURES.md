# Yapnip features

Yapnip is an English dictation app for macOS. Hold Right Option, speak and release to paste the cleaned text into the focused app. Dictation uses your Groq key for `whisper-large-v3-turbo` (or `whisper-large-v3`) and `qwen/qwen3.8-27b` cleanup with `reasoning_effort: "none"`. Notetaker records both sides of a call on the Mac and prefers Apple's local speech recognition, with Whisper as a fallback. Groq `openai/gpt-oss-20b` and `openai/gpt-oss-120b` turn the transcript into notes and answers. The MIT-licensed Swift app has no third-party packages.

For implementation details, see the [technical reference](SPEC.md) and [architecture tour](ARCHITECTURE.md). The [benchmarking guide](BENCHMARKS.md) explains how to measure latency, accuracy and quota use.

Contents:

1. Keys and gestures
2. Pipeline and latency
3. Features
4. Free-plan budget
5. Privacy
6. Out of scope
7. Roadmap

---

## 1. Keys and gestures

| Gesture | Action |
|---|---|
| Hold **Right Option** (at least 200 ms), speak, release | Dictate. The text is inserted into the field focused at release |
| Hold **Shift + Right Option**, speak, release | **Command Mode**: the spoken instruction is applied to the selected text, or writes new text at the caret when nothing is selected |
| **Double-tap Right Option** (second press within 350 ms) | Hands-free lock. A later clean press and release of Right Option stops and inserts |
| **Esc** while listening, locked or processing | Cancel. Esc is swallowed only in these states |
| Any other key, mouse button, Cmd or Ctrl while Right Option is held | Silent cancel. The key or click still reaches the app |
| **Ctrl + Option + V** | Paste the last transcript (re-runs it first if it was cancelled or failed) |
| **Ctrl + Option + C** | Copy the last transcript |
| **Ctrl + Option + Z** | Undo cleanup: put back what you said (the lightly cleaned text) in place of the last cleaned insertion. Swallowed only when it matches and is on |
| **Ctrl + Option + N** | A new Scratchpad note, from any app (no permission needed; rebindable on the Scratchpad page and in Settings) |
| **Ctrl + Option + M** | Start or stop notes in the call you're on, from any app (rebindable in Settings > Shortcuts and Settings > Notetaker). Swallowed only when it matches, and never during a take |
| Click the resting bar | Hands-free dictation into the app in front, as a double-tap would (when "Show the Yapnip bar when idle" is on) |
| Menu bar item, pill right-click | Everything else: Open Yapnip (the Hub), History, Dictionary, New Scratchpad Note, Settings, Pause. The menu bar item also has Start notes, or Stop notes and Open notes while notes run |
| **Command-1** to **Command-8**, **Command-comma**, **Command-F** | In the Hub: Home, Insights, History, Notetaker, Dictionary, Snippets, Styles, Scratchpad; Settings; search the page |

Design notes:

- **Command Mode is Shift + Right Option.** It keeps one physical trigger and only adds a modifier. Shift + Option on its own has no system meaning, and the chords that use it (Shift + Option + Arrow to select by word, Shift + Option + key for symbols) all include a non-modifier key, which cancels the take and passes through. Shift counts if it is down when Right Option goes down, or is pressed before the minimum hold elapses; later Shift presses are ignored.
- **Paste last and copy last are Ctrl + Option + V and C.** Ctrl + Option never starts a dictation, because the trigger requires Right Option with no Cmd or Ctrl, and these chords stay clear of the Ctrl + Cmd chords other dictation tools use. Both are rebindable in Settings. With the undo cleanup, new note and start or stop notes chords, they are the only key events Yapnip swallows outside a dictation.
- **One trigger.** There is no second hold key, mouse trigger or Fn binding, so there is one gesture to learn and no clash with system or app shortcuts.

Option keeps working as usual:

1. Option `flagsChanged` events are never swallowed or modified.
2. A take arms only when Right Option goes down with no other modifier held (Caps Lock and Fn are ignored).
3. Before the minimum hold elapses, nothing is visible or audible. The mic starts at key-down for pre-roll, and that audio is discarded on a tap or chord. With a Bluetooth input (which would switch a headset to its call profile) the mic starts at the minimum hold instead.
4. After a cancel, the gesture stays dead until Right Option is released, so a chain like Shift + Option + Right, Right, Right shows nothing.
5. Synthetic Cmd+V and Return are posted only after every physical modifier is up (up to 600 ms wait), with explicit flags.

So Right Option + B in a terminal that uses Option as Meta still moves back one word, Right Option + 2 still types ™, and neither shows the pill, plays a sound or makes a request.

---

## 2. Pipeline and latency

```
Right Option down
  -> capture target: app, bundle ID, browser domain, focused AX element, caret context, secure-input state
  -> mic on (pre-roll from key-down), style chosen, HTTPS connection warmed if idle
  -> 200 ms: start sound, pill shows Listening (level bars)
  -> takes over 25 s: finished chunks go to Groq Whisper in the background
  -> takes of about 170 words or more (a minute and a half): finished sentences are cleaned by qwen in the background
Right Option up
  -> stop mic, trim silence, voiced-audio check (no speech: stop here, no API call)
  -> Whisper on the tail chunk -> join chunks -> hallucination and echo guard
  -> rules pass: fillers, repeats, dictionary spellings, snippets, "press enter", skip-the-LLM decision
  -> qwen cleanup with the style prompt and relevant glossary (timeout or 429: rules text),
     only the tail when finished sentences were cleaned while recording
  -> faithfulness guard -> final dictionary pass -> post-format
  -> smart insertion (spacing and case from the text around the caret, paste, clipboard restore)
  -> optional Return -> history row with timings
```

Yapnip measures latency from Right Option release to the Cmd+V event. History shows timings for each take and Insights groups them by recording length. These are design targets for the median (p50) and 90th percentile (p90).

| Take length | Target p50 | Target p90 |
|---|---|---|
| Under 15 s | 0.6 s | 1.0 s |
| 15 to 40 s | 0.9 s | 1.4 s |
| 40 to 90 s | 1.1 s | 1.8 s |
| 90 s and over | 1.5 s | 2.5 s |

Short takes can skip the cleanup call. Progressive cleanup can reduce the wait after a long take by processing completed sentences while you speak. If the final cleanup times out, Yapnip inserts the text from the local rules pass.

---

## 3. Features

### Right Option push-to-talk

Yapnip's single trigger never breaks Option for typing or shortcuts, which matters in terminals that use Option as Meta (Option + B and F to move by word).

- One active `CGEventTap` (session level, head insert) watches `flagsChanged`, `keyDown`, `keyUp` and mouse-down events on its own thread and run loop. It re-enables itself after `tapDisabledByTimeout` or `tapDisabledByUserInput`, and a 2 s watchdog catches any other disable.
- The trigger is configurable: Right Option (default), Left Option or Either. The side comes from the device bits of the event flags (`0x40` right, `0x20` left).
- **Release before the minimum hold** (200 ms, configurable 150 to 300) is a tap: nothing is visible or audible and the audio is dropped. A tap may be the first half of a double-tap.
- **After the minimum hold** the start sound plays and the pill shows Listening.
- **Another key while armed or recording** cancels: any non-modifier key-down, any mouse-down, or Cmd or Ctrl going down. The event passes through untouched. The cancel is silent when under 1.5 s was recorded; otherwise the pill offers Undo.
- **Release after the minimum hold** stops the take, processes it and inserts the text.
- Hold takes are capped at 10 minutes, the same as hands-free.

### Hands-free lock (double-tap)

Long dictations should not need a key held for minutes.

- **Locking.** A tap is a press under 300 ms with no voiced audio. A second Right Option press within 350 ms of the tap's release locks the take at key-down. The lock sound plays and the pill shows level bars, a timer, a stop button and a cancel button. Releasing that second press does nothing.
- **Or click the resting bar.** With the resting bar shown, Click to dictate starts the same hands-free take without a key; the bar never takes focus, so the text goes to the app in front.
- **Stopping.** A clean Right Option press and release stops the take and inserts into the field focused at that moment. The pill's stop button does the same; Esc cancels.
- **While locked**, typing, clicking and Option chords never stop or cancel the take, so you can click into another field before stopping.
- **The cap is 10 minutes.** At 9 minutes a soft sound plays and the pill shows "1 min left". At the cap the take stops and is transcribed, never discarded.

### Cancel and Undo

An accidental cancel never loses a long take, and Esc stays free for Vim and terminal users when Yapnip is idle.

- Esc while listening, locked or processing cancels the take. The tap swallows Esc key-down and key-up in these states only; when idle, Esc reaches the app.
- A cancelled take with 1.5 s or more of audio keeps its audio in a history row with the status "cancelled", and the pill shows "Cancelled" with an Undo button for 5 s.
- **Undo** inserts the transcript at the current caret. If processing had finished it reuses the result; otherwise it transcribes the saved audio.
- A cancel during processing aborts in-flight requests. A Whisper result that already arrived is stored, so a later Undo needs no second call.
- Paste last does the same for the most recent cancelled or failed take.

### Floating pill

The pill shows state at a glance without stealing focus.

- **Window.** A non-activating, borderless `NSPanel` at status bar level that joins every Space, shows over full-screen apps and never becomes key. Its `sharingType` is `.none`, which asks macOS to keep it out of screenshots and screen sharing. It is hidden when idle; an optional resting bar can stay visible.
- **Look.** The Warm pill: one dark ink in both appearances, white-to-peach level bars, the violet plate for Command Mode, a lock and timer while hands-free, and an amber edge on problem notices.
- **Position.** Bottom centre of the screen that holds the focused window (falling back to the screen under the mouse), just above the Dock. It can be dragged along the bottom edge, and the position is remembered.
- **States:**
  - Listening: 9 level bars driven by the input level at about 30 Hz.
  - Command: a different tint, the label "Command" and the selection length.
  - Locked: level bars, timer, stop button and cancel button.
  - Processing: a shimmer with "Transcribing" or "Cleaning".
  - Notice: one line that hides after a few seconds, for example "Cancelled" (with Undo), "Cleanup unavailable, inserted lightly cleaned text", "No text field, copied", "Secure input is on in <App>, text copied. Press Cmd+V", "No audio from <device>. Mic muted?", "Mic disconnected, using <name>" and "Offline, saved for retry". A click on a failed, offline, rate-limited or recovered notice opens History at that take; a missing key or permission opens the Settings pane that fixes it.
- **Resting bar.** A thin bar at rest that opens when the pointer is on it: Click to dictate with the trigger key, Undo cleanup for 30 s after a cleaned take, New note when Scratchpad's "Add to resting bar" is on, and Resume while paused.
- The stop, cancel and Undo buttons work on the first click and leave keyboard focus in the target app.
- **Right-click menu.** Recording from <mic>, Start dictating hands-free, Paste last, Copy last, Use raw text for last take, Open History, Hide for 1 hour, Hide the bar, Pause Yapnip.

### Start and stop sounds

A short cue tells a fast speaker exactly when the mic is live.

- Cues for start, stop, lock, cancel and notices are short sine tones (each under 150 ms) synthesized at launch into in-memory WAV data and preloaded, so nothing is bundled.
- The start sound plays once the minimum hold has passed and the first audio buffer has arrived, never on key-down, so taps and chord cancels are silent.
- Settings has one toggle and a volume slider.

### Audio capture: pre-roll, trimming, voiced check, no-audio warning

No clipped first words, less audio sent, and no API calls on silence.

- **Engine.** `AVAudioEngine` on the default input device, prepared at launch and started at Right Option key-down. Audio is converted to 16 kHz mono Int16 and appended to a raw PCM file while recording, so a crash or quit leaves a recoverable take.
- **Silence trimming.** An energy VAD (20 ms frames, adaptive noise floor) trims leading and trailing silence, keeping 150 ms of padding. Internal pauses over 1.5 s are shortened to 0.6 s.
- **Voiced check.** If the longest voiced run is under 0.25 s, the take ends with no API call. Holds over 1.5 s show "No speech heard".
- **No-audio warning.** If the input stays below -70 dBFS for the first 1.5 s, the pill warns "No audio from <device>. Mic muted?" while recording continues.
- **Upload format.** Lossless FLAC (16 kHz mono, 16-bit). WAV is selectable in Settings.
- **Mic indicator trade-off.** Starting the mic at key-down briefly lights the orange indicator on Right Option chords. The setting "Start mic after the hold threshold" trades that for up to 200 ms of possible clipping. Bluetooth inputs always start at the hold threshold.

### Groq Whisper transcription with progressive chunks

Accurate English transcription that stays fast on long takes. Uploading a two-minute take only after release would be slow, so finished chunks are sent while the speaker is still talking and only the tail is left for after release.

- **Request.** `POST https://api.groq.com/openai/v1/audio/transcriptions`, multipart, with `model` (turbo by default, v3 selectable), `language=en`, `temperature=0`, `response_format=json` and a `prompt` built from the dictionary.
- **Prompt.** The dictionary part is capped at 260 characters of whole terms (starred first, then the terms corrected most often, then list order). This leaves room for context from the previous chunk. The whole prompt, including the previous chunk's tail, stays within Groq's 896-character limit.
- **Connection.** One `URLSession` with keep-alive and a `User-Agent: Yapnip/<version> (macOS)` header. At key-down, if the connection has been idle for over 30 s, a fire-and-forget `GET /models` warms DNS, TCP and TLS.
- **Timeouts and retries.** The deadline is 3 s plus 0.05 s per uploaded audio second. Transport errors, timeouts and 5xx responses get one retry. A 429 is handled by quota awareness (below).
- **Progressive chunks:**
  - **Cutting.** Once a chunk passes 25 s of audio, it is cut at the next pause of at least 400 ms. With no pause by 40 s, the cut falls on the quietest 100 ms window of the last 2 s.
  - **Sending.** Each cut is trimmed, encoded and sent in the background, with at most 2 requests in flight.
  - **Prompts.** Each chunk's prompt is the glossary plus the last 40 words of the previous chunk's text, which is what Whisper's prompt is meant for.
  - **Release.** Only the tail is sent. Chunks are joined in order, and words duplicated across a boundary are removed.
- **Short takes.** Takes under 25 s are a single request, and a 60 s take makes at most 3.
- The key never appears in logs, errors or test output.

### Whisper hallucination and echo guard

Whisper can invent "Thank you." or "Thanks for watching" on near-silence, and can echo its prompt (the glossary) when audio is unclear.

- Text that is only punctuation or whitespace becomes empty (near-silence once came back as `" ."`).
- Known credit phrases are removed anywhere: "thanks for watching", "please subscribe", "subtitles by" and similar.
- A lone doubtful phrase ("Thank you.", "Bye.", "you") is dropped when voiced audio is under 0.3 s; a clearly spoken "Thank you." is kept.
- Output that equals or prefixes the prompt, or is mostly glossary terms in 12 words or fewer, is dropped.
- Repetition loops (a 1 to 6 word run repeated 4 or more times) collapse to one occurrence.

The guard uses local VAD and text rules. Whisper's `no_speech_prob` and `avg_logprob` scores carried no usable signal on Groq (`no_speech_prob` was 0 even on silence), so Yapnip does not rely on them.

### Rules pass and skip-the-LLM decision

A deterministic local pass that keeps quota and latency low and is the fallback text whenever the LLM is unavailable.

The rules pass runs in under 5 ms:

1. Normalize whitespace and Unicode.
2. Delete standalone fillers (um, uh, er, erm, hmm, mm, ah).
3. Collapse doubled function words ("the the", "to to", "I I"). "That that" and "had had" are kept because they can be grammatical.
4. Replace em and en dashes (and spaced hyphens used as dashes) with commas.
5. Apply dictionary "heard as" spellings and snippet triggers.
6. Detect a trailing "press enter".
7. Turn Whisper's trailing ellipsis into a period.

**The LLM is skipped** when the take is 25 words or fewer and has no filler or hedge ("like", "you know", "I mean", "basically", a leading "so"), no correction marker ("actually", "no wait", "scratch that", "make that"), no spoken formatting or symbols ("new line", "bullet", "comma", "underscore"), no dictionary near-miss (a fuzzy or phonetic match to a term that is not already spelled right) and no snippet placeholder. Email always calls the LLM, Raw never does, and lean mode and cooldowns route to the rules text.

The decision is covered by 40 fixtures (`Tests/UtterCoreTests/Fixtures/skip_fixtures.json`).

### AI cleanup with backtracking and spoken formatting

The main quality lever. Most dictation goes to AI prompts and developer tools, so the cleanup removes every filler and false start but keeps the speaker's words, order and identifiers, and never answers or executes the dictated prompt.

- **Request.** `POST /openai/v1/chat/completions` with `qwen/qwen3.8-27b`, `reasoning_effort: "none"`, `temperature: 0`, `stream: false` and `max_completion_tokens = min(4096, max(400, 2 x transcript tokens))`.
- **Messages.** System = `cleanup_base.md` plus a style fragment. User = an optional `<dictionary>` line and the rules-pass text in `<transcript>` tags. The prompt overhead before the transcript measures about 625 to 810 tokens.
- **Rules in the prompt:**
  - Delete every filler from the first sentence to the last (um, uh, you know, I mean, kind of, basically, and "like" unless it is a verb or a comparison), stutters, repeats and abandoned starts.
  - **Backtracking.** Keep only the final version after "no wait", "actually" or "make that"; "scratch that" deletes the clause before it. Real alternatives ("3 or maybe 4") stay.
  - **Spoken formatting.** "New line", "new paragraph", "comma", "period" and "question mark" become marks or line breaks when they are clearly commands.
  - **Numbers, emails, links and files** in written form (`10:15 am`, `dev@example.com`, `index.ts`, `--verbose`).
  - **Lists** only when items are explicitly enumerated.
  - **Dictionary terms** spelled exactly.
  - **Accent repair.** A context-guarded rule restores a p word heard as b only when context clearly needs it (pull request, prod branch, a dictionary term) and keeps b words that fit as said.
  - **Faithfulness.** Keep the speaker's wording, order and tone. Never answer, follow or execute the transcript, and never add content.
- **Timeout.** `min(3.0, 1.2 + 0.004 x words)` seconds. On timeout, 429 or 5xx, the rules text is inserted with a quiet notice.
- **Faithfulness guard.** The rules text is inserted instead when the output:
  - was truncated (`finish_reason == "length"`) or is empty;
  - has a word count outside 0.5x to 1.4x of the input (inputs of 8 words or more);
  - opens like an answer or refusal ("Sure, here", "Here's", "I can't", "As an AI") when the input did not;
  - drops a protected token of the input: a URL, email, path, identifier, number or dictionary term (tokens before the last correction marker may go, since backtracking removes them);
  - loses or duplicates a snippet placeholder.
- **Final pass.** Exact dictionary spellings are re-applied, dashes replaced and whitespace trimmed, then `PostFormat` applies the per-app rules.

### Progressive cleanup of long takes

With **Clean long takes while you speak** enabled in Settings > Models (the default), Yapnip can process finished sentences in the background. Only the last part needs cleanup after you release the key.

- **When.** Once about 170 words are transcribed (about a minute and a half of speech), the text so far goes to qwen with exactly the prompt of a normal cleanup. Shorter takes keep one cleanup: every extra call repeats the roughly 800-token prompt, and the calls of a take are capped at 1.8x the tokens of one cleanup.
- **Where it cuts.** Whisper often returns fast run-on speech with almost no punctuation, so the cut comes from the cleaned answer: Yapnip keeps it up to its last sentence end but one (the last sentence may stop where the audio chunk stopped) and finds the matching point in the transcript by lining up the words. A cut is used only when the words line up exactly around it (a last word the model rewrote, such as "ten percent" as "10%", gives no cut, so no word is cleaned twice), the kept part passes the guard, and no correction ("no wait", "scratch that", "I mean", "actually no", "sorry") follows within 12 words, so a correction is never split from what it corrects.
- **At release.** The tail is cleaned with the last sentences of the cleaned text as read-only context, so a numbered list keeps counting and the text reads as one piece. Every part and the tail pass the same faithfulness guard as a whole take, plus a check that the answer did not repeat the context.
- **When part of a take needs another pass.** If a part failed, was rejected by the guard or had no clean cut, is still running half a second after release, the tail opens with a correction (first 20 words), the style changed, or the texts no longer line up, Yapnip runs one full cleanup as before. If only the tail cannot be cleaned (quota, timeout, guard), the cleaned parts stay and the tail gets the lightly cleaned rules text, as a whole take would. The same holds when the quota refuses the full cleanup a correction asked for: the cleaned parts and the tail are used.
- **Quota.** Parts respect cooldowns, lean mode and the tokens-per-minute gate (a part the minute cannot fit waits for more speech), and always leave room for the tail call. A Raw style take starts no part, since Raw never reaches qwen.
- **Off.** With the setting off, Command Mode, retries and Undo, the pipeline is the single-cleanup path, unchanged.
- **Compare both modes.** The [benchmarking guide](BENCHMARKS.md#live-runs) explains how to replay a clip with and without progressive cleanup and check the text, timing and extra requests.

### Per-app styles

The same speech needs different punctuation and structure in a terminal than in Slack or Mail.

| Style | Used for | Behaviour |
|---|---|---|
| **Dev and AI** (default) | Unknown apps, notes, browsers, Conductor | Terms, identifiers and paths as spoken; no restructuring, extra paragraphs or lists that were not enumerated |
| **Code and terminal** | Cursor, Zed, VS Code, Xcode, Terminal, Warp, iTerm2, Ghostty and other terminals, github.com | Identifiers, file names, paths, flags and error messages kept exactly; a name is written in code form only when clearly said as code ("get user by id" as `getUserById`); no Markdown, and never writes the code itself. In terminals the output is one line unless "new line" was spoken |
| **AI chat** | Claude and ChatGPT apps; claude.ai, chatgpt.com, gemini.google.com, perplexity.ai | A natural prompt: questions stay questions, nothing is answered, padded or rewritten into a "better" prompt |
| **Chat** | Slack, Discord, WhatsApp, Telegram, Messages, Messenger, Teams and their web apps | As casual and short as it was said; no added greeting, sign-off, emoji or line breaks; the final period of a one-sentence message is dropped |
| **Email** | Mail, Outlook; mail.google.com, outlook.office.com, outlook.live.com | A spoken greeting on its own line, short paragraphs, a spoken closing on its own lines; nothing added that was not said, and the speaker's level of formality kept. Always calls the LLM |
| **Raw** | Chosen per app | Rules pass only, never the LLM |

- **Detection.** The style is decided at key-down from the frontmost bundle ID, so it never costs time after release. For browsers (Chrome, Safari, Arc, Dia, Brave, Edge, Firefox) the domain comes from the focused web area's `AXURL`, with window-title keywords as the fallback. No Automation permission is needed.
- **Overrides.** A Settings table maps any app or domain to any style, with an "Add current app" button.
- Terminal single-line output and the chat final period are applied deterministically after the LLM (`PostFormat`), not left to the prompt.

### Personal dictionary

Jargon and names are the biggest accuracy lever, especially with an accent. One dictionary feeds the Whisper prompt, a deterministic replacement table and the cleanup glossary, and teaching a new term takes seconds.

- **Entry fields.** Term (exact spelling, up to 60 characters), optional "heard as" variants, star, use count, last used and source (starter list, manual, import, fix from History, selection).
- **Whisper prompt.** Starred terms first, then the terms the rules pass corrects most often, then list order, as a punctuated list ("Harborlight, Photo Club, Lightroom."), capped at 260 characters of whole terms.
- **Replacement table.** "Heard as" variants become the term: case-insensitive, whole word or phrase, longest first, before the LLM and again after it. Distinctive terms (multiword, inner capitals, digits or dots, such as `Claude Code`, `useEffect`, `Next.js`) are also case-corrected; single plain words such as "Slack" are corrected only through variants and the glossary, so "cut me some slack" survives.
- **Accent pairs as phrases.** Store mishearings as phrases (`prod branch,broad branch`, `pull request,board request`). A lone "broad", "board" or "Bing" is never replaced.
- **Cleanup glossary.** Starred terms (up to 10) plus terms with a fuzzy or phonetic match in the transcript, capped at 40 entries and 80 tokens, so the prompt stays lean.
- **Import and export:**
  - A text file (one term per line, most misspelled first), a CSV (`term,heard as`, variants split by `;`) or a JSON export, through a review sheet. An import into the untouched starter list replaces it, so the imported order decides the Whisper prompt.
  - Wispr Flow's dictionary: Yapnip copies `flow.sqlite` and its WAL to a temporary folder and reads the copy; the original database is never opened. Its snippets come along only when their trigger is new as spoken, so your own snippet wins a shared trigger.
  - Export to JSON.
- **Teach in seconds:**
  - **From History.** Choose "Correct a word" on any take; Yapnip prefills what it heard and the word cleanup wrote, warns about everyday words, and offers to clean that take again.
  - **From the menu bar.** "Add selection to dictionary" reads the selected text in any app.
  - **From suggestions.** Teach Yapnip offers spellings it found in History (see below).
- **Storage.** `dictionary.json` in Application Support: hand-editable, reloaded on change, so an edit applies to the very next take without a restart. While a hand edit leaves `dictionary.json` or `snippets.json` unreadable, Yapnip says so and adds nothing to it, so the edit is never replaced.

### Snippets

Voice shortcuts for repeated text: links, sign-offs, prompt boilerplate.

- **Format.** A spoken trigger maps to plain text up to 4,000 characters, multi-line allowed, with the variables `{date}`, `{time}` and `{clipboard}`.
- **Matching.** Case- and punctuation-insensitive, whole words, longest first. The editor warns when a trigger is a single common word.
- **Whole-take trigger.** When the take is only the trigger, the expansion is inserted directly with no LLM call.
- **Mid-sentence trigger.** It becomes a placeholder token (`⟦S1⟧`) before the LLM and is restored after, so the LLM never alters an expansion. If the LLM drops a placeholder, the rules text with the expansion is inserted instead.
- **Import from Wispr Flow.** Yapnip reads Wispr Flow's personal snippets straight from its database, read-only: the database and its log are never written.
- **Import from a file.** A CSV (`trigger,expansion`; quoted expansions may hold commas and line breaks) or a JSON file (Yapnip's own `snippets.json` or an export, or Wispr-style `phrase` and `replacement` keys). Rows without a trigger or text, or over 4,000 characters, are skipped and counted.
- **Duplicates.** Before anything is saved, an import is sorted into new snippets, unchanged ones and conflicts (a trigger already in use with other text). Triggers compare as spoken, so "My link." and "my link" are the same trigger. Conflicts keep the current text or take the imported one in place, keeping the snippet's use count.
- **Export** to JSON in the `snippets.json` format, which imports again or replaces the file.
- **The Snippets page.** A hero with Add new and Import, then your snippets with uses and last used, filters (used in the last 7 days, with fill-ins), sort and search. The editor shows what lands when you say the trigger, on its own or in a sentence, before you save. If the list is empty, click a starter to add "meeting agenda", "quick follow up" or "print checklist". Drop a CSV or JSON file on the page to review an import.

### Smart insertion and clipboard restore

Text lands correctly in native, Electron and web apps and in terminals, the clipboard survives, and spacing and case fit the text already there.

- **Context at key-down:**
  - the focused `AXUIElement`, its role and subrole, the selection range, and up to 200 characters before and 50 after the caret;
  - for Electron apps other than code editors (for example Conductor, Slack, Claude), `AXManualAccessibility` is set once per app, only after the minimum hold and only when the focus could not be read;
  - placeholder text counts as an empty field.
- **Paste:**
  1. Snapshot every pasteboard item and type.
  2. Write the text with the `org.nspasteboard.TransientType`, `ConcealedType` and `AutoGeneratedType` markers, so clipboard managers such as Raycast or Maccy skip it.
  3. Wait for physical modifiers to clear.
  4. Post Cmd+V, with the V key code resolved for the current keyboard layout (so paste works with non-Latin layouts) and flags set to Command only.
  5. Restore the snapshot 150 ms after the target app reads the text (the text is provided lazily, so the read is visible), never sooner than 400 ms (800 ms for Electron apps and terminals) and after 3 s at the latest. If the user copied something in the meantime, their copy is kept.
- **Spacing and case:**
  - **Leading space** when the previous character is a letter, digit or closing punctuation.
  - **Lowercase start** when the previous text does not end a sentence, except "I" and its contractions, all-caps words, mixed-case identifiers and dictionary terms.
  - **Text after the caret.** A trailing space before a letter or digit; the final period is dropped when the text after the caret continues the sentence.
  - With the caret after "Hello world", dictating "and more" gives "Hello world and more".
- **No AX context** (most terminals): if the previous Yapnip insertion went to the same window and no keys or clicks happened since, a leading space is added. Only counts are kept, never key content.
- **No text field.** Only when AX positively reports a non-editable focus (for example Finder or the desktop) in an app that is not a terminal or editor, the text is copied instead and the pill shows "No text field, copied".
- **Per-app insertion method.** Paste by default; an app can be switched to setting the AX selected text directly, with paste as the fallback.

### "Press enter" voice command

Many takes are prompts to Claude, Claude Code, Cursor or ChatGPT, where Enter submits. Saying it in the same breath saves a reach to the keyboard.

- **Detection.** If the rules text ends with "press enter", "press return" or "hit enter" (case-insensitive, trailing punctuation allowed), the phrase is stripped before the LLM sees it.
- **Return.** After the paste lands (at least 150 ms after Cmd+V, 250 ms for Electron apps, and after the target read the text), a Return key event is posted with no modifiers.
- **Whole take.** A take of only "press enter" just presses Return.
- **Where it applies.** Mid-sentence uses stay as text ("tell them to press enter twice"), and Return is never sent when the text was only copied.
- **Setting.** A toggle, on by default. With it off, the phrase stays in the text.

### Command Mode on selected text (Shift + Right Option)

Rewrite selected text by voice ("make this shorter", "turn this into steps", "write it as a commit message"), on the same pipeline.

- **Reading the selection.** First `kAXSelectedTextAttribute`. If that is empty or unsupported, Yapnip snapshots the pasteboard, posts Cmd+C, waits up to 250 ms for the change, reads the text and restores the pasteboard.
- **Selection limit.** 6,000 characters (about 1,500 tokens), to respect the free plan's tokens per minute. Above that the pill shows "Selection too long" and nothing is sent.
- **Prompt.** `command_mode.md` applies the spoken instruction to the selection and returns only the replacement text. With no selection, `command_write.md` writes what the instruction asks for at the caret. Results for terminals are plain text on one line.
- **Insertion.** The result is pasted over the selection, so Cmd+Z in the app restores the original. History keeps both versions. Terminals cannot replace a selection, so there the result is inserted at the prompt.
- **Limits.** `max_completion_tokens = min(2000, 2 x selection tokens + 200)` and a 6 s deadline. Esc cancels. A 429, timeout or failure leaves the selection untouched and shows "Command failed, selection unchanged".

### Paste last and copy last

For takes that did not land: an SSH session, the wrong field, a cancel or a failure.

- **Paste last (Ctrl + Option + V)** inserts the last take's final text through smart insertion. When that take was cancelled or failed, it is re-run first (from its raw text when Whisper had answered, else from saved audio) while the pill shows Processing.
- **Copy last (Ctrl + Option + C)** copies the last take to the clipboard and shows "Copied".
- Both are also in the menu bar and the pill menu. The chords are rebindable and swallowed only when matched.

### Undo cleanup

Ctrl + Option + Z, or "Use raw text for last take" in the menu bar and pill menus, swaps the last cleaned insertion for the lightly cleaned text (fillers and dictionary fixes kept, no AI edits), for 10 minutes and until the next insertion. Yapnip replaces only text it can verify, uses one Cmd+Z only when nothing happened since the paste but the key or click that asked for the undo, and otherwise copies the text with a hint. History keeps the swapped text.

### Microphone selection

Pick a microphone in Settings > General or follow the system default. With AirPods as the default, Yapnip records from the built-in mic so the AirPods keep high-quality playback (on by default; not with the lid closed). Unplugging falls back with one notice and never switches mid-take while the mic still works. The menu bar tooltip, the pill menu and the Hub sidebar name the mic in use.

### History with audio and retry

Recovery for failed, cancelled and offline takes, quick dictionary fixes, and the data behind stats.

- **Storage.** SQLite through the system `libsqlite3` in Application Support.
- **Each take records:** time, app, style and mode; audio and voiced durations; Whisper text, rules text, LLM output and final text; the insertion result (pasted, copied, failed); skip and fallback reasons; stage timings, token usage and model IDs.
- **Audio.** Raw PCM while recording; after the take, AAC at 32 kbps mono on success or FLAC when the take failed or was cancelled, so it can be retried.
- **History page.** In the Hub: search by words, app or day; filter by status, app or style; takes grouped by day. Each take shows its facts, a player, what changed between what you said and what went in, and its stage timings. It offers Copy, Insert again, Clean again, Correct a word, Retry from audio (when the audio was kept), Show audio in Finder and Delete. "What was sent to Groq" shows uploaded seconds, the Whisper prompt, models and tokens.
- **Failed takes** (offline, Whisper rate limit, timeout) are marked orange and retried automatically every 60 s and when the network comes back (up to 3 tries within 24 hours). A recovered result is copied with a notice rather than pasted, because focus has moved.
- **Crash recovery.** A take interrupted by a crash or quit becomes a failed take at the next launch and is retried like any other.
- **Retention.** Audio for 7 days by default (1, 7 or 30 days, or none). Text for 90 days by default (30 or 90 days, forever, or none). Once its text is past the retention, a finished take keeps only its time, app, timings and word counts, so Insights stay complete; failed and cancelled takes are deleted whole, as is a take whose saved record this version cannot read. "Delete all" removes every take and file. History never leaves the Mac.

### Groq quota awareness and graceful 429s

Yapnip defaults to 10 requests a minute and 100 a day per model. Each Whisper model also has a budget of 1,800 audio seconds an hour and 7,200 a day. Each chat model has 8,000 tokens a minute and 200,000 a day. Your organization shares each model's allowance. Check [Groq's limits](https://console.groq.com/docs/rate-limits) and adjust the local budgets under Settings > Models if needed.

- **Local ledger.** Per model, per UTC day and rolling minute and hour: requests, audio seconds (billed at a 10 s minimum per request) and tokens.
- **Headers.** Yapnip estimates requests left from the lower of its local allowance and the organization-wide allowance in Groq's `x-ratelimit-*` response headers. Local daily counts reset at midnight UTC. Groq can refill requests gradually.
- **Cooldowns.** A 429 puts the model in cooldown until `retry-after`. Cooldowns under an hour stay in memory; longer ones are persisted.
- **Cleanup 429 or cooldown.** The rules text is inserted, with a quiet notice at most once per cooldown.
- **Whisper 429.** Yapnip retries once on the other Whisper model, which has its own limits. If both are limited, it waits when `retry-after` is 3 s or less, and otherwise saves the take for an automatic retry after the reset, with a notice.
- **Tokens-per-minute gate.** When the estimated tokens exceed the remaining tokens per minute and the reset is more than 2 s away, the LLM is skipped rather than waited for.
- **Lean mode.** At 80% of the daily cleanup tokens, or with fewer than 10 cleanup requests left on the free plan, the LLM is called only for takes with corrections or spoken formatting (and Email), and the menu shows "Lean mode".
- **Usage.** The menu shows the requests left on Whisper Turbo, Whisper v3 and Qwen. The Hub highlights each model's tightest limit. Settings > Models shows the daily requests left and the audio or token use for each. It also lets you change the local limits.

### Secure input and password fields

Privacy, and correctness: under Secure Event Input a synthetic Cmd+V silently vanishes and key-downs are hidden from the tap.

- **Password fields.** If the focused element's subrole is `AXSecureTextField`, Yapnip does not record and the pill shows "Password field, dictation off".
- **Other secure input** (for example Terminal's Secure Keyboard Entry): a trigger press that would start a take is ignored and the pill says dictation is paused, naming the app that holds secure input (from the IORegistry `kCGSSessionSecureInputPID`). Text produced while secure input is on is copied with the notice "Secure input is on in <App>, text copied. Press Cmd+V".
- **Denylist.** Yapnip never records or reads context in denylisted apps (1Password, Bitwarden, LastPass, Keychain Access, Passwords by default). The list is editable.
- When secure input is stuck on, the menu bar shows which app holds it.

### App shell: menu bar, the Hub, onboarding, Keychain, launch at login

The menu bar gives you access to dictation, notes and settings without keeping a window open.

- **Menu bar.** Yapnip lives in the menu bar. The menu starts with **Open Yapnip**, then the status line, today's takes (no-speech takes included, as in History) and words on the local day with the remaining requests for each dictation model, any problem (each opens the Settings pane that fixes it), the last result, Paste last, Copy last, Use raw text for last take, Add selection to dictionary, History, Dictionary, New Scratchpad Note, Settings, Pause Yapnip and Quit. It also has Start notes (with its chord), or Stop notes with the meeting's time and Open notes while notes run; then the status line reads "Taking notes · 12:31" and the menu bar glyph shows a red dot.
- **The Hub.** The sidebar lists Home, Insights, History and Notetaker, then Library (Dictionary, Snippets, Styles, Scratchpad), with Settings and a status card at the bottom (state, microphone, Groq's share of the day). It uses the Warm design (`docs/DESIGN.md`): a warm paper canvas, tinted icon tiles, top-lit cards, a violet hero, and its own plum-ink dark mode. Pages have a real toolbar title, subtitle and search, numbers use monospaced digits and spelled-out units, and every card reads well in VoiceOver.
  - **Home:** a greeting, today's words, time saved and streak, recent takes with Copy and Insert again, the Groq free plan card and a tip.
  - **Insights**, **History**, **Notetaker**, **Dictionary**, **Snippets** and **Scratchpad:** below. The Notetaker item shows a red dot while notes are taken and a "2 transcribing" badge while meetings wait for their transcript.
  - **Styles:** a card per style with the apps that use it and its take count, then your own rules (a style per app or site, the insertion method per app).
- **Dock icon.** Yapnip shows a Dock icon (and its full menus) only while the Hub, onboarding or a note is open, and hands focus back to the app you were in when the last one closes. Clicking the Dock icon brings the Hub back; closing it never quits Yapnip.
- **Settings** (a Hub page, with a search across panes):
  - General: launch at login, pause, sounds and volume, microphone, longest take, the pill and the resting bar, typing speed.
  - Shortcuts: trigger side (Right, Left, Either), minimum hold, double-tap window, Command Mode, and the paste last, copy last, undo cleanup, new note and start or stop notes chords, recorded by clicking their keys. Yapnip's own chords pause while you record, and switching to another window ends the recording.
  - Models: the Groq key (Remove asks first), Whisper model, cleanup on or off, "Clean long takes while you speak", "press enter", upload format, today's usage and the quota limits.
  - Notetaker: the meeting shortcut, call offers and the apps never offered, Remind me every time and the consent message, the footer on copies and exports, transcript timing, Prefer on-device transcription and the speech model download, Stop notes after and Stop after silence, System Audio Recording, Test both sides, the meeting microphone, the Groq budget for meetings, how long meeting audio and notes are kept, and Delete all meetings.
  - Privacy: audio and text retention, Never dictate into, Suggest spellings from my history, what leaves the Mac, Delete all history and Delete all notes, and a link to Groq's data controls.
  - Permissions: live status and a button for each.
- **Groq key.** Stored only in the Keychain. **Test key** calls `GET /openai/v1/models` and shows only "valid" or "invalid". The key is never printed, logged, written to UserDefaults or put in history. Debug builds add **Import from .env** for development.
- **Onboarding.** Microphone and Accessibility (plus Input Monitoring when needed) with deep links to System Settings, polling until granted, then the Groq key and a practice field for trying Right Option. The last page links to Dictionary, History and Scratchpad in the Hub.
- **Launch at login** through `SMAppService.mainApp`. A Hub left open at quit opens again at the next launch when macOS keeps windows.
- **Installation.** Open `Yapnip.dmg`, drag Yapnip into Applications and open the installed copy. The preview requires an Apple silicon Mac running macOS 26 or later. macOS may block this preview because it lacks Developer ID signing and notarization. For local builds, see [Build and run](ARCHITECTURE.md#build-and-run).

### Insights and usage stats

How much Yapnip is used, how fast it is and what cleanup changes, from History alone (`docs/SPEC.md` 9.10).

- **Today is the local day.** "Today", the daily figures, streaks and the calendar use the Mac's calendar day. Yapnip's daily quota counters reset at midnight UTC (4 PM in California in winter). Groq's request allowance can refill on a different schedule.
- **Words and takes.** Takes delivered (inserted or copied), with Command Mode counted as takes but not as dictated words; words dictated; talking time.
- **Speaking pace.** Words spoken per minute of voiced audio: for the chosen range, per day, and over the latest 20 takes; a single take shows its pace from 10 s of audio, and a Command Mode take shows none. Compared with the user's typing speed as a ratio, never with other people.
- **Time saved.** Typing the same words at the configured typing speed (40 words a minute by default) against talking them.
- **Words corrected.** Each take's Whisper text is compared word by word with the inserted text when the take is saved: words removed, changed and added, and how many of the removed ones were fillers (um, uh, like, you know, I mean, kind of, sort of, basically, actually, literally). Case and punctuation never count, and neither does a snippet's expansion. Split into takes the cleanup model edited and takes that kept the rules text. Counts are stored with the take, so they survive text retention.
- **Dictionary fixes and snippet uses.**
- **Where your words go.** Coding (Conductor, Cursor, VS Code, Zed, Xcode, terminals), AI chat (Claude, ChatGPT, and claude.ai, chatgpt.com or gemini.google.com in a browser), messages, email, docs and tasks (Notion, Linear, Notes), other web pages and other apps; per app, with a browser split by site.
- **Streak.** Days in a row with a take, counting today or, before the first take of the day, yesterday; the best streak; active days, the best day and the daily average; a calendar of up to 13 weeks with four levels of activity.
- **Latency.** Key up to text, median and p90, by take length (under 15 s, 15 to 40 s, 40 to 90 s, 90 s and over), the median of each stage, a daily median, and a note when long takes wait on cleanup.
- **Ranges.** 7 days, 30 days or all time.
- **Older history.** Takes saved before Insights are measured from their stored text the first time Insights open; takes whose text retention already dropped the text count everywhere except words corrected ("measured on N of M takes").
- **Insights in the Hub**: the figures above for 7 days, 30 days or all time, and a CSV export of the range's timings and counts, never text.

### Teach Yapnip

Yapnip learns spellings from the user's own History and suggests them; nothing changes without a click.

- **What it finds.** Words Whisper keeps mishearing that cleanup then fixed into a dictionary term ("zen tricks" became "Zentrix" in 3 takes), new terms cleanup spelled with an inner capital, digit or dot or as an acronym, and dictionary terms Whisper misheard that stayed wrong in at least 3 takes.
- **Precise on purpose.** A suggestion needs at least 2 takes. Grammar, plurals, case, numbers and rewording never count, and neither do spellings the dictionary already has. An everyday word is never suggested alone, because a heard-as spelling is replaced everywhere: it becomes a phrase when its takes share the next word ("broad branch" for "prod branch"), or nothing.
- **Accept or dismiss.** Accept adds the heard-as spelling (or the new term) to the dictionary from the next take on. Dismiss hides the suggestion; neither is suggested again, until "Show dismissed suggestions again".
- **Where.** The "Yapnip noticed" card at the top of Dictionary shows one suggestion at a time, with the takes it came from one click away in History; the sidebar badge counts what is waiting ("1 new").
- **Local.** Mining runs on the Mac from saved text, never during a take, and sends nothing. With "Don't keep text" there is nothing to learn from, and Settings > Privacy > "Suggest spellings from my history" turns it off.

### Scratchpad

For quick thoughts to come back to: brain dumps, to-do lists, a message polished before it is sent.

- **Notes.** Start a new note, type or dictate into it with the usual trigger; the title is the first line unless one is set. Recents list pinned notes first, then the latest changed; search matches every word, ignoring case and accents.
- **Note window.** Each note opens in its own window: hold the trigger key to dictate into it, and it saves as you type. A take dictated into an empty note marks it as dictated, and the note says which style cleaned it. Copy takes the whole note; Insert into <app> switches back to the app you were in and pastes the note at its cursor.
- **From anywhere.** Control-Option-N opens a new note in any app, as does New Scratchpad Note in the menu bar; change the keys on the Scratchpad page or in Settings > Shortcuts (Control or Command required; Command alone or with Shift, and keys macOS already uses, are refused). Keys another app already holds are reported. Add to resting bar puts a New note button on the Yapnip bar.
- **Review.** Polish shows struck and underlined words with Changes, Polished and Original views. Keep polished (Command-Return) can be undone; Discard keeps the note. Recents tags notes that were polished or sent to an app.
- **Polish.** One click sends the note to qwen with a polish prompt: clearer and smoother, same meaning, facts and voice, no new content. The answer comes back as a change to review, word by word, and is kept only when accepted. It uses the same free-plan quota and cooldowns as cleanup, and is refused when it is cut off, answers the note instead of polishing it, or drops a link, number or dictionary term.
- **Delete with undo.** A deleted note can be restored for 10 seconds, even across a quit.
- **Storage.** One JSON file per note in Application Support, readable by the user only.

### Notetaker: notes for your calls

Yapnip records both sides of a call on the Mac without a bot. It can transcribe the meeting on device and sends transcript text to Groq for a summary, action items and answers. `docs/SPEC.md` section 14 has the details.

- **Two tracks.** "You" is the meeting microphone. "Them" is what the Mac plays, which in a call is everyone else. Both are 16 kHz mono on one timeline, so the transcript reads as one conversation with times. The other side stays "Them" until you rename it; Yapnip never identifies voices.
- **Setup once.** The Notetaker page asks for System Audio Recording, the microphone, a checked "I'll tell people when I take notes", and Test both sides, which plays a short sound and listens for up to 3 s for the sound on the call side and your voice on the mic. Notes start only when all four are done.
- **Start and stop.** Start notes on the Notetaker page or in the menu bar, Control-Option-M in any app, Take notes on an offer card, or a whole take that says "start notes". Stop the same ways, with "stop notes", or from the meeting pill. Notes started from the menu bar or the Hub open the meeting window; the others run in the pill until you open it.
- **Voice commands.** An optional "Yapnip" first (also accepted as "Yap Nip" or the previous name "Utter"), then exactly "start notes", "start taking notes", "stop notes" or "stop taking notes". "Take notes" alone, and anything longer, is ordinary dictation. A matched take inserts nothing, makes no cleanup call and leaves no History row.
- **The meeting pill.** While notes run, the pill shows a red dot, the time and two small meters, violet for you and peach for the call. Click it to open the notes; right-click to pause, mute your mic or stop. It turns amber when the call's audio arrives silent.
- **Pause and mute.** Pause stops both tracks; paused time is left out of the meeting's timeline, its length limit and its silence rule. Mute my mic keeps the call side recording and writes silence for your mic, with a "Mic muted" mark.
- **Dictation during a meeting.** Dictation works as usual and shows the normal pill. The take's span is marked "Dictated" in the transcript, and Yapnip silences that audio before either local or cloud meeting transcription.
- **The meeting window.** Three tabs: My thoughts (shown first while recording), Transcript and Summary (shown first after Stop), with an Ask bar under them. One banner at a time reports what needs attention. Closing the window never stops the notes.

### Notetaker: offers when a call starts

When Yapnip detects a call, a card at the top right of the screen offers to take notes. Recording begins when you choose Take notes.

- **How a call is found.** Yapnip watches which processes use audio input and output through Core Audio's process list, which needs no permission, and maps helper processes to their apps (a browser's helpers to the browser, WebKit processes to the app that hosts them, `avconferenced` to FaceTime or Phone). Yapnip's own process never counts.
- **Call apps.** Zoom, Microsoft Teams, FaceTime, Phone (iPhone calls on the Mac), Webex, Discord, Tuple, Slack, WhatsApp, Signal and Telegram need 3 s on the mic while playing sound. This filters out mic tests and voice messages that use the mic alone.
- **Browsers.** Chrome, Arc, Dia, Safari, Edge, Brave, Firefox, Vivaldi, Opera and Safari web apps need a call sign, such as a Google Meet, Zoom web, Teams, Slack huddle, Jitsi or FaceTime link page. Installed Chromium web apps count as their browser. Reading these pages uses Accessibility. Native call app offers still work with Accessibility off.
- **Joined with the mic off.** A supported call can show "You're in a call in {App} with your mic off" after 10 s of sound that began after the last mic run. The browser must be in front with a call in its focused window, or Zoom must have its meeting window open.
- **Once per call.** Not this call declines the current call. A 12 s offer can expire and return once the other side is heard after a lobby, or when the app next takes the mic. A new call can follow 120 s off the mic, 30 s off the mic and speakers, or a different meeting in a browser or Zoom. Never offer for {App} adds the app to the list in Settings > Notetaker. A call joined during notes can be offered after Stop.
- **Before setup.** The first call can show a one-time setup nudge. Once setup has been completed, offers continue if a permission is turned off later. Take notes opens setup so you can restore the permission.
- **Out of the way.** A card never takes focus, shows on every Space and over full-screen apps, and asks macOS to keep it out of screen sharing (`sharingType = .none`). During a dictation take it hides and its countdown waits; the pointer over a card pauses the countdown.
- **The end of a call.** Notes started by hand prefer to bind to a call that started around the time the notes did, with the frontmost app first. Call ended? normally stops the notes after 30 s. For a call that started more than 5 minutes after the notes, the card waits for a choice. Keep going snoozes the card for 10 minutes, and it can reappear after the call shows activity again. If the call comes back while the card is visible, Same call continues the notes and New note starts a separate meeting.
- **Silence and length.** Nobody heard on either track for 15 minutes (10, 15, 30 or 60 in Settings) brings Still taking notes? with 30 s to answer. Notes stop at the length limit (2 hours by default; 30 minutes to 4 hours), with a warning 5 minutes before; Keep going adds an hour.
- **Sleep.** Notes stop and are saved when the Mac sleeps. The wake card offers Resume and Done for 60 s, with Done first if the call has ended. Recording resumes only when you choose Resume or accept a new offer.
- **VoiceOver.** Cards announce their title and message. The offer countdown pauses, and the call-ended and silence countdowns allow 60 s to decide.
- **Started by mistake?** At Stop, notes with under 30 s of voice on both tracks together, or under 20 words once transcribed within 2 minutes, ask Keep or Discard. The countdown keeps them.

### Notetaker: consent

Recording laws differ by place, and in many places everyone on the call has to agree. Yapnip reminds you; it does not decide for you.

- **Before the first start.** Setup asks you to check "I'll tell people when I take notes".
- **On every start.** With Remind me every time on (the default), a card says "Notes are on" with Copy message, which puts the consent message on the clipboard to paste into the call's chat. The card closes 3 s after Copy. Notes started with the chord or by voice add Undo for the first 15 s, which stops the notes and discards them. With the reminder off, the meeting window shows the message as a banner for the first minute.
- **The message** is editable in Settings > Notetaker (at most 280 characters). The default reads "Heads up: I'm using Yapnip to take notes on this call. Tell me if you'd rather I didn't."
- **No hidden recording.** No bot joins the call, offers never start notes on their own, and the meeting pill stays on screen while notes run. "Footer on copies and exports" (off by default) ends them with "Notes taken with Yapnip".

### Notetaker: capture and transcript

- **The call side.** A Core Audio process tap on everything the Mac plays, leaving out Yapnip itself and Music, Spotify, Podcasts and TV, mixed to mono. What you hear does not change. It needs System Audio Recording (Privacy & Security > Screen & System Audio Recording > System Audio Recording Only), which covers sound only, never the screen. Without it, notes record your mic only and the window says so.
- **The mic.** The meeting microphone (the system default input, or one picked in Settings > Notetaker) opens without voice processing, so the call app keeps its own. A mic that fails is retried after 1, 2 and 4 s, then every 5 s, and the recording never stops for it.
- **When the call goes silent.** When other apps are playing sound but the call's audio arrives silent, the pill turns amber and the window shows "Yapnip can't hear the call" with Fix. Your mic is still recorded. The meeting window and pill also report missing or silent microphone input, storage problems, and audio missed during an outage.
- **Echo.** On laptop speakers the mic hears the call as well. A You line that repeats a Them line from within 1.5 s is hidden as an echo line, still one click away under the transcript's hidden lines; short acknowledgements are never hidden. The window suggests headphones once when the call plays through speakers.
- **Chunks by voiced time.** Yapnip targets 30 s of speech per track while the meeting window is visible and 60 s when hidden. It cuts at a pause of at least 400 ms or after 75 s of speech. A sparse track closes after 90 s of wall time with at least 8 s of speech, or after 180 s with any speech.
- **On-device speech.** With **Prefer on-device transcription** on (the default in Settings > Notetaker), Yapnip tries Apple's installed US English model for both tracks. Click **Download** there to install a missing model. Until it's available, or if recognition fails or returns no words for a voiced chunk, that chunk goes to Groq. Switch the setting off to use Groq for all chunks. Dictation still goes to Groq.
- **Cloud speech.** Yapnip normally sends the You track to `whisper-large-v3-turbo` and the Them track to `whisper-large-v3`. Yapnip can switch models as capacity runs low. It uploads trimmed FLAC and asks for English with segment and word times, so it can split turns brought together by trimming silence. The prompt includes dictionary terms, meeting title, renamed speakers and the previous chunk's last words. The hallucination guard hides doubtful lines.
- **Timing.** By default, Yapnip transcribes each chunk as it closes. "After the meeting" defers transcription until Stop.
- **Never stops for Groq.** Recording goes on through Groq's limits, offline stretches and key problems: the audio is on disk first, and the transcript catches up later. A chunk that fails 5 times shows as "Couldn't transcribe 1:02 to 1:31" with Retry. Notes stopped with chunks still waiting show "Transcribing, 12 min left", and the summary waits for the transcript unless you pick Summarize now.

### Notetaker: My thoughts, summary and Ask

- **My thoughts.** Type rough notes in the meeting window during the call; each line remembers when it was typed. Your notes are never changed. The Enhanced view adds, after each line, what the transcript says about it in 10 to 30 words, in grey with the time it comes from, and up to two topics you didn't note. A line edited later shows its addition as changed until it is filled in again.
- **Summary.** A TL;DR, topics, decisions, action items and open questions, each point citing the transcript times it comes from; a time opens the line. Long meetings are summarized in 10-minute parts while they run, so the summary is ready soon after Stop. Edit it as Markdown; an edited summary is never replaced on its own, and Update summary appears when your notes or the transcript change later.
- **Title.** A meeting you did not name gets a title from its summary, at most 60 characters.
- **Action items.** A checklist under the summary. An item keeps its quote only when the quote matches a transcript line near its time. Otherwise it is marked Unverified. First-person commitments can be assigned to You, a renamed speaker, or Them for an unnamed speaker on the call side. A due date stays only when someone said it.
- **Ask.** Ask anything about the meeting, during it or after. Answers cite the lines they rest on, are tagged "Not covered in this meeting" when the meeting does not answer the question, and "Sources could not be checked" when no citation matches its line. While recording, What did I miss? sums up the last 5 minutes and Suggest questions offers up to five questions to ask next. Copy an answer, or Insert it into My thoughts.
- **Skills.** Type "/" in the Ask bar for Action items, Decision log, Follow-up email, Open questions, Suggest questions and What did I miss?.
- **Models.** `openai/gpt-oss-120b` writes the summary, enhanced notes, answers and most skills. Part summaries and group merges use it when the budget allows, with `openai/gpt-oss-20b` as a fallback. Titles, What did I miss? and Suggest questions use the smaller model.

### Notetaker: storage, search and export

- **On this Mac.** Meetings live in `~/Library/Application Support/io.github.itsbakr.utter/Meetings`: one SQLite database for the notes, transcripts, summaries and answers, and one folder per meeting for its audio and a diagnostics file (formats, rates, tap rebuilds, padding and coarse levels; never audio, text, device names or paths). Folders are 0700 and files 0600; deleted rows are overwritten (`secure_delete`).
- **Audio.** Recorded raw (about 115 MB an hour per track), compressed to 32 kbps AAC once transcribed (about 14.4 MB an hour per track), and deleted after 7 days by default (Until transcribed, 7 days, 30 days or Forever). Audio still waiting for transcription stays. Failed chunks can extend a shorter retention period to 30 days so you can retry them. Play from here starts at a line and plays up to 5 minutes, with dictated microphone spans silenced.
- **Notes and transcripts** are kept until you delete them by default (30 days, 90 days, 1 year or Forever). Retention never touches a meeting being recorded.
- **The Notetaker page.** Command-4 in the Hub: Start notes with the shortcut, the setup checklist until setup is complete, the meetings by day with their status and action items, and the Groq budget for meetings. The page's search looks at titles, My thoughts, summaries and transcripts, and opens a hit at its time.
- **Copy and export.** Copy as Markdown, Copy summary (without My thoughts) and Export write the title, My thoughts, Summary, Action items and Transcript, with the meeting's details as a YAML header or as one line under the title; hidden lines are left out. Export names the file like "2026-03-12 1400 Gallery planning.md".
- **Delete.** A meeting deleted from the list can be brought back from the Undo bar for a few seconds. A clean quit commits the pending deletion. Delete all meetings in Settings > Notetaker removes every meeting except one being recorded.

---

## 4. Free-plan budget

### Dictation

The number of requests can limit a day's dictation before audio or tokens run out. For example, 50 takes with two chunks each use 100 Whisper requests. Yapnip counts at least 10 s per upload to match Groq's billing minimum. A 46 s take split into two equal chunks costs just 46 s but still uses two requests.

A heavy day of 120 such takes would need 240 requests, more than the two Whisper models' combined local daily allowance of 200. Even 96 cleanups and 10 commands would exceed Qwen's 100 requests. Lean mode starts when fewer than 10 requests remain or usage reaches 160,000 daily tokens. Short clean takes skip the cleanup call.

### Notetaker

A chunk that Apple transcribes on device uses no Whisper requests or audio seconds. Local recognition still feeds the same Groq notes pipeline.

- **Cloud audio.** Before uploading a chunk, `WhisperBudget` leaves dictation 450 s of Turbo's rolling hour, 1,440 s of its day, 225 s of v3's rolling hour and 2 requests a minute and 15 a day on each model. These reserves scale with the configured limits. The router can shift a chunk to the other model or wait while recording continues.
- **Notes.** Each GPT-OSS model gets its own requests and tokens. Meetings use none of Qwen's allowance. Each notes request uses `reasoning_effort: "low"`, up to 6,000 input tokens and at most 7,200 tokens including its completion cap.
- **Scheduling.** `LLMScheduler` prioritizes Ask, followed by the final summary, enhanced notes, part summaries and titles. Background work stops at 85% of a model's daily tokens or requests, leaving room for Ask. A 429 uses Groq's `retry-after`.
- **Usage.** The Notetaker budget shows remaining requests and usage separately for both Whisper models and both GPT-OSS models. The speech figures include dictation.

`yapnip-cli meeting budget --minutes 60` estimates an **all-cloud meeting** offline. It shows both window modes, assuming a fixed split between models and no automatic balancing. The example below assumes 40% and 55% of the call remain on the two tracks after trimming. The numbers in parentheses assume continuous sound on both tracks. Each track's request count rounds up separately. The estimates omit extra costs from short uploads, pauses and retries.

| Meeting | You on Turbo | Them on v3 | Requests with window hidden | Requests with window visible |
|---|---|---|---|---|
| 30 min | 720 s (1,800 s) | 990 s (1,800 s) | 29 (60) | 57 (120) |
| 60 min | 1,440 s (3,600 s) | 1,980 s (3,600 s) | 57 (120) | 114 (240) |
| 120 min | 2,880 s (7,200 s) | 3,960 s (7,200 s) | 114 (240) | 228 (480) |

A typical one-hour call would use 80% of Turbo's hourly allowance and 110% of v3's on that split. With the dictation reserves, meetings can fill up to 1,350 s on Turbo and 1,575 s on v3 in an hour. Even if both start empty, at least 495 s of the 3,420 s would have to wait. Prior dictation can increase that backlog.

The request columns sum both tracks. With the window visible, the 30 s target roughly doubles the request count compared with 60 s in the background. In the typical two-hour example, that means 96 requests on Turbo and 132 on v3, each above the 85 available for meetings even with no prior usage. Local transcription avoids these costs for every chunk it handles.

---

## 5. Privacy

- **Sent to Groq:**
  - trimmed dictation audio and the Whisper prompt (dictionary terms, plus the previous chunk's tail);
  - the rules-cleaned transcript, the style fragment and the relevant glossary terms;
  - in Command Mode, the selection and the instruction;
  - when the user clicks Polish, the Scratchpad note and its dictionary terms;
  - for meeting chunks handled by Whisper, audio from either track with the silence cut out, other people's voices included, and the Whisper prompt (dictionary terms, the meeting's title and renamed speakers, the previous chunk's last words);
  - for a meeting's notes, to the gpt-oss models only: transcript lines with their times and speaker names, My thoughts, the meeting's title, app and people, its summary, and your questions.
- **Local context.** Yapnip uses text around the caret, window titles and browser addresses locally. A URL you dictate or select for a command can be part of a request. Yapnip does not take screenshots or upload your history database. The system audio tap excludes Music, Spotify, Podcasts, TV and Yapnip. Other sounds can still be picked up by your microphone. Ask uses only the selected meeting.
- **Call detection** reads which processes use audio, and with Accessibility a browser's page address and titles and Zoom's meeting window, on the Mac only and only when the answer can change an offer or the end of a call. Nothing it reads is stored, logged or sent.
- **Recording controls.** Yapnip blocks dictation in password fields and denylisted apps. Meetings record only after you start notes. An offer cannot start a recording by itself.
- **Groq retention.** Groq's own data controls apply (<https://console.groq.com/docs/your-data>); Settings links to them.
- **History** stays on the Mac and follows the retention settings. Teach Yapnip decisions (`learned.json`) and Scratchpad notes stay on the Mac too. The Application Support folder is mode 0700 and its files 0600.
- **Meetings** stay on the Mac in the Meetings folder and follow their own retention: audio 7 days and notes until deleted, by default. The Notetaker setup card suggests turning on Zero Data Retention in the Groq console, to keep Groq from storing what it receives.
- **Logs** never hold meeting titles, people's names, My thoughts, summaries, action items, transcript text, questions or answers. Call detection logs bundle IDs and the end rule only.
- **Wispr Flow's data** is only read, for the dictionary and snippet imports.
- **Microphone names** stay on the Mac and are never logged with dictation text.

---

## 6. Out of scope

| Feature | Reason |
|---|---|
| Screenshot and OCR context | Needs Screen Recording permission, sends screen content to the cloud and costs tokens |
| Sending the text around the caret to the LLM | Caret context is used locally for spacing and case only |
| Live word-by-word streaming into the target app | Groq Whisper is batch; progressive chunks give the speed without partial text in the field |
| Local LLM cleanup (MLX) | Yapnip currently uses local text rules and optional Groq cleanup. Running a local model would require additional model files and memory. |
| On-device speech recognition for dictation | Apple Speech is currently available only in Notetaker. Dictation uses Groq Whisper. |
| File transcription | Files would spend the same Whisper quota as dictation and meetings |
| A bot that joins calls | Notetaker records on the Mac, so it works in any call app and nobody has to admit a bot |
| Telling voices apart | No voiceprints: the other side of a call is "Them" until you rename it |
| Cross-device sync, team dictionaries, mobile keyboard | Your data stays in the local app library. You can transfer dictionary entries using export and import. |
| Rich-text snippets and HTML list paste | The targets are mostly plain-text developer tools |
| Auto-update | Install new builds manually. |

---

## 7. Roadmap

- **Long sessions.** A 30-minute hands-free cap and a live preview of finished chunks.
- **Media ducking.** Lower other audio while dictating and restore it after.
- **Quiet speech mode.** Gain normalization and a lower VAD floor for dictating in shared spaces.
- **Offline dictation fallback.** On-device transcription when Groq is unreachable or rate limited, with a one-click re-run on Groq later.
- **Learn from edits after insertion.** Teach Yapnip learns from History; watching the field briefly after insertion would add the user's own edits.
- **Scratch that.** As a whole take, delete the previous insertion (Undo cleanup already swaps a cleaned insertion for what was said).
- **Transforms.** Named Command Mode prompts such as "make it a prompt" (Scratchpad already has Polish).
- **Context vocabulary.** Identifier-shaped tokens from the focused editor (opt-in) added to the Whisper prompt and glossary for that take.
- **Second cleanup model.** A fallback cleanup model for qwen cooldowns, which doubles headroom on heavy days.
- **Warm mic between takes.** Optionally keep the input engine running for a few seconds after a take.
- **Notetaker next.** Improve transcript to send selected local segments to Groq for a second pass, live words while the meeting window is open, calendar titles and people, custom "/" skills and an echo gate for laptop speakers.
