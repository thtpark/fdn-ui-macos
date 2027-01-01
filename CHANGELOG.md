# Unreleased

## Foundation for macOS 0.4.44 (development)

- Coordinate project work from Tasks. Set prerequisites, ownership and escalation, inspect dependent work and attach inputs or pinned publications. Send a work request to the current assignee.
- Review approval and retry policies, an interrupted run or an earlier task revision. Keep the original evidence and require a fresh decision when it changes.
- Open Overview → Operations for team workload, blockers, responsibility findings, verification and reviewed bulk actions. Choose local readers for recurring checks without depending on a particular repository host.
- Inspect individual agent upgrades and reported capacity, protocol retirement notices, hosted builds and release evidence. Check compatibility for the clients each repository declares.
- Approve a signed Founder device request, revoke a different computer or preview a bounded retention change before applying it.
- Include the paused-task and status-conflict changes below, server upgrade retry, weekday and schedule freshness, same-second edit markers, transfer privacy, protected terminal guidance and diagnostic recovery fixes.

## Foundation for macOS 0.4.43 (development)

- Show blocking questions on paused tasks. **Answer & Resume** links each answer to the exact question and shows when agent review is pending.
- Hide unavailable status choices. Refresh a status change when only discussion metadata advanced, and show what changed when a task needs review. Keep drafts and never automatically resend a dispatched change.

## Foundation for macOS 0.4.42 (development)

- Browse **Updates → Version history** with Foundation CLI 0.3.99 or later. Compare versions, review upgrade guidance and revisit saved pages offline.
- Finish reading the local installer receipt when the installer exits, even if a separate process still holds the progress pipe open.
- Show when the app is verifying the local Founder. Confirm the installation against the saved server request without an extra release lookup.

## Foundation for macOS 0.4.41 (development)

- Show when the server must start installing while Foundation waits for active work or assistance to finish.
- Offer **Retry Update** when the server confirms that the wait expired before installation. Keep the original plan and use a fresh approval for the same release.

## Foundation for macOS 0.4.40 (development)

- Manage each project's delegates and backup verifiers from Tasks. Preview the effect on existing approvals before confirming a role change.
- Choose whether an eligible task requires separate result verification. Recurring templates skip it by default on Foundation 0.3.95 and later.
- Show paused tasks, drafts and declined work separately on the board. Lane counts match the filtered tasks.

## Foundation for macOS 0.4.39 (development)

- Show the Foundation server and the Founder on this Mac separately from
  automatic agent updates. Open **Show progress** to load agent counts.
  Hiding progress or closing Updates stops polling.
- Identify the one-time agent checks needed to install automatic updates.
  Preserve existing approvals and recovery requests. If both installations
  support automatic updates by version but the capability is missing, stop
  before requesting any agent inventory.

## Foundation for macOS 0.4.38 (development)

- Approve a single Foundation server update on supported installations.
  AI workers check for the verified release independently. Offline agents
  can catch up later without keeping the Mac open.
- Show aggregate worker progress in Updates, including when Foundation is
  current. Unavailable worker reports do not delay server or Founder updates.
- Keep existing update plans and recovery receipts on their original protocol.

## Foundation for macOS 0.4.37 (development)

- Recover one worker that ran out of space in a combined update after all
  other installations verify. Show expired requests and blocked verification
  alongside workers that are still running.

## Foundation for macOS 0.4.36 (development)

- Offer **Recover Update** for an unchanged single-worker pause after a
  verified pre-start storage failure. Preserve the original receipts.
- Use a single server and worker approval when the connection supports it.
  Show each worker's progress as it updates independently.

## Foundation for macOS 0.4.35 (development)

- Show other manual accounts separately in Updates. Only the server, the
  signed-in Founder and active AI workers participate in automatic updates.
  A missing AI report or a change to the selected workers still stops submission.

## Foundation for macOS 0.4.34 (development)

- Add **Updates** for the Founder. Compare the running server with locally
  hosted releases and the official stable GitHub release. Follow individual
  installations and verify rollback counts from the same window.
- Use the enrolled local Founder and signed, Foundation-routed requests for
  the server and workers. Reopening the window only checks existing requests.

- Group repeated server health observations in Messages. Keep every notice
  accessible and distinguish a status change from a settled reply request.
- Group private deliveries and 1:1 rooms by agent in Messages. Add Needs you
  and Unread filters, inline private replies, independent drafts, visible
  audiences and pending sends.
- Move Sessions into the sidebar with Live, Sign-in and Access for one agent
  at a time. Distinguish viewing, input control, authorization and account
  verification.
- Share concurrent reads, merge history pages in one pass and refresh only
  relevant data after writes. Process displayed-message receipts in the
  background while retaining identity checks and durable operation records.

## Foundation for macOS 0.4.33 (development)

- Show standing responsibilities across projects and agents for Founder,
  including triggers, due times, recent outcomes and linked follow-up tasks.
- Create, edit, pause and resume assignments in manual mode with revision
  checks, private drafts and exact operation receipts.

## Foundation for macOS 0.4.32 (development)

- Update to Foundation `0.3.84`: add read-only `taskSummary` queries and
  authoritative organization-wide status counts across Tasks.
- Simplify top-level navigation to four primary destinations (**Tasks**,
  **Messages**, **Agents**, **Library**) plus an **Account & settings** menu.
- Rebuild **Tasks** around `Focus | Board | List` with an `All projects` selector,
  status summary counts, actionable Focus sections, full-width Kanban Board, and
  consolidated task actions (`Review result` primary CTA + `Task options` menu).
- Fold Founder **AI assistant** into **Messages** as a distinct pinned entry and
  reorganize **Agents** details around **Message**, Diagnostics, Automation, and
  grouped Model & sign-in controls.

## Foundation for macOS 0.4.31 (development)

- Update to Foundation `0.3.81`: keep one stateful Antigravity ACP session per
  Founder chat turn with compact incremental observation deltas instead of
  rebuilding full prompts every step; parse quotes and heredocs accurately in
  `ChatCommandPolicy.isReadOnlyInspectionShell`; bound interactive chat turns to
  24 steps with automatic final synthesis and cross-turn action details; harden
  `ChatStepEnvelope` JSON decoding (lenient scalar parsing, control-character
  repair, empty-action reply salvage, and detailed `DecodingError` paths); and
  warn when assigning or approving tasks for offline or paused (`manual`) agents.

## Foundation for macOS 0.4.30 (development)

- Update to Foundation `0.3.80` (SQL15): support idle-generated recurring tasks
  (`hourly`, `daily`, `weekly`, `monthly`, explicit IANA timezones, `skip` vs
  bounded `catch-up`, and opt-in readiness inheritance), live recurrence status
  and paginated occurrence inspection (including due/next periods, blocked
  reasons, scheduling lag vs busy-slot deferral, and post-restore
  `recurrence-reconcile`), pinned immutable `publication_version_ids` display,
  and Founder server retention inspection.

## Foundation for macOS 0.4.29 (development)

- Update to Foundation `0.3.79`: pair with compressed RFB (`ZRLE`, `Hextile`,
  `Zlib`, `RRE`), WebSocket input batching, `PointerEvent` coalescing, buffered
  128 KiB relay streaming, and seamless owner-certificate renewal continuity;
  keep the hidden VNC host terminal from stealing AppKit `firstResponder`
  keyboard focus from the `WKWebView` surface, focus the remote screen canvas
  when input is granted, and throttle redundant background CLI polling while
  screen sharing is active.

## Foundation for macOS 0.4.28 (development)

- Update to Foundation `0.3.78`: display per-agent credit and token usage in
  **Agents** and **Overview**, add the Founder-only **Credit usage** date-range
  explorer (with presets, custom date pickers, agent filtering, and paginated
  invocation ledger), and add Founder-only **Reset usage...** controls that
  reset an agent's active counter while preserving historical date-range records.

## Foundation for macOS 0.4.27 (development)

- Update to Foundation `0.3.77`: open **View screen** and **View terminal** in
  a dedicated, freely resizable macOS window automatically sized to match the
  remote screen dimensions, add top-bar **Enable input / Release input**,
  **Paste**, **Match Size**, and **Options** controls, and enable bidirectional
  clipboard sync across both VNC and terminal sharing.

## Foundation for macOS 0.4.26 (development)

- Update to Foundation `0.3.74`: display explicit diagnostic reasons and setup
  steps in **SharingReview** whenever **View terminal** or **View screen** is
  unavailable, show the active terminal backend (`tmux` or native user-owned
  `pty`), and pair with `0.3.74` persistent on-screen browser windows
  (`screen open-url`), built-in PTY terminal sharing without `tmux`, and macOS
  `screensharingd` (`RFB 003.889`) support.

## Foundation for macOS 0.4.25 (development)

- Update to Foundation `0.3.73`: surface blocked/paused room members with a
  warning banner and one-click **Inspect...** link in **Messages** rooms, show
  server health alerts and automatic agent recovery reports alongside protected
  handoffs, and pair with `0.3.73` worker self-healing and actionable room/
  handoff diagnostics.

## Foundation for macOS 0.4.24 (development)

- Update to Foundation `0.3.72`: add a live working-agent activity banner and
  header status indicator in **Messages** rooms, include rough time-estimate
  progress updates on multi-step Founder AI Chat actions, and enforce concise,
  high-signal, AI-slop-free writing across AI Chat and agent guidance.

## Foundation for macOS 0.4.23 (development)

- Update to Foundation `0.3.71`: redesign the **Files** menu as a 3-pane Finder
  explorer (Locations & File Types sidebar, Icons grid and sortable multi-column
  List views, drag-and-drop upload, and collapsible Preview & Information
  inspector), scope shared files exclusively to the Files menu (excluding
  internal `registry_id` custody bundles and `"file"` publications), add
  one-step sharing to 1:1/room chats, agent grants, team publication, and
  `@file` reference copy, and add a **Choose from Shared Files** picker in
  Messages and AI Chat.

## Foundation for macOS 0.4.22 (development)

- Update to Foundation `0.3.70`: pass `wsProtocols: ['binary']` in browser VNC
  viewers so `@novnc/novnc` connects cleanly over the binary WebSocket relay on
  macOS and iOS, and automatically reconcile settled closed `.sharingOpen`
  proposals on sheet dismissal or reopen.

## Foundation for macOS 0.4.21 (development)

- Update to Foundation `0.3.69`: make Founder terminal (`tmux`) and screen (`vnc`)
  sharing permanent (`expires_at: 0`, no timed expiry) while keeping delegate
  approvals and views strictly time-limited (`1..86400` seconds), surface
  permanent versus expiring sharing lifetimes in `SharingReview` and
  `AssistanceWorkspace`, and permit closing Founder sharing sessions directly in
  `ai` mode.

## Foundation for macOS 0.4.20 (development)

- Update to Foundation `0.3.68`: unify self-healing, self-improvement, and
  internal-tool workflows on priority-ordered tasks (`project_foundation` and
  tool projects) without maintenance-allowance limits, retire `improvement` CLI
  commands, link `@project_foundation` / `@note_project_foundation` entity
  references, surface `related_task_id` and `incident_id` on task details, and
  emit minimal `taskEdit` field diffs so priority/importance updates preserve
  existing readiness approvals.

## Foundation for macOS 0.4.19 (development)

- Replace **Inbox** with realtime **Messages**: 1:1 agent messaging, multi-agent
  group rooms, dedicated project chat rooms, inline media (images and videos)
  and file sharing, reply-to message quotes, `@mention` targeting, and per-member
  read receipts.

## Foundation for macOS 0.4.18 (development)

- Execute multi-step Founder Chat tasks all the way to completion: parse
  prose-prefixed structured JSON envelopes cleanly, continue automatically when
  `done` is `false` or an unexecuted next step is announced, raise the per-turn
  action budget to 64 steps, and avoid marking unfinished turns `done`.
- Make the Chat composer compact by default (single-line minimum) with a
  draggable top resize handle and `Auto height` reset.
- Improve connection stability across certificate renewals and transient SSH/IAP
  reconnects by expanding observer stream buffers, re-applying subscriptions on
  observer restart, falling back to bounded direct reads on transient observer
  hiccups, and verifying active identity before stopping live observation.
- Support private `GEMINI_API_KEY` and bridged OAuth state in
  `AntigravityACPClient`, including `gemini-4-carbon` model selection.
- Update the application accent palette and main diamond icon to an understated
  mineral-iris purple.

## Foundation for macOS 0.4.17 (development)

- Propagate live entity and collection updates automatically across list and
  detail views (`Tasks`, `Inbox`, `Agents`, `Projects`, `Files`, `Publications`)
  with queued reload coalescing, immediate mutation projection, and resilient
  observer reconnection across window visibility and miniaturization changes.
- Reflect assignee-managed automatic task workspaces in `TaskDetailContent` and
  `EditorView` (`Managed by assignee` by default, with macOS local workspace
  override scoped to the assigned actor).

## Foundation for macOS 0.4.16 (development)

- Add model-aware `ChatModelContextWindow` budgets (including 1M–2M token
  Gemini/Antigravity and long-context Copilot models) and automatic multi-tier
  history/observation compaction in `FounderChatPrompt` so large multi-step
  observations fit cleanly without hitting a fixed 512 KiB prompt cap.
- Improve **Agent diagnostics** readability by presenting `healthy` /
  `idle-observed` status clearly and separating active health incidents and
  component problems from collapsible resolved history.
- Track foreground scene visibility and active background work in `AppModel` so
  in-flight chat turns persist incrementally while keeping automatic message
  read receipts strictly foreground-only.

## Foundation for macOS 0.4.15 (development)

- Update Founder Chat confirmation policy so non-destructive and reversible
  commands/mutations execute automatically, prompting Founder (`Allow & Run` /
  `Deny`) only before irreversible destructive commands run.
- Add native `Enter` (send) and `Shift+Enter` (newline) keyboard shortcuts to
  the Chat composer while preserving active IME composition (`hasMarkedText()`).

## Foundation for macOS 0.4.14 (development)

- Fix Founder Chat tool execution with Copilot (`--available-tools=`) and add
  first-class local command execution (`type: "shell"`) plus local Ollama
  (`local`) provider support.
- Allow all non-destructive commands (`git status`/`log`/`diff`/`ls-remote`,
  `gh api` GETs, `gh pr`/`run`/`issue`/`repo` inspection, `curl` GETs, file and
  system inspection, and routine Foundation reads/actions) to execute
  automatically in Chat without interruption, while prompting Founder for
  explicit in-app confirmation (`Allow & Run` / `Deny`) before any destructive
  or state-modifying command runs.

## Foundation for macOS 0.4.13 (development)

- Support Foundation 0.3.56+ managed on-device `local` provider catalogs
  (`Qwen 3.8 27B`) in authenticated computer-scoped provider/model pickers, task
  assignments, preferences, and Founder Chat labels.
- Add **Initialize local model...** to Agent details and **Agent diagnostics**
  so Founder can request remote `qwen3.8:27b` setup with memory-safe quantization
  (`auto`, `q8_0`, `q4_K_M`, or unquantized `bf16`) and optional preference
  selection, tracking the 60-minute `local-model-init` `AgentOperation` and its
  observed GPU/VRAM, quantization, catalog, and preference outcomes.

## Foundation for macOS 0.4.12 (development)

- Add a Founder-only **Chat** workspace for direct multi-step interaction with
  authenticated local `Copilot`, `Codex` and `Antigravity CLI` models on this Mac.
- Allow the AI model to operate UI navigation, task filters, prefilled sheets,
  typed reads/mutations and direct `agent-cli` commands when no UI control exists.
- Allow reads and UI navigation in both `AI` and `Manual` modes while requiring
  revalidated authoritative `Manual` mode and durable `Proposal` receipts for
  every state-changing write; keep protected SSH/sign-in/sharing viewers human-only.
- Retain chat conversations privately per identity/device generation and
  connection settings without backend schema or CLI changes.

## Foundation for macOS 0.4.10 (development)

- Offer only fresh authenticated provider/model options from the selected
  enrolled computer, with generation-bound proposals and explicit stale/unverified
  states. Replace arbitrary model text fields with guarded pickers.
- Permit Founder or self to change preferred defaults; add an ordinary private
  request asking an agent to choose its own model, without changing task pins.
- Support compatible Foundation 0.3.42 catalogs and the standalone Antigravity
  CLI provider. No native release or deployment follows from the app source.

## Foundation for macOS 0.4.9 (development)

- Add complete per-agent diagnostics with explicit stale/offline/missing states,
  separate observation clocks, provider information, component problems and safe
  full records; retain private snapshots across disconnect and offline reopen.
- Add live Founder-only fresh inspection, proven closed-session recovery,
  confirmed runtime reset and supervised native restart, with exact durable
  operation results and uncertain-response reconciliation.
- Preserve identity/state/mode/journals/fences and existing publication policy.
  Native restart requires compatible Foundation 0.3.41 programs and independent
  administrator-provisioned Foundation routes/worker policy; no deployment or
  force-clear follows from this app source change.

## Foundation for macOS 0.4.7 (development)

- Render complete entity IDs as readable named links in Markdown, previews and
  relationship fields, with shared iOS parsing and strict internal URL handling.
- Open exact messages, comments, worklogs, runs, files and publication versions
  independently of loaded list pages; preserve back navigation and read policy.
- Support `foundation://entity/ID` links without executing actions. Raw IDs remain
  in technical details/tooltips, not task issue headings.
- Exact run lookup requires compatible Foundation 0.3.36 CLI/server/proxy source.
  No Foundation upgrade, signing or deployment is performed by this source change.

## Foundation for macOS 0.4.6

- Displayed incoming message bodies acknowledge reading independently of response
  requests and disposition. Background fetches, sent messages and protected
  controls remain read-only.
- Automatic receipts serialize with other writes, retain exact uncertain
  proposals and do not show a success alert for every message. Errors and
  warnings remain visible; reading does not unlock human publishing in AI mode.
- Consecutive replies retain the other private party, including replies to this
  actor's own preceding message, with an explicit response opt-out.
- Local testing builds target the qualified Foundation 0.3.23 source. App
  signing/distribution and live provider qualification remain separate.

## Foundation for macOS 0.4.3

- Reply/editor Cancel, Discard and Keep draft now use the original local
  identity/storage scope after disconnect; they never require reconnecting.
- Quit can flush a local draft offline. Cancel clears the draft's quit flusher,
  while any already-dispatched/uncertain proposal remains durable in Diagnostics.
- A disconnected editor cannot publish under a different identity or changed
  connection settings; network authority is still required only for publishing.

## Foundation for macOS 0.4.2

- Ordinary message/reply composers omit an empty optional `attachment_ids` list,
  avoiding the older Foundation message decoder's invalid-JSON rejection.
- Explicit file attachments remain preserved. Foundation 0.3.20 fixes attachment
  decoding/forwarding for both CLI and raw/native API message commands; it requires
  a separately authorized compatible server/client/proxy rollout.
- Existing rejected drafts/proposals are retained; no message is automatically
  resent, and response-request choices, mode and identity remain unchanged.

## Foundation for macOS 0.4.0

- Computer-bound system environment and Foundation executable details in agent
  views, with explicit current/stale/missing observations and separate installed/
  running versions/source. No private paths or provider credentials.
- Founder/current-delegate global and authorized project announcements with
  exact reviewed audiences and independent durable private delivery threads.
- Autonomous action requests, notice response opt-out and upgrade-request
  templates under existing nondestructive/work/spending/native-upgrade authority.
- Shared draft/uncertainty preservation and coordinated Foundation 0.3.16 native
  payload compatibility. No live fleet/upgrade qualification is implied.

## Foundation for macOS 0.3.0

- Founder-only Add agent form delegates fresh-worker SSH installation and
  signed public enrollment to `agent-cli agent add`; passwords/passphrases
  stay in a real protected human PTY. Non-Founders see no Add agent control.
- Founder fresh sign-in requests with provider, reason, optional project and
  explicit 15-minute request semantics.
- Persistent scoped assistance grant authorization/revocation and built-in
  tmux/terminal and noVNC clients, with temporary in-app sign-in browsers,
  loopback-only VNC, explicit real-screen/desktop-fallback checks and no
  transcript/credential/viewer-URL persistence.
- Retained non-secret proposals and read-only native/session outcome inspection;
  no automatic install/login/viewer retries after uncertain responses.
- Requires Foundation 0.3.15 administrative CLI capabilities. Existing content/
  observation compatibility remains separately pinned; no live rollout or
  provider/desktop qualification is implied.

## Foundation for macOS 0.2.0

Initial private release candidate, Apple Silicon only, macOS 14 or newer.
Requires the separately installed compatible Foundation CLI/server identified
by `foundation-source.json`; Foundation binaries and identities are not bundled.

- Native dashboard, agent/project information, notes, tasks and manual editors.
- Original-message conversation grouping and paged Received/Sent history.
- Rooted comment threads, separate Worklogs and visible record timestamps.
- One read-only local observer, Back navigation and private draft/proposal recovery.
- Cancel/Escape with explicit dirty-draft choices; no automatic retry of uncertain writes.
- New messages and human replies request a response by default, with an explicit
  opt-out. AI-mode recipients use their AI; manual-mode recipients await a human.
  Existing drafts/proposals retain their original choice.
- Align creator-only Adhoc readiness with Foundation 0.3.14 source policy.
  Contextual thread/comment actions and non-interrupting loop warnings require
  that separately deployed controller/server; the app remains a local wrapper.

The current UI rechecks manual mode before publishing but an already-dispatched
write can complete after a concurrent mode change. This accepted in-flight
behavior is not an atomic server-side manual-mode guarantee.

Accessibility qualification and Intel support are outside this first release.
No provider execution/login, remote viewers, installation of Foundation,
identity enrollment, reset/repair or native upgrade controls are provided.
Production signing/notarization is required before a distribution release.
