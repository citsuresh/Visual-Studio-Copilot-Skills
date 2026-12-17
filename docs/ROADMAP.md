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
- `live-chat`: collapse or group the start and end dividers in the pill, so they are easier to find and do not need scrolling (user, 2026-12-17; to be discussed).
- `live-chat`: echo cancellation, so the agent's own voice is removed from the microphone signal before transcription (today the listener only ignores recognised words that belong to the reply being spoken, and the pill, the listener and the speech process share one audio path). Judged good enough for now (2026-12-17): the echo happens on the person's side of the remote session with an unknown delay, so cancelling it is a large and uncertain change; the filter on the agent's own words, the three-reads rule and the no-restart-on-noise fix cover the cases seen so far.
- `live-chat`: several live chats in parallel, one per Visual Studio instance (user wish, 2026-12-17). Today only one can be active (one microphone). Idea: one machine-wide listener plus a router that writes each finished sentence into the folder of the chosen chat, with a data folder per repo kept outside git tracking; the routing rule is the open question (the Visual Studio window in front was rejected as too easy to get wrong by accident; options are an explicit switch in the pill, push-to-talk per chat, or the repo name at the start of a sentence).
- `live-chat`: a script that extracts a spoken conversation from the chat's raw event log (the `Wait-UserTurn.ps1` results and `Speak-InPill.ps1` texts, between the `LIVE CHAT STARTED` and `LIVE CHAT ENDED` markers) and prints it as a dialogue. Today `vs-chat-history` v15 only describes how to do this by hand; no merge of two histories is needed, because the main chat's event log already holds both, in time order (decided with the user, 2026-12-17).
- `live-chat`: idea only, not decided (user, 2026-12-17): branch and merge. Each live chat would start as a clean chat with a short handoff brief (open items, repo state, rules) and, when closed, write a merge note (decisions, changes, open items) that the main chat reads. Benefit: a small context per turn, so cheaper and faster. Open questions: how much has to be handed over and folded back, and two chats editing the same files (the live branch would mostly talk and plan). Kept as an idea until it is clear how it would work in practice.
- `live-chat`: reopening a finished live chat from the main chat (user wish, 2026-12-17). Safe first step: the stop script writes a readable transcript per live chat (the dialogue with the same markers), and the end-of-session summary links to it with `vscopilot://file` links (a file link only opens a file, it cannot run a script). Second step: a read-only viewer mode of the pill (no microphone) on a chosen finished live chat, scrolled to a marker, started on request. Idea to test: a link to a small localhost web server that either starts the viewer or shows the conversation as a web page with the same cards; untested whether the chat opens such links, and it needs an always-on helper. Also done (2026-12-17): the conversation belongs to the main chat, one data folder per chat id; every live chat started from that chat continues it, with divider cards for each start and end (`Start-LiveChat.ps1 -Chat`, `-Clear`; the pill's Clear view only hides the cards).
