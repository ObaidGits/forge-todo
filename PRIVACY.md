# Privacy

Forge is local-first. Everything works with no account and no network, your data is
stored in an encrypted database on your own device, and Forge ships no analytics,
telemetry or crash reporting.

Cloud sync is **optional and off until you sign in**. This notice exists mainly to
tell you, plainly, what changes when you do turn it on.

---

## Who runs the sync server

**Read this part even if you skip the rest.**

The official Forge builds — the APK, AppImage and Windows installer on the
[Releases](https://github.com/ObaidGits/forge-todo/releases) page — are built with
one specific backend baked in: a [Supabase](https://supabase.com) project owned and
operated by **Obaidullah Zeeshan**, the author of Forge (contact channels are listed
in [`README.md`](README.md)).

That means: if you install an official build and sign in, your synced data is stored
in Obaidullah's database, on Supabase's infrastructure. You did not pick that
operator — installing the app picked it for you — so it needs saying out loud rather
than being implied by the phrase "your server operator".

**Consequences you should weigh before signing in:**

- **Sync is encrypted in transit (TLS) but not end-to-end encrypted.** The operator
  holds administrative access to the database, so the operator is *technically able*
  to read the content you sync: task titles, note text, goal names, habit records,
  and so on. This is the same trust model as most mainstream sync services, and it
  is stated in the app itself on the Account & sync screen.
- **Other users cannot read your data.** Isolation between accounts is enforced by
  the database (row-level security, ownership derived from the signed-in account),
  not by app code, and it is covered by an automated test that signs in as a second
  account and confirms it can neither read nor write the first account's rows.
- **If you would rather trust nobody**, you have two options that need no
  permission: don't enable sync (Forge is fully featured offline), or run your own
  backend from the open-source code — see
  [`docs/SUPABASE_SETUP.md`](docs/SUPABASE_SETUP.md). A self-built app points at
  your own project and the operator above has no access to it at all.

### The operator's commitments

For the shared deployment described above, the operator undertakes to:

- not read your synced content except where strictly necessary to investigate a
  fault **you** have reported, or where compelled by law;
- never sell, rent, or share your content or your e-mail address, and run no
  advertising or analytics against it;
- delete your account data on request, and honour Forge's own in-app deletion;
- keep this notice accurate — a change in what the server can see must land in the
  same change as the code.

These are commitments, not cryptographic guarantees. Where a guarantee is possible,
Forge prefers the guarantee: see attachments below.

---

## What is synced, and what never leaves your device

**Synced when you sign in** — the replicated entity types: tasks and subtasks,
notes, life areas and tags, goals and milestones, habits and their records, courses
and study sessions, planner records, focus sessions, fitness workouts and
measurements.

**Never synced, by contract** — these are classified local-only and are excluded
from replication:

- unsaved note drafts;
- encryption keys of every kind, including the database key and per-file attachment
  keys, and your app-lock PIN;
- attachment files and their local paths;
- private device settings (including the developer-options switch);
- caches, projections and diagnostics state.

**File attachments** sync on the same trust model as everything else, not a
stronger one. Each file is encrypted on your device and only the ciphertext is
uploaded — the server never decrypts it. But the key that opens the file travels
in the synced metadata, because that is what lets your *other* devices open it
without you setting and remembering a passphrase. The operator holds both halves
and is therefore able to decrypt an attachment, exactly as they are able to read a
task title.

This was a deliberate choice in favour of a feature that works with no setup. The
end-to-end alternative exists — re-wrapping each file key under a
passphrase-derived key — and would mean the operator could host files it cannot
read, at the cost of every user setting a passphrase plus keeping a recovery code,
and losing the cloud copy of their files if both are lost.

Anything queued on your device and not yet uploaded when you uninstall is lost with
the device key — sync only holds what actually reached the server.

---

## Account and operational data

Signing in necessarily creates some data that is not your content:

| Data | Why it exists |
| --- | --- |
| Your e-mail address and authentication identity | Supplied by your sign-in provider (e.g. Google); it is how the server knows which data is yours |
| Sign-in timestamps | Standard authentication records |
| Per-account usage counters — bytes stored, item count, uploads in the last hour | Fairness on a shared server: they enforce per-account limits so one account cannot exhaust the storage or bandwidth every other account depends on |
| Suspension state, if applied | See below |

Because the server is shared, per-account limits are enforced server-side. If an
account exceeds its storage, item or hourly-upload allowance, further **uploads** are
refused and the app tells you so in plain language; nothing is deleted and your local
data is untouched. An account used abusively may be **suspended**, which blocks
uploads only — a suspended account can still download its data, so suspension is
never a way to hold your data hostage. The operator may also close new sign-ups
without affecting existing accounts.

---

## Logs, diagnostics, and permissions

Logs and diagnostics use allowlisted structured metadata and redact content,
credentials, identifiers, paths and URIs. A diagnostics export requires preview and
consent and excludes your content by default. Restoration state and external routes
carry opaque IDs only — never note text, titles, tokens, file paths or search terms.

Technical error codes are hidden from ordinary screens unless you turn on
**Settings → Show technical details**, so a normal user never sees a raw diagnostic
string.

Forge requests permissions only at the point of use, explains what degrades if you
decline, and never blocks unrelated local work after a denial. File access uses
system pickers and scoped access; broad storage and accessibility-service
permissions are prohibited.

On Android, Forge deliberately opts **out** of Android Auto Backup and
device-to-device transfer (`allowBackup="false"`). The database is encrypted under a
key held in the Android Keystore, which cannot be backed up, so a restored database
would be permanently unreadable. Uninstalling on Android therefore erases the local
data for good — carry data across a reinstall with cloud sync or an encrypted backup
file instead.

---

## Changing your mind

- **Stop syncing** — sign out. You choose whether the local copy stays on the device.
- **Delete the server copy** — use the in-app remote deletion, or ask the operator.
- **Leave entirely** — export an encrypted backup file, then uninstall. The backup
  restores with no account.

Future privacy-affecting behaviour must update this notice and its tests in the same
change.
