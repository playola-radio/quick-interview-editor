# 001 — Sourcetapes inbox

**Who uses it:** a Playola editor — the person a station's sourcetapes are assigned to for cutting
interviews — working in the Playola Interview Editor on their Mac.

**Intent:** the app watches Playola for the sourcetapes assigned to the signed-in editor, and downloads,
transcribes and suggests cuts for each one on its own, so the editor opens a sourcetape that is already
ready to edit. One window shows what is waiting, what is ready and what is done; importing a local audio
file stays available but becomes the secondary path.

**Backend:** playola monorepo `origin/develop` @ `0fb3f9bd087d7e21e3ff7a8b84b957b46271eae5`. No server
change (Decision 10). Base branch for this design and every PR built from it: `main` (this repo has no
`develop`).

**Realistic sizes:** To Do — usually under 10, up to ~30 after time away. Done — grows without limit;
hundreds after a year (hence the Done search, A7). A sourcetape is 30 minutes to 2 hours of audio, up to
~1 GB as WAV. Production had 0 sourcetapes on 2026-12-03, so there is no backlog to process on first
launch.

**Out of scope:**

- Writing anything back to Playola (done, progress, edits, exported audio).
- Playing the server's preview, grouping by station, showing station names.
- Deleting sourcetapes or cleaning up Done ones automatically (Decision 11).
- Selecting several rows at once.
- Listing local (non-sourcetape) projects in the Sourcetapes window — File ▸ Open Recent still covers them.
- Any change to how a project is edited, exported or mastered once it is open.

## Screens

Every screen below is in `design/interview-editor.pen`, WIP zone (frame `GBYYP`).

### Sourcetapes window — default (A1)

![Sourcetapes, default](screenshots/sourcetapes--default.png)

- **Address:** the "Sourcetapes" window (one per app, not a document).
- **Reached:** opens at launch instead of an empty untitled project; Window ▸ Sourcetapes (⇧⌘0);
  clicking the Dock icon when no window is open.
- **Left:** close button (the app keeps running and keeps processing); Open / double-click / Return on a
  ready row opens that sourcetape's window (B1) and leaves this one open behind it.
- Header: "Your Playola sourcetapes", "Checked 2 minutes ago · checks every hour", Check Now.
- To Do section, newest first. Each row: name, length ("52:14"), "Added Dec 2", and one status:
  Ready · 9 suggestions (green), In progress · edited yesterday (yellow, opened before), Downloading · 63%
  / Transcribing · 42% / Finding cut suggestions (blue, with a bar), Waiting · 2nd in line (grey),
  Download failed / Transcription failed / Suggestions failed (red, reason underneath, Retry button).
- Done section: "Done · Nov 25", newest done first; collapsible (collapsed or expanded is remembered).
- Footer: Import Local Audio File… and Open Project File… (today's import and open, unchanged), then
  Mark as Done (Mark as Not Done when a done row is selected) and Open (default button). Open is enabled
  only for a sourcetape that has been processed: a ready, in-progress or removed-from-Playola row, or a
  done row that was processed before it was marked done. Mark as Done works on any row; a sourcetape
  marked done before it is ready is not processed, and is processed again if marked not done.

### Sourcetapes window — signed out (A2)

![Sourcetapes, signed out](screenshots/sourcetapes--signed-out.png)

- **Reached:** launch when not signed in; signing out in Settings; Playola rejecting the token (401).
- **Left:** Sign In with Playola… runs today's browser sign-in; once signed in the window shows A3
  (first time for this user on this server) or A1 (the list from last time, then a fresh check).
- Processing stops while signed out. Nothing is deleted.
- Sign-in states (described, no extra screenshots; the strings are the ones the project window's
  welcome screen used to show): while the browser sign-in runs, "Finish signing in in your browser.
  This window continues on its own when you're done." with "Waiting for Playola…" and a Cancel button;
  if it fails, "Couldn't sign in to Playola. Check your connection and try again." and the button reads
  Try Again; after Playola rejects the token, "You were signed out of Playola. Sign in again to
  continue."

### Sourcetapes window — first check (A3)

![Sourcetapes, first check](screenshots/sourcetapes--first-check.png)

- **Reached:** the first check for a user on a server, when nothing is stored yet.
- **Left:** the check finishing (A1 or A4) or failing (A5 with an empty list). Check Now is disabled
  while any check runs; in other states the header reads "Checking Playola…" during a check and the
  list stays as it was.

### Sourcetapes window — nothing to do (A4)

![Sourcetapes, nothing to do](screenshots/sourcetapes--nothing-to-do.png)

- **Reached:** a check finds no sourcetape that is not done.
- **Left:** a later check finding a new sourcetape (A1); Mark as Not Done on a done row.
- Mark as Done and Open are disabled with nothing selected.

### Sourcetapes window — can't reach Playola (A5)

![Sourcetapes, offline](screenshots/sourcetapes--offline.png)

- **Reached:** a check fails (no network, server error). The header switches to "Last checked today at
  9:14 AM"; rows waiting to download read "Waiting for a connection". Ready and in-progress sourcetapes
  still open.
- **Left:** Try Again or the automatic retry 5 minutes later succeeding (banner goes away). Retries stay
  5 minutes apart while it keeps failing; the hourly schedule resumes after a success.

### Sourcetapes window — setup still needed (A6)

![Sourcetapes, setup needed](screenshots/sourcetapes--setup-needed.png)

- **Reached:** speech models still installing (blue banner with percentage; sourcetapes download but
  wait to transcribe: "Downloaded · waiting for speech models"), and/or no Anthropic API key (orange
  banner with Open Settings…; sourcetapes become "Ready · no suggestions (no API key)").
- **Left:** the install finishing (banner goes, transcription starts); adding a key in Settings (banner
  goes, suggestions are found for ready sourcetapes that have not been opened yet; one already open gets
  them the way the editor already does on load). If the models are not installed and not installing,
  the blue banner reads "Speech models aren't installed." with an Install… button that opens today's
  Model Setup.

### Sourcetapes window — Done expanded with search (A7)

![Sourcetapes, done expanded](screenshots/sourcetapes--done-expanded.png)

- **Reached:** expanding Done when it holds sourcetapes. A search field "Search done sourcetapes" filters
  Done rows by name as you type (case- and accent-insensitive); "No done sourcetapes match "<text>"" when
  nothing matches. The field shows only when Done has more than 10 rows.
- **Left:** collapsing Done; Mark as Not Done moves the row back to To Do.

### Sourcetapes window — row menu (A8)

![Sourcetapes, row menu](screenshots/sourcetapes--row-menu.png)

- **Reached:** right-click (or Control-click) a row.
- Items: Open; Mark as Done (Mark as Not Done for a done row); Retry (enabled only for a failed row);
  Process Again From Scratch… (enabled when the sourcetape has been processed — ready, in progress, or
  done after processing — is still on Playola, and its window is not open).
- Process Again From Scratch… asks first, as a standard alert: title "Process "<name>" again from
  scratch?", message "Your edits to this sourcetape will be deleted. It will be downloaded, transcribed
  and given new cut suggestions.", buttons Process Again (destructive) and Cancel (default). Confirming
  deletes its project and puts it back in line as new (a done one moves back to To Do).

### Sourcetapes window — paused, low disk space (A9)

![Sourcetapes, low disk](screenshots/sourcetapes--low-disk.png)

- **Reached:** less than 5 GB free on the disk holding the app's data when a download or transcription is
  about to start. Banner: "Sourcetapes are paused. Free up at least 5 GB of disk space, then try again
  (2.1 GB free now)." with Try Again; waiting rows read "Paused · not enough disk space".
- **Left:** Try Again, or the next check, finding enough space.

### Sourcetapes window — removed from Playola (A10)

![Sourcetapes, removed from Playola](screenshots/sourcetapes--removed-from-playola.png)

- **Reached:** a check no longer returns a sourcetape the editor has opened (reassigned or rejected on
  Playola). Row: orange dot, "Removed from Playola · your edits are kept". It still opens and can be
  marked done. A removed sourcetape that was never opened disappears and its project is deleted.
- **Left:** it comes back on Playola (normal status again); Mark as Done moves it to Done.

### Sourcetape window — default (B1)

![Sourcetape window](screenshots/sourcetape-window--default.png)

- **Address:** a project window for one sourcetape (the same editor as any project).
- **Reached:** Open / double-click in the Sourcetapes window; Window menu; the "Ready to edit"
  notification. Opening an already open sourcetape brings its window to the front.
- **Left:** close button / ⌘W (always saved — autosave); Mark as Done (marks it done, closes the window
  and brings the Sourcetapes window forward).
- Title bar shows the sourcetape's name, never a file name or path, and a Mark as Done button at the
  right. No "Saving…/Saved" label in sourcetape windows; local project windows keep it unchanged.
- For a done sourcetape the button reads Mark as Not Done; clicking it moves the sourcetape back to
  To Do and leaves the window open.
- File ▸ Duplicate, Rename…, Move To… are greyed while it is in front; Revert To works as today.

### Sourcetape window — couldn't save (B2)

![Sourcetape window, couldn't save](screenshots/sourcetape-window--couldnt-save.png)

- **Reached:** a save of this sourcetape fails. A red "⚠ Couldn't save" appears left of Mark as Done.
- **Left:** the next successful save clears it.

### Menus (C1)

![Menus](screenshots/menus--sourcetapes.png)

- File ▸ **Check for New Sourcetapes** (no shortcut): runs a check from any window; disabled while
  signed out or while a check runs.
- File ▸ **Mark Sourcetape as Done** (no shortcut — ⌘D is Mark as Clip): enabled only with a sourcetape
  window in front; same as its title-bar button.
  For a done sourcetape it reads **Mark Sourcetape as Not Done** and leaves the window open.
- Window ▸ **Sourcetapes** ⇧⌘0 (⌘0 is zoom reset): shows the Sourcetapes window.
- File ▸ Duplicate, Rename…, Move To… greyed while a sourcetape window is in front; unchanged for local
  projects.
- Right-click row menu: as A8.

### Not drawn

- **Notification:** when a sourcetape becomes ready while the app is not frontmost, macOS shows
  "Ready to edit" with the sourcetape's name; clicking it opens that sourcetape (B1). The app asks for
  notification permission the first time a sourcetape starts processing; if refused, nothing else
  changes.
- **Process Again From Scratch… alert:** standard macOS alert, copy under A8.

## Decisions

Recorded 2026-12-03 with the owner.

1. **Wording:** always "sourcetapes" (one word; "Sourcetapes" at the start of a title or sentence). Never "tapes" or "Source Tapes", in the UI or in docs.
2. **Where the list lives:** its own window, "Sourcetapes", which opens at launch instead of an empty project. Layout direction A: To Do / Done sections, one status per row (directions B and C were not chosen).
3. **What runs in the background:** download, transcribe and cut suggestions, so opening a sourcetape is instant with suggestions waiting.
4. **Storage:** app-managed and hidden. One project per sourcetape, never a Save dialog, kept separately for each server and signed-in user. Signing out deletes nothing.
5. **Done is local only:** Mark as Done / Mark as Not Done; nothing is written back to Playola.
6. **Speech models still installing:** a banner over a usable list. Downloads continue, transcription waits (screen A6). This overrides the outside architect's proposal to block the whole window behind Model Setup.
7. **No Anthropic key:** sourcetapes still download and transcribe; the banner offers Open Settings…; suggestions fill in once a key is added.
8. **Removed from Playola** (reassigned or rejected): if the sourcetape was never opened, its project is deleted; if it was opened, it stays in the list as "Removed from Playola · your edits are kept" and still opens (screen A10).
9. **Low disk space:** processing pauses under 5 GB free, with a banner and Try Again (screen A9).
10. **No server change.** Download links expire 5 minutes after they are handed out, so right before each download the app re-reads the existing "my sourcetapes" list and takes that sourcetape's fresh link from it. No screen shows the station name, so none is requested. (Replaces the earlier idea of a new single-sourcetape request in the playola repo; one can still be added later without changing any screen.)
11. **No automatic cleanup** of Done sourcetapes. Edits are never deleted by the app.
12. **Notification** "Ready to edit: <name>" when a sourcetape becomes ready while the app is in the background; clicking it opens the sourcetape.
13. **Trunk:** each PR merges straight to `main`; no feature branch.
14. **Right-click menu:** Open, Mark as Done, Retry, Process Again From Scratch…. "Show on Playola" was dropped.
15. **Sourcetape editing window (B1):** the title bar shows the sourcetape's name and a Mark as Done button. The "Saving…/Saved" status is removed from sourcetape windows (they always autosave). Local project windows keep it unchanged. In its place, a red "Couldn't save" warning appears only when a save fails, and clears on the next successful save (screen B2).
16. **Menus (C1):** File ▸ Check for New Sourcetapes and File ▸ Mark Sourcetape as Done (no shortcut, ⌘D is Mark as Clip); Window ▸ Sourcetapes ⇧⌘0 (⌘0 is zoom reset); Duplicate / Rename… / Move To… greyed only while a sourcetape window is in front.
17. **Audit (2026-12-03), settled from the code and conventions:**
    - One sourcetape is processed at a time, newest first. It shares the transcription queue with manual imports.
    - A sourcetape marked done before it is ready is not processed; marking it not done puts it back in line.
    - The app never changes a project whose window is open. Process Again From Scratch… is disabled while it is open.
    - A failed step is retried on the next check (hourly) or with Retry, never in a tight loop.
    - The window remembers whether Done is collapsed.
    - The Done search shows only above 10 done rows.
    - Production has no sourcetapes yet, so there is no first-launch backlog rule.

18. **Import Local Audio File…** in the Sourcetapes window opens an empty project window with today's file picker and drop zone, the same as File ▸ New. **Open Project File…** shows today's Open panel. (Planning, 2026-12-03.)
19. **Transcript cache:** sourcetapes use the transcript cache like manual imports, so a "Suggestions failed" Retry only re-runs the suggestions. Process Again From Scratch… ignores the cache.
20. **Open Recent** lists only local projects; sourcetape projects never appear in it.
21. **Couldn't save (B2)** covers failures while the app builds the project to save. If macOS fails to write the finished file to disk, it shows its standard save-error alert.
22. **Offline launch:** the app remembers the last signed-in user's id for each server, so launching offline still shows that user's last list (A5). Signing out forgets it.
23. **Done sourcetapes still open** when they were processed before being marked done, and Process Again From Scratch… works on them too (moving them back to To Do). One marked done before processing has nothing to open until it is marked not done. (Plan review, 2026-12-03.)
24. **The project window's welcome screen is removed.** An empty project window opened while signed out ("Welcome to Playola Interview Editor — Sign In with Playola / Use a Local Audio File") now goes straight to the file picker and drop zone, from File ▸ New and from Import Local Audio File… alike; signing in lives in the Sourcetapes window (A2). (Plan review, 2026-12-03.)
25. **A done sourcetape's window** shows Mark as Not Done in the title bar (and File ▸ Mark Sourcetape as Not Done) instead of Mark as Done. Clicking it moves the sourcetape back to To Do and leaves the window open, so the original done date is never overwritten. (Plan review, 2026-12-11.)

## Done when

- [ ] Launching the app while signed in opens the Sourcetapes window, not an empty project window.
- [ ] Launching while signed out shows "Sign in to get your Playola sourcetapes"; signing in shows the list.
- [ ] A sourcetape newly assigned on Playola appears in To Do within an hour, or at once with Check Now or File ▸ Check for New Sourcetapes.
- [ ] Without any clicks, a new sourcetape goes Waiting → Downloading → Transcribing → Finding cut suggestions → Ready · N suggestions, showing progress as it goes.
- [ ] Opening a ready sourcetape shows its transcript and cut suggestions at once, in a window titled with the sourcetape's name, with no Save dialog ever.
- [ ] Edits to a sourcetape are still there after closing its window and after quitting and relaunching the app.
- [ ] Mark as Done (row, footer, menu, or the sourcetape window's button) moves it to Done with today's date; Mark as Not Done moves it back.
- [ ] With more than 10 done sourcetapes, typing in "Search done sourcetapes" filters the Done list by name.
- [ ] With the network off, the window shows the "Couldn't reach Playola" banner and the last list; processed sourcetapes still open; it recovers by itself within 5 minutes of the network returning.
- [ ] A failed download shows the reason and a Retry button, and Retry starts it again.
- [ ] While speech models are installing, sourcetapes download and wait; they transcribe on their own once the install finishes.
- [ ] Without an Anthropic API key, sourcetapes become "Ready · no suggestions (no API key)"; after adding a key, unopened ones get suggestions without any clicks.
- [ ] With less than 5 GB free, processing pauses with the disk-space banner; Try Again resumes it once space is freed.
- [ ] A sourcetape removed on Playola disappears if it was never opened, and shows "Removed from Playola · your edits are kept" and still opens if it was.
- [ ] Process Again From Scratch… asks first, then rebuilds the sourcetape from a fresh download.
- [ ] Signing out and back in as the same user shows the same list with edits and done dates kept; another user or another server shows its own list.
- [ ] When a sourcetape becomes ready while the app is in the background, a "Ready to edit" notification appears, and clicking it opens that sourcetape.
- [ ] Closing the Sourcetapes window and choosing Window ▸ Sourcetapes (⇧⌘0), or clicking the Dock icon with no windows open, brings it back.
- [ ] In a sourcetape window there is no "Saving…/Saved" label, File ▸ Duplicate / Rename… / Move To… are greyed, and a failed save shows "Couldn't save" until the next save works.
- [ ] Import Local Audio File… and Open Project File… (in the Sourcetapes window and the File menu) work as before, and local project windows look and behave as before, except that an empty one no longer shows the welcome sign-in screen first.
