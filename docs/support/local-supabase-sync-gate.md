# Local Supabase sync gate

The sync end-to-end gate runs the real client stack against a **real local
Supabase**. It is selector-gated, so it never runs in the ordinary suite, and it
**fails instead of skipping** once you select it. That distinction is the point:
a gate that quietly passes with no backend behind it is not evidence.

Owner spec task: `3.17` (harness) and `4.2` (execution) in
`.kiro/specs/sync-live-convergence-hardening/`.

## Execution status on this host

The gate **has been executed here**, once, under task `4.2`: seven of the ten
selected cases passed and three failed, the three failures produced four defects,
all four are fixed, and the **post-fix confirming run has not happened yet**. Do
not read this gate as green until that run exists. The per-case record lives in
[the evidence report](sync-hardening-evidence-report.md) under **Local Supabase
Backend Verification**.

Two things that cost time before that first run, worth knowing:

- **The `supabase` CLI may not be on `PATH`.** Task `3.17`'s probe concluded
  there was no local backend on this host; there was one. Every image was cached
  and the project volumes existed — the stack was stopped, not absent. Check with
  `command -v supabase || ls "$HOME/.local/share/supabase"` before believing a
  probe that says the backend is missing.
- **The first run of a real backend finds a different class of defect.** All four
  were invisible to the in-repo transcription of the server contract: a `uuid`
  column refusing a readable id, a `forge.pull` response field the client never
  decoded, a local unique index no fixture had collided on, and a durable write
  no production path performed.

## What runs where

| Suite                         | Backend             | Result with no backend                                     |
| ----------------------------- | ------------------- | ---------------------------------------------------------- |
| `flutter test --no-pub test/` | none, hermetic      | the two gate files report **skipped**, naming the selector |
| the selected gate (below)     | real local Supabase | **failure** with the exact operator action                 |

Two files sit behind the same selector:

- `test/sync/e2e/supabase_sync_e2e_test.dart` — the small two-device smoke leg
  over one synthetic entity.
- `test/sync/e2e/supabase_local_full_entity_e2e_test.dart` — the full-entity
  gate. It reuses the production 2–5 device harness
  (`test/sync/production_multi_device_harness.dart`) and swaps only the
  transport, so the same real Drift generations, real command producers, and
  real `SupabaseSyncEngine` are decided by the real PostgreSQL functions,
  the real per-owner sequence allocator, the real RLS policies, and real GoTrue
  Auth instead of by the in-repo transcription of the server contract.

## Setup

```sh
supabase start        # API on :54321, Studio on :54323
supabase db reset     # applies supabase/migrations + seed.sql
supabase status       # prints the API URL and the publishable (anon) key
```

## Run it

```sh
PATH="${FLUTTER_ROOT:-$HOME/development/flutter}/bin:$PATH" \
FORGE_LOCAL_SUPABASE_GATE=1 \
FORGE_LOCAL_SUPABASE_URL=http://127.0.0.1:54321 \
FORGE_LOCAL_SUPABASE_ANON_KEY='<publishable key from `supabase status`>' \
flutter test --no-pub test/sync/e2e/
```

Environment variables:

| Variable                            | Required | Meaning                                                                |
| ----------------------------------- | -------- | ---------------------------------------------------------------------- |
| `FORGE_LOCAL_SUPABASE_GATE`         | yes      | `1`/`true`/`yes` selects the gate                                      |
| `FORGE_LOCAL_SUPABASE_URL`          | yes      | API origin, e.g. `http://127.0.0.1:54321`                              |
| `FORGE_LOCAL_SUPABASE_ANON_KEY`     | yes      | publishable/anon key — never `service_role`                            |
| `FORGE_LOCAL_SUPABASE_DB_CONTAINER` | no       | database container for operator SQL (default `supabase_db_forge-todo`) |

No key or URL is committed: a selected run with either missing **fails** rather
than falling back to a baked-in default. A key carrying service-role authority
is refused outright, and the gate asserts no client ever holds one.

`docker` is required. The gate uses it for the two operations a client has no
RPC for by design — bumping a snapshot epoch (a retention purge) and deleting the
synthetic accounts — so no database credential is needed or stored.

## What it asserts

- real Auth sign-up/sign-in, and owner-derived provisioning that is idempotent
  across repeated calls and devices;
- one owner-derived remote profile shared by 2 and 5 logical devices whose local
  `profile_id` and entity ids never change;
- gap-free owner sequencing, group-atomic acceptance, the ordered change feed,
  persisted per-field versions, and multi-page pulls (the entity probe
  deliberately overflows one page, so pagination is observed, not assumed);
- durable conflict artifacts for every same-field loser, locally recoverable
  after the pull;
- a contiguous cursor that never passes an unapplied change: a pre-commit fault
  holds the cursor and recovers, duplicate delivery is a no-op, a stale-epoch
  push is refused before any mutation while queued intent stays re-sendable, and
  a verified bootstrap onto a new epoch re-converges;
- create, update, delete, and explicit restore for **every** entity in
  `kReplicatedV1Entities`, with each entity's generated classification checked
  against the composition-root applier registry;
- profile isolation and negative RLS — a second synthetic account cannot push,
  pull, or read the first account's rows — plus a positive control so the
  negative is not vacuous, and a denied direct table write;
- no service-role secret in any client;
- no payload value, token, content string, secret, or external path in anything
  the run makes observable, including the emitted artifact.

## Evidence and cleanup

The run writes `build/sync-evidence/local-supabase-full-entity.v1.json`.
`build/` is gitignored on purpose: an unexecuted run can never leave something
that looks like a result.

Alongside the workload, fault, isolation, probe, redaction and cleanup facts, the
artifact carries the backend server version, a SHA-256 digest of the generated
coverage matrix the run promoted, and per-phase timings. The backend **origin** is
never recorded: it is registered with the redaction scanner and the artifact is
scanned like every other emission. Those three fields were added after the first
execution, so the artifact currently on this host predates them and they populate
on the next selected run.

Cleanup is idempotent and keyed by the reserved synthetic e-mail domain
`@forge-local-gate.invalid`, so it does not depend on the previous run having
finished. It runs **before** the gate creates anything (twice, and the second
pass must delete nothing) and again afterwards. To clean up by hand:

```sh
docker exec -i supabase_db_forge-todo psql -U postgres -d postgres -c \
  "delete from forge.remote_profiles where owner_user_id in
     (select id from auth.users where email like '%@forge-local-gate.invalid');
   delete from auth.users where email like '%@forge-local-gate.invalid';"
```

Synthetic data only. Never point this gate at a hosted project, a real account,
or real user data. The isolated hosted project has its own gate with its own
selector and its own sanctioned cleanup path — see
[the hosted gate runbook](hosted-supabase-sync-gate.md).

## Coverage matrix interaction

`test/sync/replication_matrix.dart` reports `evidence_local_backend` as a
**Blocked** gap for every entity, with owner task `4.2`, because the generator
cannot derive a local-backend result from source. The executed gate passes what it
observed into `generateReplicationMatrix(observedLocalBackendEntities: ...)`,
which promotes those cells to `proved` and asserts the promotion is scoped to
exactly that dimension.

That promotion exists only inside an executed run. The first execution's entity
probe did pass — all 42 manifest entities insert, patch, delete and restore
through the real RPCs — but the gate as a whole did not, so the declaration
stands. Drop the `evidence_local_backend` declaration from
`kMatrixGapDeclarations` only once a **passing** run is the standing expectation
on a host, and do it in the same change — the matrix test fails both on an
unexplained gap and on a declaration that no longer describes one.

## Where the result is reported

The gate's outcome — executed and passed, executed with defects, or **Blocked**
with its reason — is recorded as its own gate class in
[`docs/support/sync-hardening-evidence-report.md`](sync-hardening-evidence-report.md),
under **Automated Verification** and the executive gate table. That report is
machine-checked by `test/sync/evidence/sync_hardening_report_contract_test.dart`,
which refuses to let an unexecuted gate be recorded as anything but **Blocked**.
