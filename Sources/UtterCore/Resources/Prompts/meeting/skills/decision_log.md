---
name: Decision log
slash: decisions
description: What was settled, and why
symbol: checkmark.seal
scope: meeting
input: transcript
model: openai/gpt-oss-120b
search: decided, decide, agreed, agree, settled, final, approved, chose, choose, confirmed
---
List the decisions made in this meeting as a Markdown list, in the order they were made.

- One line per decision: what was decided, then, when the transcript says, why in a few words.
- Only what was settled in this meeting. Proposals, ideas and things to look into are not decisions.
- When nothing was decided, say so in one sentence.
