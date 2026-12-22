# Third-party notices

Yapnip is MIT licensed (see `LICENSE`). Some files copy or adapt code from Talkify, Yap, Megaphone, Blitztext and FreeFlow for dictation, and from Yogurt, audiotap, SystemAudioKit and AudioCap for Notetaker. The sections below list the source files and license texts. Source headers and the Notetaker entries give donor commits. The build script copies this file to `Yapnip.app/Contents/Resources/THIRD_PARTY_NOTICES.md` before signing.

Only permissively licensed code is included. VoiceInk and TypeWhisper (GPL-3) were studied for behaviour only; Yapnip contains none of their code. Blitztext is named here only as the source of adapted code; Yapnip does not use its name or branding. Notetaker's prompts are written for Yapnip.

## Talkify (https://github.com/tornikegomareli/Talkify)

License: MIT. Copyright (c) 2026 Tornike Gomareli.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterCore/Gesture/GestureMachine.swift (`TriggerKeyTracker`) | Talkify/Input/KeyBindings.swift (`deviceMasks`), Talkify/Input/GlobalKeyEventMonitor.swift (`isModifierKeyDown`) | adapted |
| Sources/UtterApp/Hotkey/EventTapMonitor.swift | Talkify/Input/GlobalKeyEventMonitor.swift (`start`, `process`: tap creation and re-enable on tap-disabled events) | adapted |

```
MIT License

Copyright (c) 2026 Tornike Gomareli

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Yap (https://github.com/FrigadeHQ/yap)

License: MIT. Copyright (c) 2026 Frigade, Inc.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Insertion/PasteboardSnapshot.swift | Sources/Services/TextInjector.swift (`PasteboardSnapshot.capture`, `restore`; session marker check in `scheduleRestore`) | adapted |
| Sources/UtterApp/Insertion/SyntheticKeys.swift | Sources/Services/TextInjector.swift (`postSyntheticPaste`: private event source, four-event Command sequence, `NX_DEVICELCMDKEYMASK`; `waitForModifiersToClear`) | adapted |
| Sources/UtterApp/Insertion/PasteInserter.swift | Sources/Services/TextInjector.swift (`deliver`: permission and secure input checks, write, modifier wait, paste, guarded restore) | adapted |
| Sources/UtterApp/Insertion/SecureInput.swift | Sources/Services/SecureInput.swift | adapted |
| Sources/UtterCore/Audio/AudioCodec.swift (`PCMResampler.downmix`) | Sources/Services/AudioDownmix.swift (`toMono`: average every channel, interleaved or not) | adapted |
| Sources/UtterCore/Text/FaithfulnessGuard.swift (`isFaithful`) | Sources/Services/TranscriptCleanupService.swift (`isFaithful`: share of significant output words found in the input or the vocabulary) | adapted |

```
MIT License

Copyright (c) 2026 Frigade, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Megaphone (https://github.com/Kuberwastaken/megaphone)

License: MIT. Copyright (c) 2026 Kuber Mehta (Megaphone); Copyright (c) 2026 Zach Latta (FreeFlow).

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Insertion/KeyboardLayout.swift | Sources/AppState.swift (`keyCodeForCharacter`: `UCKeyTranslate` search over key codes) | adapted |
| Sources/UtterApp/Insertion/PasteInserter.swift | Sources/AppState.swift (`writeTranscriptToPasteboard`: clipboard-manager marker types) | adapted |
| Sources/UtterApp/Insertion/PasteboardSnapshot.swift | Sources/AppState.swift (`restoreClipboardIfNeeded`: restore while the pasteboard still holds exactly the written text) | adapted |
| Sources/UtterApp/Insertion/AXHelpers.swift | Sources/AppContextService.swift (`accessibilityElement`, `accessibilityRawString`, `accessibilityRange`) | adapted |
| Sources/UtterApp/Insertion/AXContextProvider.swift | Sources/AppContextService.swift (`textBeforeCaret`, `selectedText`: caret text reads and the secure-field check) | adapted |

```
MIT License

Copyright (c) 2026 Kuber Mehta (Megaphone)
Copyright (c) 2026 Zach Latta (FreeFlow)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Blitztext (https://github.com/cmagnussen/blitztext-app)

License: MIT. Copyright (c) 2026 Blitztext contributors.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Persistence/KeychainStore.swift | BlitztextMac/Services/KeychainService.swift (`baseQuery`, `readStoredKey`, `addKey`: generic password query shape, found, missing or unavailable read, add with `kSecAttrAccessible`) | adapted |
| Sources/UtterCore/Text/HallucinationGuard.swift | BlitztextShared/Transcription/HallucinationFilter.swift (English `credits` and `doubtfulPhrases` lists, whole-sentence credit removal, `phraseKey` normalization) | adapted |
| Sources/UtterCore/Text/FaithfulnessGuard.swift (`refuses`) | BlitztextShared/AI/RewriteGuard.swift (English `refusalPatterns`; a refusal counts only when the source has none) | adapted |

```
MIT License

Copyright (c) 2026 Blitztext contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## FreeFlow (https://github.com/zachlatta/freeflow)

License: MIT. Copyright (c) 2026 Zach Latta.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Audio/LevelMeter.swift | Sources/LiveAudioLevelNormalizer.swift (noise floor and peak ceiling tracking, gate and attack and release blends; Megaphone ships the same file) | adapted |
| Sources/UtterCore/Groq/RateLimitParsing.swift (`parseDuration`, `cooldownAfterRateLimit`) | Sources/LLMCooldownManager.swift (`parseGroqDuration`; the daily reset before `retry-after` in `rateLimitCooldown`) | adapted |
| Sources/UtterCore/Quota/QuotaTracker.swift (cooldown tiers) | Sources/LLMCooldownManager.swift (cooldowns under an hour in memory, longer ones persisted; skip a model that is cooling down) | adapted |

```
MIT License

Copyright (c) 2026 Zach Latta

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Yogurt (https://github.com/FrigadeHQ/yogurt)

License: MIT. Copyright (c) 2026 Frigade. Read at commit e48167c434312f9f0eef9889229e63b1485107db.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Meeting/Capture/SystemAudioTap.swift | app/native/yogurt-audio/main.swift (`yogurtProcesses`, `SystemAudio`: a global tap with the app's own process left out, a private aggregate device clocked by the default output with the output as main sub-device, tap auto start off and drift compensation, the last buffer whose channel count matches the tap, the aggregate's nominal rate trusted over the tap's, rebuilds on rate and format changes, the teardown) | adapted |
| Sources/UtterApp/Meeting/Capture/AudioCapturePermission.swift | app/native/yogurt-audio/main.swift (`audioCapturePermission`, `requestAudioCapture`, lines 330 to 342: TCC preflight and request for `kTCCServiceAudioCapture` through `dlopen`) | adapted |
| Sources/UtterApp/Meeting/Capture/MeetingMicSource.swift | app/native/yogurt-audio/main.swift (`Mic`, `matchRate`, `restart`: a microphone next to a call app without voice processing, the input unit's client rate set to the hardware rate, a restart of the same engine after a configuration change) | adapted |
| Sources/UtterApp/Meeting/Capture/MeetingRecorder.swift, Sources/UtterCore/Meeting/Capture/CaptureRules.swift | app/native/yogurt-audio/main.swift (`retryMic`: the microphone tried again after 1, 2 and 4 s, then every 5 s for the whole recording, and a chosen mic that keeps failing gives way to the default) | adapted |
| Sources/UtterApp/Meeting/Detect/CallMonitor.swift | app/native/yogurt-mac/main.swift (`enclosingAppId`: the outermost .app in a process's path as the process's app) | adapted |
| Sources/UtterApp/Meeting/Detect/CallProbe.swift | app/native/yogurt-mac/main.swift (`windowNumber`, `callWindowOutOfSight`, `axCopy`: compare window numbers with the window server to track Zoom across Spaces and full screen, and find its video tiles within 14 levels) | adapted |
| Sources/UtterCore/Meeting/Detect/MeetingAppCatalog.swift | app/native/yogurt-mac/main.swift (`callWindows`, `enclosingAppId`: Zoom's meeting window match, the outermost .app in a process's path as its app), app/src/main/callNames/parse.ts (`ZOOM`, `zoomTile`: Zoom's video tile words, in Zoom's languages) | adapted |
| Sources/UtterCore/Meeting/Transcript/EchoDedupe.swift | app/src/main/asr/echo.ts (the 1.5 s window, the word-share thresholds by line length, the speakers' tail, the check against several lines joined, the rule for one and two word scraps, the acknowledgement list) | adapted (rules reimplemented) |
| Sources/UtterCore/Meeting/Notes/SummaryEngine.swift | app/src/main/notes/enhance.ts (`oneMic`: everyone in one room on one microphone when the call side says under a tenth of the words) | adapted |

```
MIT License

Copyright (c) 2026 Frigade

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## audiotap (https://github.com/danielkosten/audiotap)

License: MIT. Copyright (c) 2026 Daniel Kosten. Read at commit c5a7d4affc9991cf7af4a1d69a63ac32c9992015.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Meeting/Detect/CallMonitor.swift | audioprocs.swift (per-process listeners, registered again whenever the process list changes) | adapted |
| Sources/UtterApp/Meeting/Capture/SystemAudioTap.swift | audiotap.swift (a fresh aggregate device UID for every build; rebuilds when the default output changes) | adapted |

The license text is reproduced exactly as the repository ships it.

```
MIT License

Copyright (c) 2026 Daniel Kosten

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT Daniel KostenS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## SystemAudioKit (https://github.com/pieralukasz/SystemAudioKit)

License: MIT. Copyright (c) 2026 Lukasz Piera. Read at commit f3c76931a618dc7a960950aee2ec93362f0f92fb.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterCore/Meeting/Capture/TrackAligner.swift | Sources/SystemAudioKit/AlignedTrackWriter.swift (the 80 ms gap tolerance, silence up to the host-time position of a late buffer, every track padded to the stop time) | adapted |

```
MIT License

Copyright (c) 2026 Lukasz Piera

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## AudioCap (https://github.com/insidegui/AudioCap)

License: BSD-2-Clause. Copyright (c) 2024 Guilherme Rambo. Read at commit 6f609e8ad1b1e11fa0e8edbe91864cb099f00de3.

| Yapnip file | Donor file | Copied or adapted |
|---|---|---|
| Sources/UtterApp/Meeting/Capture/AudioCapturePermission.swift | AudioCap/ProcessTap/AudioRecordingPermission.swift (`TCCAccessPreflight` and `TCCAccessRequest` for `kTCCServiceAudioCapture` through `dlopen`; the Yapnip file keeps this notice in its header) | adapted |

```
Copyright (c) 2024 Guilherme Rambo

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

- Redistributions of source code must retain the above copyright notice, this
  list of conditions and the following disclaimer.

- Redistributions in binary form must reproduce the above copyright notice,
  this list of conditions and the following disclaimer in the documentation
  and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
