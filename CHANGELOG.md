# Foundation for macOS 0.2.0

Initial private release candidate, Apple Silicon only, macOS 14 or newer.
Requires the separately installed compatible Foundation CLI/server identified
by `foundation-source.json`; Foundation binaries and identities are not bundled.

- Native dashboard, agent/project information, notes, tasks and manual editors.
- Original-message conversation grouping and paged Received/Sent history.
- Rooted comment threads, separate Worklogs and visible record timestamps.
- One read-only local observer, Back navigation and private draft/proposal recovery.
- Cancel/Escape with explicit dirty-draft choices; no automatic retry of uncertain writes.

The current UI rechecks manual mode before publishing but an already-dispatched
write can complete after a concurrent mode change. This accepted in-flight
behavior is not an atomic server-side manual-mode guarantee.

Accessibility qualification and Intel support are outside this first release.
No provider execution/login, remote viewers, installation of Foundation,
identity enrollment, reset/repair or native upgrade controls are provided.
Production signing/notarization is required before a distribution release.
