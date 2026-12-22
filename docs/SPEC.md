# Yapnip: technical reference

This document describes how Yapnip is built: the package layout, the source map, threading, the state machines, the pipeline, prompts, insertion, packaging, persistence, UI, tests, privacy rules and the Notetaker (meeting notes, section 14). `docs/FEATURES.md` describes the behaviour from the user's side and `docs/ARCHITECTURE.md` is the short tour. Code comments cite sections of this file as "SPEC x.y".

Contents:

0. Conventions and design decisions
1. Package layout
2. Source map
3. Shared interfaces and threading model
4. Gesture and dictation state machines
5. Pipeline, latency budget and text processing
6. Cleanup prompts and Command Mode
7. Insertion and context
8. Permissions, packaging and toolchain
9. Persistence
10. UI
11. Testing
12. Module boundaries
13. Privacy and logging rules
14. Notetaker

---

## 0. Conventions and design decisions

### 0.1 Conventions

- **Name.** Keep the app name and bundle identifier consistent in `Sources/UtterCore/Shared/Identity.swift` (`AppIdentity`) and `scripts/app-identity.env`. The bundle identifier is also the Keychain service name.
- **Language.** English only: Whisper is called with `language=en`, and every prompt and rule list is English.
- **Style.** No em dashes or en dashes in code, comments, docs or UI strings; commas, colons, parentheses or "to" for ranges instead. Comments only where behaviour is not obvious. Small files, small functions.
- **Dependencies.** Zero third-party packages. System frameworks only: Foundation, AppKit, SwiftUI, Observation, AVFoundation, CoreAudio, AudioToolbox, CoreGraphics, ApplicationServices, Carbon (TIS, `IsSecureEventInputEnabled`), IOKit, Security, ServiceManagement, Network, Synchronization, Charts, SQLite3, and Darwin (`proc_pidpath`, `dlopen`, `dlsym`). The Notetaker uses four private symbols: `TCCAccessPreflight` and `TCCAccessRequest` (TCC, through `dlopen` and `dlsym`, optional: without them the status is unknown and a probe tap asks), `responsibility_get_pid_responsible_for_pid` (through `dlsym`, optional: without it a WebKit process outside any app falls back to Safari and its web apps) and `_AXUIElementGetWindow` (bound with `@_silgen_name`; 14.2, 14.6).
- **Licenses.** Yapnip is MIT. Code adapted from MIT projects (Talkify, Megaphone, Yap, Blitztext and FreeFlow for dictation; Yogurt, audiotap and SystemAudioKit for the Notetaker) and from AudioCap (BSD-2-Clause, whose notice the adapting file keeps in its header) carries a header comment naming the source file and, for the Notetaker, the commit, and is listed in `THIRD_PARTY_NOTICES.md` with that project's license text. GPL projects (VoiceInk, TypeWhisper) are studied for behaviour only and never copied. Blitztext's name and branding are never used in the app.
- **Secrets.** The Groq key is never printed, logged, committed, hardcoded, or written to UserDefaults, history, quota files or test output.

### 0.2 Design decisions

See the [benchmarking guide](BENCHMARKS.md) for a repeatable way to compare pipeline changes.

| Topic | Choice | Why |
|---|---|---|
| Whisper `response_format` | `json` (read `.text`) for dictation; `verbose_json` with word and segment `timestamp_granularities[]` for cloud meeting chunks (`WhisperWord`, `WhisperSegment`, 14.9) | In `verbose_json`, `no_speech_prob` was 0 on every segment, silence included, and `avg_logprob` was constant: no usable signal. The hallucination guard uses local VAD and text rules instead (5.8) |
| Whisper prompt | Dictionary part capped at 260 characters (whole terms: starred, then most corrected, then file order); the whole prompt with the previous chunk's tail at most 896 characters; on HTTP 400 `invalid_prompt`, one retry without a prompt | The cap leaves room for context from the previous chunk. Cleanup gets its own glossary. Contextual P/B fixes are handled by `cleanup_base.md` and phrase-scoped heard-as variants. |
| Pre-warm | After 30 s idle: fire-and-forget `GET /openai/v1/models` | This opens a connection while the user is speaking. |
| Upload format | FLAC 16 kHz mono 16-bit, encoded from **Int16** PCM; WAV selectable; never AAC for upload | Lossless compression preserves the captured audio. Starting from Float32 can produce a 24-bit FLAC larger than the source WAV. |
| Crash-safe recording | Raw Int16 PCM appended to `<id>.pcm` while recording; FLAC (retry) or AAC (success) written after the take | An unfinalized FLAC may not decode after a crash; raw PCM always does |
| Cleanup streaming | Off (`stream: false`) | Outputs are short, there is one code path, and total latency is what counts |
| Cleanup user message | Exactly the format in `Prompts/README.md`: optional `<dictionary>` line, then `<transcript>` | The format the prompts were measured with |
| `max_completion_tokens` | `min(4096, max(400, 2 x estimatedTranscriptTokens))`; `finish_reason == "length"` falls back to the rules text | 400 showed no truncation in measurement, and a burst of 5 takes a minute still fits 8K tokens per minute |
| Prompt size before the transcript | Budget 880 Qwen tokens, or 1,100 with the conservative estimator, for the base, style and glossary combined | Each progressive cleanup call repeats this overhead. `PromptBuilderTests` checks the estimate for every style. |
| Skip-the-LLM rule | 25 words or fewer with no markers (5.7) | Saves a model request on clean short takes. A 40-case fixture test guards the decision. |
| Styles | `general` (shown as "Dev and AI"), `code`, `aiChat`, `chat`, `email`, `raw`, one prompt fragment each | Five fragments (`default`, `code`, `chat_ai`, `slack`, `email`); Raw never calls the LLM |
| Progressive chunk start | First cut only after 25 s of chunk audio | Takes under 25 s always use one request |
| Terminal one-line and chat final period | Deterministic `PostFormat` after the LLM | Reliable and free |
| Start, stop and lock sounds | Short tones synthesized at launch into in-memory WAV data (10.4) | Zero bundle weight and exact durations; the system sounds in `/System/Library/Sounds` last 0.56 to 1.6 s, over the 150 ms limit |
| Silence | No upload when the longest voiced run is under 0.25 s; punctuation-only Whisper results are dropped | 2 s of near-silence came back as `" ."` and still cost a request and 10 billed seconds |

---

## 1. Package layout

SwiftPM only, no Xcode project. Swift 6 language mode (the default for tools version 6.2). No `defaultIsolation` setting: isolation is written explicitly (section 3.3).

`Package.swift`:

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Yapnip",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Yapnip", targets: ["UtterApp"]),
        .executable(name: "yapnip-cli", targets: ["utter-cli"]),
        .executable(name: "yapnip-render", targets: ["utter-render"]),
    ],
    targets: [
        .target(
            name: "UtterCore",
            resources: [.copy("Resources/Prompts"), .copy("Resources/Seeds")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The Hub's views, theme and components, driven by plain values so yapnip-render can draw them.
        .target(name: "UtterUI", dependencies: ["UtterCore"]),
        .executableTarget(
            name: "UtterApp",
            dependencies: ["UtterCore", "UtterUI"],
            // Menu bar template images, rendered from Assets/Brand by scripts/make-icons.sh.
            resources: [
                .copy("Resources/MenuBarIcon.png"), .copy("Resources/MenuBarIcon@2x.png"),
                .copy("Resources/MenuBarIconListening.png"), .copy("Resources/MenuBarIconListening@2x.png"),
            ]
        ),
        .executableTarget(name: "utter-cli", dependencies: ["UtterCore"]),
        // Draws every Hub page from a synthetic fixture to PNG, light and dark, without launching the app.
        .executableTarget(name: "utter-render", dependencies: ["UtterCore", "UtterUI"], path: "Tools/utter-render"),
        .testTarget(
            name: "UtterCoreTests",
            dependencies: ["UtterCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "UtterUITests", dependencies: ["UtterUI", "UtterCore"]),
    ]
)
```

Targets:

| Target | Kind | May import | Contents |
|---|---|---|---|
| `UtterCore` | library | Foundation, AVFoundation (file codecs only, never `AVAudioEngine`), SQLite3, Synchronization, Observation | Settings models, gesture state machine, VAD, chunk planner, audio file codecs, Groq client, rules pass, prompt builder, guards, dictionary and snippets, style resolution, pipeline orchestration, quota tracker, history store, persistence of dictionary and snippet files, `.env` parsing; the Notetaker's pure decisions, engines and meetings store (`Meeting/`, 14) |
| `UtterUI` | library | Foundation, SwiftUI, Charts, AppKit (images and app icons only), UtterCore | The Hub's theme, components, shell and pages, and the Notetaker's page, meeting window, pill and cards, driven by plain values and closures: no stores, no `AppModel`, no services |
| `UtterApp` | executable, product `Yapnip` | everything in 0.1, UtterUI | Menu bar app: event tap, audio engine, insertion, AX context, pill, the Hub and its screens, the Scratchpad editors, sounds, Keychain, launch at login, coordinator; for the Notetaker the HAL process list, Accessibility call probes, the card panel, the Core Audio process tap and its aggregate device, the meeting microphone and the recorder (`Meeting/`) |
| `utter-cli` | executable, product `yapnip-cli` | Foundation, UtterCore | Runs the app's pipeline on audio files and text, for end-to-end checks and measurements; `meeting` runs the Notetaker's chunking, budget, transcription and summary on two WAV tracks (11.3) |
| `utter-render` | executable, product `yapnip-render` | Foundation, SwiftUI, AppKit, UtterCore, UtterUI | Draws every Hub page in light and dark from a synthetic fixture to PNG, at 1180 x 780 pt at 2x, without launching the app |
| `UtterCoreTests` | Swift Testing (`import Testing`) | UtterCore | Unit tests, URLProtocol stubs, fixtures, opt-in live tests |
| `UtterUITests` | Swift Testing | UtterUI, UtterCore | Navigation, sidebar badges, Groq card figures, units and layout thresholds, and the copy and list logic of each page (11.6) |

`UtterCore` never imports AppKit or SwiftUI, and `UtterUI` never sees a store or a service. Anything AppKit, AX, CGEvent, AVAudioEngine, Core Audio taps and HAL listeners, TCC, Keychain or ServiceManagement lives in `UtterApp`. Tests use Swift Testing, not XCTest.

Resources: `Bundle.module` (generated for `UtterCore`, and for `UtterApp`'s menu bar images) finds `Yapnip_UtterCore.bundle` and `Yapnip_UtterApp.bundle` in `Bundle.main.resourceURL` (the app's `Contents/Resources`) or beside the executable (yapnip-cli, tests). It has no fallback and traps when the bundle is missing, so the app build copies both bundles into `Contents/Resources`, and yapnip-cli runs from the build's bin path.

Repository layout:

```
Package.swift
LICENSE                        MIT
README.md                      features, installation, permissions, Groq key
CONTRIBUTING.md                development setup and contribution guidelines
CHANGELOG.md                   release notes
THIRD_PARTY_NOTICES.md         adapted code and license texts
.gitignore                     build output, .env and local developer data
.github/workflows/ci.yml       build and test on GitHub-hosted macOS
.github/PULL_REQUEST_TEMPLATE.md
Packaging/Info.plist           template with __APP_NAME__, __BUNDLE_ID__, __VERSION__, __BUILD__
Packaging/AppIcon.icns         app icon, rendered by scripts/make-icons.sh
Assets/Brand/                  SVG sources for the icon, menu bar glyph and banners
Assets/Screenshots/            Hub renders for the README, drawn by yapnip-render from synthetic data
scripts/app-identity.env       APP_NAME, BUNDLE_ID, VERSION, BUILD, SIGN_IDENTITY_NAME
scripts/build-app.sh
scripts/package-release.sh     build the disk image
scripts/make-signing-identity.sh
scripts/make-icons.sh
scripts/run-tests.sh
scripts/make-synthetic-meeting.sh  a two-voice synthetic meeting on two aligned tracks (11.3)
docs/FEATURES.md  docs/SPEC.md  docs/ARCHITECTURE.md  docs/BENCHMARKS.md  docs/DESIGN.md
Sources/UtterCore/...          section 2
Sources/UtterUI/...            section 2.10
Sources/UtterApp/...
Sources/utter-cli/main.swift
Sources/utter-cli/Meeting.swift  the meeting commands (11.3)
Tools/utter-render/...         section 2.10
Tests/UtterCoreTests/...
Tests/UtterUITests/...         section 11.6
```

---

## 2. Source map

Every file has one module and one responsibility. Paths are relative to `Sources/` unless they start with `Tests/`, `scripts/` or `Packaging/`. Section 12 has the dependencies between modules.

### 2.1 Shared types and app entry

| File | Responsibility |
|---|---|
| `Package.swift` | Section 1 |
| `UtterCore/Shared/Identity.swift` | App name, bundle ID, version, User-Agent, synthetic event tag |
| `UtterCore/Shared/Models.swift` | `TakeID`, `DictationMode`, `AppStyle`, `TargetTraits`, `TargetApp`, `CaretContext`, `DictationContext`, `NoticeKind`, `Notice` (with the take a click opens in History) |
| `UtterCore/Shared/HotkeyTypes.swift` | `ModifierSet`, `TriggerSide`, `KeyChord` (with `toggleMeetingDefault`, Control-Option-M), `GestureConfig` (with `toggleMeeting`), `GestureInput`, `GestureAction` (with `toggleMeeting`), `StopReason`, `CancelReason`, `GesturePhase`, `GestureOutput` |
| `UtterCore/Shared/AudioTypes.swift` | `PCMAudio`, `AudioUploadFormat`, `EncodedAudio`, `AudioChunk`, `VADFrame`, `RecordedTake`, `RecorderEvent`, `AudioTransport`, `AudioInputDevice` |
| `UtterCore/Shared/GroqTypes.swift` | `WhisperModel`, `GroqEndpoint` (with the meeting models and ceilings, 14.14), `GroqError`, `RateLimitSnapshot`, `TokenUsage`, request and response types (`WhisperResponseFormat`, `WhisperSegment`, `WhisperWord`, `TranscriptionRequest.wordTimestamps`, `ChatResponseFormat`, `ChatRequest.meeting`), `QuotaLimits`, `QuotaSummary`, `ChatGate` |
| `UtterCore/Shared/PipelineTypes.swift` | `PipelineConfig`, `TranscriptAssembly`, skip, fallback and failure reasons, `TakeStatus`, `InsertionOutcome`, `StageTimings`, `DictationOutcome`, `DictationResult`, `InsertionRequest` |
| `UtterCore/Shared/LexiconTypes.swift` | `DictionaryEntry`, `Snippet`, `Lexicon` (data only) |
| `UtterCore/Shared/HistoryTypes.swift` | `HistoryRecord`, `HistoryQuery`, `LatencyPercentiles`, `LengthBucket`, `AppCount`, `UsageStats` |
| `UtterCore/Shared/Settings.swift` | `Settings` with defaults, forward-compatible decoding, `gestureConfig`, `pipelineConfig`; retention, style and insertion override types; `NotetakerSettings` (9.2) with `MeetingTranscriptMode`, `MeetingAudioRetention` and `MeetingNotesRetention` |
| `UtterCore/Shared/DictationState.swift` | `DictationPhase`, `PipelineStage` |
| `UtterCore/Shared/Interfaces.swift` | Protocols: `TranscriptionService`, `ChatService` (chat completions, which the Notetaker asks for), `CleanupService` (dictation's `ChatService`), `AudioRecorder`, `HotkeyEvents`, `HotkeyStatus`, `ContextProvider`, `Inserter` |
| `UtterApp/App/main.swift` | `NSApplication` bootstrap with `.accessory` activation policy (the Dock icon comes and goes with the windows that need it, 10.5) |
| `UtterApp/App/AppModel.swift` | `@Observable` main-actor state read by the UI, written by the coordinator |
| `UtterApp/App/AppActions.swift` | Protocol of everything the UI can ask for, implemented by the coordinator |
| `UtterCore/Resources/Prompts/*` | Cleanup and Command Mode prompts (section 6); the meeting prompts and skills in `meeting/` (14.12, 14.13) |
| `UtterCore/Resources/Seeds/dictionary_seed.txt` | The starter dictionary, one term per line (9.6) |
| `Tests/UtterCoreTests/Fixtures/README.md` | Describes the test fixtures |
| `Tests/UtterCoreTests/SharedTypesTests.swift` | `Settings.decode` forward compatibility and `AppStyle.promptFile` coverage |
| `Packaging/Info.plist`, `Packaging/AppIcon.icns`, `scripts/*`, `LICENSE`, `README.md`, `CHANGELOG.md`, `THIRD_PARTY_NOTICES.md`, `.gitignore`, `.github/*` | Section 8; the brand sources and their rendering are described in `Assets/Brand/README.md` |

### 2.2 Hotkey module

| File | Responsibility |
|---|---|
| `UtterCore/Gesture/GestureMachine.swift` | Pure state machine of section 4.1: `handle(_:at:) -> GestureOutput` |
| `UtterApp/Hotkey/EventTapMonitor.swift` | `HotkeyEvents` implementation: CGEventTap on its own thread and run loop, CGEvent to `GestureInput` translation, device-bit side detection, deadline timer, tap re-enable and watchdog, activity counter, ignores Yapnip's tagged synthetic events |
| `UtterApp/Hotkey/KeyCodes.swift` | Key codes and device masks (adapted from Talkify `Input/KeyBindings.swift` `deviceMasks` and `GlobalKeyEventMonitor.isModifierKeyDown`, MIT) |
| `UtterApp/Hotkey/Permissions.swift` | Accessibility, Input Monitoring and Microphone checks and requests, System Settings deep links |
| `Tests/UtterCoreTests/GestureMachineTests.swift` | Synthetic event sequences (11.1) |

### 2.3 Audio module

| File | Responsibility |
|---|---|
| `UtterCore/Audio/VoiceActivity.swift` | Streaming energy VAD over 20 ms frames, adaptive noise floor, voiced duration and longest voiced run; the absolute threshold is -55 dBFS for dictation and `meetingAbsoluteThreshold`, -62 dBFS, for meetings (14.6) |
| `UtterCore/Audio/SilenceTrimmer.swift` | Lead and trail trim with 150 ms padding; pauses over 1.5 s shortened to 0.6 s |
| `UtterCore/Audio/ChunkPlanner.swift` | Progressive cut points (streaming and offline) |
| `UtterCore/Audio/AudioCodec.swift` | PCM to FLAC or WAV `Data`; any file to 16 kHz mono PCM; raw PCM reader; FLAC and AAC writers for history |
| `UtterCore/Audio/InputDeviceChooser.swift` | Which microphone a take records from (5.12): `InputDeviceChooser`, `InputDeviceSnapshot`, `InputDeviceStatus` |
| `UtterApp/Audio/AudioCapture.swift` | `AudioRecorder` implementation on `AVAudioEngine`: input sink, `AVAudioConverter` to 16 kHz Int16, pre-roll ring, PCM file appends, VAD and chunk cuts, levels, no-audio warning, device change handling, the effective device (5.12) |
| `UtterApp/Audio/InputDevices.swift` | CoreAudio inputs (names, transports, input channels), the default input, UID to device ID, hot-plug listeners, the lid state |
| `UtterApp/Audio/LevelMeter.swift` | RMS to 0...1 level with a peak-following normalizer (idea from FreeFlow and Megaphone `LiveAudioLevelNormalizer.swift`, MIT) |
| `Tests/UtterCoreTests/AudioDSPTests.swift` | VAD, trimming, chunk planning and codec round trips on synthetic PCM |
| `Tests/UtterCoreTests/InputDeviceChooserTests.swift` | Section 11.1 |

### 2.4 Core module (Groq and pipeline)

| File | Responsibility |
|---|---|
| `UtterCore/Groq/GroqClient.swift` | URLSession client: multipart Whisper (`json`, or `verbose_json` with segment and optional word times for meetings), chat completions (with `reasoning_effort`, `response_format` and `include_reasoning` when a request sets them), error mapping, retries, prewarm, test key |
| `UtterCore/Groq/Multipart.swift` | multipart/form-data body builder |
| `UtterCore/Groq/RateLimitParsing.swift` | `x-ratelimit-*` and `retry-after` parsing, Go durations (adapted from FreeFlow `LLMCooldownManager.parseGroqDuration`, MIT) |
| `UtterCore/Groq/GroqDTOs.swift` | Decodable response shapes (transcription with optional segments, chat, error) and the chat request body |
| `UtterCore/Text/Lexicon.swift` | Whisper prompt, cleanup glossary, replacement table, near-miss detection |
| `UtterCore/Text/Phonetic.swift` | Consonant-skeleton phonetic key and bounded edit distance |
| `UtterCore/Text/RulesPass.swift` | Section 5.6; `RulesResult`, `RulesFlags` |
| `UtterCore/Text/SkipRule.swift` | Section 5.7 |
| `UtterCore/Text/SnippetExpander.swift` | Trigger matching, variables, placeholders and restore |
| `UtterCore/Text/HallucinationGuard.swift` | Section 5.8 (English lists adapted from Blitztext `HallucinationFilter.swift`, MIT, no branding) |
| `UtterCore/Text/FaithfulnessGuard.swift` | Section 5.9 (ideas from Yap `TranscriptCleanupService.isFaithful` and Blitztext `RewriteGuard.swift`, MIT) |
| `UtterCore/Text/TranscriptJoiner.swift` | Chunk join with boundary dedupe; tail words for chunk prompts |
| `UtterCore/Text/PostFormat.swift` | Terminal single line, chat final period |
| `UtterCore/Prompt/PromptLibrary.swift` | Loads `Resources/Prompts` through `Bundle.module` |
| `UtterCore/Prompt/PromptBuilder.swift` | Section 6 assembly, token estimates, `max_completion_tokens` |
| `UtterCore/Pipeline/TranscriptionSession.swift` | Per-take Whisper session: chunks in flight, tail, fallback model, join, guard |
| `UtterCore/Pipeline/DictationPipeline.swift` | Rules, skip, quota gate, cleanup, guard, final pass, post-format, notices; Command Mode; the release half of progressive cleanup |
| `UtterCore/Pipeline/ProgressiveCleanup.swift` | Per-take progressive cleanup (5.11): token cap, prefix parts while recording, answer cuts aligned to the transcript, tail plan at release |
| `UtterCore/Pipeline/Deadline.swift` | `withDeadline` total timeout helper |
| `UtterCore/Style/StyleResolver.swift` | Bundle ID and domain to `AppStyle` and `TargetTraits` |
| `UtterCore/Style/AppCatalog.swift` | Bundle ID and domain tables of section 7.6 |
| `UtterCore/Quota/RequestBudget.swift` | Per-model requests remaining from local use and Groq headers, with estimated refill times (9.7) |
| `UtterCore/Quota/QuotaTracker.swift` | Ledger, headers, cooldowns, lean mode, TPM gate, notice throttling; per-model Whisper use in a rolling hour (`whisperUsage`, `whisperHourFrees`, 14.10) and per-model chat use for the meeting models (`chatUsage`, 14.14) |
| `UtterCore/History/HistoryStore.swift` | SQLite history (sections 9.4, 9.9), queries, ID-only text search for History, purge, stats, learning samples, measured-column backfill |
| `UtterCore/History/HistoryMigrations.swift` | Schema v2: adds the missing columns by name, the day index and `user_version` (9.9) |
| `UtterCore/History/SQLiteDB.swift` | Minimal sqlite3 wrapper: open, exec, prepare, bind, step |
| `UtterCore/History/UsageStats.swift` | Aggregation and percentiles for `UsageStats` |
| `utter-cli/main.swift` | Section 11.3 |
| `Tests/UtterCoreTests/{RulesPassTests, SkipRuleTests, LexiconTests, SnippetTests, HallucinationGuardTests, FaithfulnessGuardTests, TranscriptJoinerTests, PostFormatTests, PromptBuilderTests, StyleResolverTests, QuotaTrackerTests, GroqClientTests, PipelineTests, HistoryStoreTests}.swift` | Section 11.1 |
| `Tests/UtterCoreTests/Support/{StubServices, URLProtocolStub, LiveKey}.swift` | Test doubles and the opt-in live key loader |
| `Tests/UtterCoreTests/Fixtures/{skip_fixtures.json, cleanup_fixtures.json, style_fixtures.json}` | Section 11.2 |

### 2.5 Insertion and context module

| File | Responsibility |
|---|---|
| `UtterCore/Insertion/SmartSpacing.swift` | Pure spacing and case fitting of section 7.3 |
| `UtterCore/Insertion/FieldClassifier.swift` | Pure three-valued "is this a text field" from the AX role and traits (section 7.1 step 5) |
| `UtterCore/Insertion/UndoCleanupPlanner.swift` | Pure Undo cleanup decision (7.7) |
| `UtterApp/Insertion/PasteInserter.swift` | `Inserter` implementation: preconditions, AX method, paste, press enter, restore; the `InsertionRecord` of the last insertion (7.3, 7.7) |
| `UtterApp/Insertion/UndoCleanup.swift` | Runs the Undo cleanup plan: AX field read and selection, one Cmd+Z, the paste, the copy |
| `UtterApp/Insertion/PasteboardSnapshot.swift` | Capture and restore every item and type (adapted from Yap `TextInjector.swift` `PasteboardSnapshot`, MIT) |
| `UtterApp/Insertion/KeyboardLayout.swift` | Layout-correct V, C and Z key codes via `TISCopyCurrentKeyboardLayoutInputSource` and `UCKeyTranslate`, cached per input source |
| `UtterApp/Insertion/SyntheticKeys.swift` | Posts tagged Cmd+V, Cmd+C, Cmd+Z and Return (four-event Cmd sequence as in Yap, MIT), `waitForModifiersToClear` |
| `UtterApp/Insertion/AXContextProvider.swift` | `ContextProvider` implementation: frontmost app, focused element, caret text, selection, AXURL, window title, Electron `AXManualAccessibility`, style resolution call |
| `UtterApp/Insertion/AXHelpers.swift` | Typed AX attribute getters with messaging timeout |
| `UtterApp/Insertion/SecureInput.swift` | `IsSecureEventInputEnabled` and holder PID through IORegistry `IOConsoleUsers` `kCGSSessionSecureInputPID` (adapted from Yap `SecureInput.swift`, MIT) |
| `UtterApp/Insertion/SelectionReader.swift` | AX selected text, Cmd+C fallback with snapshot and restore |
| `Tests/UtterCoreTests/{SmartSpacingTests, FieldClassifierTests, UndoCleanupPlannerTests}.swift` | Section 11.1 |

### 2.6 UI module

| File | Responsibility |
|---|---|
| `UtterApp/UI/StatusMenuController.swift` | NSStatusItem and NSMenu (section 10.2) |
| `UtterApp/Resources/MenuBarIcon*.png` | Menu bar template images, idle and listening at @1x and @2x, rendered from `Assets/Brand` by `scripts/make-icons.sh` (section 10.2) |
| `UtterApp/UI/PillController.swift` | Non-activating NSPanel lifecycle, placement, drag, hide timer, resting bar hover, the pill menu, notice clicks (10.1) |
| `UtterApp/UI/PillView.swift` | Feeds the live level and timer to the UtterUI pill (`PillCapsule`, `RestingBar`) for every phase (section 10.1) |
| `UtterApp/UI/Sounds.swift` | Cues synthesized in memory and preloaded (section 10.4), volume, mute |
| `UtterApp/UI/WindowRouter.swift` | Opens the Hub on a page and the onboarding window, creating each on demand and releasing it on close; `FrontmostAppTracker` (10.3, 10.5) |
| `UtterApp/UI/MainMenu.swift` | The main menu: app, Edit, View (the Hub pages) and Window menus; their key equivalents also work while Yapnip shows no Dock icon (10.5) |
| `UtterApp/UI/OnboardingView.swift` | Permissions, key, practice field, links to Hub pages |
| `UtterApp/Hub/*` | The Hub window, its screens and services (2.10, 10.5) |
| `UtterApp/Scratchpad/*` | The Scratchpad controller, note editor windows and the new note shortcut (2.10, 10.6) |

### 2.7 Persistence, settings and Keychain module

| File | Responsibility |
|---|---|
| `UtterCore/Persistence/AppPaths.swift` | Application Support layout, directory creation with mode 0700; `meetings`, `meetingsDatabase`, `skills` and `MeetingFiles`, the Notetaker's files (14.7, 14.15) |
| `UtterCore/Persistence/LibraryMigration.swift` | First-launch copy of a recognized preview library (9.1) |
| `UtterCore/Persistence/LexiconStore.swift` | `dictionary.json` and `snippets.json` load, save, seed, teach, use counts, file watching |
| `UtterCore/Persistence/LexiconImport.swift` | Wispr Flow import (temp copy of `flow.sqlite`), CSV, plain text, JSON export |
| `UtterCore/Persistence/SnippetImport.swift` | Snippet import (Wispr Flow read in place, CSV, JSON), JSON export and the duplicate plan (9.12) |
| `UtterCore/Persistence/EnvFile.swift` | `.env` parsing and Groq key lookup for yapnip-cli, tests and the DEBUG import |
| `UtterApp/Persistence/SettingsStore.swift` | `@Observable` settings backed by UserDefaults key `settings.v1` |
| `UtterApp/Persistence/KeychainStore.swift` | Groq key as a generic password (query shape adapted from Blitztext `KeychainService.swift`, MIT) |
| `UtterApp/Persistence/LaunchAtLogin.swift` | `SMAppService.mainApp` register, unregister, status, open Login Items |
| `Tests/UtterCoreTests/PersistenceTests.swift` | EnvFile, LexiconStore round trips and seeding, Wispr Flow import on a fixture database, Settings decoding |
| `Tests/UtterCoreTests/SnippetImportTests.swift` | Section 11.1 |

### 2.8 App coordinator

| File | Responsibility |
|---|---|
| `UtterApp/App/AppDelegate.swift` | Installs the main menu, quits any other running copy (a second event tap would record and paste every take twice), builds every service, runs launch tasks (section 4.3), reopens the Hub from the Dock icon, keeps running when the last window closes, shutdown; creates the Notetaker's store, scheduler, engines, call monitor and probe, card panel and meeting coordinator, runs meeting recovery, and stops notes before terminating (14) |
| `UtterApp/App/DictationCoordinator.swift` | Consumes gesture actions and recorder events; drives the take lifecycle of section 4.3; serial insert queue; history writes; notices; the local day's totals for the menu (9.10); owns the `ScratchpadController` (10.6); hands `toggleMeeting` to the meeting coordinator and reports every take's start and end to it (14.1) |
| `UtterApp/App/DictationCoordinator+Process.swift` | The take task after `stop` (section 4.3 steps 1 to 7): finish, transcribe, clean, insert, store; matches "Yapnip, start notes" and "Yapnip, stop notes" before the rules pass (14.1) |
| `UtterApp/App/DictationCoordinator+Actions.swift` | The `AppActions` implementation: Undo, paste last, copy last, Undo cleanup, retry and re-clean, insert at caret, Groq key, permissions, automatic retries (sections 4.4, 7.5, 7.7, 10.3); `HandsFreeStarter`, a click on the resting bar (10.1) |
| `UtterApp/App/LiveTake.swift` | One take from key-down to its history row, held by the coordinator on the main actor |
| `UtterApp/App/RetryScheduler.swift` | NWPathMonitor, automatic retries of failed takes, daily retention purge, crash recovery at launch; the network coming back also wakes the meeting transcriber (14.9) |
| `UtterApp/App/DevDictionary.swift` | DEBUG builds only: first-run dictionary import from a git-ignored local folder (9.6) |

### 2.9 Insights, learning and Scratchpad module

| File | Responsibility |
|---|---|
| `UtterCore/Insights/LocalDay.swift` | `LocalDay`: a Gregorian day in the Mac's time zone; day arithmetic without time zones (9.10) |
| `UtterCore/Insights/WordDiff.swift` | Word diff on normalized words (Myers): counts, filler words, and segments that rebuild both texts (9.10, 9.13) |
| `UtterCore/Insights/TakeCounts.swift` | Per-take word counts measured when a row is written; per-take pace (9.9) |
| `UtterCore/Insights/AppCategory.swift` | Bundle ID and browser host to category, app names (9.10) |
| `UtterCore/Insights/InsightsTypes.swift` | `InsightsReport`, `HomeSnapshot`, `TakeSummary`, `DayTotals`, `TimeSaved` and the summaries a report holds |
| `UtterCore/Insights/InsightsAggregator.swift` | Pure aggregation of column rows: totals, pace, corrections, cleanup, streak, heatmap, categories, latency |
| `UtterCore/Insights/InsightsQueries.swift` | `HistoryStore` extension: `insights`, `home`, `today`, `dayTotals`, `summaries` (9.10) |
| `UtterCore/Learning/LearnTypes.swift` | `LearnSample`, `LearnSuggestion` |
| `UtterCore/Learning/CorrectionMiner.swift` | Teach Yapnip mining and its term index (9.11) |
| `UtterCore/Learning/CommonWords.swift` | Everyday and function words that never become a heard-as spelling on their own |
| `UtterCore/Learning/LearnedStore.swift` | `learned.json` (9.8) and `TeachUtter.accept`, the one path from a suggestion to the dictionary |
| `UtterCore/Scratchpad/ScratchNote.swift` | The note: derived title, preview, source |
| `UtterCore/Scratchpad/ScratchpadStore.swift` | One JSON file per note, recents, search, trash with an undo window (9.13) |
| `UtterCore/Scratchpad/ScratchpadPolish.swift` | Polish: request, quota gate, guards and the reviewable diff (9.13) |
| `UtterCore/Resources/Prompts/polish.md` | The Polish system prompt (6.1) |
| `Tests/UtterCoreTests/{WordDiffTests, HistoryMigrationTests, InsightsTests, CorrectionMinerTests, ScratchpadTests}.swift` | Section 11.1 (`LocalDayTests`, `AppCategoryTests` and `LearnedStoreTests` share files with the suite before them) |

### 2.10 Hub UI library, screens and render tool

The Hub is split in two. `UtterUI` draws every page from plain values and closures, so `yapnip-render` can draw it from a fixture. `UtterApp/Hub` binds the stores, `AppModel` and the actions to those values. `docs/DESIGN.md` is the visual reference (Warm direction: tokens, components, page layouts).

| File | Responsibility |
|---|---|
| `UtterUI/Theme/*` | Colour tokens for light and plum-ink dark (`HubPalette`, `.hubTheme()`), brand, icon tiles, type roles, spacing, radii, surfaces and elevation as modifiers, plain-English formatting (DESIGN 2 to 7, 14) |
| `UtterUI/Components/*` | Cards, heroes, icon tiles, chips, keycaps, buttons, controls, metric tiles, meters, list rows, empty states, app icons by bundle ID, gauge, bar chart, sparkline, stage bar and calendar heatmap (DESIGN 8, 9) |
| `UtterUI/Shell/*` | `HubSection`, `HubRoute`, `HubSettingsPane`, `HubModel` (navigation, deep links, reload token, `MeetingReveal`), the sidebar (with the Notetaker recording dot and transcribing count), the page chrome (`hubPage`) and `HubShell` (NavigationSplitView) |
| `UtterUI/Pages/HomePage.swift` | Home: greeting, today's figures, recent takes, the Groq card and a tip |
| `UtterUI/Pages/InsightsPage.swift`, `UtterUI/Pages/Insights/*` | Insights cards and all their copy and figure rules (`InsightsText`) |
| `UtterUI/Pages/HistoryPage.swift`, `UtterUI/Pages/History/*` | History list, search index, detail, diff, waterfall, player strip, Correct a word and What was sent to Groq sheets, first run |
| `UtterUI/Pages/DictionaryPage.swift`, `UtterUI/Pages/Dictionary/*` | Dictionary page values, list logic, copy, export and draft checks, the Yapnip noticed card, the add and import sheets |
| `UtterUI/Pages/SnippetsPage.swift`, `UtterUI/Pages/Snippets/*` | Snippets hero, list, editor sheet with the live preview (`SnippetTry`), import review, empty state |
| `UtterUI/Pages/StylesPage.swift`, `UtterUI/Pages/Settings/StyleCatalog.swift` | Styles: a card per style with its apps, and the rules table |
| `UtterUI/Pages/ScratchpadPage.swift`, `UtterUI/Pages/Scratchpad/*` | Scratchpad page (hero, Recents, resting bar and Polish cards), the note editor view, the Polish review model and its diff layout, row text |
| `UtterUI/Pages/NotetakerPage.swift`, `UtterUI/Pages/Notetaker/*` | Notetaker: hero, setup card, meetings by day, search results, Groq budget, Up next, Undo, and their copy (`NotetakerPageText`, 14.16) |
| `UtterUI/Meeting/*` | The meeting window, pill and cards and their values (`MeetingViewState.swift`, 14.5, 14.16) |
| `UtterUI/Pages/SettingsPage.swift`, `UtterUI/Pages/Settings/*` | Settings panes (Settings > Notetaker in `SettingsNotetakerPane.swift`), settings search, the form rows, the pill and resting bar visuals (`PillCapsule`, `RestingBar`, `PillStatesSheet`) |
| `UtterUI/Pages/Settings/{MicrophoneChoices, SettingsExtrasRows}.swift` | The Microphone rows and the Undo cleanup shortcut row (5.12, 7.7) |
| `UtterApp/Hub/HubWindow.swift` | `HubWindowController` (window, restoration, live refresh) and `DockPresence` (Dock icon while the Hub, Onboarding or a note is open) |
| `UtterApp/Hub/HubContext.swift`, `HubRootView.swift` | Services for the screens; the live sidebar (status, counts, Teach Yapnip badge, microphone, Groq share, the Notetaker's recording dot and transcribing count) |
| `UtterApp/Hub/Screens/*Screen.swift` | One screen per page: loads values with `.task(id: refreshToken)` and binds the actions (`NotetakerScreen` with `NotetakerScreenModel` binds the meeting store and the meeting coordinator to the Notetaker page, 14.16) |
| `UtterApp/Hub/Screens/History/*` | History screen model (paging, search, reveal) and the audio player |
| `UtterApp/Hub/Screens/Dictionary/*` | Dictionary screen model (writes through `LexiconStore`, `LearnedStore` and `TeachUtter`) and the shared Teach Yapnip loader |
| `UtterApp/Hub/Screens/Snippets/*` | Snippets screen model: edits, Wispr Flow, CSV and JSON import through the review, export |
| `UtterApp/Hub/Screens/Settings/*` | Settings screen model: key status, chord recording, live permissions, counts, deletes |
| `UtterApp/Hub/Screens/Insights/StatsCSV.swift` | The range's timings and counts as CSV, never text |
| `UtterApp/Scratchpad/*` | `ScratchpadController` (notes, editor windows, Polish, Insert, the new note shortcut, Add to resting bar), `NoteEditorWindowController` and `NoteEditorSession` (autosave, review), `NoteTextView`, `GlobalShortcut`, preferences and marks |
| `Tools/utter-render/*` | The render tool and its fixture: a temporary `HistoryStore` filled with synthetic takes, and one fixture file per page with its proofs (`NotetakerFixture`, `MeetingFixture` and `CardsFixture` hold synthetic meetings) |
| `Tests/UtterUITests/*` | Section 11.6 |

### 2.11 Notetaker

Section 14 describes the behaviour. Pure decisions, engines and the store are in `UtterCore/Meeting`; everything that touches Core Audio, the HAL, TCC, Accessibility or windows is in `UtterApp/Meeting`; the views are in `UtterUI`.

| File | Responsibility |
|---|---|
| `UtterCore/Meeting/MeetingTypes.swift` | `Track`, `MeetingTimeline`, `MeetingState`, `MeetingStartSource`, `MeetingTitleSource`, `SystemAudioStatus`, `MeetingAudioState`, `CallApp`, `MeetingRecord`, `ChunkStatus`, `TrimMap`, `ChunkJob`, `SegmentHidden`, `TranscriptSegment`, `MeetingMark`, transcript items, `LineStamp`, `MeetingNotes`, `Artifact`, `Citation`, summary types, `NoteEnhancement`, `ActionItem`, `AskRecord`, `MeetingSearchHit`, `WhisperUsage`, `ChatModelUsage`, `WhisperRoute`, `LLMPriority`, `LLMCall`, `LLMJobRecord`, `LLMSchedulerError`, `TrackLevels`, process and page snapshots |
| `UtterCore/Meeting/MeetingInterfaces.swift` | The seams: `TranscriptStore`, `NotesStore`, `LLMJobStore`, `LLMScheduling`, `MeetingClock` (`SystemMeetingClock`, `ManualMeetingClock`), `LocalTranscriber`, `MeetingPCMReader`, `MeetingPrompts` |
| `UtterCore/Meeting/MeetingTextTools.swift` | `MeetingTextMatch` (normalizing, line hashes, quote support), `MeetingLLMOutput` (the JSON object in an answer), `MeetingPromptText` (fenced meeting data, 14.18) |
| `UtterCore/Meeting/Detect/CallDetector.swift` | Offers, withdrawals, probes, binding and the end of a call (14.2, 14.4) |
| `UtterCore/Meeting/Detect/MeetingAppCatalog.swift` | Process to app, offerable apps, call signs, Zoom's meeting window and tiles (14.2) |
| `UtterCore/Meeting/Detect/MeetingSafety.swift` | Silence stop, length cap, started by mistake (14.4) |
| `UtterCore/Meeting/Detect/VoiceCommand.swift` | "Yapnip, start notes" and "Yapnip, stop notes" (14.1) |
| `UtterCore/Meeting/Capture/CaptureRules.swift` | Mic retry delays, the zero watchdog, headphones by route (14.6) |
| `UtterCore/Meeting/Capture/TrackAligner.swift` | Both sources on one timeline by host time (14.7; adapted from SystemAudioKit, MIT) |
| `UtterCore/Meeting/Capture/MeetingTrackProcessor.swift` | Per-track VAD at -62 dBFS, levels, dictated and muted spans unvoiced (14.6) |
| `UtterCore/Meeting/Transcript/MeetingChunker.swift`, `TrimMap+Mapping.swift` | Chunks by voiced time, islands and their mapping back to meeting time (14.9) |
| `UtterCore/Meeting/Transcript/WhisperBudget.swift` | Where a cloud chunk goes, within the reserves kept for dictation (14.10) |
| `UtterCore/Meeting/Transcript/MeetingTranscriber.swift` | The durable Whisper queue: routing, uploads, line guards, retries, events, backlog (14.9) |
| `UtterCore/Meeting/Transcript/EchoDedupe.swift` | Echo lines between the tracks (14.8; rules reimplemented from Yogurt, MIT) |
| `UtterCore/Meeting/Transcript/TranscriptAssembler.swift` | Turns, marks and gap lines for the Transcript tab (14.9) |
| `UtterCore/Meeting/Notes/LLMScheduler.swift` | Every meeting chat call, within each model's minute and day (14.14) |
| `UtterCore/Meeting/Notes/SummaryParts.swift`, `SummaryEngine.swift`, `SummaryMarkdown.swift`, `ActionItemChecker.swift` | The summary by map and reduce, its Markdown, and checked action items (14.12) |
| `UtterCore/Meeting/Notes/NoteLineStamps.swift`, `NoteEnhancer.swift` | My thoughts' line stamps and enhanced notes (14.11) |
| `UtterCore/Meeting/Notes/AskEngine.swift`, `MeetingSkills.swift` | Ask, the skills and the live chips (14.13) |
| `UtterCore/Meeting/Store/MeetingSchema.swift`, `MeetingStore.swift`, `MeetingSearch.swift` | `meetings.sqlite`: schema, row codecs, the store actor and search (14.15) |
| `UtterCore/Meeting/Store/MeetingRetention.swift`, `MeetingAudioArchive.swift`, `MeetingExport.swift` | Retention, the m4a archive, Copy and Export (14.15) |
| `UtterCore/Resources/Prompts/meeting/*` | `part_summary.md`, `group_summary.md`, `final_summary.md`, `title.md`, `enhance_notes.md`, `ask.md`, the six skills in `skills/`, and `README.md` with their inputs, budgets and answer shapes |
| `UtterApp/Meeting/Detect/CallMonitor.swift` | Processes using audio from the HAL, with their apps (14.2; listener pattern after audiotap, enclosing app after Yogurt, both MIT) |
| `UtterApp/Meeting/Detect/CallProbe.swift` | Accessibility reads of browser pages and Zoom's meeting window (14.2; after Yogurt, MIT) |
| `UtterApp/Meeting/Detect/MeetingCardController.swift` | The card panel and its countdowns (14.5) |
| `UtterApp/Meeting/Capture/SystemAudioTap.swift`, `MonoRing.swift` | The global process tap and its aggregate device, the real-time hand-off ring (14.6; adapted from Yogurt and audiotap, MIT) |
| `UtterApp/Meeting/Capture/AudioCapturePermission.swift` | System Audio Recording status, request, Settings link, Test both sides (14.6; adapted from Yogurt, MIT, and AudioCap, BSD-2-Clause) |
| `UtterApp/Meeting/Capture/MeetingMicSource.swift` | The meeting microphone (14.6; adapted from Yogurt, MIT) |
| `UtterApp/Meeting/Capture/OutputRouteProbe.swift` | Speakers or headphones (14.6, 14.8) |
| `UtterApp/Meeting/Capture/MeetingRecorder.swift`, `MeetingDiagnostics.swift` | Both tracks to disk, marks, health and `diagnostics.json` (14.7) |
| `UtterApp/Meeting/AppleSpeechTranscriber.swift` | The `LocalTranscriber` actor for both tracks, including model status and installation (14.9) |
| `UtterApp/Meeting/MeetingCoordinator.swift` (+ `+Start`, `+Stop`, `+Cards`, `+Detect`, `+Recovery`), `MeetingPipeline.swift`, `MeetingModel.swift`, `MeetingWindowController.swift`, `MeetingNotesEditor.swift`, `MeetingAudioPlayer.swift`; `UtterApp/Hub/Screens/Notetaker/NotetakerScreenModel.swift` | The app wiring of section 14: the start path, stops, cards, detection, recovery, the pipeline between recorder and engines, the view values, the meeting window, the My thoughts editor, playback, the Notetaker screen (the list, search debounced 200 ms, setup actions, the budget and the deep-link reveal) |
| `UtterUI/Pages/NotetakerPage.swift`, `UtterUI/Pages/Notetaker/*` | The Notetaker page (14.16) |
| `UtterUI/Meeting/MeetingViewState.swift` | The values the Notetaker's views draw (14.16) |
| `UtterUI/Meeting/Window/*` | The meeting window: toolbar, banners, the three tabs, the Ask bar and answers sheet, citation chips, and `MeetingWindowText` (14.16) |
| `UtterUI/Meeting/Pill/MeetingPillView.swift` | The meeting pill (14.16) |
| `UtterUI/Meeting/Cards/*` | `MeetingCardCopy`, `MeetingCardQueue` and `MeetingCardView` (14.5) |
| `UtterUI/Pages/Settings/SettingsNotetakerPane.swift` | Settings > Notetaker (14.16) |
| `Tests/UtterCoreTests/Support/{MeetingTestSupport, MeetingIntegrationSupport}.swift` | `InMemoryMeetingStore` (the documented store behaviour), synthetic meetings, and the end-to-end harness with Groq stubbed |
| `Tests/UtterCoreTests/*` (the meeting suites), `Tests/UtterUITests/{MeetingCardTests, MeetingViewStateTests, MeetingWindowTests, NotetakerPageTests}.swift` | Sections 11.1 and 11.6 |

---

## 3. Shared interfaces and threading model

### 3.1 Shared types and protocols

The shared value types and the service protocols live in `Sources/UtterCore/Shared/` (section 2.1). The service protocols (`Interfaces.swift`):

```swift
public protocol TranscriptionService: Sendable {
    func transcribe(_ request: TranscriptionRequest) async throws -> TranscriptionResponse   // throws GroqError
}
public protocol ChatService: Sendable {
    func complete(_ request: ChatRequest) async throws -> ChatResponse                      // throws GroqError
}
public protocol CleanupService: ChatService {}   // dictation's cleanup and Command Mode; the Notetaker asks for ChatService
public protocol AudioRecorder: AnyObject, Sendable {
    var events: AsyncStream<RecorderEvent> { get }
    var hasVoicedAudio: Bool { get }
    var currentDuration: TimeInterval { get }
    func prepare()
    func begin(take: TakeID, pcmURL: URL)
    func finish() async throws -> RecordedTake
    func abort(keepAudio: Bool) async -> RecordedTake?
    func discardKeepingEngine()
    func stopEngine()
}
public protocol HotkeyEvents: AnyObject, Sendable {
    var actions: AsyncStream<GestureAction> { get }
    func start(config: GestureConfig) -> HotkeyStatus
    func update(config: GestureConfig)
    func stop()
    func send(_ input: GestureInput)
    func setVoicedProbe(_ probe: @escaping @Sendable () -> Bool)
    func activityCount() -> Int
}
public protocol ContextProvider: Sendable {
    func capture(takeID: TakeID, mode: DictationMode, settings: Settings) async -> DictationContext
    func readSelectionWithCopy() async -> String?
}
@MainActor public protocol Inserter: AnyObject {
    func insert(_ request: InsertionRequest) async -> InsertionOutcome
    func copy(_ text: String) async
}
```

`GestureMachine`, `GroqClient`, `TranscriptionSession`, `DictationPipeline`, `QuotaTracker`, `HistoryStore`, `LexiconStore` and the other cross-module entry points are public types in their own files. The Notetaker's seams are in `UtterCore/Meeting/MeetingInterfaces.swift` (14). Modules reach each other only through these entry points and the shared types (section 12), so tests can swap any service for a stub.

### 3.2 Which thread runs what

| Context | Runs | Rules |
|---|---|---|
| Main actor | `DictationCoordinator`, `AppModel`, `SettingsStore`, all UI, `PasteInserter` (NSPasteboard and CGEvent posting) | Never block: no AX calls, no `AVAudioEngine.start()`, no sqlite on main |
| Event tap thread `utter.eventtap` | `EventTapMonitor` callback and its `GestureMachine` (inside a `Mutex`), deadline `CFRunLoopTimer` | The callback returns within about 1 ms. No AX, no main-thread sync, no logging of key content. Actions leave through an `AsyncStream` continuation |
| Audio render thread | `AVAudioSinkNode` render block in `AudioCapture` | Convert, append to a buffer under a `Mutex`, hand work to the recorder queue. No allocation-heavy work beyond the converter output buffer |
| Recorder serial queue `utter.audio` | Engine start and stop, PCM file appends, VAD, chunk cuts, level throttling | Engine start (50 to 150 ms) happens here, never on main |
| `AXContextProvider` actor | AX queries with `AXUIElementSetMessagingTimeout(element, 0.25)` | Returns Sendable value types only; AX objects never leave the actor |
| Swift concurrency pool | `GroqClient`, `TranscriptionSession` (actor), `DictationPipeline`, `QuotaTracker` (actor), `HistoryStore` (actor) | Network and sqlite |
| NWPathMonitor queue `utter.net` | Reachability callback | Hops to the main actor with `Task { @MainActor in ... }` |
| Main actor (Notetaker) | `MeetingCoordinator` and its extensions, `MeetingModel`, `MeetingCardController`, the meeting window and pill | No Core Audio setup, no file IO, no sqlite |
| HAL real-time IO threads | The tap's IOProc and the meeting mic's `AVAudioSinkNode` block | Copy into a preallocated `MonoRing` only: no allocation, no logging, no waiting beyond one copy under its `Mutex` (14.6) |
| Meeting queues `utter.meeting.audio`, `utter.meeting.calls`, `utter.meeting.tap.listeners`, `utter.meeting.route`, `utter.meeting.probe`, `utter.meeting.permission` | `MeetingRecorder` (drains, alignment, VAD, file appends, tap and mic builds), `CallMonitor` (HAL process list and listeners), tap rebuild notices, `OutputRouteProbe`, Test both sides and the permission probe tap | Core Audio setup and teardown happen here, never on main |
| `CallProbe` actor | Accessibility reads of browsers and Zoom with a 250 ms messaging timeout | Accessibility elements and window numbers never leave the actor (14.2) |
| Swift concurrency pool (Notetaker) | `MeetingStore`, `MeetingTranscriber`, `LLMScheduler`, `SummaryEngine`, `NoteEnhancer`, `AskEngine` (actors); `MeetingAudioArchive` at utility priority | Network, sqlite and file conversion |

### 3.3 Swift 6 concurrency rules

1. Types that own callbacks fired on other threads (`EventTapMonitor`, `AudioCapture`) are **nonisolated** `final class ...: @unchecked Sendable` with all mutable state in `Synchronization.Mutex`. Never create an audio tap block, AVAudioConverter input block or tap callback inside a `@MainActor` type or method: Swift 6 infers main-actor isolation for such closures and traps at runtime when the audio thread calls them.
2. Do not set `defaultIsolation(MainActor.self)` on any target.
3. C global variables such as `kAXTrustedCheckOptionPrompt` are rejected ("not concurrency-safe"). Use the string value: `AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)`.
4. CF types (`CFMachPort`, `CFRunLoopSource`, `AXUIElement`) are not Sendable. To hand a `CFMachPort` to the tap thread's closure, bind it with `nonisolated(unsafe) let machPort = tap` first.
5. Hop to the main actor with `Task { @MainActor in ... }` from callbacks; never `DispatchQueue.main.sync`.
6. Prefer `AsyncStream.makeStream(of:)` for single-consumer event channels (gesture actions, recorder events).
7. Use `Mutex` (Synchronization, macOS 15+) rather than locks or atomics for shared state.

---

## 4. Gesture and dictation state machines

### 4.1 Gesture machine (`GestureMachine`, pure, on the tap thread)

Timings (from `Settings.gestureConfig`):

| Constant | Default | Range or note |
|---|---|---|
| `minHold` | 200 ms | 150 to 300 ms setting |
| `tapMax` | 300 ms | a release under this with no voiced audio counts as a tap |
| `doubleTapWindow` | 350 ms | tap release to second press |
| `maxTake` | 600 s | hold and hands-free |
| `capWarningLead` | 60 s | warning at 540 s |
| Silent chord cancel | under 1.5 s of audio | decided by the coordinator from `currentDuration` |
| Undo notice | 5 s | |

Inputs are `GestureInput` (`Shared/HotkeyTypes.swift`). `others` and `modifiers` use `ModifierSet` (shift, control, option, command); Caps Lock and Fn are never included. "Clean" means `others == []`, or `others == [.shift]` with Command Mode enabled (mode `.command`). Esc is key code 53.

Every transition returns `GestureOutput(swallow:actions:nextDeadline:)`. The machine also keeps `busy: Bool` (from `.pipelineBusy`) and `swallowedKeyCodes: Set<UInt16>`: whenever a key-down is swallowed its code is inserted, and the matching key-up is swallowed and removed. Unless a row says "swallow", the event passes through unchanged. flagsChanged events are never swallowed.

| From | Input | Condition | To | Actions | Deadline |
|---|---|---|---|---|---|
| idle | `triggerDown(others)` | enabled and clean | armed(new id, mode, t) | `begin(id, mode)` | t + minHold |
| idle | `triggerDown` | not clean or disabled | idle | none | |
| idle | `externalLock(mode)` | enabled | locked(new id, mode, t, triggerHeld: false, cleanPress: false) | `lock(id, mode)` | t + maxTake - lead |
| idle, dead, tapPending | `keyDown` matching `pasteLast` (modifiers equal, not repeat) | | unchanged (tapPending goes to idle with `releaseMic` first) | `pasteLast`, **swallow** | |
| idle, dead, tapPending | `keyDown` matching `copyLast` | | as above | `copyLast`, **swallow** | |
| idle, dead, tapPending | `keyDown` matching `undoCleanup` | | as above | `undoCleanup`, **swallow** | |
| idle, dead, tapPending | `keyDown` matching `toggleMeeting` (Control-Option-M by default, 14.1) | | as above | `toggleMeeting`, **swallow** | |
| idle, dead | `keyDown` Esc | busy | unchanged | `cancelProcessing`, **swallow** | |
| armed | `tick` | t >= downAt + minHold | holding | `confirm(id)` | downAt + maxTake - capWarningLead |
| armed | `triggerUp` | (always under minHold) | tapPending(t) | `discardTap(id)` | t + doubleTapWindow |
| armed | `modifierDown(.shift)` | mode is dictation and Command Mode enabled | armed, mode command | `modeChanged(id, .command)` | unchanged |
| armed | `modifierDown(.control or .command)` | | dead | `cancel(id, .chord)` | none |
| armed | `modifierDown(.option)` | the other Option key | armed | none | |
| armed | `keyDown` (any key, Esc included) | | dead | `cancel(id, .chord)` | none |
| armed | `mouseDown` | | dead | `cancel(id, .mouse)` | none |
| armed | `externalCancel` or `externalStop` | | dead | `cancel(id, .external)` | none |
| holding | `triggerUp(voiced)` | t - downAt < tapMax and not voiced | tapPending(t) | `discardTap(id)` | t + doubleTapWindow |
| holding | `triggerUp(voiced)` | otherwise | idle | `stop(id, .released)` | none |
| holding | `keyDown` Esc | | dead | `cancel(id, .escape)`, **swallow** | none |
| holding | `keyDown` other | | dead | `cancel(id, .chord)` | none |
| holding | `modifierDown(.control or .command)` | | dead | `cancel(id, .chord)` | none |
| holding | `modifierDown(.shift or .option)` | | holding | none | |
| holding | `mouseDown` | | dead | `cancel(id, .mouse)` | none |
| holding | `tick` | t >= downAt + maxTake - lead, warning not sent | holding | `capWarning(id)` | downAt + maxTake |
| holding | `tick` | t >= downAt + maxTake | dead | `stop(id, .cap)` | none |
| holding | `externalStop` / `externalCancel` | | dead | `stop(id, .pillButton)` / `cancel(id, .external)` | none |
| tapPending | `triggerDown(others)` | clean and t <= releasedAt + window | locked(new id, mode, t, triggerHeld: true, cleanPress: false) | `lock(id, mode)` | t + maxTake - lead |
| tapPending | `triggerDown` | not clean | idle | `releaseMic` | none |
| tapPending | `externalLock(mode)` | enabled | locked(new id, mode, t, triggerHeld: false, cleanPress: false) | `lock(id, mode)` | t + maxTake - lead |
| tapPending | `tick` | t > releasedAt + window | idle | `releaseMic` | none |
| tapPending | `keyDown`, `mouseDown`, `modifierDown` | | idle | `releaseMic` (plus `cancelProcessing` and **swallow** for Esc when busy) | none |
| locked | `triggerDown(others)` | | locked, triggerHeld true, cleanPress = (others empty) | none | unchanged |
| locked | `triggerUp` | cleanPress | idle | `stop(id, .lockedPress)` | none |
| locked | `triggerUp` | not cleanPress (this includes the release of the locking press) | locked, triggerHeld false | none | unchanged |
| locked | `keyDown` Esc | | dead if triggerHeld, else idle | `cancel(id, .escape)`, **swallow** | none |
| locked | `keyDown` other, `mouseDown`, `modifierDown` | | locked, cleanPress false | none (typing and clicking never end a locked take) | unchanged |
| locked | `tick` | warning, then cap | locked, then dead or idle | `capWarning(id)`, then `stop(id, .cap)` | |
| locked | `externalStop` / `externalCancel` | | dead if triggerHeld, else idle | `stop(id, .pillButton)` / `cancel(id, .external)` | none |
| dead | `triggerUp` | | idle | none | none |
| dead | `triggerDown` | (only after a missed release) | handled as idle | | |
| any | `pipelineBusy(b)` | | unchanged | none; sets busy | unchanged |
| any | `keyUp(code)` | code in swallowedKeyCodes | unchanged | **swallow**, remove code | unchanged |

Edge rules:

- `releaseMic` is also emitted when a tap is followed by nothing. The recorder keeps its engine running only during tapPending.
- Paste, copy, undo cleanup and meeting chords are matched only outside armed, holding and locked. In armed and holding the Ctrl press already cancelled the take (dead), so Right Option then Ctrl then V still pastes, and Control-Option-M still starts or stops notes. The undo and meeting chords are swallowed only when they are enabled and match; while a shortcut recorder listens all four are off (`chordsPaused`).
- `externalLock` comes from a click on the resting bar (10.1, `HandsFreeStarter`). It starts a hands-free take as a double-tap would, but with the trigger up; it is ignored in armed, holding, locked and dead, and while disabled (paused).
- `GestureMachine` is deterministic: time comes only from `at:`. IDs come from the injected `makeID`.

### 4.2 Event tap driver (`EventTapMonitor`)

- `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, ...)` for `flagsChanged`, `keyDown`, `keyUp`, `leftMouseDown`, `rightMouseDown`, `otherMouseDown`. Run loop source on a dedicated `Thread` (QoS userInteractive) running `CFRunLoopRun()`.
- Events whose `eventSourceUserData` equals `AppIdentity.syntheticEventTag` pass through untouched and are not counted.
- `flagsChanged`: the key code says which modifier changed (61 right Option, 58 left Option, 56 and 60 Shift, 59 and 62 Control, 55 and 54 Command; 63 Fn and 57 Caps Lock are ignored). Whether it is now down comes from its device bit (0x40 right Option, 0x20 left Option, 0x02/0x04 Shift, 0x01/0x2000 Control, 0x08/0x10 Command), falling back to the shared flag when the keyboard reports no device bits (Talkify logic).
- Trigger: `right` uses 61, `left` uses 58, `either` uses whichever Option goes down first while no trigger is active; the other Option is then an ordinary `.option` modifier. Trigger down sends `triggerDown(others:)`; trigger up sends `triggerUp(voiced: probe())`. Other modifiers send `modifierDown` on their down transition only.
- `keyDown` sends `keyDown(keyCode:modifiers:isRepeat:)` with `modifiers` from the shared flags and `isRepeat` from `keyboardEventAutorepeat`. Non-repeat key-downs and mouse-downs increment the activity counter.
- After every `handle`, the driver reschedules one `CFRunLoopTimer` on the tap thread to `nextDeadline`; it fires `handle(.tick, at: systemUptime)`.
- `tapDisabledByTimeout` and `tapDisabledByUserInput`: re-enable immediately. A 2 s watchdog timer re-enables the tap if `CGEvent.tapIsEnabled` is false.
- `start(config:)` returns `.needsAccessibility` when `AXIsProcessTrusted()` is false. If trusted but `tapCreate` returns nil, it calls `CGRequestListenEventAccess()` once and returns `.needsInputMonitoring`.
- Secure Event Input hides key-downs from the tap, so chord-cancel and Esc cannot see keys while flagsChanged still arrives. A trigger press that would start a take (idle, dead or tap pending) is dropped with its release while `IsSecureEventInputEnabled()` is true (`SecureInputGate`), and the first dropped press of a streak shows "Secure input is on in <App>: dictation paused". A press that stops a hands-free take still goes through. While secure input is on and no flagsChanged event has reached the tap, the menu warns "Secure input on in <App>: the hotkey may not work".

### 4.3 Dictation lifecycle (coordinator, main actor)

`AppModel.phase` (`DictationPhase`) drives the pill. The coordinator reacts to gesture actions, recorder events and pipeline stages:

| Event | Coordinator does | Phase after |
|---|---|---|
| `begin(id, mode)` | `recorder.begin(take: id, pcmURL: AppPaths.pcm(for: id))` (deferred to `confirm` when `startMicAfterHold`); `groq.prewarmIfIdle()`; start `contextTask = contextProvider.capture(...)`; snapshot lexicon and settings; create `TranscriptionSession` with `lexicon.whisperPrompt()` and, for dictation with progressive cleanup on, a `ProgressiveCleanup` fed by the session's `onCommit` (5.11) | armed(mode) |
| context arrives with `blockedReason` | `hotkey.send(.externalCancel)`, `recorder.abort(keepAudio: false)`; no history row | notice (password field or app off) |
| `confirm(id)` | Insert history row with status `recording`; show pill; play start sound when `.started(id)` has arrived (immediately if it already has) | listening(mode) |
| `modeChanged(id, mode)` | Update mode; Command Mode reads `selectionLength` from the context | armed(mode) |
| `.chunkReady(id, chunk)` | `session.submit(chunk)` | unchanged |
| `.silentInput` | Notice "No audio from <device>. Mic muted?"; keep recording | unchanged (notice overlays) |
| `lock(id, mode)` | As `begin` plus `confirm`, lock sound (also after a click on the resting bar) | locked(mode) |
| `capWarning(id)` | Soft sound, "1 min left" | unchanged |
| `discardTap(id)` | `recorder.discardKeepingEngine()`, `session.cancel()`; if the hold had been confirmed (a silent 200 to 300 ms press), hide the pill silently and delete its history row | idle |
| `releaseMic` | `recorder.stopEngine()` | idle |
| `stop(id, reason)` | `progressive.freeze()` (5.11); stop sound; `quota.recordTake()`; increment the busy count and `hotkey.send(.pipelineBusy(true))`; run the take task (below) | transcribing(mode) |
| `cancel(id, reason)` | `audio = recorder.currentDuration`; `session.cancel()`; `recorder.abort(keepAudio: audio >= 1.5)`. Chord or mouse under 1.5 s: silent, delete the row. Otherwise row status `cancelled`, cancel sound, notice "Cancelled", with an Undo button only when audio was kept | idle or notice |
| `cancelProcessing` | Cancel the current take task (URLSession tasks cancel); row status `cancelled`, raw text kept if Whisper had answered; notice with Undo | notice |
| `pasteLast`, `copyLast` | Section 7.5 | unchanged |
| `undoCleanup` | Section 7.7 | unchanged |
| `.deviceSwitched(id, name)` | Notice "Mic disconnected, using <name>" over the recording pill: at the hold for a take that opened the fallback of a missing picked mic (once per disconnect), at once for a device lost mid-take | unchanged |
| `.inputsChanged` | `AppModel.inputs` from the recorder; the picked mic's name saved while it is connected | unchanged |

Take task after `stop` (one Swift `Task` per take, held so Esc can cancel it):

1. `take = try await recorder.finish()`. If `take.longestVoicedRun < 0.25`: no API call; if the hold lasted over 1.5 s show "No speech heard"; delete the row; done.
2. For a locked take, re-capture the context now (focus may have moved): `contextProvider.capture` again, in parallel with step 3. For Command Mode with no AX selection, start `contextProvider.readSelectionWithCopy()` in parallel.
3. `assembly = try await session.finish(tail: take.tail, voicedSeconds: take.voicedDuration)`. Empty text: row `noSpeech`, notice "No speech heard". Errors: see 4.4.
4. `result = await pipeline.finish(...)` (or `pipeline.command(...)`), with `onStage` moving the phase to `cleaning`.
5. Phase `inserting`; `outcome = await inserter.insert(...)` through the serial insert queue (one insertion at a time, in take order).
6. Upsert the history row (status `inserted` or `copied`), `lexiconStore.recordUse`, decrement the busy count and send `.pipelineBusy(false)` when it reaches 0 (every exit path of the task does this, errors and cancels included), show `result.notice` if any, else idle.
7. Off the critical path at utility priority: convert `<id>.pcm` to `<id>.m4a` (AAC 32 kbps) on success or `<id>.flac` when the row is failed or cancelled, update `audioFile`, delete the `.pcm`. With audio retention `none`, delete the audio of successful takes instead.

A new take may start while an earlier one is still processing; their insertions are serialized.

Launch tasks (`AppDelegate`): ensure directories; load settings, lexicon and prompts; `historyStore.markInterrupted()` and convert orphan `.pcm` files to FLAC rows with status `failed(interrupted)`; purge retention; `recorder.prepare()`; `hotkey.setVoicedProbe { [recorder] in recorder.hasVoicedAudio }`; start the tap; start NWPathMonitor; schedule the daily purge and the 60 s retry check; create the Scratchpad controller and register its shortcut (10.6); read the local day's totals; show onboarding if `onboardingCompleted` is false, else reopen the Hub when it was open at quit (10.5).

### 4.4 Failure handling

| Condition | Where detected | Behaviour | History | Notice |
|---|---|---|---|---|
| Tap, or chord cancel under 1.5 s | gesture, coordinator | Drop audio | none | none |
| Chord cancel 1.5 s or more, Esc | coordinator | Keep audio | cancelled | "Cancelled", Undo 5 s |
| Esc while processing | coordinator | Cancel tasks; a Whisper result that already arrived is stored | cancelled | "Cancelled", Undo (no second Whisper call if text exists) |
| Silent hold (longest voiced run under 0.25 s) | recorder VAD | No API call | none | "No speech heard" only for holds over 1.5 s |
| Empty text after the hallucination guard | session | Nothing inserted | noSpeech | "No speech heard" |
| No key in Keychain | GroqClient `missingKey` | Save audio | failed(missingKey) | "Add your Groq key in Settings" (opens Settings on click) |
| HTTP 401 | `unauthorized` | Save audio | failed(unauthorized) | "Groq key rejected, check Settings" |
| Offline or transport error after one retry | session | Save audio; retried when NWPathMonitor reports the network back | failed(offline) | "Offline, saved for retry" |
| Whisper timeout (3 s + 0.05 s per audio second) after one retry | session | Save audio | failed(timeout) | "Could not transcribe, saved in History" |
| Whisper 5xx after one retry | session | Save audio | failed(server) | same |
| Whisper 429 | session | Same request on `model.other` once; if that is also limited, wait when `retry-after` is 3 s or less, else save | failed(speechRateLimited), `retryAfter` set | "Speech rate limited, saved for retry" |
| Whisper 400 `invalid_prompt` | session | Retry once without the prompt | normal | none |
| Cleanup timeout, 429, cooldown, TPM gate, 5xx or transport | pipeline | Insert the rules text | inserted, `fallbackReason` set | "Cleanup unavailable, inserted lightly cleaned text", at most once per cooldown (429) or once per 10 minutes (others) |
| Guard rejects the LLM output | pipeline | Insert the rules text | inserted, `fallbackReason` guard* | none |
| Focused element is `AXSecureTextField` | context at key-down | Never record | none | "Password field, dictation off" |
| Denylisted app | context | Never record or read context | none | "Yapnip is off in <App>" |
| Secure Event Input on (other cases) | context and inserter | Record; copy instead of paste | copied | "Secure input is on in <App>, text copied. Press Cmd+V" |
| AX reports a non-editable focus outside terminals and editors | inserter | Copy, no restore | copied | "No text field, copied" |
| Accessibility not granted | inserter | Copy | copied | "Yapnip needs Accessibility, text copied" |
| Microphone not authorized or engine failure | recorder `.failed` | Cancel the take | none | "Yapnip needs the microphone" or "Microphone unavailable" |
| Cap reached | gesture | Stop and process, never discard | normal | "1 min left" at 9 minutes |
| Command Mode 429, timeout or failure | pipeline | Selection untouched | failed or inserted | "Command failed, selection unchanged" |
| Selection over 6,000 characters | context | No call | none | "Selection too long" |

Automatic retries (`RetryScheduler`): every 60 s and on network-back, take `historyStore.pendingRetries(now:)` (failed rows of the last 24 hours with `retryAfter` passed and `retryCount < 3`), re-run them from audio, store the result, copy the newest result to the clipboard without restore and show "Recovered text copied" (focus has moved, so never paste).

---

## 5. Pipeline, latency budget and text processing

### 5.1 Stages

```
Right Option down   begin: mic on (keep audio from here), prewarm HTTPS if idle 30 s, capture context and style (AX, 0.25 s timeouts)
  +200 ms           confirm: pill Listening, start sound after the first buffer, history row "recording"
  every cut         takes over 25 s: chunk cut at a pause, trimmed, FLAC, uploaded in the background (at most 2 in flight)
  every commit      takes of about 170 words or more: committed text cleaned in the background, kept up to its last sentence but one (5.11)
Right Option up     finish: flush converter, close PCM file, tail PCM
                    voiced check (no speech: stop, no API call)
                    trim + FLAC encode of the tail
                    Whisper on the tail (language en, temperature 0, prompt = glossary + previous chunk tail)
                    wait for pending chunks, join, hallucination guard
                    rules pass: whitespace, fillers, doubled words, dashes, dictionary, snippets, press enter, ellipses
                    skip-LLM decision and quota gate
                    qwen cleanup (timeout; 429 or failure inserts the rules text); with progressive parts, the tail only (5.11)
                    faithfulness guard, final pass, snippet restore, post-format
                    smart spacing, paste (Cmd+V), optional Return, clipboard restore after 400 or 800 ms
                    history row, use counts, audio conversion (background)
```

Latency is measured from the trigger key-up to the posted V key-down of Cmd+V and stored in `StageTimings` for every take.

### 5.2 Latency budget for a 10-second take on a warm connection

| Stage | p50 budget | Basis |
|---|---|---|
| Key-up to `finish()` returning the tail | 15 ms | estimate: converter flush, file handle close |
| VAD trim and FLAC encode of 10 s | 10 ms | local processing |
| Whisper turbo, FLAC, `json`, with prompt | 290 ms | network and transcription |
| Hallucination guard, rules pass, skip decision | 5 ms | deterministic, no regex compilation per call (compile once) |
| qwen cleanup, about 750-token prompt | 290 ms | network and optional cleanup |
| Guard, final pass, post-format | 2 ms | |
| Insert: clipboard write, 20 ms pre-paste wait, Cmd down, 5 ms, V down | 30 ms | the waits in 7.2 |
| **Total with cleanup** | **about 640 ms** | under 700 ms |
| **Total with the LLM skipped** | **about 350 ms** | under 500 ms |

The target p50 for this case is under 700 ms. [Features](FEATURES.md#2-pipeline-and-latency) lists targets by take length. `UsageStats` reports the same buckets.

### 5.3 Timeouts and retries

| Call | Total deadline (`withDeadline`) | Retries |
|---|---|---|
| Whisper request | 3 s + 0.05 s per uploaded audio second | One immediate retry on timeout, transport error or 5xx (same model). On 429, one try on `model.other`. On 400 `invalid_prompt`, one retry without prompt |
| Cleanup | `min(3.0, 1.2 + 0.004 x words)` s | None: fall back to the rules text |
| Progressive part, tail | The cleanup deadline for the part's own words | None: a part falls back to one full cleanup at release, a tail to its rules text (5.11) |
| Release wait for a running progressive part | 0.5 s | None: the part is cancelled and one full cleanup runs |
| Command Mode | 6 s | None |
| Prewarm `GET /models` | 5 s | None; errors ignored |
| Test key `GET /models` | 5 s | None |

`URLRequest.timeoutInterval` is an idle timeout, not a total one, so totals use `withDeadline` (`Pipeline/Deadline.swift`), which cancels the request task.

### 5.4 Groq requests

Whisper (`POST /openai/v1/audio/transcriptions`, multipart):

| Field | Value |
|---|---|
| `file` | `yapnip.flac` with `Content-Type: audio/flac` (or `yapnip.wav`, `audio/wav`) |
| `model` | `whisper-large-v3-turbo` (setting: `whisper-large-v3`) |
| `language` | `en` |
| `temperature` | `0` |
| `response_format` | `json` |
| `prompt` | Omitted when empty. Otherwise `"Term1, Term2, ..., TermN."` (at most 260 characters: starred terms, then the terms the rules pass corrected most often, then dictionary file order), then for chunk 2 onward a space and the last 40 words of the previous chunk's text; total at most 896 characters, dropping whole glossary terms from the end first |

Chat (`POST /openai/v1/chat/completions`, JSON):

```json
{"model": "qwen/qwen3.8-27b", "messages": [{"role": "system", "content": "..."}, {"role": "user", "content": "..."}],
 "temperature": 0, "reasoning_effort": "none", "max_completion_tokens": 400, "stream": false}
```

Common: header `Authorization: Bearer <key>` (never logged), `User-Agent: Yapnip/<version> (macOS)` set on the session, one ephemeral `URLSession` (keep-alive, HTTP/2, `httpMaximumConnectionsPerHost = 4`, `waitsForConnectivity = false`). Responses: read `.text` (Whisper) or `choices[0].message.content` and `usage.prompt_tokens`, `usage.completion_tokens` (chat). Parse `x-ratelimit-limit-requests`, `x-ratelimit-remaining-requests`, `x-ratelimit-reset-requests`, `x-ratelimit-limit-tokens`, `x-ratelimit-remaining-tokens`, `x-ratelimit-reset-tokens` and `retry-after` on every response. Whisper returns only the request headers. Chat returns both request and token headers. Yapnip estimates each model's refill rate from its headers (9.7).

Error mapping: 401 `unauthorized`; 429 `rateLimited(retryAfter)`; 400 with `code == "invalid_prompt"` `invalidPrompt`; other 4xx `badRequest(status, message)` (message from the error JSON, never the request); 5xx `server`; `URLError.notConnectedToInternet`, `.networkConnectionLost`, `.cannotFindHost`, `.dataNotAllowed` `offline`; `URLError.cancelled` or task cancellation `cancelled`; other `URLError` `transport`; deadline `timeout`.

### 5.5 Progressive chunks

- The recorder feeds VAD frames to `ChunkPlanner`. A cut happens at the first pause of at least 400 ms that starts after 25 s of chunk audio, placed in the middle of the pause. If there is no such pause by 40 s, the cut falls on the quietest 100 ms window in the last 2 s. The recorder then emits `.chunkReady` with the untrimmed PCM since the previous cut and keeps only the audio after the cut in memory.
- `TranscriptionSession.submit` trims (5.10) and encodes the chunk and uploads it, at most 2 requests in flight (a third waits). Each chunk's prompt is the glossary plus the tail of the newest finished chunk text before it.
- `finish(tail:)` uploads the tail the same way, awaits every chunk in order, filters each through the hallucination guard, then joins with `TranscriptJoiner` (remove the longest duplicated word run of 2 to 6 words across a boundary, compared case- and punctuation-insensitively; a single duplicated word is removed only if it has 4 or more letters).
- Takes under 25 s are a single request. A 60 s take uses at most 3 requests.
- `cancel()` cancels in-flight requests but keeps texts that already arrived; `partialAssembly()` returns them for Undo.
- `onCommit` (optional, set at init) receives the committed transcript each time it grows while recording: chunk texts joined in index order up to the first chunk still in flight. Progressive cleanup (5.11) is its only user.
- `TranscriptionSession.transcribe(_:...)` (retries, Undo from audio, yapnip-cli) plans cuts offline with `ChunkPlanner.plan` and submits all non-final chunks before the tail.

### 5.6 Rules pass (`RulesPass.run`)

Deterministic, under 5 ms for 1,000 words; regexes compiled once as static lets. In order:

1. Normalize whitespace and Unicode (NFC), trim.
2. Delete standalone fillers `um`, `uh`, `uhm`, `er`, `erm`, `hmm`, `mm`, `ah` (case-insensitive, whole word, with an adjacent comma), then re-capitalize a sentence start that lost its first word. Set `fillersOrHedges` when any were found.
3. Collapse doubled function words: `the the`, `a a`, `an an`, `to to`, `I I`, `and and`, `of of`, `in in`, `is is`, `it it`, `we we`, `you you`, `for for`, `on on`. Keep `that that` and `had had`.
4. Replace em and en dashes (and spaced hyphens used as dashes) with `, `.
5. Dictionary: `lexicon.applyReplacements` (heard-as variants to terms, case-insensitive, whole word, longest first; also case-normalizes distinctive terms: multiword terms and terms with an inner capital, digit or dot, such as `Claude Code`, `useEffect`, `Next.js`). Single plain words such as `Conductor` or `Slack` are case-corrected only through heard-as variants and the LLM glossary, so "cut me some slack" survives.
6. Snippets: normalize the text (lowercase, strip punctuation) and match triggers on whole words, longest first. If the whole take equals a trigger, `wholeTakeSnippet` is set and `text` becomes the expansion with variables filled (`{date}` as `yyyy-MM-dd`, `{time}` as `HH:mm`, `{clipboard}` from the injected closure). Otherwise each trigger becomes `⟦S1⟧`, `⟦S2⟧` and so on, with `placeholders` mapping them to expansions.
7. Press enter: if enabled and the text ends with `press enter`, `press return` or `hit enter` (case-insensitive, optional comma or period before it, trailing punctuation allowed), strip it and set `pressEnter`. If nothing is left, set `pressEnterOnly`. With the toggle off the phrase stays in the text.
8. Ellipses: a trailing `...` or `…` becomes `.`; an inner one becomes `,`.
9. Flags for the skip rule: hedges (`like`, `you know`, `I mean`, `sort of`, `kind of`, `basically`, a leading `so` or `okay so`); corrections (`actually`, `no wait`, `wait`, `sorry`, `scratch that`, `make that`, `rather`, `no no`, `let me rephrase`); spoken formatting (`new line`, `new paragraph`, `bullet`, `number one`, `first`, `second`, `period`, `comma`, `colon`, `question mark`, `dot`, `at sign`, `slash`, `underscore`, `dash`); `glossaryNearMiss` when `lexicon.nearMisses(in:)` is non-empty; `hadSpokenNewLine` for `new line` or `new paragraph`.

`expandedText` (rules text with placeholders expanded) is the fallback inserted whenever the LLM is skipped or rejected.

`RulesPass.finalPass` runs on accepted LLM output: `applyReplacements` again, dashes to commas, trim, collapse spaces (newlines kept).

### 5.7 Skip-the-LLM rule (`SkipRule.decide`)

In order, the first match wins:

1. `wholeTakeSnippet` set: skip (`wholeTakeSnippet`).
2. `pressEnterOnly`: skip (`pressEnterOnly`).
3. Style `raw`: skip (`styleRaw`).
4. Cleanup disabled: skip (`cleanupDisabled`).
5. Style `email`: call.
6. Lean mode: call only when `correction` or `spokenFormatting` is set, else skip (`leanMode`).
7. 25 words or fewer and no `fillersOrHedges`, `correction`, `spokenFormatting`, `glossaryNearMiss` or `snippetPlaceholder` flag: skip (`shortAndClean`).
8. Otherwise call.

`QuotaTracker.chatGate(model:estimatedTokens:)` also checks cooldowns, daily requests and tokens, and the rolling minute's requests. Exhausting any of these skips cleanup. A fresh header showing too few tokens for the estimate (prompt overhead, transcript and `max_completion_tokens`) with more than 2 s to reset gives `.skip(.tokensPerMinute)`. Without fresh token headers, the gate checks locally recorded use in the last minute. `.allowLean` applies rule 6.

### 5.8 Hallucination guard (per chunk)

1. Trim; text that is only punctuation or whitespace becomes empty.
2. Remove credit phrases anywhere, case-insensitively: "thanks for watching", "thank you for watching", "thank you so much for watching", "please subscribe", "like and subscribe", "please like and subscribe", "subtitles by the amara.org community", "subtitles by", "transcribed by".
3. A lone doubtful phrase ("thank you", "thanks", "thank you very much", "you", "bye", "bye bye", "okay", "ok", "hmm", "music", "applause"), compared without punctuation, becomes empty when `voicedSeconds < 0.3`.
4. Prompt echo: if the text equals the prompt, or is a prefix of it, or at least 60% of its words belong to glossary terms and it has 12 words or fewer, it becomes empty. A chunk that starts with the previous chunk's tail words has that prefix removed.
5. Repetition loops: any 1 to 6 word sequence repeated 4 or more times in a row collapses to one occurrence.

### 5.9 Faithfulness guard (`FaithfulnessGuard.check`)

`unwrap` first strips `<think>...</think>`, code fences the input did not contain, wrapping quotes, and echoed `<transcript>` tags. Then the output is rejected (fallback to `expandedText`) when:

- `finish_reason` was `length` (`truncated`, checked by the pipeline before the guard);
- empty (`emptyOutput`);
- word count outside 0.5x to 1.4x of the input's word count, ignoring list markers and line breaks, checked only when the input has 8 or more words (`guardLength`);
- it opens with an answer or refusal that the input did not open with: "sure, here", "here's", "here is", "certainly", "of course", "i can't", "i cannot", "i'm sorry", "as an ai", "i'd be happy" (`guardAnswer`);
- a protected token of the input is missing (`guardProtectedToken`): URLs, emails, paths (contain `/` or start with `~` or `.`), identifiers (camelCase, PascalCase with an inner capital, snake_case, kebab-case with a digit, `file.ext`, `--flags`), digit runs (commas ignored), and dictionary terms present in the input. Exception: tokens that occur only before the last correction marker may disappear, since backtracking removes them;
- a placeholder `⟦Sn⟧` is missing or duplicated (`guardPlaceholder`).

On acceptance: `finalPass`, restore placeholders, then `PostFormat.apply`.

### 5.10 Audio capture details

- `AVAudioEngine` input node connected to an `AVAudioSinkNode` (10.7 ms render buffers; an input tap delivers 100 ms buffers on macOS). The render block averages channels into a preallocated ring under a `Mutex`; the recorder queue drains it every 20 ms and converts with one `AVAudioConverter` to 16 kHz mono Int16. The graph stays prepared between takes (fresh per take for Bluetooth inputs); the mic runs only during a take and the double-tap window.
- Pre-roll: audio is kept from the first buffer after `begin`. While the engine runs between takes (tapPending), the recorder keeps a 300 ms ring so a locking second press includes the 150 ms before it.
- Converted samples are appended to `<id>.pcm` (raw Int16 little-endian) in about 100 ms batches on the recorder queue, so a crash leaves recoverable audio.
- VAD: 20 ms frames, RMS in dBFS. Voiced above `max(floor + 10 dB, -55 dBFS)` with 100 ms hangover. The floor starts at -60 and follows the 100 ms average power: it drops at once to a lower level and otherwise rises 0.05 dB per frame (1 dB per frame for the first 15 frames at or above -70 dBFS). Frames under -70 dBFS never move it. It is clamped to -80 to -45 dBFS. Longest voiced run tolerates gaps up to 60 ms. `hasVoicedAudio` turns true at a 0.25 s run.
- Trimming (per chunk, before upload): leading and trailing silence removed keeping 150 ms of padding; internal pauses longer than 1.5 s shortened to 0.6 s (0.3 s kept on each side).
- Levels: per 20 ms frame, normalized by `LevelMeter`, throttled to about 30 Hz, emitted as `.level`.
- No-audio warning: every frame below -70 dBFS for the first 1.5 s emits `.silentInput` once.
- Memory: only audio since the last cut stays in memory (at most about 40 s, 1.3 MB). Idle target under 50 MB, recording under 80 MB.
- `AVAudioEngineConfigurationChange` (device switch): rebuild the graph; an active take continues in the same file, on its device while that device is connected (5.12).

### 5.11 Progressive cleanup (`ProgressiveCleanup`)

Progressive cleanup cleans finished sentences while the speaker is still talking, so release waits only for the tail. Setting "Clean long takes while you speak" (`Settings.progressiveCleanupEnabled`, on by default; `PipelineConfig.progressiveCleanup`). With it off, and for Command Mode, retries and Undo, the pipeline runs exactly the one-cleanup path of 5.1.

While recording:

1. `TranscriptionSession` publishes the committed transcript through `onCommit` (5.5). `TranscriptJoiner.join` only appends, so the committed text is always a prefix of the final transcript. Nothing is published once `finish` starts.
2. One `ProgressiveCleanup` actor per take, created at key-down for dictation when the setting, cleanup and the `cleanup_previous.md` prompt are all on; its style is set when the key-down context arrives. A Raw style take starts no part (Raw never reaches the LLM). On each commit, when no part is running, the part's input is the rules text (5.6, press enter off) of the whole committed text minus the rules text of the earlier parts (when that is not a prefix of it at a word boundary, no part starts). It needs at least 72 words and must pass the token cap (below).
3. The call uses exactly the dictation prompt of 6.2; a later part also gets the end of the previous kept answer as `<previous>` context. The answer passes `FaithfulnessGuard` (5.9) and an echo check: an answer that opens with the context's first 8 words, or holds the whole context, is rejected (`guardAnswer`).
4. The cut. Whisper often returns a fast speaker's run-on speech with almost no punctuation, so the cut is taken from the answer, where the model has placed sentence ends with the following words in view. Sentence ends of the answer (`ProgressiveCleanup.sentenceBreaks`): `.`, `?` or `!` followed by whitespace and a capital or digit, not after an ellipsis, an initial such as `J.`, a list number, a dotted abbreviation such as `U.S.` or `e.g.`, or a short one such as `Dr.` or `etc.`; and every line break. The last sentence is always dropped: it may end only where the chunk ended. Candidates are tried from the latest sentence end back; one is accepted when:
   - the words line up (`ProgressiveCleanup.cuts`): a longest-common-subsequence alignment of the answer's words to the input's words (lowercase letters and digits) matches the last kept answer word and one of the first three dropped answer words to input words at most 4 apart and in order (a last kept word the answer rewrote, such as a dictionary fix or "ten percent" as "10%", gives no cut, since its spoken form would also start the next call). The input is cut right after the matched last kept word, so the words in between (fillers the answer dropped) start the next call;
   - the kept input has at least 60 words;
   - the 12 input words after the cut hold no correction that may reach back: `no wait`, `wait no`, `actually no`, `no actually`, `scratch that`, `strike that`, `forget that`, `ignore that`, `never mind`, `I mean`, `I meant`, `sorry`, `make that`, `rather`, `no no`, `let me rephrase`, `correction`, `not that`, or a leading `wait`, `actually`, `no,`, `nope`, `oops`, `oh no`; and the last 6 kept input words hold none either;
   - the kept answer passes `FaithfulnessGuard` against the kept input.
   The part keeps that answer, the rules text of the take up to the cut, and the whitespace the answer had at the cut (a space, or the line break of a list or paragraph). No acceptable cut (`noCut`) counts as a failed part.
5. One part runs at a time. Before each part, `QuotaTracker.chatGate` is asked for the part plus room for the tail call (its overhead and 400 completion tokens): `allow` starts it, `skip(tokensPerMinute)` waits until the committed text grows, with no retry before that, and lean mode or a cooldown stops progressive cleanup for the take. A failed part (request error, `noCut`) or a rejected one (guard, truncated) stops further parts.

Token cap. By the estimate of 6.2 (`estimateTokens`, with an answer as long as its transcript), one full cleanup costs its prompt overhead plus 2 x the transcript. Every extra call pays the prompt overhead again (about 950 estimated tokens, about 780 measured), and the dropped words of a part are cleaned twice. A part starts only when the planned earlier parts, this part, the tail call's overhead and context, and twice the last 25 words of the input (cleaned again) stay at or under 1.8x one full cleanup of the committed text (`Tuning.maxTokenRatio`). Later words add more headroom than cost, so the cap still holds at release. In practice, with the prompts of section 6 and a typical glossary, the first part starts once about 170 words are committed (about a minute and a half of speech at 114 words a minute) and a second part needs about 630; shorter takes keep one cleanup and spend nothing extra. At 1.6x these were about 330 and 900 words. Planned tokens are estimates, so the actual total can land slightly above the cap.

At release (`DictationPipeline.finish(..., progressive:)`):

1. `freeze()` at key-up: no new part starts.
2. After the rules pass and the skip rule (a skipped take cancels progressive cleanup), `settle()` waits up to 0.5 s for a part still running.
3. One full cleanup (the 5.1 path) runs instead, with the reason in `DictationResult.progressive.fallback`, when a part failed (`prefixFailed`), was rejected (`prefixGuarded`) or had no cut (`noCut`); a part was still running after 0.5 s (`prefixRunning`, the part is cancelled); the release rules text does not start with the parts' rules text at a word boundary (`mismatch`); a locked take's style changed (`styleChanged`); or the tail, the release rules text after the parts, holds a correction of the list above in its first 20 words (`correction`). The cost is then the parts already spent plus one full cleanup. When the reason is `correction` and the quota gate refuses that full cleanup, the parts and the tail are used as in step 4 instead of the rules text of the whole take (the parts may have used up the minute's tokens, and their gate kept room for the tail call). `progressive.fallback` is then nil.
4. Otherwise only the tail is cleaned. A tail that is short and clean by the skip rule (5.7, lean mode included) keeps its rules text with no call. Else the quota gate, then one call: the dictation prompt plus `cleanup_previous.md` as system, the tail's own glossary, the last sentences of the last part's answer (at most 30 words, placeholders left out) as `<previous>`, and the tail as `<transcript>`, with the tail's own deadline (5.3). The answer passes the faithfulness guard and the echo check. A tail that cannot be cleaned (gate skip, 429, timeout, error, guard) keeps its rules text and sets `fallbackReason` and the notice as a whole take would, while the parts stay cleaned.
5. The pieces are joined in order: with the line break the answer had at the cut, else the one the speaker asked for there ("new line", two for "new paragraph"), else one space; a tail that kept its rules text gets a capital after a sentence end. `finalPass`, snippet restore and `PostFormat` then run once on the joined text. `llmOutput` joins the answers, `usage` sums every call, `timings.cleanupMs` is the release wait plus the tail call, and `timings.prefixCleanups` counts the parts. The log line of the take names the parts used or the fallback.

Use `yapnip-cli transcribe <path> --realtime --progressive both` to compare both cleanup paths on one transcript. Record the prefix and tail word counts, fallback reasons, release times and token totals. Check the seam for repeated words, dropped conjunctions and split corrections. Each extra call also consumes a request from the daily allowance (9.7).

### 5.12 Input device selection (`InputDeviceChooser`, `InputDevices`)

- **Settings.** `inputDeviceUID` (nil follows the system default), `inputDeviceName` (shown while unplugged), `preferBuiltInMic` (default on). Settings > General > Recording has a Microphone pop-up: "System default (<default>)" first, then every input with a transport icon. A picked mic that is not connected stays listed as "<name> (not connected)". The line under the title is one of "System input, unless you pick one", "Bluetooth default skipped", "Kept when the default changes" and "Not connected. Using <name>". "Prefer the built-in mic with headsets" shows only with the system default and a built-in input.
- **Choice** (`InputDeviceChooser.choose`, pure): a connected pick wins; a missing pick falls through and is reported as `selectedMissing`; with a Bluetooth default, the built-in mic is used when the preference is on, a built-in mic exists and the lid is open; otherwise the system default. Virtual and aggregate devices are used only when picked; inputs with no channels and hidden devices are never listed. `InputDeviceStatus` gives the device actually in use. The lid state is read when the take's device is chosen, not taken from the last device scan, since closing or opening the lid fires no device change.
- **Capture.** A chosen device is set with `inputNode.auAudioUnit.setDeviceID` before any format is read, falling back to the default with `.deviceSwitched`. The Bluetooth rules of 5.10 and of the key-down mic start follow the device takes record from (`effectiveInputIsBluetooth`; Bluetooth until the first scan), so with AirPods as the default and the built-in mic preferred, the mic starts at key-down again.
- **Hot-plug.** An idle change rebuilds a prepared graph built for another device. A take keeps its device, selected by ID, while that device is connected; otherwise it moves to the new choice with one notice. A device that comes back is used from the next take. Listing devices needs no microphone permission. Yapnip never changes the system default input.

---

## 6. Cleanup prompts and Command Mode

### 6.1 Files

`Sources/UtterCore/Resources/Prompts/` (SwiftPM resource, copied directory):

| File | Use |
|---|---|
| `cleanup_base.md` | Dictation system prompt core: rules and a few short examples |
| `styles/default.md`, `code.md`, `chat_ai.md`, `slack.md`, `email.md` | One style fragment per `AppStyle` (`AppStyle.promptFile`) |
| `command_mode.md` | Command Mode with a selection |
| `command_write.md` | Command Mode with no selection |
| `cleanup_previous.md` | Added to the dictation system prompt when a progressive part or tail has `<previous>` context (5.11). Optional: without it progressive cleanup stays off |
| `polish.md` | Scratchpad Polish (9.13), loaded by `ScratchpadPolish.loadPrompt`, not by `PromptLibrary`. Without it Polish reports the prompt missing |
| `README.md` | Documentation only, never sent |

`PromptLibrary.load(from: .module)` reads them once at launch (and in yapnip-cli and tests), trimming surrounding whitespace. A missing file is a launch error shown in the menu ("Prompts missing, reinstall"), and cleanup is then skipped (rules text only).

### 6.2 Dictation assembly (`PromptBuilder.cleanup`)

- **System** = `cleanup_base.md` + `"\n\n"` + the style fragment, plus one line asking to keep each `⟦Sn⟧` placeholder exactly once when the text holds snippet placeholders. Raw never reaches the builder.
- **User** = optional `"<dictionary>" + glossary.joined(", ") + "</dictionary>\n"` (left out when the glossary is empty), then `"<transcript>" + rulesText + "</transcript>"`. Literal prompt tags (`<transcript>`, `<dictionary>`, `<selected_text>`, `<instruction>`, `<previous>`, opening or closing) inside the rules text are removed first.
- **Progressive context** (5.11): a progressive part or tail with `previous` text gets `"<previous>" + previous + "</previous>\n"` between the dictionary line and the transcript, and `cleanup_previous.md` after the style fragment in the system message. `overheadTokens` then counts both. Without `previous` the prompt is byte for byte the one above.
- **Glossary** = `lexicon.glossary(for: rulesText)`: starred terms (up to 10), then terms present in or nearly present in the transcript; at most 40 terms and 80 estimated tokens. The same dictionary therefore reaches Whisper (its top terms, at most 260 characters), the rules pass (replacements) and the LLM (glossary, drawn from every term).
- **User text.** The user message carries the rules-pass text, not the raw transcript, because snippet placeholders and dictionary replacements must reach the LLM and the guards compare against that text.
- **Budget.** The target for `usage.prompt_tokens` minus the transcript is 880 tokens or fewer. `PromptBuilderTests` caps `overheadTokens` (system message plus dictionary line) at 1,100 estimated tokens for every style with a full 80-token glossary. `yapnip-cli prompt-size` estimates overhead offline, and the CLI reports token usage on live calls.
- `maxCompletionTokens = min(4096, max(400, 2 x estimateTokens(rulesText)))`.

### 6.3 Command Mode with a selection (`PromptBuilder.command`)

- **System** = `command_mode.md` alone (it must follow the instruction, which the cleanup prompt forbids, so it never gets the base prompt).
- **User**: optional dictionary line, then `"<selected_text>\n" + selection + "\n</selected_text>\n<instruction>" + instruction + "</instruction>"`, with those tags stripped from both inputs.
- The instruction is the rules-pass text of the spoken take (fillers removed, no snippets, no press enter).
- Selection: AX `kAXSelectedTextAttribute` at key-down, else the Cmd+C fallback after key-up. Over 6,000 characters: "Selection too long", no call.
- Into a terminal (`.terminal` trait), one more system line asks for plain text on a single line.
- `maxCompletionTokens = min(2000, 2 x estimateTokens(selection) + 200)`; deadline 6 s.
- Guard: non-empty after `unwrap`, no answer opening. No length or protected-token checks (rewriting changes them).
- Result pasted with `replaceSelection: true` (no smart spacing), so Cmd+Z in the app restores the original. History stores `selectionOriginal` and the result. In terminals the result is inserted at the prompt; Settings says so.
- 429, timeout or failure: nothing is inserted, the selection stays, notice "Command failed, selection unchanged".

### 6.4 Command Mode with no selection

- **System** = `command_write.md` (under 120 tokens):

```
You write short text by voice. The user message has a spoken <instruction> and maybe a <dictionary>. Write exactly what the instruction asks for and output only that text: no preamble, quotes, labels or code fences unless the instruction asks for them. The instruction is speech: ignore its fillers and false starts. Use only facts given in the instruction and never invent names, numbers or links. Keep it as short as the request allows. Spell dictionary terms exactly. Never use em dashes or en dashes.
```

- **User**: optional dictionary line, then `"<instruction>" + instruction + "</instruction>"`. Inserted at the caret with normal smart spacing.
- `maxCompletionTokens = min(2000, max(400, 2 x estimateTokens(instruction) + 200))`; the terminal line of 6.3 applies here too.

---

## 7. Insertion and context

### 7.1 Context capture at key-down (`AXContextProvider.capture`)

1. `NSWorkspace.shared.frontmostApplication`: bundle ID, name, PID. Traits from `StyleResolver.traits(bundleID:)`, plus `.electron` when the bundle contains `Contents/Frameworks/Electron Framework.framework`. Denylisted bundle ID: return immediately with `blockedReason = .appDenylisted` and no AX reads.
2. Electron and Chromium apps (traits `.electron`): `AXManualAccessibility = true` is set on the app element once per PID, never at key-down. The coordinator asks for it after the minimum hold, and only when the focus read came back empty or not a text field. Code editors (Cursor, VS Code, Antigravity) are never asked: VS Code and its forks switch to screen-reader-optimized mode.
3. System-wide `kAXFocusedUIElementAttribute` (messaging timeout 0.25 s): role, subrole. Subrole `AXSecureTextField`: `blockedReason = .passwordField`.
4. Caret text: `kAXSelectedTextRangeAttribute`, then `kAXStringForRangeParameterizedAttribute` for up to 200 characters before and 50 after; fallback `kAXValueAttribute` sliced by the range. If `AXPlaceholderValue` equals the value, the field counts as empty.
5. Editable (`FieldClassifier`): true for roles `AXTextField`, `AXTextArea`, `AXComboBox`, `AXSearchField`, a settable `kAXValueAttribute` or an `AXEditableAncestor`; false only for clearly non-text roles (buttons, images, static text, lists, tables, outlines, menus, the Finder) in apps that are neither `.electron` nor `.browser`; nil otherwise, including groups, scroll areas, web areas and every non-text role in Electron and browser apps.
6. Command Mode: `kAXSelectedTextAttribute` (and its length for the pill).
7. Browsers (traits `.browser`): `AXURL` of the focused web area (walk up from the focused element to `AXWebArea`) for the domain; fallback window title keywords. Window title from `kAXFocusedWindowAttribute`.
8. Secure Event Input: `SecureInput.holderName()` when `IsSecureEventInputEnabled()`.
9. Style: `StyleResolver.resolve(bundleID:domain:windowTitle:overrides:)`.

Budget: the style is known from the bundle ID immediately (under 1 ms) and refined by the domain within about 30 ms. Nothing in capture runs on the release path except for locked takes (section 4.3).

### 7.2 Paste algorithm (`PasteInserter.insert`)

1. If `AXIsProcessTrusted()` is false: copy, return `copiedNoPermission`.
2. If `IsSecureEventInputEnabled()`: copy, return `copiedSecureInput` (notice names the holder).
3. If the key-down context reports `isEditable == false` and the target is not a terminal or code editor: copy, return `copiedNoField`. Never gate on a missing focused element: Electron and web apps often report none.
4. If `settings.insertionOverrides[bundleID] == .accessibility`: set `kAXSelectedTextAttribute` on the focused element, verify that `kAXNumberOfCharactersAttribute` or the value changed, return `insertedAX`; on failure continue with paste.
5. Text: `SmartSpacing.fit` for dictation (not for `replaceSelection`), using the context's caret text, `protectedTerms` (dictionary terms) and `assumePrecedingWord` (7.3).
6. `snapshot = PasteboardSnapshot.capture()` (every item, every type, as `Data`).
7. `clearContents()`, then write one item whose `.string` is provided lazily (`NSPasteboardItem.setDataProvider`), plus empty-data markers `org.nspasteboard.TransientType`, `org.nspasteboard.ConcealedType`, `org.nspasteboard.AutoGeneratedType`, plus the app-specific `<bundle-id>.session` marker holding a fresh UUID. The snapshot becomes the pending restore at this point. The provider call is the evidence that an app read the text. Every pasteboard write (live and stored insertions, plain copies, the Command Mode Cmd+C read) holds one FIFO lock, `PasteboardGate`, from the snapshot to the scheduled restore.
8. `waitForModifiersToClear` (poll `NSEvent.modifierFlags` for command, shift, option, control, function every 10 ms, up to 600 ms), then sleep 20 ms.
9. Post Command down, V down, V up, Command up from a `CGEventSource(stateID: .privateState)`, 5 ms apart, at `.cghidEventTap`, flags `.maskCommand` plus `NX_DEVICELCMDKEYMASK` (0x08) on the first three and none on the last, each tagged with `eventSourceUserData = AppIdentity.syntheticEventTag`. The V key code comes from `KeyboardLayout` (the code whose `UCKeyTranslate` output is "v" in the current layout, falling back to `kVK_ANSI_V` = 9, cached per input source and refreshed on `kTISNotifySelectedKeyboardInputSourceChanged`).
10. Press enter (`request.pressEnter`, only after a paste or AX insert): at least 150 ms (250 ms for `.electron`) after V and 100 ms after the target read the text, post Return (key code 36) down and up with no flags, tagged. When nothing read the text within 3 s, Return is skipped.
11. Restore 150 ms after the target read the text, but never sooner than 400 ms after V (800 ms for `.electron` and `.terminal`, since a clipboard manager may read first), and after 3 s when nothing reads it: only if the session marker (or exactly our text) is still on the pasteboard; restore every saved item (an empty snapshot restores an empty clipboard). If the user copied something meanwhile, keep theirs. A plain copy waits up to 1.5 s for a pending restore.
12. Record the insertion for 7.3 (window identity and `activityCount()`), return `pasted`.

`copy(_:)` writes plain `.string` with no transient markers and no restore (copy last, no-field and recovered takes).

### 7.3 Smart spacing and case (`SmartSpacing.fit`)

- Leading space when the character before the caret is a letter, digit or closing punctuation (`.`, `,`, `;`, `:`, `!`, `?`, `)`, `]`, `}`, `"`, `'`) and the text does not start with whitespace or closing punctuation.
- Lowercase the first word when the text before the caret does not end a sentence (last non-space character not in `.!?` and not a newline, and not empty), unless that word is `I` or an `I'` contraction, all caps, mixed-case (identifier), or in `protectedTerms`.
- Trailing space when the character after the caret is a letter or digit.
- Drop the final period when the text after the caret starts with a lowercase letter (the sentence continues).
- No AX context at all (`before == nil`): add a leading space only when `assumePrecedingWord` is true, meaning the previous Yapnip insertion went to the same window (same PID and window title) and `activityCount()` has not changed since. Only counts are kept, never key content.

### 7.4 Command Mode selection fallback (`readSelectionWithCopy`)

Snapshot the pasteboard, post tagged Cmd+C (layout-correct C), poll `changeCount` every 10 ms for up to 250 ms, read `.string`, restore the snapshot. Runs after key-up (modifiers clear), in parallel with Whisper.

### 7.5 Paste last and copy last

- **Paste last** (Ctrl+Option+V): the newest history row with status `inserted`, `copied`, `cancelled` or `failed`. With final text: insert through 7.2 with a fresh context capture. Cancelled or failed without final text: show `transcribing`, re-run from raw text or audio (no second Whisper call when raw text exists), then insert.
- **Copy last** (Ctrl+Option+C): `inserter.copy(finalText)` and notice "Copied".
- **Undo** on a "Cancelled" notice: the same as paste last, for that take ID.
- Menu bar and pill menu offer both. The chords are rebindable. They, the undo cleanup chord (7.7) and the meeting chord (Control-Option-M, 14.1) are the only key events the event tap swallows outside a dictation; the new note chord is a registered hot key instead (10.6).

### 7.6 Style resolution and app catalog (`StyleResolver`, `AppCatalog`)

Order: a domain override (subdomains match), a bundle ID override, the default domain map, the default bundle map, window title keywords for browsers ("Gmail" or "Outlook" to email, "Slack" to chat, "Claude", "ChatGPT" or "Gemini" to aiChat), then `general`.

| Style | Bundle IDs | Domains |
|---|---|---|
| `code` | `com.todesktop.230313mzl4w4u92` (Cursor), `dev.zed.Zed`, `dev.warp.Warp-Stable`, `com.apple.Terminal`, `com.googlecode.iterm2`, `com.mitchellh.ghostty`, `net.kovidgoyal.kitty`, `com.github.wez.wezterm`, `io.alacritty`, `com.microsoft.VSCode`, `com.apple.dt.Xcode` | `github.com` |
| `aiChat` | `com.anthropic.claudefordesktop`, `com.openai.chat` | `claude.ai`, `chatgpt.com`, `gemini.google.com`, `perplexity.ai` |
| `general` | `com.conductor.app` and every unknown app | everything else |
| `chat` | `com.tinyspeck.slackmacgap`, `com.hnc.Discord`, `net.whatsapp.WhatsApp`, `ru.keepcoder.Telegram`, `com.apple.MobileSMS`, `com.facebook.archon`, `com.microsoft.teams2` | `app.slack.com`, `discord.com`, `web.whatsapp.com`, `web.telegram.org`, `teams.microsoft.com` |
| `email` | `com.apple.mail`, `com.microsoft.Outlook` | `mail.google.com`, `outlook.office.com`, `outlook.live.com` |

Traits:

| Trait | Bundle IDs |
|---|---|
| `.terminal` | Terminal, Warp, iTerm2, Ghostty, kitty, WezTerm, Alacritty |
| `.codeEditor` | Cursor, Zed, VS Code, Xcode |
| `.browser` | `com.google.Chrome`, `com.apple.Safari`, `company.thebrowser.Browser` (Arc), `company.thebrowser.dia`, `com.brave.Browser`, `com.microsoft.edgemac`, `org.mozilla.firefox` |
| `.electron` | Conductor, Cursor, VS Code, Slack, Discord, Claude, WhatsApp, Teams, and the Chromium browsers (Chrome, Arc, Dia, Brave, Edge) |

`PostFormat` uses the traits: `.terminal` output is one line (newlines become spaces, no Markdown list markers) unless `new line` or `new paragraph` was spoken; style `chat` drops the final period of a single-sentence message (not after `...`, `?` or `!`).

### 7.7 Undo cleanup (`UndoCleanupPlanner`, `UndoCleanup`)

- **What.** `DictationResult.lightText` is the text a cleanup fallback would insert (5.6), set only when LLM output was used, progressive takes included; never for skipped, fallback or Command Mode takes.
- **Triggers.** Ctrl+Option+Z (`undoCleanupChord`, `undoCleanupEnabled`), "Use raw text for last take" in the menu bar and pill menus, and the Undo cleanup chip of the hovered resting bar for 30 s after a cleaned insertion.
- **Available** while the last insertion (by serial number) is that take, pasted or inserted through AX, different from the light text apart from whitespace, and under 10 minutes old (`AppModel.undoCleanupTakeID`).
- **Plan** (`UndoCleanupPlanner`, pure): unavailable when already undone, with nothing to undo, too old or identical apart from whitespace. Return was pressed: copy, with "Already sent". Secure input, or another app or window: copy. AX can read the field: replace only Yapnip's exact text (the selection, or the UTF-16 range ending at the caret); anything else copies, and Cmd+Z is never tried. AX cannot read the field: one Cmd+Z only after a paste the target read, with no key or click since other than the one that asked for the undo (the chord's key-down, the chip's click, or the click that opened the menu), outside terminals, within 2 minutes.
- **Run** (`UndoCleanup`). The light text is fitted with the insertion's caret context. Selection, verification and paste hold `PasteboardGate`. Under the gate it checks again that the take is still the last insertion; when a newer take landed first, the undo reports "Nothing to undo". Tier 1 sets `kAXSelectedTextRangeAttribute` and reads `kAXSelectedTextAttribute` back. Tier 2 posts one tagged, layout-correct Cmd+Z, waits 150 ms (300 ms for Electron) and verifies the text is gone when AX can read the field. The clipboard is snapshotted and restored. One undo runs at a time.
- **After.** The row's `finalText` becomes the light text and `cleanupUndone` is set (in `record_json`); the row is measured again, and `lastResultText` becomes the light text. A copy changes no row. Notices: "Using raw text", "Raw text copied. Select the cleaned text and press Cmd+V", "Already sent. Raw text copied", "Nothing to undo", "Already using raw text".

---

## 8. Permissions, packaging and toolchain

### 8.1 Info.plist (`Packaging/Info.plist`, placeholders filled by build-app.sh)

| Key | Value |
|---|---|
| `CFBundleExecutable` | `__APP_NAME__` |
| `CFBundleIdentifier` | `__BUNDLE_ID__` |
| `CFBundleName`, `CFBundleDisplayName` | `__APP_NAME__` |
| `CFBundleIconFile` | `AppIcon` (`Packaging/AppIcon.icns`, copied by build-app.sh) |
| `CFBundlePackageType` | `APPL` |
| `CFBundleShortVersionString` | `__VERSION__` |
| `CFBundleVersion` | `__BUILD__` |
| `LSMinimumSystemVersion` | `26.0` |
| `LSUIElement` | `true` (menu bar only, no Dock icon) |
| `LSApplicationCategoryType` | `public.app-category.productivity` |
| `NSHighResolutionCapable` | `true` |
| `NSMicrophoneUsageDescription` | "Yapnip records your voice when you dictate or take meeting notes. Groq transcribes dictation. Meeting audio can be transcribed on this Mac or sent to Groq." |
| `NSAudioCaptureUsageDescription` | "Yapnip records the sound of your calls while you take notes, so it can write down what others say. Nothing is recorded until you start notes." (System Audio Recording, 8.2, 14.6) |
| `NSHumanReadableCopyright` | The copyright line, "MIT License." |

Yapnip runs outside the App Sandbox. Local and preview builds use no entitlements. The Developer ID distribution enables the hardened runtime and the audio input entitlement in `Packaging/Yapnip.entitlements`. The app itself does not use Automation.

### 8.2 Permissions

| Permission | Needed for | Check | Request |
|---|---|---|---|
| Accessibility | The active event tap, AX context, posting Cmd+V, Cmd+C and Return; call detection's reads of browser pages and Zoom's meeting window (14.2) | `AXIsProcessTrusted()` | `AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true])`, then deep link `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility` |
| Input Monitoring | Only if the tap still fails while trusted | `CGPreflightListenEventAccess()` | `CGRequestListenEventAccess()`, link `...?Privacy_ListenEvent` |
| Microphone | Recording: dictation, and the You track while notes are taken | `AVCaptureDevice.authorizationStatus(for: .audio)` | `AVCaptureDevice.requestAccess(for: .audio)`, link `...?Privacy_Microphone` |
| System Audio Recording | The Them track: the Core Audio process tap of the call's sound (14.6). Listed in System Settings under Privacy & Security > Screen & System Audio Recording > System Audio Recording Only | `AudioCapturePermission.status()`: TCC's private `TCCAccessPreflight` for `kTCCServiceAudioCapture` through `dlopen` (granted, denied, not asked, or unknown when the call is missing); never prompts | Only from Turn on, on the Notetaker setup card or in Settings > Notetaker: `TCCAccessRequest`, or without it a one-second probe tap whose first start makes macOS ask; link `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture` |

The coordinator re-checks Accessibility every 2 s while onboarding is open or the tap is not running, and starts the tap as soon as it is granted (no relaunch). Revoked permissions show in the menu status line.

System Audio Recording is never asked for at launch, in tests or in yapnip-cli. Without it a process tap delivers silence while every Core Audio call succeeds, so its status comes from TCC and the recorder's zero watchdog (14.6); notes then record the mic only ("You're recording your mic only"). It shows on the Notetaker setup card and in Settings > Notetaker, not in Settings > Permissions. Without Accessibility, browsers are never offered and Zoom's window rule never ends a call; call apps are still offered (14.2).

TCC associates permissions with the app's code signature. An ad-hoc signature can change with each build. A stable local signing identity keeps the same bundle identifier and certificate across rebuilds, helping preserve permissions and Keychain access. This local identity does not provide Developer ID signing or notarization.

### 8.3 `scripts/app-identity.env`

The app name is `Yapnip`. The bundle ID stays `io.github.itsbakr.utter` so the app keeps its preferences and Keychain service across the rename. The packaging scripts source `APP_NAME`, `BUNDLE_ID`, `VERSION`, `BUILD` and `SIGN_IDENTITY_NAME` here. A change to the identifier affects existing permission grants, login items and Keychain lookups.

### 8.4 `scripts/build-app.sh`

Run `scripts/build-app.sh [--debug] [--install] [--open] [--ad-hoc]`. Set `UTTER_SCRATCH` to override the SwiftPM build directory (default `.build`), `UTTER_OUTPUT_DIR` to choose the app destination (default `dist`) and `DEVELOPER_DIR` to select an Xcode toolchain.

1. `set -euo pipefail`; `cd` to the repo root; `source scripts/app-identity.env`; select the developer toolchain.
2. `CONFIG=release` (or `debug` with `--debug`, which enables the DEBUG-only `.env` key import and dictionary import).
3. `swift build -c "$CONFIG" --scratch-path "$SCRATCH" --product Yapnip`.
4. `BIN="$(swift build -c "$CONFIG" --scratch-path "$SCRATCH" --show-bin-path)"`. Never hardcode `.build/release`: this toolchain puts products in `<scratch>/out/Products/Release`.
5. Assemble `$APP_NAME.app` in the output directory. Copy the executable into `Contents/MacOS` and strip local symbols in release builds. Copy `Yapnip_UtterCore.bundle`, `Yapnip_UtterApp.bundle`, `AppIcon.icns`, `LICENSE` and `THIRD_PARTY_NOTICES.md` into `Contents/Resources`.
6. `sed` the placeholders of `Packaging/Info.plist` into `Contents/Info.plist`; `plutil -lint`.
7. With `--ad-hoc`, sign without a local identity. Otherwise look for `$SIGN_IDENTITY_NAME` using `security find-identity -p codesigning`, including self-signed identities. Sign with that identity when available or fall back to ad-hoc signing.
8. `codesign --verify --strict "$APP"`; print the size of the executable and the bundle.
9. `--install` and `--open` first quit any running copy (installed or `dist`), because two copies would both record and paste every take. If AppleScript cannot quit the app, the script stops and asks the developer to quit it manually.
10. `--install`: replace `~/Applications/$APP_NAME.app` with `ditto`. Grant permissions to this installed copy: a stable path keeps the TCC entries and the login item valid.
11. `--open`: `open` the installed copy with `--install`, else `dist/$APP_NAME.app`.

The script never runs `make-signing-identity.sh` and never uses sudo.

### 8.5 `scripts/make-signing-identity.sh` (run once)

Creates a self-signed code-signing identity named `$SIGN_IDENTITY_NAME` in the login keychain, without sudo. Steps:

1. Exit 0 if `security find-identity -p codesigning` already lists the name.
2. `TMP=$(mktemp -d)`, removed on exit.
3. Write `cert.cnf`: `[req] distinguished_name = dn, x509_extensions = ext, prompt = no`; `[dn] CN = $SIGN_IDENTITY_NAME`; `[ext] basicConstraints = critical,CA:false`, `keyUsage = critical,digitalSignature`, `extendedKeyUsage = critical,codeSigning`.
4. `/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf"`. Use `/usr/bin/openssl` explicitly: it is LibreSSL, whose PKCS#12 output `security import` accepts. Homebrew's OpenSSL 3 would need `-legacy`.
5. `PASS=$(/usr/bin/openssl rand -hex 16)`; `/usr/bin/openssl pkcs12 -export -inkey key.pem -in cert.pem -name "$SIGN_IDENTITY_NAME" -out id.p12 -passout "pass:$PASS"`.
6. `security import "$TMP/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign`.
7. Optional, interactive: offer `security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k <login password> login.keychain-db` (asks for the password with `read -s`) so codesign never shows a dialog; if skipped, the first signing shows one "Always Allow" dialog.
8. Test-sign a copy of `/usr/bin/true` in `$TMP` with the new identity, then print: "Done. Rebuild with scripts/build-app.sh --install, then grant Accessibility and Microphone to ~/Applications/Yapnip.app once."

Trust settings are not required: codesign signs with an untrusted self-signed certificate, and TCC compares the requirement, not trust. The script does not add trust settings (that needs an authorization dialog).

### 8.6 Toolchain

- Use Xcode 27 (Swift 6.4 and the macOS 27 SDK). The package targets macOS 26. Set `DEVELOPER_DIR` explicitly if you have several toolchains installed.
- Products land in `<scratch>/out/Products/Release` (or `Debug`). Scripts always ask `swift build --show-bin-path`.
- `.macOS(.v26)` needs tools version 6.2 or later.
- The resource bundle has a real bundle layout (`Yapnip_UtterCore.bundle/Contents/Resources/Prompts/...`). In the app, `Bundle.module` finds it in `Contents/Resources` with no custom lookup code.
- The linker already ad-hoc signs the binary; `codesign --force` replaces that signature.
- Swift 6 concurrency rules are in section 3.3.

### 8.7 Launch at login

`SMAppService.mainApp.register()` when the setting is on (default on after onboarding), `unregister()` when off. Status `.requiresApproval` shows a Settings button calling `SMAppService.openSystemSettingsLoginItems()`. Register the installed copy in Applications.

### 8.8 Preview disk image

On an Apple silicon Mac running macOS 26 or later, run `scripts/package-release.sh --preview` to create `dist/preview/Yapnip.dmg` and `Yapnip.dmg.sha256`. The script stages an ad-hoc signed app in a temporary folder, verifies it contains arm64 code and checks the executable for absolute home directory paths. It then creates and verifies a compressed disk image containing the app, an Applications shortcut and installation instructions.

Quit any running copy, drag Yapnip into Applications, eject the image and open the installed copy. The preview lacks Developer ID signing and notarization, so macOS may block it.

The separate `--notarize` mode requires `UTTER_DEVELOPER_ID` and `UTTER_NOTARY_PROFILE`. It signs the app with the hardened runtime and the disk image with Developer ID, submits the image to Apple, staples and validates the ticket, and writes the image and checksum under `dist/`.

---

## 9. Persistence

### 9.1 Layout (`AppPaths`)

The directory uses the stable bundle identifier, independent of the displayed app name. Before opening any stores, `LibraryMigration.prepare` checks for an existing destination. If it is absent, Yapnip checks a temporary copy of `~/Library/Application Support/Utter/history.sqlite` and its write-ahead log for the previous preview’s schema. Other apps may use that folder. A match offers **Copy Library**, **Start Fresh** or **Quit**. Copy Library stages the recognized databases, associated audio, notes, skills and other known files in a private sibling directory before renaming it into place. Start Fresh creates an empty library. Quit leaves the decision for next launch. The old folder is never modified and remains outside the new library’s retention policy.

```
~/Library/Application Support/io.github.itsbakr.utter/        mode 0700
  history.sqlite (+ -wal, -shm)             mode 0600
  dictionary.json                           mode 0600, hand-editable
  snippets.json                             mode 0600, hand-editable
  quota.json                                mode 0600
  learned.json                              mode 0600, Teach Yapnip decisions (9.8)
  Audio/<take id>.pcm | .flac | .m4a        mode 0600
  Scratchpad/<note id>.json                 mode 0600, folder 0700 (9.13)
  Scratchpad/Trash/<note id>.json           deleted notes inside the undo window
  Meetings/                                 mode 0700, the Notetaker (14.15)
    meetings.sqlite (+ -wal, -shm)          mode 0600
    <meeting id>/                           mode 0700, one folder per meeting
      me.pcm, them.pcm                      mode 0600, raw tracks until the transcript is complete (14.7)
      me.m4a, them.m4a                      mode 0600, the tracks after that, until audio retention deletes them
      diagnostics.json                      mode 0600, capture health, no audio or text
  Skills/<name>.md                          user skills for Ask (v1.1, 14.13)
```

### 9.2 Settings

`SettingsStore` holds one `Settings` value (`Shared/Settings.swift`) as JSON under UserDefaults key `settings.v1` in the standard suite, saved on every change. `Settings.decode` merges a stored blob over the defaults, so new fields keep their defaults (tested). When `limitsRevision` is missing, each quota field equal to its old free-plan default inherits the new default. Other saved values survive. A subsequent save writes the revision so deliberate changes back to the old numbers stick. The Notetaker's settings are `Settings.notetaker` (`NotetakerSettings`), which decodes field by field, so a missing or unreadable field keeps its default; each field is described where it acts in section 14 and shown in Settings > Notetaker (14.16). The key is never in settings. The Scratchpad's shortcut and "Add to resting bar" are a second blob, `scratchpad.v1`, and `scratchpad.marks.v1` holds per note when a polish was kept and the app name of the last insert, never text (10.6).

### 9.3 Keychain

Generic password item: `kSecClass = kSecClassGenericPassword`, `kSecAttrService = AppIdentity.bundleID`, `kSecAttrAccount = "groq-api-key"`, `kSecAttrAccessible = kSecAttrAccessibleAfterFirstUnlock`, value UTF-8. Save = delete then add. Do not set `kSecUseDataProtectionKeychain`: it needs an application identifier entitlement that an unprovisioned local build lacks (`errSecMissingEntitlement`, -34018). The coordinator reads the Keychain once, right after the status item is installed and off the main actor (the only moment the access prompt can appear); the closure given to `GroqClient` returns only that cached result, so key-down and requests never touch the Keychain. A denied or failed read stays `unavailable` until the key is saved again, and shows as "Keychain access denied: save the Groq key again in Settings" in the menu and as the missing-key notice. DEBUG builds only (`#if DEBUG`): "Import from .env" calls `EnvFile.groqKey(searchingUpFrom: URL(fileURLWithPath: #filePath))`, which finds the repo `.env` (`Groq_API_KEY`), and saves it to the Keychain without displaying it.

### 9.4 History (SQLite)

System `libsqlite3` through `import SQLite3`, one connection owned by the `HistoryStore` actor, `PRAGMA journal_mode=WAL`, `PRAGMA user_version=2`. Schema v1, to which `HistoryMigrations` adds the v2 columns of 9.9:

```sql
CREATE TABLE IF NOT EXISTS takes (
  id TEXT PRIMARY KEY,
  created_at REAL NOT NULL,
  status TEXT NOT NULL,
  mode TEXT NOT NULL,
  app_bundle_id TEXT,
  app_name TEXT,
  style TEXT NOT NULL,
  audio_file TEXT,
  audio_seconds REAL NOT NULL DEFAULT 0,
  voiced_seconds REAL NOT NULL DEFAULT 0,
  words INTEGER NOT NULL DEFAULT 0,
  final_text TEXT,
  raw_text TEXT,
  skip_reason TEXT,
  fallback_reason TEXT,
  total_ms REAL,
  whisper_ms REAL,
  cleanup_ms REAL,
  prompt_tokens INTEGER,
  completion_tokens INTEGER,
  dictionary_uses INTEGER NOT NULL DEFAULT 0,
  snippet_uses INTEGER NOT NULL DEFAULT 0,
  retry_after REAL,
  record_json BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS takes_created ON takes(created_at DESC);
CREATE INDEX IF NOT EXISTS takes_status ON takes(status, created_at DESC);
```

`record_json` is the full `HistoryRecord` (Codable); the columns are copies for search, filters and stats. `upsert` uses `INSERT ... ON CONFLICT(id) DO UPDATE`, keeping a row's first `local_day` and its measured word counts when a later write has no text (9.9). Search: `final_text LIKE ? ESCAPE '\' OR raw_text LIKE ? ESCAPE '\'` (10,000 rows under 100 ms). Stats use SQL aggregates and fetch only the timing columns for percentiles, never decoding JSON.

### 9.5 Audio files and retention

- Recording appends raw PCM to `Audio/<id>.pcm`. After the take: success converts to `<id>.m4a` (AAC 32 kbps mono, about 22 MB a day at 120 takes); failed or cancelled converts to `<id>.flac` for retry. With audio retention `none`, successful takes delete their audio.
- Purge (`HistoryStore.purge`, at launch, every hour and when a retention setting changes; text retention `none` also applies when a row is written): audio older than the audio retention is deleted and `audio_file` set to NULL; failed and cancelled audio is kept at least 24 hours. Past the text retention, rows that never finished (failed, cancelled, or still recording or processing) are deleted with their audio, and finished rows (inserted, copied, no speech) lose every text field and their audio but keep their time, app, timings and word counts, so Insights survive retention. Text retention `none` clears the text columns and text fields of a row once it reaches a final status (failed and cancelled rows after 24 hours); timings and counts stay for stats. Rows to clear are found by `has_text`, and their word counts are measured before the text goes (9.9). Past the text retention, a row that still matches after that pass (its `record_json` no longer decodes, for example a newer build's record) is deleted with its audio. The database runs with `secure_delete` on and truncates its WAL after each purge and delete, so removed text does not linger on disk. "Delete all" deletes every row and file.
- Crash recovery at launch: rows still `recording` or `processing` become `failed(interrupted)`; an orphan `.pcm` without a row gets a new failed row; both convert to FLAC and are retried like any failed take.

### 9.6 Dictionary and snippets files

```json
{"version": 1, "entries": [
  {"id": "00000000-0000-4000-8000-000000000001", "term": "Harborlight", "heardAs": ["harbor light"], "starred": true, "useCount": 12,
   "lastUsed": "2026-03-12T08:00:00Z", "source": "manual", "createdAt": "2026-03-12T07:00:00Z"}]}
```

```json
{"version": 1, "snippets": [
  {"id": "00000000-0000-4000-8000-000000000002", "trigger": "gallery link", "expansion": "https://example.org/gallery", "useCount": 0}]}
```

ISO 8601 dates, pretty-printed, sorted keys, atomic writes. On first launch with no `dictionary.json`, seed it from `Resources/Seeds/dictionary_seed.txt` (source `seed`). `startWatching` uses a `DispatchSource` file-system object source on each file (write, rename, delete; re-arm after atomic replaces) and publishes a new `Lexicon`, so an edit in History or a text editor applies to the next take without a restart. `recordUse` updates counts in memory and writes at most once every 30 s. `teach(term:heardAs:source:)` adds a term or a heard-as variant to an existing term (Correct a word in History, Add selection to dictionary), and the change applies to the next take. While a file does not parse, `teach`, `merge(imported:)` and `add(snippets:)` throw (`dictionaryUnreadable`, `snippetsUnreadable`) and write nothing, so Correct a word, Add selection to dictionary, Teach Yapnip and imports never replace a hand edit; only an explicit `save` writes the whole file.

Importing: Dictionary has "Import dictionary from file" (one term per line, `term,heard as` CSV with variants split by `;`, or a dictionary JSON export) through the review sheet. An import into a dictionary that still holds only the untouched seed replaces it (`LexiconStore.importReplacingSeed`), keeping the imported order, which ranks most-misspelled terms first for the Whisper prompt. For an optional debug import, set `UTTER_DEV_DICTIONARY_DIR` to a folder containing `default_dictionary.txt` and optionally `heard_as.csv`. Keep private dictionaries outside the repository. Heard-as variants are whole-phrase replacements: accent pairs are stored as phrases (`board request` for `pull request`, `broad branch` for `prod branch`), and `broad`, `board` and `Bing` are never replaced on their own. An all-lowercase term keeps the capital of a sentence start ("Board request is up" becomes "Pull request is up").

Wispr Flow import: copy `~/Library/Application Support/Wispr Flow/flow.sqlite` and its `-wal` and `-shm` files into a temp directory, open the copy read-only, read the `Dictionary` table (`phrase`, `replacement`, `frequencyUsed`; skip team rows), map `replacement` (or `phrase`) to the term and `phrase` to a heard-as variant when they differ, and return the entries for the review sheet. Its snippet rows (`isSnippet`) are offered only while snippets.json parses, and only those whose trigger is new as spoken (`SnippetImport.triggerKey`) and whose expansion is at most 4,000 characters; the user's snippet wins a shared trigger. The original database is never opened. Snippets have their own import, which reads the database in place (9.12).

### 9.7 Quota ledger (`quota.json`)

Yapnip tracks requests, billed audio and chat tokens per model. Its local free-plan defaults are 10 requests per minute and 100 per day per model. Each Whisper model also has 1,800 audio seconds per hour and 7,200 per day. Each chat model has 8,000 tokens per minute and 200,000 per day. See [Groq's rate limits](https://console.groq.com/docs/rate-limits) for provider quotas.

- **Storage.** `QuotaTracker` persists local daily counters, each model's latest `RateLimitSnapshot` and cooldowns of an hour or more. The optional `whisperHour` records time and billed seconds for each Whisper upload in the rolling hour, so that window spans UTC midnight and relaunches (14.10). Each upload counts for at least 10 s.
- **Requests.** `RequestBudget` takes the smaller of remaining local requests and Groq's organization-wide estimate, accounting for requests in flight. The local ledger resets at midnight UTC. A valid server snapshot can still constrain a new day. With capacity, remaining count and time to full refill, Yapnip estimates an interval per restored request and the next available slot. Incomplete headers without a reset have a short lifetime.
- **Cleanup.** Lean mode starts at 80% of daily Qwen tokens or with fewer than 10 Qwen requests left by default (5.7). Meeting chat uses its own per-model limits (14.14).

### 9.8 Teach Yapnip decisions (`learned.json`)

```json
{"version": 1,
 "accepted": [{"key": "zen tricks → zentrix", "heardAs": "zen tricks", "term": "Zentrix", "at": "2026-11-30T18:00:00Z"}],
 "dismissed": []}
```

`LearnedStore` (state in a `Mutex`, like `LexiconStore`) loads the file once; `accept`, `dismiss`, `resetDismissed` ("Show dismissed suggestions again") and `deleteAll` write it at once (pretty-printed, sorted keys, atomic, 0600; a failed write leaves memory unchanged). A missing or unreadable file means nothing was decided. Accepting a dismissed key moves it, and the reverse. Suggestions themselves are never stored: they are mined from history each time (9.11), so deleting history removes them. "Delete all history" also calls `deleteAll`, because the keys are dictated words.

### 9.9 History schema v2, write-time counts and backfill

Columns added by name (all nullable), the index `takes_day ON takes(local_day, status)` and `user_version=2`:

| Column | Filled from | Read by |
|---|---|---|
| `local_day` | `createdAt` in the store's calendar, `yyyy-MM-dd`, on the first write only | Today, days, streaks, the heatmap |
| `domain` | `HistoryRecord.domain` | Browser hosts in Insights |
| `raw_words`, `removed_words`, `changed_words`, `added_words`, `filler_words` | `TakeCounts.measure`: the Whisper text against the final text | Words corrected, fillers, spoken words |
| `finalize_ms`, `encode_ms`, `rules_ms`, `guard_ms`, `insert_ms` | `StageTimings` | Stage medians |
| `has_text` | 1 while any text field of the record is set | Retention finds the rows to clear without decoding JSON |
| `metrics_version` | `HistoryMigrations.metricsVersion` (1) | Rows still to backfill |

- **Migration.** `HistoryStore.init(url:calendar:)` creates the v1 table when it is missing, reads `PRAGMA table_info(takes)` and adds only the missing columns in one transaction, then the index and `user_version`. It runs on every open and changes nothing when nothing is missing. An older build that opens the file resets `user_version` and writes rows with the v1 columns only. When the next open finds every column present but `user_version` below 2, it sets `metrics_version` and `has_text` to NULL on every row, so retention treats each row as possibly holding text and the next backfill measures every row again (stored counts stay where the text is gone). No backup copy is made: a copy would outlive retention and Delete all.
- **Write time.** `upsert(_:textRetention:)` measures `TakeCounts` from the full record, then applies text retention and writes; the coordinator writes every take through it, so "Don't keep text" keeps the counts. `upsert(_:)` measures whatever text the record holds. On conflict, `local_day` keeps its first value (a take stays on the day it was made after a time zone change) and the count columns keep their values when the new write has no text; every other column takes the new value. Retries and re-cleans that change the text measure again.
- **Counts.** Dictation takes with both texts; a whole-take snippet counts its words with no corrections, and a mid-sentence snippet's expansion is no correction either: the rules pass records the words each expansion differs from its trigger by (`snippetWords`, kept on the record), and they come out of the take's added, then changed, then removed words; Command Mode and rows without text get none. Words compare lowercased with punctuation removed, so case and punctuation never count (`WordDiff`, Myers' algorithm after the common prefix and suffix). Per diff hunk of `r` Whisper words and `f` final words, `min(r, f)` are changed and the rest removed or added; removed + changed + added is "words corrected". Fillers are removed or replaced Whisper words among um, umm, uh, uhm, er, erm, hmm, mm, ah, like, basically, actually, literally and the pairs you know, I mean, kind of, sort of, unless the final side of the hunk keeps the same word. Past 1,500 edits or 5,000 words a side, the middle of the diff is one block and the counts are estimates. 1,200 words diff in a few milliseconds.
- **Backfill.** `backfillMetrics(limit:)` fills the columns of up to `limit` rows whose `metrics_version` is missing or older, from `record_json`, in one transaction, with counts only where the text is still there (Insights then say "measured on N of M takes"). A row whose JSON does not decode gets its day from `created_at` and is not retried. `insights`, `home`, `today` and `dayTotals` run `backfillPending()` first, so an old database is measured the first time it is read: about a second for 10,000 rows in a debug build.

### 9.10 Insights, the local day and the UTC quota ledger

Every figure comes from SQL over the columns of 9.4 and 9.9, never from `record_json`. Delivered means inserted or copied.

| Figure | Definition |
|---|---|
| Takes | Delivered takes, dictation and Command Mode; no-speech and failed or cancelled takes are counted apart |
| Words | Final words of delivered dictation takes; Command Mode output is not dictated |
| Spoken words | `raw_words` where measured, else the final words |
| Pace | 60 x spoken words / voiced seconds over delivered dictation takes with voiced audio: for the range, per active day, and rolling over the newest 20 takes whatever the range; a single take shows a pace from 10 s of audio. Shown against the typing speed as a ratio |
| Words corrected | Removed, changed and added words with fillers apart (9.9), over measured takes, split into takes whose cleanup answer was used and takes that kept the rules text; the removed share is removed over spoken words |
| Dictionary fixes, snippet uses | `SUM(dictionary_uses)`, `SUM(snippet_uses)` |
| Time saved | Typing minutes (words over `typingWPMForStats`, 40 by default) against talking minutes (audio); saved is the difference when positive |
| Where words go | `AppCategory.resolve(bundleID:domain:)` at query time, so a table fix applies to old takes. Coding: Conductor, Cursor, VS Code, Zed, Xcode, Antigravity, Terminal, iTerm, Warp, Ghostty, kitty, WezTerm, Alacritty, github.com, gitlab.com. AI chat: Claude, ChatGPT, claude.ai, chatgpt.com, gemini.google.com, aistudio.google.com, perplexity.ai. Messages: Slack, Discord, Messages, WhatsApp, Telegram, Messenger, Teams and their web apps. Email: Mail, Outlook, Gmail and Outlook on the web. Docs and tasks: Notion, Linear, Notes, TextEdit, Pages, Word, Obsidian, docs.google.com, notion.so, linear.app. Web: a browser on any other host or none. Other: everything else. A browser's known host wins and subdomains match. Apps are one row per bundle ID and one per browser host, with the latest app name and the most used style; shares are of words (of takes when there are no words) |
| Streak | An active day has a delivered take. Current: consecutive active days ending today, or ending yesterday while today has none yet; best: the longest run, all time. Also active days, the best day (most words, the earliest on a tie), the daily average over active days, the last 7 days and day one |
| Heatmap | Whole weeks ending with this one (weeks start on the calendar's first weekday): the weeks since day one, at most 13. Level 0 without a take, else 1 to 4 by mid-rank among the window's active days (a single active day is level 3); flags for today, days to come, days before day one and the window's best day |
| Latency | Key up to text over delivered takes with `total_ms`: p50 and p90 (nearest rank), per audio length (under 15 s, 15 to 40 s, 40 to 90 s, 90 s and over), stage medians (finalize, encode, Whisper, rules, cleanup, guard, insert, and other: total minus Whisper and cleanup) and the daily median. "Long takes wait on cleanup" when the longest bucket's cleanup median is over half its total |
| Ranges | 7 days, 30 days or all time, ending today, in local days |

- **The local day.** `LocalDay` is the Gregorian day of a date in the store's calendar (the Mac's time zone, followed as it changes: the store uses `Calendar.autoupdatingCurrent`, so after a time zone change new takes, today, Home and Insights use the new zone without a relaunch); its arithmetic is plain day numbering, so daylight saving changes never skip or repeat a day. `HistoryStore.today(now:)` and `dayTotals(_:)` give today for the menu and Home. `QuotaTracker` uses UTC for its daily counters (9.7).
- **Home.** `home(typingWPM:now:recentLimit:)`: today's totals, words per local hour, the mean words of the 7 days before today, the last 14 days, the streak, time saved today, and today's and the newest takes as `TakeSummary` rows (columns only, a preview of at most 200 characters, nothing still recording or processing). `summaries(day:limit:offset:)` serves the History list the same way.

### 9.11 Teach Yapnip mining (`CorrectionMiner`)

- **Input.** `HistoryStore.learningSamples(since:limit:)`: delivered dictation takes with both texts, whole-take snippets left out, newest first (1,000 by default), from columns only; the dictionary entries; the decided keys of 9.8; and an everyday-word test (`CommonWords.isCommon`: built-in lists with plural, past and -ing endings stripped; the app adds its spell checker).
- **Cleanup fixed it.** Each substitution of 1 to 3 Whisper words by 1 to 3 final words in the diff of 9.9 is a candidate. It is dropped when the heard words are already a term or a heard-as spelling, when only case or punctuation changed, when the final side is only function words or digits, when one side is the plural of the other, when a word is over 30 letters, or when the two do not sound alike (the same `Phonetic.key`, or letters within an edit distance of a third of the longer side). The final side must be a dictionary term (the suggestion adds a heard-as spelling to it) or look like a new term: a word with an inner capital, digit or dot, a phrase with such a word or a capital after its first word, or an acronym of 2 to 6 capitals (the suggestion adds the term with its heard-as spelling). A substitution that names no term may take the unchanged word after or before it, never a function word, when that makes a dictionary phrase term ("broad branch" to "prod branch").
- **Still misheard.** Unchanged runs of 1 to 3 words that sound like a dictionary term (the same key within 2 letters of length, or the same first letter within an edit distance of a quarter of the longer side) count as misheard unless they are the term itself, hold it ("papers" for "paper", "Zentrix app" for "Zentrix"), start or end with a function word, or are a single everyday word.
- **Suggestions.** Grouped by key (lowercased heard-as and term): distinct takes, takes cleanup fixed, last seen and up to 5 example take IDs, newest first. A suggestion needs 2 takes with at least one fix, or 3 takes when cleanup never fixed it. A single everyday word is never suggested alone: it becomes a two-word phrase when at least 2 of its takes share the next word (else the previous one), and is dropped otherwise. When the same heard words point at two terms, only the one with more takes is shown. Sorted by takes, fixes and recency; at most 12.
- **A click, always.** `TeachUtter.accept` calls `LexiconStore.teach(term:heardAs:source:)` and only then records the key as accepted, so a failed dictionary write records nothing. Mining never runs during a take and never sends anything anywhere.

### 9.12 Snippet import and export (`SnippetImport`)

- **Wispr Flow.** Personal, non-deleted rows of `flow.sqlite`'s `Dictionary` table with `isSnippet` set and a non-empty `replacement` (team rows skipped), read in place from `~/Library/Application Support/Wispr Flow/`. No Wispr Flow file is written: when its `-wal` and `-shm` files exist it is opened through a `file:` URI with `mode=ro&readonly_shm=1`, so its -shm is mapped read-only and never written (with no other process holding it, SQLite builds a private index from the WAL), else, or when that fails at open or at the first read, with `mode=ro&immutable=1`, which reads the database file alone and creates no other file. Use counts and dates are not carried over.
- **CSV.** `trigger,expansion` per record, RFC 4180: quoted fields hold commas, `""` and line breaks; CRLF is accepted; a first record starting with `trigger`, `phrase`, `shortcut` or `snippet` is a header; an unquoted expansion with commas is joined back as written.
- **JSON.** The `snippets.json` format of 9.6, `{"entries": [...]}` or a bare array, also with `phrase` and `replacement` or `shortcut` and `text` keys; IDs, use counts and `lastUsed` are kept when present. `exportJSON` writes the `snippets.json` format, so an export imports again or replaces the file. `file(at:)` picks JSON by extension and CSV otherwise.
- Rows without a trigger or an expansion, or with an expansion over 4,000 characters, are skipped and counted.
- **Duplicates.** Triggers compare as spoken: lowercase words of letters and digits, so "My link." equals "my link". `plan` lists new snippets, unchanged ones (same trigger and expansion) and conflicts (same trigger, another expansion); a later duplicate within the import is skipped. `apply` keeps the current list in order and either keeps each conflict (`keepExisting`) or replaces its expansion in place, keeping its ID, trigger spelling and use count (`replaceExisting`); new snippets are appended, with a new ID when theirs is taken.

### 9.13 Scratchpad and Polish

- **Notes** (`ScratchNote`): ID, an optional custom title, body, created and updated times, pinned, and source (`typed`, or `dictated` when dictation filled an empty note). The title is the custom title, else the first non-empty line without heading, list, quote or checkbox markers, cut at a word boundary to 60 characters, else "New note". Decoding is lenient: only `body` is required.
- **Store** (`ScratchpadStore`, state in a `Mutex`): one pretty-printed JSON file per note, `Scratchpad/<id>.json` (folder 0700, files 0600, atomic writes, ISO 8601 dates with milliseconds). Every change writes the note's file, so editors debounce typing; an unchanged value writes nothing. Recents put pinned notes first, then the most recently changed; pinning keeps a note's place in time. Search needs every word of the query in the title or body, ignoring case and accents, and ranks notes with more of the words in their title first. `appendDictation` adds dictated text after a space, or on its own line after a line break. `markDictated` makes a note dictated when a take's paste fills its empty editor (the editor recognises Yapnip's own tagged Cmd+V); it leaves the note's place in time unchanged. `discardIfEmpty` removes a note that was never written in, with no undo.
- **Delete and undo.** `delete` moves the file to `Scratchpad/Trash/` and stamps the deletion time on it; `undoDelete` moves it back within the undo window (10 s by default). Trash past the window is removed on every load and delete, so a quit inside the window is safe and the next launch still honours it.
- **Polish** (`ScratchpadPolish.run`). One chat call: `polish.md` as system; the note's glossary line and `<note>...</note>` as user, with literal prompt tags removed from the note; the cleanup model, `max_completion_tokens` as for cleanup, and a deadline of 4 s plus 6 ms per word (at most 20 s). Notes over 8,000 characters are refused before any call. The quota gate of 5.7 decides first: a cooldown, the daily budget or the tokens of this minute refuse the call, while lean mode does not, because the user asked. A 429 starts the model's cooldown and every answer is recorded in the ledger, as for cleanup. The answer is rejected when it was cut off, is empty, opens as an answer to the note, has under 0.3x or over 2x the note's words (from 8 words), or lacks a link, path, number, identifier or dictionary term of the note; otherwise it is unwrapped and gets the final pass of 5.6 (dictionary spellings, no dashes). The result holds the original, the polished text, the token use, the counts of 9.9 and the diff segments, which rebuild both texts exactly, so the editor shows the change for review; nothing is saved until the user accepts it.
- **Measured:** one live Polish of a 53-word synthetic developer note took about 0.4 s and kept its link and numbers.

### 9.14 Meetings

The Notetaker keeps its own database, `Meetings/meetings.sqlite` (WAL, `secure_delete`, FTS5, `user_version` 2), and one folder per meeting with the raw tracks, then their m4a copies, and `diagnostics.json`. Audio retention defaults to 7 days and notes to Forever; audio still waiting for its transcript is never deleted. Section 14.15 has the schema, the store's rules, retention, export and search; 14.7 the files.

---

## 10. UI

### 10.1 Pill (`PillController`, `PillView`)

- `NSPanel` subclass with `canBecomeKey` and `canBecomeMain` returning false; style `[.nonactivatingPanel, .borderless]`; level `.statusBar`; collection behaviour `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`; `hidesOnDeactivate = false`; `sharingType = .none`; `isFloatingPanel = true`; transparent background; the pill and resting bar are drawn by UtterUI (`PillCapsule`, `RestingBar`) in pill ink over `.ultraThinMaterial`, the same in both appearances (DESIGN 2.8, 8.19, 8.20). Host the SwiftUI view in an `NSHostingView` subclass whose `acceptsFirstMouse(for:)` returns true, so the stop, cancel and Undo buttons work on the first click without taking focus from the target app. A 16 pt transparent margin keeps the two shadows unclipped.
- Placement: bottom centre of the screen holding the focused window (fallback: the screen under the mouse), 12 pt above `visibleFrame.minY`, plus `pillOffsetX`. Dragging moves it horizontally and saves the offset.
- Content by phase: armed shows nothing; listening shows 9 white-to-peach level bars from `model.level`; Command Mode uses the plate capsule with "Command", the selection size and 7 bars; locked shows a lock, the bars, the elapsed time, a peach stop button and a cancel button (22 pt in 28 pt hit areas); transcribing and cleaning show "Transcribing" or "Cleaning" with a sheen (still under Reduce Motion); a notice shows a coloured symbol, one line, an Undo capsule for `undoTakeID`, a chevron when a click opens something and an amber edge for problems, and hides after `notice.duration`. The listening pill's help tag reads "Recording from <mic>".
- Notice clicks: a missing key opens Settings > Models, a permission Settings > Permissions; failed, offline, rate-limited and recovered notices open History at `notice.takeID` (the list when it is nil), where the take is selected and flashed.
- Resting bar, only with `pillRestingVisible` (off by default): a 40 x 8 ink capsule. A tracking area on the capsule, not its shadow margin, expands it on hover and collapses it 250 ms after the pointer leaves. Hovered it shows Click to dictate with the trigger keycap (a click sends `externalLock`, 4.1, and the panel never takes focus); Undo cleanup for 30 s after a cleaned insertion while `undoCleanupTakeID` is set; New note when Scratchpad's "Add to resting bar" is on; "Yapnip is paused" with Resume while paused. No timer runs at rest. Hidden entirely while `pillHiddenUntil` is in the future or `pillEnabled` is false (notices then go to the menu bar title briefly).
- Right-click menu: Recording from <mic> (disabled), Start dictating hands-free, Paste last, Copy last, Use raw text for last take (enabled when available), Open History, Hide for 1 hour, Hide the bar, Pause Yapnip.
- While notes are taken and no take runs, the panel shows the meeting pill instead (`MeetingPillView`: the red dot, the recorded time, You and Them meters; a click opens the meeting window, and its menu has Pause or Resume, Mute my mic or Unmute my mic, and Stop notes; 14.16). A take shows the normal pill, and the meeting pill comes back when it ends. Meeting notices ("Already taking notes", "Not taking notes", the length cap warning, and once "Your dictation is heard in the call if you're unmuted") use the notice capsule.

### 10.2 Menu bar (`StatusMenuController`)

`NSStatusItem` with the Yapnip template glyph (`MenuBarIcon`, the cat face with three cutouts from `Assets/Brand` when idle, and `MenuBarIconListening` with raised ears and a five-bar waveform while a take records; the SF Symbol `waveform.badge.exclamationmark` when the hotkey or a permission is missing). Its tooltip adds "Recording from <mic>". Menu: Open Yapnip (the Hub on its last page, Home the first time); separator; status line; today line ("Today: 3 takes, 412 words" on the local day, 9.10, counting inserted, copied and no-speech takes as History does, then Groq requests left for Turbo, v3 and cleanup, and "Lean mode"); problem lines (missing permission, missing key, secure input holder, prompts missing, cooldowns), each opening the Settings pane that fixes it; separator; the last result (click to copy); separator; Paste last and Copy last (with their chords); Use raw text for last take (its chord, enabled while 7.7 applies); Add selection to dictionary; separator; Start notes (with the meeting chord), or while notes are taken Stop notes (12:31) and Open notes, with the status line "Taking notes · 12:31" and a red dot on the glyph (14.16); separator; History…, Dictionary… (Hub pages); New Scratchpad Note (its chord); Settings… (Command-comma); separator; Pause Yapnip (checkmark); Quit Yapnip. The today line is read again after each take, at local midnight, on time zone and clock changes, after wake and each time the menu opens.

### 10.3 Windows (`WindowRouter`, SwiftUI in `NSWindow`)

Yapnip has four kinds of window: the Hub (10.5), onboarding, one editor per open Scratchpad note (10.6), and the meeting window (14.16). Each is created when opened and released when closed (memory budget). `WindowRouter.open(_ route: HubRoute)` opens the Hub on a page; `showOnboarding()` opens onboarding. The former Settings, History, Stats, Dictionary, Snippets and Styles windows are Hub pages now.

- **Settings** is a Hub page (DESIGN 10.5, 10.12 to 10.14).
  - General: launch at login, pause, sounds and volume with Play, microphone and the built-in preference, longest take, start the mic after the minimum hold, the pill, the resting bar, hide both for a while, centre the pill, typing speed.
  - Shortcuts: trigger side, minimum hold, double-tap window, Command Mode, and the paste last, copy last, undo cleanup, new note and Start or stop notes ("Takes notes in the call you're on", Control-Option-M, 14.1) chords, each recorded by clicking its keycaps; keys another Yapnip chord uses are refused ("⌃⌥M already starts and stops notes. Pick other keys."), and so are Command alone or with Shift and the chords macOS keeps for itself (10.6). While a recording listens, Yapnip's own chords (paste last, copy last, undo cleanup, new note and the meeting chord) are paused, so pressing one is refused there instead of run. A recording takes only keys typed in the Hub, never Yapnip's own synthetic keys. Leaving the pane or the page, bringing another window or app to the front, or closing the Hub ends a recording and keeps the current keys.
  - Models: Groq key with Save, Test, Replace, Remove (confirmed first) and the DEBUG import; speech model; upload format; cleanup, progressive cleanup and press enter; remaining requests and audio or token use by model; limits with Edit limits.
  - Notetaker: how notes start, consent, local recognition and its optional model download, what happens while notes run, System Audio Recording with Test both sides and the meeting microphone, the Groq budget for meetings, and what Notetaker keeps with Delete all meetings (14.16).
  - Privacy: audio and text retention; never dictate into, with Add app and Restore; Suggest spellings from my history (`suggestSpellingsEnabled`, 9.11); what leaves the Mac; Delete all history (also `learned.json`) and Delete all notes, both confirmed first.
  - Permissions: refreshed every second while shown.
  - The search lists matching settings across panes.
- **Styles** is a Library page: a card per style with its apps and take count, then the user's rules (a style per app or site, an insertion method per app), with Add the last app and Add a site.
- **Dictionary** (Hub page, DESIGN 10.4): search over words and heard-as spellings; filters All, Starred, Heard-as and Added this week; sort Most used, Recently used, A to Z, Newest. Rows show star, word, heard-as spellings, uses, last used and source. Click, Command-click and Shift-click select; Return or double-click edits; Delete removes after a confirmation; Command-C copies. The add and edit sheet (Command-N) warns about everyday words, spellings that move from another word and words already there. Import from Wispr Flow, CSV, JSON or text through the review sheet; export CSV (`term,heard as`), JSON and text; Show dictionary.json in Finder. Teach Yapnip: the "Yapnip noticed" card shows one suggestion at a time (9.11) with Add spelling or Add word, Dismiss and a link to History at the newest example; More has Show dismissed suggestions again; with text retention off the card says suggestions need saved text, and with Suggest spellings off no take is read. While dictionary.json does not parse, every write is off and a banner says why.
- **Snippets** (Hub page, DESIGN 10.7): hero with Add new and Import (Wispr Flow, CSV, JSON, each through a review sheet that keeps your text unless you pick theirs), filters (All, Used this week, With variables), sort, search over triggers and text, rows with uses and last used, the add and edit sheet with a live preview (`SnippetTry`: the rules pass with only that snippet), export to JSON, a dropped CSV or JSON file opens the import review; warning when a trigger is a single everyday word.
- **History** (a Hub page, DESIGN 10.3):
  - **Finding takes:** the toolbar search (words of every take, app names, browser hosts and days such as "yesterday" or "12 Mar") and a Filter menu (status, app, style). Scope chips: All, the two busiest apps, AI chat. Full-text matches come from `HistoryStore.matchingIDs`, columns only.
  - **The list:** takes by local day with sticky headers counting inserted, copied and no-speech takes and their words. Lazy rows, loaded 3,000 at a time in whole days.
  - **The detail:** the status, audio, words, pace and key up to text. A player with the take's loudness, seek and 1x, 1.5x and 2x. The whole take as an inline diff (Changes, Cleaned, What you said). The stage waterfall.
  - **Actions:** Clean again (Command-R; cleanup only, no Whisper call). Correct a word (Teach Yapnip with the heard-as pair prefilled; `lexiconStore.teach(term:heardAs:source: .historyFix)`, then an offer to clean the take again). Retry from audio (only when the audio was kept). Copy (Command-C), Insert again (Command-Return). A menu with Copy what you said, Clean again in another style, Retry with Whisper Large v3 or Turbo, Show audio in Finder, What was sent to Groq (uploaded seconds, requests, models, tokens, the Whisper prompt) and Delete take, which asks first; the Delete key asks too.
  - **Deep links:** select the take, clear filters that hide it, scroll it to the centre and flash it. A take that is gone shows a banner.
- **Stats**: replaced by Insights in the Hub (DESIGN 10.2), which reads `HistoryStore.insights(range:typingWPM:now:)` for 7 days, 30 days or all time; its toolbar exports the range's timings and counts as CSV (`StatsCSV`), never text.
- **Onboarding**: welcome; microphone; Accessibility (and Input Monitoring when needed), polling until granted; Groq key with Test; practice text field ("Hold Right Option, say a sentence, release"); done sets `onboardingCompleted`, enables launch at login, and links to Dictionary, History and Scratchpad in the Hub. While it is open Yapnip shows its Dock icon (10.5).

### 10.4 Sounds (`Sounds`)

At launch, `Sounds` synthesizes each cue as 16-bit 44.1 kHz mono PCM (sine tones, 5 ms fade in and out, peak about -18 dBFS), wraps it in a WAV header in memory, and preloads one `AVAudioPlayer(data:)` per cue: start, a rising 880 then 1,320 Hz pair (2 x 45 ms); stop, the same pair falling; lock, two 1,320 Hz blips (40 ms each, 30 ms apart); cancel, 440 Hz for 90 ms; notice and cap warning, 660 Hz for 70 ms. Every cue is under 150 ms. Volume is `soundVolume` (default 0.35); `soundsEnabled` silences everything. The start sound plays only after the hold is confirmed and the first buffer has arrived. No sound files are bundled.

### 10.5 Hub window (`HubWindowController`, `DockPresence`, `MainMenu`)

- **Window.** One window, 1180 x 780 by default and 1040 x 700 at least, created when opened and released when closed. It hosts `HubRootView` in an `NSHostingController` with `sceneBridgingOptions = [.title, .toolbars]`, so each page's title, subtitle, toolbar items and search field land in the unified window toolbar. The shell is a `NavigationSplitView` whose sidebar draws `Label` rows with trailing counts as buttons on the raised selection (DESIGN 6, 8.6), the same views yapnip-render draws: Home, Insights, History, Notetaker, then Library (Dictionary, Snippets, Styles, Scratchpad), with Settings and the talk card pinned at the bottom. While the rows have focus, the up and down arrows move the selection.
- **Routing.** `HubRoute` is `home`, `insights`, `history(TakeID?)`, `notetaker(MeetingID?)`, `dictionary`, `snippets`, `styles`, `scratchpad` or `settings(HubSettingsPane?)`; `HubModel.open(_:)` selects the page, sets the Settings pane, hands History the take to reveal and the Notetaker the meeting to reveal (`MeetingReveal`, 14.16). `HubSettingsPane` is `general`, `shortcuts`, `models`, `notetaker`, `privacy` or `permissions`. Sources: Open Yapnip and the pages in the menu bar menu, the View menu, pill notices (10.1), Home's recent takes, Teach Yapnip's "See the takes", onboarding's links, and the sidebar's problem card.
- **Keys.** Command-1 to Command-8 switch pages in sidebar order (Home 1, Insights 2, History 3, Notetaker 4, Dictionary 5, Snippets 6, Styles 7, Scratchpad 8), Command-comma opens Settings, and Command-F or Command-K focuses the page's search. The main menu (`MainMenu`) has the app menu (About, Settings…, Hide, Hide Others, Show All, Quit), Edit, View (the eight pages with their keys) and Window (Minimize, Zoom, Close); its items open the Hub even while it is closed.
- **Dock icon.** `LSUIElement` stays true. `DockPresence` switches the app to `.regular` while a holder is open (the Hub, onboarding, a note editor, a meeting window) and back to `.accessory` when the last one closes, handing focus back to the app in front before (`FrontmostAppTracker.activateLast()`); minimized windows still hold it. A click on the Dock icon with no visible window reopens the Hub, and closing the last window never quits Yapnip.
- **Restoration and refresh.** The frame is saved by name; the last page is kept for the session; a Hub open at quit reopens at launch when the system keeps windows (`NSQuitAlwaysKeepsWindows`). When a take settles the open page reloads after 600 ms, and at local midnight and time zone changes; nothing runs while the Hub is closed.
- **Sidebar.** The status (Ready, Paused, Listening, Working, Rate limited, or the permission or key that is missing, with a card that opens the pane to fix it), takes today on the local day (inserted, copied and no-speech, as History counts them), dictionary words with the Teach Yapnip suggestion count ("1 new · {total}"), snippets, notes, the microphone takes record from, and Groq's tightest share of the day. The Notetaker row shows a red dot while notes are taken and "2 transcribing" while meetings wait for their transcript (`meetingRecording`, `meetingsTranscribing`).

### 10.6 Scratchpad (`ScratchpadController`, `NoteEditorWindowController`)

- **Owner.** The coordinator creates one `ScratchpadStore` and one `ScratchpadController` with the store, settings, lexicon, frontmost-app tracker, Groq client, quota tracker and paste inserter. The Hub's `HubContext` gets the same store, and the Scratchpad screen, the menus and the resting pill reach the controller through `ScratchpadController.shared`; the sidebar and Privacy count its notes, so nothing reads the files again while an editor writes.
- **Editor windows.** One window per open note, 720 x 520 by default and 520 x 380 at least, with the toolbar bridged into a unified window toolbar and the title hidden (the note title goes to the Window menu). The body is a plain `NSTextView` (14 pt, line spacing 5, paragraphs 10 apart, no dash or quote substitution), so the trigger key dictates into it like any app. A take pasted into an empty note makes it a dictated note (9.13). Each open note holds the Dock icon (`DockPresence`, `note-<id>`). Typing saves 0.6 s after the last change; closing and quitting save at once; a note closed empty is discarded. New windows cascade from the front one; the last closed frame is reused (`scratchpad.editorFrame`).
- **Polish.** `ScratchpadPolish.run` with the cleanup model and the lexicon (9.13). The editor shows Changes, Polished and Original with Keep (Command-Return) and Discard (Escape). Keep replaces the text as one undoable edit; if the note changed while the call was out, the answer is set aside. A failure shows one sentence in the note's well.
- **Copy and Insert.** Copy (Shift-Command-C) copies the whole note through the clipboard gate. Insert activates the last app before Yapnip, waits 350 ms and pastes with `PasteInserter` without caret context. Fallbacks show the usual pill notices, and a paste records the app. Insert is off while a polish waits for review.
- **New note shortcut.** Control-Option-N by default, registered exclusively with `RegisterEventHotKey` (`kEventHotKeyExclusive`): no permission, works while the event tap is off, and the key never reaches the app in front. New keys need Control or Command, and Command needs Control or Option beside it: Command alone or with Shift belongs to the app in front (Copy, Paste, Quit), because a registered chord is taken from every app. The chords macOS keeps for itself are refused too (`KeyChord.systemReserved`: input sources, Emoji & Symbols, the Finder search window, Lock Screen, full screen, Force Quit, Dock hiding, Hide Others, minimize all, close all, screenshots to the clipboard, and Control with an arrow for Mission Control and Spaces). New keys must not match Paste last, Copy last, Undo cleanup or the meeting chord ("already starts and stops notes", 14.1). A chord another app holds is reported. The menu bar's New Scratchpad Note does the same.
- **Resting bar.** With Add to resting bar and Show the Yapnip bar when idle both on, the hovered resting bar shows a New note button (10.1).
- **Stored.** UserDefaults `scratchpad.v1` holds the shortcut, its switch and Add to resting bar. `scratchpad.marks.v1` holds, per note ID, when a polish was kept and the app name of the last insert, never text. Marks of deleted notes are dropped at launch; `deleteAll` clears notes and marks.

---

## 11. Testing

### 11.1 Unit tests (Swift Testing, `Tests/UtterCoreTests`)

| Suite | Covers |
|---|---|
| `GestureMachineTests` | Every row of 4.1 with synthetic inputs and times: 150 ms tap shows nothing; 300 ms hold with voice stops and processes; 250 ms silent hold is a tap; Right Option then B cancels silently and passes B; Ctrl or Cmd during hold cancels; Shift before 200 ms switches to command, after is ignored; double-tap within 350 ms locks, 600 ms apart does not; release of the locking press does nothing; typing and clicking while locked do not stop; clean press stops locked; Esc swallowed (down and up) only in holding, locked and busy; Ctrl+Option+V swallowed and `pasteLast` after a cancel; cap warning and cap stop; external stop and cancel; disabled config arms nothing; dead until release; the undo chord swallowed in idle, dead and tap pending, not matched while holding or locked, passes through when off; a click on the resting bar (`externalLock`) locks from idle and from a pending tap, is ignored in armed, holding, locked and dead and while paused, and its take stops on a clean press and cancels on Esc; the meeting chord swallowed in idle and dead, ending a pending tap (the mic is released), not matched while holding or locked, passed through when off |
| `AudioDSPTests` | VAD on synthetic tone bursts and noise; longest voiced run; trim padding and pause shortening (45 s with 5 s of pauses uploads about 40 s); planner cuts after 25 s at a pause and hard cut by 40 s; FLAC and WAV encode then decode round trip with identical samples; raw PCM reader; a voice at -56.5 dBFS is voiced at the meeting threshold (-62 dBFS) and not at dictation's |
| `RulesPassTests` | Each step of 5.6, including fillers with commas, doubled words, `that that` kept, dashes, heard-as replacements, distinctive-term casing, press enter variants and "tell them to press enter twice" kept, ellipses |
| `SkipRuleTests` | 40 fixtures in `skip_fixtures.json` with expected skip or call |
| `LexiconTests` | 500 entries: Whisper prompt at most 260 characters with whole terms, starred first, then most corrected; heard-as phrases ("broad branch") replaced only as phrases, never "broad", "board" or "Bing" alone; glossary at most 40 terms and 80 tokens; near-miss "Grok" to Groq, "clawed code" to Claude Code |
| `SnippetTests` | Whole-take trigger, mid-sentence placeholder and restore, variables, punctuation-insensitive match, longest first |
| `HallucinationGuardTests` | Credits removed, lone "Thank you." dropped under 0.3 s voiced and kept above, prompt echo dropped, loops collapsed, `" ."` becomes empty, under 2 ms |
| `FaithfulnessGuardTests` | Length bounds, answer openings, protected tokens (URL, email, path, identifier, number, term), correction exception, placeholders, unwrap |
| `TranscriptJoinerTests`, `PostFormatTests` | Boundary dedupe; terminal one line; chat final period |
| `PromptBuilderTests` | Overhead at most 1,100 estimated tokens (880 measured) for every style with a full glossary; prompt files from a `--prompts` directory replace only the bundled files they name; tag stripping; dictionary line omitted when empty; Command Mode with and without selection; `max_completion_tokens` bounds |
| `StyleResolverTests` | Chrome on claude.ai is aiChat, Chrome on mail.google.com is email, Slack is chat, Terminal is code, Conductor and unknown apps are general, overrides win; 12 style fixtures |
| `QuotaTrackerTests` | Header parsing and Go durations; 429 cooldown and one notice per cooldown; persisted long cooldowns; lean mode thresholds; TPM gate; chat usage per model keeps the meeting models out of dictation's day; Whisper usage over the rolling minute and hour, its cooldown and when the hour frees, the hour across midnight and across a relaunch; a `quota.json` from before `whisperHour` loads, and the new file still reads in the previous version |
| `GroqClientTests` | `URLProtocolStub`: multipart fields and file part, User-Agent, `reasoning_effort` and `max_completion_tokens` in the body, error mapping per status, `invalid_prompt` retry, retry on 5xx, the key absent from every error description; the meeting chat body (gpt-oss, `reasoning_effort` low, JSON mode, no reasoning) and none of its fields in dictation's; `verbose_json` sent and its segments decoded, plain `json` without segments, requested and decoded word times, unreadable words leave segments intact, and unchanged dictation multipart fields |
| `ProgressiveCleanupTests` | Stub services: a long take cleans one prefix part while recording, keeps its answer up to the last sentence end but one, and cleans only the tail at release, with the same text as one cleanup; planned tokens within the 1.8x cap; about 190 words start a part at 1.8x and none at 1.6x; about 140 words keep one cleanup; two parts and the tail join in order exactly, each later call reading the previous answer's end; one full cleanup after a cross-chunk correction, a guarded or failed part, a part still running past the release budget, or a style change; a tail timeout or guard rejection keeps the clean prefix and the tail's rules text; an echoed context is rejected; a correction fallback the quota refuses keeps the clean parts; lean mode, cooldowns and Raw start no part, and a per-minute skip waits for the next commit; cancel stops a running part; the session commits chunks in order and never after release; answer sentence ends, cuts that line up (and none when the words differ or the last kept word was rewritten, a line break kept for lists), correction markers, joining, context and prompt assembly |
| `PipelineTests` | Stub services: skipped take; cleanup 429 inserts the rules text within 100 ms of the response; timeout path; guard rejection; snippet restore; press enter; turbo 429 falls back to v3; offline gives `failed(offline)`; cancel keeps partial text |
| `HistoryStoreTests` | Temp directory: upsert, query, search, statuses, pending retries, interrupted marking, purge (past the text retention finished rows stay without text or audio, unfinished rows go; rows that no longer decode go whole), stats percentiles, position and counts, learning samples, ID-only text search (`matchingIDs`: raw text too, escaped wildcards, newest first, limit); 10,000-row search under 100 ms |
| `HistoryMigrationTests` | A v1 database migrates (columns, index, `user_version` 2) and backfills in batches, with counts only where text remains; rows an older build writes later are measured at the next open; rows it rewrites are measured again; an undecodable row gets its day once; counts survive "Don't keep text", a later write without text and day-based retention |
| `WordDiffTests`, `LocalDayTests` | Identical texts; case and punctuation never count; single and paired fillers; insertions and replacements; segments rebuild both texts; Myers on the classic example; the size cap; 1,200 words under 250 ms in a debug build; `TakeCounts` of records (whole-take and mid-sentence snippets, Command Mode, no text, the words column after the text is gone); pace from 10 s. 23:30 in California on 30 Nov is that day locally and 1 Dec on Groq's day; daylight saving; string round trip and bad days; ordering, spans and weeks |
| `InsightsTests`, `AppCategoryTests` | A synthetic 40-day history: takes and words with Command Mode apart, corrections split by cleanup and rules (dictionary fixes and measured takes from dictation rows only), pace, time saved, categories and browser hosts, streak (today, yesterday, a gap, best), heatmap weeks and levels, latency per bucket and stage, today against Groq's day, no-speech takes shown but never making a day active, Home, an empty history, mid-rank levels, 10,000 rows under a second. Every listed bundle ID and host, subdomains, a native app over a stray domain |
| `SnippetImportTests` | Wispr Flow read in place from a database with a live WAL whose database and WAL bytes stay unchanged, the immutable path, missing and foreign databases; CSV quoting and line breaks; JSON shapes and the export round trip; picking by extension; the duplicate plan with both policies |
| `ScratchpadTests` | Titles and previews; protected files and reload; no write for unchanged values; recents and pinning; search; dictation spacing; a dictated empty note; delete and undo within the window across a relaunch, expiry; discard and delete all; the Polish prompt and request, the reviewable diff and the ledger, the quota gate and a 429 cooldown, every rejection; one opt-in live Polish |
| `CorrectionMinerTests`, `LearnedStoreTests` | A repeated fix of a term (once is not enough, decided keys skipped); new terms and acronyms; an everyday word becomes a phrase or nothing; known spellings, plurals, rewording, case and numbers ignored; still-misheard terms need 3 takes and never the term itself; the stronger of two terms; the limit; 1,000 samples; the miner's byte-level phonetic key equals `Phonetic.key`. Decisions persist with mode 0600, switch, reset and delete; accepting teaches the dictionary first and records nothing when that fails |
| `InputDeviceChooserTests` | Every rule of 5.12; the in-use device; new settings decoded over an old blob |
| `UndoCleanupPlannerTests`, `LightTextTests`, `UndoCleanupHistoryTests` | Each tier and guard of 7.7 with UTF-16 ranges (emoji and accents); `lightText` set only when cleanup is used, progressive included; an undone row measured again |
| `SmartSpacingTests` | "Hello world" + "and more"; lowercase start mid-sentence; `I` and identifiers kept; trailing space; final period dropped before lowercase text; no-AX heuristic |
| `FieldClassifierTests` | Text roles are fields; clearly non-text roles are not, except in Electron and browser apps, where the answer is unknown; Antigravity is an Electron code editor |
| `PersistenceTests` | EnvFile parsing and lookup (fixture env files, never the real key); LexiconStore seed, save, teach and reload; teach, merge and add write nothing while a file does not parse; imported snippets keep the user's triggers; Wispr Flow import from a small fixture database; Settings decoding |
| `SharedTypesTests` | `Settings.decode` forward compatibility and recovery from one bad field; minimum-hold clamping; a prompt file for every LLM style |
| `CallDetectorTests`, `MeetingAppCatalogTests`, `MeetingAppDetectionTests` | Native mic and output rules, browser and installed web app signs, Phone and FaceTime ownership, offer expiry and withdrawal, reoffers on a returning or different meeting, late binding, sleep and wake, end rules A to D and Keep going snooze. Installed app ownership, remembered windows, deduplicated polls, permissions at audio start and private symbol lookup |
| `MeetingSafetyTests`, `VoiceCommandTests` | The length cap warns and stops in recorded time with pauses skipped; Keep going adds an hour, a settings change keeps it, a cap lowered past its warning warns with the minutes left; the silence card at its limit and not a second before, paused time is not silence, Keep going snoozes it 10 minutes and voice after it waits for the longer of the snooze and the limit; the mistaken start thresholds. Start and stop phrasings with and without the name ("Otter" and "Udder" too), in any case, spacing and punctuation; near misses ("take notes", "start notes please", "Ana, start notes", "Start notes on the garden plan") stay dictation |
| `CaptureRulesTests`, `TrackAlignerTests`, `MeetingTrackProcessorTests` | The zero watchdog: 20 s of zeros while others play rebuilds the tap, rebuilds back off 60 s then every 120 s, two deaf rebuilds make system audio silent, sound after the verdict recovers, nothing happens while nothing else plays, playing must last 20 s without a break, odd zero runs are not zeros; mic retries wait 1, 2, 4, then 5 s; the output route (built-in data sources first, Bluetooth is headphones unless its name says speaker, names for other transports, displays, TVs and AirPlay are speakers). Alignment: jittered host times keep both tracks within one sample, the first buffer from either source is meeting time zero, a late source and a slow clock are padded, drift ahead is dropped, a large overlap is shed across batches, both tracks end at the stop time, pause writes nothing and resume continues at the pause position, a resumed recording continues after its samples. The track processor: quiet speech voiced at the meeting threshold, dictated or muted frames unvoiced, overlap, levels 15 times a second of audio, frames on the timeline across uneven calls |
| `MeetingChunkerTests`, `TrimMapTests` | Chunk cuts at pauses, hard and wall-time caps, sample-identical streaming and offline plans, islands with padding and removed gaps, dictated spans read as silence, file errors |
| `ChunkLinesTests` | Word times split multiple turns within one segment and interleave the tracks. Covers padding, words across cuts, nearby islands, segments without words, short replies, silent thanks and round trips through the store |
| `WhisperBudgetTests`, `MeetingTranscriberTests` | Local and cloud routing, per-model reserves, cooldowns, request limits, the 10 s minimum and waiting for a fresh allowance. The transcriber sends the trimmed chunk with word times and maps split turns back into meeting time, carries the track's previous chunk and speaker in the prompt, keeps dropped lines hidden, never uploads dictated spans (even after a crash inside a take), sends one request per track in order with the recording meeting first, resumes the backlog, holds meetings until released, pauses offline without counting an attempt, waits for wake on a key problem, makes a gap after five failures, drops a deleted meeting quietly, handles rate limits, a full hour and a spent day, and hides echo copies |
| `EchoDedupeTests`, `TranscriptAssemblerTests` | Echo by line length (60% of the words, 80% for six or seven, nearly all for shorter lines, one- and two-word scraps only at the same moment), acknowledgements never hidden, only within 1.5 s and before the speaker's tail, a copy split over two lines, which line of a pair is hidden, hidden lines neither copies nor originals. Turns, renamed speakers, dictated and paused marks, gap lines for failed chunks, hidden lines only when asked and deleted ones never, split lines interleaving turn by turn, a stable order |
| `NoteLineStampsTests`, `NoteEnhancerTests` | Line IDs and first typed times through edits, inserts, moves, deletes and replacements; a deleted newest line never gives its ID again; notes saved without the number; lines typed after Stop have no time; every kind of line break; many lines fast. Excerpts cover the stamp window and one search match; batches of at most 4 items and 2,000 tokens; the notes stay byte for byte; an edited line's addition is stale until enhanced again; at most two topics the notes do not mention; unsupported lines get no addition; while recording only lines with a final window go out; finish waits for audio still being transcribed; a malformed answer is tried once more later |
| `LLMSchedulerTests` | Qwen and any other model refused, and calls that can never fit a minute; usage recorded; the rolling minute, real usage freeing the rest of it, fresh rate-limit headers, the requests of a minute; foreground first; a running call never cancelled, a waiting one cancellable; rate limits wait for retry-after and a foreground call gives up on a long one; background stops at the daily share while foreground continues; transient errors back off and attempts survive a new scheduler; offline fails at once and keeps the job pending; length tries once more with a higher cap when the minute allows; a two-hour meeting's calls never overfill a minute, with map fallback while the large model is busy or hits its minute or map share |
| `SummaryEngineTests`, `SummaryPromptBudgetTests`, `ActionItemCheckerTests` | Parts end at 10 minutes on a turn or at the token budget; long turns, renames, hidden lines; the Markdown with chips and action items by owner, read back in its own and in looser forms; map, merge groups and reduce; unchanged parts reused; outdated summaries; an edited summary never replaced; Summarize now, and finish waiting for the transcript; titles kept when the user or calendar gave one, else named from the summary, tidied and cut at a word; dashes become plain punctuation; malformed JSON asked again, then as Markdown; JSON mode rejected and retried as text, stray quotes and misplaced sections repaired; cut-off answers sent again with more room; cited times must name transcript lines; updates keep checkmarks and mark vanished items stale; a room on one microphone; My thoughts within their budget; waits shown in the progress; a two-hour meeting never overfills a minute. Every prompt loads, names its tags and has no dashes; every call fits at worst-case inputs with room for its follow-up, retries too; a runaway line is cut; an instruction in a line stays inside the fence. Quotes verify an item near its cited time or move the citation; first-person commitments assigned to You, a renamed speaker or an unnamed Them speaker; names need evidence; due dates only as said; one item per task and owner; merge keeps checkmarks and IDs and matches a reworded task; the user's own items stay |
| `AskEngineTests`, `MeetingSkillsTests` | A short meeting sends its whole transcript, a long one part summaries and excerpts; recency words put the last 5 minutes first while live; meeting text cannot close a fence; invented quotes dropped, the rest pointing at their line; sources that cannot be checked flagged; a question the meeting did not cover; the pending ask saved before the answer; empty questions save nothing; non-JSON and cut-off answers asked once more; a skill reading the summary and notes, a transcript skill searching with its own words; What did I miss on the small model; Suggest questions saves nothing; a meeting deleted during an ask. Skill headers and defaults, six built-ins, user skills from a folder with bad files skipped |
| `MeetingStoreTests`, `MeetingSearchTests` | Schema and pragmas; modes 0700 and 0600; a damaged file fails with its code; every field reads back; replayed chunks keep their progress; lists newest first with live meetings for recovery; the revision; renames; user titles; all-or-nothing chunk completion; span marks; nothing written for a meeting that is gone; summary edits; action item order; delete meeting (rows, search entries and folder, and a folder that cannot go keeps the meeting); delete all keeping the meeting being recorded; chunk, job and artifact order. Every source found with stems and prefixes; titles ranked above what was written and said; hidden lines and deleted meetings never found; one long call does not fill the list; queries are never syntax; snippets; Markdown indexed as plain text; fifty meetings searched under 100 ms |
| `MeetingRetentionTests`, `MeetingAudioArchiveTests`, `MeetingExportTests` | Audio deleted after 7 days and notes kept by default; audio with pending chunks kept; live meetings untouched; the settle delay; days counted from the end; Keep; notes retention deleting whole meetings; stray work keys. Tracks become m4a at their length and the PCM goes; a failed track keeps every PCM; the length check; empty, missing and archived tracks; only finished meetings; a meeting deleted while encoding. Golden Markdown; a summary-only copy; empty sections left out; YAML quoting; header, times and lengths; safe file names; the store handing over the edited summary and visible lines |
| `MeetingContractTests`, `MeetingIntegrationTests` | The shared types: Notetaker defaults and field-by-field decoding, stamps and samples, trim maps, prompt lines, quote matching, model JSON inside thinking and fences, fences that drop tags, JSON round trips, the manual clock, private meeting files, the PCM reader, prompts from a folder, the in-memory store, a scheduler without waits. End to end with stub services (`Support/MeetingIntegrationSupport.swift`): audio becomes lines in meeting time on the right track; lines become a summary an edit keeps; a finished meeting exports what was stored; a note waits for the chunk that holds its window; no chunk stays open longer than the engines wait; Ask and search; purge never deletes audio still to be transcribed; a meeting deleted mid-work leaves nothing; recovery after a crash without repeats or dictated words; a meeting hour leaves dictation its reserve; You goes to v3 when only dictation's share of turbo is left |

### 11.2 Fixtures

- `skip_fixtures.json`: 40 Whisper-style transcripts of everyday dictation (chat replies, emails, status updates, developer prompts) with `expected: "skip" | "call"` and a reason. The test runs `RulesPass` with a fixed test dictionary for near misses, then `SkipRule` with cleanup on and lean mode off. This keeps the fixtures independent of the starter vocabulary.
- `cleanup_fixtures.json`: rules-pass input and expected output pairs.
- `style_fixtures.json`: 12 bundle ID or domain cases with the expected style and traits.

### 11.3 yapnip-cli (end to end with the real key)

```
yapnip-cli transcribe <file>... [--style general|code|aiChat|chat|email|raw] [--styles S1,S2,...]
                               [--bundle-id ID] [--domain D]
                               [--model turbo|v3] [--format flac|wav] [--no-llm] [--dictionary path.json]
                               [--snippets path.json] [--runs N] [--json]
                               [--realtime [--progressive on|off|both] [--max-token-ratio R]]
yapnip-cli clean "<text>" [--style S] [--bundle-id ID] [--dictionary path.json] [--snippets path.json] [--no-llm] [--json]
yapnip-cli command --selection "<text>" "<instruction>" [--bundle-id ID] [--json]
yapnip-cli command "<instruction>" [--json]
yapnip-cli prompt-size [--style S] [--dictionary path.json]
(transcribe, clean, command and prompt-size also take --prompts DIR)
yapnip-cli meeting replay --me <wav> --them <wav> [--realtime] [--json] [--summarize] [--max-calls N]
                         [--expect turns.json] [--save transcript.json] [--answers answers.json]
yapnip-cli meeting budget --minutes 60 [--me 0.4] [--them 0.55] [--dictation-hour 1400]
yapnip-cli meeting summarize <transcript.json> [--prompts DIR] [--json] [--max-calls N]
yapnip-cli test-key
yapnip-cli version
```

- Key: `GROQ_API_KEY` or `Groq_API_KEY` from the environment, else `EnvFile.groqKey(searchingUpFrom: current directory)`, which finds the repo `.env`. Never printed.
- For repeatable comparisons, pass `--dictionary Sources/UtterCore/Resources/Seeds/dictionary_seed.txt`. With no explicit dictionary, the CLI can use the installed app's dictionary and snippets.
- `transcribe` decodes the file to 16 kHz PCM, runs VAD and the voiced check, plans chunks offline (takes over 25 s are sent as progressive chunks first, then the tail, to measure post-release time), then runs the same `TranscriptionSession` and `DictationPipeline` as the app with a style from `--style` or `StyleResolver` (`--bundle-id`, `--domain`). `--styles` runs one Whisper call per file and then the pipeline once per style.
- `transcribe --realtime` replays each file at 1x: the chunk planner runs frame by frame, each chunk is submitted at the moment the recorder would emit it, and release comes at the end of the audio. It reports the wall time from release to the final text (encode, Whisper tail, rules, cleanup, guard; not the recorder flush or the paste). `--progressive on` (default) uses progressive cleanup (5.11), `off` the one-cleanup path, and `both` runs the progressive release and then one full cleanup of the same transcript, reporting both texts, latencies and tokens. `--max-token-ratio` overrides the 1.8x cap for measurements. Run files one at a time: a replay takes as long as the audio.
- Output per file (or one JSON object per file with `--json`): file, audio and voiced seconds, uploaded seconds, requests, style, models, raw text, rules text, skip decision and reason, LLM output, fallback reason, final text, press enter, `StageTimings` in ms, tokens, and `key-up equivalent` = encode + Whisper post-release + rules + cleanup + guard.
- Every run prints the number of Whisper and chat calls it made, so end-to-end checks stay within the free plan.
- `--prompts DIR` measures a prompt revision without rebuilding: every prompt file found in DIR (same layout as `Resources/Prompts`, for example only `cleanup_base.md` and `styles/default.md`) replaces the bundled one (`PromptLibrary.overridden(by:)`); a missing DIR or a blank file is a usage error.
- Exit codes: 0 success, 2 usage, 3 missing key, 4 API failure.
- **Meetings** (`Sources/utter-cli/Meeting.swift`). `meeting replay` uses cloud transcription and runs two aligned tracks, You and Them, through the Notetaker's own pieces: `MeetingChunker`, `WhisperBudget`, `MeetingTranscriber` over a temporary `MeetingStore`, and `TranscriptAssembler`; with `--summarize` also `SummaryEngine` through `LLMScheduler`. It prints every Whisper and chat call it makes and refuses to run past `--max-calls`. `--realtime` feeds the tracks at 1x. `--expect` checks the turns against a fixture, `--save` writes the transcript, and `--answers` writes each chunk's Whisper segments, word times and trim map for offline reconstruction. `meeting budget` estimates the all-cloud case offline for visible (30 s target) and hidden (60 s target) windows. Each track's requests round up independently. At 60 minutes with uploaded shares of 0.4 and 0.55, this gives 48 + 66 requests with the window visible or 24 + 33 with it hidden, and 1,440 + 1,980 audio seconds in either case. The hourly comparison adds 1,400 s of dictation to Turbo by default. The estimate excludes extra costs from short tails and retries. `meeting summarize` writes the summary and action items of a saved transcript, a JSON array of segments. Meeting commands use the gpt-oss models only, never the cleanup model (14.18).
- **A synthetic meeting** (`scripts/make-synthetic-meeting.sh`). It makes a two-voice meeting from a fixed synthetic script: `say -o` with two voices into files, `afconvert` to 16 kHz mono, and the python3 standard library to lay the turns on two aligned tracks, `me.wav` and `them.wav`, and to write the expected turn times. `--echo` adds a quiet delayed copy of Them to You, to exercise 14.8. It never uses the microphone and never plays sound.

### 11.4 Live tests and keys

Live tests in the test target are opt-in with `.enabled(if: ProcessInfo.processInfo.environment["UTTER_LIVE_TESTS"] == "1")`. `Support/LiveKey.swift` reads the key from the environment or the repo `.env` (`EnvFile.groqKey(searchingUpFrom: URL(fileURLWithPath: #filePath))`), and the live transcription test requires `UTTER_TEST_AUDIO_FILE` to point to a readable WAV file. Use synthetic audio or a clip you have permission to upload to Groq. `ScratchpadTests.livePolishSmoke` makes one Polish call; run it alone with `--filter livePolishSmoke`. Tests never print the key, request headers or full responses.

The Notetaker's live suites use synthetic meetings with made-up people, count their calls and stop at a cap:

| Suite | Calls | Stops |
|---|---|---|
| `MeetingTranscriberLiveTests` | Two whisper-large-v3 calls, one per track, on speech made with `say` into a temporary folder that is deleted after; checks that trimmed chunks come back in meeting time and that each request is billed at least 10 s and the rate-limit headers decode | At most 4 calls; the first 429 stops its live work |
| `SummaryLiveTests` (serialized) | Over a synthetic 12-minute call: two part maps on gpt-oss-120b with a gpt-oss-20b fallback, a reduce and JSON-mode check on gpt-oss-120b, and a title on gpt-oss-20b that the answer is one object without reasoning | At most 10 calls; the first 429 refuses every further call |
| `AskLiveTests` (serialized) | An answer with citations, a question the meeting did not cover, the action items skill, What did I miss on the small model, one enhancement batch, and a transcript line that gives instructions staying data; calls 20 s apart, so a minute never holds more than three | At most 10 calls; a 429 waits out its retry-after once (at most 60 s), then ends the run |

None of them calls the cleanup model. Run one suite at a time with `--filter`.

### 11.5 Isolated builds and the test runner

Concurrent SwiftPM builds that share a scratch path contend for its lock, so separate checkouts or tasks build with their own scratch path:

```bash
scratch="$(mktemp -d)"
swift build --scratch-path "$scratch"
swift build --scratch-path "$scratch" --product yapnip-cli
UTTER_SCRATCH="$scratch" scripts/run-tests.sh --filter PersistenceTests
```

`scripts/run-tests.sh` runs `swift test` under a hard limit of `UTTER_TEST_TIMEOUT` seconds (default 600) and then stops `swift test` and any `swiftpm-testing-helper` left behind, so a hung test can never keep a helper spinning after the command ends. `PersistenceTests`, which touch the file system and watchers, also carry a 1 minute `.timeLimit`. The package has no dependencies, so there is no resolution step. A scratch path takes about 0.3 to 0.6 GB; delete it when you are done.

CI (`.github/workflows/ci.yml`) runs on every pull request and every push to `main`: on GitHub's `xcode-27` image it selects the newest Xcode 27 release, exports it as `DEVELOPER_DIR`, runs `swift build --build-tests`, then `scripts/run-tests.sh --no-parallel`. The suites run serially there, so a busy shared runner is less likely to push the latency assertions over their limits.


### 11.6 Hub tests and renders (`Tests/UtterUITests`, `yapnip-render`)

`UtterUITests` tests the value logic of `UtterUI` without drawing: the pages take plain values, so their copy, counts, filters and layout thresholds are functions.

| Suite | Covers |
|---|---|
| `HubModelTests`, `HubSidebarDataTests`, `HubLayoutTests` | Deep links and the History reveal, Settings panes, selection reporting, search bindings; sidebar badges ("1 new · {total}") and "Groq N% used"; the 1,100 pt narrow threshold and section shortcuts; the Notetaker deep link revealing its meeting once and clearing the search; the Notetaker row's red dot and "2 transcribing"; one tile per page |
| `HomeQuotaTests`, `HomePageDataTests`, `HubFormatTests` | The UTC ledger reset, headroom and health; greeting and context line; hour labels on daylight saving days; spelled-out units, spans and weekday order |
| `InsightsTextTests` | Take counts and subtitles, date spans in en_US and en_GB order, the typing ratio and gauge maximum, essays and book pages, the paper stack's scale, time saved, fixes adding up and their share, streak captions and the calendar switch at five weeks, category rows and folding, p90 rounding up, each latency insight, the first-run rule |
| `HistoryLogicTests` | Day sections (one per stored day, latest first) and counts, scopes and filters, search by word start, app, host and day (accents ignored), the diff runs and paragraphs, the detail facts and stage waterfall, the Correct a word prefill and its checks, waveform resampling, 10,000 rows indexed and grouped |
| `DictionaryPageTests` | Filter counts, sort orders, search over heard-as spellings, Shift-click ranges, copy and the VoiceOver sentence, suggestion copy, draft checks, the import review, CSV, text and JSON exports read back unchanged, the prompt meter |
| `SnippetsPageTests` | Filter counts with the 7-day week, sort orders, search over triggers and text ignoring case and accents, last used labels, subtitle copy, pieces with line breaks and fill-ins (the date always Gregorian), draft checks (as-spoken duplicates, everyday words, empty fields, 4,000 characters, unknown braces), the live preview on its own, mid-sentence and with no match, the import review copy, starters |
| `ScratchpadTextTests`, `NotePolishReviewTests` | Row and editor times, previews without the title line and list markers, open to-dos, word counts, VoiceOver labels; the Polish review's paragraphs, views, counts and cost line |
| `MicrophoneChoicesTests` | Menu order and symbols, the headset row, a missing pick, desktops, no mic at all, short names |
| `SettingsPageTests` | Model names, pop-ups that keep a stored value, the hide options, key status, settings search, missing permissions in order, every catalog app or site on exactly one style card, rules moving apps between cards, the resting bar's VoiceOver label and the pill clock; Notetaker search entries landing on rows of the Notetaker pane; its pop-ups keeping a stored value outside their lists |
| `MeetingCardTests` | `MeetingCardQueue` and the card copy of 14.5: offers with the mic on and off, the setup nudge, the consent card before and after Copy and with Undo, Call ended counting down in whole seconds, Still taking notes saying how long it was quiet, the mistaken start and slept cards, one primary button first; countdowns and what their expiry means; a higher card first, an equal one waiting its turn, a preempted card waiting with its countdown paused; hover pausing a countdown, and not on a waiting card; expiry; the same ID replacing a card where it is; updates; dismissing a waiting card; holds during a dictation take (a card shown during a hold appears after it with its full countdown, a hold pauses a running countdown, no expiry while held, order kept, the first held first among its priority, a hold ending the hover) |
| `MeetingViewStateTests` | Status chips; setup complete only once both sides were heard; end-of-call cards outranking offers; budget lines never past full; saved asks becoming cards |
| `MeetingWindowTests` | Banners (the first of the list shown, most urgent first, copy naming the problem and the way out); the default tab (My thoughts while recording, Summary once stopped); clock digits; transcript lag only while behind; live status and meters; status chips with a symbol and a tone; the footer; citation chips; answer cards and their states; the answers sheet showing what is new until closed; the Ask line as a question or a skill; the skills menu filtering as you type; transcript rows (each turn opened once, deleted lines skipped, search keeping lines under their speaker, unique row IDs when a line repeats, a jump landing on the cited line, follow mode stopping when the user scrolls up and resuming at the end); marks, gaps and hidden lines read as text; uncovered topics as blank lines with an addition; action items counting the current summary; the summary edited as Markdown without the checklist; Markdown blocks; the checklist in place of an edited summary's action items; the pill read aloud |
| `NotetakerPageTests` | Meetings grouped by the local day they started on, in the calendar's time zone; lengths in minutes and hours; row lines with status and action items; status chips with the recording dot and never the danger tone; budget lines in minutes and tokens, honey near the limit and while waiting; the setup card in place of the hero until setup is complete, and its rows; search hits grouped by meeting in rank order, in place of the hero and the list; the empty state once loaded; Up next listing what is left today |

`yapnip-render <folder> [--only names] [--scale 2]` draws every page and proof in light and dark to PNG (`main.swift` lists the names) from `RenderFixture`: a temporary `HistoryStore` containing synthetic takes, meetings, dictionary entries, snippets and notes. It never launches Yapnip and never reads the user's data. In renders the pages draw stand-ins for system controls and the toolbar (`hubRenderMode`). The README's screenshots in `Assets/Screenshots` come from it.

The Notetaker adds `notetaker`, `settings-notetaker`, the `proof-notetaker-*` proofs (`empty`, `min`, `quota`, `recording`, `search`, `setup`, `setup-min`, `setup-testing`, `setup-denied`), the meeting window (`meeting-recording`, `meeting-enhanced`, `meeting-generating`, `meeting-summary`, `meeting-transcript`, `meeting-ask`, `meeting-quota`, `meeting-stopped-min`), `pill-meeting` and the cards (`card-offer`, `card-offer-mic-off`, `card-setup-nudge`, `card-consent`, `card-consent-copied`, `card-consent-undo`, `card-call-ended`, `card-call-returned`, `card-still-taking-notes`, `card-mistaken-start`, `card-slept`). They come from `NotetakerFixture` (a week of synthetic meetings with made-up titles, people such as Ana, Ben and Sam, Groq's budget lines and the setup states), `MeetingFixture` (a synthetic call about launching a recipe app between you and Ana, in each tab and state, and the meeting pill) and `CardsFixture` (each card's panel at its own size over a desktop slice, countdowns part way through), all in `Tools/utter-render/Fixtures`. Nothing comes from the running app or a real meeting, and no render touches an audio device.
---

## 12. Module boundaries

| Module | Files (section) | Depends on |
|---|---|---|
| Shared | 2.1 | nothing |
| Hotkey | 2.2 | Shared |
| Audio | 2.3 | Shared |
| Groq and pipeline | 2.4, `yapnip-cli` | Shared, Audio (`AudioCodec`, `VoiceActivityDetector`, `SilenceTrimmer`, `ChunkPlanner`), Persistence (`EnvFile`, `AppPaths`); the history store uses `TakeCounts`, `LocalDay` and `LearnSample` of 2.9 |
| Insights, learning and Scratchpad | 2.9 | Shared, `HistoryStore`, Text (`TextTools`, `Phonetic`, `FaithfulnessGuard`, `RulesPass.finalPass`), `PromptBuilder`, `QuotaTracker`, `GroqClient.map`, `withDeadline`, Persistence (`AppPaths`, `LexiconStore`) |
| Insertion and context | 2.5 | Shared, `StyleResolver` |
| UI | 2.6 | Shared, `AppModel`, `AppActions`, Persistence (`SettingsStore`, `LexiconStore`, `LexiconImport`, `SnippetImport`, `LaunchAtLogin`; the Keychain only through `AppActions`), `HistoryStore`, Insights, learning and Scratchpad (2.9), Hotkey (`Permissions`), Hub UI; the Hub screens read `HistoryStore`, `LexiconStore` and `ScratchpadStore` and pass values to UtterUI |
| Hub UI (UtterUI) | 2.10 | Shared, Insights types (`HomeSnapshot`, `InsightsReport`, `TakeSummary`, `Heatmap`), learning and Scratchpad value types, `QuotaSummary`, `QuotaLimits`, `WordDiff`, `RulesPass` (the snippet preview), `CommonWords` |
| Persistence | 2.7 | Shared |
| Notetaker core (`UtterCore/Meeting`) | 2.11, 14 | Shared (`ChatService`, `TranscriptionService`, `ChatRequest`, `WhisperModel`, `GroqError`, `NotetakerSettings`), Audio (`VoiceActivityDetector`, `AudioCodec`), `QuotaTracker` (the Whisper hour and the chat day, read through `WhisperBudget` and `LLMScheduler`), Text (`TextTools`, `CommonWords`), Persistence (`AppPaths`, `MeetingFiles`); Foundation, AVFoundation for file IO only, SQLite3 and Synchronization |
| Notetaker app (`UtterApp/Meeting`) | 2.11, 14 | Notetaker core, Shared, UtterUI's meeting views (the card panel); Speech (local transcription), Core Audio, AudioToolbox, AVFoundation (the microphone and its permission), ApplicationServices (Accessibility), AppKit, `os` and the private symbols of 0.1 |
| Notetaker UI (`UtterUI/Meeting`, `UtterUI/Pages/Notetaker*`, `SettingsNotetakerPane`) | 2.10, 2.11, 14.16 | Shared and the Notetaker core's value types (`MeetingRecord`, `TranscriptItem`, `MeetingSearchHit`, `SummaryParts` and the like); SwiftUI, CoreGraphics, Observation |
| App coordinator | 2.8 | everything |

- Modules talk to each other only through the shared types, the service protocols of 3.1 and the public entry points of each module. The coordinator is the one place that wires concrete services together.
- `UtterCore` is pure Swift with no AppKit, so the gesture machine, DSP, text rules, prompts, pipeline, quota and history are unit-tested directly; tests replace Groq, the recorder and the inserter with stubs (`Tests/UtterCoreTests/Support`).
- The UI reads `AppModel`, edits settings, the dictionary and snippets through their stores, and asks for everything else (dictation, retries, the Groq key, permissions) through `AppActions`.
- `UtterUI` never imports `UtterApp` and never holds a store: a page gets values and closures, and its screen in `UtterApp/Hub/Screens` does the reading and writing.
- The Notetaker keeps the same split. `UtterCore/Meeting` is pure Foundation, AVFoundation file IO, SQLite3 and Synchronization: it never captures audio, never touches Core Audio, TCC or Accessibility, and never logs. Its deciders (`CallDetector`, `MeetingSafety`, `MeetingChunker`, `WhisperBudget`, `TrackAligner`) are values fed with readings and times; its engines (`MeetingTranscriber`, `NoteEnhancer`, `SummaryEngine`, `AskEngine`) are actors that take protocols (`TranscriptionService`, `ChatService`, `TranscriptStore`, `NotesStore`, `LLMJobStore`, `LLMScheduling`, `MeetingClock`, `LocalTranscriber`), so tests run them with stubs, a manual clock and an in-memory store.
- `UtterApp/Meeting` owns everything that touches the system: the Core Audio tap, the aggregate device and HAL listeners, the microphone, TCC, Accessibility and window reads for detection, the panels and windows, and the meeting logs (13). It turns what it reads into the core's value types at once.
- `UtterUI`'s meeting views take values and closures only: they never read a store, the audio or Groq. The card queue (`MeetingCardQueue`) is a value there too.
- Meeting chat goes only through `LLMScheduler`, which refuses every model but `openai/gpt-oss-20b` and `openai/gpt-oss-120b`, and `MeetingTranscriber` sends cloud audio only through `WhisperBudget` (14.9, 14.10, 14.14).
- Copied or adapted MIT code is marked with a header comment and listed in `THIRD_PARTY_NOTICES.md`; GPL code is never copied.

---

## 13. Privacy and logging rules

- **Sent to Groq.** Dictation sends trimmed audio with the Whisper prompt (dictionary terms and previous chunk's tail), then rules-cleaned text with the style fragment and glossary. Command Mode adds the selection and instruction. Cloud meeting chunks send trimmed audio from either track, including other people's voices, with dictionary terms, the track's previous text, the title and renamed speakers. Meeting text goes to the GPT-OSS models for summaries, enhanced notes and Ask even when speech recognition runs locally (14.18).
- **Sent only on a click**: Scratchpad Polish sends the note and its glossary terms (9.13). A question, a skill, What did I miss? or Suggest questions in a meeting's Ask bar sends the question with the meeting text 14.13 lists (14.18).
- **Local context.** Caret context, browser addresses and window titles stay on the Mac. A URL in content such as a selection or a note can still be part of a request. Yapnip does not take screenshots or upload its history database, settings or diagnostics. Teach Yapnip mines history locally. Call detection never stores, logs or sends the page or window data it reads (14.18).
- **Recording controls.** Yapnip blocks dictation in password fields and denylisted apps. Meeting recording starts only after the user accepts an offer or starts notes manually (14.1, 14.18).
- **Logging**: `os.Logger(subsystem: AppIdentity.bundleID, category: ...)`. Log stage timings, statuses, reasons, HTTP status codes, rate-limit numbers and counts with `privacy: .public`. Never log the key, the `Authorization` header, transcripts, LLM output, selections, caret text, window titles, URLs or key codes. `GroqError` descriptions never include request data. Meeting code logs bundle IDs, end rules, counts, timings, statuses, OSStatus and error codes only: never meeting titles, speaker or attendee names, My thoughts, summaries, action items, transcript text, Ask questions or answers, page text, URLs or device names. UtterCore's meeting code does not log (14.18).
- **Files**: Application Support directory 0700, files 0600, including `learned.json`, the Scratchpad notes and the `Meetings` folder (each meeting folder 0700; `meetings.sqlite`, the tracks and `diagnostics.json` 0600; 14.15). History never leaves the Mac; of a meeting, only what the first two rules list is sent (14.18). Wispr Flow's database is only read, and no Wispr Flow file is written, its WAL and shared-memory index included (9.6, 9.12).
- **Microphones**: device names stay in `AppModel` and Settings and are never logged with dictation or meeting data; meeting diagnostics keep no device names or UIDs (14.7, 14.18).
- **Renders and screenshots**: `yapnip-render` and `Assets/Screenshots` use synthetic text, names and dictionary terms only; the Notetaker renders, fixtures and tests use made-up meetings, people and topics (14.18).
- **Groq retention**: Groq's own data controls apply; Settings links to them, and the Notetaker setup card says how to turn on Zero Data Retention in the Groq console (14.18).

---

## 14. Notetaker

The Notetaker takes notes in calls. It records the microphone and the Mac's sound output on two aligned tracks, prefers local transcription with Whisper fallback, and stores the results on the Mac, including the transcript, the user's own notes (My thoughts), and what Groq's gpt-oss models write from them (a summary with checked action items, enhanced notes, answers). It offers to take notes when a call starts, offers to stop when the call ends, and records nothing before the user starts it.

- **Tracks.** `Track.me`, shown as "You": the microphone. `Track.them`, shown as "Them": the system audio tap, which carries the other side of the call. Each track has its own file, VAD, chunker and transcription order. A line's speaker is its track until the user renames the speaker (`MeetingStore.renameSpeaker`, "Ana").
- **Meeting time.** Both tracks share one 16 kHz timeline (`MeetingTimeline`): sample `i` is at `i / 16` ms. A pause adds nothing to it (14.7), so meeting time is recorded time. Lines, marks, chunks, citations, line stamps and action items carry meeting time in milliseconds; the UI shows it as "12:31", or "1:02:05" past an hour.
- **States** (`MeetingState`). `recording` and `paused` are live (`isLive`). After Stop a meeting is `transcribing` while chunks are pending, then `summarizing`, then `ready`. `interrupted`: Yapnip stopped while it recorded (a crash, a forced quit, a power loss; 14.7). `failed`: no summary could be read and none exists from before (14.12).
- **Code.** Pure decisions, engines and the store in `UtterCore/Meeting` (`Detect`, `Capture`, `Transcript`, `Notes`, `Store`, and `MeetingTypes.swift`, `MeetingInterfaces.swift`, `MeetingTextTools.swift`); capture, detection, the card panel and the coordinator in `UtterApp/Meeting`; the views in `UtterUI/Meeting` and `UtterUI/Pages/Notetaker`; the prompts in `UtterCore/Resources/Prompts/meeting`. Section 2.11 lists the files.
- **Seams** (`MeetingInterfaces.swift`). `TranscriptStore`, `NotesStore` and `LLMJobStore` (together `MeetingStoring`; `MeetingStore` implements all three), `LLMScheduling` (`LLMScheduler`), `MeetingClock` (`SystemMeetingClock`; `ManualMeetingClock` drives tests), `LocalTranscriber` (`AppleSpeechTranscriber` in UtterApp, nil in the CLI), `MeetingPCMReader` and `MeetingPrompts`. The engines take these, so tests run on a temporary store, a manual clock and stubbed Groq services.
- **Wiring.** `MeetingCoordinator` (`@MainActor`, with the extensions `+Start`, `+Stop`, `+Cards`, `+Detect` and `+Recovery`) owns the live meeting, the detector, the safety stops and the cards. `MeetingPipeline` connects the recorder, the chunkers, the transcriber and the engines; `MeetingModel` (`@MainActor @Observable`) builds the values the views draw. One `MeetingStore`, `LLMScheduler`, `MeetingTranscriber`, `SummaryEngine`, `NoteEnhancer` and `AskEngine` are created at launch and shared, so backlogs resume without a meeting and every meeting call counts against the same per-model budgets.
- **Settings.** `Settings.notetaker` (`NotetakerSettings`, 9.2). Each field is named where it acts; Settings > Notetaker shows them (14.16).

### 14.1 Starting and stopping notes: entry points, the chord, voice commands, one start path

Every start goes through one call, `MeetingCoordinator.start(source:app:)`, and names its `MeetingStartSource`:

| Source | Entry point | Opens the meeting window | Consent Undo |
|---|---|---|---|
| `menu` | Start notes in the menu bar menu | yes | no |
| `hub` | Start notes on the Notetaker page (14.16) | yes | no |
| `shortcut` | The meeting chord, Control-Option-M | no | yes |
| `voice` | "Yapnip, start notes" | no | yes |
| `detected` | Take notes on an offer card (14.2) | no | no |
| `calendar` | Start notes on the Up next card (14.17) | yes | no |

`MeetingStartSource.opensWindow` and `offersUndo` give the last two columns. A start that leaves the window closed keeps the call app in front; the meeting pill opens the window on a click.

The start path:

1. A meeting is already live: nothing starts. A voice start shows the pill notice "Already taking notes".
2. Setup is incomplete (14.3; it can have changed since an offer showed): the Hub opens at `.notetaker(nil)` on the setup card and nothing records.
3. Otherwise: the `MeetingRecord` is created (state `recording`, its source, and the call app for a detected start), then the meeting folder (`MeetingFiles.ensureFolder`), the recorder (14.7) and the pipeline (14.9). `CallDetector` gets `meetingStarted(bound:)`, which withdraws every open offer and the nudge (14.2), and `MeetingSafety` gets `started`, which resets its clocks (14.4).
4. The consent card shows, or the consent banner when Remind me every time is off (14.3).
5. The pill becomes the meeting pill (14.16). The window opens only for `menu`, `hub` and `calendar` starts.

Nothing records before one of these starts: an offer that runs out starts nothing, and no rule starts a meeting.

- **The chord.** `GestureConfig.toggleMeeting`, from `NotetakerSettings.shortcut` (default `KeyChord.toggleMeetingDefault`, Control-Option-M); nil when `shortcutEnabled` is off and while a shortcut recorder listens (`chordsPaused`). `GestureMachine` matches it like the paste last chord (4.1): in idle, dead and tap pending only (a pending tap gets `releaseMic` first), swallowing the key-down, its repeats and its key-up, and emits `GestureAction.toggleMeeting`. In armed and holding the Control press has already cancelled the take (dead), so the chord still toggles; a key-down that reaches holding cancels the take as any key does, and in locked the chord passes through. `DictationCoordinator` hands the action to `MeetingCoordinator.toggle(source: .shortcut)`: start when no meeting is live, stop otherwise. Settings refuses a meeting chord that another Yapnip chord uses (paste last, copy last, undo cleanup, the new note shortcut), Command alone or with Shift, and the chords macOS keeps (10.6); the other recorders refuse the meeting chord ("already starts and stops notes").
- **Voice commands** (`VoiceCommand.match`, `MeetingVoiceCommand`). Run on a take's whole transcript before the rules pass, in dictation and Command Mode (`DictationCoordinator+Process`). The text is lowercased and every punctuation mark, symbol and run of whitespace splits words; an optional leading name (`yapnip` or `yap nip`, with `utter`, `otter` and `udder` kept for compatibility), then exactly one phrase: `start notes` or `start taking notes` (`startNotes`), `stop notes` or `stop taking notes` (`stopNotes`). "Take notes" alone, a second name, and anything before or after the phrase are ordinary dictation ("Start notes on the garden plan"). A matched take inserts nothing, makes no cleanup call and leaves no history row. Start while recording shows "Already taking notes" and stop while idle "Not taking notes" on the pill.
- **Stop.** From the meeting window, the pill's menu, the menu bar, the chord, "Yapnip, stop notes", Stop now or the expiry of Call ended? and Still taking notes?, the length cap, sleep and quit (14.4). The recorder pads both tracks to the stop time and closes its files (14.7), the chunkers flush (14.9), `CallDetector` gets `meetingStopped`, and the Call ended and Still taking notes cards close. The meeting stays `transcribing` until its last chunk settles; `SummaryEngine.finish` then writes the summary (14.12). Summarize now writes one at once from the transcript so far.
- **Pause and mute.** Pause stops both tracks: nothing is written while paused, recorded time and the safety clocks stop, and a `paused` mark goes on the timeline; Resume continues at the pause position, and audio captured while paused is never kept. Mute my mic writes silence on You (a `mic_muted` mark when it ends) while Them keeps recording. Both are in the meeting window's toolbar and the pill's menu.
- **Dictation while notes run.** Every take, meeting or not, reports `dictation(started:)` with its key-down host time when it begins or locks, and `dictation(ended:)` when it stops (plus 300 ms), is cancelled or is discarded as a tap. While a meeting records, the span is a `dictated` mark on You: the file keeps the audio, both local and cloud meeting transcription read it as silence (`MeetingPCMReader.read(silenced:)`, `MeetingChunker.plan`) and its frames are never voiced, so a dictated sentence never enters the transcript. Them keeps recording. The first take during a meeting shows the pill notice "Your dictation is heard in the call if you're unmuted" once. Cards wait during every take (14.5).
- **Quit.** Quitting first saves open My thoughts drafts, waiting at most 2 s. A failed save or timeout leaves Yapnip open with the drafts intact and a notice. Once drafts are saved, quitting stops notes with a separate 2 s wait; whatever reached disk is transcribed at the next launch (14.7).

### 14.2 Call detection: signals, mapping, call signs, offer tests (mic, mic and sound, mic off), once per call

When the user joins a call, an offer appears once for that call, never for dictation, a voice memo or a voice message, and nothing records without a click. `CallDetector` (UtterCore, pure) decides; `MeetingCoordinator+Detect` feeds it on the main actor and acts on its events.

Signals:

| Signal | Source | When |
|---|---|---|
| Processes using audio | `CallMonitor`: the HAL's `kAudioHardwarePropertyProcessObjectList`, and per process `kAudioProcessPropertyPID`, `BundleID`, `IsRunningInput` and `IsRunningOutput` (read-only HAL properties: no permission, no prompt) | Listeners on the list and on every listed process's two running properties, re-registered whenever the list changes (the list listener alone misses a process that opens the mic later); a 10 s poll (1 s leeway) sends a snapshot when the list changed; changes within 100 ms make one `AudioProcessSnapshot` |
| Process identity | `proc_pidpath`: the outermost `.app` in the path is `enclosingAppBundleID` when it differs from the process's own (`MeetingAppCatalog.outermostApp(inPath:)`), the last component is `processName`. A process outside any app (WebKit's GPU and WebContent services) gets the app of its responsible process from `responsibility_get_pid_responsible_for_pid` (private, looked up once with `dlsym`, skipped when missing) | Once per PID |
| Running apps | `NSWorkspace.runningApplications`: bundle IDs and localized names (a Safari web app's name is the site's) | With every snapshot |
| Frontmost app | `NSWorkspace.didActivateApplicationNotification`, and the frontmost app at launch | Events |
| Browser page | `CallProbe.page(of:)` (below) | When `probe` asks |
| Meeting window | `CallProbe.meetingWindow(of:)` (below) | When `probeWindow` asks |
| Voice | The recorder's VAD, the last voiced time per track | At most once a second per track, while recording |
| Policy | `CallDetector.Policy`: settings, current setup, and whether consent and Test both sides were previously completed (`MeetingAppStart.setupDoneBefore`) | Settings or permission changes |
| Sleep and wake | `MeetingSleepMonitor`, using `IORegisterForSystemPower` on the main run loop; `NSWorkspace.willSleepNotification` and `didWakeNotification` if registration fails | `sleep(at:)` before sleep, `wake(at:)` before a fresh wake snapshot. The power observer waits for the recorder's stop and flush, up to 2 s, before acknowledging sleep |

`CallMonitor` (UtterApp, queue `utter.meeting.calls`) drops Yapnip's own process by PID, by bundle ID and by enclosing app, so dictation never looks like a call; `MeetingAppCatalog.owners` ignores it as well. `start()` is idempotent and sends a first snapshot; the monitor runs from launch, offers on or off, because manual meetings still bind and end through it. `snapshotNow()` blocks on the queue and is called only from a background task. The monitor logs only setup failures, as OSStatus codes (category `meeting.detect`).

From process to app (`MeetingAppCatalog.owners(of:running:)`, first match wins):

| Process | Owners |
|---|---|
| Yapnip itself (PID, bundle ID or enclosing app) | none |
| `com.apple.assistantd`, `com.apple.CoreSpeech`, `com.apple.cmio.ContinuityCaptureAgent`, `com.apple.voicememod`, `com.apple.VoiceMemos`, and IDs starting `com.apple.Siri` or `com.apple.SpeechRecognitionCore` | none |
| `com.apple.avconferenced`, or process name `avconferenced` | FaceTime by default, or Phone when Phone runs without FaceTime. The detector assigns it to Phone while `callservicesd` holds the mic in the same snapshot and retains the owner by PID while it supplies audio for a bound FaceTime or Phone call |
| `com.apple.TelephonyUtilities`, or process name `callservicesd` (iPhone calls through the Mac) | `com.apple.mobilephone` |
| WebKit GPU or WebContent with an enclosing app | that app (Safari, a Safari web app, or any app with a web view, which is never offered) |
| WebKit GPU or WebContent without one | Safari and every running Safari web app, sorted; none while none runs. Each is probed, and the first whose page shows a call sign takes the process for that mic run |
| IDs starting `us.zoom.` (`us.zoom.CptHost` and the other helpers) | `us.zoom.xos` |
| `org.mozilla.plugincontainer` | the enclosing app, else `org.mozilla.firefox` |
| Any other process whose enclosing app differs from its own ID (Chromium and Electron helpers) | the enclosing app, or its browser for an installed Chromium web app |
| An ID with `.helper` in it (any case, not at the start) and no enclosing app | the ID before `.helper` |
| No bundle ID | none |
| Anything else | itself, or its browser for an installed Chromium web app (`<browser>.app.<id>`) |

Apps that can be offered (`MeetingAppCatalog`), with the test each must pass (`CallDetector`, `Config` defaults):

| Kind | Bundle IDs | Offer test | Offer |
|---|---|---|---|
| Call app | `us.zoom.xos` (Zoom), `com.microsoft.teams2` and `com.microsoft.teams` (Teams), `com.apple.FaceTime`, `com.apple.mobilephone` (Phone), `com.cisco.webexmeetingsapp`, `com.webex.meetingmanager` and `Cisco-Systems.Spark` (Webex), `com.hnc.Discord`, `app.tuple.app` (Tuple), `com.tinyspeck.slackmacgap` (Slack), `net.whatsapp.WhatsApp`, `org.whispersystems.signal-desktop` (Signal), `ru.keepcoder.Telegram`, `org.telegram.desktop` and `com.tdesktop.Telegram` (Telegram) | On the mic and playing sound together for 3 s (`callHold`). The sound check filters out mic tests, voice messages and clips that only use the mic | `offer(app, micOff: false)` |
| Browser on the mic | `com.google.Chrome`, `com.google.Chrome.beta`, `company.thebrowser.Browser` (Arc), `company.thebrowser.dia` (Dia), `com.apple.Safari`, `com.apple.SafariTechnologyPreview`, `com.microsoft.edgemac`, `com.brave.Browser`, `org.mozilla.firefox`, `com.vivaldi.Vivaldi`, `com.operasoftware.Opera`, and Safari web apps (IDs starting `com.apple.Safari.WebApp.`) | On the mic 3 s with a call sign in this mic run. A later sign offers at once. Installed Chromium web apps use their browser's audio processes and count as their browser | `micOff: false` |
| Browser, mic off | the same | Frontmost, with a strong sign in its focused window during this output run and 10 s of sound begun after its last mic run (`micOffHold`). A frontmost installed web app counts as its browser | `micOff: true` |
| Zoom, mic off (`hasCallWindow`) | `us.zoom.xos` | Its meeting window seen with people during the output run and 10 s of sound begun after its last mic run | `micOff: true` |

App names use "Zoom" for Zoom and "Webex" for `com.webex.meetingmanager`. Other apps use the running app's localized name, then the catalog name, then the last part of the bundle ID. Each timing condition must hold without a break.

Call signs (`MeetingAppCatalog.callSign`): a strong sign anywhere the probe looked, or a weak sign in the focused window. URLs are read from the focused window only. The mic-off test needs `focusedStrongSign`: a strong URL, or a strong title of the focused window.

- **Strong URL:** `meet.google.com` with a meeting code path (`/abc-defg-hij`); `zoom.us` or a subdomain with `/wc`, `/wc/<meeting number>` or `/wc/join/<meeting number>`, excluding paths with a `leave` segment; `app.slack.com` with `/huddle/` in the path; `meet.jit.si` with a room path; `facetime.apple.com` with a path starting `/join`; `teams.microsoft.com`, `teams.live.com` or `teams.cloud.microsoft` with `meetup-join` or `/meet/` in the path or fragment.
- **Strong title** (the focused window's, every other window's and every tab's, trimmed): starts with `Meet \u{2013} ` or `Meet - ` (a Meet call's tab), or is exactly `Zoom Meeting` or `Zoom Webinar`.
- **Weak** (focused window only): any other page on a Teams host, `discord.com` with a path starting `/channels/`, `whereby.com`, any `webex.com` host; a title ending in `| Microsoft Teams` or containing `Zoom Meeting`, `Zoom Webinar`, `Huddle`, `Webex` or `Whereby`.
- A reading made before the current mic run began never counts. A sign seen during a mic run counts for the rest of that run, so switching tabs during the call changes nothing.

Reads (`CallProbe`, an actor; each element message has a 250 ms timeout; Accessibility elements and window numbers never leave the actor):

- `page(of:)` reads the focused window's URL (`AXWebArea` and `AXURL`, depth 12) and title, other windows' titles, and tabs' titles (`AXTabGroup` radio buttons, depth 6). Each search checks up to 600 elements. Running installed web apps add their window titles. When one is in front, its focused window supplies the URL and title. The result is `BrowserPageInfo` with `readAt`.
- `meetingWindow(of:)` matches Zoom's `AXIdentifier` prefix `zm.meeting`, titles starting `Zoom Meeting` or `Zoom Webinar`, and its floating video window while sharing. When `CallDetector.needsPeople(bundleID:)` asks, it reads video tiles using the audio status or active speaker labels in 10 languages (depth 14, 1,500 elements). Minimized windows count as present, as do previously seen meeting windows in the same process whose numbers the window server still reports. `_AXUIElementGetWindow` is looked up at runtime. The window server is queried only when numbers are known.
- Nil means no permission or no answer, never "gone"; the coordinator feeds only non-nil readings, at most one read per app in flight, and takes the time of a window read before it starts. Without Accessibility permission browsers are never offered and rule D never fires, while call apps are still offered and rules A to C still end calls.

When the detector asks for reads (`probe`, `probeWindow`), only while the answer can change an offer, a binding or an end:

- A browser or Safari web app on the mic with no call sign yet is checked immediately. The next waits are 5, 10, 20 and 40 s, then 60 s. Moving the browser to the front resets the delay to 5 s after its last read. A browser with a known offered or answered meeting is also checked once at the start of a later mic run for a different meeting.
- A frontmost browser with its mic off and sound begun after the last mic run is checked every 10 s until a strong sign appears, up to six times per output run.
- Zoom with its mic off and sound begun after the last mic run is checked every 10 s for its meeting window, up to six times per output run.
- A meeting bound to Zoom: `probeWindow` every 5 s (`windowProbeInterval`), for rule D (14.4).
- After a stop under rule D, Zoom still on the mic is checked every 10 s (`windowRecheckInterval`). A window seen with people can start a new offer. Zoom whose call was already offered or answered also gets up to three reads 5 s apart after its mic run to see the window go away and then return with people on the next mic run.

Once per call:

- Offers require `offerWhenCallStarts`, an app outside `neverOfferBundleIDs`, and setup that is currently or was previously complete. Before the first completed setup, the same call test gives the one-time nudge (`setupNudgeShown`). Offers wait while notes run.
- An unanswered offer or nudge is withdrawn (`withdraw`) after its app is off the mic 4 s (`withdrawAfter`; off the mic and the output for a mic-off offer). The first withdrawal in a call lets the app be offered once more; the second ends offers for it until a new call.
- An answer or dismissal ends offers for the app in this call (`answered`). Never offer also adds the app to the never list. When an offer expires (`Answer.expired`), a later mic or output run lasting 3 s can bring it back once, for example when sound begins after a lobby.
- A new call can follow 120 s off the mic (`newCallAfter`, off the mic and output for a mic-off offer), 30 s off both (`newCallAfterIdle`), a different meeting on the page, or a Zoom window seen gone after one mic run and back with people during the next. Browser meeting identities are compared as in-memory hashes.
- Offers turned off, or the app put on the never list, withdraw its open offer.
- Notes start from any source: every open offer and the nudge are withdrawn, and their apps count as offered in their current call.
- When notes stop, the bound app and other detected calls that began before the notes count as offered. A call begun during the notes can be offered on Stop. After Stop, an offered call resets after 15 s off the mic (`newCallAfterStop`, off the mic and output for a mic-off call).
- `startFailed(bundleID:at:)` releases a failed or cancelled start so its call can be offered again.

Notes started without an app can bind to a call that passes an offer test independent of offer settings. They prefer a call that began after the start or up to 60 s before it (`recentCallLead`). Starting 30 s into the note (`staleBindDelay`), an older call can also bind. The frontmost app wins within each group, with bundle ID breaking ties. If the call began more than 5 min into the note (`lateCallAfter`), Call ended? waits for an answer (`callEndedCountsDown`, 14.4).

`CallDetector.handle(_:)` takes timestamped inputs (`snapshot`, `frontmost`, `page`, `callWindow`, `voiced`, `meetingStarted`, `meetingStopped`, `startFailed`, `answered`, `keepGoing`, `sleep`, `wake`, `policy`, `tick`) and returns `Output(events:nextDeadline:)`. The coordinator sends `tick` at `nextDeadline` and can query `needsPeople(bundleID:)`, `isInCall(bundleID:)` and `callEndedCountsDown`. Events are `offer`, `nudge`, `withdraw`, `probe`, `probeWindow`, `bind`, `callEnded` and `callBack`. The `meeting.detect` log records the bundle ID, mic-off status and number of mic holders on offers, and the bundle ID and end rule on end events.

### 14.3 Consent: setup gate, consent card, message, banner

- **Setup gate.** Notes start only after setup (`NotetakerSetupState.isComplete`, the coordinator's `setupComplete`): System Audio Recording allowed, the microphone allowed, "I'll tell people when I take notes" checked (`consentAcknowledged`), and Test both sides passed once (`bothSidesVerifiedAt`; 14.6). The Notetaker page shows the setup card in place of its hero until then (14.16), with the line "Recording laws differ by place. In many places everyone on the call has to agree." A start before setup opens that card (14.1); a call before setup was ever completed gets the one-time setup nudge (14.2). If a permission is lost after setup, calls are still offered and Take notes reopens setup.
- **Consent card** (`MeetingCardKind.consent(message:canUndo:copied:)`), on every start while Remind me every time is on (`remindEveryTime`, default on): "Notes are on", "Let everyone know you're taking notes.", the message in a quote box, then Copy message (primary), Got it, and Undo for `shortcut` and `voice` starts during their first 15 s. Copy message puts `consentMessage` on the pasteboard and the button reads "Copied"; the card closes 3 s later, which counts as Got it. The card has no countdown otherwise. Undo stops the meeting and deletes it, row and folder.
- **Banner.** With Remind me every time off, the meeting window shows the consent banner (`MeetingBanner.consent`) for the first minute: "Let everyone know you're taking notes." with the quoted message, Copy message and Got it.
- **Message.** `consentMessage`, default "Heads up: I'm using Yapnip to take notes on this call. Tell me if you'd rather I didn't.", edited in Settings > Notetaker. Yapnip never sends it: the user pastes it into the call's chat.

### 14.4 Automatic stops and the end of a call: rules A to D, callBack, Keep going, silence, cap, sleep

When the call a meeting is bound to seems over, `CallDetector` emits `callEnded(app, rule)` and the Call ended? card normally counts down 30 s before Stop. If the call began more than 5 min after notes started, the card waits for an answer. Nothing ends a meeting during a muted stretch while the call goes on. Times count from the binding (or the start), never earlier:

| Rule | `EndRule` | Holds when |
|---|---|---|
| A | `quiet` | The bound app is off the mic 4 s (`quietOffMic`), and nothing was voiced on either track for the last 30 s (`quietSilence`) |
| B | `closed` | The bound app is off the mic and off the output 15 s (`closedAfter`) |
| C | `away` | The bound app is off the mic 5 min (`awayOffMic`), and nothing was voiced on the Them track for the last 60 s (`awayThemSilence`), whatever the You track hears or the Mac plays |
| D | `windowGone` | Zoom only (`hasCallWindow`): its meeting window, once seen with people during this meeting, is gone: gone readings at least 8 s apart (`windowGoneAfter`) with no present reading between them, the newest at most 10 s old (`windowReadingMaxAge`), even while Zoom holds the mic |

- **Per-track voice.** Rule A counts voice on either track and rule C only Them (`voiced(track, at:)`). A muted listener in a live call hears the others on Them, so C stays quiet; talk in the room after a call is on You only, so C still ends it. A browser tab that keeps playing speech after a call keeps notes running until it stops (then A or B) or until the length cap.
- **Mic first.** Rules A and C apply only once the bound app was on the mic during this meeting: a call bound with the mic off ends by B or D. The bound app on the mic with its window present and the user muted ends nothing; only the silence stop can.
- **Order.** When several rules hold, the event carries the first of D, B, C, A, for the log.
- **callBack.** Once no end rule holds, a visible Call ended? card becomes Back in {App} (14.5), and a queued card closes. A rule that holds again restores Call ended?. A clears on voice since the card appeared or return to the mic, B on mic or output, C on mic or Them voice, and D when the window reappears.
- **Keep going on Call ended?** sends `keepGoing`: no Call ended? card for 10 min (`keepGoingSnooze`). After that, rules A and B also wait until the app uses the mic or output again, C waits for the mic, and D waits until the window is seen present.
- **Stop now** on Call ended?, or its expiry, stops notes.

Stops that need no call app (`MeetingSafety`, pure, for every meeting; they count recorded time only, so a pause stops their clocks):

- **Silence.** No voiced audio on either track for `stopAfterSilenceMinutes` (default 15; choices 10, 15, 30, 60) gives `stillTakingNotes(silentMinutes:)`: the Still taking notes? card with a 30 s countdown, then Stop. Keep going snoozes it for 10 min of recorded time; after that it comes again once both the snooze and the silence limit since the last voice have passed. The coordinator closes the card when voice arrives while it shows.
- **Length cap.** `lengthCapMinutes` (default 120; choices 30, 60, 120, 180, 240) of recorded time. Five minutes before, `capWarning(minutesLeft:)`: the meeting window's banner "Notes stop in 5 min." and a pill notice, with Keep going, which adds 60 min (`extendCap`). At the cap, `capReached`: notes stop and everything is kept. A cap lowered past its warning warns at once with the minutes left; a settings change during a meeting (`config`) keeps the extensions.
- **Started by mistake.** At Stop, `MeetingSafety.isMistakenStart(voicedMs:words:)`: under 30 s voiced on both tracks together, or under 20 words when the transcript completed within 2 min of the stop (`words` is nil otherwise). The Started by mistake? card offers Keep and Discard (which deletes the meeting); 30 s, then Keep.
- **Sleep.** `MeetingSleepMonitor` receives the system's sleep notification and waits up to 2 s for notes to stop and flush before acknowledging it. If power registration fails, workspace notifications still request the stop but cannot hold sleep for the flush. The detector records the sleep time before its first fresh wake snapshot. The 60 s wake card offers Resume and Done. Done comes first if the bound call has ended. Resume creates a new recorder session in the same note at the end of its files (`resumeAtSample`), writes a `resumed` mark, and continues the recorded time, cap, silence clock and total voiced time. Expiry acts as Done, and a live call can be offered again.
- **Quit.** Notes stop before the app terminates (14.1).

### 14.5 Cards: kinds, copy, priority, countdowns, waiting during a dictation take

The Notetaker asks through cards at the top right of the screen, one at a time. `MeetingCardCopy` holds the words, `countdown(for:)` and `expiry(for:)`; the buttons are listed primary first.

| Card (`MeetingCardKind`) | Title | Message | Buttons (`MeetingCardAction`) | Countdown, then | Priority |
|---|---|---|---|---|---|
| `offer(app, micOff: false)` | Take notes? | {App} is using your mic. | Take notes (`start`), Not this call (`notThisCall`), Never offer for {App} (`neverOffer`) | 12 s, expired | 4 |
| `offer(app, micOff: true)` | Take notes? | You're in a call in {App} with your mic off. | As above | 12 s, expired | 4 |
| `setupNudge(app)` | Yapnip can take notes in calls | Set up Notetaker once, then start notes from here. | Set up (`setUp`), Not now (`notNow`) | 12 s, Not now | 1 |
| `consent(message, canUndo, copied)` | Notes are on | Let everyone know you're taking notes. (the message below it) | Copy message (`copyMessage`), Got it (`gotIt`), Undo (`undoStart`, when available) | Closes 3 s after Copy message, as Got it | 5 |
| `callEnded(app, countsDown)` | Call ended? | Stopping notes in {n} s. When there is no countdown, The call in {App} seems to be over. | Stop now (`stopNow`), Keep going (`keepGoing`) | 30 s, Stop now, or waits for an answer | 6 |
| `callReturned(app)` | Back in {App} | Same call, or a new one? | Same call (`sameCall`), New note (`newNote`) | 30 s, Same call | 6 |
| `stillTakingNotes(silentMinutes)` | Still taking notes? | No one has spoken for {m} min. Stopping in {n} s. | Stop now, Keep going | 30 s, Stop now | 6 |
| `mistakenStart` | Started by mistake? | These notes have almost nothing in them. | Keep (`keep`), Discard (`discard`) | 30 s, Keep | 3 |
| `sleptStopped(meetingTitle, callEnded)` | Notes stopped when your Mac slept | {Title} is saved. Resume in the same note? Or, The call has ended. | Resume (`resume`), Done (`done`). Done first when the call has ended | 60 s, Done | 2 |

Countdown seconds round up, so a card never reads "0 s" while it shows. A countdown that runs out reports `expired`, which `expiry(for:)` turns into the action in the table.

What the buttons do (`MeetingCoordinator+Cards`):

- **Offer.** Take notes sends `answered(.took)`, suspends the other offers until the start resolves, and starts from the detected app (14.1). A failed start sends `startFailed` and can restore the offers. Not this call sends `answered(.notThisCall)`, Never offer records `answered(.never)` and adds the app to `neverOfferBundleIDs`, and an expired offer sends `answered(.expired)`.
- **Setup nudge.** Showing it sets `setupNudgeShown`. Set up opens the Hub at `.notetaker(nil)`; Not now does nothing more.
- **Consent.** 14.3. Copy message is the one action reported while its card stays up: the coordinator copies the message and updates the card to `copied: true`.
- **Call ended?** Keep going sends the detector `keepGoing`; Stop now or the expiry stops. **Still taking notes?** Keep going sends `MeetingSafety` `keepGoing`; Stop now or the expiry stops.
- **Back in {App}.** Same call or expiry continues recording the current note. New note stops it and starts a separate one bound to the app, with the consent card.
- **Started by mistake?** Keep or expiry keeps the note. Discard asks for confirmation before deleting the note, transcript, summary, answers and audio. A stop after a sleep resume uses the whole meeting's voiced time when deciding whether to show the card. On the wake card, Resume continues the saved note, while Done or expiry leaves it stopped.

The queue (`MeetingCardQueue`, UtterUI, a pure value):

- One card shows, the highest priority first. A card of higher priority than the visible one takes its place, and the replaced card waits with its countdown where it stopped; a card of equal or lower priority waits its turn, in arrival order within a priority.
- Only the visible card's countdown runs. Hover and a dictation take pause it. With VoiceOver running, the offer countdown pauses and Call ended?, Back in {App} and Still taking notes? get twice the usual decision time. A card without a countdown waits for a choice.
- Showing a card with the ID of a shown or waiting card replaces it where it stands; `update(_:)` keeps its countdown. Dismissing a waiting card leaves the visible one.
- **Waiting during a dictation take** (`hold`): while a take listens nothing shows, no countdown runs and nothing expires; new cards wait by priority. When the take ends the highest card shows with its countdown where it stopped; a card that arrived during the hold starts with its full countdown. A hold ends the hover.

The panel (`MeetingCardController`, `@MainActor`, UtterApp/Meeting/Detect):

- A non-activating panel built like the pill's (10.1): level `.statusBar`, on every Space, beside full-screen apps, `sharingType = .none` so screen shares never show it, never key; the buttons work on the first click without activating Yapnip. It sits at the top right of the screen with the mouse, 12 pt below the menu bar and from the edge, chosen when the panel appears so following cards never jump between screens.
- Countdowns use `SuspendingClock`, which excludes time asleep, and redraw every 100 ms. A tracking area on the card pauses them on hover. The panel observes VoiceOver and posts a high-priority accessibility announcement for each newly visible card.
- `dictationListening` is the hold. The coordinator sets it for every take, meeting or not: true when a take begins or locks, false when it stops, is cancelled or is discarded as a tap.
- `onAction(id, action)` arrives after the card has closed, except for Copy message. `show` fills in a missing countdown from the card's kind.

`MeetingCardView` (UtterUI) draws a card: the call app's icon with the Notetaker mark, or a Notetaker tile; the title and message; the buttons, primary first; the countdown bar. The consent card shows the message Copy message puts on the pasteboard and draws no bar. The renders are the `card-*` names (11.6).

### 14.6 Capture: system audio tap, permission, microphone, setup test, meeting VAD threshold

Two sources feed the recorder (14.7). Each passes samples from a real-time IO thread through a preallocated 10 s mono Float `MonoRing` at the source's rate. The ring tracks the host time of its oldest unread sample and the loudest sample since the last drain. The IO side holds a `Mutex` for one copy. When the ring fills, it overwrites its oldest audio and advances its host time. Loss of 300 ms or more produces a gap mark.

- **System audio tap** (`SystemAudioTap`). One mono global tap, `CATapDescription(monoGlobalTapButExcludeProcesses:)`, of everything the Mac plays except Yapnip (its process object and its bundle ID) and the media players in `excludedBundleIDs` (`com.apple.Music`, `com.spotify.client`, `com.apple.podcasts`, `com.apple.TV`), so background music is not the call; a process left out by bundle ID stays out across its relaunches. The tap is named "Yapnip Meeting", private, never muted (`muteBehavior = .unmuted`: a muted tap makes coreaudiod duck the call) and restores across process restarts (`isProcessRestoreEnabled`). It is read through a private aggregate device ("Yapnip Meeting", a fresh UID `AppIdentity.bundleID` + `.meeting.` + a UUID per build) whose main and only sub-device is the default output, which clocks it: buffers keep coming, as zeros, while nothing plays, so the track never stalls. Not stacked, tap auto-start off, drift compensation on. An IOProc on the HAL's real-time thread copies the last buffer whose channels match the tap into the ring; the aggregate's nominal rate is trusted over the tap's (a Bluetooth headset in hands-free mode runs at 16 kHz). Changes of the default output, the system output, the aggregate's rate and the tap's format are coalesced into one rebuild 300 ms after the last (listeners on `utter.meeting.tap.listeners`); device IDs are never pinned. `build(excludingUtter: false)` makes the variant Test both sides uses, which hears Yapnip's own chime. Logs category `meeting.tap`, step names and OSStatus codes only.
- **Silent denial.** Without System Audio Recording the tap delivers exact zeros while every Core Audio call returns `noErr`. Status therefore comes from TCC (below), and the zero watchdog confirms it by hearing something.
- **Zero watchdog** (`CaptureRules.ZeroWatchdog`). Exact zeros for 20 s while another process plays trigger a tap and aggregate-device rebuild. Subsequent rebuilds wait 60 s, then 120 s each. A rebuild counts as deaf when another 20 s of playing brings only zeros. After two deaf rebuilds, system audio becomes `.silent`. If System Audio Recording is known to be granted, the silent verdict also waits for five minutes of zeros. The microphone keeps recording, and sound after the verdict clears it.
- **Permission** (`AudioCapturePermission`). System Audio Recording, in System Settings under Privacy & Security > Screen & System Audio Recording > System Audio Recording Only (TCC service `kTCCServiceAudioCapture`). `status()` reads TCC's private `TCCAccessPreflight` through `dlopen` and `dlsym` (0 granted, 1 denied, 2 not asked; unknown when the call is missing) and never prompts. `request()` runs only from Turn on, on the setup card or the System Audio Recording row of Settings > Notetaker (the same setup action), never at launch, in tests or in yapnip-cli: `TCCAccessRequest`, or without it a one-second probe tap, whose first start makes macOS ask. `openSettings()` opens `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture`, falling back to `com.apple.preference.security?Privacy_AudioCapture` and `?Privacy_ScreenCapture`. The pane may mention the screen; Yapnip records only sound. Logs category `meeting.permission`, booleans and statuses only. The microphone permission is dictation's (8.2).
- **Microphone** (`MeetingMicSource`). Its own `AVAudioEngine`, apart from dictation's, with an `AVAudioSinkNode` (buffers of about 10 ms) that averages the channels into the ring with each buffer's host time. No voice processing: the call app runs its own on the same mic. It runs at the hardware rate; the recorder resamples to 16 kHz. The device is `NotetakerSettings.microphoneUID` (Meeting microphone; nil follows the system default), and the default mic stands in while the chosen one is missing or keeps failing; `microphoneName` is shown while it is disconnected. Logs category `meeting.mic`, never device names.
- **Retries** (`CaptureRules.micRetryDelay`). A mic or a tap that fails is tried again after 1, 2 and 4 s, then every 5 s for the whole recording.
- **Output route** (`OutputRouteProbe`, HAL properties of the default output, no permission, queue `utter.meeting.route`). Where the sound goes now, for the echo hint (14.8): `CaptureRules.isHeadphones` says true for the `hdpn` data source, false for `ispk` and `espk`; otherwise true for Bluetooth unless the name says speaker, false for displays, TVs and AirPlay, and by name for the rest (headphone, headset, earphone, buds, AirPods; speaker, soundbar, sound bar, HomePod); else unknown. The device name is for the UI only and never logged.
- **Setup rows** (`NotetakerSetupStep`, in order): `systemAudio` (System Audio Recording, above), `microphone`, `consent` (14.3) and `test` (below). The setup card (14.16) shows them as numbered steps; setup is complete when all four are done (14.3).
- **Test both sides** (`AudioCapturePermission.verifyBothSides(microphoneUID:)`, the setup card's fourth row, "Plays a short sound and listens for your voice"). A 3 s probe (queue `utter.meeting.probe`) with a tap that does not leave Yapnip out, while Yapnip plays a soft 600 ms chime (660 then 880 Hz) and asks the user to say hi into the meeting mic. Any non-zero sample from the tap means system audio works; a voiced run of 0.25 s means the mic works; it ends early once both were heard. It never asks for the microphone, and builds the tap only when TCC says granted or cannot say. A pass sets `bothSidesVerifiedAt`. Logs booleans only.
- **Meeting VAD threshold.** `MeetingTrackProcessor` runs a `VoiceActivityDetector` per track at `VoiceActivityDetector.meetingAbsoluteThreshold`, -62 dBFS, where dictation uses -55: a call app's voice processing can leave the raw mic much quieter than dictation hears it. It reports `TrackVADBatch` values over 20 ms frames on the meeting timeline, levels about 15 times a second of audio (`MeetingLevelScale`, -60 to -10 dBFS), and forces frames unvoiced, levels kept, wherever they overlap a dictated or muted span, so those never count as voice. It sees exactly what is appended to the file, padding included, so its frames match what `MeetingChunker.plan` finds when it reads the file back.

### 14.7 Recording: two aligned tracks, files, diagnostics, recovery

`MeetingRecorder` (UtterApp/Meeting/Capture, queue `utter.meeting.audio`) puts both sources on one timeline. Audio reaches disk before the recorder releases frames for transcription.

- **Interface.** `init(meetingID:files:microphoneUID:systemAudio:resumeAtSample:)`; `start()` creates or reopens both files and starts the sources, mic first, then the tap, and throws only when the files cannot be created; `pause()`, `resume()`, `setMicMuted(_:)`, `dictation(started:)`, `dictation(ended:)`; `stop() async -> MeetingRecordingResult` (the timeline's length, both files padded to it and synced, the voiced time per track after dictated and muted spans, each file's length in samples). Events on `events`: `vad(TrackVADBatch)`, `mark(MeetingMark)`, `health(MeetingCaptureHealth)` (system audio status, mic state, headphones, tap rebuilds) and `recordedMs`; levels on `levels`.
- **Writing.** Every 20 ms the recorder drains the rings, resamples to 16 kHz Int16 and aligns by host time (`TrackAligner`). The tracks are appended in 100 ms batches, synced every 10 s and flushed at Stop (`F_FULLFSYNC` where supported). Failed writes produce `not_saved` marks while subsequent writes retry. Failed syncs or failed final file resizing have their own storage warnings and diagnostics. A sync failure alone does not mark any samples as lost. Free space is checked off the recorder queue every minute. The window warns below 30 minutes of recording space or 500 MB. A missing track can be restored from its open file while the database remains available.
- **Aligner** (`TrackAligner`, UtterCore, pure). Meeting time 0, or `resumeAtSample` after sleep, is the host time of the first buffer from either source (or the start, when neither delivers within 1 s). A source more than 80 ms behind the position its host time maps to (a tap that stopped delivering, a device switch) gets silence first, so its samples land where they belong; jitter below that is ignored; a source ahead by drift has the overlap dropped, a large overlap shed across batches; a silent or missing source is padded up to 1 s behind now. Pause writes nothing and resume continues at the pause position; stop pads both tracks to the stop time.
- **Capture failures.** A failed source is padded with silence and the other side continues. Padding past 3 s gets a `gap` mark. A mic that stopped for 10 s or delivered exact zeros for a minute updates capture health. Silent mic spans get a `mic_silent` mark. Permission is checked every 5 s so a missing source can begin or recover when the permission changes.
- **Marks** (`MeetingMarkKind`): `dictated` (You), `paused` and `resumed` (points), `gap`, `system_silent` (Them while the tap is deaf) and `mic_muted` (You). A take's `dictated` mark goes out open (no end) when the take starts recording and again, closed with the same start, when it ends; the store replaces it in place (`TranscriptStore.addMark` upserts by meeting, kind, track and start). After a crash inside a take the open mark still silences everything from its start (`MeetingMark.sampleRange(openEnd:)`) until recovery closes it. A dictated mark always comes before any You VAD batch it covers: You batches wait about 1.5 s, and as long as a take is open. A take open for 20 min lost its end and is closed. The other spans hold only silence in the files and are marked when they close. At pause every frame recorded so far leaves, then the `paused` mark. The app writes every mark with `addMark` in stream order, before the VAD batches that follow it.
- **Files** (`MeetingFiles`, `AppPaths.meetings`). `Meetings/<meeting ID>/me.pcm` and `them.pcm`: raw Int16 little-endian 16 kHz mono, sample `i` at `i / 16` ms, until the transcript is complete; then `me.m4a` and `them.m4a` (14.15); and `diagnostics.json`. Folders 0700, files 0600. `MeetingPCMReader` reads a range of a track, zeroing `silenced` ranges; a file shorter than the range reads as far as it goes.
- **Diagnostics** (`MeetingDiagnostics`, `diagnostics.json`): one report per recorder session (at most 50), rewritten atomically every minute and at stop. Formats and rates, tap builds and rebuilds (reason, failed step and OSStatus, rates, channels, transport, build time), mic starts, watchdog events, output route changes, padding and drops per track, coarse levels in 10 s windows (at most 2,160, six hours), pauses, dictated and muted spans, gap marks, recorded time, syncs and write failures; at most 200 events of each kind. Never audio, text, device names, UIDs or paths. Logs category `meeting.diagnostics`.
- **Recovery** (`MeetingCoordinator+Recovery`, at launch, before the transcriber resumes). For each meeting left `recording` or `paused` (`MeetingStore.liveMeetings`):
  1. Read each track's length with `MeetingPCMReader.sampleCount`.
  2. Close every open mark with `addMark`, ending it at `(sampleCount + 15) / 16` ms of its own track's file (the longer file for a mark with no track). Closing comes first: an open mark silences everything after its start.
  3. Plan each track with `MeetingChunker.plan` from the end of its last stored chunk, with its dictated marks as `silenced` ranges.
  4. Enqueue the chunks, set the meeting `interrupted` (the window shows "Recovered after Yapnip quit or the Mac slept"), and run `MeetingStore.purge`, which also removes work keys of deleted meetings, before pending jobs resume.

### 14.8 Echo and double capture

Without headphones the mic hears the call from the speakers, so the other side's words can land on You as well as Them. Three layers keep them out of the transcript, cheapest first:

- **Yapnip's own sounds.** The tap leaves out Yapnip's own process (14.6), so its cues never land on Them. Call apps do not play the local user back, so the user's voice rarely lands on Them; the exception, a participant on open speakers, is the reverse rule below.
- **Headphones hint.** With speakers (`OutputRouteProbe`, 14.6), the meeting window shows "Using speakers? Headphones give a cleaner transcript." (the `speakers` banner, last in rank, 14.16).
- **Text rules** (`EchoDedupe`, run by the transcriber on every chunk's saved lines against the other track's lines within 1.5 s, at most 200 of them). A line is a copy of a line of the other track said within 1.5 s of it, and begun no more than 500 ms after that line ended, when that line holds enough of its words: 60% for a line of 8 or more words, 80% for 6 or 7, 95% for a shorter one. A long line may also match two or more lines joined, at 75%, because the tracks are cut at different pauses. One and two word lines count only as a scrap of a line said at that moment (within 300 ms, every word in it). The copy is the You line, unless the Them line repeats the You line and began 200 ms or more after it: then Them repeated the user, and the Them line is the copy. A line made only of acknowledgements ("yeah", "right", "okay" and the like) is the person's own and is never hidden. Whichever line arrived second, the copy is hidden with `SegmentHidden.echo`; nothing is deleted, and a hidden line is never the original of another.

The Transcript tab shows "2 echo lines hidden" with a Show switch ("Showing 2 hidden lines"); shown, they carry the Echo tag (hallucinations the "Not speech" tag). Exports, prompts and search leave hidden lines out (14.15).

### 14.9 Chunking and transcription

Each track is cut by voiced time, so sparse tracks produce fewer chunks. The transcriber stores a `chunks` row (`ChunkJob`) before recognition so the work can resume after a quit or crash.

- **Chunker** (`MeetingChunker`, one per track, fed the recorder's VAD batches by `MeetingPipeline`). The chunker counts the speech islands described below. After 60 s of island audio, or 30 s with the meeting window visible (`windowVisible`), it cuts halfway into the first pause of at least 400 ms. At 75 s without a pause it cuts on the quietest 100 ms of the last 2 s. The wall-time caps trigger a cut at the next pause after 90 s with at least 8 s of islands, or after 180 s with any voice. At pause and stop, `flush()` emits the remainder. The chunker retains at most 300 ms of leading silence and emits nothing for silent stretches. A hole in the timeline closes the open chunk. Duplicate frames are skipped. `MeetingChunker.plan` applies the same rules to files during recovery (14.7), reading dictated spans as silence.
- **Islands** (`TrimMap`, `TrimMap+Mapping.swift`). Both engines receive trimmed speech. Each voiced run gets up to 300 ms of padding on either side within the chunk. Runs less than 1.2 s apart retain the intervening pause. Longer pauses become 300 ms of silence (4,800 samples). `ChunkLines` maps words back to the meeting timeline island by island. `meetingMs(uploadSeconds:)` maps other times across the removed gaps.
- **Transcriber** (`MeetingTranscriber`, an actor created at launch). The queue is the store's `chunks` table (`ChunkStatus`: `pending`, `sending`, `done`, `local`, `failed`, `skipped`), so a new transcriber on the same store resumes the backlog. `enqueue` inserts each chunk once by ID and drops chunks of a meeting with no row. Each track processes one chunk at a time. The recording meeting has priority, followed by older meetings in start order. If an earlier chunk needs a local retry and its cloud fallback is blocked, a later eligible chunk on the same track can still run locally. The transcript displays lines in meeting time order. Both engines read PCM through the trim map with dictated spans silenced (an open mark through the chunk's end). With no voiced run of 0.25 s, the meeting VAD marks the chunk `skipped` without a request. Only chunks going to Whisper need `WhisperBudget` (14.10). These are encoded as FLAC and sent with `response_format=verbose_json`, `timestamp_granularities[]=word` and `segment`, `language=en`, `temperature=0` and a deadline of 10 s plus 0.25 s per uploaded second. Each request is recorded through `QuotaTracker.recordWhisper` (billed at least 10 s). Recording never waits on any of this.
- **Whisper prompt** (`MeetingTranscriberOptions`, `TranscriptionSession.composePrompt`). The dictionary's Whisper prompt (`glossary`, at most 260 characters, 5.4), then the meeting's context, "Meeting: <title>. With <names>." from a user or calendar title and the renamed speakers, at most 200 characters, never calendar notes (`context`, sent on both tracks), then the last 40 words of the same track's newest visible lines before the chunk.
- **Lines.** Segments from either recognizer (`WhisperSegment`, 0.2) become `TranscriptSegment` rows on the chunk's track. `ChunkLines` uses word times to separate turns brought together by trimmed silence. A word belongs to the island at its start, the nearest within 0.25 s from padding or a gap, or a later island it runs at least 0.1 s into. A new line starts when the islands between consecutive words are at least 1 s apart in meeting time. Without word times, a segment stays together and its start moves to its speech. Lines are named like the track's newest line (a renamed speaker such as "Ana"), else by the track. Each line passes `HallucinationGuard` (5.8) with the voiced audio under it, the context's names counting as glossary terms; a line that repeats the meeting context (all of it, or three or more of its words in a row) is dropped; a line said four or more times in a row is kept once; only the first line is checked against the previous chunk's words, because Whisper reads its prompt back at the start of an answer. Dropped lines are kept hidden as `hallucination` with their text. Then `EchoDedupe` judges the new lines against the other track (14.8).
- **Failures.** A 429 records the model's cooldown and routes the chunk again. Offline and key problems (missing key, 401) pause cloud requests without counting an attempt until `wake()` (network back, a key saved); offline also tries again every 60 s. Any other failure counts an attempt and backs off 10, 30, 90, then 270 s; the fifth makes the chunk `failed`, and the transcript shows a gap line, "Couldn't transcribe 1:02 to 1:31." with Retry (`retry(_:meetingID:)`). A chunk of a meeting deleted meanwhile is dropped without an attempt, a backoff or a gap.
- **Events** (`events`, `MeetingTranscriptEvent`): `saved(meetingID, lines)` with their row IDs, `hidden(meetingID, ids, reason)`, `gap(meetingID, chunkID)`, `waiting(reason:until:)` (`MeetingWaitReason`: `hourlyLimit`, `dailyLimit`, `offline`, `keyProblem`; nil until for the network or a key), `resumed`, and `caughtUp(meetingID)` when a meeting has no pending chunk left (also for a deleted meeting, whose events the app ignores).
- **Backlog** (`backlog(meetingID:)`, `MeetingBacklog`). Chunks pending or sending, their upload seconds, and when the last should be done at about 1 s plus 0.04 s per uploaded second a request, after any wait; nil while held, offline or waiting for a key. The Hub shows "Transcribing, 12 min left"; the window shows "Transcript 30 s behind" while it lags.
- **Transcript timing** (`NotetakerSettings.transcriptMode`, `MeetingTranscriptMode`). `live` (default) transcribes chunks as they close. `afterMeeting` holds a meeting's chunks (`MeetingTranscriberOptions.held`) until Stop releases them.
- **Cloud models.** The default preferences are `whisper-large-v3` for Them and `whisper-large-v3-turbo` for You (`themModel`, `meModel`). Each track can use the other model as a fallback (14.10).
- **On device.** `NotetakerSettings.preferOnDevice` defaults to true. On both tracks, `AppleSpeechTranscriber` uses `SpeechAnalyzer` with an installed `SpeechTranscriber` locale equivalent to `en-US`. Installation requires a click in Settings > Notetaker. Successful chunks record status `local` and engine `apple` without spending any Whisper quota. If the model is missing or unsupported, recognition throws, or a voiced chunk yields no words, the transcriber can immediately try Whisper for that chunk. Disabling the setting routes both tracks to Whisper. Local recognition can run while cloud requests wait for network or key recovery.
- **Assembly** (`TranscriptAssembler`, pure). The Transcript tab's entries in time order: turns (consecutive lines of one track under one label; a rename such as "Ana" is its own label), marks ("Dictated", "Paused", "Resumed", "Not recorded" for a gap, "Call audio silent", "Mic muted") and gap lines. A mark or a gap line ends a turn; at the same time a mark comes first, then a gap line, then lines, You before Them. Echo and hallucination lines show only with Show; deleted lines never do.

### 14.10 The Whisper budget

Dictation and cloud meeting chunks share each Whisper model's allowance (9.7). `WhisperBudget.route(track:billedSeconds:preferred:...)` governs only meeting uploads. Dictation has its own path and 429 fallback (5.3).

- **Reserve for dictation** (`WhisperBudget.Reserve`). Turbo keeps a quarter of its rolling hour and a fifth of its daily audio. V3 keeps an eighth of its rolling hour. Both leave one fifth of minute requests and 15% of daily requests. These scale up to 1,800 s per hour and 6,000 s per day for Turbo, 900 s per hour for v3, and 4 requests per minute and 300 per day per model. The free-plan reserves are 450 s per hour and 1,440 s per day on Turbo, 225 s per hour on v3 and 2 requests per minute and 15 per day on each. With dictation included, meeting uploads therefore stop at 1,350 s per hour or 5,760 s per day on Turbo, 1,575 s per hour or 7,200 s per day on v3, or 8 requests a minute or 85 a day on either model.
- **Route.** After local recognition is ruled out, the transcriber checks the track's preferred model and the other Whisper model. It can switch when the preferred model is blocked or at least 20 percentage points closer to its tightest limit. If both are blocked, it waits until the first is expected to be available. Requests in flight count toward the budget.
- **Block order** (`block(model:billedSeconds:usage:now:)`). Check the model's cooldown, then daily audio and requests, then rolling hourly audio and minute requests. A depleted local day waits for midnight UTC. When a header limits requests, the budget can check again at the estimated refill time (9.7). Hourly waits assume use spread evenly, `3,600 × excess / hour used` clamped to 60–3,600 s. Minute waits range from 1 to 60 s. Each chunk bills at least 10 s (`WhisperBudget.billed`).
- **Usage** (`QuotaTracker.whisperUsage(model:)`, `WhisperUsage`). Billed seconds and requests per model, dictation and meetings together, in the rolling hour, the last minute and the UTC day, with the model's cooldown. The rolling hour is kept in `quota.json` (`whisperHour`, 9.7), so it spans midnight and survives a relaunch. `whisperHourFrees(model:toSeconds:)` gives the exact time the hour frees enough, for "transcribed by about 3:40 PM".
- **Shown.** The transcript pauses with the window banner "Transcript paused: Groq's hourly speech limit" (or daily), "Recording continues, and the rest will be transcribed by about {time}." (or "resumes when the limit resets at {time}", "catches up once the limit allows"), and the `transcriptPaused` status chip. The Hub's budget card (14.16) shows each Whisper model's remaining requests and audio usage, with a warning at 90%.

### 14.11 My thoughts and enhanced notes

My thoughts is the user's own notes for a meeting, typed in the meeting window's first tab during or after the call (placeholder "Jot rough notes. Yapnip fills them in from the transcript after the call."). The text is kept byte for byte and never changed by Yapnip.

- **Editor and autosave** (`MeetingNotesEditor`, an `NSTextView` built from the Scratchpad's text view pieces, 10.6). Typing saves 1 s after the last change: `NoteLineStamps.update(lastSaved, body:meetingID:nowMs:at:)`, then `MeetingStore.saveNotes`. Saves run in order, carrying the latest draft forward when the user types during a write. `nowMs` is the current meeting time while recording and nil after stop; each save passes the last saved `MeetingNotes`, so `nextLineNumber` carries on. A notes body change moves the meeting's revision (14.15). Copy, export and close wait for the current draft to save; quit stays open if its draft save fails or times out (14.1).
- **Line stamps** (`NoteLineStamps`, `LineStamp`, pure). Each non-empty line keeps a stable ID ("L3"), the meeting time it was first typed (nil for a line typed after stop) and a hash of its text (`MeetingTextMatch.lineHash`, FNV-1a). Matching an old body to a new one: unchanged lines in order first (common start and end, then the longest common run), then lines moved unchanged, then lines edited in place (between the same unchanged neighbours and still alike: one is the start of the other, one changed stretch, or half the content words kept). Everything else is new. IDs are never shared and never given twice: a new line takes `MeetingNotes.nextLineNumber`, or the number after the highest present when that is higher. Lines end at `\n`, `\r\n`, `\r`, U+2029 and U+0085; a line of only spaces is empty. Pair text and stamps only through `NoteLineStamps.lines` or `stamped`.
- **Enhanced notes** (`NoteEnhancer`, an actor, on gpt-oss-120b at `enhance` priority, prompt `enhance_notes.md`). After each line, what the transcript adds to it; the Enhanced switch on My thoughts shows them under the lines, with citation chips. Items are the lines that are not Markdown headings and have fewer than 40 words. Each gets at most 400 tokens of excerpts: the transcript from 180 s before its stamp to 30 s after it, nearest lines first, plus, when the line has two or more content words, the best BM25 match elsewhere in the meeting widened by 30 s; a line typed after stop gets the match only. Batches hold at most 4 items and 2,000 input tokens (items that share excerpts together), 800 completion tokens, 45 s.
- **When.** During the meeting a line waits until its excerpt window is final (every chunk up to stamp + 30 s settled on each recorded track, and the chunker past that time) and it is 2 minutes old; `enhanceReady` sends ready lines four at a time, or sooner once the oldest has waited 10 minutes. After stop, `finish` takes every remaining line whose audio is transcribed (lines whose windows still hold unsettled chunks wait for the next call), then the topics below; `MeetingPipeline` calls it once the transcript catches up. A line edited since its addition shows the addition as stale until it is enhanced again. Unfinished enhancements on stopped meetings retry at launch, on reconnect or key save, and on the hourly pass.
- **Checks.** An addition is kept only with at least one cited time that was a line of its batch, and only when it says more than the line it follows; otherwise the line gets an empty addition, which is saved so it is not sent again. Once the whole transcript is final, a line with no excerpts gets an empty addition without a call. A malformed answer leaves its lines for the next pass, at most twice per line and text.
- **Topics you didn't note.** Once per meeting, after the transcript is final, up to 2 stretches of the transcript that no item touches but that sound like decisions, deadlines or next steps come back as topics the notes do not mention (line IDs "U1" and "U2", `NoteEnhancer.isUncovered`). The window lists them after the user's lines.
- **Stored.** Each addition is an `enhancement` artifact keyed by the line's ID and hash (`NoteEnhancement`: addition and citations); `enhancements(_:)` returns the current lines' additions in order with `stale`, then the topics. Work keys `<meeting>/enhance/<first line ID>-<first 8 hex digits of its hash>`.

### 14.12 Summary and action items

`SummaryEngine` (an actor) writes a meeting's summary by map and reduce. The prompts are in `Resources/Prompts/meeting/` and their `README.md` (sizes, inputs, answer shapes); every call is `ChatRequest.meeting` through `LLMScheduler` (14.14).

- **Parts** (`SummaryParts`). The visible transcript is cut into parts of at most 10 minutes of meeting time or 3,500 estimated tokens, whichever comes first, ending where the speaker changes: right there when the next line is someone else's, else at the last change inside the part as long as that keeps at least half of it, else between two lines of one speaker. A line too big on its own is a part. Hidden lines count for nothing.
- **Map.** Each part that is final (every chunk up to its end settled on each recorded track and the chunker past it, or 200 s past its end when one track made no chunk) is summarized on gpt-oss-120b, with gpt-oss-20b as scheduler fallback (`part_summary.md`, at most 2,000 completion tokens, `PartSummary`: topics with cited bullets, decisions, action candidates, questions), while the meeting runs: `transcriptAdvanced` is called (debounced 5 s) as chunks settle and maps quietly. A one-part meeting's summary reads the transcript. A stored map can be reused regardless of which model wrote it.
- **Groups.** When the part summaries together exceed 3,600 tokens, runs of consecutive summaries of at most 3,600 tokens are merged on gpt-oss-120b or its gpt-oss-20b fallback (`group_summary.md`, 1,600 tokens), up to 3 levels; while the meeting runs only closed runs are merged.
- **Reduce.** The final summary on gpt-oss-120b (`final_summary.md`, 1,800 tokens) reads the meeting header, My thoughts (at most 800 tokens, never cut below 200: whole when it fits, else every heading with the first line under it, then the other lines in order) and the part or group summaries, or the transcript of a one-part meeting. The `<meeting>` header carries the title (only a user or calendar title), the app, the people (attendees and renamed speakers, at most 12), "Room: one microphone" when Them says under a tenth of the words, and "Transcript: partial" for Summarize now.
- **Title.** While the title is automatic (`MeetingTitleSource.auto`), gpt-oss-20b names the meeting from the summary (`title.md`, 300 tokens, at most 60 characters). A title the user types meanwhile is kept; a title from a partial summary is named again after the full one.
- **Reading answers.** Every answer is a JSON object (`response_format: json_object`), read by `MeetingLLMOutput.jsonObject`, which drops `<think>` blocks and takes the outermost object. The summary reader first removes stray quotes before objects in a list. It repairs misplaced sections or nested lists, asks again, and retains the repair if the next answer is no better. For a Groq JSON-mode rejection, summary calls can read and repair `failed_generation` from the 400 response before making another request. A valid result needs no retry; otherwise the next request turns JSON mode off. A malformed or cut-off answer gets one follow-up naming the problem, then a request for Markdown, accepted only with structure (a topic with bullets, or a TL;DR); otherwise `SummaryError.malformed`. Part and group maps, including reused maps, drop a question copied from their prompt's JSON example unless those words also occur in the corresponding transcript. Long and short dashes the models write are tidied to commas and hyphens.
- **Summary** (`MeetingSummaryDoc`): TL;DR, topics with cited bullets, decisions, action items and open questions. `SummaryMarkdown.render(doc, items:)` gives the Markdown the Summary tab copies and opens for editing and the export puts under "## Summary": "**TL;DR** ...", one "### <topic>" per topic ("Other" when untitled), then "### Decisions", "### Action items" and "### Open questions", each cited time a chip such as " [12:31]". Action items are grouped by owner, You first and unowned last, as "- [ ] **You:** order the seed trays (by Friday) [12:31]"; stale items are left out, and a due date the task already says is not added again. The `summary` artifact keeps the Markdown without the Action items section, because the Summary tab and the export show the action item rows on their own. `SummaryMarkdown` also reads that layout, and the looser forms a model answers with, back into a `MeetingSummaryDoc`.
- **Action items** (`ActionItemChecker`). Every candidate is held to what was said before it is saved. Its quote must match a line near the cited time, a neighbour, or a sentence split over two lines of one speaker (`MeetingTextMatch.supports`, 0.8 of the words); a verbatim quote said elsewhere moves the citation there; an item whose quote matches nothing stays, unverified and without the quote. The owner is "You" only for a first-person commitment on the You track ("I'll", "I will", "let me"); a name only when the verified quote names that person or the line is a first-person line of a renamed speaker; "Them" can own a first-person commitment from an unnamed speaker on the call side when the quote names no one and the candidate did not assign it to You. A due date stays only when the lines around the item say it. One item per task and owner (`ActionItemChecker.taskKey`, ignoring case and punctuation; the first wins). A regeneration's merge (`merge`) keeps the ID and checkmark of an item that comes back (same key, or nearly the same words with the same owner), leaves the user's own items (`manual`) as the user left them, and keeps the items that did not come back marked `stale` (never the user's own).
- **Lifecycle.** `finish(_:force:)` waits for the meeting to stop and every chunk to settle (checking every 5 s, cut short by `transcriptAdvanced`), maps what is left, then sets `summarizing`, writes the summary and the title, and sets `ready`; or `failed` when no answer could be read and there is no earlier summary. Offline, a missing or bad key, a rate limit or the day's budget throw and leave the meeting `summarizing` with its job pending, for the app to retry when the network returns, when a key is saved, at the next UTC day and at launch. `finish(force: true)` (Summarize now) writes a summary from the transcript so far, marked partial, which a later `finish` replaces. Progress (`progress`, `SummaryStage`): `finishingTranscript`, `readingParts(done:total:)` ("2 of 4 done"), `writingSummary`, `title`, `waitingForGroq(until:)`.
- **Edits.** `MeetingStore.editSummary` saves the user's edited Markdown; an edited summary is never replaced automatically. Update summary (`regenerate`) writes a new one from the transcript and notes as they are now, reusing unchanged part and group summaries, and keeps the current one until the new one is saved. `outdated(_:)` is true when the meeting's revision moved or its lines differ from what the summary read.
- **Work keys** `<meeting>/part/<n>`, `<meeting>/group/<n>`, `<meeting>/summary`, `<meeting>/title`. A meeting deleted meanwhile ends the work quietly (`SummaryError.nothingToSummarize`).

### 14.13 Ask and skills

The Ask bar under the meeting window's tabs answers questions about one meeting, during or after it. `AskEngine` (an actor) runs every ask at `foreground` priority on gpt-oss-120b (`ask.md`) unless a skill says otherwise.

- **Calls.** `ask(_:skill:meetingID:live:)`, `whatDidIMiss(_:)` (the What did I miss? chip, gpt-oss-20b) and `suggestQuestions(_:)` (the Suggest questions chip, gpt-oss-20b; at most 5, saved nowhere; tapping one asks it). An empty question (`AskError.emptyQuestion`) or a meeting with no visible lines (`AskError.noTranscript`) saves nothing. Otherwise the pending `AskRecord` (answer nil) is saved before the call and completed after it; an ask row left without an answer is shown as failed.
- **What goes in** (estimated tokens). A meeting whose transcript is at most 3,500 sends it whole. A longer one sends its part summaries (at most 1,500) and excerpts (at most 3,000): BM25 hits (`MeetingStore.searchSegments`) on the question's content words, each widened by 30 s, merged and kept in time order; while live, a question with a recency word ("just", "missed") puts the last 5 minutes first. Plain questions add My thoughts (600); a skill reading the summary gets up to 2,000; the question at most 400. What did I miss? reads the last 5 minutes (2,500); Suggest questions 2,000 of recent transcript. Completion caps are 1,200 tokens on 120b and 800 on 20b, with 80 tokens of slack, a 30 s timeout, and every call within 6,000 input and 7,200 total tokens.
- **What comes back** is checked. A citation (at most 8) stays only when its time is a line that was sent and its quote is on that line or a neighbour; invented quotes are dropped and the rest point at their line. Citations given with none passing set `sourcesChecked` false. `enough` false answers "This meeting doesn't cover that." A non-JSON answer is asked once more without JSON mode, and a plain-text answer is kept with no citations and `sourcesChecked` false; a cut-off answer is asked once more with up to twice the cap.
- **Skills** (`MeetingSkills`, `MeetingSkill`). Markdown prompt files with a small header (`name`, `slash`, `description`, `symbol`, `scope`, default `meeting`, `input`, `model`, default 120b, `search`) and a body of at most 800 tokens, added to the Ask prompt after its rules. `input` is `summary` (the edited summary when there is one; the transcript until a summary exists), `summary+notes`, `transcript` (a short meeting's whole transcript, a long one's part summaries plus excerpts, never its raw transcript) or `excerpts`; `search` words find a skill's evidence in a long meeting. Built-ins in `Resources/Prompts/meeting/skills/`:

| Skill | Slash | Input | Model |
|---|---|---|---|
| Action items | `/actions` | transcript | 120b |
| Decision log | `/decisions` | transcript | 120b |
| Follow-up email | `/email` | summary+notes | 120b |
| Open questions | `/questions` | transcript | 120b |
| Suggest questions | `/suggest` | transcript | 20b |
| What did I miss? | `/missed` | transcript | 20b |

- Typing "/" opens the skills menu: every skill after a lone "/", then those whose slash name or title starts with what follows; the arrow keys move through it and Return or Tab picks ("/email "). The What did I miss? and Suggest questions chips run `/missed` and `/suggest` (`MeetingSkills.whatDidIMissSlash`, `suggestQuestionsSlash`). User skills from `AppPaths.skills` (`Skills/`) are v1.1: a file the Ask bar cannot run (no header, an unknown model, a body over the limit) is skipped. Only scope `meeting` runs in v1.
- **Answer cards** (`MeetingAnswerCard`). The question or the skill's name with its slash tag, then the answer with citation chips, Copy, and Insert (at the cursor in My thoughts). A failure wins over everything ("Couldn't get an answer. Try again in a moment." unless a reason is known), then a pending answer; an answer the meeting did not cover ("Not covered in this meeting"), then one whose sources could not be checked ("Sources could not be checked"), keep their text with that chip. The answers sheet shows over the bottom of the tab while it has something new (a pending answer, one from the last two minutes, or suggestions) or the user opened it, with "1 earlier question" for older asks.
- **Work keys** `<meeting>/ask/<ask ID>` and `<meeting>/miss/<ask ID>`; Suggest questions uses a fresh ID. Answers and additions are tidied: dashes become "-" between digits, "- " at a line start and ", " elsewhere, and source markers are removed.

### 14.14 LLM scheduling

Every meeting chat call goes through one `LLMScheduler` (an actor), so the summary, enhanced notes and Ask share each model's budget. Meetings use only `GroqEndpoint.meetingChatModels`: `openai/gpt-oss-20b` (`meetingSmallModel`: titles, What did I miss?, Suggest questions and fallback part maps and group merges) and `openai/gpt-oss-120b` (`meetingLargeModel`: part maps and group merges when there is room, final summaries, enhanced notes, Ask and skills). The scheduler refuses anything else (`LLMSchedulerError.modelNotAllowed`), the dictation cleanup model included, and dictation's cleanup never sees a meeting call.

- **Requests** (`ChatRequest.meeting(model:system:user:maxCompletionTokens:timeout:json:)`): `reasoning_effort: "low"` (gpt-oss reasoning cannot be turned off), `response_format: {"type": "json_object"}` unless `json` is false, `include_reasoning: false`, `temperature` 0, `stream: false`. Input at most 6,000 estimated tokens (`meetingInputTokenCeiling`, `PromptBuilder.estimateTokens`, UTF-8 bytes x 2 / 7) and input plus `max_completion_tokens` at most 7,200 (`meetingCallTokenCeiling`, 90% of the free plan's 8,000 tokens a minute); a call that can never fit a minute is refused (`tooLarge`). `SummaryPromptBudgetTests` checks every summary call and its retries at worst-case inputs.
- **The minute.** Each model has a rolling 60 s window: a call counts its estimate from the moment it is sent and its real `usage` once the answer is in. A call starts only when the window has room for its estimate under 7,200 tokens and under the minute's requests (10 by default), and when Groq's newest rate-limit headers for the model (under 60 s old, refilling at their reset pace) agree.
- **Order** (`LLMPriority`): `foreground` (Ask), `finalSummary`, `enhance`, `partMap`, `title`; oldest first within a priority. A call that does not fit holds back the lower ones on its model, so a big call is never starved by small ones. Nothing cancels or delays a call already sent; cancelling a waiting call lets the next start.
- **429.** The model gets a cooldown (`QuotaTracker.recordRateLimited`) and the call waits for its retry-after, then tries again, up to 5 times. A foreground call gives up on a wait longer than 60 s, so the answer card can say why; background work waits up to 900 s, then throws, and the app tries again later.
- **Transient errors** (timeout, server, transport) try again after 5 s, then 15 s (2 s, then 6 s for foreground work), then throw. Attempts and the next allowed time persist in `llm_jobs` under the call's work key, so a relaunched app keeps the backoff; a call that succeeds deletes its row. Offline, a missing or rejected key and a cancel throw at once. Those errors, a rate limit past its waits and the day's budget leave the job `pending` for the app to resume; other errors mark it `failed`.
- **Cut off.** `finish_reason == "length"` tries once more with a higher cap when the model's minute has room now and no more urgent call waits; otherwise the cut-off answer goes back to the caller.
- **The day.** Background work (every priority but `foreground`) stops at 85% (`backgroundDailyShare`) of a model's daily tokens or requests (170,000 tokens or 85 requests on the free plan) with `LLMSchedulerError.dailyBudget`; foreground work may use the remaining allowance. `QuotaTracker.chatUsage(model:)` gives each model's day and last 60 s with its newest headers and cooldown; `QuotaTracker.summary()` leaves the meeting models out of dictation's chat counts, cooldowns and lean mode.
- **Maps on the large model.** A map stays on 120b when no map is running there, no other work is waiting, its current minute has room and the call leaves daily usage within `largeMapDailyShare` of both tokens and requests. The default share is half, or 100,000 tokens and 50 requests on the free plan. Other maps fall back to 20b.
- **Shown.** `changes` (`LLMSchedulerState`) drives Waiting for Groq in Summary progress and the Hub's budget card. The card shows requests left and tokens used for each GPT-OSS model separately.

### 14.15 Storage, retention, export and search

Everything a meeting leaves stays on the Mac under `AppPaths.meetings` (`Meetings/`, 0700): the database `meetings.sqlite` with its `-wal` and `-shm` files (0600, `MeetingFiles.databaseFiles`, `AppPaths.protectFiles`) and one folder per meeting (`MeetingFiles`, 14.7). `MeetingStore` (an actor, `Store/MeetingStore.swift`) owns the writer connection and creates the Hub's read-only search connection, keeping SQLite off the main thread; it is opened off the main thread at launch and is the store every engine shares. It implements `TranscriptStore`, `NotesStore` and `LLMJobStore` exactly as `InMemoryMeetingStore` (the tests' fake) does.

Schema (`MeetingStoreSchema`, `Store/MeetingSchema.swift`), `PRAGMA user_version=2`:

```sql
CREATE TABLE IF NOT EXISTS meetings (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  title_source TEXT NOT NULL,
  started_at REAL NOT NULL,
  ended_at REAL,
  recorded_ms INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL,
  source TEXT NOT NULL,
  app_bundle_id TEXT,
  app_name TEXT,
  calendar_event_id TEXT,
  attendees_json TEXT,
  system_audio TEXT NOT NULL,
  headphones INTEGER,
  revision INTEGER NOT NULL DEFAULT 0,
  pending_seconds REAL NOT NULL DEFAULT 0,
  audio_state TEXT NOT NULL,
  created_at REAL NOT NULL,
  updated_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS meetings_started ON meetings(started_at DESC);
CREATE TABLE IF NOT EXISTS chunks (
  id TEXT PRIMARY KEY,
  meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  track TEXT NOT NULL,
  start_sample INTEGER NOT NULL,
  end_sample INTEGER NOT NULL,
  trim_map_json TEXT NOT NULL,
  voiced_ms INTEGER NOT NULL,
  status TEXT NOT NULL,
  engine TEXT,
  model TEXT,
  billed_seconds REAL,
  attempts INTEGER NOT NULL DEFAULT 0,
  retry_after REAL,
  failure TEXT,
  whisper_prompt TEXT
);
CREATE INDEX IF NOT EXISTS chunks_pending ON chunks(status, meeting_id);
CREATE INDEX IF NOT EXISTS chunks_meeting ON chunks(meeting_id, start_sample);
CREATE TABLE IF NOT EXISTS segments (
  id INTEGER PRIMARY KEY,
  meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  chunk_id TEXT NOT NULL,
  track TEXT NOT NULL,
  start_ms INTEGER NOT NULL,
  end_ms INTEGER NOT NULL,
  text TEXT NOT NULL,
  engine TEXT NOT NULL,
  speaker TEXT,
  hidden TEXT
);
CREATE INDEX IF NOT EXISTS segments_time ON segments(meeting_id, start_ms);
CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(text, content='segments', content_rowid='id',
                                                            tokenize='porter unicode61', prefix='2 3');
CREATE VIRTUAL TABLE IF NOT EXISTS segments_words USING fts5(text, content='segments', content_rowid='id',
                                                            tokenize='unicode61', prefix='2 3');
CREATE TRIGGER IF NOT EXISTS segments_fts_insert AFTER INSERT ON segments BEGIN
  INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
  INSERT INTO segments_words(rowid, text) VALUES (new.id, new.text);
END;
CREATE TRIGGER IF NOT EXISTS segments_fts_delete AFTER DELETE ON segments BEGIN
  INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
  INSERT INTO segments_words(segments_words, rowid, text) VALUES ('delete', old.id, old.text);
END;
CREATE TRIGGER IF NOT EXISTS segments_fts_update AFTER UPDATE OF text ON segments BEGIN
  INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
  INSERT INTO segments_words(segments_words, rowid, text) VALUES ('delete', old.id, old.text);
  INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
  INSERT INTO segments_words(rowid, text) VALUES (new.id, new.text);
END;
CREATE TABLE IF NOT EXISTS marks (
  meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  track TEXT,
  start_ms INTEGER NOT NULL,
  end_ms INTEGER,
  label TEXT
);
CREATE INDEX IF NOT EXISTS marks_meeting ON marks(meeting_id, start_ms);
CREATE TABLE IF NOT EXISTS notes (
  meeting_id TEXT PRIMARY KEY REFERENCES meetings(id) ON DELETE CASCADE,
  body TEXT NOT NULL,
  line_stamps_json TEXT NOT NULL,
  updated_at REAL NOT NULL,
  next_line_number INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE IF NOT EXISTS artifacts (
  id TEXT PRIMARY KEY,
  meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,
  part_index INTEGER,
  line_id TEXT,
  json TEXT,
  markdown TEXT,
  input_revision INTEGER NOT NULL,
  input_through_ms INTEGER,
  model TEXT NOT NULL,
  prompt_version TEXT NOT NULL,
  tokens INTEGER,
  edited INTEGER NOT NULL DEFAULT 0,
  superseded INTEGER NOT NULL DEFAULT 0,
  created_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS artifacts_meeting ON artifacts(meeting_id, kind, superseded);
CREATE TABLE IF NOT EXISTS action_items (
  id TEXT PRIMARY KEY,
  meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
  task_key TEXT NOT NULL,
  text TEXT NOT NULL,
  owner TEXT,
  due TEXT,
  done INTEGER NOT NULL DEFAULT 0,
  cite_ms INTEGER,
  quote TEXT,
  verified INTEGER NOT NULL,
  manual INTEGER NOT NULL DEFAULT 0,
  stale INTEGER NOT NULL DEFAULT 0,
  position INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS action_items_meeting ON action_items(meeting_id, position);
CREATE TABLE IF NOT EXISTS asks (
  id TEXT PRIMARY KEY,
  meeting_id TEXT REFERENCES meetings(id) ON DELETE CASCADE,
  question TEXT NOT NULL,
  answer TEXT,
  citations_json TEXT,
  skill TEXT,
  enough INTEGER NOT NULL DEFAULT 1,
  sources_checked INTEGER NOT NULL DEFAULT 1,
  model TEXT,
  tokens INTEGER,
  created_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS asks_meeting ON asks(meeting_id, created_at);
CREATE TABLE IF NOT EXISTS llm_jobs (
  id TEXT PRIMARY KEY,
  meeting_id TEXT,
  kind TEXT NOT NULL,
  priority INTEGER NOT NULL,
  model TEXT NOT NULL,
  status TEXT NOT NULL,
  not_before REAL,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS llm_jobs_status ON llm_jobs(status, created_at);
CREATE INDEX IF NOT EXISTS llm_jobs_meeting ON llm_jobs(meeting_id);
CREATE VIRTUAL TABLE IF NOT EXISTS docs_fts USING fts5(meeting_id UNINDEXED, kind UNINDEXED, body,
                                                         tokenize='porter unicode61', prefix='2 3');
CREATE VIRTUAL TABLE IF NOT EXISTS docs_words USING fts5(meeting_id UNINDEXED, kind UNINDEXED, body,
                                                         tokenize='unicode61', prefix='2 3');
CREATE TRIGGER IF NOT EXISTS meetings_docs_delete AFTER DELETE ON meetings BEGIN
  DELETE FROM docs_fts WHERE meeting_id = old.id;
  DELETE FROM docs_words WHERE meeting_id = old.id;
END;
```

- **Rows and types.** `meetings` is `MeetingRecord` (the app as `app_bundle_id` and `app_name`; `system_audio` is `SystemAudioStatus`; `pending_seconds` the transcription still to do; `audio_state` is `pcm`, `m4a` or `deleted`); `chunks` is `ChunkJob` (14.9), with `whisper_prompt` the prompt it was sent with; `segments` is `TranscriptSegment`, whose `id` is SQLite's row ID, `engine` `groq` or `apple`, `hidden` nil or `echo`, `deleted`, `hallucination`; `marks` is `MeetingMark` (the track: `dictated` and `mic_muted` on You, `system_silent` on Them, `paused` on both); `notes` is `MeetingNotes`; `artifacts` is `Artifact` (`ArtifactKind`: `part`, `group`, `summary`, `enhancement`, `title`, `skill`; `json` for generated text, `markdown` for the summary and an edit, `input_revision` and `input_through_ms` for what it read, `edited` for the user's own summary, `superseded` for replaced ones); `action_items` is `ActionItem`; `asks` is `AskRecord` (`meeting_id` may be NULL for asks across meetings later); `llm_jobs` is `LLMJobRecord`, keyed by the work key, with no foreign key so the scheduler's bookkeeping never fails on a meeting deleted mid-call. Every child table has an index on `meeting_id`, so a cascade never scans.
- **Values.** Dates are Unix seconds (REAL), as in `history.sqlite`. Meeting times are milliseconds, chunk bounds samples. JSON columns are compact with sorted keys. Enums are stored as their raw values and `llm_jobs.priority` as the `LLMPriority` number. Reading is lenient, so a file a newer build wrote never breaks this one: a meeting row with an unknown state is skipped and never rewritten, unknown sources and statuses take a default, a trim map that no longer reads uploads the whole chunk, an unknown hidden reason keeps the line hidden as `deleted`, and an unknown priority runs as `title`, never ahead of Ask. The row codecs in `MeetingSchema.swift` are the only code that knows a column's position.
- **Opening.** Every open sets `journal_mode=WAL`, `synchronous=FULL`, `secure_delete=ON` and `foreign_keys=ON`. New files and files migrated from v1 get four search tables with FTS5 `secure-delete` where SQLite supports it. In one transaction the migration rebuilds the search indexes, adds `notes.next_line_number` if missing, and clears previously deleted line text and later same-track Whisper prompts that may quote it. Marks and explicit deletes also use `fullfsync`. Errors carry SQLite result codes without meeting content.
- **Writes.** Rows that belong to a meeting (chunks, lines, marks, notes, artifacts, action items, asks) are written only while the meeting has a row; otherwise the call throws `notFound`, so nothing of a deleted meeting comes back. Updates of a meeting that is gone (`setTitle`, `setState`, `setPendingSeconds`, `updateChunk`) do nothing. `insertChunk` leaves a queued chunk as it is, so a replay never undoes progress. `completeChunk` saves a chunk and its lines with their search entries in one transaction. `addMark` upserts by meeting, kind, track and start (14.7). `updateMeeting` keeps a user title unless the new one is a user title too, and `modifyMeeting` reads, changes and saves a meeting in one step, so other writers' fields are kept.
- **Revision.** `revision` moves only in the store: a speaker renamed (`renameSpeaker`, "Them" to "Ana", lines saved later on that track included), a line deleted (`deleteSegment`, Delete line: the line keeps its row and time with `hidden = deleted`. Its text and both search entries are erased, and later Whisper prompts on that track are cleared), a change to My thoughts' body (`saveNotes`), or `bumpRevision`. Artifacts record the revision they read, so the summary knows it is out of date (14.12).
- **Edits.** `editSummary` saves the user's Markdown as an `edited` summary artifact that keeps the generated one's JSON, model, prompt version and revision; later edits change it in place, and automatic summaries never replace it. `setActionItem` saves a checkmark, an edit or a new item; text, owner and due changes and new items are `manual`, so a regeneration's merge keeps them (14.12).
- **Lists.** `meetings(limit:before:)` pages newest first, 200 at a time; `liveMeetings()` gives the meetings left `recording` or `paused` (recovery, 14.7); `backlogs()` the unfinished chunks per meeting ("Transcribing"); `actionItemCounts()` the current items per meeting ("4 action items").
- **Delete meeting** (`deleteMeeting`), once its Undo has passed: the folder with its audio first, then the row and everything that hangs off it (chunks, lines and their search entries, marks, notes, artifacts, action items, asks, work keys). A folder that cannot be removed throws `sqlite(SQLITE_IOERR)` with the rows kept, so the meeting stays listed and the delete can be tried again. A live meeting's recorder is stopped first. **Delete all meetings** (`deleteAllMeetings(keeping:)`, Settings > Notetaker) removes every row and meeting folder except the meeting being recorded, then runs `VACUUM`. Every delete truncates the WAL, so deleted text does not linger in it.
- **Retention** (`MeetingRetention.plan`, pure; `MeetingStore.purge(settings:now:)` applies it at launch after recovery, hourly and when a retention setting changes). Meeting audio (`NotetakerSettings.audioRetention`): Until transcribed (`afterTranscript`), 7 days (default), 30 days or Forever, counted from the meeting's end (`endedAt`, or the start plus the recorded time for a meeting cut short); Until transcribed also waits 10 minutes after the meeting's last change (`settleDelay`) and skips a meeting still `transcribing`. Meeting notes and transcripts (`notesRetention`): 30 days, 90 days, 1 year or Forever (default), deleting the whole meeting. Never a live meeting, never one being archived, and never the audio of a meeting with unfinished chunks: a due meeting waiting for transcription is listed as `keptPending`, with a warning after 30 days (`pendingWarningDays`). Failed chunks can hold PCM past a shorter audio retention deadline for up to 30 days after the meeting ends. Delete audio can remove it sooner from a stopped meeting whose chunks have settled. The purge also deletes work keys whose meeting is gone. A meeting whose files could not be removed is left for the next run.
- **Archive** (`MeetingAudioArchive`, `MeetingStore.archiveAudio`). Once a meeting's transcript is complete, each track's `<track>.pcm` becomes `<track>.m4a`: AAC 32 kbps mono at 16 kHz, 0600, about 14.4 MB an hour a track instead of 115 MB, written with `AVAudioFile` in blocks off the store's actor at utility priority (no engine, no capture). The PCM is deleted only after every track's m4a reads back at the PCM's length (within one AAC packet, 1,024 samples), its last block decodes, the final directory entries and archive files are synced, and the audio state is saved in SQLite. No chunks may be pending, sending or failed. If encoding or syncing fails, or a chunk needs retryable audio during encoding, the new m4a files are removed and the PCM stays. A failed SQLite state write also keeps the PCM. Play from here reads either format.
- **Copy and export** (`MeetingExport`, pure; `MeetingStore.exportInput(_:includeNotes:includeTranscript:footer:frontMatter:)` gathers the meeting, My thoughts, the current summary's Markdown, the edited one when there is one, the action items and the visible lines). Copy as Markdown and Export .md write YAML front matter (`title`, `date`, `length`, `app`, `people`: attendees and renamed speakers, `utter_meeting_id`) then `# <title>`; without front matter, one info line under the title ("2026-11-30 14:00 · 52 min · Zoom · Ana, Ben"). Then "## My thoughts" as typed, "## Summary", "## Action items" ("- [ ] **You:** send the revised quote (within a week) [12:31]"; stale items only when checked or edited) and "## Transcript" ("[00:04] **Them:** text", hidden lines left out), each left out when empty, and "Notes taken with Yapnip" at the end only with Footer on copies and exports (`exportFooter`, default off). Copy summary leaves My thoughts and the transcript out. Times are meeting time, "00:04" below an hour and "1:02:05" above. The file name is "2026-11-30 1400 Garden committee.md": the local start time, then the title with characters no file system takes replaced, at most 80 characters of it (`MeetingExport.fileName`).
- **Search** (`MeetingStore.search(_:limit:perMeeting:)`, `MeetingSearch`, for the Notetaker page's search field and Command-K). FTS5 using the porter stemmer and a plain unicode61 index over each meeting's title, My thoughts and summary as plain text (`docs_fts`, `docs_words`, written by the store and emptied by a trigger when the meeting goes) and its visible lines (`segments_fts`, `segments_words`, `hidden IS NULL`). The query's words are quoted one by one, so nothing typed is FTS5 syntax: control characters removed, pieces without a letter or digit dropped, repeats dropped, at most 32 words; every word must match and the last may be a prefix of at least two letters or digits. Prefix indexes cover lengths 2 and 3. The plain index matches prefixes like "meeti" even when the stemmer indexes "meeting" as "meet". Ranking is `bm25()` weighted by where the match is: title 4, My thoughts and summary 2, transcript 1, then newer meetings, then earlier lines. At most 50 results and at most 3 lines per meeting; each `MeetingSearchHit` has its source, the line's time, a snippet of about 160 characters with the matched ranges for bold, and its rank. The Hub searches through a read-only connection using one WAL snapshot. `searchSegments(meetingID:query:limit:)` gives Ask BM25 hits for any query word within the target meeting's row-ID range.

### 14.16 Interface: Hub page, meeting window, pill, menu, settings

The views are in UtterUI (`Pages/NotetakerPage.swift`, `Pages/Notetaker/`, `Meeting/`), value driven like every Hub page: the app builds `NotetakerPageState`, `MeetingWindowState`, `MeetingPillState` and `MeetingCardKind` values (`MeetingViewState.swift`) from the store and the recorder, and every side effect goes out through an actions value. Words and decisions are pure functions (`NotetakerPageText`, `MeetingWindowText`, `MeetingCardCopy`) that the tests read. Live levels and the timer come from `MeetingLiveMeter` (`@Observable`, about 15 updates a second), which only the meters and timers read. Renders use synthetic meetings (11.6).

**Hub.** Notetaker is the fourth page (`HubSection.notetaker`, Command-4, "person.2.wave.2.fill" on an indigo tile), after History and before Library. Its sidebar row shows a red dot while notes are taken ("Taking notes" for VoiceOver) and "2 transcribing" while transcripts are still coming (`HubSidebarData.meetingRecording`, `meetingsTranscribing`). `HubRoute.notetaker(MeetingID?)` opens the page; with an ID it sets `HubModel.meetingReveal` (`MeetingReveal`), and the page scrolls to that meeting, flashes it for 1.2 s and calls `consumeMeetingReveal()`. The page's search prompt is "Search meetings". `NotetakerScreen` (UtterApp) binds the page; today it shows the page with nothing loaded until the meeting coordinator exists.

**Notetaker page** (`NotetakerPage`, title "Meeting notes", subtitle "Notes from your calls, saved on this Mac."). Two columns: the hero (188 high) or the setup card above the meetings, beside a 330 column (300 in a narrow window) with the Groq budget and Up next.

- **Hero** (`NotetakerPageHero`). At rest: "Take notes in any call", "Transcribe both sides of the call. Groq uses the text to write your summary.", Start notes (only once loaded and set up), the meeting chord and the Offer when a call starts switch. While notes are taken: the meeting ("Zoom · started 2:00 PM"), the timer, You and Them as live voice bars (dots in silence), Stop and Open notes. A live meeting always shows in the hero, so Stop stays in reach.
- **Setup card** (`NotetakerPageSetupCard`), in the hero's place until setup is complete (14.3): "Complete setup to start notes" with "2 of 4 done" and four numbered steps: System audio ("Capture what others say"), Microphone ("Capture what you say"), Consent (the checkbox "I'll tell people when I take notes" and the recording-laws line) and Test both sides ("Plays a short sound and listens for your voice", with live You and Them meters and "Them: working", "You: blocked. No voice came through"). The next step's button is the prominent one: Turn on, Open System Settings after a refusal (with where to go, the System Audio Recording Only list for system audio), Run test or Test again; the test waits for both permissions. The footer: "When Apple Speech is off, unavailable or fails, meeting audio goes to Groq. Groq uses text for notes and summaries. You can enable Zero Data Retention in the Groq console."
- **Meetings** (`NotetakerPageMeetingsCard`): by local day under sticky headers ("Today {date}", "2 meetings · 1 h 22 min"), newest first; each row has the call app's icon (a waveform tile without one), the title, start and length, the status chip and "4 action items". A click opens the meeting; hover shows Open, Copy as Markdown and an overflow menu with Delete. Live rows offer Stop notes in place of Delete. Deleting a stopped row opens a 5 s Undo bar (Command-Z). A clean quit commits any pending deletion. Empty: "Your meeting notes will show up here." with "Start notes in any call, or let Yapnip offer when a call starts." (or "Finish setup above, then start notes in any call.").
- **Status chips** (`MeetingStatusChip`): Recording (the system red dot), Paused, "Transcribing, 12 min left", Writing summary, Summary ready, "Transcript paused until 3:40 PM", Mic only, Interrupted, Couldn't finish; each with a symbol and a word.
- **Search** (`NotetakerPageSearchResults`): while the toolbar search has text, results replace the hero and the list, grouped by meeting under its icon, title and day, each match with where it was found and its words in bold; a click opens the meeting at the match. None: "No meetings match “garden”", "Search looks at titles, My thoughts, summaries and transcripts."
- **Groq budget** (`MeetingBudgetState`). Each Whisper and GPT-OSS model has a separate row with remaining requests and a warning at 90%. Whisper shows hourly and daily audio minutes, including dictation. GPT-OSS shows daily tokens. A waiting transcript shows the expected retry time when available. The speech status link opens Settings > Notetaker.
- **Up next** (14.17).

**Meeting window** (`MeetingWindowView`, hosted by `MeetingWindowController` in UtterApp). 760 x 680 by default, at least 600 x 520, restorable, a `DockPresence` holder like the Hub; closing it never stops the recording. It opens from Open notes, a meeting row, the pill, and starts from the menu, the Hub or the calendar.

- **Toolbar** (52 high, bridged into the window's unified toolbar). While recording: the red dot (a pause glyph while paused), the timer and You and Them six-bar meters, then Mute my mic, Pause and Stop; VoiceOver reads "Recording, 12 minutes, 31 seconds, your mic is muted". After Stop: the length, the status chip, Copy, Export and the overflow menu (Regenerate summary, Improve transcript to retry failed chunks, Show audio in Finder, Delete, which asks first). Below: the editable title (Return or leaving the field saves, Escape puts it back; a user title stops automatic naming) over the start time, the call app and the people, and "Transcript 30 s behind" while the transcript lags (seconds under 90, else minutes).
- **Banner.** One at a time, ordered by `MeetingWindowText.rank`. Missing files, failed writes, mic problems and low disk space rank ahead of other banners. Capture health also reports recovered files and marked audio gaps. The other banners cover system audio, consent, Groq key or quota, offline status, the length cap, recovery and the headphones hint.
- **Tabs** (`MeetingTab`): My thoughts, Transcript and Summary in one card. The window opens on My thoughts while recording and switches to Summary at Stop (`defaultTab`); a summary that becomes ready never pulls the user off another tab.
  - My thoughts: the app's text view (`MeetingNotesEditor`, 14.11), kept in place and hidden on the other tabs so its undo history and cursor survive; the Enhanced switch shows the lines with their additions, "Line changed" on stale ones, and "Topics you didn't note".
  - Transcript: a search field ("Search the transcript"), the hidden-lines switch (14.8), turns under speaker chips (You violet, Them or its rename peach) with their times, marks ("Dictated · 1:35 to 1:44") and gap lines with Retry ("Retries transcription of this part, using Groq if needed"). While recording the list follows new lines until the user scrolls up; "Jump to now" brings it back. Each line's menu: Copy, Play from here (while the audio is kept), Rename and Delete line, which asks before erasing saved transcript text. The audio and existing copies, summaries and answers can still contain the line. Before the first line: "Listening", "Lines show up here about half a minute after they're said." while recording, "Transcribing" after.
  - Summary: before it, "The summary comes after the call" while recording ("No summary yet" after) with Summarize now once there are lines, "The summary is waiting" with the reason, or "Writing the summary" over the steps of 14.12. Then the TL;DR, Topics, Decisions, Action items (checkboxes, owner and due chips, "Unverified", faded "Not in the latest summary" for stale ones, "2 of 4 done") and Open questions, each bullet with citation chips. "Update summary" shows when the summary is out of date; Edit opens it as Markdown ("Markdown. Action items stay a checklist under the summary."), Save marks it "Edited by you". Failure: "Couldn't write the summary" with Try again.
- **Citation chips** ("12:31"): a click shows the transcript there: the Transcript tab scrolls to the first line spoken in that second (else the last line before it) and flashes it for 1.6 s. The chip's menu has Show in transcript and "Play from 12:31" (while the audio is kept); the quote the checks kept is its help tag.
- **Playback** (`MeetingAudioPlayer`). Play from here mixes both tracks for at most 5 minutes from the selected time and silences dictated microphone spans in PCM and archived audio. Loading runs off the main actor and is cancelled when playback stops or the meeting window closes. For live PCM, a recorder event barrier supplies a fixed end sample after the pipeline has processed preceding dictated marks; playback includes marks still waiting for a successful database write and reads no newly appended audio beyond that boundary.
- **Ask bar** (14.13) under the tabs, with its answers sheet over the bottom of the tab (at most 300 high).
- **Footer**: "Saved on this Mac · Audio kept 7 days · Yapnip can make mistakes." ("Audio deleted once transcribed", "Audio kept until you delete it", "Audio deleted" once it is gone).

**Pill** (`MeetingPillView`). While notes are taken and no dictation take runs, the pill (10.1) is a 34 high capsule in the pill ink: the system red dot (a pause glyph while paused), the recorded time in monospaced digits, and You (violet) and Them (peach) three-bar meters; a slash replaces You's bars while the mic is muted, and Them's while the call's audio arrives silent, which also turns the edge amber. A click opens the meeting window; its menu has Pause or Resume, Mute my mic or Unmute my mic, and Stop notes. VoiceOver reads "Taking notes, 12 minutes, 31 seconds" ("Notes paused" while paused). A take shows the normal pill, and the meeting pill comes back after it. Pill notices: "Already taking notes", "Not taking notes", the length cap warning and, once, "Your dictation is heard in the call if you're unmuted" (14.1). Capture notices open the meeting window for disk space or write errors, missing files, mic or system audio problems, missed audio and restored files.

**Menu bar** (`StatusMenuController`). "Start notes ⌃⌥M" while idle; while recording "Stop notes (12:31)" and "Open notes", a status line "Taking notes · 12:31" and a red dot on the menu bar glyph. The main menu may carry a Start Notes item with the chord.

**Settings > Notetaker** (`SettingsNotetakerPane`, `HubSettingsPane.notetaker`, between Models and Privacy, a coral tile). Seventeen rows (`SettingsText.NotetakerRow`), each a search entry:

| Card | Row | Setting or action |
|---|---|---|
| Starting notes | Meeting shortcut | `shortcutEnabled`, `shortcut` ("Starts and stops notes in any app"; a clash shows the problem) |
| | Offer to take notes when a call starts | `offerWhenCallStarts` |
| | Never offer for these apps | `neverOfferBundleIDs`, each with a remove button |
| Consent (footer: the recording-laws line) | Remind me every time | `remindEveryTime` |
| | Consent message | `consentMessage`, edited in a sheet with Restore default |
| | Footer on copies and exports | `exportFooter` |
| While notes run | Prefer on-device transcription | `preferOnDevice`, on by default for both tracks. Download installs the US English speech model when missing. Try again retries a failed download. Off sends both tracks to Whisper (14.9) |
| | Transcript timing | `transcriptMode` selects While you talk or After the meeting |
| | Stop notes after | `lengthCapMinutes`: 30 minutes to 4 hours |
| | Stop after silence | `stopAfterSilenceMinutes`: 10 minutes to 1 hour |
| Recording | System Audio Recording | Status, Turn on, Open System Settings |
| | Test both sides | Run test, Test again; "Both sides heard on {date}" |
| | Meeting microphone | `microphoneUID`, `microphoneName`; the system default when nil |
| Groq (link: Groq's data controls) | Groq budget for meetings | The budget lines of the Notetaker page |
| What Notetaker keeps (footer: "Audio waiting for its transcript is always kept.") | Meeting audio | `audioRetention`: Until transcribed, 7 days, 30 days, Forever |
| | Meeting notes and transcripts | `notesRetention`: 30 days, 90 days, 1 year, Forever |
| | Delete all meetings | Asks "Delete every meeting, with its notes, transcript and audio?" ("A meeting being recorded is kept. This cannot be undone.") |

System Audio Recording shows only on this pane and the setup card, not under Settings > Permissions. Settings > Shortcuts lists "Start or stop notes" (10.3). The pane polls the permissions while it shows.

### 14.17 Calendar (later): the seams

v1 reads no calendar. These seams are in place so EventKit can be added without changing the store or the views:

- **Page.** `NotetakerCalendarState`: `unavailable` (no Up next card, the v1 state), `notConnected` ("Connect calendar") or `events([NotetakerCalendarEvent])` (ID, title, start, end, attendees). The Up next card lists at most 3 events still to come or under way, soonest first, as "Now", "In 8 min" or the start time, with "Ana and Ben" ("Ana, Ben and 2 more") or "Until 3:00 PM". Start notes sits on the event under way or starting within 10 minutes, when setup is complete and nothing is recording (`NotetakerPageText.isStartable`).
- **Start.** `MeetingStartSource.calendar` (14.1) opens the meeting window.
- **Store.** `meetings.calendar_event_id` and `attendees_json` (`MeetingRecord.calendarEventID`, `attendees`), and `MeetingTitleSource.calendar`, a title from the event that automatic naming keeps like a user title.
- **Prompts.** Attendees join the renamed speakers in the summary's People row (at most 12) and the export's `people`; the event title is a known title for the header. The Whisper context (14.9) may carry the event's title and attendees, never its notes or description.

### 14.18 Privacy and logging: what meetings send and to which models, what detection reads and never keeps, what is never logged

Everything is stored on the Mac (14.15). What leaves it, always over HTTPS to Groq with the user's key:

| What | Where | Sent |
|---|---|---|
| Cloud chunks only. Either track can include other people's voices. Speech goes as FLAC, with dictated spans zeroed and silence cut out (14.9) | Whisper: `whisper-large-v3` for Them and `whisper-large-v3-turbo` for You by default, each track's other model as fallback | When local recognition is off, unavailable, fails or returns no words for a voiced chunk. After the meeting waits for Stop |
| The Whisper prompt: dictionary terms (at most 260 characters), the meeting context "Meeting: <title>. With <names>." (a user or calendar title and the renamed speakers, at most 200 characters, never calendar notes), and the last 40 words of the same track | Whisper | With each cloud chunk |
| Part transcripts with the `<meeting>` header (title, app, people, room, part, length) and group merges of part summaries | `openai/gpt-oss-120b`, or `openai/gpt-oss-20b` when 120b has no room (14.14) | While recording and after Stop |
| The summary's TL;DR and topics for the title | `openai/gpt-oss-20b` | After Stop |
| The final summary's input: part or group summaries, or a one-part meeting's transcript, and My thoughts (at most 800 tokens) | `openai/gpt-oss-120b` | After Stop, or on Summarize now and Update summary |
| Enhanced notes: My thoughts lines with their transcript excerpts | `openai/gpt-oss-120b` | During the meeting and after Stop |
| Ask, skills and Suggest questions: the question, the transcript or part summaries and excerpts, My thoughts for plain questions, the summary for summary skills; What did I miss?: the last 5 minutes | `openai/gpt-oss-120b`; `openai/gpt-oss-20b` for What did I miss? and Suggest questions | Only on a click |

- Meeting text never goes to the dictation cleanup model (`GroqEndpoint.cleanupModel`): `LLMScheduler` refuses every model outside `GroqEndpoint.meetingChatModels` (14.14). Every chat request asks for no reasoning text in the answer (`include_reasoning: false`).
- Meeting data is fenced: `MeetingPromptText.wrap` puts each piece in its tag (`<meeting>`, `<transcript>`, `<notes>`, `<parts>`, `<excerpts>`, `<summary>`, `<items>`, `<question>`) after stripping every meeting tag from the data, so a line said in a call can never close a fence or pass for an instruction.
- Nothing is recorded or sent before the user starts notes. An offer that runs out starts nothing. Groq's own data controls apply: the setup card's footer says how to turn on Zero Data Retention in the Groq console, and Settings > Notetaker links to Groq's data controls.

What call detection reads on the Mac and never stores, logs or sends (14.2): the HAL's list of processes using audio (PIDs, bundle IDs, whether each is on the mic or the output), executable paths (`proc_pidpath`), responsible processes, running apps with their names, the frontmost app, and through Accessibility the focused browser window's page URL and title, other windows' and tabs' titles, Zoom's meeting window and its video tiles, and window numbers and owner PIDs from the window server. `CallProbe` keeps Accessibility elements and window numbers inside the actor; `CallDetector` keeps the current mic or output run's call signs and the in-memory hashes needed to distinguish meetings. URLs, titles, tile text and names in tiles are never kept, logged or sent. Detection reads pages only while an answer can change an offer, a binding or an end.

Never logged, by any meeting code: meeting titles, speaker and attendee names, My thoughts, transcript text, summaries, action items, Ask questions and answers, skill text, URLs, page and window titles, page text, device names and UIDs, paths, and audio. Meeting logs (subsystem `AppIdentity.bundleID`) carry bundle IDs, end rules, counts, durations, rates, step names and error codes only:

| Category | What it logs |
|---|---|
| `meeting.detect` | `CallMonitor` setup failures (OSStatus); offers by bundle ID, mic-off status and number of mic holders, plus withdrawals, bindings and end rules by bundle ID and `EndRule` |
| `meeting.audio` | Recorder start and stop (sample counts, recorded ms, rebuild counts), permission changes, mic retries, ring overflows, write and sync failures (error codes) |
| `meeting.tap` | Tap build steps and OSStatus codes, rates and channel counts |
| `meeting.mic` | Meeting mic rates, channel counts and configuration changes, never the device name |
| `meeting.permission` | System Audio Recording statuses and the test's booleans |
| `meeting.diagnostics` | `diagnostics.json` write failures (error domain and code) |

UtterCore's meeting code does not log. `diagnostics.json` (14.7) holds formats, rates, timings and counts, never audio, text, device names, UIDs or paths. Store errors carry SQLite result codes only. Meeting folders are 0700 and every meeting file 0600. Tests, fixtures, renders and prompt examples use synthetic people and topics only (Ana, Ben, a garden committee).
