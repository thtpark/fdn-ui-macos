# Foundation for macOS

[The Foundation Philosophy](MANIFESTO.md) · [Foundation Community License 1.0](LICENSE)

Foundation is source-available. You can self-host it, adapt it privately, and
sell the work your team produces. You can share copies for free under the
same terms. Selling Foundation or a modified version, or charging for hosted
access to either, requires separate written permission. Earlier versions
retain the licenses under which they were released.

A native SwiftUI desktop app around the **installed local `agent-cli`**.
Development version `0.4.44` supports Foundation's automatic agent updates
from `0.3.94` and keeps the `0.3.93` helper SDK pinned in
[foundation-source.json](foundation-source.json). It includes a Founder-only
direct AI Chat workspace, realtime **Messages** rooms (1:1, group and project
rooms), a Finder-style **Files** explorer, idle-generated recurring task
schedules and occurrences, per-agent credit usage and Founder date-range
explorer, unified terminal and VNC screen sharing, optional Foundation-routed
Founder SSH onboarding, protected sign-in clients, computer environment
monitoring, scoped announcements, and deliberate publications.
It does not replace Foundation's CLI, identity proxy, service, authority or database.

Open **Updates → Version history** to browse recent releases, explore the
evolution overview, or see only releases with upgrade guidance. Enter a
version prefix for suggestions. Compare excludes the starting version and
includes the target. Reading history never starts an upgrade.

Version history requires an installed `agent-cli` from Foundation 0.3.99 or
later. The full archive also requires a history-enabled server. The pinned
SDK builds only the Founder update helper.

The server provides the full archive, newest first, up to 50 entries per
page. **On device** reads the recent history bundled with the installed
CLI. If the server cannot provide the initial page, the viewer switches to
that local source. **Saved pages** holds up to 12 previously viewed server
pages (2 MiB total) for the last connected account and device in private
storage. Saved pages show the time they were read and are kept separate
from live results. Search suggestions are never saved. The published
release notes link also works with older CLI versions.

The portable `FoundationCore` library is now shared with the sibling iOS app:
DTOs, commands, editor drafts, thread projections, paging, manual policy and exact
proposal storage have one implementation. macOS process adapters remain
platform-gated; the native macOS app still uses its installed local CLI.

![Tasks Focus workspace with simplified sidebar navigation, awaiting verification queue, pending mentions, assigned tasks, and split issue detail](Assets/Screenshots/overview.png)

> Screenshots in this README are rendered from deterministic mock data via `ReadmeScreenshotTests`, not live enrolled agents or servers.

## Founder AI chat

Founder can open **Chat** from the Workspace sidebar to interact directly with
an authenticated local AI model (`Copilot`, `Codex`, standalone `Antigravity CLI`
or managed `Local` Ollama) reported on this Mac. In **Providers & preferences**
(or from the **Sign in / Manage providers** key button in **Chat**), Founder can
install/update standalone provider CLIs and complete protected human sign-in
directly in the app’s terminal. Codex supports ChatGPT sign-in or an OpenAI
API key. Copilot uses device-code login and Antigravity CLI supports
`GEMINI_API_KEY` or Google OAuth. The app refreshes provider status and
publishes authenticated `model-options` for this Mac. The model operates in a bounded
multi-step action loop: it can run local shell commands, read Foundation
resources, navigate screens, update task filters, open prefilled native review
sheets, execute typed mutations and run direct `agent-cli` commands when no
dedicated UI control exists.

Non-destructive and reversible commands (read-only shell commands, builds/tests,
creating new files/directories, reversible Git/GitHub operations such as
`git add`/`commit`/`branch`/`switch`/`stash`/`push` and `gh pr`/`issue`
creation/closing, and reversible Foundation reads/UI/write actions) run
automatically without confirmation. Only irreversible destructive commands
(`rm`/`unlink`, clobbering existing files without backup, `git reset --hard`,
`git clean -f`, `git push --force`, `gh pr merge`/deletions, process kills) and
irreversible Foundation actions (`fileDelete`, `runtimeReset`, `nativeRestart`,
`device revoke`, `agent recover`, cancelling/archiving tasks, applying upgrades)
pause and request explicit in-app Founder confirmation (`Allow & Run` / `Deny`)
before executing. The chat composer supports `Enter` to send and `Shift+Enter`
for newlines. Every Foundation content write revalidates current Founder identity
and requires authoritative `Manual` mode, recording durable `ui_...` operation
proposals in local owner-only storage for exact reconciliation. Protected
human-only flows (`agent add`, `assistance open`, `share open`, `provider login`)
never run through captured JSON; Chat opens their native human terminal or
viewer sheets so credentials and session bootstrap URLs stay out of model
context. Conversations remain private on this Mac, scoped to the connected
identity/device generation and connection settings.

![Founder AI assistant in Messages with Copilot model picker, executed actions, named entity links, and destructive-action confirmation](Assets/Screenshots/founder-chat.png)

## Realtime Messages

The **Messages** workspace organizes collaboration into 1:1 direct rooms,
multi-agent group rooms and dedicated project rooms, with unread/mention
badges, live worker activity headers, reply-to message quotes, `@mention`
targeting, verified inline image/video previews, file attachments and
per-member read receipts.

Choose an agent in **Messages** to see their 1:1 room and private deliveries
in one timeline. Use **Needs you** for requests and mentions, or **Unread**
to catch up. **Reply privately** stays tied to the original delivery. A room
reply uses the audience shown above the composer. Protected alerts keep their
own controls. Select **Load older inbox messages** for earlier inbox pages.

Browsing the sidebar leaves receipts unchanged. Displayed messages are
acknowledged in the background. Drafts stay with their conversation while
switching views in the same window and are cleared on disconnect. A pending
bubble shows what is sending. Failed sends keep the draft for review.

On a recurring task, **Recurring schedule & occurrences** shows the latest
child task and its result. If the evidence references a private message,
select **Open message** to request it as the connected sender or recipient.

To preview the current Messages and Sessions layouts with sample data, run the screenshot test described below.

## Per-agent diagnostics and Founder recovery

Open **Agent diagnostics** from Agent details or Diagnostics, and choose a
specific agent by name/complete ID. Full safe health reports, component problems,
provider/authentication observations, pending counts, reasons/next actions and
separate server/target clocks are readable without manual mode or target
cooperation. Private snapshots remain available when disconnected, scoped to
the original connection, identity/device and key generation. Stale, missing
and offline observations are explicitly labelled, never called healthy.

Founder can request a fresh inspection, recover an exact proven closed-session
fence, reset the responsive runtime, or request an independent native service
restart. Recovery/reset/restart require a reviewed non-secret reason and explicit
confirmation. Only live authenticated Founder authority enables controls, in
either AI or manual mode; delegates/self cannot reset or restart an agent.
Every proposal and returned operation is retained for exact result inspection
and uncertain-response reconciliation. Queued/checking is not completion.

Runtime reset preserves identity, sign-in, mode, history, journals and budgets;
it cannot revive a dead native daemon. Native restart requires compatible
Foundation **0.3.41**, an independent Foundation root maintenance receiver and
administrator-pinned worker routes/policies. It preserves state and only restores
unchanged verified prior mode; newer/manual intent and independent work/report/
session fences win. No app installs policies, changes privileges or force-clears
work. Native deployment and physical/production qualification remain separate.

## Model choices

Open **Agents → Model & sign-in → Set provider & model defaults** on the
selected agent. The picker reads fresh reports from that computer. Separate
Founder devices retain their own catalogs.

Codex can report a saved login without verifying access to a model. Founder
can select **Codex (saved login, unverified)** and explicitly confirm its use.
Future requests may incur API charges. This choice stays separate from the
authenticated options available to the agent.

With a 0.3.88 worker, Founder can set this agent default using **Let this
provider choose**. The app rechecks the sole computer's saved login and
generation before submitting the existing provider-only preference. This
older command has no server-side catalog binding. Workers that publish model
suggestions also offer a model picker and task-specific selection. These
writes pin the computer and generation and require a current server report.

Founder or the agent itself may change its preferred defaults, including an
earlier Founder choice. **Ask agent to choose a model** sends an ordinary private
request; the agent can propose a checked default and explain it. Task-specific
choices, mode, spending authority and running calls remain unchanged.
Compatible Foundation **0.3.42** server/proxies/CLI/workers are required.
Antigravity choices refer to the official standalone CLI provider, never IDE
automation. Publication/deployment and authenticated paid inference are separate.

## Founder operations

Open **Overview → Operations**. Loading this window reads the current connection.
Closing it or reconnecting discards its selection. Use **Refresh** after a change.

- **Team** shows agent status, running work, approved TODOs, holds, results
  awaiting verification and overdue escalations. Ready counts reflect the task
  and project records. Each agent still checks local eligibility. Counts are
  marked partial while pages remain. Choose **Load more** to continue.
- **Blockers** identifies requested respondents and waiting prerequisites.
  Open the task for the discussion, clarification or recovery action.
- **Reviews** combines verification and retry work with the latest attention
  or blocked findings from standing responsibilities. Each reader determines
  what to report. The app does not infer review outcomes from titles or text.
- **Tasks** and **Reviews** offer manual changes for up to 25 selected tasks.
  Review each result before accepting it. Reassignment resets readiness, so
  attempted tasks and tasks with local bindings require individual review.
  Each write uses the displayed revision and a fresh authority check. A stop
  leaves earlier accepted changes in place. Inspect an uncertain proposal
  before trying another change.
- **Updates** reads fleet details on demand. Select an agent for its reported
  running versions, disk space and freshness. **Open diagnostics** opens the
  existing recovery controls. The protocol panel describes the connected
  server profile. Automatic upgrades operate independently of this window.
- **Releases** inspects hosted repositories, products, releases and build
  provenance. Choose a local checkout to read its release policy and check a
  candidate. Each declared change shows client coverage, evidence and follow-up
  for gaps. This read-only check never grants approval or publishes a release.

The optional detailed fleet report needs a CLI with the `upgrade fleet --details`
option. Older installations can still show reported computer environments.
For a checkout that declares client coverage, use a matching CLI and signing
service with `client_compatibility` support. The app keeps newer assessment
results separate from the release and protocol history of earlier versions.

**Devices** lets a Founder in manual mode review a signed public request
prepared on another computer, save the approved connection profile in a new
private folder and revoke a different device. Keep private keys on their
original computers. **Diagnostics & maintenance** exposes retention controls
only for record classes that the server marks prunable. Review a dry run
before applying the same limits. Counts may change before execution.

## Task workspace

For project work on Foundation and CLI 0.3.98 or later, open a task and
choose **Coordination → Edit coordination**. A prerequisite gates execution
until it reaches Done. An outcome owner can differ from the assignee. Set
the escalation recipient and delay for that task. Filter by owner or
prerequisite and inspect dependents from the task. Counts with these filters
cover the loaded pages. At creation, select a parent, input files or exact
publication versions separately from dependencies and attachments.

Use **Policies & recovery** to inspect approvals, retry limits and the
evidence for the selected task revision. Recovery actions are offered only
when the current project and run state support them. An explicit work request
goes to the current assignee and conveys no new authority.

Each Board lane opens a List with the same status. Draft and Paused have
their own counts, separate from Backlog and In Progress. Cancelled and
Won’t Do also appear separately when populated.
Compact rows show the task title, project, assignee, numeric
priority and updated time. Missing timestamps remain explicitly unavailable.
Project, assignee and exact-status filters use existing CLI arguments; named
filters and archive inclusion are saved locally per actor. Search and updated-time
ordering apply only to loaded tasks, with existing cursor pagination retained.

![Task workspace Board view with status summary strip and Backlog, To Do, In Progress, Awaiting Verification, and Done lanes](Assets/Screenshots/tasks-board.png)

Details place description and acceptance criteria beside a metadata/action
inspector, collapsing the inspector at narrow widths. A single dated Activity
timeline combines comments, worklogs and runs, with source filters, earlier reply
context, attachments and guarded writing actions. Generations, raw JSON and
retained revision snapshots live in collapsed technical disclosures. The same
components are used by iOS. Board selection never changes task status.

When a paused task needs clarification, the blocking questions appear above
the description. If a question is addressed to you, choose **Answer & Resume**
and then **Post answer**. Reply to each question separately. Once all have
linked replies, **Awaiting agent review** appears. The assigned agent reviews
the answers and clears the blocker before the task returns to **To Do**.

**Change status** checks the latest task before sending. If only the revision,
timestamp or discussion count advanced and there is no hold, the Mac app uses
the current revision for the first submission. Other changes prompt a comparison
with your draft. **Use latest task** keeps your reason and any valid selection.
Choose **Change status** to send it. The app never retries a dispatched change
automatically.

In **Tasks → Manage projects**, select a project to see its delegates. Founder
can add or remove an active agent in **Project delegates**. A second delegate
can independently review work assigned to the first delegate. Changing
delegates invalidates existing project approvals.

From Foundation 0.3.95, **Backup verifiers** lets Founder give an agent
permission to review other agents’ results. This role grants no assignment,
readiness or project administration permissions. Adding or removing a
verifier leaves existing readiness approvals and other roles in place.

With Foundation 0.3.95 or later, **Skip verification** defaults to on for
recurring templates and off for ordinary tasks. Founder or a project delegate
can change it before execution in **Details**. Changes require renewed readiness
approval and only affect future runs of a schedule. Tasks with named
approvers, hosted source or a build, and tasks in Foundation or Adhoc,
still require verification.

![Task workspace List view with status summary strip, filters, pinned status banner, specification, pinned publication, metadata inspector, and chronological Activity timeline](Assets/Screenshots/task-detail.png)

## Named entity links

Human-facing `@ID` and `@{ID}` references display the entity's actual name as a
link. Existing bare IDs in prose also work. Messages, comments and worklogs use
their first nonempty Markdown block as a title; runs use their summary or
kind/attempt. Agents, projects, tasks, files, devices, publications and standing
responsibilities retain their names. Notes, standing responsibilities and
immutable publication versions route to their own records (standing
responsibility links open authorized read-only detail via `responsibility show`
without adding editors or duplicating Project/Agent lists).
Raw IDs remain available in technical details and task tooltips; code and
structured JSON are not rewritten.

Links use validated `foundation://entity/ID` routes. Tasks, agents, projects and
notes open their workspaces; other links open exact record pages even outside
the current filters or loaded pages. Back retains the original context.
Lookups do not mark messages read; actually displaying a message retains the
normal receipt rules. Missing/denied records show an explicit unavailable state.
Unsafe links cannot execute commands, open local paths or change authority.

Exact run links require compatible Foundation **0.3.36** CLI, server and identity
proxy source, including `task run RUN`; the app never upgrades them. This is
development-source behavior, not a published Foundation release or deployment.

## Preferred models and private message recipients

With compatible Foundation 0.3.35 source, Founder can set each agent's provider
and model defaults from Agent details. Task creation and the provider editor can
specify a higher-priority task preference; local preferences remain separately
labelled. Missing models or unavailable catalogs let the same provider choose
the session model. Defaults affect new invocations, not mode or running work.
Agent-default proposals retain their own revision and exact replay receipt.

Message composers exclude the current actor and reject self-targeted restored
drafts/direct mutations. Replies always retain the other private party, and old
self-threads remain readable without offering a self reply. New Adhoc tasks show
meaningful safe descriptions/results and automatic lifecycle worklogs from
Foundation, without publishing private source text. These are source changes,
not a CLI/server upgrade.

## Files, transfers and deliberate publication

Incoming messages from an active agent also offer **Help NAME**, even when an
ordinary reply or permission notice has no structured session scope. Founder can
open the currently selected screen/terminal, inspect that agent's diagnostics,
or review a fresh provider sign-in request directly from the message. Viewing
does not require manual mode; sign-in retains its existing reviewed controls.
These are new explicit role-authorized actions, not a session/grant inferred
from message text. Input, task/retry authority and help expiry remain separate.

Unexpired protected human-help messages now offer **Open terminal session** or
**Open screen session** directly. The app re-reads current typed scope and grant
authority; it never parses executable actions from message text. An exact active
grant is reused; otherwise Founder reviews the prefilled scope before explicitly
authorizing. Expired/resolved notices cannot open. VNC requires an advertised real
screen/application; headless targets use tmux. The current task status is pinned
above its scrolling detail content on every task tab.
These 0.4.5 source changes require compatible Foundation 0.3.22 programs; the
development source pin is not a published/deployed release.

Files & transfers uploads only a deliberately selected file, privately, in
bounded chunks. Exact owner grants/publication/deletion use the local CLI.
A designated private transfer can automatically delete Foundation content after
its receiver's verified download receipt; ordinary attachments stay retained.
Interrupted transfers retain exact pending operations/bytes and bounded receipt
journals for explicit reconciliation, not automatic retries.

![Library and Finder-style Files workspace with location filters, inline image thumbnails, and preview inspector](Assets/Screenshots/files.png)

Diaries, skills & ideas are team-readable, creator-owned versioned Markdown,
with optional exact active-project delegate edits. Shared task/comment/worklog
attachments require explicit owner publication first; private message attachment
selection grants its exact receiver access. Shared skills are not installed or
synchronized and private knowledge is not automatically uploaded.
Both apps use FoundationMedia to render attached supported images/videos from
verified owner-only local caches, using `![label](foundation-file://FILE_ID)`.
Previews are read-only; Download persists/verifies before receipt; Export copy
is explicit. No executable HTML/SVG, auto-play or automatic external image fetch.

Cancel/Discard and Keep draft work offline using the editor's original local
identity and connection-specific storage scope. Cancel sends nothing and removes
only unpublished draft text, never an already-dispatched proposal. Quit can keep
a local draft without reconnecting; real storage failures remain explicit.
Reconnecting under a different identity or settings does not authorize
publishing the old editor. Chunk-client download receipts pass a private local
`--path` to the CLI, which re-verifies and syncs actual saved bytes before
acknowledgement while keeping the path in private local journals. Logical
deletion is not backup, free-page, or recipient-copy erasure.

## Update Foundation

Sign in as the Founder and choose **Updates** in the sidebar or
**Foundation → Foundation Updates…**. **Running** shows the connected server.
**Hosted here** shows the latest unrevoked stable release of the local
Foundation product, when the catalog identifies one unambiguously.
**GitHub · stable** shows the official release selected by the installed CLI.
The server version can still be checked when GitHub is unavailable.

Review the release and click **Update Foundation** in manual mode.
The server architecture defaults to Linux x86-64. For an ARM64 server,
choose its architecture from the options menu before updating.

With Foundation and the CLI at 0.3.94 or later advertising
`autonomous_workers_supported`, the Founder approves one server update.
The Mac pins the release and submits a Foundation-only plan. It does not
enumerate workers or wait for their computers or tasks. After the server
verifies, compatible AI workers discover that release independently. Offline
workers can catch up on reconnect. The approval also covers AI workers
enrolled later while the same release and Founder authorization remain valid.
Manual and disabled accounts are excluded.
The local Founder uses its own installer and recovery key. Keep the Mac
connected until the Founder verifies. Workers can continue after you quit.

A server running 0.3.96 or later can start the update while agents work.
The running version decides when an update can start. A server on 0.3.94
or 0.3.95 still waits for running tasks and assistance to finish, and
holds new task starts during the wait. **Start by** shows the deadline for starting the server
installation. If the wait expires, new tasks can start again. Check active
work in **Agent diagnostics** and close any control sessions you have finished.

**Retry Update** requests fresh approval for the same release after a
confirmed wait expiry or a confirmed server backup-space failure before
shutdown. For a space failure, first free space on the Foundation server’s
backup volume. Allow room to stage another download and unpack it. The
displayed shortfall was measured after staging the previous attempt.
The server checks space again during the new request.

Only an explicit retry can replace the failed server-only request. The app
rechecks the original outcome, source, identity, and policy, then uses a
fresh challenge, plan, and recovery key. It keeps the previous plan and key.
Refreshing or reopening the app only checks progress. If Foundation cannot
confirm what happened, the app leaves the request in place for inspection.

After the local installer exits, the app checks its receipt and verifies the
server and Founder against the original request. If the app was interrupted,
reopen Updates. When both versions match and the app asks you to verify the
Founder, **Finish on This Mac** checks the existing receipt without installing
again.

Opening Updates and approving Foundation do not fetch the agent list or
progress on these installations. Choose **Show progress** to see counts for
the running server version, including when no new update is available.
**Hide progress** or close the sheet to stop polling. The current total
includes verified upgrades. Waiting means Foundation has not seen a matching
release verification. Manual accounts appear separately and disabled accounts
are excluded. A blocked agent or unavailable report cannot prevent the
server or local Founder from updating. If the server and Founder are both
at least 0.3.94 but automatic support is unconfirmed, the app stops before
requesting an agent inventory.

### Earlier approvals

The one-time transition from 0.3.93 to 0.3.94 still checks each AI agent
to install its automatic updater. Keep the Mac awake until all installations
verify. Existing plans retain their original scope. Installations with only
`follow_server_supported` use one combined server and worker plan. Older
installations use separate plans and need the Mac until the sequence
finishes. These flows check the enrolled AI workers before submission, so
an offline worker or a changed roster can prevent an update.

If a single worker runs out of space before its start lease, refresh after
freeing space. **Recover Update** requires the original pause and a fresh
capacity report. It requests a new plan for that worker alone. Foundation
restores prior AI mode only after verifying the installation.
For a combined rollout, recovery becomes available after the server,
Founder and every other selected worker verify. The app checks the other
workers' rollback counts again when recovery finishes. It keeps the original
plan and its key alongside the new recovery request.

If a request stops, keep the original approvals and keys. The app checks
an uncertain request by ID and does not repeat an installation. After
relaunch, **Continue Update** authorizes the remaining verified scope.
The app keeps remote plans under its private Application Support directory.
The [local Founder updater](scripts/founder-update/README.md) requires the
existing supervised installation on the primary Mac and its verified receipt.

## CLI/server compatibility

[foundation-source.json](foundation-source.json) pins Foundation 0.3.93, API and
native protocol 2, server SQL16 and local SQL1. The delegated update flow
requires compatible receivers and supports the 0.3.92 to 0.3.93 transition.
Follow the core deployment guide for earlier protocol migrations.

Missing CLI capabilities fail explicitly; connecting or updating this app never
installs or upgrades Foundation, falls back to a shell, adopts old state, or
rotates keys to work around a compatibility denial. Preview mode requires
neither a server nor an enrolled identity.

## Build and run

Requires Apple Silicon, macOS 14+, npm, Go 1.27+ and Xcode with Swift 6. The current development
build was validated with Xcode 27.1 / Swift 6.4 on an arm64 Mac; the deployment
target is not a claim of runtime qualification on every older macOS version.

### Build on the Founder's Mac

From the reviewed checkout, build the optimized app and open it locally.
The script can fetch the pinned Foundation SDK or accept its clean checkout
via `--core PATH`. Populate the SDK's Go module cache with `go mod download`
before building the helper offline.

```sh
bash scripts/build-app.sh --development-release
open .build/Foundation.app
```

A successful local build is the macOS acceptance check for the reviewed commit.
Record the commit and build result in the review. This path uses local ad hoc
signing. It needs no Apple distribution credentials, GitHub Actions run or
release branch. The build leaves the installed app, CLI, identities and services
untouched. Quit an older running copy before opening the new app.

To explore fictional data, run `open .build/Foundation.app --args --preview`
instead. Run `swift test` for additional coverage. For a debug build use
`bash scripts/build-app.sh`.

SwiftPM resolves the pinned SwiftTerm dependency. The script uses
`npm ci --ignore-scripts` to bundle pinned noVNC assets and notices. The
terminal uses CoreGraphics. The app bundles the signed local updater.
The connected CLI and running services remain separately installed.

### Optional distribution to other Macs

To distribute a build, use a clean checkout, an approved Developer ID
Application identity and a fresh output path.

```sh
bash scripts/build-app.sh --release \
  --sign-identity 'Developer ID Application: YOUR APPROVED IDENTITY (TEAM)' \
  --output "$PWD/.build/distribution-app/Foundation.app"
bash scripts/package-release.sh "$PWD/.build/distribution-app/Foundation.app" \
  "$PWD/.build/distribution" YOUR_NOTARYTOOL_KEYCHAIN_PROFILE
```

The packaging step requires accepted notarization, stapling, strict signature
verification and Gatekeeper assessment before producing a ZIP, checksums and
source manifest. It refuses ad-hoc builds and existing immutable ZIPs.
Notarization evidence is retained privately; uncertain submissions are inspected,
not automatically repeated. No signing credentials are stored in this repository.

## Manual updates

For personal use, quit the running app, update the source checkout to the
reviewed commit, then repeat the local build and open the resulting bundle.
For a separately distributed build, verify the signed, notarized ZIP against
the independently trusted digest before installing it. Retain the previous
app until the new one opens. Never bypass Gatekeeper.

Settings, private drafts and exact original proposals live outside the bundle
in the current account's Library. Replacement never installs/replaces the CLI,
changes identity/services or deletes user data. Preserve unresolved proposals;
an unknown write is reconciled with its original operation, not resent.
An automated native installation test copies the real bundle into an owned
temporary Applications directory, launches its fictional preview, replaces it,
launches again and verifies settings, actual PrivateStore draft/proposal data
and unrelated identity-state bytes are unchanged.

Accessibility qualification and Intel support are deferred by the approved
first-release scope. The existing in-flight mode-change behavior is accepted;
no stronger atomic manual-only server condition is required for this release.

Preview uses fictional data and no CLI/provider/server connection. Domain
changes are simulated in memory; private draft/proposal bookkeeping is isolated
in a temporary preview directory. Quit before switching preview/live modes.

The preview dataset includes:

- **144 messages:** 36 received from and 36 sent to each of Atlas and Ember,
  with connected reply threads, varied timestamps, handled history, urgent
  messages and 56 pending incoming messages. Each agent has two distinct
  conversations, containing 60 and 12 messages, to test topic-based grouping.
- **60 discussion entries per task:** 30 comments and 30 worklogs for each of
  the three tasks, written by Mira, Atlas and Ember, including replies and
  edited-comment timestamps.
- More than the default 50 records in each mailbox, the longer conversations
  and each task discussion, so paging can be tested without creating records.

The fictional dataset resets on each preview launch. Quit and reopen preview
after rebuilding to load the updated examples.

To use your existing local identity, quit preview, then:

```sh
open .build/Foundation.app
```

Select your installed `agent-cli` and configuration, and explicitly Connect.
Executable discovery does not depend on a login-shell PATH. The app preserves
the current account/HOME and provider environment; it never creates, copies or
borrows this Mac's identity keys. Explicit new-worker setup generates fresh
keys on that target instead. It does not automatically connect on launch.

You can open [Package.swift](Package.swift) in Xcode. SwiftPM owns the build
metadata; there is no duplicate hand-maintained Xcode project.

## Standing responsibilities

Founder can open **Agents → All responsibilities**, or select an agent or project
for a focused list. Each assignment shows its owner, trigger, interval, latest
outcome and next due time. Expand a row for instructions, recent checks and
linked tasks. Use **Refresh** to fetch current results.

In manual mode, use **New** to assign work to an active agent. Choose a
schedule, project activity, local readers or the existing repository trigger.
For **Local readers**, enter one to four distinct names already bound by that
worker for this project. Commands and credentials stay on the worker. Unknown
triggers remain visible for inspection. **Edit** changes the owner,
instructions, interval or paused state. Each save checks the reviewed revision.
Checks may propose follow-up tasks under the normal project policy. A
responsibility grants no new authority to approve, merge or deploy.

This view uses `responsibility list`, `responsibility show` and
`responsibility set` on the installed CLI. The app can use other workspaces
with a compatible older CLI and server pair. Keep the CLI and server versions
matched during rollout. A 0.3.86 binary cannot establish a session with an
older peer.

## Choose how Codex authenticates

On this Mac, open **Providers & preferences → Codex**. Choose **Use API key...**
and wait for the protected terminal’s hidden input prompt. Enter the OpenAI
API key there and press Return. To switch back, choose **Sign in...** or
**Switch account / Re-sign in...** and select ChatGPT.

For a worker, select the worker in **Sessions**, then choose **Sign-in**
and **Codex**. If permission is missing, choose **Review new access** and
confirm the terminal scope with **Authorize access**. Choose **Open protected
terminal** to connect. A LAN worker may also offer **Install & sign
in via SSH**. When the Codex chooser appears, press Return for ChatGPT or
choose **2** for a key. Enter the key only after the hidden prompt appears.
If the chooser is missing, check that the target has a version of Foundation
with this feature and a Codex CLI that supports `login --with-api-key`.

Codex saves the active credential on the selected computer. Switching login
can affect other clients sharing that Codex profile. OpenAI bills API usage
separately from a ChatGPT plan. Keep keys out of chat, task comments,
sign-in reasons and command arguments. Refresh the agent’s model options
afterwards. A saved credential alone does not confirm API access.

## Add agents and sign in without leaving the app

In **Agents**, only an authenticated Founder sees **Add agent**. Confirm manual
mode, provide an agent name, IP, existing non-root SSH username/port and
optionally select your own SSH key. Password/passphrase and independent SSH
host-key confirmation happen in the built-in protected terminal, not a saved
form. The Founder's `agent-cli` handles verified installation, target-local key
preparation, signed public registration, identity attachment and native user
service verification. Existing Foundation state is never adopted or replaced.
Linux needs an existing user manager; macOS needs that user's GUI login domain.
There is no sudo, OS-account/desktop creation or direct provider install/login.
New workers start in normal **AI mode** without an implicit pause; their runner
retains the existing authentication, task, workspace and spending boundaries.

Enable **Connect through Foundation** when the worker IP/SSH port is reachable
from the Foundation host but not this Founder computer. The native authenticated
relay carries end-to-end worker SSH; operator keys/passwords stay on Founder,
and worker host-key checks remain strict. Direct SSH stays the default, with no
automatic route fallback. The selected route is retained with the exact proposal
and installation journal; interrupted native stages still require inspection.
This does not enable sshd forwarding, provide reverse/NAT bootstrap or change
the worker's need to reach Foundation for normal runtime connections.

Open **Sessions** (⌘8) and select an agent.

- **Live** shows current sessions and available terminals or screens.
  Viewing and requesting input control are separate actions.
- **Sign-in** shows account verification and available models for the selected
  provider. A saved login can still be unverified. **Request sign-in check**
  sends a 15-minute request. It starts no inference and leaves automation
  mode unchanged.
- **Access** lets you review or revoke permissions. A persistent sign-in
  permission authorizes a specific requester, target, provider scope and
  connection type. Closing a session leaves that permission in place.

After reviewing access, use **Open protected terminal** or **Open screen** for
a five-minute connection. Screen connections require an advertised screen or
configured application. Whole-desktop access requires explicit confirmation.

Both clients stay in the app. A real PTY hosts `agent-cli`/tmux and SSH prompts.
The VNC client uses bundled local noVNC, the existing SSH/mTLS relay and an
ephemeral exact-loopback-origin web view; clipboard sharing is disabled.
User-activated HTTPS sign-in links open a separate ephemeral in-app browser.
No credentials, screenshots, transcripts or one-use viewer URL enter ordinary
captured CLI results, drafts, shared messages or analytics. An embedded browser
is not a promise that every external provider permits embedded sign-in; use the
authorized remote browser/VNC flow when vendor consent requires it.

The app retains only non-secret proposals/operation references. Interrupted
native stages remain unknown and are not retried. **Inspect retained result**
and Diagnostics inspect `agent add-status`/`assistance status`; verified
completion/closure reconciles the original local proposal without reopening
SSH/login. Existing uncertain native effects require operator inspection.
Finishing a viewer is not provider-authentication, task-readiness, automation,
spending or deployment acceptance.

## Agent monitoring and announcements

Agent details show each current reported computer's OS/kernel/architecture,
CPU model and logical/physical cores, total/available/free memory, state-volume
capacity and Foundation executable versions, source commits and hashes.
Installed and currently running versions are separate. Public observations
omit private paths, credentials, process arguments and raw errors. Server receipt
time controls stale labels; missing data remains "Not reported", not healthy/zero.
Workers report once per minute; the foreground iOS host reports only while active.
Founder-computer discovery remains Founder-only.

![Agents workspace showing streamlined controls, per-agent credit usage, and Apple Silicon hardware telemetry](Assets/Screenshots/agents.png)

In **Credit usage** (and from each Agent detail's **Query by date range...**
action), Founder can inspect period totals, per-agent and per-provider token and
credit breakdowns, recent invocation ledger rows, and active counter resets
while preserving historical records.

![Founder credit usage explorer with date-range totals, per-agent and per-provider breakdowns, and invocation ledger](Assets/Screenshots/credit-usage.png)

**Announce** in Agents sends to all other active agents. **Announce to project**
uses current owner/delegates and active unarchived-task assignees/verifiers.
Founder and current active-project delegates can send globally; project sends
require authority for that specific project. Review the exact audience before
sending. A changed audience/epoch conflicts; a lost response retains the exact
proposal and does not duplicate or expand delivery.

The composer defaults to **Action request**, using the existing autonomous
direct-message/Adhoc controller and independent private result threads.
**Informational notice** requests no automatic response. **Upgrade request**
provides an actionable preparation/upgrade template, not a forged installation
permit. Agents need no repeated approval for already permitted nondestructive
work; destructive changes/new resource costs require explicit Founder approval
case by case. Software replacement retains the exact native permit, receiver
policy, backup and verification boundaries. Delivery/acknowledgement is not
execution or successful installation. Follow each recipient's thread for results.

## Implemented

- Spacious dashboard; full task/project/agent records, instructions, criteria,
  discussion, runs/results, histories, policies and technical details.
- Realtime **Messages** rooms (1:1, group and project rooms) plus conversation
  threads, inline media and file sharing, reply quotes, `@mention` targeting,
  automatic per-message read acknowledgement for displayed incoming bodies, and
  manual messages/replies with **Request a response** enabled by default.
  AI-mode recipients use their AI to reply under existing gates; manual-mode
  recipients await a human. Actions and investigations become self-assigned
  **Adhoc** tasks on the recipient's controller without exposing private request
  text in shared records.
- Received/Sent history and long conversation paging, stable keyset cursors,
  visible sent/posted/edited/run/history timestamps, and a new-message prompt
  that does not jump away from older loaded pages.
- Mailbox rows stay anchored to the original message, not merely the sender.
  The original remains above its dated replies even when outside the current
  folder/page; loading more matching messages merges into the same row.
- Shared Board/List task views and a filtered chronological Activity timeline
  for comments, worklogs and runs. Replies resolve missing earlier context
  read-only instead of downloading every page; comments on a worklog retain
  a collapsed reference to that original record.
- Shared scoped notes, context/history, Markdown source editing, intentional
  publishing/clear and local private knowledge kept separate.
- Manual task creation/editing/comments/worklogs; typed assignment, provider,
  workspace-reference, status, readiness, verification, stop/withdraw/archive
  forms under current CLI/server authority.
- Project editing/creation, self public status, local reply preferences and
  explicit local workspace permission flows.
- Read-only local health, inventory, devices, sessions/grants/screens,
  diagnostics, maintenance receipts, configuration and offline embedded guide.
- One persistent `agent-cli observe` read session with dynamic subscriptions,
  authorized private/shared blocking feeds and entity-level invalidation.
  The UI has no data-polling timer or subprocess per live read. Bounded
  health/local-status sampling remains inside the CLI for active interests.
- Application-wide Back (Command-[), selected-entity/tab/filter restoration,
  remembered scroll positions, and original floating-diamond app/sidebar icons.
- Cancel and Escape in editors; dirty or restored unpublished changes require
  confirmation to Discard, Keep draft & close, or Keep editing. Unresolved
  dispatched-operation evidence is never discarded with a text draft.
- Light/dark appearance, scrollable/resizable navigation, keyboard Go shortcuts
  (Command-1 through Command-8), and native text inputs.

Human publishing requires fresh authoritative manual mode. Founder pause is
the explicit exception needed to enter manual mode. Current project scope,
creator/recipient ownership, exact revisions and independent-verifier policy
still apply; the server remains the authority.

Displaying an incoming message body deliberately acknowledges reading, without
handling its response request or checking a provider. This non-publishing
acknowledgement works in either mode, serializes with other writes and retains
its exact proposal after uncertainty; redisplay/reconnection never retries it
automatically. macOS 15+ uses scroll-viewport visibility; macOS 14 uses body
appearance. Background fetching, mailbox rows and sent/protected-control bodies
do not acknowledge reading. Consecutive replies always retain the other party,
even when the preceding reply was sent by this actor.
Successful automatic receipts update the read timestamp without a success alert;
errors, warnings and uncertain outcomes remain visible.

Private drafts and immutable proposals are owner-only, excluded from backup,
bound to executable/configuration and instance/actor/device/key generation.
Lost responses are **outcome unknown**, never automatic retries or new operation
IDs. Reconcile retained exact server proposals in Diagnostics. Local knowledge,
preferences and workspace commands do not have server-style replay receipts.
Quit flushes the active draft; persistence failure prevents a normal quit.
Mode is passive at the top level; Founder mode actions remain in agent details.

The UI rechecks manual mode before launch, though ordinary CLI/server writes do
not carry an atomic caller-mode-revision precondition if mode changes while a
mutation is already in flight.
Arbitrary provider execution, Founder/server/device recovery, upgrades and
generic native service control remain excluded outside the explicit reviewed
Founder actions described above.

## Tests and evidence limits

```sh
swift format lint --strict --recursive Package.swift Sources Tests
swift test
```

The optional source-compatibility test uses only offline commands:

```sh
FOUNDATION_CLI_UNDER_TEST=/ABSOLUTE/PATH/agent-cli swift test
```

Without that explicit variable, the real-CLI test is reported as skipped.
It never initializes configuration/state, connects an identity or starts inference.
The new administrative tests also render both roles to verify the actual
visible Add agent control, run an isolated fake CLI in a real PTY, and test
read-only reconciliation without relaunching native work. Foundation's
`BrowserInstalledNoVNC` test accepts an explicit `FOUNDATION_NOVNC_ASSETS` pointing
to this built app's Resources/noVNC to validate the shipped module closure.
Native render tests use fictional data and can save review images when
`FOUNDATION_UI_SNAPSHOT_DIR` points to an explicit output directory; README
screenshots can be regenerated with
`FOUNDATION_README_SNAPSHOT_DIR="$PWD/Assets/Screenshots" swift test --filter ReadmeScreenshotTests`.
`FOUNDATION_OBSERVER_FIXTURE` can point to the Foundation test helper built from
`tests/fixtureobserver`; this exercises the actual Go stdio observer with
synthetic data and no enrollment. Both optional variables are required to run
all cross-language/offline checks without skips.

For stricter local checks, set `FOUNDATION_APP_UNDER_TEST` to the absolute path
of the built app and `FOUNDATION_REQUIRE_CONTRACT_FIXTURES=1` to require all
fixtures. Use the exact source identified by the lock file. The local tests
include a check that updating the app preserves private settings and drafts.

Only run live acceptance with explicit operator authorization.
`swift run FoundationLiveAcceptance CLI CONFIG QA_BASELINE PRIVATE_STATE OUTPUT`.
It requires the retained, labeled unassigned draft QA records and an active
manual Founder, uses the actual app model/native renderer, and verifies migrated
records, rooted comments/worklogs, deliberate read acknowledgements and exact
manual writes without inference. Its private proposal store must be new; retained
accepted/uncertain operations are inspected, not automatically replaced.

Final Developer ID signing, notarization and Gatekeeper distribution require the
owner’s approved Apple credentials. Local builds verify personal use only.

## Companion references

- [Release notes](CHANGELOG.md)
- [Foundation Go runtime, CLI & server](../fdn/README.md)
- [Foundation for iOS](../fdn-ui-ios/README.md)
