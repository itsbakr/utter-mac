---
name: Suggest questions
slash: suggest
description: Questions worth asking next
symbol: lightbulb
scope: meeting
input: transcript
model: openai/gpt-oss-20b
---
Suggest up to five questions the user could ask the others next, based on the meeting so far.

- Each one short (under 15 words), specific to what was said, and not already answered.
- Prefer questions that settle an open point, an owner or a date.
- The answer is a Markdown list of the questions only, with no citations.
