# Changelog

All notable changes to Yapnip are recorded here, newest first. Versions follow [Semantic Versioning](https://semver.org/).

## [0.2.0 preview 2](https://github.com/itsbakr/yapnip/releases/tag/v0.2.0-preview.2)

- Utter by itsbakr is now **Yapnip**. Look for the cat with a waveform in the menu bar. The installer is `Yapnip.dmg` for Apple silicon Macs running macOS 26 or later. This preview is ad-hoc signed and has no Apple notarization.
- Yapnip uses a separate library at `~/Library/Application Support/io.github.itsbakr.utter`. Quit the old app and disable its login item before upgrading. On first launch you can copy a recognized Utter library or start fresh. The old folder stays in place and is outside Yapnip’s retention settings.
- The bundle ID and Keychain service are unchanged from preview 1. macOS may still ask you to grant access again. Custom meeting consent messages stay as written.
- Say “Yapnip, start notes” or “Yapnip, stop notes” during dictation. The previous commands still work.
- Try [the interactive examples](https://itsbakr.github.io/yapnip/) in any browser. The new [sentence form](https://github.com/itsbakr/yapnip/issues/new?template=sentence.yml) accepts fictional examples.
- The command-line products are now `yapnip-cli` and `yapnip-render`.

## [0.2.0 preview 1](https://github.com/itsbakr/yapnip/releases/tag/v0.2.0-preview.1)

### Installation

- The public build uses a new app identifier. If you used an earlier development build, quit it and disable its login item before switching. Keep your Groq key handy and grant permissions to the new copy. The local library folder is unchanged.
- Open `Utter.dmg`, drag Utter to Applications and launch it from there. The preview targets Apple silicon Macs running macOS 26 or later. It lacks Apple Developer ID signing and notarization, so macOS may block the first launch.

### Notetaker

- Start and stop meeting notes with Control-Option-M, the menu bar or the Hub. Optional call detection offers to take notes and waits for your approval. Ask participants for permission before recording.
- Capture your microphone and system audio on separate tracks. Pause, mute the mic, rename speakers and jump from a transcript line to the corresponding audio.
- Utter prefers Apple's installed US English speech model for both tracks. Download it in **Settings > Notetaker**. If it is unavailable, fails or returns no words for a voiced chunk, Utter sends that audio to Groq Whisper. Turning off local transcription sends all speech chunks to Groq.
- Write your own notes during the call. Groq's GPT-OSS models use meeting text to enhance notes, summarize decisions and action items, and answer questions with links to the transcript. These requests still use Groq when speech recognition runs locally.
- Search past meetings, copy or export Markdown and control retention separately for audio and text. By default, Utter keeps audio for seven days and notes and transcripts until you delete them.

### Groq usage

- Track each model's requests alongside audio seconds or tokens. The free-plan defaults now allow 10 requests per minute and 100 per day per model. Actual limits depend on your Groq organization.
- Meeting uploads can switch between Whisper models as capacity changes. Longer background chunks reduce requests, and Utter reserves capacity for dictation.
- Dictation skips optional cleanup as the daily request or token budget runs low. The local rules pass still runs.

### The Utter Hub

- One window for everything beyond dictation, opened with **Open Utter** in the menu bar: Home, Insights, History and Notetaker, then Library (Dictionary, Snippets, Styles, Scratchpad), with Settings and a status card at the bottom. It replaces the Settings, History, Stats, Dictionary, Snippets and Styles windows; every setting moved with it.
- The Warm design (`docs/DESIGN.md`): a warm paper canvas, a floating sidebar with tinted icon tiles, top-lit cards, a violet hero card, and a separate plum-ink dark mode. A native `NavigationSplitView` with sidebar badges, a real toolbar title, subtitle and search, monospaced figures, spelled-out units, VoiceOver labels, Reduce Motion and Increase Contrast support.
- Command-1 to Command-8 switch pages, Command-comma opens Settings, Command-F or Command-K searches the page. A View menu lists the pages.
- Utter shows a Dock icon only while the Hub, onboarding or a note is open, then hands focus back to the app you were in. Clicking the Dock icon brings the Hub back; a Hub open at quit reopens at launch.
- Pill notices open the page they are about: History at a failed, offline, rate-limited or recovered take, Settings > Models for a missing key, Settings > Permissions for a missing permission.
- **Home:** greeting, today's words, time saved and streak, recent takes with Copy and Insert again, the Groq free plan card and a tip.
- **Insights:** speaking pace against your typing speed, words dictated as a stack of college essays, fixes made (fillers, restarts, dictionary fixes), streak with a calendar and a "Day one" pin, where your words go by kind of app, and key-up-to-text latency by take length and stage; 7 days, 30 days or all time, with a CSV export of timings and counts.
- **History:** search by words, app or day; filters; takes grouped by day; a player with the take's loudness; the changes cleanup made as an inline diff; stage timings; Clean again, Correct a word, Retry from audio, Show audio in Finder, What was sent to Groq and Delete.
- **Dictionary:** the "Utter noticed" card with Teach Utter suggestions, filters, sorting, multi-select, an add and edit sheet with everyday-word warnings, and import and export (Wispr Flow, CSV, JSON, text).
- **Snippets:** a hero card, Add new, import from Wispr Flow, CSV or JSON through a review that keeps your text unless you pick theirs, search, uses and last used, and an editor that previews exactly what lands.
- **Styles:** a card per style with the apps that use it, and your own rules per app or site.
- **Settings:** General, Shortcuts, Models, Notetaker, Privacy and Permissions panes with search across them, keycaps you click to record new keys (Utter's own chords pause while you record, and another window coming to the front ends the recording), Remove key that asks first, and Delete all notes beside Delete all history.

### Scratchpad

- Quick notes you dictate into: Start new note, Recents with search and pinning, one window per note that saves as you type, Copy, and Insert into the app you were in.
- Polish sends a note through one cleanup call with a polish prompt and shows the change for review (Changes, Polished, Original); Keep can be undone.
- A note filled by dictation is marked as dictated, and its editor says which style cleaned it.
- Control-Option-N opens a new note from any app (rebindable, no permission needed; keys another app already holds are reported), as does New Scratchpad Note in the menu bar. "Add to resting bar" puts a New note button on the resting bar.

### Teach Utter

- Spellings Whisper keeps mishearing and cleanup keeps fixing are suggested from your own History, on the Mac; nothing is added without a click. "Suggest spellings from my history" in Settings > Privacy turns it off.

### Dictation

- **Resting bar:** a thin bar at rest that opens on hover with Click to dictate (a hands-free take without a key), Undo cleanup, New note and Resume.
- **Undo cleanup** (Ctrl + Option + Z, or "Use raw text for last take"): swaps the last cleaned insertion for what you said, only where Utter can verify the text, else copies it.
- **Microphone selection:** pick a mic or follow the system default; with AirPods as the default, Utter records from the built-in mic so playback stays in high quality. Unplugging falls back with one notice.
- The pill is restyled (Warm ink, white-to-peach level bars, the violet Command Mode plate) and its menu gains Recording from, Start dictating hands-free, Use raw text for last take, Hide the bar and Pause.
- **Long takes are cleaned while you talk** (progressive cleanup, on by default): past about 170 words (about a minute and a half), finished sentences are cleaned in the background, so release waits only for the last part. A Raw style app's text never goes to the cleanup model this way.
- **Cleaner long takes.** The cleanup prompt lists fillers and preserves "like" when it is a verb or a comparison. A long take can still get cleanup when Whisper has added punctuation.

### History and privacy

- History schema v2 stores word counts and stage timings per take when it is written, so Insights survive text retention: past the text retention a finished take keeps only its time, app, timings and counts, and a take whose saved record this version cannot read is deleted whole. Older takes are measured once from their stored text, and again after an older version has written to the file.
- The menu's "Today" line counts takes and words on your local day, no-speech takes included as History counts them; Groq's usage keeps Groq's UTC day.
- Snippets import from Wispr Flow reads its database in place, read-only.

### Fixed

- Correct a word (Fix spelling), Add selection to dictionary and imports no longer overwrite a `dictionary.json` or `snippets.json` that does not parse, so a hand edit is never replaced.

### Tooling

- New `UtterUI` library for the Hub's views, theme and components, driven by plain values, and `utter-render`, which draws every Hub page in light and dark from a synthetic fixture without launching the app. README screenshots in `Assets/Screenshots` come from it.
- Added coverage for meeting capture, transcription, scheduling, storage, recovery and the Hub using synthetic fixtures.

## 0.1.0 - 2026-11-20

The first release: hold Right Option, speak, release, and clean text is pasted into the focused app. English only, using your own Groq API key.

### Dictation

- Right Option push-to-talk with a configurable hold threshold (200 ms by default) that never breaks Option for typing, symbols or terminal word movement.
- Hands-free mode by double-tap, capped at 10 minutes with a warning at 9.
- Cancel with Esc (swallowed only while Utter is busy) and Undo for 5 seconds on takes of 1.5 s or more.
- Floating, non-activating pill with live level bars, a timer and notices; short synthesized start, stop and lock tones.
- Audio pipeline: recording from key-down, a crash-safe PCM file, adaptive voice activity detection, silence trimming, a voiced-audio check and a no-audio warning.
- Groq `whisper-large-v3-turbo` transcription (or `whisper-large-v3`) with FLAC upload, a dictionary prompt capped at 260 characters, connection prewarming, and progressive chunks for takes over 25 s.
- Smart insertion: spacing and case fitted to the text around the cursor, a layout-correct Cmd+V, clipboard snapshot and restore, and per-app insertion methods.

### Cleanup

- Local rules pass: fillers, doubled words, dashes, dictionary spellings, snippets, a trailing "press enter" and ellipses.
- Skip-the-LLM rule for short, clean takes, covered by 40 fixtures.
- Groq `qwen/qwen3.8-27b` cleanup with backtracking, spoken formatting, written-form numbers, emails and file names, and a context-guarded accent rule for p heard as b.
- Six per-app styles (Dev & AI, Code and terminal, AI chat, Chat, Email, Raw), detected from the frontmost app or the browser's domain, with overrides.
- Whisper hallucination and prompt-echo guard; a faithfulness guard that falls back to the rules-pass text on answers, refusals, truncation, length drift or a dropped URL, path, identifier, number, term or snippet.

### Commands

- Command Mode (Shift + Right Option): rewrite the selected text by voice, or write new text at the cursor.
- "Press enter" at the end of a take presses Return after the text lands.
- Paste last and copy last (Ctrl + Option + V and C), re-running a cancelled or failed take first.

### Personalization

- One dictionary for the Whisper prompt, local replacements and the cleanup glossary, with phrase-scoped "heard as" variants and a 22-term starter list.
- Teach a term from History (Fix spelling) or from any app (Add selection to dictionary); import from text, CSV, JSON or Wispr Flow; export to JSON.
- Snippets with `{date}`, `{time}` and `{clipboard}`, protected from the model by placeholders.

### Privacy and reliability

- Groq key stored only in the Keychain. Password fields, denylisted apps (password managers by default) and secure input sessions are never recorded.
- Only trimmed audio, the transcript, style instructions and relevant terms are sent; caret text, window titles, URLs and history never are.
- Free-plan ledger with rate-limit header parsing, cooldowns, lean mode and a daily usage line; 429s fall back to the rules-pass text or the other Whisper model.
- SQLite history with audio, retry (automatic for offline and rate-limited takes), crash recovery, retention settings and a transparency pane.
- Stats window with per-stage p50 and p90 latency, words per minute, time saved and CSV export.

### App and tooling

- Menu bar app with Settings, onboarding, launch at login, and the Waveform U icon and menu bar glyph.
- `scripts/build-app.sh` with a stable self-signed identity from `scripts/make-signing-identity.sh`, so permissions survive rebuilds.
- `utter-cli` for running the app's pipeline on audio files and text.
- 279 unit tests in 24 Swift Testing suites, `scripts/run-tests.sh` with a hard time limit, and GitHub Actions CI.
- Documentation: architecture tour, feature reference, technical reference and benchmarking guide.
