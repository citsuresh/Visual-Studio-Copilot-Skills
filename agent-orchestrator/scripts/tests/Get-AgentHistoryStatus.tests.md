# Get-AgentHistoryStatus.ps1

Run against a temporary store (`-StoreRoot <temp>`), one folder `session-state\<id>\events.jsonl` per case. Each event is one
compact JSON line with `type`, `data`, `timestamp`; add a half-written last line to every case. Ids must not be prefixes of
each other.

| Events after the prompt | Expected `State` |
| --- | --- |
| reply, `session.usage_checkpoint` | `Finished` |
| reply, checkpoint, `assistant.turn_start` | `Working` |
| reply, checkpoint, new prompt | `Working`, empty `Reply` |
| tool start, `abort`, checkpoint | `Aborted` |
| `permission.requested` with no completion | `WaitingPermission`, `PendingPermissions` 1 |
| permission requested and completed | `Working` |
| open `ask_user` tool | `WaitingQuestion` |
| reply only, file time 10 minutes old | `Quiet` |
| open shell tool, file time 10 minutes old | `Working` |
| checkpoint, then a subagent `assistant.turn_start` (`agentId`) | `Finished` |

`-Contains` with quotes and a backslash in the prompt finds the newest matching chat; text in no prompt gives an error.

Live check: run it on the chat that is running it, during a turn: `Working` with the shell tool in `OpenTools`.
