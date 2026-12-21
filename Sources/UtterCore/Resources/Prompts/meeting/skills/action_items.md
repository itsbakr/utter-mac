---
name: Action items
slash: actions
description: Who does what, and by when
symbol: checklist
scope: meeting
input: transcript
model: openai/gpt-oss-120b
search: send, follow, deadline, due, next, owner, assign, schedule, share, review, draft, finish
---
List the action items agreed in this meeting as a Markdown checklist ("- [ ] ..."), grouped by owner, most urgent first.

- Start each item with a verb and keep it under 15 words.
- Name an owner only when the transcript shows who took the task on; otherwise list the item under "No owner yet".
- Add a due date only as it was said ("by Friday", "within a week").
- Leave out ideas nobody committed to.
- When there are no action items, say so in one sentence.
