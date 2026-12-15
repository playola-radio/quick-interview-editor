# 001-tape-queue-and-auto-download — Implementation plan

The design files beside this plan are the truth; this plan only says how to build them.

Five PRs to `main`, each leaving the app building, tested and shippable. PRs 1 and 2
are independent groundwork (file format, server/client layer); PR 3 builds the whole
queue engine as a fully tested model with no UI; PR 4 bridges opened sourcetapes into
the existing document window; PR 5 mounts the window, menus and Settings toggle and
retires the Welcome page. Decisions made while planning: (a) `ProjectPackage.decode`
currently treats any v3+ project with a missing mastering run as corrupt — under v4
every project writes v4, so PR 1 changes the corrupt-manifest rule to one that
survives a v4 re-save: corrupt when the mastering run is present but undecodable, OR
when it is absent while the package's `mastering/` directory still holds media files
(v3 with no run at all also stays corrupt, since v3 always wrote one); (b) the
`new → inProgress` update fires when the project window opens (after any needed
download), not after transcription finishes, so Playola reflects progress
immediately; (c) the first save of a queue-opened project is a programmatic Save As
to the managed location (no stub file is written before transcription, preserving the
package format's invariants; no save panel is shown), and the managed path is
computed — and atomically claimed in the tape index — at save time, not open time,
so two same-named tapes transcribing at once can't end up on one path; (d) the queue window becomes the app's launch window (it
carries the signed-out state, per the design) and the document scene stops opening an
untitled window at launch; (e) a cold offline launch leaves the session signed-in
with no loaded user — the session model gains a retry that coalesces with the
in-flight restore and reports its outcome, so the queue shows the offline banner
("not checked yet") instead of a stuck spinner; (f) a window registry keyed by
environment + sourcetape id prevents the same tape opening twice while the first
window is still transcribing (the system's by-URL dedup only works once a file
exists); (g) the document-window handoff is a two-case launch request — sourcetape,
or a locally picked audio file — so the queue's "Import Local Audio File…" opens a
file chooser and starts the import in one step; (h) the save indicator gains the
failed state the design draws (today it is only Saving…/Saved). Each PR that adds,
removes or renames Swift files runs `make -C QuickInterviewEditor generate` and
commits the `.xcodeproj`; PR 5 adds the `changelog.d/` fragment. The repo's demo is
the `ScreenRenders` fixture harness (`factory/DEMO.md`), so no outside service is
called: PRs 4 and 5 add render cases driven by new `SourceTape`/queue fixtures.

| PR | Title | Depends on | Hard |
|---|---|---|---|
| 1 | chore: let saved projects remember the Playola sourcetape they came from | — | no |
| 2 | chore: add the Playola server calls and the file downloader that sourcetapes need | — | yes |
| 3 | chore: build the sourcetape queue's behind-the-scenes engine, fully tested, without UI | 1, 2 | yes |
| 4 | feature: projects opened from a sourcetape name themselves, save automatically, and gain a Mark Finished button | 1, 3 | yes |
| 5 | feature: a Sourcetapes window lists your assigned tapes, downloads new ones, and keeps Playola up to date | 3, 4 | no |

## PR 1 — chore: let saved projects remember the Playola sourcetape they came from

Groundwork with no visible change: the project file format moves to schema v4 with an
optional link back to the Playola sourcetape it came from, and a small on-disk index
maps sourcetapes to their downloaded audio and project file. Existing local projects
keep working exactly as before.

**Changes**

- `Models/PlayolaTapeLink.swift` (new): `PlayolaTapeLink` (`environment`, `stationId`, `sourceTapeId`, `stationName`, `sourceTapeName`), `Codable`, `Equatable`, `Sendable`, per `ModelChanges.md`. (No reserved `clipUploads` key — slice 002 adds its upload records with its own bump to v5, so an 001 build refuses a 002 file instead of erasing its records; see `ModelChanges.md`.)
- `Models/ProjectFile.swift`: `currentSchemaVersion = 4`, `maximumReadableSchemaVersion = 4`; add `playolaLink: PlayolaTapeLink?`; every save writes v4.
- `changelog.d/sourcetape-project-format.md` (new): a `### Changes` bullet noting projects now save in a newer format that older app versions can't open (they show the friendly unsupported-version message) — the format bump alone is user-visible even before the queue ships.
- `Core/ProjectPackage.swift`: change `decode(_:)`'s corrupt-manifest rule so it survives v4 re-saves: `masteringManifestCorrupt` is true when the `masteringRun` key is present but fails to decode, OR when `schemaVersion == 3` and `masteringRun == nil` (v3 always wrote a run), OR when `schemaVersion >= 4`, `masteringRun == nil`, and the package's `mastering/` directory contains regular files. A clean v4 project with no mastering run and no `mastering/` media decodes with `masteringManifestCorrupt == false` — which means a v3 corrupt-manifest project with no `mastering/` media intentionally heals to clean on its first v4 re-save: with no media there is nothing to preserve, so the flag (whose only job is protecting media and warning about it) has nothing left to say. `encode`/`rewriteMetadata` keep preserving `mastering/` media for corrupt-manifest projects, so the flag re-derives correctly on every reopen. Add `ProjectPackage.readPlayolaLink(at:)` for a lightweight read of `project.json` inside a `.pie` without loading audio.
- `Models/TapeIndex.swift` (new): `TapeIndexKey` (`environment` + `sourceTapeId`), `TapeIndexEntry` (`stationId`, `audioPath` relative to Application Support, `downloadedAt`, `piePath`), `ResolvedTapeIndexEntry` (entry plus on-disk-verified audio/pie URLs and the `.pie` modification date), per the `tape-index.json` schema in `ModelChanges.md`.
- `Core/TapeIndexStoreClient.swift` (new): dependency client over `tape-index.json` in `Application Support/Playola Interview Editor/` — `loadAll`, `entry`, `recordDownload` (merges `audioPath`/`downloadedAt` into an existing entry, preserving its `piePath`), `recordPiePath`, `audioDestination` (under `Playola Sourcetapes/<environment>/<sourceTapeId>.<ext>`, so the same tape id on two servers never shares a file), `managedPieURL` (under `Playola Projects/<tape name>.pie`, disambiguating name collisions against paths already on disk, paths persisted in the index, and an in-memory actor-isolated set of reserved-but-unsaved paths, then reserving the chosen path in that set within the same actor-serialised call — two same-named tapes saving at once therefore get distinct paths; nothing is persisted here: `recordPiePath` persists the path and clears the reservation after the save succeeds, and `releaseManagedPieURL` clears it on a failed save so the index never holds a path with no file and the clean filename is freed), `readPlayolaLink`. Live value is an actor serialising read-modify-write with atomic writes; file existence is re-checked on every read without erasing a pointer whose target is missing. Test value is an in-memory variant mirroring `PlayolaTokenStore.inMemory()`.
- `make -C QuickInterviewEditor generate`; commit the `.xcodeproj`.

**Tests**

- v1/v2/v3 packages still decode (existing fixtures), and a saved file re-reads as v4.
- v4 round-trips with and without `playolaLink`.
- v4 with no mastering run and no `mastering/` media decodes with `masteringManifestCorrupt == false`.
- v3 with a nil run, and v3/v4 with a corrupt mastering manifest, still flag `masteringManifestCorrupt == true` and preserve `mastering/` media; the existing `malformedMasteringManifestIsNotSilentlyDropped` and `freshTreeSaveAfterCorruptManifestOpenPreservesIntactMasteringMedia` tests stay green.
- A corrupt-manifest project with `mastering/` media, opened, re-saved as v4, reopened and re-saved again still flags corrupt and still preserves its `mastering/` media (the full cycle); a v3 nil-run project with no `mastering/` media re-saved as v4 reopens clean.
- Schema 5 throws `unsupportedSchema(5)`.
- Tape index: save/reload round-trip; entries are isolated per environment; a deleted or moved `.pie` resolves `resolvedPieURL == nil` while keeping the audio URL; deleted audio resolves `resolvedAudioURL == nil`; concurrent `recordDownload` calls don't clobber each other; `recordDownload` after `recordPiePath` preserves `piePath` (a re-download never drops the project link); the same tape id on two environments resolves two distinct audio destinations; managed-name sanitisation and collision disambiguation, including two concurrent `managedPieURL` calls for same-named tapes returning distinct paths; `managedPieURL` persists nothing to the index, `recordPiePath` clears the reservation, and `releaseManagedPieURL` after a failed save frees the reserved filename for the next call; `readPlayolaLink` on a valid package, a package without a link, and a missing path.

**Screenshots it must match**

- none

**"Done when" items it delivers**

- none

## PR 2 — chore: add the Playola server calls and the file downloader that sourcetapes need

Pure client/session layer with no visible change: the Playola API client learns to
list a user's sourcetapes (paged) and update a sourcetape's status, and a new
downloader streams large audio files to disk safely. The session model learns to
recover from launching offline.

**Changes**

- `Models/PlayolaAccount.swift`: `PlayolaUser` gains `id: String` (per `ApiContract.md`).
- `Models/SourceTape.swift` (new): `SourceTape` (`id`, `stationId`, `name`, `durationMS`, `status`, `editorId`, `previewUrl`, `downloadUrl`, `createdAt`, `updatedAt`, optional `station`, optional `submissionCounts`), `SourceTapeStatus` (`new`, `inProgress`, `processingCompleted`), `SourceTapeStation`, `SubmissionCounts` — all `Codable`, `Equatable`, `Sendable`, matching the JSON in `ApiContract.md`.
- `Core/PlayolaAPIClient.swift`: a `conflict` error case for HTTP 409; a JSON decoder accepting ISO-8601 dates with and without fractional seconds; request builders and client closures `userSourceTapes(environment:token:userId:limit:offset:)` (`GET v1/users/<id>/source-tapes?includeStation=true&includeSubmissionCounts=true&limit=&offset=`) and `updateSourceTapeStatus(environment:token:stationId:sourceTapeId:status:)` (`PUT v1/stations/<id>/source-tapes/<id>` with `{"status": …}`); a paging helper that fetches pages until a short page returns, deduplicating by tape id in first-seen order.
- `Core/PlayolaTokenStore.swift`: `deleteIfMatching` returns whether it deleted the matching token.
- `Views/Pages/PlayolaSession/PlayolaSessionModel.swift`: `handleUnauthorized(token:environment:)` signs out as rejected only when the environment matches the current account's, the account is currently signed in, and the matching token was actually deleted — a stale token's 401 never signs out a newer session; `retryLoadCurrentUserIfNeeded()` coalesces with any in-flight restore/user load, re-fetches `/v1/users/me` when signed in with no loaded user, signs out on 401, and returns/throws its outcome so callers can tell "failed offline" from "still loading". The session model stays the only writer of the shared account state.
- `Core/TapeDownloadClient.swift` + `Core/LiveTapeDownloader.swift` (new): download client mirroring `LiveModelDownloader` — streams to a `.staging/<UUID>.part` file on the same volume, rejects non-2xx before moving (mapping S3 403 to an expired-URL error), commits atomically (replace when re-downloading, move when new), yields progress events coalesced to whole-percent or 100 ms steps plus a final completed event, reports the volume's free space, and sweeps stale staging files with an age guard.
- `Core/AppLifecycleClient.swift` (new): a `didBecomeActive` async stream over the app's did-become-active notification, test value injectable.
- `Views/Pages/AppLaunch/AppLaunchModel.swift`: invoke the staging sweep once at launch through the `TapeDownloadClient` dependency, whose test value makes it a no-op so unit tests never touch Application Support.
- `State/PlayolaAccountKeys.swift`: shared app-storage key `autoDownloadNewSourcetapes`, default `true`.
- `make -C QuickInterviewEditor generate`; commit the `.xcodeproj`.

**Tests**

- `PlayolaUser` decodes `id`; `SourceTape` decodes the contract JSON including fractional-second dates and absent `station`/`submissionCounts`.
- Both new requests build the right URL, method, headers, query and body; 409 maps to the conflict error.
- Paging: three pages of 25 then a short page yields all tapes exactly once, including one only on the last page; a tape duplicated by offset drift between pages appears once.
- Session: `handleUnauthorized` deletes only the matching token and signs out as rejected; a stale token's 401 leaves a newer sign-in (different token or environment) fully intact; the offline-launch retry coalesces with an in-flight restore, loads the user when the network returns, reports failure when offline, and signs out on 401.
- Downloader: stages then commits atomically; a failed re-download leaves the prior audio intact; S3 403 throws expired-URL without committing the error body as audio; cancellation removes the staging file; the sweep removes only stale staging files.

**Screenshots it must match**

- none

**"Done when" items it delivers**

- none

## PR 3 — chore: build the sourcetape queue's behind-the-scenes engine, fully tested, without UI

The complete queue brain as one observable model plus a document-opening client,
exercised end to end by tests but not yet mounted in any window. Everything the queue
window will show — buckets, refreshes, downloads, status changes, sign-in states,
failure states — exists and is verified here.

**Changes**

- `Core/SourcetapeDocumentClient.swift` (new): `DocumentLaunchRequest` — two cases, `sourcetape(SourcetapeLaunchRequest)` (`link`, `audioURL`, `targetPieURL` computed later at save time — the request carries the link and audio only) and `localAudio(URL)`; `SourcetapeDocumentClient` with `focusOpenWindow` (brings an already-open tape's window forward), `openProject` (opens an existing `.pie` via the system document controller), `openNewSourcetape` and `importLocalAudio` (the latter shows a file chooser filtered to audio, then opens a new document window pre-seeded with the picked file via the same handoff), `openLocalProject` (standard open panel for `.pie` files); live value backed by `SourcetapeWindowRegistry`: its open-window list is main-actor and holds one registration token per hosting view (each token storing its `NSWindow` and `TapeIndexKey` — not a 1-to-1 key map, so a Finder-duplicated copy open beside the primary gives two live registrations, `focusOpenWindow` brings forward the first registration matching the key, `FileMenuSurgery` recognises a window when any live registration matches it, and unregistering removes only the caller's own token, so a stale `onDisappear` during `File ▸ Revert To`'s view replacement never evicts the replacement's entry); the single-slot launch handoff is `nonisolated` behind a `Mutex` (the pattern `ProjectDocument.latest` already uses) with a `nonisolated` `consumeLaunchRequest()`, because the document scene's new-document closure that consumes it is `nonisolated @Sendable` under this target's Swift 6 mode; test value unimplemented.
- `Views/Pages/SourcetapeQueue/SourcetapeQueueModel.swift` (new): the `@Observable` queue model —
- - Two lifecycles, because launch/foreground refreshes are app-level while only the timer is window-level (Design decision 8): `start()` runs once at app launch (first load, the `AppLifecycleClient` foreground stream, and observation of the shared account and auto-download toggle — so sign-out or a server switch cancels downloads even with the queue window closed, and Mark Finished in a project window works when the queue window was never opened); `windowOpened()`/`windowClosed()` only start and stop the 60-second timer and refresh on reopen.
- - ACTIVE (`new` + `inProgress`) and FINISHED (`processingCompleted`) bucketing; both sections collapsible; FINISHED collapsed by default with a count and a search field; selection clears (or moves off) a row that collapse or search hides.
- - Sign-in states carried over from the Welcome page before it retires in PR 5: signed-out copy and Sign In action, the waiting state (progress text + Cancel that aborts the browser flow), the failed state (error notice + Try Again), and the rejected-by-Playola warning — all as model state/computed text, delegating to `PlayolaSessionModel`.
- - Refresh on launch, foreground (via `AppLifecycleClient`), manual, and a 60-second clock-dependency timer that runs only while the queue window is open and doubles as the offline retry; concurrent triggers coalesce into one fetch.
- - Offline: a warm failure shows the banner over the last stale in-memory list with its last-checked time and a Try Again button; a cold offline launch (nothing fetched yet — detected via the session's reported retry outcome) exits loading into the banner with "not checked yet" wording over an empty list, never the first-load spinner and never "Nothing to do"; removed-on-Playola reconciliation never runs against a failed fetch.
- - Auto-download of `new` tapes honouring the shared toggle, capped at two concurrent downloads with a waiting queue user actions jump; queued rows read "Waiting to download", or "Waiting for a connection" while offline; download tasks are owned by the model, so closing the queue window never cancels them (reopening refreshes the list).
- - Per-row progress consumed asynchronously on the main actor with a per-attempt token so a late event never overwrites newer state; open-implies-download, with a per-tape pending-open flag so repeated Open clicks while a tape is still downloading coalesce into one window open and one `inProgress` update; expired-URL single retry coalesced onto one fresh list fetch; low-disk pause under 5 GB with Try Again.
- - Opening a tape re-reads its tape-index entry from the store first (the project window records the `.pie` path there after its first save, and Finder deletes happen behind the queue's back): a verified `.pie` opens the saved project, otherwise downloaded audio starts a fresh import — never a stale in-memory copy of the entry.
- - Re-download From Playola…: re-fetches the tape's fresh URL, jumps the queue, checks disk space, atomically replaces the audio and updates the tape index without touching any existing `.pie`; disabled while the tape is removed, offline, or already downloading.
- - Status updates (`new → inProgress` on open, Mark Finished, Move Back to Active): optimistic row move with rollback and an error surface on a network/5xx failure; a 401 routes through `session.handleUnauthorized(token:environment:)` exactly like a list fetch; 409 maps to the removed state and triggers a refresh; the `200` response (which carries no `station`/`submissionCounts` includes, per `ApiContract.md`) is merged into the existing row so the station name never blanks; an overlapping list fetch never rolls back an in-flight status change.
- - A generation guard so sign-out or environment switches cancel in-flight work and drop stale responses.
- - Removed-on-Playola reconciliation: a tape missing from a successful list (or answered 409) shows "Removed from Playola · your edits are kept" only when a local `.pie` exists on disk — there must actually be edits to keep; a tape with no `.pie` (never opened, downloaded or not) drops from the list instead — cancelling any in-flight or queued download for its key and clearing its pending-open flag, so a dropped tape never writes an orphaned audio file or opens a window — and a 409 on such a tape surfaces "This sourcetape was removed on Playola" and refreshes. A download that fails (after its single retry) also clears the tape's pending-open flag. Names fall back to the `.pie` link; absent duration/date are omitted, never placeholders. On a removed row, Mark Finished / Move Back to Active are disabled everywhere (bottom bar and context menu) and Open stays enabled only because the `.pie` exists.
- - All row/banner/bottom-bar display text as computed properties; bottom-bar Mark Finished/Open hidden while signed out or loading and disabled with no selection; context-menu enable rules (retry only after a failure — the inline row button reads "Retry", the context-menu item "Retry Download", per the screenshots; Mark Finished reads Move Back to Active for a finished tape).
- `make -C QuickInterviewEditor generate`; commit the `.xcodeproj`.

**Tests**

- ll in `SourcetapeQueueModelTests` with `expectNoDifference`, a test clock, and no `Task.sleep`.)
- 
- Signed-out, waiting (with Cancel), sign-in-failed (Try Again), rejected-by-Playola, restoring, first-load, empty, populated states expose the right flags and text; ACTIVE/FINISHED bucketing follows server status.
- With 26+ tapes the model fetches pages until a short page and the oldest tape appears.
- Auto-download on: `new` tapes enqueue, respect the two-download cap, emit progress, record in the tape index, and read "New · ready to open" when done.
- Auto-download off: banner shown, nothing starts on its own, per-row Download works, Open on a not-downloaded tape downloads then opens, and re-enabling the toggle starts waiting downloads.
- Expired URL: one fresh-list retry succeeds; a second 403 lands in the failed state with the Retry button (context menu: Retry Download); a tape that vanished during retry follows the removed rule.
- Re-download From Playola…: success replaces the audio and updates the index without touching the `.pie`; failure preserves the prior audio; disabled while removed, offline or downloading.
- Low disk: downloads pause with the threshold and free-space text, queued rows read "Paused · not enough disk space", and Try Again resumes only once space is freed.
- Refresh triggers: launch (`start()`), foreground, manual, and the 60-second tick (only between `windowOpened()` and `windowClosed()`; closing never cancels an active download and reopening refreshes); a foreground refresh fires with the queue window closed; concurrent triggers coalesce into one fetch; an environment switch or sign-out cancels downloads and drops stale results even while the window is closed.
- Cold offline launch (no prior list): retries the user load, shows the "not checked yet" banner over an empty list — not the spinner, not "Nothing to do" — and no index entry is marked removed; recovery on the next tick after the network returns.
- Warm offline (stale list in memory): banner over the stale list, queued rows read "Waiting for a connection", Try Again refreshes; 401 signs out.
- Status updates: opening a `new` tape sends `inProgress` once the window opens (never if the download failed); Mark Finished moves the row to FINISHED and Move Back to Active reverses it; a network/5xx failure rolls the row back and surfaces an error; a 401 on a status PUT routes through `handleUnauthorized`; 409 marks the row removed and refreshes; a PUT response with `station: nil` keeps the row's station name; an overlapping list fetch never rolls back an in-flight status change.
- Removed on Playola: a tape with a local `.pie` shows "Removed from Playola · your edits are kept" with link-fallback names, still opens, and disables Mark Finished / Move Back to Active; a tape with no `.pie` — never opened, whether or not its audio downloaded, including one seen earlier this session — produces no removed row, and dropping it cancels its in-flight download and clears its pending-open flag; a failed download (post-retry) clears pending-open; a 409 on a no-`.pie` tape surfaces the removed error and the refresh drops it.
- Opening a tape re-reads the index: after the project window records a `.pie` (no server refresh in between), Open reopens that `.pie` rather than re-importing; a `.pie` deleted in Finder behind the queue's back falls back to the downloaded audio.
- FINISHED and ACTIVE expand/collapse; search filters; selection clears when its row is hidden; context-menu enable/disable rules.
- Same tape opened twice: the second Open focuses the existing window instead of opening a duplicate, including while the first is still transcribing; two Open clicks while the tape is still downloading produce one window and one `inProgress` update.

**Screenshots it must match**

- none

**"Done when" items it delivers**

- none

## PR 4 — feature: projects opened from a sourcetape name themselves, save automatically, and gain a Mark Finished button

A project window opened for a sourcetape imports the downloaded audio through the
normal transcription pipeline, titles itself with the tape's name, saves itself to
the managed location with no save panel, and shows Mark Finished in its title bar.
The save indicator learns to say "Couldn't save". Local projects are untouched.

**Changes**

- `Documents/ProjectDocument.swift`: add `nonisolated init(launchRequest: DocumentLaunchRequest?)` storing into a `nonisolated let` (the new-document closure it's called from is `nonisolated @Sendable`), keeping the existing `nonisolated init()` (no request) so File ▸ New and existing tests are untouched; `localAudio` starts the normal import immediately, `sourcetape` additionally carries the link.
- `QuickInterviewEditorApp.swift`: the `DocumentGroup(newDocument:)` closure consumes the registry's nonisolated single-slot handoff — `ProjectDocument(launchRequest: SourcetapeWindowRegistry.consumeLaunchRequest())` — so a queue-initiated new window carries its request and File ▸ New (empty slot) gets none; install `FileMenuSurgery` in `AppDelegate` under the existing unit-test guard.
- `Models/PlayolaAlert.swift` (new): the alert model CLAUDE.md names as the convention but that was never built — a small `Equatable`, `Sendable` title/message value `ProjectModel` sets as `presentedAlert`, presented by an `.alert` modifier in `ProjectView` (the codebase has no `.alert` today, so this PR adds both halves).
- `Models/ProjectDocumentSink.swift`: add a `saveToManagedURL` closure.
- `Views/Pages/Project/SaveStatus.swift` + `Documents/ProjectDocument.swift`: grow the binary Saving…/Saved into saved / saving / failed with a "Couldn't save" label. `fileWrapper(snapshot:configuration:)` today reports `markSaved` as soon as the in-memory wrapper is built and never catches a thrown error, so: catch and report failure before rethrowing; during a managed save let `NSDocument.save`'s completion handler drive saved/failed instead of the wrapper (the disk write can fail after the wrapper succeeds); and have `markSaved` ignore completions at or below a recorded failed generation, so the failed state can only clear on a genuinely later successful save.
- `Documents/DocumentDefaultName.swift` → `Documents/DocumentWindowBridge.swift`: keep the default-name behaviour for local projects (unsaved only); for sourcetape projects apply the tape's name as the window title even after the file URL is set; keep the window's `SourcetapeWindowRegistry` entry in step with the model's sourcetape key — registering on appear and holding the returned token, unregistering that token on close AND when the key clears (Cancel or swapping in other audio turns the window into a plain local document, which must stop answering for the tape), so closing a duplicated copy never evicts the primary's registration; implement `saveToManagedURL` as a programmatic Save As on the underlying document (binds the file URL, clears dirty state, arms the existing autosave-in-place), creating the managed directory first. The bridge also watches the document's file URL and re-applies the tape title (display name + window-title sync) when it changes: completing the Save As makes AppKit reset the display name to the on-disk filename, which differs from the tape name whenever it was sanitised or collision-disambiguated, and the suggested name alone doesn't change at that moment.
- `Documents/FileMenuSurgery.swift` (new, beside `SaveMenuSurgery`): grey out Duplicate (⇧⌘S), Rename… and Move To… while a sourcetape project window is front, leaving local-project windows exactly as today. `SaveMenuSurgery` deletes its item outright, which won't work here, and the File menu auto-enables its items against `NSDocument` on every open — so this is a validation proxy: retarget `duplicateDocument:`/`renameDocument:`/`moveDocument:` items (re-applied via the existing `NSMenu.didAddItemNotification` observer) at a forwarder whose `validateMenuItem` returns false when the active document window is registered as a sourcetape window and otherwise forwards selector and validation to that window's document. The active window resolves as the key window when it owns a document, else the main window — a key sheet or popover over a document window must not change the answer.
- `Views/Pages/Project/ProjectModel.swift`:
- - Auto-start transcription of a pending launch request on appear, re-firing when model setup completes (`ProjectHostView` keys its task on the model-setup flag, since today's `.task` never re-fires when setup finishes).
- - On completion build the v4 file with the tape link, compute the managed path now (collision-checked at save time), call `saveToManagedURL`, and record the project path in the tape index; on a failed managed save keep the loaded editor open, set the save indicator to failed, record no path, and call `releaseManagedPieURL` so the reserved filename is freed.
- - Re-import (Ignore Cache) on a saved sourcetape project preserves `playolaLink` and skips the managed save (the file already has a URL).
- - The pending request survives Retry after a failed import, but clears on Cancel, on picking a different file, and on a file drop — a sourcetape link is never stamped onto unrelated audio.
- - Window title/default name resolves the tape name (pending request first, then the saved link) even before loading finishes, never falling back to the downloaded file's UUID name.
- - Keep the tape index pointing at the real `.pie`: on appear for a saved linked project, reconcile the package URL only when the entry's `resolvedPieURL` is `nil` (a Finder move while the window was closed left a stale path) — opening a Finder-duplicated copy while the recorded primary still exists leaves the index untouched; update the path when the document's URL changes while open.
- - Mark Finished: visibility, title (reversed wording for a finished tape), enabled state and action delegate to an optional queue-model bridge (`nil` until PR 5 wires it — everything compiles and local behaviour is unchanged); the button is disabled when the bridge is absent, the user is signed out, the account's environment differs from the link's, the queue hasn't completed a first load (never misread as removed), or its own update is already in flight; the bridge returns the outcome to `ProjectModel` without touching the queue model's own error surface, and a failure (network/5xx, or 409 "This sourcetape was removed on Playola") presents a `PlayolaAlert` in the project window only — the queue window may be closed or behind, so the error must show here, and never as a duplicate alert in both windows.
- - Expose the model's sourcetape key as observed state (pending request first, then the saved link) so the bridge and menu validation follow Cancel/file swaps.
- `Views/Pages/Project/ProjectHostView.swift` + `ProjectView.swift`: wire the bridge, register/unregister with the window registry, render the failed save state (warning icon + "Couldn't save") in the save-status toolbar item, add the title-bar Mark Finished item alongside it.
- `QuickInterviewEditorTests/ScreenRenders/ScreenRenders.swift`: extend the harness so window chrome is captured (title + toolbar — render into a window with the toolbar attached, or composite a toolbar capture) and add `project--sourcetape-open` and `project--couldnt-save` cases driven by fixtures.
- `make -C QuickInterviewEditor generate`; commit the `.xcodeproj`.

**Tests**

- A pending sourcetape starts transcription on appear; waits for model setup and starts when it completes.
- A pending local-audio request starts the normal import with no link attached.
- Completed transcription writes a v4 file carrying the tape link, performs the managed save, and records the project path in the tape index.
- Failed or cancelled transcription creates no `.pie` and records nothing; Retry keeps the pending request; Cancel, picking another file, or dropping one clears it.
- Re-import (Ignore Cache) on a linked project preserves `playolaLink` and does not re-run the managed save.
- A failed managed save keeps the editor loaded, shows the failed save state, records no path, and releases the reserved filename; `SaveStatus` never lets an earlier save's completion clear a later failure, and a completion from the same generation as a failure cannot flip "Couldn't save" back to Saved; a `fileWrapper` error reports failure.
- A later document-URL change updates the tape index; opening a saved linked project reconciles a path that went stale while closed, and opening a Finder-duplicated copy while the recorded `.pie` still exists leaves the index pointing at the primary.
- Window title is the tape name during transcription and stays the tape name after the managed save completes, including when the on-disk filename was disambiguated; a local project's naming is unchanged.
- Mark Finished is hidden for local projects, enabled for an active sourcetape, reversed wording for a finished one, and disabled for a removed one, when signed out, in a mismatched environment, before the queue's first load, while its update is in flight, or with no bridge; a network/5xx failure and a 409 each present the alert in the project window.
- File-menu surgery: Duplicate/Rename…/Move To… disabled with a sourcetape window key, untouched and still forwarding with a local window key (mirroring `SaveMenuSurgeryTests`).
- The registry focuses an existing window on duplicate open and unregisters only the closing window's own entry (closing a Finder-duplicated copy never unregisters the primary); cancelling initial transcription clears the window's entry, so the queue's next Open launches fresh and the File menu items re-enable.

**Screenshots it must match**

- `screenshots/project--sourcetape-open.png`
- `screenshots/project--couldnt-save.png`

**"Done when" items it delivers**

- none

## PR 5 — feature: a Sourcetapes window lists your assigned tapes, downloads new ones, and keeps Playola up to date

Ships the feature end to end: the Sourcetapes window (launch window, also at
Window ▸ Sourcetapes ⇧⌘0) lists assigned sourcetapes in ACTIVE and FINISHED,
auto-downloads new ones, opens them into project windows, and tracks status both
ways. Settings ▸ Playola gains the auto-download toggle; the old Welcome page
retires because the queue window carries sign-in and the local-file flows.

**Changes**

- `Views/Pages/SourcetapeQueue/SourcetapeQueueView.swift` + `SourcetapeRowView.swift` (new): visuals only, binding every state of screens A1–A10 (populated, signed out — including the waiting/Cancel, failed/Try Again and rejected-warning sign-in sub-states — loading, empty, offline, auto-download off, FINISHED expanded, context menu with Re-download From Playola…, low-disk, removed), the bottom bar (Import Local Audio File…, Open Project File…, Mark Finished, Open), the Open Settings… link, and an `.alert` bound to the model's error surface so a failed status update (network/5xx, or 409 on a tape with no project) is visible from the queue window too, using PR 4's `PlayolaAlert`. The view also calls the existing `AppLaunchModel.viewAppeared()` on appear (today only the project window runs it — with the queue as launch window, the move-to-Applications prompt and the Sparkle updater must still start on launch) and drives the queue model's `windowOpened()`/`windowClosed()`.
- `Views/Pages/Settings/PlayolaSettingsModel.swift` + `PlayolaSettingsView.swift`: Sourcetapes section with the "Download automatically" checkbox and help text (screen D1), bound to the shared key from PR 2.
- `Views/Commands/SourcetapeCommands.swift` (new): File ▸ Refresh Sourcetapes and File ▸ Mark Sourcetape Finished with a model holding the enable rules — the finished item is enabled only when a sourcetape project window is front, and reads Move Sourcetape Back to Active when that tape is finished (matching the context menu).
- `QuickInterviewEditorApp.swift`: mount the Sourcetapes `Window` scene (launches presented, ⇧⌘0 shortcut, appears in the Window menu) and suppress the document scene's launch window; call the queue model's `start()` from the app's init beside `session.appLaunched()` under the existing unit-test guard — so the first load happens even when the app launches straight into a `.pie` from Finder. The unit-test host launches the real app, so the Sourcetapes scene's content is also gated on `isRunningUnitTests` (render nothing / skip `windowOpened()`), otherwise the window's lifecycle would start the 60-second timer against the unimplemented test clock and fail `make test-fast`. Dock-icon reopen shows the queue window: `AppDelegate` returns false from `applicationShouldOpenUntitledFile` and handles `applicationShouldHandleReopen` (show the queue, return false when no windows are visible — suppressing the launch window alone doesn't stop a stray untitled window on reopen), reaching the SwiftUI scene through an `openWindow` handle captured into the delegate from both the queue view and `ProjectHostView`, so reopen works even when the app launched straight into a document and the queue view never mounted. Add the new commands; give the Settings `TabView` a selection binding and tags so the queue's Open Settings… lands on the Playola tab.
- `Views/Pages/Project/ProjectHostView.swift`: remove the Welcome gate and wire the queue model into the Mark Finished bridge from PR 4; delete `Views/Pages/Welcome/` (model, view, tests) — every sign-in state it handled now lives in the queue window (built in PR 3).
- `QuickInterviewEditorTests/Support/Fixtures.swift`: sourcetape and queue fixtures so every render and test runs with no outside service, per `factory/DEMO.md`.
- `QuickInterviewEditorTests/ScreenRenders/ScreenRenders.swift`: add `queue--populated`, `queue--signed-out`, `queue--loading`, `queue--empty`, `queue--offline`, `queue--auto-download-off`, `queue--finished-expanded`, `queue--row-context-menu` (the menu is an AppKit popup that offscreen rendering can't draw, so render its items as a plain list styled to match), `queue--low-disk-paused`, `queue--tape-removed`, `menus--file-window-context` (same styled-list approach, driven by the commands model, `FileMenuSurgery` state and the queue's context-menu items), and `settings--auto-download-toggle`.
- `changelog.d/sourcetape-queue-and-auto-download.md`: plain-English release notes.
- `make -C QuickInterviewEditor generate`; commit the `.xcodeproj`.

**Tests**

- Settings model: toggle defaults on, persists through the shared key, exposes all labels.
- Commands model: Refresh and Mark Sourcetape Finished enable/disable correctly across signed-out, no front window, local project, active sourcetape, finished sourcetape (where it reads Move Sourcetape Back to Active) and removed sourcetape.
- Full suite stays green with the Welcome page removed.

**Screenshots it must match**

- `screenshots/queue--populated.png`
- `screenshots/queue--signed-out.png`
- `screenshots/queue--loading.png`
- `screenshots/queue--empty.png`
- `screenshots/queue--offline.png`
- `screenshots/queue--auto-download-off.png`
- `screenshots/queue--finished-expanded.png`
- `screenshots/queue--row-context-menu.png`
- `screenshots/queue--low-disk-paused.png`
- `screenshots/queue--tape-removed.png`
- `screenshots/menus--file-window-context.png`
- `screenshots/settings--auto-download-toggle.png`

**"Done when" items it delivers**

- 1. Signing in shows the Sourcetapes window with my assigned sourcetapes
- 2. With more than 25 assigned sourcetapes, one created earliest (beyond
- 3. A newly assigned sourcetape starts downloading on its own, shows
- 4. Turning off "Download automatically" in Settings ▸ Playola stops
- 5. Opening a new sourcetape runs the normal import/transcription flow,
- 6. Opening the same sourcetape again from the queue reopens that same
- 7. Mark Finished (button, menu, or context menu) moves the tape to
- 8. The list refreshes on launch, on app foreground, on Refresh, and by
- 9. With the network cut, the window shows the can't-reach banner over the
- 10. Window ▸ Sourcetapes (⇧⌘0) brings the queue window back after closing
- 11. With under 5 GB free disk, downloads pause with the banner; freeing
- 12. A sourcetape deleted on Playola shows "Removed from Playola · your

<!-- factory: finished plan for design ebfa7e0704865131e35e94700f1485782182a61644cea15b303138ffa190475e, plan 5cda464545535af0f94c19a8e41c7d3611a2e8308985238f5a9db0ebb9ad6b05. Any edit to this file or the design undoes it; run "factory finalize" again. -->
