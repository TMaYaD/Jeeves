# Architecture

A map of the system at 20,000 ft: the regions, and the roads between them. It is
not a reproduction of the codebase — for how anything works, read the code. This
tells you which code to open.

For what the words mean, see [CONTEXT.md](../CONTEXT.md). For why a decision went
the way it did, see [docs/adr/](adr/). For how it came to be, `git blame`, the PR
and the issue.

## The system in one page

Jeeves is an offline-first GTD app. A Flutter client owns the data and does all
the thinking; a Python server stores and forwards signed, opaque envelopes and
never interprets them.

Local writes land in an embedded SQLite store immediately and are replicated
between a user's devices by an append-only **op log** per Workspace
([ADR-0026](adr/0026-minimal-sync-server.md)). The network is never in the write
path. A device that has never seen the server is fully functional, and staying
that way is a correctness requirement rather than a nicety
([ADR-0040](adr/0040-local-durability-is-independent-of-sync.md)).

The fleet is one Android phone. macOS runs the app over the native store, kept
in Application Support, with notifications,
and syncs as Android does; CD
publishes its builds ([`RELEASES.md`](RELEASES.md#mac-builds)). Web compiles and
carries no storage adapter. Windows runs the app over the native store, kept in
AppData, syncing as Android does, with notifications and without location. An installed copy (MSIX) keeps that data in its package folder, and uninstalling removes it. A notification button on a closed Jeeves starts it, as
on the Mac, and a PC off for more than 5 minutes past a reminder's time misses it.
[`windows_toasts.dart`](../app/lib/services/windows_toasts.dart) holds the
identity that must not change and the record of what each notification is for.
Linux runs it too, kept in the XDG data folder, with notifications,
without location, and syncs as Android does. There Jeeves
[holds the schedule itself](../app/lib/services/running_app_notification_schedule.dart)
and [speaks to the desktop over D-Bus](../app/lib/services/linux_notification_client_io.dart).
In place of the ongoing Focus notification, a computer shows the running Sprint
in the menu bar, on the taskbar or in the tray, through
[`sprint_indicator_surface.dart`](../app/lib/services/sprint_indicator_surface.dart).

On Windows, a share to the installed app starts `jeeves.exe`, which queues it in
the app's own folder and exits before Flutter starts
([`share_activation.cpp`](../app/windows/share_target/share_activation.cpp)).

The Mac's Share extension (`app/macos/ShareExtension/`) queues what is shared in
`~/Library/Application Support/loonyb.in.jeeves.shared/`, and the app moves it
into its own folder for the same drain Android uses
([`SharedItemCollector.swift`](../app/macos/Runner/SharedItemCollector.swift)). It
is an ordinary folder that only those two programs are given sandbox access to,
not an App Group: these builds carry no Team ID, so macOS would refuse the
extension a group folder. A development build has its own folder. The app does
not trust what it finds there.

Linux has no share sheet
([the request for a portal](https://github.com/flatpak/xdg-desktop-portal/issues/12)
is open), so Jeeves takes what is dragged onto its window or opened with it. The
runner ([`shared_items.cc`](../app/linux/runner/shared_items.cc)) only keeps a
list, which Dart pulls. What becomes of an item is decided in
[`linux_shared_items.dart`](../app/lib/capture/linux_shared_items.dart), which
writes to the same queue for the same drain.

```text
jeeves/
├── app/          # Flutter client — the whole domain lives here
├── backend/      # FastAPI service — the minimal sync server, nothing else
├── spec/         # Frozen golden vectors, shared by both test suites
├── infra/        # Compose stack and the local developer environment
├── tools/        # Repo-level scripts
└── docs/         # This map, the design docs, and docs/adr/
```

## Standing principles

- **Flat and explicit** over deep abstraction. Group by feature, not by layer.
- **The client is the source of truth.** The server holds no domain schema, no
  domain routes, and no opinion about what an envelope contains.
- **Sync is not a correctness dependency.** Local durability stands alone; the
  server is never a recovery path.
- **Test real behaviour.** No mocks for system components. If a thing cannot be
  tested as it runs in production, redesign it — see [TESTING.md](TESTING.md).

## The client: the road from screen to store

Five layers, and a write crosses all of them in one direction.

| Layer | Directory | What lives here |
|---|---|---|
| Screens | `app/lib/screens/` | One directory per surface; routing in `router.dart` |
| Widgets | `app/lib/widgets/` | Shared components — the title bar, the ceremony shell, the action bars |
| Providers | `app/lib/providers/` | Riverpod state. The only thing screens talk to |
| Services | `app/lib/services/` | Multi-DAO orchestration that is not a single write |
| DAOs | `app/lib/database/daos/` | Every read and every write, in Drift |

A screen never touches a DAO: it holds no database and no DAO, and every read
and write goes through a provider. `app/test/screens/screen_dao_boundary_test.dart`
fails the build when one reaches for the other. A DAO's row types and its pure
static helpers are not data access — `ActionDao.isStoppedAtLimit` is a
predicate over a row the caller already holds, so a screen may call it and the
DAO is not changed for it. Providers hold state and are the seam tests drive.
Services exist only where an operation spans several DAOs and has to be
atomic — clarification is the standard example. Persisted domain types are the Drift row
classes generated from `app/lib/database/tables.dart`; `app/lib/models/` holds
hand-written enums and value classes with no code generation.

**Writes describe themselves.** Every DAO write runs inside a *capturing scope*
(`GtdDatabase.capturing`), which is one transaction and which hands the effect to
the capture seam so it can become an op. This is the single most important
invariant in the client: a domain write that escapes a capturing scope is a write
that never reaches another device.

**A write only counts if it landed.** A write against an Outcome or Capture
checks the subject inside its own transaction (`TodoDao.writeIfOutcomePresent`,
`CaptureDao.writeIfCapturePresent`) and reports whether it ran. Surfaces do not
latch "subject missing" themselves: a focus-loss save, a dispose flush, a
debounce timer or a sheet opened before the delete simply finds nothing to write
to.

**A link names a Tag that exists.** A write that links an Outcome to a Tag
checks the Tag inside its own transaction (`TagDao.assignTag`), so a Tag deleted
since the user picked it leaves nothing behind: no junction row, and no op for a
peer to receive. A link to a Tag that is not there describes nothing, so there
is nothing to write and nothing to send.

**Reads are streams.** Surfaces watch Drift queries and rebuild when the tables
they name change. A write that mutates a table its own query does not name must
notify explicitly, or the surface will not refresh.

**The arrival path never opens the store.** The OS watches the Places the user
asked to hear about (`GeofenceRegistrar`); while Jeeves is closed the background
code reads the device-local arrival snapshot the foreground app keeps. The OS
can drop a geofence of its own accord and does not say so, so the app makes the
geofences again each time it comes back.

## Two stores

Every device holds two SQLite files, deliberately not one.

- **`jeeves_domain.sqlite`** — the domain read model, over `sqlite_async`. This
  is what the app reads. It is *derived*: a device can throw it away and
  reproject it from its own merge state. It also holds the `pending_changes`
  outbox that hands a write to the sync host.
- **`jeeves_sync.sqlite`** — merge state, the host's change sequence and plugin
  cursors, and the op log, the outbox, the quarantine, the integrity alarms and
  the control chain, over Drift's native executor on a background isolate so
  reducing a page of ops never competes for frames. This is the record. It is not
  disposable, and nothing may treat it as if it were.

Two files rather than two schemas in one file, so that an operation whose whole
premise is that the read model can be discarded cannot take the evidence with it.

**A store written by a newer build is never opened.** Each file carries its
schema version, and a build that meets a higher one opens neither store and
changes nothing in either — it says the data belongs to a newer Jeeves instead.

## The sync spine

`app/lib/sync/` is the largest region in the client and has its own map:
**[SYNC.md](SYNC.md)**. In outline:

Ops are signed, per-author-chained envelopes appended to a per-Workspace log. A
**reducer** merges them field-by-field under a per-field clock, so replaying a log
from zero yields byte-identical state to a device that was online throughout —
every non-LWW merge strategy must therefore be a join-semilattice
([ADR-0030](adr/0030-merge-strategies-must-be-join-semilattices.md)). Membership
and key facts are themselves signed ops, chained to a passphrase-escrowed root
([ADR-0028](adr/0028-signed-control-plane-in-the-log.md)).

**Syncing starts at enrolment**, not at launch
([ADR-0034](adr/0034-sync-starts-at-enrolment.md)). Enrolment is opt-in and no
code path routes a user into it. Until the enrolment question is answered the
capture seam *buffers*, so a write on the first turn of a cold start is never
lost to the async chain — a decision disposes of a buffered op, never launch
timing.

**The sync host** (`app/lib/sync/host/`, [design](proposals/sync-plugins.md)) owns
merge state, the merge core, the projector and the reconciler, on every device,
enrolled or not. A write commits together with a clocked change in
`pending_changes`; the host drains that into merge state and a durable change
sequence and hands changes to plugins, each resumed from a cursor the host stores.
The op-log client reaches the host through a temporary bridge until it becomes a
plugin.

**The vault** (`app/lib/sync/vault/`) is the first plugin to run in production. It
carries the merged state to a folder of Markdown pages the person owns, reads and
edits, and brings back what they changed by hand. It is a carrier like any other —
it never decides a field's value — and its medium is a folder, so it needs no
server and no account. A page is a pure function of merged state, and the clocks
that order its fields ride in one machine-written block at the end of the page
([ADR-0051](adr/0051-vault-pages-keep-field-clocks-in-one-end-block.md)). Shape in
[SYNC.md](SYNC.md#the-vault-a-folder-of-markdown-pages).

**Folder sync** (`app/lib/sync/folder/`) is the second: a signed-out device appends
signed ops to its own files in a folder a file syncer carries, and reads the files of
the devices it has paired with. One writer per file, no server. Design, alarms and
the manual Android check: [FOLDER_SYNC.md](FOLDER_SYNC.md).

Four pieces carry the domain across the spine, and the split between the last two
is load-bearing: the **capture seam** turns writes into ops; the **codecs** name
the synced columns and the one canonical value encoding; the **projector** turns
reduced state into rows and *authors nothing*; the **reconciler** takes the
convergence decisions the projector must not, because they have to reach peers
and so must author ops.

`spec/sync/` holds frozen golden vectors that both suites assert byte-equality
against. Regenerating them is a protocol change, not a chore.

## The server

`backend/` is the minimal sync server and nothing else: `app/auth`, `app/sync`,
`app/health`. It appends and serves opaque envelopes, indexes who exists and who
holds which grant, and stores passphrase-wrapped key material it can never open.

It reads the fixed-size envelope header for its index columns and its
content-blind authorization, and never a content body — with two deliberate,
permanently-plaintext exceptions where the server has to *act* on the payload:
control ops, so membership can be checked before it is materialised, and prune
ops, whose enumeration is transport positions and hashes the server already
holds.

Two credentials, resolved at one site: a **user** credential for account-level
routes, and a **member-scoped** token — issued only against a signature over a
device key — for everything Workspace-scoped, sockets included. Neither is
accepted where the other belongs, refresh tokens included, so a device cannot
launder its member token into a session that reaches the escrow.

Stack: FastAPI on `uvicorn`, SQLAlchemy with `asyncpg`, Alembic, Pydantic, Redis
for nonces and rate-limit counters. No task queue and no background workers.
Deployment is one Dokku app whose release phase runs Alembic; a failed migration
aborts the deploy. Conventions in [BACKEND_GUIDELINES.md](BACKEND_GUIDELINES.md).

## Ceremonies

Daily Planning, Focus execution, Evening Shutdown and the Weekly Review are one
shape, not four features. A **Ceremony** is a stepped performance with a
lifecycle — not-started, in-progress, terminated as either completed or
abandoned — driven by a shared wizard shell in `app/lib/widgets/ceremony/`, with
one provider per ceremony holding its state. The Nudge, Trigger and Cadence machinery is mapped in [CEREMONIES.md](CEREMONIES.md).

A **Ritual** is a Ceremony with a cadence overlay: a Trigger decides when its
**Nudge** surfaces. One hygiene rule is centralised at the Nudge level rather
than duplicated into each Trigger — while a performance of a Ritual is in
progress, none of its Nudges surface.

Sessions change state only by explicit user action and never auto-close
([ADR-0020](adr/0020-sessions-never-auto-close-anchor-day-attribution.md)); the
Plan is a commitment and never auto-grows
([ADR-0002](adr/0002-plan-as-commitment-not-auto-growing.md)). Both are why the
review step can be trusted to be the only thing that resolves a day.

The vocabulary — Capture, Outcome, Action, Plan, Disposition, Settled — is
defined in [CONTEXT.md](../CONTEXT.md) and is not repeated here.

## Extension seams

The places designed to be extended, and the contract each one carries.

| Seam | Where | Contract |
|---|---|---|
| Platform I/O | `*_stub.dart` / `*_io.dart` / `*_web.dart` + conditional export | Any file, process or native call. Never an `if (kIsWeb)` branch in provider or service code |
| Auth provider | `app/lib/auth/` | An abstract interface with compile-time mode selection; adding one means implementing the interface, not editing callers |
| Collection | `app/lib/sync/collection_codecs.dart` | A synced table names its columns and value encoding in one place |
| Merge strategy | `app/lib/sync/merge_strategy.dart` | A per-key registry; every non-LWW entry must be a join-semilattice |
| Platform features | `app/lib/services/platform_features.dart` | One place says whether this platform has notifications or a location, on only where it is named, read from `defaultTargetPlatform` so a headless test can act as a Mac |
| Calendar reader | `app/lib/services/calendar/` | A read-only `CalendarSource`: `CalendarPlugin.kt` on Android, Evolution Data Server over D-Bus on Linux, nothing on web or Windows, in-memory in the harness. Events are never stored, synced or logged |
| Device key store | `app/lib/sync/` | Keychain/Keystore in production (a Mac uses the login Keychain: [`mac_keychain.dart`](../app/lib/services/mac_keychain.dart) says why; Windows, one DPAPI-encrypted file; Linux, the Secret Service: [`linux_keyring.dart`](../app/lib/services/linux_keyring.dart)), in-memory in the harness — the same closures run in both |
| Vault folder | `app/lib/sync/vault/vault_folder.dart` | One port — list, read, write-and-rename, remove — with a `dart:io` implementation, an Android document-tree one over the shared `jeeves/folder` channel, a Mac one over a security-scoped bookmark, and a web stub; the plugin never touches a path itself. Folder sync's `SegmentFolder` is reached the same three ways |

The platform-adapter rule is the one most easily broken by accident: three files
per adapter, and the entry point picks the implementation by conditional export.
The two store openers and the emulator detector are the current adapters; both
stores stub out on web and throw, which is honest rather than a gap.

## Where to go next

| Question | Document |
|---|---|
| What does this word mean? | [CONTEXT.md](../CONTEXT.md) |
| How does sync work in detail? | [SYNC.md](SYNC.md) |
| How do Nudges and Rituals fire? | [CEREMONIES.md](CEREMONIES.md) |
| Why is it like this? | [docs/adr/](adr/) |
| What are we building, and why that? | [REQUIREMENTS.md](REQUIREMENTS.md) |
| What should it look like? | [DESIGN.md](DESIGN.md) |
| How is it tested, and what bites? | [TESTING.md](TESTING.md) |
| How does another Android app push a Capture in? | [PUSH_CAPTURE.md](PUSH_CAPTURE.md) |
| Server conventions and deployment | [BACKEND_GUIDELINES.md](BACKEND_GUIDELINES.md) |
| What surprised a previous agent? | [NOTES.md](../NOTES.md) |
