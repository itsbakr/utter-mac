<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Brand/banner-dark.png">
  <img alt="Yapnip — You yap. It types. Dictation and meeting notes for Mac." src="Assets/Brand/banner.png" width="100%">
</picture>

<p align="center">
  <strong>Dictate into any app and take searchable meeting notes on your Mac.</strong>
</p>

<p align="center">
  <a href="https://itsbakr.github.io/yapnip/">Try the demo</a> ·
  <a href="#install-the-preview">Install</a> ·
  <a href="#take-meeting-notes">Meeting notes</a> ·
  <a href="#what-leaves-your-mac">Privacy</a> ·
  <a href="https://github.com/itsbakr/yapnip/issues/new?template=sentence.yml">Suggest a sentence</a> ·
  <a href="CONTRIBUTING.md">Contribute</a> ·
  <a href="LICENSE">MIT license</a>
</p>

Hold **Right Option** and say “Send the the deck to Sarah.” Release the key and Yapnip types **“Send the deck to Sarah.”** On calls, Yapnip can turn a conversation into a summary with decisions and action items. Click a timestamp to check the original words.

[Try three cleanup examples and explore a sample meeting](https://itsbakr.github.io/yapnip/). The demo uses fictional text and needs no install, microphone or API key.

**0.2.0 preview 2** · Apple silicon · macOS 26 or later · English · Bring your own [Groq API key](https://console.groq.com/keys)

## Install the preview

> **Upgrading from Utter by itsbakr?** Turn off **Launch at login** in Utter and quit it before opening Yapnip. Back up `~/Library/Application Support/Utter` first, especially if you have used a different app with that name. If Yapnip recognizes the old library on first launch, choose **Copy Library** or **Start Fresh**. Copied transcriptions and summaries that were still pending can resume and send audio or text to Groq. The original stays in place. Yapnip’s retention settings only affect the new copy. You may need to grant permissions or enter your key again.

1. [Download Yapnip.dmg](https://github.com/itsbakr/yapnip/releases/download/v0.2.0-preview.2/Yapnip.dmg) and open the disk image. The [release page](https://github.com/itsbakr/yapnip/releases/tag/v0.2.0-preview.2) includes the checksum.
2. Quit any running copy of Yapnip. Drag **Yapnip** to **Applications**, eject the disk image and open **Yapnip** from Applications.
3. If prompted, follow setup to allow **Microphone** for your voice and **Accessibility** for the shortcut and text insertion. If the shortcut still does nothing, check **Input Monitoring** in System Settings.
4. At the **Groq API key** step, paste your key, click **Save**, then **Test key**. Yapnip stores it in your login Keychain. You can change it later in **Settings → Models**.
5. In **Try it**, click the text box, hold **Right Option**, speak and release. Finish setup and look for Yapnip in the menu bar. Setup enables **Launch at login**, which you can turn off in **Settings → General**.

> The preview is ad-hoc signed and has no Apple notarization. macOS may block it. Check the source of the download and follow [Apple’s guidance on opening apps safely](https://support.apple.com/en-us/102445). You can also [build from source](CONTRIBUTING.md#build-and-test).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/home-dark.jpg">
  <img alt="Home with sample photo club dictations, today's activity and estimated Groq usage" src="Assets/Screenshots/home-light.jpg" width="100%">
</picture>

_All screenshots use a fictional photo club. The [renderer](Tools/utter-render) generates the text, meetings, activity and timings from test data._

## Dictate and edit

| Default shortcut | Action |
| --- | --- |
| Hold **Right Option**, then release | Record and insert text at the cursor |
| Double-tap **Right Option** | Dictate hands-free. Press again to finish |
| Hold **Shift + Right Option** | Give a spoken instruction, such as “shorten this” with text selected |
| **Escape** | Cancel a recording or stop processing |
| **Control + Option + V** or **C** | Paste or copy the last dictation |
| **Control + Option + Z** | Restore the words from before cleanup |
| **Control + Option + N** | Start a Scratchpad note |
| **Control + Option + M** | Start or stop meeting notes |

Yapnip adjusts formatting for apps such as Mail, Messages and Terminal. Teach it how to spell a name in **Dictionary**, turn a phrase into reusable text in **Snippets**, or draft a message in **Scratchpad** and review suggested edits before accepting them. **History** lets you replay, correct and retry dictations.

## Take meeting notes

Open **Notetaker** and allow **System Audio Recording** so Yapnip can hear the other side of a call. This can also capture sound from other apps, so silence unrelated audio. Ask everyone for permission to record and explain how Groq is used before starting. Call detection can offer to take notes. Recording begins when you start it, without a bot joining the call.

- **During the call**, jot down a few words under **My thoughts**. Pause recording or mute your microphone at any time.
- **After the call**, review decisions and action items. Click a timestamp to check the transcript, ask a follow-up question or export the notes as Markdown.
- **For on-device transcription**, open **Settings → Notetaker** and download Apple’s US English speech model if needed. Yapnip prefers this model by default. **Audio can still go to Groq** if local transcription is unavailable, fails or returns no words for speech.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/meeting-dark.jpg">
  <img alt="A fictional photo show planning meeting with a summary, timestamped decisions and action items" src="Assets/Screenshots/meeting-light.jpg" width="640">
</picture>

<details>
<summary>Browse the Hub, meeting library and other screenshots</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/notetaker-dark.jpg">
  <img alt="Notetaker with example meetings and transcription budgets" src="Assets/Screenshots/notetaker-light.jpg" width="100%">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/history-dark.jpg">
  <img alt="History showing the words removed from a sample email" src="Assets/Screenshots/history-light.jpg" width="100%">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/insights-dark.jpg">
  <img alt="Insights with synthetic activity and speaking pace" src="Assets/Screenshots/insights-light.jpg" width="100%">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/dictionary-dark.jpg">
  <img alt="Dictionary with example spelling corrections" src="Assets/Screenshots/dictionary-light.jpg" width="100%">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/snippets-dark.jpg">
  <img alt="Snippets for a fictional photo club" src="Assets/Screenshots/snippets-light.jpg" width="100%">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/Screenshots/scratchpad-dark.jpg">
  <img alt="Scratchpad with sample notes and a Polish preview" src="Assets/Screenshots/scratchpad-light.jpg" width="100%">
</picture>

</details>

## What leaves your Mac

Yapnip uses your Groq account. **Dictation requires the cloud**, and local speech recognition for meetings still allows cloud fallback and text processing.

| Feature | What Yapnip sends to Groq |
| --- | --- |
| Dictation | Trimmed audio, selected dictionary terms and, for long recordings, context from the previous chunk. Cleanup can send the transcript, style instructions and relevant terms. |
| Command Mode and Polish | Your instruction and selected text, or the Scratchpad note you choose to polish. |
| Cloud meeting transcription | Audio chunks from either track, which may include other people’s voices, with context such as names, meeting title and dictionary terms. |
| Meeting notes and questions | Relevant transcript text, speaker names, times, meeting details, your notes, summaries and questions, even when Apple Speech transcribed the audio. |

Yapnip keeps its library in `~/Library/Application Support/io.github.itsbakr.utter`. By default, audio is kept for 7 days, dictation text for 90 days and meeting notes until you delete them. Review individual requests in History, change retention in Settings and check [Groq’s data controls](https://console.groq.com/docs/your-data) before using sensitive material.

### Groq limits

Long recordings can use several requests. The Hub estimates what remains for each model. When cleanup runs low, Yapnip uses local rules more often. When transcription is rate-limited, it can try the other Whisper model or save audio for retry. Compare **Settings → Models** with [your account limits](https://console.groq.com/settings/limits). See [how the budget works](docs/FEATURES.md#4-free-plan-budget) for examples.

## Give feedback

**What should a dictation app leave alone?** In “I said that that was fine,” both instances of “that” make sense. In “Send the the deck,” one “the” can go. [Give Yapnip a tricky sentence](https://github.com/itsbakr/yapnip/issues/new?template=sentence.yml) that could become an [offline test](Tests/UtterCoreTests/Fixtures/cleanup_fixtures.json). Use a made-up example. You can contribute from any browser.

[Open an issue](https://github.com/itsbakr/yapnip/issues/new/choose) with the app version, macOS version, steps to reproduce and what you expected. A made-up sentence that triggers the same problem is especially helpful. Leave out API keys, real dictation, meeting details, audio and unredacted screenshots.

- [What changed in this preview](CHANGELOG.md) · [Feature guide](docs/FEATURES.md) · [Build, test and contribute](CONTRIBUTING.md)
- [Architecture](docs/ARCHITECTURE.md) · [Technical reference](docs/SPEC.md) · [Design](docs/DESIGN.md) · [Benchmarks](docs/BENCHMARKS.md)

## License and credits

Yapnip is written in Swift and distributed under the [MIT license](LICENSE). It uses Apple Speech and models served by [Groq](https://groq.com). Thanks to the open-source projects whose audio capture, hotkey and insertion work informed Yapnip. [Third-party notices](THIRD_PARTY_NOTICES.md) include their source links, attributions and license texts.
