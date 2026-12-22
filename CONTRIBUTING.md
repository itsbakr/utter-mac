# Contributing to Yapnip

## Suggest a dictation test

Can you think of a sentence where deleting a repeated word would change the meaning? [Submit a fictional example](https://github.com/itsbakr/yapnip/issues/new?template=sentence.yml) with what the speaker said, what Yapnip should type and why. You can do this from any browser.

To contribute a test directly, look in [cleanup_fixtures.json](Tests/UtterCoreTests/Fixtures/cleanup_fixtures.json) for a similar case. Add one new `input`, `expected` and `why` entry for the local cleanup rules. Run `scripts/run-tests.sh --filter RulesPassTests` on a Mac using the setup below. If the case fails, include the failure in an issue or propose a fix with your test. Keep examples invented and avoid changes that require a cloud model to pass the offline suite.

## Report a problem

Include the Yapnip version, macOS version, target app and steps that reproduce the problem. If a sentence comes out wrong, make up a short example and include both the expected and actual text. For a meeting issue, describe whether you used Apple Speech or cloud transcription.

Keep API keys, real transcripts, usernames, private links, audio, databases and screen recordings out of GitHub issues and pull requests. Check logs and screenshots for this information. If a report contains a secret, remove it and revoke the exposed key.

## Build and test

Use an Apple silicon Mac with macOS 26 or later and Xcode 27 (Swift 6.4). The Swift package has no third-party package dependencies. From the source directory, select your Xcode installation if necessary and run the offline suite.

```sh
swift build
scripts/run-tests.sh --no-parallel
```

The tests use synthetic inputs and need no API key or recording permissions. For a focused run, use `scripts/run-tests.sh --filter RulesPassTests`. Set `DEVELOPER_DIR` to your Xcode installation’s `Contents/Developer` directory if you have several versions installed.

The executable products are `Yapnip`, `yapnip-cli` and `yapnip-render`. The Swift module names, source folder names, `UTTER_*` environment variables and local signing identity keep their original spelling. The app uses the same bundle ID and Keychain service as the first public preview.

### Run the app locally

```sh
scripts/build-app.sh
open dist/Yapnip.app
```

Quit other copies first. This build shares the installed app’s local library and Keychain service. `scripts/build-app.sh --install --open` quits a running copy, replaces `~/Applications/Yapnip.app` and launches it. Grant permissions to the copy you plan to use.

For repeat builds, `scripts/make-signing-identity.sh` creates a local signing certificate in your login Keychain. The build script uses it when available. Without it, ad-hoc signing can reset permissions between builds. Keep this certificate local.

### Development data

- Release builds read the saved key from Keychain. A `--debug` build can automatically import a key from the environment or an ignored `.env` file when Keychain has none.
- To try your own starter dictionary in a debug build, set `UTTER_DEV_DICTIONARY_DIR` to a directory containing `default_dictionary.txt` and optionally `heard_as.csv`. The import runs once and only replaces unedited starter terms.
- Live tests use your quota and send inputs to Groq. They require `UTTER_LIVE_TESTS=1` and a Groq key. To include the audio sample test, also set `UTTER_TEST_AUDIO_FILE` to a WAV you intend to upload. Prefer synthesized speech. See [benchmarks](docs/BENCHMARKS.md) for CLI examples.

## Update screenshots

Use `scripts/render-screenshots.sh` on macOS. It renders both appearances from [invented fixtures](Tools/utter-render) into `Assets/Screenshots`. Keep the sample sentences, meeting details, usage counts and timing data fictional. Never copy data from a live user library. Check both appearances after rendering.

## Package the app

Run `scripts/package-release.sh --preview` to create `dist/preview/Yapnip.dmg` and its SHA-256 checksum. This builds a fresh app bundle in a temporary directory and leaves installed and development copies alone. The ad-hoc preview has no Apple notarization. Label it clearly when sharing it with testers.

For a public distribution build, use a Mac with a **Developer ID Application** identity and a configured `notarytool` Keychain profile. Set `UTTER_DEVELOPER_ID` to the full certificate name and `UTTER_NOTARY_PROFILE` to that profile’s name. Run `scripts/package-release.sh --notarize` to sign the app with the hardened runtime, sign the disk image, submit it to Apple, staple and validate the ticket and write `dist/Yapnip.dmg` and its checksum. See [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

Before release, mount the image, drag the app to Applications on a clean test Mac, launch the installed copy and exercise onboarding, a synthetic dictation and an agreed test call. Keep signing keys and notarization credentials out of the repository.

## Submit a change

Keep changes focused, add a regression test and update the relevant [feature guide](docs/FEATURES.md) or [technical reference](docs/SPEC.md). Include the checks you ran. Credit any adapted code in [third-party notices](THIRD_PARTY_NOTICES.md). The [architecture tour](docs/ARCHITECTURE.md) explains the boundaries between the app, UI and core logic.
