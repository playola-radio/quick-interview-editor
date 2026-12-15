# 001 — Stored model changes

All changes are client-side (QuickInterviewEditor). The server's models are
008's business and unchanged by this slice.

## `.pie` `ProjectFile`: schema v2 → v4

`ProjectFile.currentSchemaVersion` goes from `2` to `4` and
`maximumReadableSchemaVersion` from `3` to `4`.

**Why skip 3:** every shipped build already reads up to v3
(`maximumReadableSchemaVersion = 3`), so a v3 file with new fields would open
in an old build and be silently **rewritten without them** on save — the
Playola link would vanish from a linked project. Writing v4 makes old builds
refuse the file with the existing friendly unsupported-schema error instead of
corrupting it. Projects without a Playola link still open in old builds only
if they remain v2 — they don't: every save from the new build writes v4, which
is the standard cost of a format bump and matches how v2 was introduced.

### New field: `playolaLink: PlayolaTapeLink?`

`nil` for every locally imported project (the decoder defaults it, so v2/v3
files migrate for free). Set once when a sourcetape's `.pie` is created from
the queue and never edited afterwards.

| Field | Type | Nullable | Source of value |
| ----- | ---- | -------- | --------------- |
| environment | enum `production`/`staging`/`local` | No | the `PlayolaEnvironment` the tape was fetched from (prevents cross-server id collisions) |
| stationId | String (UUID) | No | list response `stationId` |
| sourceTapeId | String (UUID) | No | list response `id` |
| stationName | String | No | list response `station.name` — display fallback only (window subtitle while offline); the list response wins whenever present |
| sourceTapeName | String | No | list response `name` — same fallback role |

Review state (`status`, `submissionCounts`) is **never** stored in the `.pie`:
the server is the single source of truth and the queue always re-fetches it.

### Considered and dropped: a reserved `clipUploads` key in v4

An empty `clipUploads: [String: ClipUploadRecord]` map was reserved in v4 so
slice 002 (clip upload) could write upload records without another format
break. Dropped: an 001 build knows none of the record's fields, so opening a
002 project and saving would silently erase its upload records — the exact
corruption the v4 bump exists to prevent. Slice 002 adds its upload records
with a bump to v5 instead; 001 builds then refuse the file with the existing
friendly unsupported-schema error (already tested in PR 1) rather than
corrupting it.

## New sidecar: `tape-index.json` (Application Support)

`~/Library/Application Support/Playola Interview Editor/tape-index.json` —
one file mapping server tapes to local `.pie` packages, so the queue can tell
"not downloaded / downloaded / project created" without opening every project.
Written atomically (temp file + rename), same pattern as the existing
per-file sidecar store.

```json
{
  "schemaVersion": 1,
  "entries": [
    {
      "environment": "production",
      "sourceTapeId": "9a2b4d6e-…",
      "stationId": "77c1f0aa-…",
      "audioPath": "Playola Sourcetapes/9a2b4d6e-….wav",
      "downloadedAt": "2026-12-14T21:04:00.000Z",
      "piePath": "/Users/…/Wildflowers Interview.pie"
    }
  ]
}
```

| Field | Type | Nullable | Source of value |
| ----- | ---- | -------- | --------------- |
| environment | String enum | No | the environment the tape was listed from; entries are keyed by (environment, sourceTapeId) |
| sourceTapeId | String (UUID) | No | list response `id` |
| stationId | String (UUID) | No | list response `stationId` (needed to build the status PUT path without a list round-trip) |
| audioPath | String, relative to Application Support | Yes | where the downloaded original audio landed; `nil` until a download completes (downloads stage to a temp file first) |
| downloadedAt | Date | Yes | set when the staged download is moved into place |
| piePath | String (absolute) | Yes | set when the tape is first opened and its `.pie` is autosaved; the file may have been moved or deleted by the user, so every read re-checks existence and falls back to "downloaded, no project yet" |

Downloaded originals live under
`Application Support/Playola Interview Editor/Playola Sourcetapes/<environment>/<sourceTapeId>.<ext>`
— the environment segment matches the index key, so the same tape id on two
servers never shares a file — owned by the app, deleted when their entry is
pruned.

## New local preference

`autoDownloadNewSourcetapes: Bool`, default `true` — the Settings checkbox
(screen D1). Plain `@Shared(.appStorage(…))` key; no file format involved.

## Fields considered and left out

- **`tape-index.json` tape/station names or review status** — server truth,
  re-fetched every refresh; names additionally live in the `.pie`'s
  `playolaLink` as an offline display fallback. Storing them here would be a
  third copy.
- **Presigned `previewUrl`/`downloadUrl` anywhere** — they expire; always
  taken from the freshest list response.
- **A local "done"/"seen" flag per tape** (prior art #130 stored one) —
  superseded: finished-ness is the server's `processingCompleted`, nothing
  local.
- **A reserved `clipUploads` key** — see "Considered and dropped" above; 002
  defines its upload records with its own v5 bump.
- **A `lastRefreshedAt` stored value** — derivable from the in-memory fetch;
  the "Checked just now" line is model state, not persistence.
