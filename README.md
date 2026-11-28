# Foundation for macOS

A native SwiftUI desktop app around the **installed local `agent-cli`**.
The 0.4.12 development source includes a Founder-only direct AI Chat workspace, optional Foundation-routed Founder SSH onboarding, protected sign-in clients,
computer environment monitoring, scoped announcements, deliberate publications
and secure file transfers with inline attached images/videos.
It does not replace Foundation's CLI, identity proxy, service, authority or database.

The portable `FoundationCore` library is now shared with the sibling iOS app:
DTOs, commands, editor drafts, thread projections, paging, manual policy and exact
proposal storage have one implementation. macOS process adapters remain
platform-gated; the native macOS app still uses its installed local CLI.

## Founder AI chat

Founder can open **Chat** from the Workspace sidebar to interact directly with
an authenticated local AI model (`Copilot`, `Codex`, standalone `Antigravity CLI`
or managed `Local` Ollama) reported on this Mac. In **Providers & preferences**
(or from the **Sign in / Manage providers** key button in **Chat**), Founder can
install/update standalone provider CLIs and complete protected human sign-in
(`GEMINI_API_KEY` or Google OAuth for Antigravity CLI, and device-code login for
Copilot/Codex) directly in the app's native PTY without copying credentials into
JSON or transcripts, then automatically publish authenticated `model-options` for
this Mac. The model operates in a bounded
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

## Authenticated model choices

Provider/model editors offer only fresh authenticated choices reported by the
selected agent computer. Unverified credentials, signed-out providers, missing
catalogs and stale reports never become model options. Separate Founder devices
retain their own catalogs; a choice pins the actual computer/key generation.
The model field is a picker, not an arbitrary model-ID textbox.

Founder or the agent itself may change its preferred defaults, including an
earlier Founder choice. **Ask agent to choose a model** sends an ordinary private
request; the agent can propose a checked default and explain it. Task-specific
choices, mode, spending authority and running calls remain unchanged.
Compatible Foundation **0.3.42** server/proxies/CLI/workers are required.
Antigravity choices refer to the official standalone CLI provider, never IDE
automation. Publication/deployment and authenticated paid inference are separate.

## Task workspace

Tasks offers List and Board views with separate Backlog, To Do, In Progress,
Awaiting Verification and Done lanes; cancelled/won't-do work stays in Closed.
Compact rows show the task title, project, assignee, numeric
priority and updated time. Missing timestamps remain explicitly unavailable.
Project, assignee and exact-status filters use existing CLI arguments; named
filters and archive inclusion are saved locally per actor. Search and updated-time
ordering apply only to loaded tasks, with existing cursor pagination retained.

Details place description and acceptance criteria beside a metadata/action
inspector, collapsing the inspector at narrow widths. A single dated Activity
timeline combines comments, worklogs and runs, with source filters, earlier reply
context, attachments and guarded writing actions. Generations, raw JSON and
retained revision snapshots live in collapsed technical disclosures. The same
components are used by iOS. Board selection never changes status, and completed
work still requires the existing authorized verification before it becomes done.
No backend command, schema migration or service upgrade is introduced.

## Named entity links

Human-facing `@ID` and `@{ID}` references display the entity's actual name as a
link. Existing bare IDs in prose also work. Messages, comments and worklogs use
their first nonempty Markdown block as a title; runs use their summary or
kind/attempt. Agents, projects, tasks, files, devices and publications retain
their names. Notes and immutable publication versions route to their own records.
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

Diaries, skills & ideas are team-readable, creator-owned versioned Markdown,
with optional exact active-project delegate edits. Shared task/comment/worklog
attachments require explicit owner publication first; private message attachment
selection grants its exact receiver access. Shared skills are not installed or
synchronized and private knowledge is not automatically uploaded.
Both apps use FoundationMedia to render attached supported images/videos from
verified owner-only local caches, using `![label](foundation-file://FILE_ID)`.
Previews are read-only; Download persists/verifies before receipt; Export copy
is explicit. No executable HTML/SVG, auto-play or automatic external image fetch.

The 0.4.2 composer omits empty optional message attachment lists, so ordinary
messages/replies work with the installed 0.3.19 CLI. Messages/replies with actual
file attachments require the 0.3.20 decoder fix and a compatible Foundation
server/client/proxy rollout. Rejected drafts are retained, not automatically
resent. Updating this app never upgrades Foundation or changes mode/identity.

From 0.4.3, Cancel/Discard and Keep draft work offline using the editor's original
local identity and connection-specific storage scope. Cancel sends nothing and
removes only unpublished draft text, never an already-dispatched proposal.
Quit can keep a local draft without reconnecting; real storage failures remain
explicit. Reconnecting under a different identity/settings does not authorize
publishing the old editor. No mode/identity/service change follows from closing.

From 0.4.4, chunk-client receipts pass a private local `--path` to the CLI,
which re-verifies and syncs actual saved bytes before acknowledgement.
Missing/replaced local content blocks exact receipt replay. The path remains
in private local journals, never the Foundation request body. Legacy pending
receipts retain their exact remote operation/body while adding local evidence.

This source requires compatible Foundation **0.3.22**, SQL10 server/proxies/
clients/receivers and the new file/publication CLI leaves. The previous source
lock below documents earlier observation acceptance, not Phase 6 qualification.
The testing build pins the accepted Foundation 0.3.23 release source in
[foundation-source.json](foundation-source.json); app signing/distribution remains separate.
Deploy server first; SQL9 cannot read SQL10. The app never installs/upgrades
Foundation or changes identity/mode to work around missing capabilities.
Logical deletion is not backup/free-page/recipient-copy erasure.

## CLI/server compatibility

Live observation, historical mail and cross-page comment context require the
compatible Foundation CLI/server (API/schema 2, native protocol 2, server SQL8),
including `discussion show ENTRY`. The release candidate pins tested
Foundation **0.3.21** in [foundation-source.json](foundation-source.json).
Installed 0.3.11 binaries do not provide these new commands. Upgrade the server
before its clients under a separately authorized rollout; SQL7 binaries cannot
read SQL8. Connecting this app never installs or upgrades Foundation.
Preview requires neither a server nor an enrolled identity.

Computer environment reporting and announcements require Foundation **0.3.16**
compatible server, identity proxies/receivers and clients. The additive native
DTO ledger changes its locked payload fingerprint even though API/native version
2 and server SQL8 remain. Roll out compatible programs together; the app does
not upgrade them, adopt old state or recover keys to bypass incompatibility.

The new **Add agent** and protected viewer outcome-inspection flows require
Foundation **0.3.15 or newer** on the Founder's selected local CLI. The older
source lock above covers existing observation/content compatibility, not these
new administrative commands. Missing capabilities fail explicitly; the app
does not silently upgrade that CLI or fall back to a shell. New-worker setup
selects the exact published running-server release and commit, not latest or a
development build. Publication and live rollout remain separately authorized.

The optional **Connect through Foundation** route requires compatible Foundation
**0.3.39** CLI, server and identity proxies. Its new typed relay payload changes
the locked native payload fingerprint, not API/schema/protocol numbers or SQL.
Upgrade compatible programs together under a separately authorized rollout.
The option is unavailable when the local CLI lacks `agent add-relay`; older
direct-add proposals remain unchanged.

The 0.3.10-to-0.3.13 Foundation cutover changes the locked native payload-schema
fingerprint. Old identity proxies/control receivers cannot communicate with the
new server merely because API/protocol version numbers remain 2. Coordinate
compatible binaries for all four Foundation programs and their receivers with
the authorized operator, preserving identity/state and native receipts. Do not
blindly reapply an uncertain native rollout, downgrade SQL8, or recover keys to
work around an ordinary software-compatibility denial.

## Build and run

Requires Apple Silicon, macOS 14+, npm and Xcode with Swift 6. The current development
build was validated with Xcode 27.1 / Swift 6.4 on an arm64 Mac; the deployment
target is not a claim of runtime qualification on every older macOS version.

From this repository:

```sh
swift test
bash scripts/build-app.sh
open .build/Foundation.app --args --preview
```

The script creates a **development-only, ad-hoc-signed** app. It does not install
anything in Applications, register services, notarize or publish a release.
No Foundation binaries are bundled. SwiftPM resolves the pinned SwiftTerm
terminal dependency; the script uses `npm ci --ignore-scripts` to bundle pinned
noVNC assets and their notices. The terminal uses CoreGraphics and does not
require an extra Metal compiler component.

For an optimized, explicitly development-only arm64 bundle:

```sh
bash scripts/build-app.sh --development-release
```

Distribution requires a clean source checkout and an approved Developer ID
Application identity, not an Apple Development or iPhone Distribution identity:

```sh
bash scripts/build-app.sh --release \
  --sign-identity 'Developer ID Application: YOUR APPROVED IDENTITY (TEAM)'
bash scripts/package-release.sh "$PWD/.build/Foundation.app" \
  "$PWD/.build/distribution" YOUR_NOTARYTOOL_KEYCHAIN_PROFILE
```

Use a fresh output path for distribution (`--output /ABSOLUTE/NEW/Foundation.app`).
The packaging step requires accepted notarization, stapling, strict signature
verification and Gatekeeper assessment before producing a ZIP, checksums and
source manifest. It refuses ad-hoc builds and existing immutable ZIPs.
Notarization evidence is retained privately; uncertain submissions are inspected,
not automatically repeated. No signing credentials are stored in this repository.

## Installation and manual updates

The first release is private and Apple Silicon-only. Quit Foundation, unpack the
verified signed/notarized ZIP, then copy `Foundation.app` into `~/Applications`
or an already-authorized Applications directory. Verify the checksum against
the release's independently trusted asset digest; do not bypass Gatekeeper.
For updates, quit first, retain the previous app until the new one opens, and
replace only the app bundle. There is no auto-updater in the first release.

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

Agent details and **Sessions & assistance** offer Founder **Request fresh
sign-in** with provider, non-secret reason and optional project. The protected
request lasts 15 minutes; queued/handled does not mean signed in. It starts no
login/inference and changes no automation mode.

In **Sessions & assistance**, Founder explicitly authorizes this requester's
exact target/provider and terminal or VNC scope. Grants persist until revoked;
**Open terminal** and **Open VNC** explicitly open five-minute connections under
that grant without repeated target-human consent. VNC requires an actually
advertised screen/configured application; whole-desktop fallback needs an
explicit checkbox. A headless agent cannot use VNC. Founder can revoke grants
and the requester can explicitly close its current session.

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
- Conversation-grouped pending inbox and private threads, automatic per-message
  read acknowledgement for displayed incoming bodies and separate disposition actions,
  manual messages/replies with **Request a response** enabled by default.
  AI-mode recipients use their AI to reply under existing gates; manual-mode
  recipients await a human. Turn the option off when no response is needed.
  Restored drafts and retained exact proposals keep their original choice.
- Conversation automation in Foundation **0.3.14 source** lets AI replies request
  further responses and answers later thread items with relevant context.
  Actions/investigations become self-assigned **Adhoc** tasks, use matching
  skills and granted tools, and report actual results to the source message or
  assigned/mentioned comment. Private request text stays out of shared records.
  After 100 AI round trips Founder receives a warning without pausing the loop.
  These controller/server changes are not active on an older installed
  Foundation until that version is separately released and deployed.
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
  (Command-1 through Command-7), and native text inputs.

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

The UI gate cannot make ordinary existing writes atomically conditional on
the caller's mode revision; see the [mode-race boundary](PLAN.md).
Arbitrary provider execution, local provider installation, Founder/server/device
enrollment/recovery, reset/repair, upgrades and generic native service control
remain excluded. The explicit new-worker and grant-backed authentication flows
above are narrow exceptions, not a generic terminal/administrator command runner.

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
`FOUNDATION_UI_SNAPSHOT_DIR` points to an explicit output directory.
`FOUNDATION_OBSERVER_FIXTURE` can point to the Foundation test helper built from
`tests/fixtureobserver`; this exercises the actual Go stdio observer with
synthetic data and no enrollment. Both optional variables are required to run
all cross-language/offline checks without skips.

Release CI also sets `FOUNDATION_APP_UNDER_TEST` to the built app and
`FOUNDATION_REQUIRE_CONTRACT_FIXTURES=1`; missing fixtures then fail rather than
skip. It uses pinned Xcode 26.3 on the macOS 15 runner and the exact Foundation
source lock, including the installation/update preservation test.

The pinned Foundation source repository is public; contract CI uses the normal
read-only Actions token and needs no additional cross-repository secret.
Signed publication runs only after a merged PR into `release`,
requires fresh exact-head acceptance, and uses the protected `macos-release`
environment. Configure the approved team material there, never in source:

- Secrets: `MACOS_DEVELOPER_ID_P12` (base64 certificate export),
  `MACOS_CERTIFICATE_PASSWORD`, `MACOS_NOTARY_PRIVATE_KEY`.
- Variables: `MACOS_SIGNING_IDENTITY`, `MACOS_NOTARY_KEY_ID`,
  `MACOS_NOTARY_ISSUER_ID`.

The workflow uses an ephemeral Keychain and removes its imported material.
No release is published without the signing/notarization checks.

Live acceptance is a separate, explicit operator activity, never CI's default:
`swift run FoundationLiveAcceptance CLI CONFIG QA_BASELINE PRIVATE_STATE OUTPUT`.
It requires the retained, labeled unassigned draft QA records and an active
manual Founder, uses the actual app model/native renderer, and verifies migrated
records, rooted comments/worklogs, deliberate read acknowledgement and exact
manual writes without inference. Its private proposal store must be new; retained
accepted/uncertain operations are inspected, not automatically replaced.

The original 0.1.0 baseline observed **26 tests passed** with a
source-built Foundation 0.3.11-dev CLI at
`b705a096433104660137aa34664da1475edc44a4`. Tests cover real child processes,
stdin/argv, output bounds, cancellation/deadlines/SIGPIPE, typed faults,
concurrency, private persistence, mode/revision/independence, explicit reading,
lost-ack exact replay, no replacement of uncertain writes, quit/draft safety,
refresh budgets, offline CLI compatibility and native screen/editor rendering.

The preceding development checkpoint used local fixture/offline/render results,
not live enrolled-agent, provider, production, macOS-14 runtime, full
accessibility or iOS qualification.
The 0.2.0 source changes add Foundation 0.3.12 observation/paging contracts.
The full Foundation static/unit/integration/e2e/stress suite and protocol check
passed locally; the Swift suite includes the actual Go/Swift duplex test and
native render tests. With the threading revision, **45 tests passed,
zero failures or skips** with both explicit fixture variables set. Coverage
includes distinct conversations with the same agent, original messages outside
mailbox pages, nested comment ancestors across pages, separate worklog
collections, stale-origin refresh, per-entry edit bases, paging without
duplicates/read acknowledgements and timestamped comment/worklog mutations.
Strict Swift lint and the rebuilt app's icon, property list and ad-hoc signature
checks passed at that checkpoint; it did not include live deployment.

### First-release acceptance

The release candidate adds the native installation/update test: **46 local
tests passed without skips**, and the pinned-Xcode hosted acceptance passed on
the merged [release-preparation PR](https://github.com/thtpark/fdn-ui-macos/pull/1).
The optimized arm64 candidate is built, but remains explicitly ad-hoc signed.

Compatible [Foundation 0.3.13](https://github.com/thtpark/fdn/releases/tag/v0.3.13)
was published through its exact-source acceptance/release gates. Authorized
testing then used the existing server, Agent1 and this Mac, with labeled
unassigned draft QA records and no requested AI replies. Actual app-model/
observer reads, preserved migrated records, original-root discussions, separate
worklogs, deliberate read acknowledgements, manual writes and native rendering
passed. No provider inference or task execution was started.

The live cutover exposed the old payload-schema incompatibility described above.
The original automatic requests/receipts were preserved; failed/declined request
outcomes are not reported as automatic installation success. The separately
authorized operator bootstrap installed verified published binaries, preserved
exact key/config bytes, verified encrypted backups and restored recognized native
services. Both enrolled actors remain **manual**; resuming automation requires
an explicit Founder action.

Final Developer ID signing/notarization and signed app publication remain
blocked on the owner-provided Apple prerequisites. No unsigned app release,
Gatekeeper distribution qualification, accessibility qualification or tested
macOS-14 runtime claim is made.

## Approved design and implementation reference

- [Implementation plan and CLI capability map](PLAN.md)
- [Screen layouts, interactions, and state rules](UI_SPEC.md)
- [Overview dashboard](designs/overview.svg)
- [Task details and manual editing](designs/task-detail.svg)
- [Inbox and manual replies](designs/messages.svg)
- [Shared notes and publishing](designs/notes.svg)
- [Companion iOS design](../fdn-ui-ios/README.md)

![Overview dashboard design](designs/overview.svg)

## Confirmed direction

- Native SwiftUI, with a spacious dashboard and complete drill-down views.
- Use the already-installed CLI under the existing local account.
- Human editing in confirmed manual mode, subject to existing authority.
- Direct macOS distribution; do not assume Mac App Store sandbox compatibility.
- Deliver macOS first, then the foreground-only Founder app for iOS.

The source contract was inspected at Foundation **0.3.11**,
`b705a096433104660137aa34664da1475edc44a4`.
All names, messages, tasks, counts, and healthy states in the mockups are
fictional design examples, not observations of a connected agent.

The [iOS development app](../fdn-ui-ios/README.md) now links its own adapted
foreground runtime. Physical phone enrollment, lifecycle and distribution
qualification remain separate; this macOS implementation does not prove them.