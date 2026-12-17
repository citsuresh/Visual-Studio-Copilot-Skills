---
name: live-chat
description: 'Optional spoken two-way conversation with the person at the machine: a live microphone transcriber (the Nemotron model of the VS Copilot Chat Voice extension, running locally) plus a floating chat window (the pill) that shows their speech and the agent replies as cards, with the reply spoken aloud and the spoken word highlighted. Use when the user says "start live chat", "live chat", "talk to me", "let us have a conversation", "stop live chat" or "end live chat", and also when the user asks to recall, find or continue something that was said in an earlier live chat or spoken conversation (read the saved conversation files, see "Recalling a live chat"). Off by default; applies to the current chat only. Replies are spoken and shown through Speak-InPill.ps1, never through read-aloud.'
---

# Live chat (spoken conversation)

**CURRENT_SKILL_VERSION = 1**

Changelog:

- v1 - First version, saved from a working session. Live microphone transcription with a floating chat window, spoken replies with word highlight, mic and voice mute, barge-in (the agent stops speaking when the person speaks three or more words), close-stops-speech, progress updates with a separate Working indicator, and `Wait-UserTurn.ps1` so no spoken sentence is missed, an automatic acknowledgement of questions asked while the agent is busy, and a speech lock so two voices never overlap.

## What it is

Two scripts run on the person's machine and a third speaks the agent's replies:

| Script (in `scripts\`) | Role |
| --- | --- |
| `live_transcribe.py` | Records the default microphone, streams it to the local Nemotron worker of the VS Copilot Chat Voice extension and writes the live words, finished sentences and a status file. |
| `live_chat_pill.py` | Floating always-on-top chat window: the person's speech (green cards, right), the agent's replies (blue cards, left), a "Thinking" card, mic and voice mute buttons, a resize grip and a close X. |
| `Speak-InPill.ps1` | Adds the agent's reply as a card and speaks it (System.Speech through `Talk.cs`), highlighting the word being spoken. Stops when the person speaks. |
| `Start-LiveChat.ps1` | Starts the listener and the pill if they are not already running; prints the `LIVE CHAT STARTED id=...` marker line. |
| `Stop-LiveChat.ps1` | Stops this repo's live chat, writes the end marker to `sessions.jsonl` and prints the `LIVE CHAT ENDED id=...` marker line. |
| `Wait-UserTurn.ps1` | Prints the person's finished sentences that were not handled yet (waits for one), tracked by timestamp in `handled.txt`. |
| `Watch-Acknowledge.ps1` | Started by `Start-LiveChat.ps1`. Says a short "noted" by itself when the person finishes a sentence while the agent is neither listening (`Wait-UserTurn.ps1` keeps `listening.flag` fresh) nor replying, so the person knows a question was heard during long work. It stops when the listener stops. |
| `Talk.cs`, `ProcessMute.cs` | Speech with word progress; per-process mute of the speech audio session. |

All audio stays on the machine. Conversation files and settings are written to `.live-chat\` in the root of the repo the agent works in (the git root, else the current folder), so it is clear which conversation belongs to which repo: `user_turns.jsonl`, `assistant_turns.jsonl`, `live.txt`, `status.json`, `events.jsonl`, `pill-settings.json`, `voice-volume.txt`, mute flags. `Start-LiveChat.ps1` adds `.live-chat/` to the repo's local `.git\info\exclude`, so git ignores it without changing a tracked file. Delete the folder to remove the conversation. Machine wide there is only the pointer `%USERPROFILE%\.copilot\live-chat\active.json` (owner and data folder of the active live chat), which `Speak-InPill.ps1`, `Wait-UserTurn.ps1` and `Watch-Acknowledge.ps1` use to find the data folder when `-Folder` is not given.

## Requirements (check before starting; report what is missing, do not install silently)

- Windows with Python 3 on `PATH` (`python` and `pythonw`) and the `sounddevice` package.
- The VS Copilot Chat Voice toolkit with its Nemotron worker under `%USERPROFILE%\.copilot\toolkits\VsCopilotChatVoice\bin\<version>\Nemotron\` and the model folder named in `%LOCALAPPDATA%\VsCopilotChatVoice\Settings\global.xml` (the script finds both itself).
- A working default recording device. In a Remote Desktop session the redirected microphone appears as "Remote Audio"; its first audio can arrive after 2 s or more.

## Starting

1. The user says "start live chat" (or similar). Run `scripts\Start-LiveChat.ps1` (add `-Keep` to keep the previous conversation; by default it starts empty). It starts each part only if it is not already running and prints `LIVE CHAT STARTED id=<id> utc=<time> repo=<repo>` (or `LIVE CHAT RUNNING ...`), then `Listener started.` / `Pill started.` or `... already running.` **Put the `LIVE CHAT STARTED` line in your written reply in the main chat**: it is the marker that shows, when the main chat is read later, where the live chat began; the same id and time are in `sessions.jsonl` in the data folder. **Only one live chat can be active at a time** (there is one microphone): the listener and the window each hold a named Windows mutex (`Global\LiveChatListener`, `Global\LiveChatPill`) for as long as they run, which Windows releases when the process ends however it ends, and a second listener or window refuses to start. The chat is identified by the git root of the folder the agent works in (`-Owner` overrides it); a start from another repo while a live chat is running prints `Live chat is already active for <repo>. Close it (the X on its window) before starting it here.` and exits with code 3; tell the person and do not work around it. `-CheckOnly` reports whether it may start without changing anything. Several chats at once, with the sentence routed to the right one, is a roadmap item.
2. Confirm the pill window exists (`list-windows --all --titleContains "Live conversation"` of the ui-interaction toolkit) and that `pill-error.log` does not exist in the data folder.
3. Speak a short greeting with `Speak-InPill.ps1`.

## The conversation loop

Repeat until the person ends the conversation:

1. Speak and show a reply: `& "<skill>\scripts\Speak-InPill.ps1" -Text "<what to say>"`. It blocks until the speech ends or is interrupted, and prints `Interrupted by the user.` in that case, followed by `Unspoken: <the rest of the reply>`; after answering the interruption, offer a one-sentence summary of that rest instead of leaving it unfinished.
2. Get the person's next finished sentence with `& "<skill>\scripts\Wait-UserTurn.ps1"` (it waits up to 150 s; `-NoWait` returns at once). It prints every sentence not yet handled, one per line, and marks them handled in `handled.txt` by timestamp, so a sentence said while the agent was speaking or working is never missed (an earlier loop that counted lines after speaking lost two). **Also run `Wait-UserTurn.ps1 -NoWait` after every long tool call or piece of work, and before the final reply**, and answer anything new. A finished sentence is written about 2 s after the person stops speaking.
3. Act on it and go back to step 1. If nothing arrives within the wait, listen again; say nothing. If the listener has stopped (`status.json` stale for more than 10 s, or state `stopped`), say so in the written reply and offer to restart it.

Conversation conventions the person asked for:

- **The conversation reaches the main chat only through the end-of-session summary.** The chat window folds everything done during one turn into a "worked on N tasks" group and shows only the final message openly, and a live chat is one long turn, so text written between tool calls is not seen by the person: do not write per-sentence lines during the chat. Put the start marker in the `description` of the start command, and write the summary at the end (see Ending), marking each exchange with `?? You` for the person and `🤖 Me` for the agent. Start a tool call's `description` with the reason when it relates to a request, for example "Minimize button, as asked".

- After the person finishes speaking, first say a **very short** acknowledgement of what you will do ("Let me read the ledger."), with no "understood" and no repetition of the request, before any work. Make it the first action after each sentence, with `-Progress`: the pill then shows "Working" at once instead of staying on "Thinking" through silent work. Keep the credit cost low: one short update per phase of work, not one per tool call.
- During longer work give short spoken progress updates with `Speak-InPill.ps1 -Progress`, so the pill shows a purple "Working" card (instead of the blue "Thinking" card used before the first update) until the final reply, and the person can see that work continues. Then **speak the result directly** (without `-Progress`), without an opener such as "I am back with the numbers". An acknowledgement before the work also uses `-Progress`.
- Keep spoken text short and plain: no code, paths, tables or long numbers. Put detail in the written reply. Aim a little shorter than a typed reply, but never so short that information is missing; shorter replies also cost fewer tokens (the local scripts cost none, the model's steps and replies do).
- The person can interrupt at any time (barge-in). The interrupted text is not resumed; answer what they said, then go back to the task that was running and finish it (do not stop the work or wait for a new instruction). If they ask something while you are busy, the acknowledger says "noted" at once; answer the question at the next step (check with `Wait-UserTurn.ps1 -NoWait`), and say the answer to a question asked during work as soon as you can, not only at the end. Only one voice speaks at a time (`Speak-InPill.ps1` takes a speech lock).
- Speech is transcribed, so words can be wrong (numbers, names, "no" versus "now"). **Never treat a spoken instruction as approval for anything that is risky or irreversible** (hardware or bench actions, commits and pushes, deleting files, installing software): repeat the request back and ask for a clear spoken "yes", or confirm in writing. Rules from the repository's own instructions still apply.
- Never type into the person's chat box or any other window to get an answer; use the files above.

## Recalling a live chat

The spoken conversation is not mirrored into the visible chat window as messages: the person's sentences come back to the agent as tool output and the agent's replies go out as tool arguments, so only collapsed tool calls show there, and there is no automatic link between the two. The complete conversation is in the data folder of the repo (`.live-chat\user_turns.jsonl` and `assistant_turns.jsonl`, each line `{"utc", "text"}`; `progress` marks a short update). When the person asks to recall something from a live chat, read those files (search for the words, then read the cards around the match) and also search the chat history; do not rely on the visible chat alone. The same conversation is also in the chat's raw event log as tool calls (your replies as the `-Text` of `Speak-InPill.ps1`, the person's sentences as the output of `Wait-UserTurn.ps1`), and the `vs-chat-history` skill (v15) describes how to extract it as a dialogue between the `LIVE CHAT STARTED` and `LIVE CHAT ENDED` markers.

## Ending

The person says "stop live chat" or closes the pill. **Before stopping, write a concise summary of the conversation in the normal chat reply** (the format is given further down in this section), because the spoken conversation itself does not appear in the chat window and a later chat can then find the key points in the chat history. Also keep a running one-paragraph note of decisions during a long live chat when the person asks for it. The X (and "Close pill and stop listening" in the right-click menu) stops the listener and any speech in progress; "Close pill only" leaves the listener running. After "stop live chat" from the person, run `scripts\Stop-LiveChat.ps1`: it stops the listener, speech model, window and acknowledger of this repo (only those whose files are in this repo's data folder), writes the end marker to `sessions.jsonl` and prints `LIVE CHAT ENDED id=<id> from <time> to <time> repo=<repo> (<n> spoken sentences, <m> agent cards; files in <folder>)`. **Put that `LIVE CHAT ENDED` line, followed by a concise summary of the conversation, in your written reply in the main chat.** Format the person asked for: no times and no table; for each important exchange, `🎙 You:` and a short summary of what the person said, then `🤖 Me:` and what the agent replied or did (one or two lines, the important points only, not every sentence); then a short list of what is still open and of commits or files changed. If several live chats happened since the last summary, cover them together. This gives the main chat start and end markers with the same id and puts the key points into the chat history. Run it also when the person closed the window with the X, to record the end. Say once that the conversation has ended. Do not restart it unless asked.

## Behaviour worth knowing

- **Barge-in.** While a reply is spoken, `Speak-InPill.ps1` watches `live.txt` (the words being recognised). It stops the speech when the recognised words are at least three, at least two of them are not words of the reply being spoken (so the agent's own voice picked up by the microphone is ignored) and this holds on three reads in a row; the interrupting words are logged in `bargein.log`. The listener does not restart its model for a noise or the agent's own voice (nothing recognised), which would leave it deaf for about 2 s.
- **Mute buttons.** The microphone button sends silence to the transcriber (flag `mic-muted.flag`); its bar next to it is the microphone level. The speaker button mutes only the speech process's audio session (flag `voice-muted.flag`); speech keeps running silently and is heard again when unmuted. The bar next to the speaker button is the **volume control** of the agent's voice: click or drag it (0 to 100 percent, steps of 5; `voice-volume.txt`, remembered between sessions); it also pulses with each spoken word.
- **Word highlight.** The word being spoken is highlighted in the reply card (`speaking.json`).
- **End-of-sentence pause** is 2.0 s by default (`Start-LiveChat.ps1 -PauseSeconds`). Words only reach the final text after the pause, when the worker session is closed and a new one starts (about 2.4 s of model load; audio is queued meanwhile). One session holds at most 300 s of audio; the listener restarts the worker before that.
- **Listening time.** `-MaxSeconds` defaults to 3600; the listener then stops. Restart with `Start-LiveChat.ps1 -Keep`.
- **Thinking and Working.** After the person finishes a sentence the pill shows a blue "Thinking" card and a blue dot. After the agent's first `-Progress` update it shows a purple "Working" card and a purple dot, until a reply without `-Progress` arrives. A green dot means listening.
- **Stalled microphone.** A redirected remote microphone can stop delivering audio (seen when another user logged on to the machine, and twice while speech was playing). The listener notices after 3 s without audio, reopens the input (state `no-audio`, event `audio-stalled`) and recovers by itself. If the device is gone altogether (`Invalid device` on start), reconnect the remote session with the microphone redirected and start again. `Watch-Acknowledge.ps1` stops when the listener stops, so run `Start-LiveChat.ps1` again.
- **Waiting sentences.** A sentence the person has said but the agent has not picked up yet (it is newer than the marker in `handled.txt`, which `Wait-UserTurn.ps1` updates) is drawn dimmed with the tag "You (waiting)", and the header shows how many are waiting, for example "Working...  (2 waiting)". The agent works through them in order.
- **Moving and minimizing.** Drag the header (the cursor there is a four-way arrow) or any empty part of the window to move it. The dash button next to the close button minimizes the window to its header line (it has no taskbar button, so it collapses instead); the header then shows how many messages arrived meanwhile, for example "Listening  (2 new)", and the same button, now a small square, expands it again. The collapsed state is remembered.
- **Cards, times and paging.** Each card shows its local time next to the name, and a date line appears where the day changes. Only the latest 50 cards are drawn, directly on one canvas (not one window per card, which made scrolling flicker); the rest stay in the files (up to 1000 are reachable). A "Show 50 earlier cards" bar at the top pages back in pages of 50, and while an earlier page is shown a "Show 50 newer cards" bar at the bottom (finally "Back to the latest cards") pages forward; new messages do not disturb the page being read.
- **High-resolution displays.** The pill is DPI aware and measures its fonts; card heights are computed from the real font.
- **Errors.** The pill writes exceptions to `pill-error.log` in the data folder; a `pythonw` launch shows no console.

## Known limits

- Recognition is English only and tuned for the person's own microphone; speaker echo of the agent's voice was not transcribed in testing, but a very sensitive microphone may pick it up and trigger barge-in.
- A long reply is spoken in one piece; there is no pause or resume.
- Not tested with several chats using live chat at the same time.
