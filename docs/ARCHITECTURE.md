# Yapnip architecture

Yapnip is a small menu bar dictation app for macOS. Hold Right Option, talk, let go, and the cleaned text is pasted where the cursor is. Dictation uses Groq Whisper and Qwen on the user's own key. Notetaker records both sides of a call on the Mac, prefers Apple Speech on device with Whisper as a fallback and writes the notes with Groq's gpt-oss models (Notetaker, below). English only. This page is the short tour; `docs/FEATURES.md` describes every feature and `docs/SPEC.md` has the implementation details.

## The pieces

```
                 +-------------------- UtterApp (menu bar app) --------------------+
 keyboard  --->  | Hotkey: CGEventTap thread -> GestureMachine (UtterCore)          |
 and mouse       |            | begin / confirm / lock / stop / cancel             |
                 |            v                                                     |
 microphone ---> | Audio: AVAudioEngine -> 16 kHz Int16 -> PCM file, VAD, chunks    |
                 |            |                                                     |
                 |            v                                                     |
                 |   DictationCoordinator (main actor) ---- AppModel ----> UI        |
                 |            |        ^              (pill, menu, Hub, Scratchpad) |
                 |            |        | context (app, caret, style) from AX         |
                 |            v        |                                            |
                 |   UtterCore pipeline (below)  ---->  Insertion: clipboard + Cmd+V|
                 +------------------------------------------------------------------+

 UtterCore (pure Swift, no AppKit):
   TranscriptionSession  chunks -> trim -> FLAC -> Groq Whisper -> join -> hallucination guard
   DictationPipeline     rules pass -> skip check and quota gate -> Groq qwen cleanup
                         -> faithfulness guard -> final pass -> post-format
   ProgressiveCleanup    long takes: finished sentences cleaned while recording, only the tail at release
   Lexicon               one dictionary feeding the Whisper prompt, the replacements and the LLM glossary
   QuotaTracker          per-model ledger, request estimates from Groq headers, cooldowns, lean mode
   HistoryStore          SQLite history with timings, retry and stats
```

`yapnip-cli` runs the same `TranscriptionSession` and `DictationPipeline` on audio files, which is how the pipeline is tested end to end with the real key; `yapnip-cli meeting` does the same for a two-track meeting (chunks, budget, transcript and summary).

`UtterUI` holds the Hub's views, theme and components, driven by plain values, and `yapnip-render` draws every Hub page from a synthetic fixture to PNG without launching the app, including the Notetaker page, the meeting window, the meeting pill and the cards.

## The Hub

Everything beyond dictation lives in one window, the Hub: Home, Insights, History and Notetaker, then Library (Dictionary, Snippets, Styles, Scratchpad), and Settings. Open Yapnip in the menu bar opens it; pill notices, the menu and onboarding open it on the page they are about (History at a failed take, Settings > Models for a missing key). The shell is a `NavigationSplitView` whose toolbar is bridged into the window, so each page has a real title, subtitle and search field.

```
 UtterApp/Hub                                   UtterUI
   HubWindowController (window, Dock icon)        HubShell (sidebar, toolbar chrome)
   HubRootView (live sidebar counts)    values    HomePage, InsightsPage, HistoryPage, ...
   <Page>Screen: reads HistoryStore,   -------->  (no stores, no AppModel: values in,
   LexiconStore, ScratchpadStore,      <--------   closures out)
   AppModel; does the writes            actions
```

Yapnip stays a menu bar app: it shows a Dock icon only while the Hub, onboarding or a Scratchpad note is open, and hands focus back to the app you were in when the last one closes. Scratchpad notes open in their own small windows, so dictating into a note is just dictating into another app.

## One take

1. **Right Option down.** The gesture machine arms a take. The mic starts right away so the first word is never clipped, the HTTPS connection to Groq is warmed if it has been idle, and the frontmost app, caret text and style are read through Accessibility.
2. **200 ms later** the hold counts: the pill shows Listening and a short tone plays. A quicker release, or any other key or click, drops the take silently and Option keeps working as usual.
3. **While talking**, takes longer than 25 s are cut at pauses and the finished pieces are already being transcribed. Past about 170 words (about a minute and a half), the finished sentences are cleaned as well.
4. **Release.** The tail is trimmed, encoded as FLAC and sent to Whisper with the dictionary as its prompt. Silence never reaches the network.
5. **Rules pass.** Fillers, doubled words, dashes, dictionary spellings, snippets and a trailing "press enter" are handled locally. Short clean takes stop here and skip the LLM.
6. **Cleanup.** Otherwise qwen cleans the text with the base prompt, a style fragment for the target app and the relevant dictionary terms; when sentences were already cleaned while talking, only the rest is. A timeout, a 429 or a suspicious answer falls back to the rules text, so text is never lost.
7. **Insert.** Spacing and capitalization are fitted to the text around the caret, the clipboard is saved, the text is pasted with a layout-correct Cmd+V, Return is pressed if asked, and the clipboard is restored.
8. **History.** The take is stored with its timings, models and token use; the audio is kept for retry and compressed later.

Double-tap Right Option for hands-free; press it again to stop. Shift + Right Option is Command Mode (rewrite the selection by voice). Esc cancels while Yapnip is busy, and only then.

## Notetaker

Notes for calls, in any call app: the call side comes from a Core Audio process tap on everything the Mac plays, your side from the microphone, and both are kept on disk before anything is sent. `docs/SPEC.md` section 14 has the details.

```
 UtterApp/Meeting
   CallMonitor            which apps use the mic and the output (HAL process list, no permission)
   CallProbe              actor: a browser's page and titles, Zoom's meeting window (Accessibility)
   MeetingCardController  main actor: one card at a time, top right, with its countdown
   SystemAudioTap         global tap without Yapnip, in a private aggregate on the output clock
   MeetingMicSource       the meeting mic, without voice processing
   MeetingRecorder        both sources -> one timeline -> me.pcm, them.pcm, VAD, marks
   AppleSpeechTranscriber actor: installed US English speech model, optional download, local recognition
   MeetingCoordinator     main actor: the one start path, stop, cards, sleep and recovery

 UtterCore/Meeting (no AppKit)
   CallDetector, MeetingSafety   offers, bindings, the end of a call, silence, the length limit
   MeetingChunker         chunks of voiced time per track, with a TrimMap back to meeting time
   MeetingTranscriber     actor: chunks -> local speech or budgeted Groq Whisper -> lines and checks
   MeetingStore           actor: meetings.sqlite, with chunks and LLM jobs as durable queues
   LLMScheduler           actor: every gpt-oss call, by priority, within each model's minute and day
   SummaryEngine          actor: part summaries while recording; summary, action items and title after Stop
   NoteEnhancer           actor: My thoughts filled in from the transcript
   AskEngine              actor: questions and "/" skills, with checked citations

 UtterUI/Meeting, UtterUI/Pages/Notetaker
   NotetakerPage, MeetingWindowView, MeetingPillView, MeetingCardView: values in, closures out
```

One meeting:

1. **Start.** The Notetaker page, the menu bar, Ctrl + Option + M, a "start notes" take or an offer card all take one start path in `MeetingCoordinator`: setup has to be complete, then the meeting row and its folder are created, the recorder starts, and the detector learns which call app the notes belong to.
2. **Detect.** `CallMonitor` turns the HAL's process list into snapshots of which apps hold the mic and the output. `CallDetector` decides offers and the end of a call from them, asking `CallProbe` to read a browser's page or Zoom's meeting window only when the answer can change what it does. `MeetingSafety` watches silence and the length limit.
3. **Capture.** The tap and the mic fill preallocated rings on their Core Audio threads. Every 20 ms `MeetingRecorder` drains them, resamples to 16 kHz, places both on one timeline by host time (`TrackAligner`) and appends 100 ms batches to `me.pcm` and `them.pcm`, synced every 10 s. A failing source is padded with silence and retried while the other track continues. Capture health reports disk problems, a lost or silent mic, and missing system audio to the window and pill. A failed final sync or file resize leaves a storage warning visible after Stop.
4. **Chunks.** VAD runs on each track (-62 dBFS, below dictation's -55). `MeetingChunker` targets a pause after 60 s of speech (30 s with the meeting window visible) and cuts by 75 s of speech, and the chunk becomes a row in the store's `chunks` table, which is the transcriber's queue.
5. **Transcript.** `MeetingTranscriber` processes one chunk per track at a time, prioritizing the current meeting. By default it tries `AppleSpeechTranscriber` on both tracks with the installed US English model. A disabled, missing or failed recognizer, or a voiced chunk with no recognized words, takes the cloud path. `WhisperBudget` picks a model or schedules a retry, reserving capacity on both models for dictation. A 429 records a cooldown and triggers a new routing decision. Offline and key problems hold cloud work. Both paths map trimmed times back to meeting time. `ChunkLines` can split turns using word times when available. The hallucination guard and `EchoDedupe` hide doubtful lines and echoes.
6. **Notes.** While recording, `SummaryEngine` summarizes each finished 10-minute part on gpt-oss-120b when there is room, with gpt-oss-20b as fallback, and `NoteEnhancer` fills in My thoughts lines; Ask answers at once. Every call goes through `LLMScheduler`.
7. **Stop.** The last chunks go, then the last part, the final summary on gpt-oss-120b and the title. If the transcript is behind, the meeting shows Transcribing and is summarized when it catches up. `MeetingSleepMonitor` holds the system's sleep acknowledgement for the stop and flush, up to 2 s. Quit first saves open My thoughts drafts and stays open if that save fails or times out. Once all chunks succeed or are skipped, each track can be compressed to AAC; its PCM remains until the archives have been checked and synced and their state saved in SQLite. Audio retention defaults to 7 days, with up to 30 days of PCM for gaps that can still be retried.

## Threads

| Where | What |
|---|---|
| Event tap thread | The tap callback and the gesture machine. It must answer within about a millisecond, so it never touches AX or the main thread |
| Audio thread and recorder queue | Capture, conversion, the PCM file, VAD and chunk cuts |
| Main actor | Coordinator, UI, clipboard and synthetic key events; the meeting coordinator, the meeting window and pill, and the meeting cards |
| Actors and the concurrency pool | Accessibility reads, Groq requests, quota, history; for meetings `CallProbe`, `MeetingStore`, `MeetingTranscriber`, `LLMScheduler`, `SummaryEngine`, `NoteEnhancer` and `AskEngine` |
| Call detection queue (`utter.meeting.calls`) | The HAL process list and per-process listeners, the 10 s poll that reports only changed lists, snapshots coalesced over 100 ms. It never asks for a permission |
| Core Audio IO threads and the meeting recorder queue (`utter.meeting.audio`) | The tap and the meeting mic write preallocated rings on their IO threads; the recorder drains them every 20 ms, aligns the tracks, writes the PCM files and runs VAD. Small private queues listen for tap and output route changes, and run setup's permission prompt and its Test both sides check |

Everything shared across threads sits behind a `Mutex`, inside an actor, or on one serial queue (the meeting capture and call detection classes, whose Core Audio callbacks only copy into a ring or hop to that queue); Swift 6 strict concurrency is on.

## Data on disk

On first launch, if the old Utter library is recognized and the new folder does not exist, Yapnip offers to copy the library or start fresh. The original folder is left intact.

The active library lives in `~/Library/Application Support/io.github.itsbakr.utter` (mode 0700): `history.sqlite`, `dictionary.json` and `snippets.json` (hand-editable, reloaded on change), `quota.json`, `learned.json` (Teach Yapnip decisions), `Scratchpad/` (one JSON file per note) and `Audio/`. Settings are one JSON blob in UserDefaults. The Scratchpad shortcut and resting bar switch are a second blob (`scratchpad.v1`), and `scratchpad.marks.v1` notes kept polishes and the last app each note went into. The Groq key is only in the Keychain.

Meetings live in `Meetings/` inside the same folder: `meetings.sqlite` (with its `-wal` and `-shm` files; WAL, `synchronous=FULL`, `secure_delete` and foreign keys. A separate read-only connection searches the FTS5 stemmed and prefix indexes for titles, My thoughts, summaries and transcripts) and one folder per meeting, named by its ID, holding `me.pcm` and `them.pcm` (16 kHz mono Int16 while recording and until transcribed), `me.m4a` and `them.m4a` (32 kbps AAC once transcribed) and `diagnostics.json` (formats, rates, tap builds and rebuilds, output routes, padding and coarse levels; never audio, text, device names or paths). Folders are 0700 and files 0600. `quota.json` also keeps the Whisper requests of the rolling hour, which meetings route on, and the Notetaker settings are part of the settings blob.

## What leaves the Mac

Trimmed dictation audio with the dictionary prompt, the rules-cleaned transcript with the style fragment and glossary, in Command Mode the selection and instruction, and a Scratchpad note when you click Polish. The app uses caret context, window titles and browser addresses locally. A URL included in a selection or dictated text can be part of a request. Yapnip blocks dictation in password fields and denylisted apps.

Only cloud meeting chunks send audio to Whisper. Either track may include other people's voices. The prompt can include dictionary terms, the meeting's title, renamed speakers and the previous chunk's last words. Even with local recognition, `openai/gpt-oss-20b` and `openai/gpt-oss-120b` receive meeting text for notes and answers, including transcript lines with times and speaker names, My thoughts, the meeting's title, app and people, its summary and your questions. Call detection reads which processes use audio and, with Accessibility, a browser's page address and titles and Zoom's meeting window, on the Mac only; it never stores, logs or sends them. Meetings never call qwen.

## Build and run

To try the preview on an Apple silicon Mac with macOS 26 or later, open `Yapnip.dmg`, drag Yapnip to Applications and open the installed copy. macOS may block the preview because it lacks Developer ID signing and notarization.

For development, select Xcode 27. Set `DEVELOPER_DIR` if you have multiple installations. Run these commands from the project root.

```bash
swift build                       # debug build of everything
scripts/run-tests.sh              # unit tests (Swift Testing) under a hard time limit
swift run yapnip-render .build/hub # Hub pages to PNG, light and dark
scripts/make-signing-identity.sh  # optional local signing identity for rebuilds
scripts/build-app.sh --install --open
```

Then grant Microphone and Accessibility to `~/Applications/Yapnip.app` and add the Groq key in Settings > Models (Open Yapnip in the menu bar). Notetaker's setup on its Hub page also asks for System Audio Recording (Privacy & Security > Screen & System Audio Recording > System Audio Recording Only).
