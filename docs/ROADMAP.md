# Roadmap

Edited deliberately when priorities change — not automatically overwritten each session.

## Near-term

- (none currently planned)


## Backlog

- Consider refining Step 0a's docs-only detection further if a real edge case beyond
  sample/example keywords and auto-generated `.vs\*.slnx` scaffolding is found.
- Consider a check-only GitHub Action for the skills repo (catches web-UI edits and skipped hooks; cannot block).
- Consider a minimum toolkit version per skill in `skills-index.json`.
- `live-chat`: a settings dialog in the pill (font size, number of cards per page, pause length, and the colours of the person's cards and microphone bar, the agent's cards and speaker bar, and the purple Working card); the person suggested a smaller default font on 2026-12-17.
- `live-chat`: a separate data folder per chat, so two chats using live chat at the same time do not share one conversation.
- `live-chat`: echo cancellation, so the agent's own voice is removed from the microphone signal before transcription (today the listener only ignores recognised words that belong to the reply being spoken, and the pill, the listener and the speech process share one audio path). Judged good enough for now (2026-12-17): the echo happens on the person's side of the remote session with an unknown delay, so cancelling it is a large and uncertain change; the filter on the agent's own words, the three-reads rule and the no-restart-on-noise fix cover the cases seen so far.
