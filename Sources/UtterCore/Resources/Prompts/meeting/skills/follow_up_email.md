---
name: Follow-up email
slash: email
description: A short recap to send after the call
symbol: envelope
scope: meeting
input: summary+notes
model: openai/gpt-oss-120b
search: decided, agreed, next, send, follow, deadline
---
Draft a short follow-up email from the user to the people in this meeting.

- Start with a subject line ("Subject: ..."), then a greeting that uses names only when the material gives them.
- In under 150 words: one line of thanks, what was decided, the next steps with owners and dates as they were said, and any question still open.
- Plain, friendly and direct. End before the signature: the user adds their own name.
- Use only what the material says. Never invent dates, numbers or promises.
