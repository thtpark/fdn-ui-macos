# Local Founder updates

The desktop app starts a signed, nonprivileged helper on the primary Founder Mac. Foundation cannot deliver a delegated installation to the same account that authorizes it. The helper uses Foundation’s local identity proxy, signed authorization and native start lease. It calls the same native handler as the installed service.

## Build

Use the desktop app’s build script for packaging and signing. The helper uses the pinned Foundation checkout and its Go module cache. The overlay builds the helper as a temporary main package so it can use the matching internal APIs without editing the core checkout. It does not fetch modules or contact a live installation during a build.

To run the isolated Go tests from the Mac repository with a clean checkout of the version in `foundation-source.json`, use `bash scripts/founder-update/build.sh "$FOUNDATION_CORE_SOURCE" --test`.

## Desktop contract

The desktop passes `--mode`, `--config`, `--instance`, `--founder`, `--generation`, `--from-version`, `--from-commit`, `--version` and `--commit` as individual arguments. The active launch agents select the existing installation and protected policy. This path supports supervised Apple silicon archive installations with the original private Founder journal and signed rollback for the installed source.

For an automatic worker release, the app adds `--server-only`. The helper checks the compact Foundation and manual Founder context without fetching the worker roster. It stops if that context is unavailable. Existing approvals keep the earlier endpoint.

- `precheck` checks the prior release, original recovery material, identity, mode and local service state. It accepts a server at either the previous source or the selected target. It does not reserve an installation.
- `apply` requires Foundation to be running the selected source. It creates one durable journal per target version. A new recovery key, verified native backup and issued permit are required before activation.
- `status` verifies an existing completed receipt and current services. It never repeats an installation. The source and target arguments can both identify the current release for this mode.

Each line on standard output is a JSON object containing `phase` and `message`. The final `verified` result includes `version`, `commit`, `official_rollbacks`, `protected_archives` and `current_rollback`. The app checks both the result and the exit code. A missing result, incomplete journal or uncertain restart requires inspection of the original request. Preserve the journal and recovery key under `~/.foundation/direct-<version>`. No cleanup or installation retry is triggered by a status query.
