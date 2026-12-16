# 001 — Sourcetape queue and auto-download

**Who uses it:** the editor (today: Brian) signed in to Playola in the
Playola Interview Editor macOS app.

**Intent:** the app shows the sourcetapes Playola has assigned to the
signed-in editor and keeps that list current, so work arrives in the app
instead of through manual file hand-offs. New sourcetapes download on their
own; opening one runs the existing import/transcription pipeline and the
tape's status on Playola tracks the editor's progress (`new` → `inProgress` →
`processingCompleted`, reversibly).

**Server contract:** the playola monorepo's 008 design
(`factory/ready/008-production-foundation-and-clip-intake/`), read at
`/Users/brian/playola/playola`, `origin/develop` SHA
`b1d94c0cc46861ab3cca150193f3823a5157a68a`.

**Out of scope:** uploading clips back to Playola, displaying submission
counts or review feedback, and the changes-requested poll — all slice 002.
Websockets (polling only). Deleting/pruning downloaded local copies from the
UI. Admin/producer features of any kind.

**List sizes:** the queue is expected to hold tens of tapes, growing without
bound in FINISHED over months (drawn at 31 with search); ACTIVE stays small
(drawn at 3–5). The server pages at 25 by default, so the client pages until
a short page — a tape beyond page 1 must still appear.

## Screens

All frames live in the `WIP` zone of `design/interview-editor.pen`. The queue
window replaces the current Welcome window when signed in; its bottom bar
keeps the existing local-file flows (Import Local Audio File…, Open Project
File…) so nothing a user can do today is lost.

### Sourcetapes queue — populated

![queue populated](screenshots/queue--populated.png)

The main window ("Sourcetapes"). Reached at launch when signed in, and any
time via Window ▸ Sourcetapes (⇧⌘0). ACTIVE holds `new` + `inProgress` tapes,
FINISHED holds `processingCompleted` (collapsed with a count by default).
Each row: tape name, duration · station · added date, and a status line (New ·
ready to open / In progress · edited yesterday / Downloading · 42% /
Waiting to download / Download failed + Retry Download). Header shows
"Checked just now · refreshes every minute" and a Refresh button. Bottom bar:
Mark Finished (selected row) and Open. Left by opening a tape (its project
window comes to front) or closing the window (reopen via Window ▸
Sourcetapes).

### Sourcetapes queue — signed out

![queue signed out](screenshots/queue--signed-out.png)

Same window before sign-in: "Sign in to get your Playola sourcetapes" with
the existing Sign In with Playola flow. Local import/open buttons still work.

### Sourcetapes queue — first check (loading)

![queue loading](screenshots/queue--loading.png)

Spinner state while the first list fetch runs ("Checking Playola…").

### Sourcetapes queue — nothing to do (empty)

![queue empty](screenshots/queue--empty.png)

Signed in, ACTIVE empty: "Nothing to do — new sourcetapes appear here when
Playola assigns them to you." FINISHED stays collapsed below.

### Sourcetapes queue — can't reach Playola

![queue offline](screenshots/queue--offline.png)

Banner: couldn't check Playola, trying again in 1 minute (the 60-second timer
is the retry; no separate backoff). The last fetched list stays visible,
labelled stale; review state is never trusted from cache (Decision 11). On a
cold offline launch nothing has been fetched yet, so the same banner shows
over an empty list labelled "not checked yet" — never the first-load spinner,
and local tapes are never marked removed from a failed check.

### Sourcetapes queue — auto-download off

![queue auto-download off](screenshots/queue--auto-download-off.png)

When the Settings toggle (D1) is off: banner "Auto-download is off. New
sourcetapes download only when you choose Download." + Open Settings…; `new`
rows show "New · not downloaded" with a per-row Download button. Open on a
not-downloaded tape downloads first, then opens (Decision 9).

### Sourcetapes queue — FINISHED expanded

![queue finished expanded](screenshots/queue--finished-expanded.png)

FINISHED (31) expanded with its search field ("Search finished
sourcetapes"); rows show "Finished · <date>". A finished row's actions become
Move Back to Active + Open.

### Sourcetapes queue — row context menu

![queue context menu](screenshots/queue--row-context-menu.png)

Right-click a row: Open / Mark Finished / Retry Download (enabled only after
a failed download) / Re-download From Playola….

### Sourcetapes queue — downloads paused (low disk)

![queue low disk](screenshots/queue--low-disk-paused.png)

Under 5 GB free: downloads pause with a banner naming the threshold and
current free space, plus Try Again. Rows queued behind it show "Paused · not
enough disk space".

### Sourcetapes queue — tape removed on Playola

![queue tape removed](screenshots/queue--tape-removed.png)

A tape that vanishes from the server list (or whose status PUT returns 409
because it was rejected) shows "Removed from Playola · your edits are kept"
only when a local `.pie` project exists — there are edits to keep. The local
`.pie` and audio stay; only the server link is dead. A vanished tape that was
never opened (no `.pie`, whether or not its audio downloaded) simply drops
from the list instead of showing a removed row.

### Sourcetape project window

![project window](screenshots/project--sourcetape-open.png)

The existing editor window for a tape opened from the queue: title is the
tape name; the title bar gains Mark Finished. Everything else is the shipped
editor. First open of a `new` tape runs the normal in-window
import/transcription pipeline on the downloaded audio and autosaves the
managed `.pie` (Decision 2), and PUTs `inProgress`.

### Sourcetape project window — couldn't save

![project couldn't save](screenshots/project--couldnt-save.png)

The title-bar save indicator gains a failed state ("Couldn't save") — today
it only shows Saving…/Saved — shown here coexisting with Mark Finished.

### Menus

![menus](screenshots/menus--file-window-context.png)

File gains Refresh Sourcetapes and Mark Sourcetape Finished (greyed out
unless a sourcetape window is front; no shortcut — ⌘D is Mark as Clip; for a
finished sourcetape it reads Move Sourcetape Back to Active, matching the
context menu). Duplicate, Rename… and Move To… are greyed out while a
sourcetape window is front; with a local project in front the File menu is
exactly as today. Window gains Sourcetapes (⇧⌘0; ⌘0 is zoom reset). The
context menu matches screen A8. Annotations on the frame record the
greyed-out rules.

### Settings — Playola tab with auto-download toggle

![settings toggle](screenshots/settings--auto-download-toggle.png)

The shipped Playola settings tab gains a Sourcetapes section: "New
sourcetapes: ☑ Download automatically" (default on) with help text. Reached
via Settings (⌘,) ▸ Playola.

## Decisions

1. **"sourcetapes"** — one word, always, in every label, menu, doc and PR.
2. **Download-only processing** — the app downloads the original audio
   (presigned `downloadUrl`) into Application Support; the first open runs
   the existing in-window import/transcription pipeline and autosaves the
   managed `.pie`. No headless/background transcription in this slice.
3. **Un-finishing allowed** — Move Back to Active sends
   `{"status":"inProgress"}`; the 008 guard is value-based so both directions
   between `inProgress` and `processingCompleted` work.
4. **Evolve PR #130's layout** — two sections driven by server status
   (ACTIVE = `new`+`inProgress`, FINISHED = `processingCompleted`), replacing
   the prior local-only TO DO/DONE.
5. **Back to the queue** — Window ▸ Sourcetapes (⇧⌘0); the queue window stays
   open behind document windows. No editor toolbar button.
6. **Submission counts** — fetched (`includeSubmissionCounts=true`) but not
   displayed until slice 002 renders them.
7. **Row context menu** — Open / Mark Finished / Retry Download (disabled
   unless the download failed) / Re-download From Playola….
8. **Refresh cadence** — launch, app foreground, manual Refresh, and a
   60-second timer while the queue window is open. The same timer is the
   offline retry ("trying again in 1 minute"). No websockets, no backoff.
9. **Open implies download** — Open on a not-downloaded tape downloads first,
   then opens.
10. **`.pie` schema v4 (skipping 3)** — shipped builds read up to v3 and
    would silently drop the new fields on save; v4 makes them refuse politely
    (details in ModelChanges.md).
11. **Review state is never cached as truth** — the server list is re-fetched
    on every refresh; the only cached copy is the last list for offline
    display, clearly stale-labelled.
12. **Auto-download defaults on**, Settings checkbox to turn off.
13. **Low-disk pause** — downloads pause below 5 GB free with a banner and
    Try Again.
14. **Removed on Playola** — keep the local `.pie` and edits, show the
    removed state on the row; a 409 from the status PUT is surfaced the same
    way and triggers a refresh.
15. **Paging** — request pages (server default 25, clamped ≤ 100) until a
    short page returns; a tape beyond page 1 must appear (tested).
16. **Presigned URL expiry** — a download hitting S3 403 re-fetches the list
    once for a fresh URL and retries once; then it's the row's failed state.
17. **Downloads stage then commit** — temp file first, moved into place only
    when complete; partial files are never indexed.
18. **Clip upload is slice 002** — nothing about uploads ships in this slice;
    002 adds its upload records with its own schema bump to v5, so an 001
    build refuses a 002 file instead of silently erasing its records (see
    `ModelChanges.md`).

## Audit

Checked each screen against the code and conventions (design-feature step 6):
navigation and window roles match the shipped app (Welcome window's local
flows kept in the queue's bottom bar; Settings tab layout copied from the
shipped 09.5 frame; menu additions follow existing Commands structure and
Logic-parity shortcut rules — ⇧⌘0 because ⌘0 is zoom reset). Everything
creatable is reversible: finished ⇄ active, failed downloads retryable,
removed tapes keep local work; the one deliberate dead end is pruning local
downloads (out of scope, recorded above). No user input is ever asked — the
project name, location and link all come from the server row. One source of
truth throughout: server status for review state, `tape-index.json` for local
file locations, `.pie` `playolaLink` names only as offline display fallback.
Endpoint shapes copied verbatim from the 008 contract at the recorded SHA.

## Done when

- [ ] Signing in shows the Sourcetapes window with my assigned sourcetapes
      split into ACTIVE and FINISHED, matching their status on Playola.
- [ ] With more than 25 assigned sourcetapes, one created earliest (beyond
      the first server page) still appears in the list.
- [ ] A newly assigned sourcetape starts downloading on its own, shows
      per-row progress, and shows "New · ready to open" when done.
- [ ] Turning off "Download automatically" in Settings ▸ Playola stops
      auto-downloads; new rows show a Download button that works, and Open on
      a not-downloaded tape downloads then opens it.
- [ ] Opening a new sourcetape runs the normal import/transcription flow,
      autosaves a `.pie` project, and the tape shows `inProgress` on Playola.
- [ ] Opening the same sourcetape again from the queue reopens that same
      project with its edits.
- [ ] Mark Finished (button, menu, or context menu) moves the tape to
      FINISHED and Playola shows `processingCompleted`; Move Back to Active
      reverses both.
- [ ] The list refreshes on launch, on app foreground, on Refresh, and by
      itself within a minute while the window is open.
- [ ] With the network cut, the window shows the can't-reach banner over the
      last list and recovers by itself when the network returns.
- [ ] Window ▸ Sourcetapes (⇧⌘0) brings the queue window back after closing
      it.
- [ ] With under 5 GB free disk, downloads pause with the banner; freeing
      space and clicking Try Again resumes them.
- [ ] A sourcetape deleted on Playola shows "Removed from Playola · your
      edits are kept" and its local project still opens.
