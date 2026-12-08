# Quiet background sync

## Distribution boundary

Both editions use `MacSyncCore` and the same per-Mac snapshot, version and delivery formats. `MacSyncDistribution` reads the sealed bundle's edition. The direct edition keeps its Homebrew command locations and LaunchAgent path. The Store edition selects bundled tools, holds explicit folder grants, uses container-private settings/status/workspace and registers its own signed executable as a background agent. No UI instance is created for `--background-agent`.

The registered agent restores bookmarks independently and invokes the existing watcher. A changed grant file requests an orderly observer restart; launchd reacquires scopes on the next launch with throttling. Each worker receives an immutable access manifest that describes its parent's active grants. The kernel remains the authority; metadata never grants access. Ordinary and encrypted source preflights refuse unavailable access instead of publishing an incomplete replacement. Managed service status distinguishes saved, approval-pending, disabled and failed states.

The Store runtime is source-pinned and linked to Apple system libraries. It includes notices and corresponding source. The main app and inherited children use different, minimal entitlement sets. [Distribution](distribution.md) and [submission](app-store-submission.md) describe migration, authentication and remaining external gates.

## Shared engine

Version 1.1 keeps the existing snapshot format and separates the worker's
lifetime from the desktop UI. The goal is low disturbance and bounded resource
use, not the shortest possible sync time.

## Process and data boundaries

```text
launchd schedule → short-lived mac-sync run → rsync / Git / inventory / age
                            ↓
               local status + SQLite + JSON history
                            ↓
                optional, read-mostly SwiftUI app
```

Use either the app-managed schedule or Homebrew service, not both. A global
service lock rejects duplicate workers. An operation lock prevents scheduled,
manual and app-started syncs from overlapping. The worker sets Darwin
background scheduling priority. New app-owned jobs also set Background,
Nice=10 and LowPriorityIO. The Homebrew service sets background priority and
Nice=10. Timed mode exits between runs. Opt-in watch mode keeps one idle FSEvents observer in the same CLI executable and starts the existing short-lived worker after coalesced changes. There is no polling UI process or helper per folder. See [sync and transfer](sync-and-transfer.md) for observer timing, provider adapters and delivery boundaries.

Opening the app reads local state without a remote health probe, Keychain
identity read, automatic repair or sync. A filesystem watcher coalesces status
changes over 500 ms; window activation also refreshes saved state. Only one
overview read and one pending replacement are allowed. Disk reads run off the
main thread. A user-requested sync or health action can use the network and
interactive credentials.

Incoming-review health uses `IncomingSyncEngine.hasPendingChanges`, a read-only, indexed lookup of at most one local ledger entry on the overview queue. A confirmed empty queue recovers only the recognised incoming-review warning in app memory. The existing status-directory observer detects journal creation/removal; a retained `LocalStateObservation` watches writes within an existing WAL, including commits while the writer remains open. It uses `O_EVTONLY | O_NOFOLLOW`, coalesces events over 500 ms and has no polling timer. It never watches the main database or SHM files that carry [SQLite's locks](https://www.sqlite.org/walformat.html). The existing bounded refresh queue and post-command read update the health list and Dock badge without a sync. Missing, unreadable or malformed evidence stays unresolved; cached healthy evidence is discarded on a failed read or destination change. Status files, history, occurrence identifiers, triage notes and dispositions are not rewritten. The model receives no extra capability or input.
Overview and health queues drain an autorelease pool after each work item;
folder reads also drain one per page. They do not rely on a global queue to
release Foundation's temporary objects.

The system menu-bar label is a static image, updated only on status changes. Do not put `TimelineView`, repeating animation or a frame timer in a `MenuBarExtra` label: its SwiftUI-to-AppKit image/layout path reproduced runaway allocation and main-loop starvation on macOS 27.0.1. Dashboard animation is separate and respects Reduce Motion.

Activity uses the shared status PID marker, not just a temporary-directory
path which may differ between Finder and launchd. A PID must identify a real
`mac-sync` worker. Stop rechecks that identity; invalid, reused or process-group
PIDs are not signalled.

## Read-only on-device diagnosis

Sync Health offers an explicit, on-demand diagnosis sheet. `IncomingSyncEngine.reviewInventory` opens an existing `SyncStateDatabase` with `SQLITE_OPEN_READONLY` and streams all review entries in a consistent read transaction. It creates no identity, directory, schema, configuration or sync/recovery operation, and does not change ledger permissions. Missing and malformed ledgers are not silently converted into zero counts. The normal pending-change list also uses the read-only open mode.

The UI combines the current review counts with a captured, already-loaded `SyncStatus`; the view labels the queue read time separately from the last recorded run. Neither a Git/network probe nor a Keychain lookup is part of this path. Raw messages, commands, outputs, paths, names and contents are excluded. A fixed catalog derives the explanations from typed flags, recognised reasons and condition codes. Unknown reasons remain unknown.

`OnDeviceDiagnosisService` uses only `FoundationModels.SystemLanguageModel.default` behind a macOS 26 availability check. It creates a fresh, tool-free session for each request, uses greedy guided generation with a bounded response, and permits one active generation across diagnosis sheets. The controller supports cancellation and a 30-second deadline. Older systems and unavailable models keep the deterministic evidence view; there is no remote model/provider or CLI fallback. No model is loaded by the background worker or normal status refresh.

The generated response contains only a copied result, optional counts and ordered finding identifiers. Validation rejects changed counts/result, omissions, duplicates and unknown identifiers. The UI renders trusted catalog text, never unvalidated model prose or actions. It cannot turn a generic deletion sentence, missing local path or unknown author into a new claim. There is no automatic resolution or durable AI transcript. Ordinary CI uses injected fake generators; an opt-in native test checks actual and synthetic deletion counts without touching a user's files.

`LocalDiagnosisEvidence.reviewState` distinguishes unknown, empty and pending review inventories. Unknown counts encode as explicit nulls, not zeros. Both the session boundary and native service bypass inference for unknown and empty queues, so optional-number generation cannot invent zeros and the model cannot invent tasks for a healthy queue. A read failure retains deterministic unknown evidence without modifying the ledger.

`LocalDiagnosisAdvice` is a pure, app-owned policy with no runner, callbacks, file access or model dependency. Its fixed-order steps derive from typed review counts, storage kind and saved status: preserve available versions, compare recorded conflicts, inspect recorded path/link items, separate deletion decisions, require user approval and describe verification after a separately authorised later sync. No file-review steps are emitted for an empty queue; recorded publish failures, missing publish evidence, recognised health conditions and unconfirmed cloud upload remain distinct. Advice is not part of the model response schema, is not reordered by it and stays visible on model failure. The UI contains only text, retry and close controls, not repair or sync buttons.

## Local operational repairs

The separate `LocalRepairAssistantView` retains the read-only diagnosis contract. `LocalRepairSession` accepts only `LocalRepairRuntime`, which exposes inspection and a three-case `LocalRepairAction` enum. The model receives only candidate IDs. A fresh native on-device session shares the one-request gate with diagnosis, has no tools and has a bounded 256-token response. The 30-second cooperative deadline and cancellation stop further effects. The entire response must be a permutation of the verified candidate set before any effect. Each action is re-inspected immediately before execution and verified after execution; no retries or repeated actions are allowed in a session. An empty candidate set skips inference. Model unavailability does not enable another provider or an unvalidated repair.

The production adapter reads bounded regular status files with no-follow/nonblocking descriptors, checks the recorded destination and rereads the status manifest to detect replacement. It does not call the general repository reload, history migration, Git status, network or Keychain checks. Worker inspection distinguishes the legacy `.running` PID marker from the persistent POSIX operation-lock file. The worker normally truncates the latter to zero bytes when it releases ownership. The UI queries its real kernel lock with `F_GETLK` on a read-only descriptor; it never acquires a lock, creates/removes a marker or changes its contents. Thus a normal empty unlocked file is idle, while an empty file held by another process is active. Stale PID text is not ownership. Malformed legacy markers, inaccessible metadata, replaced inodes and failed lock queries remain fail-closed. This UI-only reader must not be used inside the process that owns the operation lock: POSIX queries exclude the caller's own locks. The observer checks inode identity and its expected watched directory. Clearing finished activity does not invoke the normal completion path, and a late callback cannot finish a newer process. Only app memory and read-only monitoring handles change.

Sync approval is outside both model schema and executor. A native confirmation captures the destination, selection and operation nonce; the store rechecks the scope and worker state and consumes the nonce before calling the existing sync path. A changed scope rejects stale approval. Manual file review retains per-file decisions and cannot launch sync from the assistant. Settings remain manual. Automatic repairs never acknowledge conditions, enable jobs or write an audit log. Receipts are bounded, session-only UI state. Tests use fake runtimes for rejected plans, changing scope, active/unknown workers, deadlines, cancellation and failed verification; real local fixtures test bounded reads and replaced observers. Store-sandbox and older-macOS native-model qualification remain distribution limits, not claims of universal AI availability.

## Bounded work

| Path | Bound or policy |
| --- | --- |
| Ordinary file/archive comparisons | Two 64 KiB chunks; early mismatch exit |
| SHA-256 archive fingerprint | One 64 KiB chunk |
| Foundation read loops | Per-chunk autorelease pool; buffers do not accumulate until process exit |
| Structured rsync output | Complete lines streamed directly to the ledger; maximum pending line 256 KiB |
| Other subprocess output | 8 MiB per stream; overflow is an explicit non-success, never silent successful truncation |
| Command execution | Five-minute default; Git network commands two minutes, SSH verification 30 seconds |
| Pipe closure | Two seconds after child exit, then readers are cancelled |
| Run diagnostics | 100 warning/error messages, 2,000 characters each; 32 command diagnostics |
| Local SQLite | WAL, 1 MiB page-cache target; batched writes of 256 entries |
| History UI | 50 summaries; 200 details for the selected run |
| Legacy history migration | Stream entries; maximum entry 64 KiB, header/suffix 1 MiB; no whole-ledger read |
| Folder browser | 100 direct children per page; no recursive descendant scan |
| Activity view | Latest 50,000 bytes, coalesced updates; five recent app-started activity log files |
| Expensive inventory/encryption | At most daily for background runs; always checked by manual sync |
| Resource pressure | Defer for Low Power Mode, serious/critical thermal state or a memory-pressure warning |
| Background work budget | Check 15-minute budget and resource pressure between configured paths and inventory stages |

The worker does not stop a file copy halfway through on resource pressure.
Individual commands have deadlines. Filesystem copies are incremental, not a
transaction across all selected paths. A deferred run can leave unpublished
snapshot changes; rsync and Git make the next attempt incremental. Local source
files are published only to this Mac's canonical storage area. Normal sync does not compare or apply peer inventories. Published `sync-index.ndjson` retains only its format-1 ownership header: older receivers see no automatic import candidates after refreshing this snapshot. Local file versions remain in SQLite. Only explicitly queued Inbox deliveries can replace selected local files automatically; they check expected local hashes and retain Undo copies. Explicit copy, restore and conflicting-delivery decisions remain user-controlled. Legacy all-peer reviews are retired transactionally without changing files; their evidence remains in the local ledger and warning history stays intact.

The Git object ID already identifies a stored blob. It cannot establish that a
source file outside the repository is unchanged. rsync uses checksum comparison, including rapid same-size saves; Git uses its index/stat cache for snapshot changes. Exact checks stream bytes. The encrypted backup caches a streaming SHA-256 fingerprint of
the deterministic compressed plaintext so unchanged data need not be encrypted
again. No plain secret data or private identity is stored in the checkpoint.

## Offline and GitHub recovery

Scheduled work makes one attempt, then saves retry state in
`status/<machine>.background.json`. Transient failures back off from 15 minutes
to six hours. Authentication failures wait 12 hours and remain actionable.
The schedule determines the next opportunity to retry. A manual sync bypasses
this background checkpoint and makes up to three attempts. A successful manual
sync clears saved backoff and refreshes inventory/encryption timestamps, so
automatic work does not stay paused after explicit recovery.
Checkpoints are scoped to the machine and canonical data-repository path;
selecting another checkout cannot carry its backoff or inventory timestamps over.

Git disables terminal/Git Credential Manager prompts, uses low-speed limits and
bounded connection attempts. An HTTPS failure can use verified SSH on port 22,
then verified SSH through `ssh.github.com:443`. The fallback is per process:
`origin` and SSH host-key checks are not changed. A failed remote refresh stops
before snapshot copies. A failed push preserves local commits. The next run
can rebase pending commits over a peer update; conflicts from a rebase started
by Mac Sync are aborted back to the preserved state and reported. A pre-existing
user rebase is not aborted. There is no force push or reset.

The first two transient unavailable conditions remain in history without an
attention badge. Repeated failures become actionable. Authentication, changed
recipients, conflicts and invalid configuration are not hidden as normal offline
states.

## Encryption without unattended identity reads

The worker encrypts using the configured public recipient list. It does not
read a private Keychain identity or decrypt an existing archive. Before it can
replace an existing archive, its saved public-recipient manifest must match the
configuration. A changed or missing recipient manifest requires a reviewed
interactive sync. The new encrypted archive is staged on the destination
filesystem and renamed only after encryption succeeds. Pipelines fail if any
stage fails. Archive creation does not ignore unreadable inputs: a source-read
failure preserves the previous archive and is recorded as a local error, not a
GitHub outage. Temporary secret directories are mode 0700; temporary files are
mode 0600. Normal completion/error cleanup removes them. Abrupt process or
machine termination can leave private temporary directories for OS cleanup.

Interactive sync retains the previous decryption and recipient verification.
Changing recipients still needs that explicit verification. Existing schedules
which deliberately set `MAC_SYNC_SECRETS=0` remain disabled; saving a new
schedule uses public-recipient encryption.

## Compatibility and migration

`machines/<machine>/` and regular restore behaviour are unchanged. Each completed
run still exports compatible JSON. The local SQLite index stores summaries and
transfer entries separately; it is not tracked or synced. Legacy JSON is imported
once, streamed in bounded chunks. Invalid records stay on disk for diagnosis;
one malformed file does not hide valid runs. New exports are marked indexed
without reading them back. An interrupted index write can leave incomplete
entry rows, but these have no completed summary and are not shown as successful
runs. Portable JSON remains available to rebuild the index.

Snapshots now include file/byte totals in MACHINE.md. Older peer snapshots show
that totals are unavailable until their next sync, rather than triggering a
recursive UI scan. Browsing remains available.

The worker migrates only app-owned launch agents, keeps explicit environment
choices, uses stable Homebrew opt paths and removes the old UI-at-login job.
It does not change another service or start the UI. Resave a schedule for
immediate migration; otherwise the worker updates its plist on its next run.
Restart an existing Homebrew service after upgrading to reload its definition.
An old job pinned to an older Cellar binary cannot migrate itself to new code:
save Automatic sync once after upgrading such a schedule. This one-off
migration is explicit; opening the UI does not repair jobs or start work.

## Validation and remaining limits

Run `make ci`, `make sanitize-address`, `make sanitize-thread`, and:

```sh
bash Tools/diagnostics/run-memory-probe.sh
make menu-bar-memory-check
```

The probe uses production core APIs with synthetic 512 MiB file pairs, 64 MiB
command output, 500 history summaries/100,000 entries and 1,000 repeated page
reads. Its budgets are below 128 MiB peak RSS and less than 32 MiB growth after
warm-up. It does not read user files or exercise the entire SwiftUI process.

The menu-bar check requires a logged-in macOS desktop session. It compiles the production status label and dashboard animation into an isolated SwiftUI app, holds synthetic syncing state, and exercises idle, syncing and warning transitions for two minutes. A watchdog outside the main run loop fails on a three-second UI stall, a footprint above 512 MiB, growth above 32 MiB after ten seconds, or steady CPU above 25% of one core. It measures physical footprint, including compressed memory, rather than RSS alone. It opens no repository and starts no sync worker. To run a longer synthetic check, use `bash Tools/diagnostics/run-menu-bar-memory-probe.sh 600` (30–3,600 seconds).

The review found allocation amplification, not a proven ARC retain cycle or a
reproduction of the historical MBP crash. ASan/TSan do not prove long-term leak
freedom. A representative 48–72-hour desktop/worker soak, with parent and child
RSS and Instruments allocations, remains an elapsed-time acceptance check.
History and external service logs remain on disk; paging bounds memory, not
total disk use. Inventory and rsync/Git can still use CPU/I/O, at low priority.
