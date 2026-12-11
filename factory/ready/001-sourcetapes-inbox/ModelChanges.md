# 001 — Sourcetapes inbox: model changes

## Server (playola repo)

**No change.** The `SourceTape` model (`server/src/db/models/sourceTape.model/MODEL.md`, `origin/develop`
@ `0fb3f9bd0`) and every endpoint stay as they are (Decision 10). Playola remains the only source of
truth for which sourcetapes are assigned to the user and for their names, lengths and dates.

## `.pie` project package

**No change.** A sourcetape's project is an ordinary `.pie` built from the downloaded audio exactly as
a manual import builds one (same `ProjectFile` schema version 2, same canonical AIFF, `plan.json` and
`cutSuggestions`). Two values are filled from the sourcetape:

- `ProjectSource.originalFileName`: the sourcetape's name plus the downloaded file's extension
  (e.g. `Wildflowers Interview — Tom Petty tribute.wav`).
- `ProjectSource.originalPath`: `nil` — the downloaded file is deleted once the canonical AIFF is in
  the package (Disk rule below), so there is no original to point at.

Which sourcetape a project belongs to is derived from where it lives (`projects/<sourcetapeID>.pie`),
not stored inside it.

## App-managed sourcetape storage (new, local)

One folder per Playola server and signed-in user, so switching environment or user never mixes lists
(Decision 4):

```text
~/Library/Application Support/Playola Interview Editor/Sourcetapes/<environment>/<userID>/
  sourcetapes.json          the list below
  projects/<id>.pie         one project per sourcetape, created when it becomes ready
  staging/                  downloads and half-built projects in flight; emptied at launch
```

- `<environment>` is `PlayolaEnvironment.rawValue` (`production`, `staging`, `local`).
- `<userID>` is the `id` from `GET /v1/users/me` (`PlayolaUser.id`, see `ApiContract.md`).
- The folder name comes from `AppDirectories.folderName`. Signing out deletes nothing; signing back in
  as the same user on the same server shows the same list.
- A project is moved from `staging/` into `projects/` in one atomic rename once it is complete, so a
  `.pie` in `projects/` is always whole. "Ready" means that file exists.

### `sourcetapes.json`

```json
{
  "schemaVersion": 1,
  "lastCheckedAt": "2026-12-03T15:14:02Z",
  "sourcetapes": [
    {
      "id": "0b6f2a4e-6a1d-4f7e-9a3c-2d1f5b8e7c90",
      "name": "Wildflowers Interview — Tom Petty tribute",
      "durationMS": 3134000,
      "createdAt": "2026-12-02T16:41:07Z",
      "wasOpened": false,
      "doneAt": null,
      "removedFromPlayola": false
    }
  ]
}
```

| Field | Type | Null? | Where the value comes from |
|---|---|---|---|
| `schemaVersion` | Int | no | Always `1`. Raised only together with a migration. |
| `lastCheckedAt` | Date | yes (never checked) | Set when a check finishes successfully. Shown as "Checked 2 minutes ago" / "Last checked today at 9:14 AM" (A1, A5). |
| `sourcetapes[].id` | UUID | no | Server `id`. |
| `sourcetapes[].name` | String | no | Server `name`, overwritten on every successful check. Kept so the list shows while offline (A5) and after removal (A10). |
| `sourcetapes[].durationMS` | Int | no | Server `durationMS`, overwritten on every check. Shown as "52:14". |
| `sourcetapes[].createdAt` | Date | no | Server `createdAt`, overwritten on every check. Shown as "Added Dec 2"; sets list order and processing order (newest first). |
| `sourcetapes[].wasOpened` | Bool | no | Set `true` (and written to `sourcetapes.json` before opening the document, reverted to `false` if the open fails) the first time the user opens the sourcetape. Decides "Ready" vs "In progress", and whether a sourcetape removed from Playola is deleted or kept (Decision 8). |
| `sourcetapes[].doneAt` | Date | yes | Set by Mark as Done, cleared by Mark as Not Done. Shown as "Done · Nov 25"; decides To Do vs Done (Decision 5). |
| `sourcetapes[].removedFromPlayola` | Bool | no | Set `true` when a successful check no longer returns a sourcetape that `wasOpened`; set back to `false` if it comes back. A removed sourcetape that was never opened is deleted (its entry and its `.pie`), not flagged. |

Dates are written as ISO 8601 strings, as shown, the same as `project.json`.

Migration / backfill: none — the file is new. It is created on the first successful check.

### Settings kept in UserDefaults

| Key | Type | Null? | Where the value comes from |
|---|---|---|---|
| `sourcetapes.lastUserID.<environment>` | String (UUID) | yes (nobody signed in yet on that server) | Written each time `GET /v1/users/me` succeeds. Read only when that request fails for a reason other than `401`, so a launch without a network still opens the last user's folder (Decision 22). Removed on sign-out. |
| `sourcetapesDoneCollapsed` | Bool | no (default `false`, expanded) | Toggled when the Done section is collapsed or expanded; one value for the whole app (Decision 17). |

### Derived, not stored

| Shown | Derived from |
|---|---|
| Waiting · 2nd in line | Entries with no `.pie` yet, in `createdAt` order. |
| Downloading · 63%, Transcribing · 42%, Suggesting | The running pipeline, in memory. |
| Ready · 9 suggestions / Ready · no suggestions (no API key) | `cutSuggestions.count` and `suggestionBatch` inside the `.pie`, plus whether an Anthropic key is set. |
| In progress · edited yesterday | `wasOpened` plus the `.pie`'s modification date. |
| Download failed · Couldn't download — connection lost | In memory only; the next check retries it anyway, so it does not need to survive a relaunch. |
| Paused · not enough disk space, waiting for speech models, waiting for a connection | Checked live (free space, model install state, last check result). |
| Which window is a sourcetape window, and its title | The document's file URL is inside `projects/`; the title is that entry's `name`. |

### Disk rule

The downloaded original (WAV or M4A) lives only in `staging/` and is deleted as soon as the canonical
AIFF is inside the `.pie`. Nothing is cleaned up automatically after that (Decision 11). "Process Again
From Scratch…" deletes that sourcetape's `.pie` (after the confirmation) and processes it as new.

## Considered and left out

| Field | Why not |
|---|---|
| `downloadUrl` / `previewUrl` | Expire after 5 minutes and must never be written to disk; fetched fresh before each download. |
| `stationId`, station name | No screen shows them. |
| Server `status`, `editorId`, `updatedAt` | Catalog lifecycle and assignment, not the editor's progress; `editorId` is always the user. |
| A sourcetape id inside `ProjectFile` | Derivable from the project's location; would need a schema bump. |
| Per-sourcetape step / progress / last error | Pipeline state is in memory; a relaunch re-derives it from which files exist and retries. |
| Suggestion count or "edited at" in `sourcetapes.json` | Would be a second copy of what the `.pie` already holds. |
| `openedAt` date instead of `wasOpened` | No screen shows when a sourcetape was first opened. |
| `removedAt` date instead of `removedFromPlayola` | No screen shows when it was removed. |
| Keeping the downloaded original | Up to ~1 GB per sourcetape; the `.pie` holds the canonical AIFF, which is all editing and export use. |
