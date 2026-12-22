# Meeting summary prompts

The prompts `SummaryEngine` sends to Groq's gpt-oss models for a meeting's summary (SPEC 14.12 and 14.14). Written for Yapnip. `MeetingPrompts.load` reads each file, trims it and sends it as the system message; artifacts record the file's version (`MeetingPrompts.version`, a hash of the text), so a changed prompt maps parts again. This README is not a prompt.

Every call is `ChatRequest.meeting`: `reasoning_effort: "low"`, `response_format: json_object` (but for the retry after Groq refuses JSON mode, below), `include_reasoning: false`, through `LLMScheduler`, with input at most 6,000 estimated tokens and input plus `max_completion_tokens` at most 7,200. Estimates are `PromptBuilder.estimateTokens` (UTF-8 bytes x 2 / 7). Meetings never use the dictation cleanup model.

## The prompts

| File | Model | Reads | Prompt | Input at most | `max_completion_tokens` | Work key |
|---|---|---|---|---|---|---|
| `part_summary.md` | gpt-oss-120b, else gpt-oss-20b | `<meeting>`, `<transcript>` | 668 | 668 + header + 3,500 transcript | 2,000 | `<meeting>/part/<n>` |
| `group_summary.md` | gpt-oss-120b, else gpt-oss-20b | `<meeting>`, `<parts>` | 400 | 400 + header + 3,600 part summaries | 1,600 | `<meeting>/group/<n>` |
| `final_summary.md` | gpt-oss-120b | `<meeting>`, `<notes>`, `<transcript>` or `<parts>` | 777 | 5,400 less the follow-up reserve | 1,800 | `<meeting>/summary` |
| `title.md` | gpt-oss-20b | `<summary>` | 170 | about 450 | 300 | `<meeting>/title` |

Prompt sizes are estimated tokens. Every input also keeps room for the longest follow-up below (`SummaryEngine.followUpReserve`), so a retry is never too large. `SummaryPromptBudgetTests` checks every call at worst-case inputs.

Part maps and group merges are asked of gpt-oss-120b, which kept commitments the 20b maps dropped (below). `LLMScheduler` sends one to gpt-oss-20b instead when 120b has no room for it: when the call would take 120b's day past half its tokens or requests (`largeMapDailyShare`, 100,000 tokens on the free plan), when its minute cannot take the call now, when other work waits for it, or while another map is on it. The rest of 120b's day stays with the final summaries, the enhanced notes and Ask, and the title stays on 20b. A stored map is reused whichever model wrote it. 120b reasons more than 20b at low effort: one part took 1,349 completion tokens, 782 of them reasoning, so the caps are 2,000 and 1,600.

## User messages

Meeting data is always fenced with `MeetingPromptText.wrap`, which first strips any meeting tag from the data, so a line said in a call cannot close a fence or pass for an instruction.

`<meeting>` holds what is known, one row each, rows left out when unknown:

```
Title: Garden committee          (only a title the user or the calendar gave)
App: Zoom
People: Ana, Ben                 (attendees and renamed speakers, at most 12)
Room: one microphone             (Them says under a tenth of the words)
Part: 20:00 to 29:58             (part maps)
Span: 0:00 to 38:12              (group merges)
Length: 52 min                   (the final summary)
Transcript: partial, up to 41:10 (a summary written before the transcript was complete)
```

- Part map: `<meeting>` and `<transcript>`, the part's lines as `[12:31] Them: text` (`MeetingTranscriptText.line`).
- Group merge: `<meeting>` and `<parts>`, consecutive part summaries in the reduce form below.
- Final summary: `<meeting>`, `<notes>` when My thoughts has text (at most 800 tokens: whole when it fits, else every heading and the first line under it, then the other lines in order while they fit), then `<parts>` (part or group summaries) or, for a meeting that is a single part, `<transcript>` with all its lines.
- Title: `<summary>`, the TL;DR and up to 8 topic titles.

A part map or group merge can copy an open question from its prompt example. The engine keeps an exact example question only when its words appear in that part or group's transcript.

Part and group summaries reach the next step as text:

```
## Part 2 (10:02 to 19:58)
Topic: Spring planting
- Tomatoes go in after the last frost [12:31]
Decisions:
- Open the garden on 12 April [14:02]
Actions:
- You: order the seed trays (due: by Friday) [15:40] "I'll order the seed trays by Friday"
Questions:
- Who keeps the shed key? [18:10]
```

## Answers

Part map and group merge (the `PartSummary` shape):

```json
{"topics":[{"title":"...","bullets":[{"text":"...","cites":["12:31"]}]}],
 "decisions":[{"text":"...","cites":["12:31"]}],
 "actions":[{"task":"...","owner":"You","due":"by Friday","cite":"12:31","quote":"..."}],
 "questions":[{"text":"...","cites":["12:31"]}]}
```

Final summary (the `MeetingSummaryDoc` shape):

```json
{"tldr":"...","topics":[...],"decisions":[...],
 "action_items":[{"task":"...","owner":"You","due":"within a week","cite":"12:31","quote":"..."}],
 "open_questions":[...]}
```

Title: `{"title":"..."}`, tidied to one line of at most 60 characters.

Answers are read with `MeetingLLMOutput.jsonObject` (`SummaryEngine.jsonObject` first drops a stray quote before an object in a list, `},"{"title"`, which gpt-oss writes now and then in compact JSON) and lenient decoding (a string where an object was asked, `actionItems` for `action_items`, a lone cite). Cited times must name a transcript line (the line shown at that second, or the nearest start within 3 s); others are dropped. Text is tidied to one line: a long dash becomes a comma, and the other dashes and hyphens the models write (gpt-oss likes the non-breaking hyphen) a plain hyphen. Action items then go through `ActionItemChecker`.

## Follow-ups

An answer that is not the JSON asked for (not JSON, cut off at the token cap, rejected by Groq's JSON mode, without the fields, or with other sections or plain text inside a list) is asked again once with one line appended:

```
Your last answer could not be used: <the problem>. Answer again with only the JSON object the instructions describe.
```

Groq validates JSON mode itself and can refuse an answer with HTTP 400. When that response has code `json_validate_failed` and supplies `failed_generation` as text, `SummaryEngine` reads the attempted answer through its existing JSON repair and validation. If it still needs a retry, it asks for JSON with JSON mode off and reads the object from the text. A list answer whose sections were put back (`WireRepair`) is kept when the retry is no better. If the retry fails too, the same request goes out once more without JSON mode, asking for Markdown in the layout `SummaryMarkdown` writes (`**TL;DR** ...`, `### <topic>`, `### Decisions`, `### Action items` with `- [ ] **Name or You:** task (due) [mm:ss] "quote"`, `### Open questions`). A title is asked for as plain text. An answer still unreadable fails the call with `SummaryError.malformed`. A cut-off answer is first retried by `LLMScheduler` with a higher cap when the model's minute has room for it.

## Measuring a change

`SummaryQualityLiveTests` (opt-in, `UTTER_LIVE_TESTS=1`) sends four made-up meetings through the real `SummaryEngine`, `LLMScheduler` and `GroqClient`: a concert plan with three renamed speakers (nine minutes, one part, so the final step reads the transcript), a workshop move over three parts, a podcast plan with four dated commitments each for You and Grace, and a party plan whose tasks and decisions look alike. Each meeting lists what a careful note taker would write down. The test prints the part summaries and a score line per summary: commitments kept, with the right owner, due date and cited line; tasks filed under Decisions; expected decisions kept; things called decided that were put off or agreed before the meeting; cites on transcript lines. `UTTER_LIVE_CAP` caps the calls a run may send (default 16), `UTTER_SUMMARY_SAMPLES` writes more summaries per meeting, `UTTER_SUMMARY_REPLAY` keeps the part and group answers in a folder (per model, cap and JSON mode), so a change to `final_summary.md` alone costs one call per meeting, and `UTTER_SUMMARY_REQUESTS` writes every request to a folder, to send one again by hand. The maps are scored even when the cap refuses the final step, so `UTTER_LIVE_CAP=0` with replayed maps scores them for free.

What the runs of 8 Dec 2026 showed, for whoever edits these prompts next:

- The part maps decide most of the quality. The final step never dropped a task a part listed, and it copied the parts' decisions almost word for word, so a task a part map files under decisions reaches the summary as a decision. `final_summary.md` asks it to drop a part's decision that repeats one of that part's actions; it did so only some of the time.
- With an owner rule that only said "never Them", the 20b map left out the tasks Them took on (all three in the party meeting). Both prompts now say Them's tasks count, with a null owner, and the map kept two of the three.
- A second summary of the same meeting came back word for word the same, so one sample per meeting is enough to compare two prompts on the same meetings.
- One part answer put `"actions"`, `":"` and the list itself inside the `topics` array. That is valid JSON, so JSON mode passed it, and the lenient decoding kept only the topics. The earlier `part_summary.md` answered the same part in the right shape.
- That answer is now asked for again (`problemNested`), and its sections are put back when the second answer is no better.

Later runs the same day, with the maps of the party (12 minutes, two parts) and workshop (23 minutes, three parts) meetings kept:

- The final step on 120b in JSON mode: Groq answered 7 times and refused 2, both times the same party request made from the 120b maps ("Failed to generate JSON", HTTP 400). Answers it took now and then had empty strings between the topic objects (`},"",{"title"`), the party summary from the 20b maps and the first workshop map on 120b among them; reading drops them. Sent as text, the same requests came back as indented JSON that parsed every time, with about half again as many tokens after the reasoning (party 1,157 against 762; workshop 1,362 against 920, 27 tokens short of the 1,800 cap), and the refused party request came back readable on the text retry. Asked for one-line JSON as text, 120b put a stray quote before 8 of 9 topic objects, every one after the first (`},"{"title"`): the slip JSON mode either turns into empty strings or refuses. So the first answer stays in JSON mode, which is shorter, and the retry after a refusal goes as text.
- A JSON-mode answer cut at its cap came back as HTTP 200 with `finish_reason: "length"` and a shorter object that still parsed: the workshop summary at 1,100 tokens kept only `tldr` and `topics`, a 120b map at 1,000 only `topics`. `LLMScheduler` sends such an answer again with a higher cap when the minute has room.
- Maps on 120b, scored on the same parts: the workshop kept 10 of 10 commitments under actions where 20b kept 9 (it missed "I'll ask her for a price this week"), wrote no task for "Then we move on Sunday the ninth", and caught "I'll say Sunday the ninth in my email". In the party meeting both models filed "I can run the games" under decisions, 20b as "You will run the games", 120b as "Games will be run by Them". The 20b map also turned "And keys. We only got one key from the landlord." into the prompts' example question ("Who keeps the shed key?"), which reached the summary; no 120b map did.
- On the same five parts, 120b maps took 1,117 to 2,539 tokens a part (1,881 on average) against 1,055 to 1,934 for 20b (1,521), about a quarter more (120b reasoned for up to 782 tokens a part). These made-up meetings say about 300 words in ten minutes, about a quarter of what people say in a real meeting, so a real meeting hour (six full parts) would take an estimated 24,000 to 33,000 tokens of 120b maps and 5,000 to 7,000 for the final step. Half of 120b's day on the free plan (100,000 of 200,000) covers the maps of three to four such hours; after that the maps go to 20b, and the rest of 120b's day (background work stops at 85%) stays with the summaries, the enhanced notes and Ask.
- An "I can" said on the call side came out with no owner, because Them was never an owner. `ActionItemChecker` now makes Them the owner of a first person line of the call side nobody named, as it makes You the owner of one on the You track.
