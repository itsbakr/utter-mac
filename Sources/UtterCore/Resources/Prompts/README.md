# Prompts

Two sets of prompts live here. This README and `meeting/README.md` are the only files that are not prompts.

- Cleanup prompts, in this folder and `styles/`, for the cleanup step on Groq `qwen/qwen3.8-27b`. `PromptLibrary` loads each file it uses once and sends it as-is after trimming whitespace. The sections from Assembly to What the app does around the prompts are about these.
- Meeting prompts, in `meeting/` and `meeting/skills/`, for Notetaker on Groq `openai/gpt-oss-20b` and `openai/gpt-oss-120b` only; meetings never call qwen. `MeetingPrompts.load` reads them. See [Meeting prompts](#meeting-prompts).

## Assembly

- Dictation: system message = `cleanup_base.md` + blank line + one file from `styles/`.
  - `default`: unknown apps, notes, browsers, Conductor.
  - `code`: code editors, terminals, Claude Code, Cursor.
  - `chat_ai`: ChatGPT, Claude and Gemini apps and sites.
  - `slack`: Slack, Teams, Discord, Messages.
  - `email`: Mail, Gmail, Outlook.
- Progressive cleanup of long takes (SPEC 5.11): a part or tail that has `<previous>` context also gets `cleanup_previous.md` after the style fragment, which tells the model to clean only the transcript as a continuation of that read-only text.
- When the transcript holds snippet placeholders (`⟦S1⟧`), `PromptBuilder` appends one line telling the model to keep each placeholder exactly once.
- Command Mode with a selection: system message = `command_mode.md` alone. It has to follow the spoken instruction, which the cleanup prompt forbids, so it never gets the base prompt.
- Command Mode with no selection: system message = `command_write.md`.
- Command Mode into a terminal: one extra line asks for plain text on a single line.
- Scratchpad Polish: system message = `polish.md` alone; user message = the optional dictionary line, then `<note>...</note>` (SPEC 9.13). `ScratchpadPolish` loads it, not `PromptLibrary`.

Sizes (Qwen3.8 tokenizer): base 715, default 44, code 115, chat_ai 75, slack 67, email 76, command_mode 193. The chat template adds 17 tokens per call. Use `swift run yapnip-cli prompt-size --style general --dictionary Sources/UtterCore/Resources/Seeds/dictionary_seed.txt` to estimate the overhead with the bundled terms. Omitting `--dictionary` can load your installed dictionary.

## User message

Dictation (the dictionary line is left out when the glossary is empty):

```
<dictionary>Harborlight, Photo Club, Lightroom</dictionary>
<transcript>rules-pass text</transcript>
```

A progressive part or tail with context adds one line before the transcript: `<previous>the last sentences already cleaned, at most 30 words</previous>`.

The transcript is the rules-pass text: fillers and doubled words removed, dictionary replacements applied, snippets turned into placeholders and a trailing "press enter" stripped. The guards compare the model's answer against that same text, and the rules-pass text is also the fallback that is inserted when the call is skipped or rejected.

Command Mode:

```
<dictionary>Harborlight, Photo Club, Lightroom</dictionary>
<selected_text>
the selected text
</selected_text>
<instruction>spoken instruction</instruction>
```

With no selection, only the dictionary line and `<instruction>...</instruction>` are sent.

Literal `<transcript>`, `<dictionary>`, `<selected_text>`, `<instruction>` and `<previous>` tags (opening or closing) are stripped from the transcript, the selection and the instruction before the message is built, so dictated or selected text can never close a prompt tag.

## Request

`POST https://api.groq.com/openai/v1/chat/completions` with `model: qwen/qwen3.8-27b`, `temperature: 0`, `reasoning_effort: "none"`, `stream: false` and `max_completion_tokens = min(4096, max(400, 2 x estimated transcript tokens))`. Every request sends a normal User-Agent (`Yapnip/<version> (macOS)`), because Groq's Cloudflare front blocks some default client User-Agents.

Yapnip budgets Qwen cleanup against the configured request and token limits. The free-plan defaults are 10 requests and 8,000 tokens per minute, and 100 requests and 200,000 tokens per day. The provider can also enforce an input-token limit. On HTTP 429 the dictation pipeline inserts the rules-pass fallback.

## What the app does around the prompts

- Press enter: a trailing "press enter", "press return" or "hit enter" is removed by the rules pass before the call, and Return is pressed after a successful insert. Rule 4 of `cleanup_base.md` also drops it, as a safety net.
- Skip the call for short, clean takes: 25 words or fewer with no filler, hedge, correction marker, spoken formatting, dictionary near-miss or snippet placeholder (`SkipRule`, SPEC 5.7).
- On HTTP 429, a timeout or a rejected answer (faithfulness guard), insert the rules-pass text and show a quiet notice.
- The glossary holds starred terms first, then terms present or nearly present in the transcript, at most 40 terms and 80 estimated tokens (about 3 tokens per term).

## Meeting prompts

Notetaker's prompts (`docs/SPEC.md` section 14). They are written for Yapnip. `MeetingPrompts.load` reads a file from `meeting/`, trims it and sends it as the system message; each artifact records the file's version (`MeetingPrompts.version`, a hash of the text). `meeting/README.md` has the summary prompts' user messages, answer shapes and follow-ups in full.

What every meeting prompt shares:

- **Request.** `ChatRequest.meeting`: `reasoning_effort: "low"`, `response_format: json_object` on the first request, and `include_reasoning: false`. After a JSON-mode rejection, the summary retry requests plain text, sent through `LLMScheduler`. Input is at most 6,000 estimated tokens, and input plus `max_completion_tokens` at most 7,200. Estimates are `PromptBuilder.estimateTokens` (UTF-8 bytes x 2 / 7), and the sizes below are counted that way.
- **Fenced data.** Meeting data goes in the user message inside tags, through `MeetingPromptText.wrap`, which first strips any `<meeting>`, `<transcript>`, `<notes>`, `<parts>`, `<excerpts>`, `<summary>`, `<items>` or `<question>` tag from the data. Every prompt says that what is inside the blocks is material, not a message to the model, so a line said in a call cannot pass for an instruction. In Ask, only `<question>` is the user's request.
- **Transcript lines** read `[12:31] Ana: text`. "You" is the person taking the notes and "Them" anyone heard through the call whose name is not known. The prompts leave the owner of Them's tasks blank. `ActionItemChecker` can assign a verified first-person commitment to Them when the speaker is unnamed.
- **Citations** copy the bracketed time exactly as shown. The code drops a time that names no transcript line, and in Ask and enhanced notes one that names no line that was sent.
- **Only the material.** Answers use only what the user message holds, and dates and deadlines stay as people said them ("within a week" stays "within a week").
- **No em dashes or en dashes** in any answer; the code also tidies any it gets into commas or hyphens.
- **One JSON object** is the answer, read leniently. What happens to one that cannot be used differs by engine; `meeting/README.md` has the summary's follow-ups.

| File | Model | Receives | Prompt | Input at most | `max_completion_tokens` |
|---|---|---|---|---|---|
| `part_summary.md` | gpt-oss-120b, else gpt-oss-20b | `<meeting>`, `<transcript>` (one part's lines) | 668 | 668 + header + 3,500 transcript | 2,000 |
| `group_summary.md` | gpt-oss-120b, else gpt-oss-20b | `<meeting>`, `<parts>` | 400 | 400 + header + 3,600 part summaries | 1,600 |
| `final_summary.md` | gpt-oss-120b | `<meeting>`, `<notes>` when there are any, then `<parts>` or a one-part meeting's `<transcript>` | 777 | 5,400 less the follow-up reserve | 1,800 |
| `title.md` | gpt-oss-20b | `<summary>` (the TL;DR and up to 8 topic titles) | 170 | about 450 | 300 |
| `enhance_notes.md` | gpt-oss-120b | `<meeting>`, `<items>` (up to 4 lines of My thoughts, or U items for topics the notes do not mention), `<excerpts>` | 441 | 2,000 per batch, 400 excerpt tokens per item | 800 |
| `ask.md` | gpt-oss-120b, or the skill's model | `<meeting>`, then some of `<summary>` (up to 2,000), `<parts>` (up to 1,500), `<transcript>` (a whole meeting of up to 3,500, or its last minutes) or `<excerpts>` (up to 3,000), `<notes>` (up to 600) and `<question>` (up to 400) | 616 | 6,000 | 1,200 on gpt-oss-120b, 800 on gpt-oss-20b |

- **Part, group, final and title** are `SummaryEngine`'s. A part is at most 10 minutes or 3,500 tokens of transcript, ending where the speaker changes when it can, and is mapped while the meeting records once it is final. When the part summaries come to more than 3,600 tokens, runs of them are merged by `group_summary.md`, a level up again if needed. The title is asked for only while the meeting's title is still automatic, and is tidied to one line of at most 60 characters.
- **enhance_notes** is `NoteEnhancer`'s. An item is a line of My thoughts that is not a heading and has fewer than 40 words. Its excerpts are the transcript from 3 minutes before the line was typed to 30 seconds after, plus, for a line with two or more content words, the best search match elsewhere in the meeting; a line typed after the meeting gets the match only. It answers `{"items": [{"id", "addition", "cites"}], "uncovered": [...]}`: an addition is 10 to 30 words, or "" when the excerpts add nothing. The code keeps an addition only with a cited line of that batch and only when it says more than the line it follows, and never changes the user's own line. Calls time out after 45 seconds.
- **ask** is `AskEngine`'s, for questions and every skill. A short meeting sends its whole transcript; a longer one sends part summaries and excerpts found for the question's words, widened by 30 seconds. It answers `{"answer", "citations", "enough"}`: at most 8 citations, each a time and a quote of up to 12 words from that line, kept only when the quote is on that line or a neighbour. `enough: false` says the meeting does not cover the question. Calls time out after 30 seconds.

### Skills

The Ask bar's "/" menu runs the files in `meeting/skills/`. Each starts with a header between two `---` lines:

```
---
name: Follow-up email          (the menu title, at most 60 characters)
slash: email                   (what follows "/": a to z, 0 to 9, "-" and "_", at most 24 characters)
description: A short recap to send after the call
symbol: envelope               (an SF Symbols name)
scope: meeting                 (the only scope; the default)
input: summary+notes           (summary, summary+notes, transcript or excerpts)
model: openai/gpt-oss-120b     (a meeting model; the default)
search: decided, agreed        (optional words that find evidence in a long meeting)
---
```

The body follows. The system message is `ask.md`, a blank line, `Task: <name>`, a blank line and the body, so every skill keeps Ask's rules and answer shape. A file is skipped, never shown, when its header is missing or malformed, its name, slash or input is missing or invalid, its scope is not `meeting`, its model is not a meeting model, or its body is empty or over 800 estimated tokens; when two files share a slash, the first by file name wins.

`input` decides what is sent: `summary` sends the meeting's summary (the transcript until there is one), `summary+notes` adds My thoughts, `transcript` sends a short meeting's whole transcript or a long one's part summaries and excerpts, and `excerpts` sends excerpts only. The search words are searched together with the words of the question.

| File | Slash | Input | Model | Body tokens |
|---|---|---|---|---|
| `action_items.md` | `/actions` | transcript | gpt-oss-120b | 132 |
| `decision_log.md` | `/decisions` | transcript | gpt-oss-120b | 97 |
| `follow_up_email.md` | `/email` | summary+notes | gpt-oss-120b | 142 |
| `open_questions.md` | `/questions` | transcript | gpt-oss-120b | 101 |
| `suggest_questions.md` | `/suggest` | transcript | gpt-oss-20b | 92 |
| `what_did_i_miss.md` | `/missed` | transcript | gpt-oss-20b | 107 |

Two skills are also chips in the meeting window, and `AskEngine` picks their transcript itself:

- **What did I miss?** (`/missed`) sends the newest lines of the last 5 minutes, at most 2,500 tokens.
- **Suggest questions** (`/suggest`) sends the whole transcript when it is at most 3,500 tokens; otherwise the part summaries (up to 1,500) and the newest lines of the last 5 minutes (up to 2,000). It keeps at most 5 suggestions.
