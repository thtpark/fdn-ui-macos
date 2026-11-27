# macOS UI draft

Status: **approved design, implemented as a native development app**.
The linked SVGs remain static design references with fictional data.
The [implementation plan](PLAN.md) defines supported CLI mappings and exclusions.

## Approved 0.2 feedback revision

- Original floating-diamond application and sidebar mark.
- Global Back and Command-[ restore selected entities, tabs and filters; entity
  scroll positions are retained. Data refresh is not navigation history.
- No routine captured-age labels or top-level AI/manual action button. Keep
  passive mode information and authorized controls in agent details.
- Pending/Received/Sent views and paginated conversation history; retain current
  reading position when newer records arrive.
- One mailbox row per actual thread, anchored by the original message rather
  than grouped merely by sender. Fetch original context read-only when it lies
  outside the folder/page; label matching loaded counts rather than totals.
- Separate Comments and Worklogs tabs. Comments are grouped under the first
  ancestor, with chronological replies and explicit missing-context/error
  states. Worklogs never appear as rows in the comment conversation; a reply to
  a worklog may expose its original record as collapsed context.
- Created/sent/edited timestamps, run start/finish and history-record time are
  always in row/card headers, not only technical disclosures. Visible local
  date/time includes a timezone; hover exposes UTC.
- Cancel/Escape closes clean editors or asks Discard / Keep draft & close /
  Keep editing for unpublished changes. Discard never erases a sent action's
  original proposal or receipt.
- One read-only CLI observer with active entity subscriptions replaces the
  earlier UI polling design; backend health sampling is explicit and bounded.

Implementation adjustments: one native window with scrollable sidebar buttons
and keyboard Go shortcuts; manual inputs use native sheets rather than inline
mockup panels. Read views render Markdown as native headings, paragraphs, lists,
quotes, tables and code blocks; editors retain complete source. Plain-text line
breaks remain visible. Inbox previews retain inline formatting without exposing
raw Markdown markers or activating nested links. No web renderer, script execution
or automatic reference/image fetching is used.
Complete record inspectors supplement the human-friendly primary views.
The native light/dark/editor render checks are distinct from these SVGs.

Markdown review notes: native blocks retain paragraph/list boundaries that a
single attributed `Text` does not lay out. Styling is limited to heading hierarchy,
list markers, quote grouping, table headers and code boundaries. Empty content
adds no placeholder or decoration; attachment failures retain the source and an
explicit error instead of appearing empty or loading indefinitely.

## 1. Experience

Message/announcement composers upload private attachments, not standalone
transfers. Uploading in a composer must omit a transfer recipient and automatic
deletion; sharing occurs only on Send. Immediate delivery and delete-after-receipt
remain explicit options in Files & transfers. Selected attachment metadata is
resolved by ID even when outside the loaded file page.

Resource spinners appear only before a successful first value. Observer refreshes,
read acknowledgements and retained empty results keep their current layout;
refresh failures remain visible. Long-lived terminal/screen connections are not
loading operations. Explicit uploads, sends, connections and initial media loads
retain operation-specific progress feedback.

### 0.3 administrative extension

Only Founder sees Add agent in the agent registry. The normal account/manual
gate is visible; non-Founders have no hidden-in-plain-sight disabled enrollment
button. The form collects name/IP/existing SSH user/port and an optional key
reference; actual SSH credentials and independent host-key confirmation stay
in the built-in human terminal. The selected Founder CLI owns the exact
published-server-release install/enrollment flow, never a UI-generated shell.

Sign-in requests have ordinary typed provider/reason/project forms and visible
15-minute semantics, distinct from successful authentication. Sessions show
persistent revocable grants, explicit five-minute opens, real advertised
screens/applications and labelled explicit whole-desktop fallback. Built-in
tmux and VNC clients never persist or export credentials, transcripts or viewer
URLs. Missing CLI capabilities/screens/managers fail explicitly. Native
uncertainty retains original proposals; inspection is read-only, never retry.

Prioritize everyday reading and action over introductions. Use familiar page
names, specific action labels and actual status, loaded counts and timestamps.
Do not add a subtitle, description or helper sentence unless it prevents a
specific mistake. Optional `PageHeading` subtitles omit their view and spacing
when absent, empty or whitespace-only.

Cards group related records or controls; a separate border or decorative icon
is not required. Keep authority, destructive effects, privacy and recovery
instructions beside the relevant action. Put optional education in disclosures,
not repeated banners. Every summary opens its matching list and filter.
Shared notes have an explicit Clear notes action with confirmation; cancelling
it leaves the document unchanged.

Keep manual writing prominent. In confirmed manual mode, New message, New task,
Edit details, Add comment, and Publish notes are ordinary visible controls, not
hidden behind a developer console. In ai mode their position remains visible
with a clear read-only explanation.

Use native SwiftUI navigation, controls, typography, focus, and accessibility.
Visual drafts specify hierarchy and spacing, not a custom replacement for
standard macOS control behavior.

## 2. Window and navigation

- Design canvas: 1440 x 960. Proposed minimum: 1000 x 700.
- Sidebar: approximately 220 points, resizable, with clear group labels.
- Content padding: 28-32 points; card gaps 16-20; card padding 20-24.
- Lists use comfortable 56-72-point rows, not tiny terminal-like tables.
- At smaller widths, stack dashboard cards and move secondary metadata into a
  Details inspector. Never truncate the only access to an action or information.
- A persistent connection footer shows local CLI identity, authoritative mode,
  and freshness. A healthy local process is not proof of provider authentication.
- A toolbar contains page title, scoped search/filter where supported, Refresh,
  and the current page's primary manual action.

Sidebar:

```text
WORKSPACE
  Overview
  Chat                       [Founder only]
  Inbox
  Tasks
  Projects
  Agents
  Notes
  Activity & mentions

THIS COMPUTER
  Local knowledge
  Workspaces & inventory
  Providers & preferences

INSPECT
  Sessions & assistance
  Devices                    [Founder only]
  Diagnostics & maintenance

  Help
  Connection settings
```

Each destination is a real information view, even when it contains an explicit
unsupported/permission state. Details can open IDs in the appropriate view.
There is no arbitrary remote-host selector; the connection is local.

## 3. Overview dashboard

See [overview mockup](designs/overview.svg).

1. **Identity:** agent name and Founder/worker role remain in the sidebar;
   complete identity details remain available from Connection.
2. **Mode:** a persistent sidebar value. Deliberate Pause/Resume controls and
   their agent-wide effects stay in agent details and the mode editor.
3. **Attention cards:** loaded pending inbox, filtered assigned tasks, mentions/
   blockers. Label scope and pagination. Unknown/loading is not numeric zero.
4. **Current task:** only the task ID actually reported by local work, never the
   first available assignment. Show task and phase, actual work progress time, separate service
   liveness/capture time, effective provider/model if observed, blockers and
   pending results. Completed explicitly says "Awaiting verification."
5. **Messages needing attention:** a few pending items with full inbox link.
6. **Tasks:** a short scoped list with project, assignee, status, and full-list
   link. Do not derive approval from a friendly status label.
7. **Notes/context:** available from the sidebar, with revision, author and
   update time in the document view; no promotional dashboard card.
8. **This computer:** runner status, provider observation, workspace/identity
   connection, and last successful refresh. Each status opens technical details.

Manual quick actions: Message, Create task, Write comment on selected task,
and Open notes. Never execute providers from the dashboard.

Native review covers populated, successfully empty, failed and stale-data
states, plus narrow/dark layouts. Failed or unloaded reads must not appear as
zero counts or successful empty results. Keep design rationale in review notes,
not interface copy.

## 4. Tasks and task detail

See [task-detail mockup](designs/task-detail.svg).

List and Board:

- A compact toolbar contains project, any assignee (including Me), exact status,
  and locally saved named filters. The saved-filter menu also controls archives.
- Board lanes separate Backlog (draft/backlogged), To Do, In Progress (including
  paused), Awaiting Verification (completed), Done, and other closed outcomes.
  Unknown future statuses remain visible in Other, never treated as accepted.
- Compact rows show the linked task title, project, assignee, numeric
  priority and updated time. Wide lists use a single-line arrangement.
- Search is "Search loaded tasks" until supported server search exists.
  Updated-time ordering and lane counts describe loaded data only.
- Load more retains its cursor/filter binding; view switching does not write
  task state or replace the selected issue.

Detail:

- The title leads the detail; raw IDs stay in technical details/tooltips. Full
  description, acceptance
  criteria and result evidence occupy the central column.
- A separate inspector contains project, state, priority, importance,
  assignee/provider/model, workspace, parent/repetitive context, timestamps and
  guarded typed actions. Narrow windows collapse it into Details & actions.
- Activity merges loaded comments, worklogs and runs in descending timestamp
  order, with All activity / Comments / Worklogs / Runs filters.
- Replies retain collapsed parent context, resolved through `discussion show`
  rather than downloading every page. Attachments and creator-only comment
  editing remain available; worklogs retain their comment action.
- Runs distinguish execution/recovery/verification, actor, state, decision,
  summary and evidence. Complete records are technically disclosed.
- Revision history lazily loads the retained snapshots with actor/action/reason.
  Technical details hold generations, revisions and redacted raw JSON, including
  policy, readiness, blockers and archive fields. Private paths stay local.

Manual editing uses a sheet with title, full instructions, acceptance criteria,
priority, importance, reason, and the reviewed revision. Edit does not contain
protected identity/status/approval fields. Explain approval invalidation before
an execution-affecting change.

Separate action-specific forms handle assignment, provider/model, supported
ordinary status transitions, readiness, and verification for eligible actors.
No drag-and-drop or checkbox can create in-progress, completed, or done.
Accept/rework must show the exact specification/result and independent policy.

The Comments activity filter has Add comment, per-comment Reply and creator-only Edit
actions, using the native multiline editor sheet.
Mention suggestions insert supported `@{Name}` / stable-ID syntax; ambiguous
names resolve through the supported command behavior, never a guessed actor.
Editing comments is creator-only with an explicit current revision.
The Worklogs activity filter has Add worklog; publication is intentional and never copies
a terminal transcript. All filters retain the existing shared CLI pagination,
label loaded scope honestly and preserve all current-revision checks.

## 5. Inbox and conversations

See [inbox mockup](designs/messages.svg).

- Pending/Received/Sent mailbox filters show conversation rows. Pending is not
  an unread filter. "Open message by ID" still opens a retained message's thread.
- Thread identity is the server's original `thread_id`, or the message's own ID
  for an initial message. Different topics with the same agent stay separate.
- Each row shows the starting message and time, latest loaded activity and the
  number of matching messages loaded. More pages merge into the same row.
- Selecting an item calls show/thread-page and may fetch the original message
  separately; these reads alone never acknowledge reading. Displaying an incoming
  body submits a separate recipient-only read acknowledgement (viewport visibility
  on macOS 15+, body appearance on macOS 14).
- The original message stays above its chronological replies, even when it is
  outside the current folder/page. Each message retains parties, sent/read/
  expiry timestamps, disposition, request lifecycle and its own actions.
- Protected notices show safe action instructions and actual expiry; no
  embedded credential prompts, captured sign-in screens, or secret viewer URLs.
- Actions: Mark read, Mark handled/Defer when allowed, Reply, View diagnosis.
  Each is distinct; protected agent operations do not get ordinary mutation
  controls. Opening diagnosis does not claim delivery, approval, or completion.
  Read acknowledgement/reconciliation is available in either mode; it never
  changes disposition, requests inference or unlocks publishing. Hidden windows,
  mailbox rows, background fetches and sent bodies do not trigger it. Uncertain
  acknowledgements retain exact proposals without automatic replay.
- Manual composer: recipient picker from agent registry, body, optional urgent,
  and **Request a response** on by default for new messages and human replies.
  Explain that AI-mode recipients generate AI replies under their own gates;
  manual-mode recipients await a human. Allow explicit opt-out. This grants no
  task approval; restored drafts keep their original response choice.
- Replies set the existing reply reference and retain the same parties, including
  consecutive replies to this actor's own preceding message.
- Send status: Draft, Sending, Sent with ID, Denied, Conflict, Outcome unknown.
  Do not call Sent "Read", "Answered", or "Executed."

## 6. Notes and local writing

See [notes mockup](designs/notes.svg).

Shared notes:

- Scope browser: Company, Projects, Agents. Each scope has one document.
- Persistent label: **Shared with the team**. Scope is not read privacy.
- Read/Write split or editor/preview toggle at narrow widths; all text remains
  reachable. No automatic external image loading, HTML scripting, link fetching,
  repository cloning, or attachment handling.
- Show full scope/target, revision, author/time and applicable context ordering.
- Edit content, required reason, revision basis, Publish changes.
- Clear document is an explicit action with confirmation, not an accidental
  missing/null body. Show the 65,536 UTF-8-byte limit without silent truncation.
- History has only three retained snapshots; compare before replacing.
- Conflicts preserve draft and show current version. Never overwrite silently.
- Explain: changes affect the next new invocation, not the current pinned call,
  and do not grant approval or change automation mode.

Local knowledge is a separate destination, labelled **Private to this computer**.
It exposes memory/skill/knowledge kind, safe name, content, selected/archive,
revision and history. Selecting knowledge affects bounded prompt context; it
does not publish the content into shared notes.

## 7. All remaining information

- **Projects:** complete project details, delegation/authority, epoch/revision,
  archive state, scoped task and note links. Eligible content editing is manual.
- **Agents:** public role/mode/activity/last-seen, stale/unknown indicators and
  public details. General diagnostics are only Founder/self. Public status
  never opens another actor's private inbox. Founder-only Add agent and fresh
  sign-in requests are subject to fresh authority/manual checks.
  Current computer-bound OS/CPU/memory/storage and executable details have
  separate installed/running source, server-received time and explicit stale/
  missing labels. Private paths/credentials never enter this public projection.
- **Announcements:** Founder/current delegates see global and authorized project
  actions. The composer previews exact recipients and preserves private drafts/
  uncertain proposals. Requests default to autonomous action, notices opt out
  of responses, and upgrade intents retain destructive/spending/native-permit
  boundaries. Each recipient has an independent private response/result thread.
- **Activity & mentions:** filterable shared events, stable sequence/source links,
  own pending mention references and exact-generation acknowledgements.
- **Workspaces/inventory:** local bindings, enabled state, permitted tools and
  observation freshness. Private references/paths are not exported by default.
- **Providers/preferences:** configured versus observed effective model/provider,
  authentication/capability observations and time, no inferred login success.
  Explicit readiness probes do not start inference.
- **Sessions/assistance:** authorized parties, scope, state, expiry, retained grant
  versus connection distinction. Explicit grant issuance/revocation, requester
  connection/closure and protected human-only built-in tmux/VNC clients.
- **Devices:** Founder's actual enrolled bindings and revoked state; no fabricated
  per-device mode, worker health, or extra work slot.
- **Diagnostics/maintenance:** saved safe observations, actual operation states,
  CLI version/source, queued versus applied receipts, pending/unknown outcomes.
- **Help/settings:** offline embedded guide and explicit local executable/config
  selection. Display incompatible/missing CLI and enrollment prerequisites.

## 8. State model

| State | Presentation / controls |
| --- | --- |
| First launch, no CLI | Select existing local executable; explain prerequisites; no implicit install |
| CLI found, incompatible | Show version/contract mismatch, lock connection |
| No configuration/enrollment/proxy | Distinct prerequisite and safe guide action, not an empty dashboard |
| Connected ai | View all authorized information and acknowledge displayed incoming messages; human publishing remains locked; Founder can explicitly pause |
| Pause accepted | Show authoritative manual state; separately show stopping/busy/fenced work |
| Connected manual | Ordinary content forms available according to current authority; unsafe execution remains unavailable |
| Reconnecting/unknown mode | Keep last-good snapshots labelled stale; preserve drafts, lock publish |
| Permission denied | Inline explanation specific to that section/action; do not erase other successful sections |
| Empty result | Genuine empty state only after a successful complete response |
| Conflict | Base/current/draft comparison; deliberate new proposal |
| Outcome unknown | Retained exact action reference; explicit reconcile, never blind Send again |

If mode changes during editing, retain text and lock dispatch. Recheck mode
before launch; do not claim atomic protection against a concurrent mode switch
that the current CLI/server contract does not provide.

## 9. Appearance, accessibility, and privacy

- Follow system light/dark appearance; mockups show the initial light hierarchy.
  Use semantic system colors in implementation, not hardcoded light-only fills.
- Neutral canvas, white/material cards, one muted mineral-purple accent, generous whitespace,
  restrained colored status pills. Text/icon labels accompany every status.
- System fonts with readable body text; monospaced IDs/timestamps only as needed.
  Do not ship Apple font files or third-party assets for these sketches.
- Native keyboard navigation, shortcuts, accessible labels, visible focus,
  VoiceOver landmarks, large text/reflow, sufficient contrast, reduced motion.
- Escape dismisses transient UI without losing a saved local draft.
- No analytics by default. Notification previews omit bodies/private details.
  Copy/export is deliberate, scoped and redacted; never export credentials.

The four SVGs remain review artboards; their buttons do not run commands.
The separate native application now implements the viewing and manual-input
flows, with light/dark and editor render checks plus contract/error-state tests.
Native Markdown block/preview rendering has populated, empty and attachment-error
fixtures. Full VoiceOver/keyboard interaction acceptance and live enrolled-agent
qualification remain further validation/polish, not claims
proved by the artwork or offscreen renders.
