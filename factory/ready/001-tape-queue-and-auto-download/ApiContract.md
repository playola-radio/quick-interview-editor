# 001 — API contract

Every endpoint is owned by the playola monorepo (`server/`), read at
`/Users/brian/playola/playola`, `origin/develop` SHA
`b1d94c0cc46861ab3cca150193f3823a5157a68a` (the 008
production-foundation-and-clip-intake design is the source of truth for the
changed/new shapes). Auth is `Authorization: Bearer <jwt>` everywhere. "Tape
editor" means `sourceTape.editorId === req.user.id`.

This slice adds **no new server endpoints** — it is a pure client of what 008
ships. Clip upload (`…/submissions*`) and the changes-requested poll
(`GET /v1/submissions?editorId=me&status=changesRequested`) are slice 002 and
deliberately absent here.

## Summary

| Method | Path | Status | Called when |
| ------ | ---- | ------ | ----------- |
| POST | `/v1/auth/desktop/token` | unchanged | existing sign-in code exchange |
| GET | `/v1/users/me` | unchanged | existing session restore / sign-in |
| GET | `/v1/users/:userId/source-tapes` | changed (by 008) | every refresh of the queue |
| PUT | `/v1/stations/:stationId/source-tapes/:sourceTapeId` | changed (by 008) | opening a `new` tape; Mark Finished; Move Back to Active |
| GET | presigned `downloadUrl` (S3, not an API route) | unchanged | downloading a tape's audio |

## Unchanged endpoints the flow already calls

### POST `/v1/auth/desktop/token`

Existing desktop code exchange (`PlayolaAPIClient.exchangeCode`). Body
`{ "code": "…", "codeVerifier": "…" }` → `{ "playolaToken": "…" }`. Untouched.

### GET `/v1/users/me`

Existing session check (`PlayolaAPIClient.currentUser`). Response (fields QIE
decodes today plus `id`, which this slice starts decoding — see client-side
changes):

```json
{
  "id": "5d1c9e2f-…",
  "firstName": "Brian",
  "lastName": "Keane",
  "email": "brian@playola.fm"
}
```

## Changed endpoints (008 ships them; QIE starts calling them)

### GET `/v1/users/:userId/source-tapes`

The editor's queue. Auth: self or admin — QIE always passes the signed-in
user's own `id`. Returns a bare array of `SourceTape`, non-rejected only,
`createdAt` DESC.

Query params QIE sends:

| Param | Value | Notes |
| ----- | ----- | ----- |
| `includeStation` | `true` | adds `station: { id, name, curatorName, imageUrl }` per tape |
| `includeSubmissionCounts` | `true` | adds `submissionCounts: { total, readyForReview, changesRequested, approved }` per tape (fetched now, displayed by slice 002 — Decision in Design.md) |
| `limit` / `offset` | default `25` / paged | server clamps limit to `[1, 100]`; QIE keeps requesting the next offset until a page comes back shorter than `limit` |

```json
// GET /v1/users/5d1c9e2f-…/source-tapes?includeStation=true&includeSubmissionCounts=true&limit=25&offset=0
[
  {
    "id": "9a2b4d6e-…",
    "stationId": "77c1f0aa-…",
    "name": "Wildflowers Interview — Tom Petty tribute",
    "durationMS": 3134000,
    "status": "new",
    "editorId": "5d1c9e2f-…",
    "previewUrl": "https://….m4a?X-Amz-…",
    "downloadUrl": "https://….wav?X-Amz-…",
    "createdAt": "2026-12-14T21:00:00.000Z",
    "updatedAt": "2026-12-14T21:00:00.000Z",
    "station": {
      "id": "77c1f0aa-…",
      "name": "Bri Bagwell Radio",
      "curatorName": "Bri Bagwell",
      "imageUrl": "https://…"
    },
    "submissionCounts": {
      "total": 0,
      "readyForReview": 0,
      "changesRequested": 0,
      "approved": 0
    }
  }
]
```

`status` is one of `new`, `inProgress`, `processingCompleted` (`rejected` tapes
are never returned here). The queue window buckets `new`/`inProgress` into
ACTIVE and `processingCompleted` into FINISHED on every refresh — the server
response is always the truth; QIE never caches review state as truth (a cached
copy of the last list may render while offline, clearly labelled as stale).

### PUT `/v1/stations/:stationId/source-tapes/:sourceTapeId`

Auth: admin for any field; the tape's editor may send **only** `status`. QIE
only ever sends `status`. Accepted values for an editor: `inProgress` and
`processingCompleted` — both directions between those two work (the 008 guard
is value-based; the only state guard is that any `status` change on a
`rejected` tape returns `409`).

QIE sends it in three places:

```json
// first open of a `new` tape (new → inProgress)
{ "status": "inProgress" }

// "Mark Finished" (→ processingCompleted)
{ "status": "processingCompleted" }

// "Move Back to Active" on a finished tape (→ inProgress)
{ "status": "inProgress" }
```

Response: `200` with the full `SourceTape` shape above (no includes). Errors:
`400` any other value or extra keys, `403` a non-admin sending anything but
`status`, `404` not the editor's tape / wrong station, `409` the tape is
`rejected` on Playola — QIE surfaces 409 as "This sourcetape was removed on
Playola", refreshes the list, and keeps the local `.pie` and its edits
(screen A10).

### Presigned `downloadUrl` (S3 GET, not an API route)

Auto-download and the per-row Download button GET the tape's `downloadUrl`
from the most recent list response. Presigned URLs expire, so a download that
starts from a stale list may get S3 `403`: QIE then re-fetches the list once
to get a fresh URL and retries once; a second failure shows the row's
"Download failed" state with Retry Download (screen A1). Downloads are staged
to a temporary file and moved into place only when complete.

## Client-side model changes (QIE)

- `PlayolaUser` gains `id: String` (decoded from `GET /v1/users/me`; required
  to build the `/v1/users/:userId/source-tapes` path). Stored with the rest of
  the restored session.
- New `Decodable` models mirroring the response above: `SourceTape` (with
  optional `station`, `submissionCounts`), `SourceTapeStation`,
  `SubmissionCounts`.
- `PlayolaAPIClient` gains two request builders following the existing
  pattern: `userSourceTapes(userId:limit:offset:)` and
  `updateSourceTapeStatus(stationId:sourceTapeId:status:)`.

## Refresh triggers (all hit the same GET)

Launch (when signed in), app foreground, the queue window's Refresh button,
and a 60-second timer that runs only while the queue window is open. No
websockets. Failures show the "Can't reach Playola" banner with "trying again
in 1 minute" (screen A5) — the timer keeps running; there is no separate retry
backoff.
