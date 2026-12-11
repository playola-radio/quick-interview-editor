# 001 — Sourcetapes inbox: API contract

Every request this design makes. All Playola endpoints are owned by the **playola** repo
(`server/`, read at `origin/develop` @ `0fb3f9bd087d7e21e3ff7a8b84b957b46271eae5`).
**No endpoint is added or changed on the server** (Decision 10).

Base URL per environment comes from `PlayolaEnvironment.baseURL` (production
`https://admin-api.playola.fm`, staging `https://admin-api-staging.playola.fm`, local
`http://localhost:10020`). Every Playola request sends `Authorization: Bearer <playolaToken>`,
except the token exchange. A `401` from any Playola request means signed out (no refresh), exactly
as sign-in handles it today. Redirects are never followed (`PlayolaNoRedirectDelegate`).

## 1. `POST /v1/auth/desktop/token` — unchanged

Already made by sign-in (`PlayolaAPIRequests.exchange`). Listed because the inbox starts on sign-in.

Request:

```json
{ "code": "c6Yp…", "codeVerifier": "q3Jk…" }
```

Response `200`:

```json
{ "playolaToken": "eyJhbGciOi…" }
```

## 2. `GET /v1/users/me` — unchanged on the server, client decodes one more field

Already made by sign-in (`PlayolaAPIRequests.currentUser`). Source: `server/src/api/user/user.api.docs.yaml`.

Response `200`:

```json
{
  "id": "fe4019e3-60f7-4d0e-ae77-1403f3bc3150",
  "firstName": "Jane",
  "lastName": "Doe",
  "email": "jane@example.com"
}
```

**Client change:** `PlayolaUser` (`Models/PlayolaAccount.swift`) decodes `id` (UUID) as well. It
keys the app's sourcetape storage per signed-in user (see `ModelChanges.md`). Other fields the
server returns stay ignored.

Errors: `401` signed out; `404`/`500` → `PlayolaAPIError.badStatus`.

## 3. `GET /v1/users/me/source-tapes?limit=100&offset=<n>` — unchanged, newly called by the app

Source: `server/src/api/user/user.api.docs.yaml`, `server/src/api/user/ENDPOINTS.md`,
`SourceTape` schema in `server/src/api/sourceTapes/sourceTapes.api.docs.yaml`.

Returns the signed-in user's sourcetapes where they are the editor, across all stations, excluding
rejected ones, newest first (`createdAt` desc, ties by `id`). `limit` 1–100 (default 25), `offset` ≥ 0
(default 0). Any other query parameter → `400`.

The app calls it:

- **On every check** (launch once signed in, sign-in, environment switch, hourly, Check Now, Try
  Again): pages with `limit=100`, `offset` 0, 100, 200… until a page returns fewer than 100 items.
  If the scan spanned more than one page and any sourcetape the app knew about is missing, the app
  runs the full scan once more within the same check and treats as removed only ids missing from
  both scans (single-page scans of fewer than 100 items are atomic and need no second scan).
- **Right before each download**: pages the same way until it finds that sourcetape's `id` (it is
  almost always on the first page, because new sourcetapes are newest), and uses that item's
  `downloadUrl` immediately. Not found → the sourcetape was removed; it is not downloaded.

Response `200` (a bare array):

```json
[
  {
    "id": "0b6f2a4e-6a1d-4f7e-9a3c-2d1f5b8e7c90",
    "stationId": "5c1e8d2a-3b4f-4a6e-8d9c-1f2e3a4b5c6d",
    "name": "Wildflowers Interview — Tom Petty tribute",
    "durationMS": 3134000,
    "status": "new",
    "editorId": "fe4019e3-60f7-4d0e-ae77-1403f3bc3150",
    "previewUrl": "https://playola-source-tapes-preview.s3.amazonaws.com/…m4a?X-Amz-Expires=300&X-Amz-Signature=…",
    "downloadUrl": "https://playola-source-tapes.s3.amazonaws.com/…wav?X-Amz-Expires=300&X-Amz-Signature=…",
    "createdAt": "2026-12-02T16:41:07.000Z",
    "updatedAt": "2026-12-02T16:41:07.000Z"
  }
]
```

Fields the app reads: `id`, `name`, `durationMS`, `createdAt`, `downloadUrl`. It ignores `stationId`,
`status` (catalog lifecycle, not the editor's progress), `editorId` (always the caller here),
`previewUrl` and `updatedAt`.

Errors: `400` bad query (a bug — logged, shown as "Couldn't reach Playola"), `401` signed out,
`403` (cannot happen for `me`; treated like `400`), network failure → screen A5.

**Client change:** a new `SourceTape` `Decodable` with only the five fields read (`id: UUID`,
`name: String`, `durationMS: Int`, `createdAt: Date` (ISO 8601 with fractional seconds),
`downloadUrl: URL`), and a new `PlayolaAPIClient.sourceTapes(environment, token, offset) async
throws -> [SourceTape]` endpoint alongside `currentUser`, reusing its `send`, logging and 401 rules.

## 4. `GET <downloadUrl>` — Amazon S3, not Playola

The presigned link from request 3, fetched **without** the Playola token or any other auth header
(the token is never sent anywhere but Playola) in a plain ephemeral `URLSession`. The link expires
300 seconds after the list request that produced it; S3 checks expiry when the download starts, so
a long download that started in time finishes. The link is never written to disk.

Response `200`: the original audio file as uploaded — WAV or M4A (`Content-Type` from S3). Size up
to ~1 GB for a 2-hour WAV.

Errors: `403` (link expired or revoked) → re-read the list for a fresh link and start again, once;
other failures → row shows "Download failed" with Retry (screen A1). A partial download is thrown
away; downloads restart, never resume.
