# Foundation for macOS: implementation plan

Status: **approved design; macOS development implementation built and locally
tested**. Release/live qualification remains separate.
Prepared 2026-10-29 UTC.

Contract baseline: Foundation 0.3.11, commit
`b705a096433104660137aa34664da1475edc44a4`; application/API schema 2,
native protocol 2, server SQL 7, local SQL 1.
These identify the inspected Foundation source, not a built app or deployed
machine. No enrolled identity or live service was inspected.

### Implementation checkpoint

The approved 0.2 feedback revision supersedes the older polling/pending-only
limitations below. Foundation 0.3.12 adds SQL8 query indexes, party-private
history/thread pages and a versioned read-only stdio observer. The app now uses
one observer process, scoped subscriptions and callback snapshots, not a UI
refresh timer. Remaining health/local-state sampling is CLI-side and
active-interest-only. Existing mutation/proposal/replay authority is unchanged.

The UI adds a floating-diamond app icon, global Back routes, native scroll
memory, dated timelines and Cancel/Discard/Escape confirmation. Routine
"Captured ... ago" labels and top-level mode actions are removed.
The threading revision groups mailbox rows by the actual starting message,
keeps per-message read/reply/disposition actions, and separates task Comments
from Worklogs. Comment ancestors outside loaded pages use the read-only
`discussion show ENTRY` / observer `entry` contract; missing or failed context
is explicit, and no whole-discussion download is needed to find a parent.
The threading checkpoint passed 45 Swift tests without failures/skips, including
separate native Comments/Worklogs renders. Earlier 26/30-test counts below
describe the preceding development checkpoints.
The 0.1 checkpoint and design choices below remain historical context.
The final 0.2 validation passed the full Foundation suites/protocol check and
30 Swift tests without failures/skips, including real Go/Swift pipe
interoperability, unconnected Back navigation, dated timelines and native
light/dark/editor renders. The development app/icon bundle was rebuilt and its
ad-hoc signature verified; no live rollout was performed.

The macOS app now implements the viewing/manual workflows described below.
SwiftPM builds the SwiftUI app and libraries; the development helper creates
an ad-hoc-signed app bundle rather than maintaining a second Xcode project.
The initial app uses one native window, dedicated native input sheets, and complete
plain Markdown/source views rather than a web renderer or shell console.

Observed locally: 26 tests passed with no failures or skips when supplied the
source-built CLI for offline compatibility. Six main screens, three manual
editors and a narrow dark dashboard are rendered by native tests; editor opacity
and dark-sidebar text are checked, not inferred from a static SVG.
Strict Swift formatting/lint and the development bundle build also passed.
See [README.md](README.md) for reproduction and exact evidence limits.

M0-M3 source functionality is implemented. No live enrolled-agent acceptance,
provider execution, hosted CI, Developer ID/notarization or production release
is implied. I0 remains the separate next platform gate.

## 1. Product contract

Build a human-friendly view over `agent-cli`, not another Foundation client,
server, controller, database, or identity owner.

Confirmed product decisions:

1. Native SwiftUI with a spacious, dashboard-oriented layout.
2. Summaries must lead to complete lists, details, histories, and technical
   information; the dashboard must not replace access to information.
3. Use the existing local CLI, account, HOME, configuration, and identity proxy.
   The app has no arbitrary remote-agent connection mode.
4. Human inputs remain first-class: messages/replies, task details, comments,
   worklogs, shared notes, and local knowledge.
5. Human business writes are enabled only after confirming the connected actor's
   authoritative manual mode and the relevant authority. Founder pause controls
   are the explicit exception needed to enter manual mode.
6. Deliver macOS before iOS. The accepted iOS scope is a foreground Founder
   device with embedded runtime libraries, not an always-on worker.

"Local" describes the UI-to-CLI boundary. The CLI may still communicate with
the configured Foundation server through its existing authenticated transport.
Offline viewing is not a promise of access to uncached server data.

## 2. Scope and deliberate exclusions

The first complete macOS version includes every information area in section 5,
manual content editing, and eligible task/project decisions. Common actions have
normal forms; technical information remains reachable through details, not a
raw shell console.

The 0.3 source revision adds Founder-only fresh-worker SSH onboarding, fresh
sign-in requests and protected grant-backed terminal/VNC clients. It retains
the original viewing/manual-content architecture and exact uncertainty rules.
The original v1 exclusions below now apply except for these explicit flows.

Not part of this app:

- Installing a Foundation server, registering root/system services, running
  another daemon, recovering identities, enrolling Founder devices or silently
  updating the local CLI. Fresh workers use Founder's `agent add` under the
  target's existing non-root user and exact published server release.
- Capturing credential UI, arbitrary provider execution, `work run`, inference,
  upgrades, reset, repair or force-clear buttons. Protected grant-backed
  authentication terminals and VNC are explicit human-only views, not a shell
  console or ordinary captured JSON process.
- A new messaging archive, attachment store, cloud sync, remote filesystem
  browser, agent impersonation, or independent approval rules.
- Access to another computer's private knowledge, workspace paths, or provider
  credentials. "All information" means information exposed to this local
  identity through the supported CLI.

Devices and maintenance receipts remain read-only. Assistance grants may be
explicitly issued/revoked by Founder; current requesters can open and close
their scoped sessions. The CLI/server recheck authority and own target cleanup.

## 3. Architecture

```text
SwiftUI screens and view state
          |
Typed command descriptions + JSON DTOs
          |
Local process adapter: Foundation.Process, argv, stdin/stdout/stderr
          |
Selected installed agent-cli
          |
Existing owner-only local agent-identity proxy
          |
Existing pinned SSH / inner mTLS / native protobuf
          |
Foundation authority and persistence
```

Keep the implementation small: native views, a typed CLI adapter, and a private
draft/operation store. No generic HTTP bridge, app-owned web server, generic plugin layer,
or new authoritative database. Add a reusable Swift package only when both
platforms have actual shared DTO/command code; do not copy business policy.

### Executable and account discovery

- Prefer an explicitly selected installed executable; offer the documented
  managed binary location when present. Do not rely on a login-shell PATH.
- Select an explicit private configuration when the default is not appropriate.
  Bind a running window/session to one executable, configuration, instance,
  agent, and optional device binding.
- Run under the current user. Do not switch users, synthesize another HOME,
  import identities, copy keys, or change provider/XDG/SSH credential settings.
- Verify `--version`, supported offline help, public identity, and `status`.
  Refuse an incompatible contract explicitly; do not parse human tables.
- On identity/configuration changes, cancel the app's reads/watch, lock writes,
  and reopen the connection deliberately. Never reuse drafts across actors.

Proposed initial target: macOS 14+ on Apple Silicon, matching the current
Foundation macOS release architecture. Confirm the deployment target during
the first build; Intel support needs a compatible CLI and separate qualification.
Use direct distribution. Signing/notarization is a future authorized release
step, not permission to purchase accounts or publish a build.

### Process contract

All global flags precede the command; IDs precede leaf flags:

```text
agent-cli --config CONFIG --json --non-interactive --timeout 30
          --operation-id OP --expected-rev REV
          task change TASK --input -
```

The invocation above is illustrative argv, not a shell command string.
Send bounded UTF-8 JSON on stdin and close stdin after the body. Never use
`sh -c`, concatenate user input into a command, or put message/note bodies in
arguments, diagnostics, or process titles.

Decode `ok`, `data`, `operation_id`, `warnings`, and
`error:{code,message,retryable}` together with the actual exit status. Missing
output, invalid JSON, process launch failure, unexpected exit, and incompatible
fields are visible failures. Do not turn them into empty lists or "offline but
healthy." Tolerate additive optional DTO fields; reject missing required data.

Finite commands, watch envelopes, and stderr have explicit resource limits.
A response exceeding a limit fails visibly without presenting a truncated
record as complete. Determine final byte budgets using the contract fixtures.
Drain stdout/stderr concurrently to avoid pipe deadlocks; keep private stderr
out of shared exports.

Use one writer per connection, bounded read concurrency, and one shared watch
child for visible windows. Quit stops only app-owned children, never the existing
identity proxy, runner, provider process, or unrelated CLI sessions.

Protected administration is a separate PTY lane: no `--json`,
`--non-interactive`, captured output or transcript persistence. The native
terminal renders bytes only to the human. For VNC, the existing CLI alone owns
an authenticated loopback helper serving bundled trusted noVNC; its one-use URL
stays in ephemeral UI memory and an exact-origin, nonpersistent web view.
Explicit human HTTPS links use a separate ephemeral browser. Raw credential UI
never enters the shared model/ordinary JSON transport or durable proposals.
Keep original non-secret operations; outcome inspection never replays native
installation, login or session creation.

## 4. Read freshness and human-write safety

### Refresh

1. Fetch required snapshots at connection, view selection, foreground return,
   and explicit Refresh. Independent sections can succeed/fail independently.
2. Use `watch` as a public-event invalidation hint for relevant shared views.
   It emits JSON page envelopes, not raw event-only lines. Deduplicate by
   sequence and retain opaque cursors without interpreting them.
3. Watch is bounded by the global timeout, at most 300 seconds. Restart with
   the last observed cursor, back off on failure, and revalidate visible
   snapshots after reconnect. Do not depend on the CLI's shared local watch
   checkpoint as this UI's sole synchronization state.
4. Public watch does **not** deliver private inbox/session/operation updates or
   all local health/status observations. Do not claim full push or zero polling.
5. Proposed active-view budgets: local work/status at most once per 15 seconds;
   the visible inbox at most once per 30 seconds; the visible agent registry
   at most once per 60 seconds. Coalesce focus/watch/manual refresh requests.
   Suspend these timers and the UI watch when no app window is visible.
6. Other private/technical details refresh on open, focus, explicit action, or
   completion of an action affecting them. No full-fleet or hidden-tab polling.

Show last successful capture, refreshing, partial, stale, and unavailable states.
A timestamp is not proof of progress. Pending inbox counts and task summaries
must identify their loaded-page/filter scope, never imply complete server totals.
Pagination uses `items`/`next_cursor`, 50 by default, never above the CLI's 200.
Search initially filters loaded items and is labelled accordingly; there is no
invented global full-text endpoint.

### Mode and authority

- Resolve the caller from `agent identity`/`status`, not a display name.
- Use server `Agent.mode`, revision, and Founder attribution. `mode show`
  is local configuration and is not sufficient to unlock controls.
- In ai mode the app is a viewer. Opening messages never marks them read.
  Unknown/offline/stale identity or mode locks publishing controls.
- Founder can explicitly request Pause to manual, including while viewing ai
  mode. Wait for the accepted authoritative mode and inspect active work/fences;
  pause does not prove that native work stopped.
- Resume AI requires confirmation and explains that manual controls will lock.
  Founder mode is agent-wide across its enrolled devices, not a local UI switch.
- Non-Founders cannot grant themselves manual mode. Explain the required
  Founder action without silently sending a message or changing local config.
- Manual mode is necessary, not sufficient: project authority, creator-only
  edits, current generations, private parties, and independent verification
  still apply. The CLI/server remains the authority.

The UI gate is not a new server-side security guarantee. Current ordinary
message/task/note writes do not carry an atomic "expected caller mode revision"
precondition. Recheck mode just before launch and lock on changes, but disclose
that a concurrently accepted mode change cannot roll back an already-dispatched
mutation. A stronger atomic manual-only guarantee needs an explicit upstream
contract change and tests, not a claim based on disabled buttons.

### Mutations

1. Load the exact current object, its revision, and any relevant project/spec/
   result context before preparing a form.
2. Preserve edits if mode/authority changes; disable publishing rather than
   discard text. Do not queue offline sends.
3. Before dispatch, persist a private immutable proposal containing actor/
   instance binding, operation ID, command, exact JSON, expected revision, and
   intended action. UI bookkeeping is not an authoritative task database.
4. Use `--input -`, stable operation IDs, and explicit expected revisions.
   Note creation explicitly uses revision 0; edits must never silently omit
   the user's basis revision and let the CLI select a newer one.
5. Disable duplicate submission across windows while pending.
6. Acknowledge only what the result proves: saved/published/sent, queued,
   conflict, denied, or outcome unknown. A successful send is not a recipient
   read/reply, task approval, or completed external action.
7. After timeout, cancellation, crash, or lost response, retain the exact
   proposal. Offer explicit reconciliation/exact replay through the CLI; never
   auto-retry a write, replace its operation ID, or update its revision.
8. A conflict shows base/current/draft. A revised proposal requires deliberate
   review, a fresh operation ID, and the newly reviewed revision.

Drafts and unresolved proposals are local, owner-restricted, excluded from
sync/exports, and bound to the identity. Normal server snapshots stay in memory
for v1; after relaunch offline there is no invented complete cache. Do not log
bodies, raw transcripts, keys, or private paths to analytics.

## 5. Current CLI capability map

The 0.4 source revision adds `agent environment AGENT` observation interests
and typed `announcement audience/send` flows. These require Foundation 0.3.16
native-payload-compatible programs. Environment reads are sampled only for
active interests by the existing observer; the UI does not spawn polling CLI
processes. Audience preview is explicit and not automatically refreshed into a
dispatched proposal. Broadcasts reuse private messages/exact receipts and the
existing autonomous action controller, not another registry/controller/slot.

These are existing Foundation commands mapped to the implemented app. Prefix
ordinary invocations with the validated configuration and structured flags.
`AGENT`, `TASK`, and other uppercase terms are placeholders.

| App surface | Supported reads / inspection | Human inputs after manual/authority checks |
| --- | --- | --- |
| Overview / connection | `--version`, `status`, `agent identity`, `work status`, `service status`; explicit `doctor` | Founder `agent mode AGENT --input -`; self `agent status --input -` |
| Tasks | `task list`, `task show TASK`, `task history TASK`, `task runs TASK` | `task create --input -`; `task change TASK --input -` with a typed kind |
| Task discussion | `discussion list TASK`, `mention list` | `comment add TASK --input -`, creator-only `comment edit COMMENT --input -`, `worklog add TASK --input -`, `mention acknowledge COMMENT --input -` |
| Inbox / conversation | `message inbox`, `message show MESSAGE`, `message thread MESSAGE`, `message diagnose MESSAGE` | `message send --input -`, recipient-only `message read MESSAGE`, `message receipt MESSAGE --input -`; eligible request reporting in advanced details |
| Projects | `project list`, `project show PROJECT` | `project create --input -`, authorized `project change PROJECT --input -`; delegation/creation grants remain a follow-on admin action |
| Agents | `agent list`, `agent show AGENT`; authorized saved `agent diagnose AGENT`; local `agent add-status OP` | Self status, Founder pause/resume, Founder-only `agent add` in a protected PTY and `agent request-sign-in AGENT --input -`; no non-Founder Add agent UI |
| Shared notes | `note show company`, `note show project PROJECT`, `note show agent AGENT`; corresponding `note history`; `note context [--project PROJECT]` | `note set --input -`, complete document, reason, exact revision |
| Local knowledge | `knowledge list`, `knowledge show KIND:NAME`, `knowledge history KIND:NAME` | `knowledge put --input -` for memory/skill/knowledge with revision/selection/archive controls |
| Workspaces / computer | `workspace list`, `inventory show`; explicit `inventory refresh` | Workspace binding/enable/disable is a separately confirmed local tool-permission flow after content editing is stable |
| Providers / preferences | `preferences show`; explicit `provider status [--provider ...]` without inference | `preferences set --input -`; provider install/login/update/exec excluded |
| Activity | `watch [--project PROJECT --task TASK --since CURSOR --limit N --once]`, histories and mentions | Discussion/mention actions above; never an auto-published terminal transcript |
| Sessions / grants | Party-scoped `session list`, `session show SESSION`, `assistance list`, `assistance show GRANT`; advertised agent screens; `assistance status OP` | Founder `assistance grant/revoke`; own exact grant `assistance open` in protected built-in tmux/VNC; requester `session change` close; no inferred authorization |
| Founder devices | `device list`, current `agent identity` | Read-only in v1; registration/revocation/recovery is separate |
| Diagnostics / maintenance | `agent operation REQUEST`, `upgrade status`, redacted `config show` | Inspection only; refresh/reset/repair/upgrade actions excluded |
| Help | Offline `guide list`, `guide show PATH`, supported command help | No automatic guide installation or reference fetching |

Important limitations:

- `message inbox` is a pending inbox, not a complete historical mailbox or a
  global unread-message API. Threads are bounded. Offer open-by-message-ID and
  retain the current session's visited threads; do not invent Sent/Archive data.
- Message `read_at`, disposition, and requested-response lifecycle are separate.
  Explicit "Mark read" is never triggered by selection or scrolling.
- Shared notes are company/project/agent documents, one per scope, readable by
  the team. Local private writing uses `knowledge`, not a new note endpoint.
- Histories expose the latest three retained snapshots, not unlimited history.
- Other agents' public status is not permission to read their private local
  health/messages/knowledge. Missing data stays unknown.

## 6. Ordered delivery

| Milestone | Work | Exit gate |
| --- | --- | --- |
| D0: design review | This plan, screen specification, static visual drafts | User approves scope, layouts, and remaining caveats; no app coding before this |
| M0: CLI boundary | Xcode app, typed command runner, fixture CLI, connection setup, DTO/error/compatibility handling | Real child process + stdin/stdout tests; no live identity, service, inference, or direct database access |
| M1: complete viewing | Dashboard, paged tasks/discussion, inbox/thread, notes, projects/agents, all technical areas, public watch and bounded refresh | Every read surface in section 5 reachable; stale/partial/denied/empty states distinct |
| M2: manual content | Drafts, exact write/reconciliation flow, messages/read/disposition, task create/edit, comments/worklogs, shared notes/local knowledge, self status/preferences | ai/offline lock, current-revision conflict, lost-ack, double-click, creator/recipient/scope denial tests |
| M3: decisions and polish | Eligible assignment/provider/status/readiness/verification/project changes, explicit workspace permission flow, accessibility/light/dark, privacy, release preparation | Typed action-specific forms; no synthetic completed/done; UI tests and authorized macOS real-device acceptance |
| M4: release gate | Source-bound CI, approved signing/notarization/distribution procedure | Actual signed app/CLI compatibility and installation checks; no automatic publication |
| I0 onward | Begin the separate iOS feasibility milestone | macOS boundary/DTO contracts stable; iOS constraints pass its own gates |

Task editing must warn that execution-affecting edits invalidate prior approval.
Readiness/verification are exact-context decisions, never a generic "Done" toggle.
No milestone automatically starts inference, enrolls a device, deploys, or spends.

## 7. Verification plan

The implementation adds the following tests/acceptance areas. The local suite
covers the contracts summarized in the checkpoint; broader real UI interaction,
accessibility and live-device/release acceptance remain separate:

- Process boundary: exact argv/global-flag ordering, stdin JSON, non-interactive
  flags, simultaneous pipe drain, launch errors, cancellation, process ownership,
  and bounded malformed/oversize output.
- Envelopes: success/warnings, exit codes 0/2/3/4/5/6/7/8/9/130,
  contradictory envelope/exit, absent optional fields, incompatible version.
- Reads: empty vs denied/unavailable, paginated lists, deduplicated watch replay,
  watch timeout/reconnect, no private updates falsely inferred from public watch,
  separate liveness/progress/capture clocks, no incomplete-count claims.
- Writes: one stable proposal per human action, exact revision, bytes/Unicode
  limits, command-side denial, lost acknowledgement, crash/reopen, no auto replay,
  identity switching, stale/changed mode, and cross-window double submission.
- Semantics: selection does not call `message read`; handled is not read;
  response requested defaults on with explicit opt-out; completed is not done; shared note scope/clear/
  revision and creator-only comment edits retain their actual contracts.
- UI: all navigation destinations and technical details reachable; keyboard,
  VoiceOver, large text, light/dark, narrow windows, long IDs/content, retained
  drafts, loading/empty/error/conflict/unknown-outcome states.
- Resource acceptance: at most two finite reads, one writer and one watch per
  connection; no hidden-window refresh loop; visible refresh rates obey section
  4. Use deterministic fixtures and a controlled clock to measure these budgets.
- Responsiveness target: selection, typing, and opening a locally loaded detail
  have no main-thread process/file/network waits; test with a 10-second hung CLI.
  Establish rendering/latency budgets on a stated machine before making claims.

Use XCTest/XCUITest and a deterministic fixture executable. Any upstream
Foundation behavior change additionally requires its own smallest related tests,
protocol check when relevant, and the required full source suites. Use temporary
state/loopback fixtures, never production keys, host services, or paid providers.

## 8. Source references and approval gate

Inspected source and authoritative references:

- [Command reference](../fdn/COMMANDS.md)
- [Authority, modes, notes, devices, privacy, and task states](../fdn/SCHEMA.md)
- [Development boundaries](../fdn/DEVELOPMENT.md)
- [Existing tests and evidence limits](../fdn/TEST_PLAN.md)
- [Delivered scope versus roadmap](../fdn/IMPLEMENTATION_PLAN.md)
- [CLI dispatch/envelopes](../fdn/internal/cli/app.go)
- [Task/message/watch commands](../fdn/internal/cli/agent.go)
- [Durable CLI write proposals and local status](../fdn/internal/cli/worker.go)
- [Note command behavior](../fdn/internal/cli/notes.go)

Design approval was received, including flexibility to adjust native layouts.
The macOS development app is implemented and tested locally; Foundation source,
releases, live identities and deployments remain unchanged. Next: explicit
live macOS acceptance when authorized, then the iOS I0 runtime feasibility gate.
