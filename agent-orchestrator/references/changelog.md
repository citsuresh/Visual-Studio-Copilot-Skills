# agent-orchestrator changelog

One entry per version bump, never delete earlier entries. The version number in SKILL.md (CURRENT_SKILL_VERSION) must have an entry here:
its first sentence becomes whatsNew in skills-index.json. Entries are found by number, so their order does not matter; add new ones at the top.

- v56 - Adds explicit Git rules before approving a commit: verify the exact staged set, and judge success by exit code and remote state, not stderr.
- v55 - Fixes -WaitReply being silently skipped with -Bootstrap; a wait that is skipped is now reported in ReplyNote. SKILL.md also says how to keep an agent listening during a long check.
- v54 - A new Get-AgentHistoryStatus.ps1 reads a short agent status and last reply from the chat history, to see what a silent or unreadable agent is doing. The skill also says to choose the mailbox before the first message and to recheck repository state right before the final report.
- v53 - A bare decimal -Hwnd (for example 40768834) is now accepted by every script instead of being read as hex and reported as a missing window. SKILL.md also notes that window titles follow the open document, that a card cannot be answered with free text by the select script, that the watchers have no -Once, and two provisional single-sighting quirks.
- v52 - An agent that stopped itself after two timeouts in a row is no longer waited for or steered, so a send goes out at once. The skill text outside the mailbox sections now says agent instead of worker.
- v51 - Fixes -WaitReply after an answer: the agent's result was mislabelled as an earlier result. The result refers to the original instruction, so only a sent instruction now filters on its own id.
- v50 - Moves the mailbox onto the two-way agent-mailbox skill and removes the old one-way mailbox. Send-AgentMessage.ps1 now posts and reads through agent-mailbox (the orchestrator and the agent are the two parties), -WaitReply returns the agent's result, question or blocker from the mailbox instead of its chat, -Kind and -ReplyTo send an answer, the bootstrap comes from agent-mailbox, and the UI sender stays the fallback. Wait-AgentMailbox.ps1, AgentMailbox.ps1 and Get-AgentMailboxLog.ps1 are deleted (Get-AgentMailSummary.ps1 replaces the log viewer, there is no -LogText), and Step 0 checks that agent-mailbox is installed.
- v49 - Moves this changelog out of SKILL.md into references/changelog.md so the skill is shorter to load. Corrects the toolkit watcher file name (tools/Watch-CopilotChatV1.ps1) and teaches Update-SkillsIndex.ps1 and Check-Repo.ps1 to read a skill's changelog from this file; no step changed.
- v1 — versioning introduced.
- v2 — extracted the generic UIA mechanics (AgentDebugToolkit path-fallback, `DOTNET_ROOT`
  gotcha, screenshot cleanup, CLI_CONTRACT reference) into the new **ui-interaction** skill,
  and the debugger-bridge setup notes into the new **vs-debug** skill, since both were
  duplicated near-verbatim with what the (now-retired) `ui-debug-map` skill also documented.
  This skill now composes those two rather than restating their setup; nothing about *how this
  skill orchestrates a Copilot chat session* changed — Steps 1-6 and the anti-patterns below
  are unchanged from v1.
- v3 — added bundled scripts `Send-CopilotPrompt.ps1`, `Get-CopilotChatTranscript.ps1`,
  `Select-ChoicePromptOption.ps1`, and `Compare-RepoSnapshot.ps1`, and updated
  `Watch-CopilotChat.ps1` for the newer Copilot Chat experience (status text `Working`, no
  `Waiting...` node while a card is open, completion footer, `-RequireWorkingFirst`). Steps 2-5
  now use these scripts. Step 4 no longer selects options with `click --strategy Name` or
  `SelectionItemPattern.Select()`: both were observed submitting a different option than the
  one requested. Added `AgentCursor.ps1` (user request): a blue-dot cursor for the whole
  orchestration session and a red-dot cursor while a script is sending mouse/keyboard input,
  always restored afterwards. Added learned scripts (same idea as project-memory-management-graph
  v15/v16): reusable orchestration code is saved to `scripts\` in the repo copy and indexed in
  `scripts\SCRIPTS.md` without asking, and the user is told; Step 0 reads the index, Step 5 may
  run the target repo's read-only indexed scripts, and the new Step 7 closes the session with a
  retrospective save, an index check and `-Session Stop`. The blue dot is on only while you are
  actively driving or monitoring the target: stop it before every reply that waits for the user,
  start it again when you resume. The input scripts bring the target window to the front with
  `Set-AgentForegroundWindow` (Alt tap plus `SetForegroundWindow`, verified), because
  `agentdebug-ui activate` is blocked by focus-stealing prevention when the caller isn't in front.
  `AgentCursor.ps1` now lives in the **ui-interaction** skill (`ui-interaction\scripts\`) and is
  shared: blue = agent-orchestrator, green = a ui-interaction / ui-navigation-orchestrator run,
  red = input now from either; the first session started owns the colour. Tool permission
  prompts ("Do you allow Copilot to ...?") are a third prompt type: the watcher reports them
  as `PromptKind: "PermissionPrompt"` (they previously looked Idle) and
  `Select-ChoicePromptOption.ps1 -Button` answers them, refusing lasting permissions without
  `-AllowPersistent`. Idle without a completion footer now needs `-IdleWithoutFooterPolls`
  (default 3) stable polls and carries a `Note`; view-model placeholder message names are
  ignored.
- v4 — Three card and footer fixes from live tests. Multi-question cards show one question per
  page with `Next question` instead of `Submit` until the last page: the watcher reported them as
  Working; it now reports Pending with `MorePages`, and `Select-ChoicePromptOption.ps1` answers one
  page per call (`NextQuestion` names the next page). The workspace trust card ("Do you trust this
  folder?", `Trust once` / `Do not trust`) is reported as `PromptKind: "PermissionPrompt"` with
  only its own buttons; the chat pane's header buttons were listed as options before, and its
  question was empty. The short footer "The response cost <n> credits." now counts as a
  completion footer. Validated live: a two-question card answered page by page, the trust card
  read and answered with `-Button "Trust once"`. A tool permission prompt is still untested live,
  because tools are auto-approved in the test setup. Chat banners: after switching folders in
  the target window, a `HarnessWorkspaceMismatchBanner` ("The open folder is outside this
  session's working directory", `Update working directory` / `Close message`) stayed above the
  input and the watcher reported plain Idle, so a new task would have run in the old folder. The
  watcher now returns `Banners` (Id, Text, Buttons) in every result, and `Send-CopilotPrompt.ps1`
  refuses to send while that banner or `WorkspaceTrustWarningBanner` is shown, unless
  `-IgnoreBanners`. Validated live: both detected the banner; clicking `Update working directory`
  cleared it.
- v5 — Fixes Step 1's no-pid fallback: discover with `--processName devenv` and the plain
  `--titleContains "Microsoft Visual Studio"` substring, not an unscoped session-pid lookup
  or wildcard pattern. Confirm the returned hwnd and pid and never guess among multiple matches.
- v6 — Lessons from a long supervised run. `Watch-CopilotChat.ps1` returns `AwaitingReply` (and
  a `Note`) when an Idle chat ends with a plain-text question or approval request, because the
  agent asked and stopped and Idle alone looks like "finished"; adds `-ProgressFile`,
  `-NotifyOnDone` and `-QuestionPattern`; the default `-MaxPollIntervalSeconds` is 30 (was 60),
  so a finished reply is noticed sooner. `Send-CopilotPrompt.ps1` adds `-TitleContains` (look
  the window up by title, since an hwnd goes stale when Visual Studio restarts), says so when
  the window no longer exists, and adds `-Quiet` (do not echo the prompt back on success).
  `-TitleContains` fails with the candidate list when several windows match, and with a plain
  "no window" message when none does; a failed window listing is reported as such.
  New Step 2 briefing template and two gotchas (commit-message encoding in Windows PowerShell
  5.1, stale git lock files). Checked: failure paths of the Send script (no args, no match,
  several matches, stale hwnd, nothing typed in each), the progress file and beep in the Watch
  script, and `QuestionPattern` against real replies. Not run live: a successful `-Quiet` send
  and an `AwaitingReply` result from a real chat.
- v7 — `Send-CopilotPrompt.ps1` finds the chat itself. When the chat input is not showing it
  selects the `Chat` tab (in a window where Chat and Git Changes share a pane, the chat is not
  rendered while Git Changes is the active tab), and if the pane then shows only the session
  list it creates a new session; `-NoNavigate` turns this off. The banner check now runs after
  that, because banners only render while the chat is visible. A new session now gets up to 30s
  to show its input (it took longer than the old 10s). Since v6 these were run live: a
  successful `-Quiet` send, `-TitleContains`, `LastMessageTail`, and an `AwaitingReply` result
  (a false alarm, see Step 3). Not run live: the new navigation. Two attempts to hide the chat
  and watch the script recover were defeated by the window losing the foreground, so v7's
  navigation is covered by a parse check and code review only; test it before relying on it.
- v8 — The two watcher scripts are now `Watch-CopilotChatV1.ps1` (the old `Watch-CopilotChat.ps1`,
  full UI tree per poll) and `Watch-CopilotChatV2.ps1` (the old `Wait-CopilotChat.ps1`, one small
  probe per poll). Use V2 by default; each script's header lists its pros and cons. V1 stays for
  what V2 does not return: the question and options of a Pending prompt, plain-text question
  detection (`AwaitingReply`), banners. `Invoke-CopilotReview.ps1`'s `-Poller` values are now `V2`
  (default) and `V1`. There is no unversioned `Watch-CopilotChat.ps1` any more; anything that
  called it must use a versioned name. Not run live after the rename: only parse checks and a
  reference search. The copy at `tools\Watch-CopilotChat.ps1` in the AgentDebugToolkit repo is
  the old V1 and is not renamed yet.
- v9 — The end-of-wait signal is now the Windows `tada` sound (`Media\tada.wav`, with a beep as the
  fallback) instead of beeps, in `Watch-CopilotChatV1.ps1` (`-NotifyOnDone`), `Watch-CopilotChatV2.ps1` and
  `Invoke-CopilotReview.ps1` (`-NoBeep` silences it). It plays when a background chat is done or needs
  the person (a prompt or question is waiting), so someone working in another window hears it. The
  sound plays on the machine running the script; a Claude mobile client does not receive it.
- v10 — Reverts v9's sound change. When the supervised agent finishes or needs the person, the
  scripts (`Watch-CopilotChatV1.ps1` `-NotifyOnDone`, `Watch-CopilotChatV2.ps1`,
  `Invoke-CopilotReview.ps1`) beep again, as before v9. The `tada` sound is reserved for the
  orchestrating Claude finishing its own task for the user and is not played by these scripts.
- v11 - `Watch-CopilotChatV2.ps1` fixed and extended. A live card test found that V2 never saw a
  question card: the card is a message in the chat list, which V2 did not search, the list ends with an
  empty placeholder item, and the list's scroll percentage stops short of 100. V2 now searches the last
  three real messages while the list is within 10 percent of its end, and skips trailing placeholders for
  the completion footer. It also returns V1's details (question, options, banners, `AwaitingReply`,
  last message) by running V1 once when the wait ends (`-NoDetail` skips it, `-ExePath` points at
  agentdebug-ui.exe), and upgrades Idle to Pending if the full tree shows a prompt the light probe missed.
  Test cases for the watchers and the other scripts are now in `scripts\tests\`. Verified live on
  2026-10-31: single, two-question and free-text cards, plain-text question, normal reply, NotVisible,
  WindowGone, Timeout, missing exe, NoDetail, `Select-ChoicePromptOption.ps1` on all card types. Not run:
  permission prompt, banners, the Upgraded path, a card above a scrolled-up view.
- v12 - `Watch-CopilotChatV2.ps1` returns `ChatSwitched` when the visible chat is no longer the one
  being watched. It watches whichever chat is visible, so clicking New chat mid-task used to end with a false
  Idle while the first chat kept working. It now keeps the session title from the chat pane header and
  fires when the title changes, the stop button is gone and there is no completion footer (a rename while
  busy or after a footer is followed silently). `Invoke-CopilotReview.ps1` returns NoReply for it. Verified
  live on 2026-10-31 (switch at t=12 s detected at 17 s; a normal send into a new session stayed Idle). A
  missing or shared title cannot be detected: always confirm the reply with `Read-CopilotReply.ps1`.
- v13 - Three fixes to `Invoke-CopilotReview.ps1` found by live test cases (2026-11-01). The draft guard never
  worked: it looked for an element named `Ask Copilot` (the input box itself, present with or without text), so
  a draft in the input was overwritten; it now reads the Send button (enabled only when the input holds text). The
  reference tag appended to each prompt was 8 hex digits and Copilot treated it as a git commit; it is now
  letters only (`msg-xxxxxxxx`). A complete reply could end as `NoReply` / `ReadNotConfirmed` when the list
  scroll position stopped short of the end; `Read-CopilotReply.ps1` now reports `NearEnd` and the wrapper returns
  Done with a caveat in Reason once the footer was read. Live results for Send-CopilotPrompt S-07 to S-10 and
  Invoke-CopilotReview IR-02 to IR-07 are in scripts\tests (all pass; a first run of S-09, S-10 and IR-02 failed
  because of a mistake in the test script, not in the scripts).
- v14 - Step 3 says how to wait cheaply: one long background watcher call and its completion notice (two calls in
  all, whatever the duration), not repeated short polls and not a monitoring sub-agent. Based on measurements in
  `scripts\tests\Monitoring-cost.md` (a call costs about the same at a 400,000- and a 740,000-token context; a
  sub-agent adds about 50,000 tokens of start-up). Documentation only; no script changed. Not measured: a wait of
  10 minutes or more.
- v15 - Fixes from live testing. `Select-ChoicePromptOption.ps1 -MenuItem` answers the permission prompt's "More
  confirmation options" dropdown ("Always allow", "Allow in this session"): those are MenuItems under the
  `ExtraActionsButton`, which `-Button` cannot click even with `-AllowPersistent`; `-MenuItem` is refused without
  `-AllowPersistent`. New `Set-ChatScroll.ps1` pages the chat list with `ScrollPattern.Scroll` (`SetScrollPercent`
  did not move it) and reports `Moved`; Step 3's "Verify cheaply" now uses it and says to check that the scroll
  moved. `Send-CopilotPrompt.ps1` retries the foreground step once and then tells the person to click the target
  window and rerun. `-TitleContains` (via the new `Resolve-CopilotWindow.ps1`) is added to `Watch-CopilotChatV2.ps1`,
  `Watch-CopilotChatV1.ps1`, `Select-ChoicePromptOption.ps1`, `Read-CopilotReply.ps1` and
  `Get-CopilotChatTranscript.ps1`; `-Hwnd` works as before. Documentation: Step 3 long-wait pattern (one Copilot turn
  runs `Start-Sleep` while one background watcher waits; measured 672 s, 135 polls, no tokens while waiting), the V2
  `Upgraded` flag, how to produce a permission prompt for tests (touch a path outside the workspace), and the Stop
  hook chime note. Tested 2026-11-02 without a live chat: parse checks, the no-match, no-argument and
  lasting-permission refusal paths, and the shared title lookup with several matches. NOT tested live: `-MenuItem`
  on a real prompt, `Set-ChatScroll.ps1` on a real chat, the foreground retry message, `-TitleContains` against a
  live chat.
- v16 - Documentation only, from a long live session: Step 2 now says not to send while the chat is working
  (the Send button becomes Stop, so the send script fails after pasting and leaves the text unsent) and to keep
  each Copilot round small (one item per prompt, a separate cheap read-only review prompt, one full test run per
  round). No script changed.
- v17 - Step 0 now also checks the repo's GitHub upstream (`git fetch`, then reads the upstream
  copy of this file), not only the local clone, and offers to run
  `Install-Skills.ps1 -Remote -Force` when a newer version exists. Same trigger as before: once
  per orchestration session. Steps 5 and 6 of Step 0 are now steps 7 and 8.
- v18 — Step 0 reads this skill's version and what's new from the repo's small `skills-index.json`
  instead of the whole `SKILL.md`, so the update check costs about 2 KB, not up to 100 KB. If the
  index cannot be read it falls back to a filtered read of the version line.
- v19 — The skills repo clone is found through `%USERPROFILE%\.copilot\skills-source.json` and
  AgentDebugToolkit through `%USERPROFILE%\.copilot\toolkits\AgentDebugToolkit`, instead of fixed
  `C:\MyFiles\Git` paths, and Step 0 gains a toolkit check as step 6a (clone, update and build through
  `Install-Skills.ps1`). The core scripts' default `-ExePath` now points into the toolkits folder.
  Needs the `Install-Skills.ps1` from the same change; no other step changed.
- v20 - Documents script-blocked orchestration and caller-requested focus handback through
  ui-interaction, without bypassing policy or assuming automatic host discovery exists.
- v21 - Coordinates ready user handoffs: finish verification and focus/cursor cleanup, then
  optional push, optional TTS and the immediately available question or final reply.
- v22 - Reuses exact-binary capability checks and explicit restore guidance, bounds raw UIA
  fallbacks, and distinguishes verified UI selection from a verified submitted card answer.
- v23 - Adds opt-in phase/heartbeat visibility without extra UI probes and classifies blocked,
  waiting and completed overall handoffs independently of watcher/subtask completion.
- v24 - Documents tracked async command results, live test-step and parameter-iteration
  evidence, and reusable verified hardware cleanup without assuming runner output streams.
- v25 - Preserves quoted prompt text across Windows native argument transport and requires
  an independent input read-back before Send. Offline tests cover argument round trips and
  input verification; no live chat send is implied.
- v26 - Refuses to clear an existing chat draft by default and exposes an explicit overwrite
  switch, forwarded by review callers. Whitespace-only drafts are preserved too; offline
  tests cover refusal, overwrite forwarding and draft rechecks without chat interaction.
- v27 - Refuses, before reading or typing anything, a target window owned by the calling
  script's own process chain (the Visual Studio hosting the calling chat); `-AllowOwnHost`
  overrides it and the review wrapper forwards it. Other devenv processes (main, Insiders,
  Experimental) stay targetable. An unreadable window list or process chain fails closed.
  Offline tests use mocks and a read-only real-window check; no chat send is implied.
- v28 - `Get-CopilotChatTranscript.ps1` adds structural `Kind`, `ChildCount` and `HasMarker` per
  message (PART_FlowScrollViewer body, toolCallExpander/HeaderSite tool, PART_LikeButton footer),
  and `Read-CopilotReply.ps1` classifies by them first so items such as "Worked on 7 tasks" and
  file chips are no longer returned in `Reply`; bodies win over child-count heuristics and the
  old regexes remain the fallback. Offline fake-UI tests plus a read-only real-tree check.
- v29 - `Watch-CopilotChatV2.ps1` also recognizes a plain `Allow` button as a pending permission
  (Pending, PermissionPrompt) when it and a `Deny` sibling are enabled and on screen, not only
  `Allow this time`. Historical or scrolled-out buttons, a lone `Allow`, and Cancel buttons do not
  match. Offline mock tests; no live approval prompt was available.
- v30 - V2 accepts an already-idle footer after two consecutive prompt-free polls without
  `RequireBusyFirst`, and timeout notes report observed wait facts instead of claiming busy.
  `RequireBusyFirst` keeps its existing busy/grace and quiet rules. The header documents timeout
  budgeting; virtual-clock mock tests cover polling decisions without UI interaction.
- v31 - Requires tracked async watchers and explicit wait/recovery checks, adds text-free draft
  refusal diagnostics and opt-in busy-chat steering without weakening draft protection, and
  forbids unverified cause claims.
  A reported untracked watcher lost 5.4 hours waiting for a completion notice that never came.
  The empty-input refusal cause remains unknown; offline tests cover diagnostic character codes,
  ValuePattern precedence and unchanged whitespace/zero-width draft refusal. No live UI was used.
  Steer checks busy state, retains exact read-back and clicks only SteerButton, never Stop or
  Send as a fallback. Step 2 documents steering and a bounded stuck-agent progress check.
  User-reported live POC verified SteerButton submission, input clearing and agent continuation;
  this script integration is tested offline only, not against a live window.
  A follow-up live refusal exposed sibling layout: CancelButton (Name Cancel), SteerButton and
  SendButton are direct Chat pane children, not input-host descendants. Discovery now scans
  only those children; a matching offline regression fails against the old scope and excludes
  historical message-list buttons. The corrected script has not been rerun live here.
- v32 - Corrects the claim that the `Ask Copilot` input Name appears only while the input is
  empty, and adds an opt-in `-Trace` switch to `Send-CopilotPrompt.ps1` that returns per-stage
  timings. The Name stays with a draft, so finding it proves the input exists, not that it is
  empty (fixed in the Step 2 selector note, Step 3 "Verify cheaply" and the V2 header). A live test
  on another machine (2026-11-25) confirmed it: an Ask Copilot-keyed cache check passed with a
  draft present. That test also saw the input expose TextPattern but not ValuePattern. `-Trace`
  returns per-stage milliseconds (no chat or draft text) and leaves the default output unchanged.
  The draft check now reuses the input element it has
  just found instead of searching the whole window a second time (refusals and diagnostics are
  unchanged; the saving is expected, not measured). The own-host check reads one process snapshot
  instead of one lookup per ancestor (same chain, tested against the old walk; on a 6-process chain
  the guard fell from about 3.5 s to about 0.7 s). The banner check searches for the two banner IDs
  instead of dumping the tree with `inspect` (about 2.0 to 2.9 s before, about 0.4 to 0.7 s after),
  and a failed banner read now refuses with `BannerCheckFailed` instead of reading as no banner
  (`-IgnoreBanners` still skips it). Detection was confirmed live with a real working-directory
  mismatch banner: the new lookup and the old `inspect` method found the same banner, and the
  script refused with nothing typed. The trust banner could not be raised and is untested live.
  An interleaved before/after timing (4 runs each, noisy machine) gave a median of about 21 s
  before and about 13 s after. Not yet run on another machine or from inside a Visual Studio chat.
- v48 - Says who may approve what: hardware and bench actions are always the user's decision. Also states that a delivery ack proves receipt only, that the Working label can be stale, and that phased mailbox work needs an overall deadline.
- v47 - Shows the orchestrated Visual Studio window in an agent theme while it is orchestrated, and restores its own theme afterwards. New scripts `Get-AgentThemeStatus.ps1` (read-only plan, run at start), `Set-AgentWindowTheme.ps1` (switch with `-Hwnd`, restore with `-Restore`) and the library `AgentTheme.ps1`. The preferred theme is "Green Light" (the person can name another), the fallback is "Sunny Day", and a missing theme never blocks. The theme is changed only during orchestration, for whichever Visual Studio window is the target, with one state entry per window written before the switch so a crash can be repaired. It is driven through `Tools > Theme` with UI Automation, with no keys sent: invoking `Tools > Options` through UI Automation opened nothing on the machine where this was built (Visual Studio 18 Insiders), and the Options page automation properties were empty. Live-tested once on one window: Light to Sunny Day, read back, restored to Light, read back (Begin about 14 s, mostly the idle check; the switch about 1 s). The real run found four bugs the simulated menu could not: the idle check passed `-QuietSeconds 2` while the watcher needs at least 5, dot-sourcing `AgentCursor.ps1` reset this script's `$Restore` switch (it has its own), a script block lost its scope, and a helper was dropped in a rewrite; source checks in `Test-AgentWindowTheme.ps1` now cover them. Not yet verified: Green Light itself (not installed there), several orchestrated windows at once, and whether other open windows of the same Visual Studio change live.
- v46 - Adds a way to work with a Claude desktop chat: identify the kind of chat first (Step 1b), then send the first message through its chat box and use the mailbox after that. The section "Target is a Claude desktop chat" records what a live test on one machine confirmed (Claude 6.28899.6): the `Prompt` edit and `Send` button, that a set value applies asynchronously (the read-back matched at about 117 ms, so poll it), the empty-box newline, that only the active chat exposes a `Prompt`, how to read the worker's transcript file, and that a Copilot agent in Visual Studio sent a line into a Claude chat this way. It also lists what is not verified. New scripts: `Send-ClaudePrompt.ps1` sends one single-line message into the chat box (refuses a busy chat, a draft, the calling chat and another desktop; polls the read-back; confirms the box empties) and `Read-ClaudeReply.ps1` returns the worker's `Replying to orchestrator` answer from its transcript file. Offline: 28 and 23 assertions in two new suites, with fixtures in the real record shape. Two live checks that type nothing (the sender refused its own window in 0.6 s; the reader parsed a real 17 MB transcript). A first real-send test through the installed script was refused with ClaudeBusy because the target chat was still working (typed nothing, as designed), which led to the optional `-WaitIdleSeconds`. A Copilot agent in Visual Studio also sent a line into a Claude chat by the same steps, ad hoc, before the scripts existed. A real send through the installed script from a Visual Studio agent (`-WaitIdleSeconds 120`) then worked, once on one machine: read-back after 178 ms, box empty 282 ms after Send, 10.9 s in all including the wait for an idle chat; the reader picked this session's file and, as expected, found no answer because nobody had answered with the marker.
- v45 - `Send-AgentMessage.ps1 -WaitReply` now finds a worker's answer that sits on a later line of a `From orchestrator:` message. Before, `Select-WorkerReply` accepted only a message that began with `Replying to orchestrator:`, but a worker that follows the bootstrap text puts both lines in one chat message, so the answer was missed (seen live, one machine: the worker answered correctly, `ReplyFound` was False). The marker is now matched at the start of any line and the answer is the text after it, so the `From orchestrator:` line is not returned. A marker in the middle of a sentence still does not count, and the bounds between the last two wait cards still keep an older answer out. Offline: 75 router assertions, including the real one-message shape; the earlier tests had only separate messages. Not changed: the timing of the read; the first guess (a wait card not yet drawn) was not supported by the chat data.
- v44 - `Send-AgentMessage.ps1` can now return the worker's answer (`-WaitReply`) and report a worker that is stuck on
  its first listen command (`-Bootstrap -WaitListening`). From an agent's feedback after a long task: the answer to a
  mailbox message is not a user prompt in the chat, so `Read-CopilotReply.ps1 -AfterPrompt` could not find it.
  `-WaitReply` waits until the worker's listener starts again (the sign that it finished; the idle watcher never says
  done while a worker listens), reads the chat, and returns `Reply` (the text of its `Replying to orchestrator:`
  answer between the last two wait cards, so an older answer is never returned), `ReplyFound`, `ReplyWaitMs` and a
  `ReplyNote` when it could not. The log records only that a reply was found and its length. `-WaitListening <s>` on a
  bootstrap reports `Listening` and, when a card blocks the first listen command (it may ask for an Allow),
  `WorkerPending`. Live (one machine): `-WaitListening` returned `Listening=True` in 6.9 s; the first `-WaitReply`
  run waited correctly but missed the answer because Windows PowerShell 5.1 returns a JSON array as one object (fixed
  and tested; the fixed parsing found the answer, `1`, on the real chat read-only). Offline: 71 router and 76 mailbox
  assertions.  - v43 - Adds `Send-AgentMessage.ps1 -Status` and a clear `WorkerPending` error for a worker stuck on an approval card.
  The status list shows every mailbox channel (listening or not, why the last listener ended, messages waiting) so a worker
  that was never stopped is found. When a live listener does not take a message, or the UI refuses with `ChatBusy`,
  the router looks (read-only) for a pending "Allow this time", question card or Allow/Deny pair and, if there is one,
  reports `WorkerPending` and sends nothing, instead of falling back to the UI. Also: the sender-side log records a stop
  message with the same length and hash as the listener (it recorded 0), and the mailbox test reports the failing
  assertion and line and no longer asserts an ack time under load. The paste at keyboard focus (v38) now falls back to the
  older paste when the toolkit build answers "Unknown verb" for `paste-text`, instead of failing every attempt.
  Offline: 75 mailbox, 56 router and 418 sender assertions.
- v42 - `Send-CopilotPrompt.ps1` refuses a plain send into a busy chat before typing anything (`ChatBusy`: the chat shows Stop
  or Steer instead of Send). Found in a live failure test: a message sent to a worker that was busy and not listening was
  pasted, the Send click then failed twice (UI and conservative tier, 24 s) and the text stayed in the input as a draft.
  The refusal is a decision, so `Send-AgentMessage.ps1` returns it as it is and does not retry; use `-Steer` to redirect a
  busy chat on purpose. `-Steer` and `-NewSession` are unaffected. Live: a killed listener fell back to a single UI send
  with no duplicate and no draft; a bootstrap into a busy chat was refused with nothing typed. Offline: 417 sender and
  49 router assertions.  - v41 - Both directions now show in the worker's chat. A stop message is acknowledged with `From orchestrator: stop
  listening.` (before, only the final "Stopped listening." appeared), and the worker starts its final answer to each
  instruction with `Replying to orchestrator: <a few words>`, so it is clear the answer is meant for the orchestrator.
  The listener's output and the bootstrap carry both rules. No other behaviour changed.  - v40 - Adds a troubleshooting log for mailbox messages. `Send-AgentMessage.ps1` and `Wait-AgentMailbox.ps1` write one
  JSON line per event (send, post, listen start, claim, listen end) and `Get-AgentMailboxLog.ps1` shows both sides
  merged for a channel. By default no message text is logged, only its length and a short hash (so one message can be
  followed from the sender log to the listener log); `-LogText` adds the sender's own text, `-NoLog` turns logging off.
  Disk use is bounded: a log rotates at 512 KB (one old file kept), log files and unused channel folders older than
  30 days are deleted. Offline: 72 mailbox assertions (from 56), the log checked against real listener processes.  - v39 - Adds `Send-AgentMessage.ps1`, which sends a message by mailbox when the worker chat is listening, else by
  `Send-CopilotPrompt.ps1`, else by its new `-Conservative` path. A message posted to a listening worker is taken in
  under a second and nothing is typed or clicked (live, one machine, 3 messages: router 0.6 to 0.9 s, the worker's
  next command 4.8 to 5.2 s later; UI send about 10 s). The mailbox cannot wake an idle chat, so the first message
  goes by UI with `-Bootstrap`, which tells the worker to run `Wait-AgentMailbox.ps1` after each task; `-StopListening`
  ends it. A listener counts as alive only with a fresh heartbeat from the recorded process; the folder is private to
  the user, messages are deleted once read and after 10 minutes, and an unclaimed message is withdrawn before the UI
  is used, so it cannot arrive twice. The mailbox lives under the temp folder, because a worker's terminal did not see
  files put under %LOCALAPPDATA%\AgentUi in a live test. `Send-CopilotPrompt.ps1` gains `-Conservative` (the older
  click-and-paste steps). Every send returns a one-line `Display` for the person, and the worker is told to start each reply
  with `From orchestrator:`. Offline: 56 mailbox, 48 router and 406 sender assertions.  - v38 - `Send-CopilotPrompt.ps1` is about 2 s faster per send (measured) and no longer moves the pointer to paste.
  The prompt is pasted at the keyboard focus: the input element already held is given focus through UI Automation,
  it must report keyboard focus and the target window must be in front, and then `paste-text` sends Ctrl+V
  (0.9 s instead of 1.5 s; the old `type --paste --verify` click-and-search path is the fallback whenever any of
  those conditions fails, and the exact read-back still decides). The own-host check reads the window's process and
  desktop in this process (0.2 s instead of 0.5 s; the window listing is used only for a handle that is not a
  window). The red-dot lead before the first input is 250 ms instead of 800 ms, and the input stamp is taken
  before it, so a key pressed during the lead is now noticed; the quiet wait has already shown the keyboard
  idle. `Set-AgentForegroundWindow` waits at most 150 ms for a first try Windows ignored, which cuts the hand-back
  from 0.53 s to 0.32 s. Measured live (one machine, 4 interleaved pairs against the committed v37): median total
  5.8 s to 3.4 s, 3.7 s to 2.6 s without the quiet wait. Still slow: the foreground stage (0.7 s, one window
  search), the paste (0.9 s, mostly starting the helper) and the hand-back (0.3 s).
- v37 - `Send-CopilotPrompt.ps1` is about 2.2 s faster per send (measured) by searching the window less often.
  One walk now finds the input and both banners together (it used to be two walks); the input found there is
  reused for the screen check, the draft check and the read-back while it is under 10 s old and still has the
  same name, is enabled and on screen, and has the same rectangle (anything else, or an error reading it, searches
  again; the text is still read from the element at that moment). A plain send invokes the Send button in this
  process when exactly one enabled, visible button exists (else the helper's click is used, as it always is for
  a steer); if Invoke errors and the input is empty the prompt went out, otherwise the error is reported and
  nothing is retried. Measured live (one machine, 4 interleaved pairs against the committed v36): 6.0 s to
  3.8 s median without the quiet wait; banner 0.51 s to 0.00, screen check 0.76 s to 0.11, read-back 0.39 s to
  0.01, send 0.69 s to 0.11. Not cached across runs: a UIA element cannot be reused by another process, and a
  saved click point would skip the checks above. Still slow: the paste (1.7 s), own-host window list
  (0.5 s), foreground (0.8 s) and hand-back (0.5 s).
- v36 - `Send-CopilotPrompt.ps1` is about 1.5 s faster per send (measured), mostly in start-up. The three native C#
  helper types in `AgentCursor.ps1` are compiled together once and cached as
  `%LOCALAPPDATA%\AgentUi\AgentCursor.Native.<hash>.dll` (loading the helper script 1.67 s to 0.42 s; it compiles
  in memory as before if the cache cannot be written or loaded, and `AGENTUI_NO_NATIVE_CACHE=1` forces that).
  The foreground change polls for up to 300 ms instead of always sleeping 300 ms, and the own-host check reads
  the process chain with an in-process snapshot (about 54 ms instead of about 525 ms from WMI; same chain, WMI
  is the fallback). Measured live (one machine, 4 interleaved pairs against the committed v35): 7.9 s to 6.4 s
  median without the quiet wait; own-host stage 0.93 s to 0.54 s, foreground 1.58 s to 0.78 s. No guard
  changed. Still slow: the paste (1.7 s), screen check (0.9 s), banner lookup (0.7 s) and Send click (0.7 s).
- v35 - `Send-CopilotPrompt.ps1` is about 2.7 s faster per send and no longer calls a window on another
  virtual desktop "gone". It asks in this process whether the chat input is showing (one UIA search) instead of
  launching `agentdebug-ui.exe`, and falls back to the old wait only when that says no; it skips the early
  draft check for a plain send (the one after the quiet wait is the one that counts; a new session or a steer
  still refuse a draft early); and it does not clear an input that was just verified empty on the first
  attempt (the exact read-back still guards the pasted text, a retry clears first, and `-OverwriteInput` still
  clears first). A target window on another virtual desktop is missing from the default window list, so it
  used to be reported as "no longer exists"; the message now says it is on another virtual desktop and that
  sending would switch the person's desktop, and nothing is typed. Measured live (one machine, 4 interleaved
  pairs against the committed v34): median total 13.9 s to 11.2 s, and 9.9 s to 7.2 s without the quiet wait,
  which varies with the person's typing. Stage changes: first draft check 0.59 s to 0, repeated input wait
  0.62 s to 0, first clear 1.18 s to about 0. Still slow: loading the shared helper script (inside the
  `foreground` stage, about 1.5 s), the paste (1.8 s), the own-host window list (0.9 s) and the foreground
  changes (each waits 300 ms).
- v34 - `Send-CopilotPrompt.ps1` and `Select-ChoicePromptOption.ps1` now wait for a quiet keyboard and
  mouse before taking the foreground, and hand the person's window back afterwards. Keystrokes typed while
  the script held the target window used to land in the target chat, possibly before a paste. Now the read-only
  checks (banner, input, on-screen, draft) run with the person's window still in front; the foreground is
  taken only to navigate or for the input steps; the script first queues behind other agents (one session-wide
  input lock) and waits for 3 s without typing, a click or scrolling (moving the pointer alone is ignored;
  6 s while the foreground editor holds text,
  and while a mouse button or modifier key is held, a presentation or full-screen app, Windows quiet time, a
  menu or drag in progress or a manual pause is in effect). After 0.5 s of waiting the cursor shows an amber dot
  and one short sound plays; after 30 s the person is asked once to pause (`-SpeakRequest`, only when speech is
  on in the chat); after 120 s it returns `UserActive`, `DoNotDisturb` or `SessionNotPresent` and types nothing.
  Before every foreground, clear, paste and send step it re-checks for input from the person and stops with
  `UserInput`, a held-button error or `ForegroundLost`, leaving any pasted text as a draft. After the send it
  restores the person's window, focused control and pointer (the result's `Handback`). Card answers no longer
  call UIA `SetFocus` on the card before taking the foreground. New switches `-QuietSeconds`, `-MaxWaitSeconds`,
  `-IgnoreUserActivity`, `-NoRestoreFocus` and `-SpeakRequest`, appended last. Offline tests (348 and 31
  assertions plus 81 for the shared helpers). Live (2026-11-25, one machine, sender only): a manual pause
  returned `DoNotDisturb` and typed nothing; simulated typing for 8 s into a scratch window made the send wait
  until it stopped (43 of 43 characters landed there) and the window came back; a held mouse button kept the
  foreground away until release; a lock held by another process made it queue, then send; a key pressed in the
  gap before the first input step stopped the send with `UserInput`, nothing sent and no stray text. A key that
  arrives during one of the script's own steps is absorbed into that step (the exact read-back protects the
  pasted text). Answering a real card also passed live: the card (Red, Green, Blue, Other) was answered with
  `Select-ChoicePromptOption.ps1 -Option Green`, closed, echoed `User entered: Green`, and the person's window
  and focused control (the Claude prompt box) came back. Not tested live: a real presentation, several
  orchestrators at once, and whether the person's window returns after a `UserInput` stop (the result of a
  stopped send has no `Handback`).
- v33 - `Send-CopilotPrompt.ps1` refuses at once with `InputOffScreen` when the chat input lies
  outside the visible screen, instead of failing after three attempts with a generic foreground
  error. A window pushed partly below the screen still reports `IsOffscreen` false, so the check
  compares the input's centre with each monitor's working area (taskbar band excluded) and names
  the fix: move the window and run again. It runs after the chat is found and before any draft
  check, clear, paste or click, shares the one input search with the second draft check (no extra
  lookup), and never blocks when the screen geometry cannot be read. It does not move the window;
  moving it would be a separate, opt-in decision. Live check on this machine (window moved so the
  input sat at y=1479 on a 1008-pixel working area): refused in 5.8 s with nothing typed and the
  input empty, against 15 to 17 s and three attempts before (the earlier figures are from the
  other machine). The multi-monitor, taskbar and empty-rectangle cases are covered by offline
  tests only. `-Trace` gains a `screenCheck` stage.
