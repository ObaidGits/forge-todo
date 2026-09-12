# Physical Android-plus-Linux same-account sync journey

Two **physical** application instances — one Android phone, one Linux desktop —
sign in to **one** synthetic account against one isolated hosted backend, and
then the journey watches the app converge on its own. Nothing in it taps
"Sync now": the claim under test is that routine same-account convergence needs
no manual action.

Owner spec task: `3.19` (journey plus runner support) and `5.2` (execution) in
`.kiro/specs/sync-live-convergence-hardening/`. A host without devices or
backend configuration records an explicit **Blocked** physical evidence result,
which is what the final evidence report consumes. A physical result is never
inferred, and a single platform's pass never permits a production-ready claim.

## What runs where

| Suite                                          | Devices               | Result with no configuration                         |
| ---------------------------------------------- | --------------------- | ---------------------------------------------------- |
| `flutter test --no-pub test/`                  | none                  | the hermetic rule tests run; no journey              |
| `bash tool/run_android_journeys.sh <deviceId>` | phone                 | **Blocked** evidence plus a skip naming the selector |
| `bash tool/run_linux_journeys.sh`              | desktop               | **Blocked** evidence plus a skip naming the selector |
| `bash tool/run_physical_sync_journey.sh …`     | phone **and** desktop | **failure** with the exact operator action           |

Three tracked files make it up. `/tool/` is gitignored, so nothing whose
correctness matters lives only in a runner:

- `integration_test/journeys/sync_physical_same_account_journey_test.dart` — the
  journey. One file, one `testWidgets`, because the Linux desktop takes exactly
  one integration file per invocation.
- `test/sync/e2e/physical_device_journey_gate.dart` — the selector, the declared
  configuration rules, the leg vocabulary, and the evidence writer.
- `test/sync/e2e/physical_device_journey_gate_test.dart` — hermetic tests for
  those rules. They run in the ordinary suite, with no device and no backend.

## Safety rules that are enforced, not documented

- **Never point it at a project that serves anybody.** It refuses to run until
  `FORGE_PHYSICAL_JOURNEY_ISOLATED=1` attests the backend is disposable. The
  journey creates synthetic accounts and synthetic records.
- **Synthetic accounts only**, in the reserved domain
  `forge-physical-gate.invalid` (RFC 2606, so it can never resolve or receive
  mail). Both addresses are derived from the shared run id, which is how two
  devices reach the same account without exchanging anything.
- **No service-role key.** A privileged key passed here would be installed on a
  phone inside an APK. The journey refuses one outright.
- **TLS and a remote origin.** Plaintext HTTP is refused, and a loopback origin
  is refused: a phone cannot reach the operator's loopback, and a loopback
  desktop result is local-backend evidence, not physical evidence.
- **Nothing sensitive is emitted.** Every emitted string passes through the same
  `SensitiveValueScanner` the hosted gate uses, holding this run's exact
  addresses, key, origin host, password, and synthetic titles. The artifact
  carries platform, OS version, build mode, a redacted backend label, the run id,
  per-leg timings, and per-leg outcomes — nothing else.

## Configuration

Supply these through protected runtime configuration. Never commit them.

| Variable                                | Meaning                                                                           |
| --------------------------------------- | --------------------------------------------------------------------------------- |
| `FORGE_SUPABASE_URL`                    | the isolated project's API origin (the app's own define)                          |
| `FORGE_SUPABASE_ANON_KEY`               | the publishable/anon key (the app's own define)                                   |
| `FORGE_PHYSICAL_JOURNEY_ISOLATED`       | `1` attests the project is disposable                                             |
| `FORGE_PHYSICAL_JOURNEY_OFFLINE_WINDOW` | optional `1`: the runner will drop and restore connectivity when the journey asks |

The runner turns these into `--dart-define`s, together with
`FORGE_PHYSICAL_SYNC_JOURNEY=1`, `FORGE_PHYSICAL_JOURNEY_ROLE`, and
`FORGE_PHYSICAL_JOURNEY_RUN`. The journey reads them with
`String.fromEnvironment`, never `Platform.environment`: on a phone the process
environment is the device's, not the operator's.

## Run it

Two terminals, at the same time, with the **same run id**. Pick a fresh id per
run (6–40 characters of `[a-z0-9-]`).

```sh
export FORGE_SUPABASE_URL=…            # from protected configuration
export FORGE_SUPABASE_ANON_KEY=…       # publishable/anon key, never service_role
export FORGE_PHYSICAL_JOURNEY_ISOLATED=1
export FORGE_PHYSICAL_JOURNEY_OFFLINE_WINDOW=1   # optional

# terminal 1 — the phone
bash tool/run_physical_sync_journey.sh android primary run-$(date +%s) <deviceId>

# terminal 2 — the desktop, SAME run id
bash tool/run_physical_sync_journey.sh linux peer run-<same-id>
```

Three device facts that cost hours if you do not know them:

- **Do not touch the phone during the run.** ColorOS (Realme/Oppo) security-scans
  every install of a sideloaded package, takes the foreground, and then freezes
  the backgrounded process. The runner holds the foreground with
  `tool/android_foreground_watchdog.sh`; using the phone defeats it.
- **One Linux file per invocation.** The runner invokes exactly one integration
  file. Pointing `flutter test` at `integration_test/` on Linux fails to attach
  after the first file.
- **`/tmp` is a tmpfs and `flutter test` leaks ~200 MB per run** into
  `/tmp/flutter_tools.*`. The runner names the resulting `Disk quota exceeded`
  rather than letting it read as a Gradle defect.

## What it asserts

One recorded leg per claim. A leg that cannot run on this host is **blocked**,
never a pass and never omitted:

| Leg                                            | Claim                                                                                                          |
| ---------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `link_same_account`                            | both devices reach the one shared synthetic account                                                            |
| `no_profile_or_merge_decision`                 | no "Create remote profile" or generic merge choice appears                                                     |
| `plain_language_status`                        | the headline status is one of the five plain-language states and carries no backend/profile jargon or raw code |
| `create_converges` / `edit_converges`          | created and edited work converges both ways                                                                    |
| `delete_converges` / `valid_restore_converges` | a delete converges as a recoverable tombstone; an explicit restore converges                                   |
| `automatic_foreground_convergence`             | the peer's change appears while foregrounded, with no manual action                                            |
| `no_routine_manual_sync`                       | every automatic leg passed without `syncNow`, and a converged account offers nothing to retry                  |
| `same_field_race`                              | both devices write one scalar field and it settles on one device's value, never a third                        |
| `losing_value_recovery`                        | the losing side retains the losing value in a durable conflict artifact                                        |
| `reconnect_converges`                          | work queued during a real outage converges once connectivity returns                                           |
| `restart_converges`                            | local data survives a restart and convergence resumes automatically                                            |
| `different_account_zero_mutation`              | a second account fails closed: zero push/pull mutation, local data intact                                      |
| `unreadable_guard_zero_mutation`               | an unreadable account guard fails closed the same way                                                          |
| `accessibility`                                | semantics, keyboard reach, 200% text, high contrast, and reduced motion hold on the linked surface             |

Two legs are honestly conditional, and say so in the artifact rather than
quietly passing:

- **`reconnect_converges`** needs someone outside the process to drop the radio.
  Without `FORGE_PHYSICAL_JOURNEY_OFFLINE_WINDOW=1` it is **blocked**. A
  simulated outage is not physical evidence, so the journey will not fake one.
  On Linux, `nmcli networking off` needs authorization on this host; if it does
  not take, the leg fails or blocks rather than reporting a pass.
- **`unreadable_guard_zero_mutation`** needs a host that genuinely cannot read
  its secret store. A desktop with a locked keyring is such a host; a phone with
  a working keystore is not, and the journey will not corrupt the guard to
  manufacture one. It is **blocked** there, and covered hermetically instead.

## Evidence

Written to `build/sync-evidence/physical-<platform>-<role>.v1.json` (gitignored),
and also emitted into the log between
`===== FORGE PHYSICAL SYNC JOURNEY PROBE =====` markers — which is the primary
channel, because a phone's `build/` directory is not the operator's to read. Both
existing journey runners already extract `FORGE .*PROBE` blocks, so an ordinary
batch surfaces it too.

Shape (`forge.sync.physical-android-linux-same-account.v1`):

- `evidenceStatus` — `Confirmed` only when **every** leg passed; otherwise
  `Blocked`, with `reason` naming the strongest finding (`leg_failed` outranks
  `leg_not_executed`).
- `executed`, `ownerSpecTask` (`3.19`), `executionSpecTask` (`5.2`),
  `reportSection` (`Physical Android and Linux Verification`).
- `platform`, `osVersion`, `appBuildMode`, `backend` (label only), `role`,
  `runId`, `totalElapsedMillis`, and one entry per leg with `status`,
  `elapsedMillis`, and a redacted `detail`.
- `productionReadyClaimPermitted` — **always false in a single artifact**.
  `productionReadyClaimRequires` names what would satisfy it: an Android pass, a
  Linux pass, and an executed hosted gate pass (task 5.1).

## Interaction with the other gates

`docs/support/hosted-supabase-sync-gate.md` proves the protocol against a real
hosted project from the host test process. This journey proves the _shipped
application on real hardware_ converges without manual action. Neither replaces
the other, and an automated-only pass is labelled automated-only.

## Where the result is reported

**Physical Android and Linux Verification** in
[`docs/support/sync-hardening-evidence-report.md`](sync-hardening-evidence-report.md)
owns this gate's outcome, and **Residual Risks and Release Gates** records that
release readiness stays false while it is unexecuted. The report's tracked
validator (`test/sync/evidence/sync_hardening_report_contract_test.dart`) keeps
that honest: an unexecuted gate may only be **Blocked**, and readiness wording is
refused until this journey and the hosted gate both execute and pass.
