# agent-mailbox changelog

One entry per version bump, never delete earlier entries. The version number in SKILL.md (CURRENT_SKILL_VERSION) must have an entry here: its first sentence becomes whatsNew in skills-index.json. Add new entries at the top.

- v3 - Adds Get-AgentMailSummary.ps1, a read-only timeline (with a live -Watch view) of what was sent and received, and a narration rule so each agent tells its own person what it sent and received. The timeline is built from the log, which still never holds message text; the log now records the reply id. The usage and the bootstrap text carry the rule.
- v2 - Adds -TextFile to Send-AgentMail.ps1 so text with double quotes or non-ASCII characters arrives exactly and stays off the command line. The script never deletes the file; the usage text also says a result closes the task only with -ReplyTo.
- v1 - Adds a two-way mailbox for any two agents on one machine. Per-direction folders, eight message kinds with a reply id, receipt acks, fixed listening deadlines, an open-task and overdue flag, no message text or hash in the log, an atomic withdraw, one receiver per direction and a private-folder check on every use; four scripts, a library and a 77-assertion offline test.
