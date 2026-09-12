# Operator runbook — running Forge's backend for other people

This is for the person whose Supabase project is baked into a distributed build, so
that strangers sign in to *their* database. If you run Forge only for yourself,
[`docs/SUPABASE_SETUP.md`](../SUPABASE_SETUP.md) is all you need.

Isolation between accounts is automatic and needs no administration: row-level
security keys every row to the signed-in account, and migration `0001` denies direct
table writes outright. This runbook is about the other half — **fairness and abuse**
on a server many people share, added in
`supabase/migrations/0012_forge_account_quotas.sql`.

Run everything here as `service_role` (the Supabase SQL Editor, or `psql` as
`postgres`). None of it is reachable from the app: the operator functions have their
`PUBLIC` execute grant revoked, so a signed-in user cannot raise their own quota,
un-suspend themselves, or even read what the limits are.

---

## What is enforced, and where

| Limit | Default | Enforced by |
| --- | --- | --- |
| Stored synced bytes per account | 50 MiB | trigger on `forge.change_feed` |
| Synced items (entity rows) per account | 100,000 | trigger on `forge.entities` |
| Upload allowance, rolling 1 hour | 25 MiB | trigger on `forge.change_feed` |
| Attachment objects per account | 2,000 | RLS policy on `storage.objects` |
| Bytes per attachment | 50 MiB | `forge-attachments` bucket config |
| New accounts accepted | yes | trigger on `forge.remote_profiles` |

Two properties worth knowing before you tune anything:

- **A refusal is never data loss.** The client's push is rejected group-by-group, the
  work stays queued on the device, and the plain-language reason is shown in the app.
  Retrying later succeeds once the window rolls or space is freed.
- **Reads are never blocked.** Over-quota and suspended accounts can still pull, so
  no lever here can trap a person's data on your server.

---

## See who is using what

```sql
select * from forge.account_usage_report;
```

Ordered by stored bytes, largest first — so the account you need to look at is the
first row. Columns include `email`, `stored_bytes`, `entity_count`,
`bytes_this_hour`, the effective limits, `percent_of_storage_limit`, and
`suspended_at`.

If a counter ever looks implausible (after a manual `delete`, a restore, or a
retention purge you drove by hand), rebuild every counter from the accepted rows:

```sql
select forge.recompute_owner_usage();
```

---

## Change the limits

Service-wide defaults — one row, tune in place, effective immediately:

```sql
update forge.service_limits
   set default_max_stored_bytes   = 104857600,   -- 100 MiB
       default_max_bytes_per_hour = 52428800,    -- 50 MiB
       updated_at = now()
 where id = 1;

select * from forge.service_limits;
```

One account only — an override on `forge.remote_profiles` beats the default, and
`null` means "use the default again":

```sql
update forge.remote_profiles
   set quota_max_stored_bytes = 524288000        -- 500 MiB, this account only
 where owner_user_id = (select id from auth.users where email = 'someone@example.com');
```

Size the defaults against your Supabase plan, not against what feels generous:
`default_max_stored_bytes × expected accounts` must stay comfortably inside your
database allowance, and the hourly allowance is what bounds egress spikes.

---

## Deal with an abusive account

Suspension refuses every **upload** from that account and leaves downloads working.
The reason string is shown to the user verbatim, so write it for them:

```sql
select forge.suspend_account(
  (select id from auth.users where email = 'someone@example.com'),
  'excessive uploads'
);
```

Release it again:

```sql
select forge.release_account(
  (select id from auth.users where email = 'someone@example.com')
);
```

Deleting an account's data outright is a cascade from the profile row — irreversible,
so confirm the target first:

```sql
-- Check what you are about to remove.
select * from forge.account_usage_report
 where email = 'someone@example.com';

-- Then, deliberately:
delete from forge.remote_profiles
 where owner_user_id = (select id from auth.users where email = 'someone@example.com');
```

That removes the server copy only. Their device keeps its local data, and it will
re-provision a fresh empty profile on next sign-in unless you also close signups or
delete the auth user.

---

## Close the door

The publishable key inside a shipped build is public by design and cannot be
un-published, so this is the only way to stop new strangers arriving. Existing
accounts keep working normally:

```sql
update forge.service_limits set accepting_new_accounts = false where id = 1;
```

A new user then gets: *"This Forge server is not accepting new accounts right now.
Forge still works fully offline on this device, and you can turn on sync later."*

Re-open with `= true`.

---

## Your obligations, not just your levers

Hosting other people's notes makes you responsible for them. Before inviting users:

- [`PRIVACY.md`](../../PRIVACY.md) names you as the operator and states what you can
  technically see. Keep it true — if you change what the server stores, change that
  file in the same commit.
- Honour deletion requests. The `delete` above is the mechanism.
- Do not read synced content except to investigate a fault the user reported to you.
  Nothing in the schema stops you; that is exactly why it is written down.
- If you would rather not carry this at all, tell users to build from source against
  their own project — the app is fully functional with no backend configured.
