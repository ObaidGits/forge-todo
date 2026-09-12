# Isolated hosted Supabase sync gate

The hosted sync gate runs the real client stack against a **real, isolated,
disposable hosted Supabase project** over TLS. It is selector-gated on protected
runtime configuration, so it never runs in the ordinary suite, and it **fails
instead of skipping** once you select it.

Owner spec task: `3.18` (harness and selector) and `5.1` (execution) in
`.kiro/specs/sync-live-convergence-hardening/`. A host without hosted
configuration records an explicit **Blocked** hosted evidence result, which is
what the final evidence report consumes — a hosted result is never inferred.

## What runs where

| Suite                         | Backend                      | Result with no hosted project                                     |
| ----------------------------- | ---------------------------- | ----------------------------------------------------------------- |
| `flutter test --no-pub test/` | none, hermetic               | **Blocked** evidence artifact plus a skip that names the selector |
| the selected gate (below)     | real isolated hosted project | **failure** with the exact operator action                        |

Three files make it up:

- `test/sync/e2e/hosted_supabase_gate.dart` — the selector, the protected
  configuration rules, the sanctioned cleanup path, and the **Blocked** evidence
  writer.
- `test/sync/e2e/hosted_supabase_gate_test.dart` — hermetic tests for those
  rules over an injected environment map. They run in the ordinary suite.
- `test/sync/e2e/supabase_hosted_full_entity_e2e_test.dart` — the gate. It reuses
  the production 2–5 device harness
  (`test/sync/production_multi_device_harness.dart`) and the shared gate legs
  (`test/sync/e2e/supabase_gate_harness.dart`), swapping only the transport, so
  the local gate and this one differ in exactly one variable: which server
  decides.

## Safety rules that are enforced, not documented

Read this section before pointing the gate anywhere. The gate creates and
deletes accounts.

- **Never point it at a project that serves anybody.** The gate refuses to run
  until `FORGE_HOSTED_SUPABASE_ISOLATED=1` attests the project is disposable and
  holds no real user data. That attestation is your promise, not evidence: the
  gate cannot detect a production project.
- **A selected run with no usable cleanup path fails before it creates
  anything.** Leaking synthetic accounts into a hosted project is worse than not
  running, so the sanctioned admin endpoint is proven healthy first, then used to
  purge twice, and only then does the gate sign anything up.
- **Nothing privileged lives in the test process, on the default path.** A
  `service_role` key is refused in both the client key and the admin bearer, and
  the privileged work sits behind the admin endpoint, server-side. The one
  alternative (`direct_postgres`, below) puts a database credential in the
  process on purpose, must be selected explicitly, and records NFR-SEC-002's
  process-privilege leg as **not satisfied** for that run.
- **TLS only, and never loopback.** A plaintext origin is refused because a
  hosted exchange carries account tokens and entity payloads. A loopback origin
  is refused because that is the
  [local gate](local-supabase-sync-gate.md) and its result is not
  hosted-backend evidence.
- **The project origin is treated as a secret URL.** It is registered with the
  redaction scanner alongside the keys and is never emitted — not in a failure
  message, not in the evidence artifact.

## Configuration

Every value comes from protected runtime configuration. Nothing is committed,
nothing is defaulted, and a missing value fails a selected run rather than
falling back.

| Variable                               | Meaning                                                             |
| -------------------------------------- | ------------------------------------------------------------------- |
| `FORGE_HOSTED_SUPABASE_GATE`           | `1`/`true`/`yes` selects the gate                                   |
| `FORGE_HOSTED_SUPABASE_URL`            | API origin of the isolated project (`https://…`), treated as secret |
| `FORGE_HOSTED_SUPABASE_ANON_KEY`       | publishable/anon key — never `service_role`                         |
| `FORGE_HOSTED_SUPABASE_ISOLATED`       | `1` attests the project is disposable and holds no real user data   |
| `FORGE_HOSTED_SUPABASE_ADMIN_ENDPOINT` | the sanctioned protected admin endpoint (`https://…`)               |
| `FORGE_HOSTED_SUPABASE_ADMIN_TOKEN`    | endpoint-scoped bearer — never `service_role`                       |

Supply them through your secret manager or CI protected variables. Do not put
them in `config/`, a dotenv file in the repository, or a shell history.

Three more variables belong to the alternative cleanup path below. Absent, the
gate uses the admin endpoint, which is the strictest option and therefore the
only one a run can fall into without an operator choosing it.

| Variable                               | Meaning                                                                         |
| -------------------------------------- | ------------------------------------------------------------------------------- |
| `FORGE_HOSTED_SUPABASE_CLEANUP_MODE`   | `admin_endpoint` (default) or `direct_postgres`; a typo fails rather than picks |
| `FORGE_HOSTED_SUPABASE_DB_URL`         | `postgresql://…` for `direct_postgres`; a credential and a secret URL           |
| `FORGE_HOSTED_SUPABASE_PSQL_CONTAINER` | local container that only lends its `psql` client binary                        |

## Project prerequisite: e-mail confirmation must be off

The gate signs up two synthetic accounts in the reserved domain. With **Confirm
email** on, the project sends a confirmation message for each one, the built-in
SMTP allows roughly two per hour, and a selected run fails at sign-up with
`429 over_email_send_rate_limit`. The address is `.invalid`, so that mail can
never be delivered or confirmed either. Turn the confirmation off in the
disposable project (dashboard: Authentication → Sign In / Providers → Email, or
`PATCH /v1/projects/<ref>/config/auth` with `{"mailer_autoconfirm": true}`);
`GET /auth/v1/settings` reports the current value. This is the same shape the
local gate's backend already has.

## The explicitly-selected direct Postgres alternative

Deploying the admin endpoint needs project-level authority (a personal access
token) an operator may legitimately not have. `direct_postgres` performs the same
two operations over a database connection **the test process holds**, modelled on
the local gate's operator-SQL path. It is never the default, it still requires
the disposable-project attestation, and the same rules apply as to the endpoint:
TLS is mandatory (`sslmode=require` or `verify-full`), a loopback host is refused
because that is the local gate, and the purge is keyed by the reserved domain
only.

**It is a recorded privilege caveat, not a free pass.** A `postgresql://` string
is not a recognisable `service_role` key, so a format check would call it
unprivileged — which would be a false pass. The credential class is therefore
detected explicitly: the run records `processHeldDatabaseCredential: true`,
`nfrSec002ProcessPrivilegeSatisfied: false`, and the reason, and the gate asserts
that verdict follows from what the process actually held. Every other assertion
stays as strict as it is.

Two environment facts cost time if you do not know them:

- **Percent-encode the password.** A literal `@` breaks URI parsing; `%40` does
  not.
- **The direct host is IPv6-only.** `db.<project-ref>.supabase.co` resolves to
  AAAA only on current projects, so a host with no global IPv6 address cannot
  reach it. Use the connection pooler instead —
  `aws-<n>-<region>.pooler.supabase.com`, port `5432` (session) or `6543`
  (transaction), with the username `postgres.<project-ref>`. A wrong region
  answers `ENOTFOUND tenant/user`, which reads like a bad credential and is not.
- The container named by `FORGE_HOSTED_SUPABASE_PSQL_CONTAINER` supplies the
  `psql` binary and nothing else. It is never the database being reached, and a
  local Supabase stack's database container is a perfectly good client for a
  remote project.

## The sanctioned admin endpoint

A hosted project has no container to `docker exec` into, so the two operations a
client has no RPC for by design are reached through one protected endpoint you
deploy into the same isolated project (an Edge Function is the obvious shape).
It holds the privileged authority; the gate only asks.

Request: `POST` with `Authorization: Bearer <FORGE_HOSTED_SUPABASE_ADMIN_TOKEN>`
and a JSON body carrying `operation`, `emailDomain`, and any operation argument.

| `operation`                | Must do                                                                                                                                            | Must answer                  |
| -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------- |
| `health`                   | nothing (liveness plus authorization)                                                                                                              | `{"ok": true}`               |
| `purge_synthetic_accounts` | delete every `auth.users` row whose e-mail ends in the reserved domain, and everything it owns (the `forge.remote_profiles.owner_user_id` cascade) | `{"deletedAccounts": <int>}` |
| `bump_snapshot_epoch`      | advance `forge.remote_profiles.snapshot_epoch` for the given `remoteProfileId`, exactly as a retention purge would                                 | `{"snapshotEpoch": <int>}`   |

Two constraints make it safe to operate:

- **Scope the delete by the reserved domain, in the function.** The gate only
  ever mints addresses at `@forge-hosted-gate.invalid` (RFC 2606 reserved, can
  never resolve or receive mail). The function must not accept an arbitrary
  domain from the caller.
- **Keep the purge idempotent.** The gate calls it twice before it creates
  anything and asserts the second call deletes nothing, so a crashed previous
  run cannot poison the project.

If the endpoint is missing, misconfigured, or unhealthy, a selected run fails
with the exact variable to fix and creates no accounts.

## Run it

```sh
PATH="${FLUTTER_ROOT:-$HOME/development/flutter}/bin:$PATH" \
FORGE_HOSTED_SUPABASE_GATE=1 \
FORGE_HOSTED_SUPABASE_URL="$HOSTED_URL" \
FORGE_HOSTED_SUPABASE_ANON_KEY="$HOSTED_ANON_KEY" \
FORGE_HOSTED_SUPABASE_ISOLATED=1 \
FORGE_HOSTED_SUPABASE_ADMIN_ENDPOINT="$HOSTED_ADMIN_ENDPOINT" \
FORGE_HOSTED_SUPABASE_ADMIN_TOKEN="$HOSTED_ADMIN_TOKEN" \
flutter test --no-pub test/sync/e2e/supabase_hosted_full_entity_e2e_test.dart
```

Run it with no emulator or device attached, like the rest of the suite.

## What it asserts

- real hosted Auth sign-up/sign-in, and owner-derived provisioning that is
  idempotent across repeated calls and devices;
- one owner-derived remote profile shared by 2 and 5 logical devices whose local
  `profile_id` and entity ids never change;
- gap-free owner sequencing, group-atomic acceptance, the ordered change feed,
  persisted per-field versions, and multi-page pulls — every server-side fact is
  read back off the protocol itself, because the hosted gate holds no database
  connection by design;
- durable conflict artifacts for every same-field loser, locally recoverable
  after the pull;
- **realtime as a hint only**: a payload-free account hint prompts exactly one
  ordered pull and no push, the hinted device converges on what another device
  accepted, and the same device converges again through the bounded foreground
  fallback with **no hint at all** — realtime accelerates convergence and is
  never a dependency, and its channel carries `void`, so there is no payload a
  client could mistake for authoritative data;
- a contiguous cursor that never passes an unapplied change: a pre-commit fault
  holds the cursor and recovers, duplicate delivery is a no-op, a push behind a
  bumped snapshot epoch is refused without moving the feed head while queued
  intent stays re-sendable, and a verified bootstrap onto the new epoch
  re-converges;
- create, update, delete, and explicit restore for **every** entity in
  `kReplicatedV1Entities`, with each entity's generated classification checked
  against the composition-root applier registry;
- profile isolation and negative RLS — a second synthetic account cannot push,
  pull, or read the first account's rows — plus a positive control so the
  negative is not vacuous, and a denied direct table write;
- no service-role authority in any client **or in the test process**;
- **bounded performance**: each workload leg, the feed read-back, and the
  full-entity probe stay under a ceiling; a hinted change and a fallback pull
  each converge within clause `2.4`'s 30 seconds; and a leg may not need more
  than a fixed number of exchanges to quiesce. Every recorded timing is
  coarsened to a 50 ms bucket before it reaches the artifact, because a raw
  millisecond count over a real link fingerprints the project and the operator's
  network;
- no payload value, token, content string, secret, secret URL, or external path
  in anything the run makes observable, including the emitted artifact.

## Evidence

The run writes `build/sync-evidence/hosted-supabase-full-entity.v1.json`.
`build/` is gitignored on purpose: an unexecuted run can never leave something
that looks like a result.

| Situation                                                    | `evidenceStatus` | `reason`                  |
| ------------------------------------------------------------ | ---------------- | ------------------------- |
| selector absent                                              | `Blocked`        | `selector_absent`         |
| selected, configuration missing or refused (run also fails)  | `Blocked`        | `configuration_refused`   |
| selected, project or admin path unreachable (run also fails) | `Blocked`        | `environment_unreachable` |
| executed and passed                                          | `Confirmed`      | —                         |

Even a passing hosted run records `productionReadyClaimPermitted: false`. Hosted
evidence is hosted evidence; the physical Android-plus-Linux journey (task `5.2`)
is a separate gate, and readiness needs both.

Synthetic data and synthetic accounts only. Never real credentials or user data.

## Coverage matrix interaction

`test/sync/replication_matrix.dart` reports `evidence_hosted_backend` as a
**Blocked** gap for every entity while no hosted run has been executed on the
host, with owner task `5.1` and a declaration naming this gate's file. The
executed gate passes what it observed into
`generateReplicationMatrix(observedHostedBackendEntities: ...)`, which promotes
those cells to `proved`, and asserts the promotion is scoped to exactly that
dimension. Once a **passing** run is the standing expectation on a host — an
executed run that failed does not qualify, as the local gate's first execution
showed — drop the `evidence_hosted_backend` declaration from
`kMatrixGapDeclarations` in the same change — the matrix test fails both on an
unexplained gap and on a declaration that no longer describes one.

## Where the result is reported

**Hosted Backend Verification** in
[`docs/support/sync-hardening-evidence-report.md`](sync-hardening-evidence-report.md)
owns this gate's outcome. While the selector is absent that section stays
**Blocked** with `reason: selector_absent` and owner task `5.1`, and the report's
tracked validator (`test/sync/evidence/sync_hardening_report_contract_test.dart`)
rejects both an unexecuted gate recorded as passing and any readiness wording
while this gate has not executed and passed.
