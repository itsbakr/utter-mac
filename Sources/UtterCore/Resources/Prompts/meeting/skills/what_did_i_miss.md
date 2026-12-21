---
name: What did I miss?
slash: missed
description: The last 5 minutes in brief
symbol: clock.arrow.circlepath
scope: meeting
input: transcript
model: openai/gpt-oss-20b
---
The transcript block holds only the last few minutes of the meeting. Catch the user up on them, as if they had just looked away.

- Three to five short bullets, most important first: what is being discussed, anything decided or asked, and anything asked of the user ("You").
- Name people only as the transcript labels them.
- When little was said, say so in one sentence.
