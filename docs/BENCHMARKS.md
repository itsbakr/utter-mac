# Benchmarking Yapnip

Use the same clips, dictionary, style and model for each run. Change one setting at a time. The numbers in [Features](FEATURES.md#2-pipeline-and-latency) are design targets. Timing depends on the Mac, network, model load and how often Yapnip skips cleanup.

## Offline checks

From the repository root with Xcode 27 selected, estimate the cleanup prompt size, inspect the local rules pass and model the cost of a meeting.

The commands use the bundled starter terms. Without an explicit `--dictionary`, the CLI can load the installed app's dictionary and snippets. Set `seed` once in the shell where you run these examples.

```sh
seed=Sources/UtterCore/Resources/Seeds/dictionary_seed.txt
swift run yapnip-cli prompt-size --style general --dictionary "$seed"
swift run yapnip-cli clean "Um send the the agenda by Friday" --no-llm --dictionary "$seed"
swift run yapnip-cli meeting budget --minutes 60
```

The meeting budget assumes both tracks go to Whisper. It shows the cost of shorter chunks while the meeting window is visible and longer chunks in the background. Chunks transcribed by Apple Speech use no Whisper quota. See [Free-plan budget](FEATURES.md#4-free-plan-budget) for the assumptions and the capacity reserved for dictation.

## Prepare a dictation comparison

1. Record a few short clips and at least one longer than 90 seconds. Include pauses, self-corrections and a mix of proper nouns, numbers and ordinary words. Use invented examples that you have permission to send to Groq.
2. Write a verbatim transcript of each clip and a separate example of the text you want pasted. Mark terms, URLs and numbers that must survive cleanup.
3. Keep recordings, references, dictionaries and CLI reports outside the repository. Reports can include complete transcripts and model responses.

### Live runs

Set `GROQ_API_KEY` in your environment or use a local, ignored `.env` file. **Every transcription command below sends audio to Groq**, including `--no-llm`, which skips only the cleanup model. Cleanup can also send the transcript and glossary. Each run uses your organization's quota.

Replace the sample paths with your files. Start with the same short clip on both models, then enable cleanup and repeat.

```sh
swift run yapnip-cli transcribe ~/yapnip-test/short.wav --dictionary "$seed" --model turbo --no-llm
swift run yapnip-cli transcribe ~/yapnip-test/short.wav --dictionary "$seed" --model v3 --no-llm
swift run yapnip-cli transcribe ~/yapnip-test/short.wav --dictionary "$seed" --model turbo --runs 3 --json
```

To test the dictionary, compare the starter terms with a synthetic list by replacing `"$seed"` with `~/yapnip-test/terms.json`. To compare progressive cleanup with a single cleanup, replay a long clip at normal speed. The two cleanup paths share the Whisper transcript.

```sh
swift run yapnip-cli transcribe ~/yapnip-test/long.wav --dictionary "$seed" --realtime --progressive both --json
```

## Read the results

| Question | What to check |
|---|---|
| Did Whisper hear the words? | Compare the raw transcript with the verbatim reference. Word error rate is substitutions plus insertions plus deletions, divided by reference words. Apply the same case, number and punctuation normalization to both. |
| Did cleanup preserve meaning? | Compare the rules pass and final text with the intended insertion. Check for lost terms, changed numbers, duplicate phrases, missed corrections and words added by the model. Score useful filler removals separately from transcription errors. |
| How long did release take? | Compare the key-up and cleanup times. A CLI replay measures processing without the paste into another app. For insertion timing, use **Insights** in Yapnip and compare the same recording-length buckets. |
| Did progressive cleanup help? | Check how many parts were actually used and whether a fallback occurred. Compare the release time, final text and token totals of both paths. |
| How much quota did it cost? | Count requests per model, uploaded audio seconds and chat tokens. Repeated runs, retries and extra chunks can consume multiple requests for one clip. |

## Share a report

Give the Yapnip version or commit, macOS version, Mac model, microphone type, model names, selected style, number of clips, length ranges and number of runs. Mention whether the connection was cold or warm. Include skipped calls, errors and fallbacks. For a small sample, list individual timings. For a larger run, include the median and 90th percentile.

Share aggregate results or synthetic examples. Remove keys, filenames, device identifiers, personal dictionary terms, transcripts and actual meeting content before posting an issue.

For meeting summaries, [the prompt evaluation guide](../Sources/UtterCore/Resources/Prompts/meeting/README.md#measuring-a-change) describes opt-in live tests with synthetic meetings, including checks for missed commitments and unsupported citations.
