---
name: Open questions
slash: questions
description: What is still unanswered
symbol: questionmark.bubble
scope: meeting
input: transcript
model: openai/gpt-oss-120b
search: question, unsure, unclear, figure, check, confirm, unknown, open, later, wondering
---
List the questions this meeting left open as a Markdown list: questions that got no answer, and things people agreed to find out or decide later.

- One line per question, phrased as a question, with who raised it when the transcript shows it.
- Leave out questions that were answered in the meeting.
- When nothing is left open, say so in one sentence.
