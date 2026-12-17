# Roadmap

Edited deliberately when priorities change — not automatically overwritten each session.

## Near-term

- (none currently planned)


## Backlog

- Consider refining Step 0a's docs-only detection further if a real edge case beyond
  sample/example keywords and auto-generated `.vs\*.slnx` scaffolding is found.
- Consider a check-only GitHub Action for the skills repo (catches web-UI edits and skipped hooks; cannot block).
- Consider a minimum toolkit version per skill in `skills-index.json`.
- `live-chat`: a settings dialog in the pill (font size, number of cards per page, pause length, colours); the person suggested a smaller default font on 2026-12-17.
- `live-chat`: draw the cards directly on the canvas instead of one window per card, which would remove the remaining flicker when many cards scroll (paging and a 20-card window reduce it but do not remove it).
- `live-chat`: a separate data folder per chat, so two chats using live chat at the same time do not share one conversation.
