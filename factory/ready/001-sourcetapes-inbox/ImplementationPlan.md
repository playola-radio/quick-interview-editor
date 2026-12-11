# 001-sourcetapes-inbox — Implementation plan

The design files beside this plan are the truth; this plan only says how to build them.

Four PRs, each merged straight to `main` (Decision 13) and each leaving the app shippable. PR 1 adds
the Sourcetapes window, the list and its checks: rows wait, nothing is processed yet, and production
has no sourcetapes. PR 2 adds the background processing. PR 3 makes a sourcetape's editing window
app-managed. PR 4 adds the row menu, Process Again From Scratch… and the notification. All
cross-window state lives in one `@Shared` file per server and user (`sourcetapes.json`, see
`ModelChanges.md`). The app-scoped `SourcetapeInbox` owns checking and processing, and it is held as
`@State` in `QuickInterviewEditorApp` next to `PlayolaSessionModel`, so it keeps running with every
window closed. Every Swift change follows the repo's `CLAUDE.md`:
- invoke the matching `pfw-*` skills before writing code (`pfw-observable-models`,
  `pfw-dependencies`, `pfw-sharing`, `pfw-testing`, `pfw-custom-dump`,
  `pfw-identified-collections`, `pfw-modern-swiftui`, `pfw-issue-reporting`);
- views hold no logic;
- tests use Swift Testing with `expectNoDifference`, and never `Task.sleep`;
- every PR adds one `changelog.d/<name>.md` fragment and never edits `CHANGELOG.md`;
- run `make test-fast`, `make format-check` and `make lint` before pushing. `project.pbxproj` is checked in, so run `make generate` in `QuickInterviewEditor/` after adding or deleting Swift files (every PR here does), and commit the result.

The Playola server is our own, and DEBUG builds can already point at a locally run server
(`PlayolaEnvironment.local`), so no demo stand-in is needed.

Decisions made while planning (also recorded in `Design.md`, Decisions 18–24):

- **Import Local Audio File…** in the Sourcetapes window does what File ▸ New does today. It opens an
  empty project window with its existing file picker and drop zone. **Open Project File…** shows
  today's Open panel.
- **Transcript cache:** sourcetapes use the transcript cache the way manual imports do. A
  "Suggestions failed" Retry therefore re-runs only the suggestions. Process Again From Scratch…
  ignores the cache.
- **Open Recent:** sourcetape projects are kept out of File ▸ Open Recent, which stays a list of local
  projects.
- **Couldn't save (B2):** this covers failures while the app builds the project to save. If macOS
  fails to write the built file to disk, it shows its own standard save-error alert.
- **Last user offline:** the app remembers the last signed-in user's id for each server, so the last
  list still shows when the app is launched offline. Signing out forgets it.
- **No welcome screen in project windows:** an empty project window goes straight to the file picker
  and drop zone. Signing in lives in the Sourcetapes window.

| PR | Title | Depends on | Hard |
|---|---|---|---|
| 1 | feature: show your Playola sourcetapes in their own window, checked every hour | — | no |
| 2 | feature: download, transcribe and find cut suggestions for each sourcetape automatically | 1 | yes |
| 3 | feature: edit a sourcetape in a window named after it that never asks to save | 2 | no |
| 4 | feature: right-click a sourcetape to retry or start it over, and get notified when one is ready | 3 | no |

## PR 1 — feature: show your Playola sourcetapes in their own window, checked every hour

When the app launches, the Sourcetapes window opens instead of an empty project window. It lists the
signed-in editor's Playola sourcetapes in To Do and Done, and checks Playola at launch, every hour and
on Check Now. Rows can be marked done and not done. A list that shrinks on Playola follows Decision 8.
Rows sit at "Waiting" until PR 2 processes them. The project window's welcome screen is removed, and
the Sourcetapes window owns signing in.

**Changes**

- **User id.** `Models/PlayolaAccount.swift`: add `let id: UUID` to `PlayolaUser`. Decoding already
- uses the `/v1/users/me` response, which carries `id`. Update every `PlayolaUser(...)` in the tests,
- and change `"id":"u1"` in `PlayolaAPIClientTests.swift` to a valid UUID string.
- **User-load failure flag.** `PlayolaAccount`: add `var userLoadFailed = false`. `PlayolaSessionModel`
- sets it to true in `loadCurrentUser`'s generic (non-401) `catch`, after a new `guard
- isCurrent(environment, generation) else { return }`, so a stale failed load from an earlier
- session or server never touches the new account. `setStatus` resets it to false. That `catch` writes
- the flag only when it is not already true (`if !account.userLoadFailed { $account.withLock {...} }`),
- because `withLock` emits on `$account.publisher` even when the value is unchanged, so a failed retry
- would otherwise re-emit the same account.
- A failed load leaves the status at `.signedIn(nil)`, so this flag is how the inbox tells "still
- loading `/v1/users/me`" from "could not load it" (offline launch).
- **Remember the last user.** `PlayolaSessionModel.loadCurrentUser`: after a successful
- `currentUser`, write the id to `@Shared(.lastPlayolaUserID(environment))`. This is a new
- `AppStorageKey<String?>` in `State/PlayolaAccountKeys.swift`, keyed
- `"sourcetapes.lastUserID.<environment.rawValue>"`. `setStatus` removes the stored id for the
- environment whenever the new status is `.signedOut`, which covers `signOutTapped()` and a 401.
- **Session helpers.** `PlayolaSessionModel` gets two helpers.
- - `func handleUnauthorized(token: String, environment: PlayolaEnvironment, generation: Int? = nil)
- async`. It does what `loadCurrentUser`'s `.unauthorized` branch does today, with these guards:
- 1. return unless `environment == account.environment` and the status is `.signedIn`;
- 2. `let generation = generation ?? self.generation`, captured before any `await`, then
- `guard isCurrent(environment, generation) else { return }` before touching the token store, so
- a stale `loadCurrentUser` never deletes the active session's token;
- 3. read `tokenStore.load(environment)` inside `do/catch` (it is `async throws`; on an error log it
- through `AppLog` and return without signing out) and return unless it still equals `token`, so
- a late 401 for an old token never signs out a newer sign-in;
- 4. `tokenStore.deleteIfMatching`, then return unless `isCurrent(environment, generation)` again;
- 5. `self.generation += 1` and `setStatus(.signedOut(.rejectedByPlayola))`.
- `loadCurrentUser`'s `.unauthorized` branch now calls it and passes its own `generation`. The
- inbox calls it without one.
- - `func retryLoadingUser() async`. It does nothing unless the status is `.signedIn(nil)`,
- `userLoadFailed` is true and a private `isLoadingUser` flag is false. It sets `isLoadingUser` for
- its duration, reads the stored token and re-runs `loadCurrentUser`. It does **not** clear
- `userLoadFailed`: the flag stays true until `currentUser` succeeds and `setStatus(.signedIn(user))`
- resets it. So a retry never emits an account change, and the inbox's `appLaunched()` loop does not
- cancel it. If the token is missing or unreadable it returns with the flag still true.
- **`SourceTape` model.** New `Models/SourceTape.swift`: `struct SourceTape: Decodable, Equatable,
- Sendable, Identifiable`. It has `id: UUID`, `name: String`, `durationMS: Int`, `createdAt: Date` and
- `downloadUrl: URL`. It has its own `init(from:)` that parses `createdAt` from a string, accepting
- ISO 8601 with and without fractional seconds, because `PlayolaAPIClient.send` uses a default
- `JSONDecoder`. Other JSON keys are ignored.
- **List request.** `Core/PlayolaAPIClient.swift`: add
- `var sourceTapes: @Sendable (_ environment: PlayolaEnvironment, _ token: String, _ offset: Int)
- async throws -> [SourceTape]`.
- - It sends `GET /v1/users/me/source-tapes?limit=100&offset=<offset>` through the existing `send`
- helper, so logging, `validated` and the 401 → `.unauthorized` mapping are the same as
- `currentUser`.
- - Add `PlayolaAPIRequests.sourceTapes(...)` next to `currentUser`.
- - `testValue` uses `unimplemented`. Update the three `PlayolaAPIClient(exchangeCode:currentUser:)`
- calls in `PlayolaSessionModelTests.swift` to pass `sourceTapes: { _, _, _ in [] }`.
- - Add `extension PlayolaAPIClient { func allSourceTapes(_ env:, _ token:) async throws ->
- [SourceTape] }`. It pages with offsets 0, 100, 200… until a page has fewer than 100 items, and drops repeated ids
- (keeping the first), because a sourcetape added mid-check can shift a later page and repeat an
- item.
- **Stored list.** New `Models/SourcetapeList.swift`:
- - `struct SourcetapeList: Codable, Equatable { var schemaVersion = 1; var lastCheckedAt: Date?;
- var sourcetapes: IdentifiedArrayOf<SourcetapeEntry> }`;
- - `struct SourcetapeEntry: Codable, Equatable, Identifiable { id, name, durationMS, createdAt,
- wasOpened, doneAt: Date?, removedFromPlayola }`. Field names and meanings are exactly as in
- `ModelChanges.md`.
- - Add a pure `func merging(_ server: [SourceTape]) -> (list: SourcetapeList, removedUnopenedIDs:
- [UUID])`, with no file-system parameter. It applies Decision 8 and the field table:
- - new ids are added;
- - name, duration and date are overwritten;
- - an id that is missing and `wasOpened` gets `removedFromPlayola = true`;
- - an id that is missing and not opened is removed, and its id is returned in
- `removedUnopenedIDs` (every such id, whether or not a `.pie` exists);
- - an id that comes back gets `false`.
- **Folder paths.** New `State/SourcetapeFolder.swift`: `struct SourcetapeFolder: Hashable,
- Sendable { environment; userID; base: URL = Self.base }`.
- - `static let base` is `URL.applicationSupportDirectory.appending(component:
- AppDirectories.folderName, directoryHint: .isDirectory)` plus `Sourcetapes`, built the way
- `ProjectStore.swift` builds its base. `root` is `base/<env>/<userID>/`, using the stored `base`.
- It also has `listURL`, `projectsURL`, `stagingURL` and `projectURL(for id:)`, all under `root`.
- Tests build folders with a fresh temporary `base`, so nothing touches the real Application
- Support folder.
- - `static func location(ofProjectAt url: URL, base: URL = Self.base) -> (folder: SourcetapeFolder,
- id: UUID)?` resolves symlinks on both paths, requires the path to start with `base`, then parses
- `<base>/<env>/<uuid>/projects/<uuid>.pie`. `<env>` must be a real `PlayolaEnvironment` raw value.
- - Add the `SharedKey` `.sourcetapeList(_ folder:)`, a `FileStorageKey<SourcetapeList>` at
- `listURL` that defaults to an empty list. It passes a `JSONEncoder` and `JSONDecoder` with ISO 8601
- dates (the same date strategy `ProjectPackage.projectEncoder()` uses), so the file matches
- `ModelChanges.md`.
- **Done collapsed.** `State/`: add `@Shared(.sourcetapesDoneCollapsed)`, an `AppStorageKey<Bool>`
- with key `"sourcetapesDoneCollapsed"` that defaults to `false`.
- **`SourcetapeInbox`.** New `Views/Pages/Sourcetapes/SourcetapeInbox.swift`, a `@MainActor
- @Observable final class SourcetapeInbox: ViewModel`. It uses
- `@Dependency(\.playolaAPI, \.playolaTokenStore, \.continuousClock, \.date)` and
- `@Shared(.playolaAccount)`, and holds the session. Its `init` takes `base: URL =
- SourcetapeFolder.base` and builds every folder with it.
- - **State:** `folder: SourcetapeFolder?`, `isChecking`, `lastCheckFailed`, a private `generation`
- counter, and the stored `checkTask` and `scheduleTask`.
- - The list is `private var listStorage: Shared<SourcetapeList> = Shared(value:
- SourcetapeList())`, a normal observed property, with `var list: SourcetapeList {
- listStorage.wrappedValue }`. All writes go through `listStorage.withLock`.
- - Whenever `folder` changes it swaps the storage at once: `listStorage = folder.map {
- Shared(.sourcetapeList($0)) } ?? Shared(value: SourcetapeList())`. Do not use
- `$list.load(...)`. It is `async throws`, and it seeds the new key with the old value instead of
- the key's empty default, so a direct switch from user A to user B would leak A's entries.
- Swapping the property also notifies observers.
- - **`appLaunched()`** iterates `$account.publisher.removeDuplicates().values`. For every value it first cancels
- `checkTask` and `scheduleTask`, increments `generation`, sets `isChecking = false` and
- `lastCheckFailed = false` (PR 2 adds its own resets here), and then:
- - `.signedIn(user)` with a user: sets the folder from `user.id` and spawns
- `checkTask = Task { await checkNow() }`. It never awaits the check inside the loop, so the
- loop sees the next account change at once;
- - `.signedIn(nil)` while `userLoadFailed` is false: the user is still loading, so it sets
- `folder = nil` and does nothing else;
- - `.signedIn(nil)` with `userLoadFailed` true (offline launch): sets the folder from
- `lastPlayolaUserID` (nil when none), sets `lastCheckFailed = true` and arms the 5-minute
- schedule. The stored list shows and nothing is fetched or merged;
- - `.signedOut` or `.restoring`: sets `folder = nil`, deleting nothing;
- - an environment change re-points the folder the same way.
- - **`checkNow()`** does one check, and every caller (the loop, the schedule, Check Now, Try Again and
- the File menu item) goes through it. It starts with `guard !Task.isCancelled else { return }`, so a
- cancelled outer `Task { await checkNow() }` that only starts running after a newer check was spawned
- never overwrites the newer `checkTask`. It then returns at once if `isChecking`; otherwise it stores its
- work in `checkTask` and awaits `checkTask?.value`, so `appLaunched()`'s cancel of `checkTask` on
- sign-out or an environment switch also cancels a manual check. It captures `(environment, folder, generation)` first, sets
- `isChecking = true`, and clears it in a `defer` only when `generation` still equals the captured
- one, so a cancelled old check never clears a newer check's flag. It returns without writing
- anything if any captured value no longer matches after an `await`.
- - If the status is `.signedIn(nil)` with `userLoadFailed`, it only calls
- `session.retryLoadingUser()` and returns. A success changes the account, which starts the real
- check through the loop; a failure sets `lastCheckFailed` and re-arms the schedule. Because
- `retryLoadingUser()` leaves `userLoadFailed` true while it runs, the loop does not cancel it,
- and the shown list is never cleared.
- - If the status is `.signedIn(nil)` without `userLoadFailed`, it returns without any request.
- - Otherwise it reads the token with `tokenStore.load(environment)`, calls `allSourceTapes`, merges,
- deletes the `.pie` of each `removedUnopenedIDs` entry when one exists (`FileManager.removeItem`,
- logged on failure through `AppLog`), and sets `lastCheckedAt = date.now`.
- - It ignores a second call while one runs.
- - On `.unauthorized` it calls `session.handleUnauthorized`; any other error sets
- `lastCheckFailed`.
- - **Schedule.** After each check it cancels and re-arms `scheduleTask`, which only sleeps on
- `continuousClock`: 1 hour after a success, 5 minutes after a failure. When the sleep ends it sets
- `checkTask = Task { await checkNow() }` and returns, so a check never runs inside `scheduleTask`.
- - **Done actions.** `markDone(_ id:)` and `markNotDone(_ id:)` write `doneAt` through
- `listStorage.withLock`. PR 2 adds the processing side effects to them. `markOpened(_ id:)` sets
- `wasOpened = true` the same way.
- - **Other helpers.** `projectExists(_ id:) -> Bool` (`FileManager` check on `projectURL(for:)`), and
- `isCheckNowEnabled`: the status is `.signedIn`, `!isChecking`, and not "signed in, loading
- `/v1/users/me`" (`.signedIn(nil)` with `!userLoadFailed`), which counts as checking, so Check Now
- and File ▸ Check for New Sourcetapes stay disabled while the user loads.
- **Window model.** New `Views/Pages/Sourcetapes/SourcetapesPageModel.swift`, `@MainActor
- @Observable final class SourcetapesPageModel: ViewModel`, which takes the `inbox`, the `session`
- and the `launch` model, and uses `@Dependency(\.continuousClock, \.date)`. It holds every string in
- A1–A5, A7 and A10 and the sign-in strings of A2.
- - Computed values:
- - `content` (`.restoring` / `.signedOut` / `.firstCheck` / `.list`). `.restoring` is a blank
- loading view, so the window never flashes the signed-out screen at launch. `.firstCheck` is
- signed in and either (`folder == nil && !account.userLoadFailed`, the user is still loading) or
- (`list.lastCheckedAt == nil`, the list is empty and `!lastCheckFailed`). A failed check, including
- an offline launch with no remembered user, always gives `.list`, so the offline banner, "Not
- checked yet", the "Nothing to do" placeholder and Try Again show. `.list` always has the To Do and Done sections, and a
- `showsNothingToDo` flag draws the "Nothing to do" placeholder inside the To Do section, so
- Done stays visible when To Do is empty (A4);
- - `now`, set from `date.now` and refreshed once a minute by a task started in `viewAppeared()`
- that sleeps on `continuousClock` (cancelled in `viewDisappeared()`);
- - `headerSubtitle`, derived from `now`: "Checked just now · checks every hour" (under a minute),
- "Checked 2 minutes ago · checks every hour", "Checking Playola…" (while `inbox.isChecking`, and also while signed in with the user still loading: `.signedIn(nil)` and `!userLoadFailed`), "Last checked today at 9:14
- AM", and "Not checked yet" when `lastCheckedAt` is nil;
- - `showsOfflineBanner`;
- - the A2 sign-in states: `signedOutNotice` (the `.error` / `.warning` strings below),
- `showsSignInProgress`, `waitingText`, `signedOutMessage`, `signInButtonTitle`,
- `showsSignInButton`, `cancelButtonTitle`, `showsCancelButton`. They read `session.attempt`
- and `account.status`. The strings are exactly the ones `WelcomePageModel` has today: "Finish
- signing in in your browser. This window continues on its own when you're done.", "Waiting for
- Playola…", "Couldn't sign in to Playola. Check your connection and try again." (error), "You
- were signed out of Playola. Sign in again to continue." (warning, when the status is
- `.signedOut(.rejectedByPlayola)` and no sign-in is waiting), "Sign In with Playola…", "Try
- Again" (after a failed attempt) and "Cancel". The A2 body text is the screenshot's;
- - `toDoRows` and `doneRows`, as `[SourcetapeRowState]` with `title`, `lengthText` ("52:14"),
- `addedText` ("Added Dec 2"), `statusText` (a done row reads "Done · Nov 25"),
- `reasonText: String?` (the red line under a failed
- row), `statusTone` (`.ready/.inProgress/.working/.waiting/.failed/.removed/.done`),
- `progress: Double?` and `showsRetry`;
- - `toDoCountText` and `doneCountText` (the "5" and "31" beside the section titles), and
- `isToDoCollapsed`, a plain model property that starts false and is not stored;
- - `showsDoneSearch` (more than 10 done rows, and Done expanded) and `doneSearchText`, filtered
- with `localizedStandardContains`. `doneRows` applies the filter only while `showsDoneSearch` is
- true, and `doneSearchText` is cleared whenever Done drops to 10 or fewer rows or `inbox.folder`
- changes, so a hidden search field never leaves rows filtered out;
- - `noDoneMatchesText`;
- - `selectedRow`: the selected id, or nil when that row is not visible (its section collapsed,
- filtered out, or gone from the list);
- - `isOpenEnabled`: the selected entry's project `.pie` exists (`inbox.projectExists`);
- - `isMarkDoneEnabled` and `markDoneTitle`;
- - `showsSelectionButtons`: false unless `content` is `.list`, so A2 and A3 show only Import Local
- Audio File… and Open Project File… in the footer.
- - In PR 1 the status for a not-done entry is "Waiting · Nth in line", "Waiting for a connection"
- while `lastCheckFailed`, or "Removed from Playola · your edits are kept". N is a 1-based English
- ordinal ("1st", "2nd") counted over every To Do entry that has no project file and no recorded
- failure, newest first, including one that is being processed. So with one entry transcribing, the
- next waiting one reads "Waiting · 2nd in line", as in `sourcetapes--default.png`. To Do is newest
- `createdAt` first. Done is newest `doneAt` first.
- - Actions:
- - `viewAppeared()`, which calls `launch.viewAppeared()` (it guards itself, so the Move-to-
- Applications prompt and the updater start once even though no project window opens at launch)
- and, on every call, sets `now = date.now` and replaces the one-minute `continuousClock` task
- that refreshes `now`. `viewDisappeared()` cancels that task. So closing and reopening the window
- restarts the clock;
- - `rowSelected(_:)`;
- - `checkNowTapped()` and `tryAgainTapped()`, which both call `inbox.checkNow()`;
- - `signInTapped()` and `cancelSignInTapped()`, which call the session;
- - row actions take the row's id, so the right-click menu in PR 4 acts on the clicked row even
- when it is not selected: `openTapped(_ id:)`, `markDoneTapped(_ id:)` and
- `markNotDoneTapped(_ id:)`, which call `inbox.markDone` / `inbox.markNotDone`. The footer
- buttons call `openSelectedTapped()`, `markDoneSelectedTapped()` and
- `markNotDoneSelectedTapped()`, which forward `selectedRow` to them. `openTapped(_:)` is a no-op
- until PR 2;
- - `doneSectionToggled()` and `toDoSectionToggled()`; collapsing a section clears `selectedRow`
- when the selected row is in it;
- - `importLocalAudioTapped()` and `openProjectFileTapped()`, which call new
- `DocumentControllerClient.newDocument()` / `.openDocumentPanel()`
- (`Core/DocumentControllerClient.swift`, live via `NSDocumentController.shared.newDocument(nil)`
- / `.openDocument(nil)`).
- **Window view.** New `Views/Pages/Sourcetapes/SourcetapesPageView.swift`, which draws A1–A5, A7
- and A10 exactly as in the screenshots, with `.preferredColorScheme(.dark)` like the project
- window. It is a `List` with To Do and Done sections. Both are `DisclosureGroup`s bound to the model,
- and each header shows its title and count ("TO DO 5", "DONE 31"). The Done search field sits on
- the trailing side of the Done header row, only when `showsDoneSearch`, as in
- `sourcetapes--done-expanded.png`. Return and double-click call `openSelectedTapped()` /
- `openTapped(id)`, which are no-ops until PR 2. The footer buttons match A1, with Open as
- `.defaultAction`, and the Mark as Done and Open buttons hidden when `showsSelectionButtons` is
- false.
- **App wiring.** `QuickInterviewEditorApp.swift`:
- - move `launch` from its inline `@State private var launch = AppLaunchModel()` into `init()`
- (`let launch = AppLaunchModel(); _launch = State(initialValue: launch)`), so the one instance is
- shared with `sourcetapesPage` (and with the inbox in PR 2);
- - add `@State inbox` and `@State sourcetapesPage`, started in `init()` next to
- `session.appLaunched()` (skipped when `isRunningUnitTests`);
- - add the scene `Window("Sourcetapes", id: "sourcetapes") { SourcetapesPageView(model:
- sourcetapesPage) }` declared **before** `DocumentGroup`, with
- `.keyboardShortcut("0", modifiers: [.command, .shift])` and `.defaultLaunchBehavior(.presented)`.
- SwiftUI's automatic Window-menu item becomes Window ▸ Sourcetapes ⇧⌘0.
- **Launch and Dock.** `AppDelegate`:
- - `applicationShouldOpenUntitledFile(_:)` returns `false`, so no empty project opens at launch;
- - `applicationShouldHandleReopen(_:hasVisibleWindows:)` with no visible windows calls
- `SourcetapesWindow.show()` inside `MainActor.assumeIsolated` (this callback is nonisolated on the
- CI SDK, like `removePlainSave` above) and returns `false`. `SourcetapesWindow.show()` is a new
- `Documents/SourcetapesWindow.swift` helper that performs the Window-menu item whose title is
- "Sourcetapes" and whose key equivalent is `0` with ⇧⌘. `NSApp.windowsMenu` also lists an item
- for the open window, with the same title, and a local project could be named "Sourcetapes", so
- matching the title alone is not enough.
- **File menu.** New `Views/Commands/SourcetapeCommands.swift`: `CommandGroup(after: .newItem)` with
- "Check for New Sourcetapes" (no shortcut), as in `menus--sourcetapes.png`. It calls
- `inbox.checkNow()` and is disabled when `!inbox.isCheckNowEnabled`, so it is also disabled while
- restoring. Add it to `.commands`.
- **Remove the project window's welcome screen.**
- - Delete `Views/Pages/Welcome/WelcomePageModel.swift`, `WelcomePageView.swift` and
- `QuickInterviewEditorTests/Views/Pages/Welcome/WelcomePageTests.swift`.
- - `Views/Pages/Project/ProjectHostView.swift`: remove the `welcome` state, the `session`
- parameter of `init` (and the call site in `QuickInterviewEditorApp`), and the gate switch. `content`
- becomes: `ModelSetupView` when `launch.showsModelSetup(for: model)` and `launch.modelSetup` exists,
- otherwise `ProjectView`. An empty window opened while signed out therefore shows its file picker
- and drop zone straight away.
- - `AppLaunchModel`: add `func showsModelSetup(for project: ProjectModel) -> Bool`, true only when
- `phase == .modelSetup` and the project is empty (`project.phase == .empty`). A project that is
- already loaded, such as an opened sourcetape, is never held behind model setup. Keep
- `showsModelSetup` for the other callers.
- `changelog.d/sourcetapes-window.md`.

**Tests**

- `TESTS/Models/SourceTapeTests.swift`:
- - decodes the `ApiContract.md` example, including fractional-second dates, and also a whole-second
- date, and ignores unknown keys;
- - `PlayolaUser` decodes `id`.
- `TESTS/Core/PlayolaAPIClientTests.swift`:
- - the request has path `/v1/users/me/source-tapes`, query `limit=100&offset=200` and the bearer
- header;
- - a 401 throws `.unauthorized`;
- - `allSourceTapes` stops after a page of fewer than 100, joining 100 + 37 items, and drops an id
- that repeats across pages;
- - the existing `currentUser` test uses a UUID id.
- `TESTS/Models/SourcetapeListTests.swift`:
- - merge adds new entries;
- - merge overwrites name, duration and date and keeps `doneAt` / `wasOpened`;
- - a missing opened entry becomes removed;
- - a missing unopened entry is dropped and listed in `removedUnopenedIDs`, whether or not a project exists;
- - a removed entry that returns is cleared;
- - the encoded file writes ISO 8601 dates and decodes the `ModelChanges.md` example.
- `TESTS/State/SourcetapeFolderTests.swift`:
- - `location(ofProjectAt:base:)` round-trips `projectURL(for:)` against a temporary base, and
- `root` / `projectsURL` / `stagingURL` all sit under the folder's own `base`;
- - it returns nil for a path outside the base, even when the trailing components look right, and
- for an unknown environment name.
- `TESTS/Views/Pages/Sourcetapes/SourcetapeInboxTests.swift`, with in-memory `FileStorage` via
- `@_spi(Internals) import Sharing` and `ImmediateClock` / `TestClock`. One shared helper builds the
- inbox with its dependency overrides and a fresh temporary `base` directory per test (so parallel
- tests never share files, and nothing touches the real Application Support folder); later PRs add
- their new clients to it:
- - signing in with a user triggers a check and writes the list and `lastCheckedAt`;
- - `.signedIn(nil)` while the user is loading makes no request and opens no folder;
- - user B signing in after user A signed out never opens or changes user A's folder;
- - `.signedIn(nil)` with `userLoadFailed` shows `lastPlayolaUserID`'s list read-only, marks
- `lastCheckFailed`, and merges nothing; a successful `retryLoadingUser` then runs the real check;
- - a slow check does not block the loop: signing out during a check cancels it, and its result never
- reaches the list, and an environment switch does the same;
- - signing out resets `list` to an empty unkeyed list and keeps the file on disk;
- - going straight from user A's folder to user B's (no signed-out step between, as when an offline
- launch loaded `lastPlayolaUserID` and the retry then resolves another user) gives B the empty
- default, never A's entries, and a view that only reads `list` is notified of the swap;
- - signing out mid-check and signing back in leaves `isChecking` false, and the next check runs;
- - a manual `checkNow()` (as Check Now and Try Again call it) in flight is cancelled by a sign-out or
- an environment switch, and its result never reaches the list;
- - `retryLoadingUser()` failing while offline does not make `appLaunched()` cancel anything or reset
- state: the folder, `generation`, `checkTask` and `scheduleTask` stay as they were;
- - an offline launch recovers by itself: after 5 minutes `retryLoadingUser` runs, and its own
- progress does not cancel it (`userLoadFailed` stays true until it succeeds);
- - Try Again while offline keeps the shown list (no reset, no first-check state);
- - a check failure sets `lastCheckFailed` and re-checks after 5 minutes;
- - a success re-checks after 1 hour;
- - a 401 signs out through `handleUnauthorized`;
- - a second `checkNow` during a check is ignored, and a `checkNow()` entered from an already-cancelled
- task returns without touching `isChecking` or the newer `checkTask`;
- - another user or another environment uses another folder;
- - `markDone` / `markNotDone` write `doneAt`;
- - `isCheckNowEnabled` is false while restoring, signed out, checking, and signed in with the user
- still loading (`.signedIn(nil)`, `userLoadFailed` false), and true again once `userLoadFailed` is set.
- `TESTS/Views/Pages/Sourcetapes/SourcetapesPageTests.swift`:
- - `content` for restoring, signed out, first check (no stored list, checking), list with a
- "Nothing to do" placeholder and Done still visible, and list;
- - an offline launch with no remembered user (`.signedIn(nil)`, `userLoadFailed`, no folder) gives
- `.list` with the offline banner, "Not checked yet" and Try Again, not `.firstCheck`;
- - the A2 notice, waiting, Cancel, Try Again and sign-in strings for each `session.attempt` and
- `.rejectedByPlayola`;
- - `headerSubtitle` in its five forms (including "Checked just now"), using a fixed `date` and
- `calendar`, and it moves on after `TestClock` advances a minute; it reads "Checking Playola…"
- (not "Not checked yet") while signed in with the user still loading;
- - `viewAppeared()` → `viewDisappeared()` → `viewAppeared()` restarts the one-minute refresh and
- sets `now` again, and `launch.viewAppeared()` still runs once;
- - row texts "52:14", "Added Dec 2", "Done · Nov 25", "Waiting for a connection" and
- "Removed from Playola · your edits are kept", and the section counts;
- - "Waiting · Nth in line" counts every To Do entry without a project file or a recorded failure,
- newest first, so the second such entry reads "2nd in line";
- - the row actions take an id, and acting on an unselected row works; the footer actions forward
- `selectedRow`;
- - Mark as Done sets today's `doneAt` and moves the row, and Mark as Not Done moves it back;
- - Done is sorted by `doneAt` desc;
- - the search field shows only above 10 done rows, filtering ignores case and accents, and the
- no-match text is right;
- - with 11 done rows and a non-empty search, marking one Not Done (10 done rows left) shows all 10
- done rows and clears `doneSearchText`; changing `inbox.folder` also clears it;
- - Open and Mark as Done are disabled with nothing selected, and hidden in A2 and A3;
- - `selectedRow` is nil after its section (To Do or Done) is collapsed, or after Done is filtered
- past the selected row;
- - Open is disabled while no project file exists;
- - the Done collapsed state is stored, and the To Do one is not.
- `TESTS/Views/Pages/AppLaunch/…`: `showsModelSetup(for:)` is true only for an empty project while
- models are not ready, and false for a loaded project.
- `TESTS/Views/Pages/PlayolaSession/PlayolaSessionModelTests.swift`:
- - `handleUnauthorized` signs out and deletes only a matching token, bumps `generation`, and does
- nothing when the environment differs, the status is not `.signedIn`, the stored token is no
- longer the one passed in (a late 401 after sign-out and sign-in), or `generation` changed during
- the delete;
- - `handleUnauthorized` called with an already-stale `generation` while signed in with a matching
- token deletes nothing and leaves the status alone; a throwing `tokenStore.load` returns without
- signing out;
- - a failed retry of `loadCurrentUser` while `userLoadFailed` is already true does not write the
- account, so `$account.publisher` does not emit;
- - a failed `/v1/users/me` load from an earlier generation or environment does not set
- `userLoadFailed`;
- - the existing `meNetworkErrorStaysSignedInWithoutUser` expects `PlayolaAccount(environment:
- .production, status: .signedIn(nil), userLoadFailed: true)`;
- - a successful sign-in writes `lastPlayolaUserID`, and signing out or a 401 removes it;
- - a failed `/v1/users/me` load sets `userLoadFailed`, and `retryLoadingUser` is a no-op unless it
- is set;
- - `retryLoadingUser` leaves `userLoadFailed` true while it runs and after a failure, a second call
- during a run is ignored, a missing token leaves it failed, and a success clears it through
- `setStatus`.
- The welcome screen tests are deleted with the screen.

**Screenshots it must match**

- `screenshots/sourcetapes--signed-out.png`
- `screenshots/sourcetapes--first-check.png`
- `screenshots/sourcetapes--nothing-to-do.png`
- `screenshots/sourcetapes--offline.png`
- `screenshots/sourcetapes--done-expanded.png`
- `screenshots/sourcetapes--removed-from-playola.png`

**"Done when" items it delivers**

- 1. Launching the app while signed in opens the Sourcetapes window, not an empty project window.
- 2. Launching while signed out shows "Sign in to get your Playola sourcetapes"; signing in shows the list.
- 3. A sourcetape newly assigned on Playola appears in To Do within an hour, or at once with Check Now or File ▸ Check for New Sourcetapes.
- 8. With more than 10 done sourcetapes, typing in "Search done sourcetapes" filters the Done list by name.
- 16. Signing out and back in as the same user shows the same list with edits and done dates kept; another user or another server shows its own list.
- 18. Closing the Sourcetapes window and choosing Window ▸ Sourcetapes (⇧⌘0), or clicking the Dock icon with no windows open, brings it back.

## PR 2 — feature: download, transcribe and find cut suggestions for each sourcetape automatically

New sourcetapes download, transcribe and get cut suggestions on their own, one at a time with the
newest first, and the rows show progress. A processed sourcetape opens from the list. Downloads go
ahead while speech models install, transcription waits for them, processing works without an
Anthropic key and backfills suggestions once one is added, and pauses when the disk is low.

**Changes**

- **Download client.** New `Core/SourcetapeDownloadClient.swift`:
- `var download: @Sendable (_ url: URL, _ destination: URL) -> AsyncThrowingStream<DownloadEvent,
- Error>`, where `DownloadEvent` is `.progress(Double)` or `.finished`.
- - The caller builds `destination` with the extension taken from `url.pathExtension`
- (`staging/<id>/audio.<ext>`), so `.finished` carries nothing.
- - The live value is built by `SourcetapeDownloadClient.live(configuration: URLSessionConfiguration
- = .ephemeral)`; `liveValue` uses the default. It makes its own `URLSession` from that
- configuration with **no** auth header, and a `URLSessionDownloadTask` with a delegate for
- progress. Progress is `totalBytesWritten / totalBytesExpectedToWrite` clamped to `0...1`, and it
- is not reported while `totalBytesExpectedToWrite <= 0` (`NSURLSessionTransferSizeUnknown` is
- -1). Tests pass a configuration whose `protocolClasses` holds a stub `URLProtocol`, because the
- global `URLProtocol.registerClass` does not reach a session built from `.ephemeral`.
- - In the delegate's `didFinishDownloadingTo`, check the `HTTPURLResponse` status before moving the
- file, because S3 error responses do not reach `didCompleteWithError`. 403 throws
- `SourcetapeDownloadError.linkExpired`; any other non-2xx or failure throws `.failed(String)`,
- with a short reason such as "connection lost". A good file is moved to `destination`.
- - The stream's `onTermination` cancels the task and invalidates the session.
- **Disk space.** New `Core/DiskSpaceClient.swift`: `var availableBytes: @Sendable (URL) throws ->
- Int64`, live via `volumeAvailableCapacityForImportantUsageKey` on the nearest ancestor of the URL
- that exists, so a folder that is not created yet does not throw.
- **Finding one sourcetape.** `Core/PlayolaAPIClient.swift`: add `extension PlayolaAPIClient { func
- sourceTape(id:_ env:_ token:) async throws -> SourceTape? }`. It pages like `allSourceTapes` but
- stops at the first page that contains `id`.
- **Building a project.** New `Core/SourcetapeProjectBuilder.swift`, a dependency client:
- - `build: (BuildRequest, _ onProgress: @Sendable (BuildProgress) -> Void) async throws -> URL` with
- `BuildRequest { audioURL, name, policy: CachePolicy, stagingDirectory, includeSuggestions }`.
- `BuildProgress` is `.transcribing(Double)` or `.findingSuggestions`, and the returned URL is a
- complete `.pie` in staging. It is a structured async call (like `addSuggestions`), not a stream, so
- cancelling the caller's task cancels the build directly, awaits `SuggestionRunModel`'s teardown and
- the `defer` cleanup before `build` returns, and throws `CancellationError`.
- - `.transcribing`'s value is one number in `0...1` across all engine phases. `validPhaseIndex` is
- 1-based (`1...phaseCount`), so it is `(Double(phaseIndex - 1) + min(max(fraction ?? 0, 0), 1)) /
- Double(phaseCount)` from `EngineProgress.validPhaseIndex`, `phaseCount` and `fraction`, clamped to
- `0...1` and kept at the largest value seen so far so the percentage never goes backward. With
- no phase count it is the clamped `fraction` alone.
- - `addSuggestions: (URL /*.pie*/, stagingDirectory) async throws -> URL`.
- - The live builder repeats, without a window, what `ProjectModel.transcribe` →
- `loadCompletedTranscription` does today:
- 1. `SourceFingerprint.make(for:)`;
- 2. `transcriptionQueue.enqueue(TranscriptionJob(source:sourceFingerprint:policy:))`, so it
- shares the 2-slot queue with manual imports;
- 3. map `EngineEvent` progress as above;
- 4. on `.completed`, `SourceFingerprint.contentHash(for:)` on the canonical AIFF.
- - Then it builds the `ProjectSource`. `ProjectModel.TranscriptionInput` is a `private enum`, so
- the shared helper cannot take it. Move the fresh-import branch of
- `ProjectModel.makeProjectSource` into a new `static func ProjectSource.make(originalFileName:
- String, originalPath: String?, sourceFingerprint: String, editPlan: EditPlan,
- canonicalFingerprint: String, canonicalByteCount: Int, importedAt: Date) -> ProjectSource` in
- `Models/ProjectFile.swift`. `ProjectModel` keeps its `switch`, passes `url.lastPathComponent`,
- `url.path` and its floored `date.now` for `.importedSource`, and still handles
- `.bundledCanonical` itself. The builder calls `make` with `originalFileName` = `"<name>.<ext>"`
- (any `/` in the name replaced with `-`, so `lastPathComponent` keeps the whole name) and
- `originalPath = nil`.
- - Then it builds `ProjectFile` with schema version 2 and a plain `EditorDocumentState()`. It must
- not use `ProjectModel.documentSeed`, which reads the old v1.x sidecar.
- - When `includeSuggestions`, it finds suggestions with a `SuggestionRunModel` built exactly as
- `CutSuggestionsPageModel.init` / `EditorModel.wireCutSuggestions` build it. The difference is
- that `currentDocument`, `onApply`, `onCheckpoint` and `onReplacementConfirmed` read and write
- the builder's local `EditorDocumentState`, and `currentOwner` is a
- `SuggestionRecoveryOwner(id: UUID(), documentURL: nil, …)`.
- - Its recovery journal lives in a store of its own, not the shared `SuggestionRecovery` folder:
- `SuggestionRecoveryClient.store(SuggestionRecoveryStore(root: stagingDirectory/"recovery"))`.
- The shared store's `recoverableOrphans` treats a journal with `documentURL == nil` as
- recoverable, so a crash mid-run would otherwise offer "Recover an unfinished search" when the
- rebuilt sourcetape is opened. `staging/` is emptied at launch, which removes any leftover.
- - It wires both `run.resolveAPIKey` (the resolved Anthropic key) and `run.prepare` (through
- `suggestionRecovery.prepare` and `capture`, on the main actor). Their defaults are `{ nil }` and
- a throw, so an unwired run silently does nothing or fails.
- - It awaits `automaticSearchIfNeeded()` and the run's completion (`isRunning` false), then calls
- `try Task.checkCancellation()` straight after, before looking at `run.phase`. When the task is
- cancelled `SuggestionRunModel` pauses the run (`.paused(..., "Search paused.")`) and returns
- normally, so without this a cancel would surface as `SourcetapeBuildError.suggestions`.
- - Anything other than a finished, applied run throws `SourcetapeBuildError.suggestions(message)`:
- `.failed`, `.needsRetry` (what a recoverable failure becomes), `.paused`, `.needsNumbering`, or
- `suggestionBatch == nil`.
- - In a `defer` it discards its recovery journal. Before encoding it clears
- `unfinishedSuggestionRun` and `suggestionRecoveryOwnerID` on the document state, so a built
- project never opens with suggestions locked.
- - Finally it writes the package with `ProjectPackage.encode(file:plan:audio: FileWrapper(url:))`
- and `.write(to:)` into staging, and in a `defer` calls `canonicalAudioStore.remove(...)` on the
- canonical audio the transcription left in `Caches/Canonical/`, so it does not pile up.
- - `addSuggestions` decodes the `.pie` (`ProjectPackage.decode`), runs the same suggestion step on
- its `content`, and re-encodes into staging with a fresh lazy `FileWrapper(url:
- pie/audio/canonical.aiff, options: [])`. It never passes the decoded package's child wrapper back
- into `encode`. It returns that URL.
- **Processing in `SourcetapeInbox`**, one sourcetape at a time. `SourcetapeInbox.init` also takes
- the `launch` model. A single runner loop, `processingTask`, picks the next entry and awaits one
- child task for it, `currentItemTask`, remembering `currentItemID`. A key backfill (below) runs as an
- item the same way. `wakeRunner()` starts the loop only when `processingTask` is nil, so two checks, a
- Retry or a backfill never start a second pipeline. Sign-out and environment changes cancel it, in
- the same place `appLaunched()` cancels `checkTask`, and reset `statuses = [:]`, `pausedForDisk =
- false`, `availableDiskBytes = nil` and `skippedUntilNextCheck = []` next to PR 1's resets.
- - **Queue order.** Entries that are not done, have no `projectURL(for:)` file, have no recorded
- failure, are not in `skippedUntilNextCheck`, and are not `.waitingForModels` while
- `launch.phase != .ready`, newest `createdAt` first. When `lastCheckFailed` is true or the user is
- not signed in, only entries that already have audio in `staging/<id>/` are considered, so a newer
- un-staged entry never blocks an older staged one from building offline.
- - **Per entry:**
- 1. Before a download, check `diskSpace.availableBytes(folder.root) >= 5_000_000_000`, else set
- `pausedForDisk = true`, store the free bytes in `availableDiskBytes` and stop until
- `diskTryAgainTapped()` or the next check. An entry that needs a download (no audio in
- `staging/<id>/`) is only ever picked while signed in and `!lastCheckFailed` (the queue filter
- above); an entry that is already staged is picked regardless, so staged entries still build
- offline. When the check passes, set
- `pausedForDisk = false`.
- 2. If `staging/<id>/` has no audio yet: call `sourceTape(id:)`. A 401 goes to
- `session.handleUnauthorized` and stops the runner. Not found adds the id to
- `skippedUntilNextCheck` (cleared by the next check, whose merge handles the removal) and
- moves on.
- 3. Create `staging/<id>/`, then download into `staging/<id>/audio.<ext>` and show "Downloading
- · N%". On `.linkExpired`, look it up once more and retry. A second failure is "Download
- failed". Any download failure deletes `staging/<id>/`.
- 4. If `launch.phase != .ready`, mark it `.waitingForModels` ("Downloaded · waiting for speech
- models") and go straight on to the next entry, so later sourcetapes keep downloading. The
- queue skips `.waitingForModels` entries while the models are not ready, so the runner does not
- pick the same entry again. `speechModelsReady()` clears every `.waitingForModels` status and
- calls `wakeRunner()`, and the runner then builds each staged entry from the audio already in
- `staging/<id>/`, without downloading again.
- 5. Before building, check the disk threshold again (a download has just used about 1 GB).
- Build with `includeSuggestions` = whether an Anthropic key resolves (`resolveAnthropicAPIKey`
- with `keychain` / `environment`, the same as `CutSuggestionsPageModel.resolvedAPIKey`). The
- runner awaits `build` inside `currentItemTask` and its `onProgress` callback sets
- `statuses[id]` to `.transcribing(N)` ("Transcribing · N%"), then `.findingSuggestions`
- ("Finding cut suggestions"), hopping to the main actor to write it.
- 6. Before committing, confirm `folder` is still the captured folder and the entry still exists
- with `doneAt == nil`. If not, delete `staging/<id>/` and stop. Otherwise create
- `folder.projectsURL` if needed, move the staged `.pie` to `projects/<id>.pie` with
- `FileManager.moveItem`, delete `staging/<id>/`, and bump `summaryRevision`.
- - **Disk pause.** Whenever the runner starts or finishes with nothing left that needs a download or
- a build, it sets `pausedForDisk = false`. So the banner goes away on its own when the last
- waiting sourcetape is marked done or removed on Playola, or when a later check finds space.
- - **Status values.** The in-memory `statuses: [UUID: ProcessingStatus]` holds `.downloading(Double)`,
- `.waitingForModels`, `.transcribing(Double)`, `.findingSuggestions` and
- `.failed(Step, String)`.
- - **Failures.** A failure records `.failed` and the runner moves on, but only when `!Task.isCancelled`:
- a cancelled item (mark done, removal on Playola, sign-out, Process Again) never records a status. A transcription or suggestions
- failure keeps `staging/<id>/` so Retry does not download again; a download failure leaves nothing
- behind. A failure is cleared, and so retried, by the next successful check or by `retryTapped(id)`.
- - **Done actions.** `markDone(id)` cancels `currentItemTask` only when `currentItemID == id`. The
- runner's own cleanup then deletes `staging/<id>/`, nothing is committed, and the loop goes on to
- the next entry at once. When the id is not the current item, `markDone` deletes its staging folder
- itself. In both cases it also clears `statuses[id]` and removes `id` from `skippedUntilNextCheck`,
- so a `.failed` or `.waitingForModels` row marked Done and then Not Done starts clean. `markDone`,
- `markOpened(id)` and `apiKeyMayHaveChanged()` also call `wakeRunner()` when `pausedForDisk` is
- true, so the runner re-evaluates and the disk-pause rule below clears the banner at once.
- `markNotDone(id)` calls `wakeRunner()` so the sourcetape starts at once.
- - **Removed on Playola.** For every id in the merge's `removedUnopenedIDs`, `checkNow()` also cancels
- `currentItemTask` if that id is the current item, deletes `staging/<id>/`, and clears the
- id's `statuses` entry and its `skippedUntilNextCheck` entry (whether or not a `.pie` exists), so a removed sourcetape does not keep about 1 GB of audio. It then calls
- `wakeRunner()`.
- - **Disk Try Again.** `diskTryAgainTapped()` re-reads the free space (updating `availableDiskBytes`,
- which works offline), clears `pausedForDisk` when there is enough, and wakes the runner.
- - **Launch.** `folder` is nil at launch until sign-in resolves, so the sweep runs when a folder is
- first set: the inbox keeps `cleanedStagingFolders: Set<SourcetapeFolder>` and empties a folder's
- `staging/` only if it is not in the set, then inserts it. So each folder's `staging/` is emptied at
- most once per app launch, and a later offline-to-online change of `folder` for the same user never
- wipes an in-session download. A download that was waiting for models is not kept across a
- relaunch.
- - **Retry after a suggestions failure.** It re-runs the build with `.useCache` on the staged audio;
- the transcript comes from the cache.
- **Key backfill.** `SourcetapeInbox.hasAPIKey` is observable and set by `apiKeyMayHaveChanged()`,
- which re-resolves the key. It is called at launch, at every check, and whenever any `SettingsModel`
- saves or clears the key. The mechanism is a notification, so it does not depend on which
- `SettingsModel` instance saved: add `static let apiKeyDidChange = Notification.Name(...)` in
- `SettingsModel.swift` and have `SettingsModel` post it on its injected `notificationCenter` right next to
- each existing `onSaved?()` call (its save and its clear). Both `SettingsModel` and `SourcetapeInbox` get
- `@Dependency(\.notificationCenter)`, a new `NotificationCenter` dependency key (in
- `Core/NotificationCenterDependency.swift`) whose `liveValue` is `.default` and whose `testValue` is a
- fresh `NotificationCenter()`, so parallel tests never see each other's posts. `SourcetapeInbox.appLaunched()` runs one
- more concurrent child task that iterates `notificationCenter.notifications(named:
- SettingsModel.apiKeyDidChange)` and calls `apiKeyMayHaveChanged()` for each. So the Settings window and
- the `SettingsModel` sheet that `CutSuggestionsPageModel.addAPIKeyTapped()` creates (the
- "Ready · no suggestions (no API key)" onboarding path) both update the banner and start the backfill
- at once. No change to either call site is needed. `apiKeyMayHaveChanged()` also clears every
- `.failed(.suggestions, _)` status.
- - When a key now resolves, the backfill runs as an item of the same runner loop, after the queue is
- empty. It picks each entry with `doneAt == nil`, `!removedFromPlayola`, `!wasOpened`, no recorded
- failure, and a `.pie` whose `suggestionBatch == nil` and `cutSuggestions.isEmpty`. For each it
- checks the 5 GB disk threshold first (pausing as in step 1), sets `statuses[id] =
- .findingSuggestions`, and calls `addSuggestions`. It deletes `staging/<id>/` in a `defer`,
- whether the run succeeded, failed or was thrown away. On error it sets `statuses[id] =
- .failed(.suggestions, reason)`, so a failing backfill is not retried in a loop. The failure is
- cleared by the next check, by `apiKeyMayHaveChanged()` or by `retryTapped(id)`.
- `retryTapped(id)` for a suggestions failure whose `.pie` already exists wakes the backfill for
- that id, and for one whose `.pie` does not exist rebuilds from the staged audio.
- - `markOpened(id)` cancels `currentItemTask` when `currentItemID == id` and clears `statuses[id]` if
- it was `.findingSuggestions`, so a superseded backfill stops at once and the row goes straight to
- "In progress · edited …".
- - Just before `FileManager.replaceItemAt` the backfill checks `!wasOpened &&
- !documentOpener.isOpen(projectURL)`; if not, it throws the result away. PR 4's `processAgain`
- cancels a backfill that is working on the same id, because it is the `currentItemTask`.
- - After every committed or replaced `.pie` the inbox bumps `summaryRevision` (observable). The page
- model reads it, so its cached row summaries refresh and the row leaves "Ready · no suggestions
- (no API key)".
- **Speech models.**
- - `AppLaunchModel`: add `var onReady: (() -> Void)?`, called when `phase` becomes `.ready` (inside
- the `setup.onReady` closure that sets it). The App wires it to `inbox.speechModelsReady()`.
- - `ModelSetupModel.viewAppeared()` returns at once if `isDownloading`, so the app start and a
- project window can both call it safely.
- - `QuickInterviewEditorApp.init()` starts `Task { await launch.modelSetup?.viewAppeared() }` (skipped
- when `isRunningUnitTests`), so `launch.phase` becomes `.ready` at launch when the models are
- already installed, before the inbox processes anything.
- - **Install… sheet.** New `Views/Pages/ModelSetup/ModelSetupSheetView.swift` wraps `ModelSetupView`
- with a Close button (title from `SourcetapesPageModel.closeButtonTitle`). Close hides the sheet and
- does not cancel a running download. `SourcetapesPageModel` keeps a private
- `installSheetRequested` flag, set by `installTapped()` and cleared by
- `closeInstallSheetTapped()`. `isInstallSheetPresented` is a computed property with a setter:
- its getter is `installSheetRequested && launch.phase != .ready`, so the sheet closes itself when
- the models become ready, in a model test and with no `.onChange` in the view.
- **Opening.** New `Core/DocumentOpenerClient.swift` with
- `open: @MainActor (URL) async -> Bool`, live
- `NSDocumentController.shared.openDocument(withContentsOf:display: true)`, which brings an already
- open document to the front. If that throws, the live value shows the standard macOS error with
- `NSDocumentController.shared.presentError(error)` and returns false, so a damaged `.pie` is
- reported rather than silently ignored. Also `isOpen: @MainActor (URL) -> Bool`
- (`NSDocumentController.shared.document(for:) != nil`). `SourcetapesPageModel.openTapped(_ id:)`
- calls `open` first and calls `inbox.markOpened(id)` only when it returned true, so a failed open
- never flips the row to "In progress". A sourcetape window is never held behind model setup (PR 1's
- `showsModelSetup(for:)`).
- **Rows** (`SourcetapesPageModel`): add the A1 / A6 / A9 statuses.
- - "Ready · 9 suggestions" (or "Ready · 1 suggestion"), "Ready · no suggestions (no API key)" and
- "In progress · edited yesterday" come from a new `ProjectPackage.readSummary(at:) ->
- (suggestionCount: Int, hasBatch: Bool, modified: Date)?`, which reads only `project.json`; `modified`
- is that file's modification date. It is called for rows whose project exists and is cached by
- `summaryRevision` and that date.
- - A processed row with `hasBatch == false` reads "Ready · no suggestions (no API key)" only while
- `!hasAPIKey`. With a key it reads the processing status when one exists ("Finding cut
- suggestions", or "Suggestions failed" with the reason and Retry), and otherwise "Ready · no
- suggestions".
- - Also "Downloading · 63%", "Transcribing · 42%", "Finding cut suggestions", "Downloaded · waiting
- for speech models", "Download failed" / "Transcription failed" / "Suggestions failed" with the
- reason in `reasonText` and Retry, and "Paused · not enough disk space".
- - Banners, all shown only when `content == .list` (never on A2 or A3):
- - models installing, with the percentage from `launch.modelSetup.progressFraction`;
- - "Speech models aren't installed." with Install…, which presents the sheet above. Shown only
- when `launch.phase == .modelSetup` and `launch.modelSetup?.phase` is `.failed` (not installed
- and not downloading). `ModelSetupModel.phase` starts at `.checking` until its first
- `viewAppeared()` runs, and the banner stays hidden then, so it never flashes on a launch where
- the models are already installed;
- - no API key (`!inbox.hasAPIKey`), with Open Settings…, which uses the `openSettings` environment
- action;
- - low disk, with `inbox.availableDiskBytes` formatted by `ByteCountFormatter` and Try Again
- (`diskTryAgainTapped()`).
- - Open is enabled whenever the selected entry's project `.pie` exists (PR 1's `isOpenEnabled`),
- which covers ready, in-progress, removed, and processed done rows.
- `changelog.d/sourcetapes-processing.md`.
- **Review focus** (pay extra attention): the headless `SuggestionRunModel` wiring, which has to match what the editor does without sharing its recovery owner; the single-runner guarantee: two checks, a key backfill or a Retry during a run never start a second pipeline; never writing to a `.pie` whose window is open; cancelling cleanly on sign-out.

**Tests**

- Update PR 1's `SourcetapeInboxTests` helper to override the new download, builder, disk and opener
- clients with no-op stubs, so PR 1's tests no longer trip an `unimplemented` double.
- `TESTS/Core/SourcetapeDownloadClientTests.swift`, built with `SourcetapeDownloadClient.live(
- configuration:)` and a configuration whose `protocolClasses` is a stub `URLProtocol`: a 200 moves
- the file and ends with `.finished`; a 403 throws `.linkExpired`; another non-2xx throws `.failed`;
- progress stays within `0...1` and is not reported when the total size is unknown.
- `TESTS/Core/PlayolaAPIClientTests.swift` (added to): `sourceTape(id:)` stops at the first page that
- has the id and returns nil after a short page without it.
- `TESTS/Core/SourcetapeProjectBuilderTests.swift`, with a stub `transcriptionQueue` that emits
- `Fixtures.transcriptionResult` and a stub `cutSuggest`, and a temporary staging directory:
- - `build` calls `onProgress` with transcribing progress, then `.findingSuggestions`, and returns the
- `.pie` URL. The package decodes, and `originalFileName`
- is name + extension (a `/` in the name becomes `-`) with `originalPath` nil;
- - progress across engine phases is 1-based and never goes backward: phase 1 of 3 at 0.0 gives 0.0,
- phase 1 of 3 at 0.9 gives 0.3, phase 2 of 3 at 0.1 gives about 0.367, and phase 3 of 3 at 1.0
- gives 1.0, always within `0...1`;
- - the recovery journal is written under `staging/recovery`, and the shared `SuggestionRecovery`
- folder is not touched;
- - suggestions land in `content.cutSuggestions` and `suggestionBatch`, and
- `unfinishedSuggestionRun` is nil;
- - `includeSuggestions: false` leaves both empty;
- - a failing suggester, a recoverable failure that ends in `.needsRetry`, and a missing API key
- each throw `.suggestions` and write no package;
- - cancelling the build task mid-suggestions throws `CancellationError`, not
- `SourcetapeBuildError.suggestions`, and by the time `await task.value` returns the run's pause
- and journal discard and the canonical-audio removal have finished;
- - the canonical audio is removed from the canonical store after a build;
- - `addSuggestions` keeps the plan and audio and adds suggestions, and its output decodes.
- `TESTS/Views/Pages/Sourcetapes/SourcetapeInboxTests.swift` (added to), with stub download,
- builder, disk and opener clients (the shared helper also passes `launch`):
- - two new sourcetapes are processed one at a time, newest first;
- - the link is looked up right before the download;
- - an expired link is looked up once more, then fails;
- - a 401 in the lookup signs out and stops processing;
- - an id missing from the lookup is skipped, not retried in a loop, until the next check;
- - a download failure is recorded with its reason and leaves no staging folder, the next one
- proceeds, and retry clears the failure and re-runs it;
- - a build failure keeps the staged audio, and Retry builds it without downloading again;
- - the next successful check retries failures;
- - with `lastCheckFailed == true`, a newer un-staged entry and an older entry staged in
- `staging/<id>/`: `speechModelsReady()` builds the older staged entry and does not stop on the
- newer one;
- - under 5 GB pauses without downloading, Try Again re-reads the free space (also offline) and
- resumes, and the disk is checked again before transcription;
- - while models are not ready the first sourcetape downloads and waits, the second downloads too
- (the runner does not pick the waiting first one again), and `speechModelsReady` builds both
- without downloading again, even with `lastCheckFailed`;
- - with no key it builds without suggestions;
- - posting `SettingsModel.apiKeyDidChange` on the test's own injected `NotificationCenter()` (as any
- `SettingsModel` save or clear does, including the one `CutSuggestionsPageModel.addAPIKeyTapped()`
- creates) calls `apiKeyMayHaveChanged()`; a post on another center does not;
- - a key appearing (from `apiKeyMayHaveChanged`) backfills unopened ready ones,
- skips opened ones, done ones, removed ones and ones whose window is open, throws away a result if
- the sourcetape was opened meanwhile, and bumps `summaryRevision`;
- - a backfill that fails records `.failed(.suggestions, reason)` and is not retried until the next
- check, `retryTapped(id)` or `apiKeyMayHaveChanged()`; `staging/<id>/` is gone after success,
- failure and a thrown-away result; a backfill under 5 GB pauses instead of running;
- - a backfill and a normal run never overlap;
- - `markOpened(id)` while a backfill runs on `id` cancels it, clears its `.findingSuggestions` status
- and commits nothing;
- - marking done mid-processing commits nothing, deletes the staging folder and the runner moves on
- to the next queued sourcetape; marking not done starts it at once;
- - marking done a sourcetape that is not the current item deletes its staging folder and leaves the
- running one alone;
- - marking a `.failed` row Done then Not Done, and a `.waitingForModels` row Done then Not Done,
- clears its status and skip entry, so the row is queued again and no longer reads "Downloaded ·
- waiting for speech models";
- - while `pausedForDisk`, marking the last waiting sourcetape Done, opening the only backfill-pending
- one (`markOpened`), or removing the API key clears `pausedForDisk` at once;
- - a removed-on-Playola unopened sourcetape with staged audio has its `staging/<id>/` and status
- cleared by the check, and a running build for it is cancelled;
- - the banner clears: `pausedForDisk` goes false on the next check that finds space, and when the
- last waiting sourcetape is marked done or removed;
- - signing out mid-processing cancels it, commits nothing and resets `statuses`, `pausedForDisk`
- and `skippedUntilNextCheck`;
- - the commit creates `projects/` when it is missing;
- - an entry that disappears mid-processing is not moved into `projects/`;
- - `staging/` is emptied the first time a folder is set after launch, and not again when the same folder is set again (offline to online, or sign-out and back in) while a staged download exists;
- - the commit is a move into `projects/`.
- `TESTS/Views/Pages/Sourcetapes/SourcetapesPageTests.swift` (added to):
- - every A1, A6 and A9 status string and tone, including "1 suggestion";
- - the banner texts and visibility, no banner on A2 or A3, the models banner hidden while
- `modelSetup.phase == .checking`, and the sheet opens, closes and closes itself when models are
- ready;
- - a processed row with no batch reads "(no API key)" only without a key, and "Ready · no
- suggestions" or the backfill status with one;
- - Open is enabled for ready, in-progress, removed and processed done rows, and disabled for waiting,
- downloading, failed and unprocessed done rows;
- - `openTapped(id)` calls the opener and sets `wasOpened` only when it returns true; a false result
- leaves `wasOpened` alone;
- - a row summary refreshes after `summaryRevision` changes.
- `TESTS/Views/Pages/Settings/SettingsModelTests.swift`: saving a key and clearing a key each post
- `SettingsModel.apiKeyDidChange` on the injected `NotificationCenter` (each test overrides it with its
- own `NotificationCenter()`), including a `SettingsModel` built with no `onSaved`.
- `TESTS/Views/Pages/ModelSetup/…`: a second `viewAppeared` while downloading does not start a
- second download.
- `TESTS/Core/ProjectPackageTests.swift`: `readSummary` reports the count, batch presence and the
- `project.json` modification date for the fixture package.
- Existing `ProjectModelTests` stay green after the `makeProjectSource` extraction (touched-area
- rule: run the full suite).

**Screenshots it must match**

- `screenshots/sourcetapes--default.png`
- `screenshots/sourcetapes--setup-needed.png`
- `screenshots/sourcetapes--low-disk.png`

**"Done when" items it delivers**

- 4. Without any clicks, a new sourcetape goes Waiting → Downloading → Transcribing → Finding cut suggestions → Ready · N suggestions, showing progress as it goes.
- 9. With the network off, the window shows the "Couldn't reach Playola" banner and the last list; processed sourcetapes still open; it recovers by itself within 5 minutes of the network returning.
- 10. A failed download shows the reason and a Retry button, and Retry starts it again.
- 11. While speech models are installing, sourcetapes download and wait; they transcribe on their own once the install finishes.
- 12. Without an Anthropic API key, sourcetapes become "Ready · no suggestions (no API key)"; after adding a key, unopened ones get suggestions without any clicks.
- 13. With less than 5 GB free, processing pauses with the disk-space banner; Try Again resumes it once space is freed.
- 14. A sourcetape removed on Playola disappears if it was never opened, and shows "Removed from Playola · your edits are kept" and still opens if it was.

## PR 3 — feature: edit a sourcetape in a window named after it that never asks to save

A sourcetape's editing window is titled with its name and has a Mark as Done button. It has no
Saving/Saved label, and shows "Couldn't save" only when a save fails. File ▸ Duplicate, Rename…,
Move To… and the Option-key Save As… are greyed for it, and it never shows in File ▸ Open Recent. Local projects are unchanged.

**Changes**

- **Recognising a sourcetape project.** `ProjectHostView` / `ProjectModel` get
- `sourcetape: (folder: SourcetapeFolder, id: UUID)?` from `SourcetapeFolder.location(ofProjectAt:
- fileURL)`. `ProjectModel` holds `@Shared(.sourcetapeList(folder))` when it is a sourcetape.
- - New view helpers: `isSourcetape`, `windowTitle` (the entry's `name`, or the project's
- `originalFileName` without its extension when the entry is not in the list),
- `showsCouldNotSave`, `couldNotSaveText` ("Couldn't save"), `markDoneButtonTitle` and
- `markDoneMenuTitle`. They read "Mark as Done" and "Mark Sourcetape as Done" while `doneAt == nil`,
- and "Mark as Not Done" and "Mark Sourcetape as Not Done" once the entry has a `doneAt`.
- - `showsSaveStatus` becomes `phase == .loaded && !isSourcetape`, so local windows keep today's
- behavior (empty and transcribing windows still show no label).
- - New action `markSourcetapeDoneTapped()`. It starts with a re-entrancy guard (a private
- `isMarkingDone` flag, set for the whole action and cleared in a `defer`; a second call while it is
- set returns at once), so rapid clicks while the close awaits autosave do nothing. When `doneAt ==
- nil` it first calls `editor?.finishSliceNameEdit()` (as `ProjectModel` already does for mastering),
- so an in-progress slice-name edit is committed, then `await documentOpener.close(fileURL)`. Only when that returns true does it set `doneAt` through
- `$list.withLock` and call `documentOpener.showSourcetapesWindow()`. When close returns false (the
- save failed or the user cancelled) the window stays open and `doneAt` is not written.
- When `doneAt != nil` it sets `doneAt = nil` through `$list.withLock` and does nothing else: the
- window stays open, the original done date is not overwritten, and `close` is not called. The view
- and the menu only show `markDoneButtonTitle` and `markDoneMenuTitle` and call this one action.
- **Opener client.** `DocumentOpenerClient`:
- - add `close: @MainActor (URL) async -> Bool`. Live: finds the document with
- `NSDocumentController.shared.document(for:)` and awaits `document.canClose(withDelegate:
- shouldClose:contextInfo:)` through a checked continuation. That is AppKit's normal close check: it
- commits active edits and autosaves pending changes in place, with no Save dialog. Just before `canClose`, when
- `document.undoManager?.groupingLevel ?? 0 > 0` (an edit committed this turn whose undo group AppKit
- has not closed yet) or the document already has an uncommitted change, it calls
- `document.updateChangeCount(.changeDone)`, so `NSDocument` synchronously knows it is dirty and
- `canClose` always autosaves before `close()`. Only when it answers true does the live value call `document.close()` and return true; otherwise it returns
- false and leaves the window open (showing "Couldn't save" when the save failed). It returns true
- when no document is open for the URL. `close()` is called only after `canClose` says yes, so it
- never throws edits away;
- - add `showSourcetapesWindow: @MainActor () -> Void`, live `SourcetapesWindow.show()`, so
- `ProjectModel` never calls the static helper and tests can assert it;
- - keep PR 2's `open: (URL) async -> Bool` signature and its error handling, and change it so a
- sourcetape does not become a recent document: if
- `NSDocumentController.shared.document(for: url)` exists, front it; otherwise get the type with
- `typeForContents(of:)`, call `makeDocument(withContentsOf:ofType:)`, `addDocument(_:)`,
- `makeWindowControllers()` and `showWindows()`, which never records a recent document. A thrown
- error goes to `NSDocumentController.shared.presentError` and the result is false, as in PR 2. Do
- not replace SwiftUI's own `NSDocumentController`.
- **Save failures.** `SaveStatus`: add `private(set) var latestFailedGeneration = 0`, `var didFail: Bool
- { latestFailedGeneration > latestSavedGeneration }` and `markFailed(generation:)` (keeps the larger
- generation). A late failure from an older save therefore never overwrites a newer success, and the
- next successful save clears it. In `ProjectDocument`, add `nonisolated static func
- buildFileWrapper(snapshot:existingFile:onFailure:) throws -> FileWrapper`, which calls
- `makeFileWrapper` in a `do/catch`, calls `onFailure(snapshot.editGeneration)` and rethrows.
- `fileWrapper(snapshot:configuration:)` calls it, passing a closure that hops to the main actor and
- calls `saveStatus?.markFailed(generation:)`.
- **Toolbar.** `ProjectView.saveStatusToolbar` shows only when `model.showsSaveStatus`. A new
- trailing toolbar item, shown when `model.isSourcetape`, holds the red "⚠ Couldn't save" when
- `showsCouldNotSave` and the Mark as Done button, as in B1 / B2.
- **Window title.** New `Documents/ManagedDocumentWindow.swift`, an `NSViewRepresentable` bridge
- modelled on `DocumentDefaultName`. For a sourcetape it sets the `NSDocument.displayName` to
- `windowTitle` and the window's `representedURL = nil`, so there is no proxy icon and no rename
- popover from the title. AppKit puts `representedURL` back on every autosave, so the view also
- observes `window.representedURL` with KVO and clears it each time it changes. It still re-applies
- the values in `updateNSView`. `ProjectHostView` adds it as `.background` when `isSourcetape`.
- **Greyed File items.** `Documents/SaveMenuSurgery.swift`: add
- `static func guardDocumentItems(in: NSMenu)`. It sets the target of the items whose actions are
- `#selector(NSDocument.duplicate(_:))`, `#selector(NSDocument.rename(_:))`,
- `#selector(NSDocument.move(_:))` (`moveDocument:`) and `#selector(NSDocument.saveAs(_:))`
- (`saveDocumentAs:`, the Option-alternate of Duplicate, ⌥⇧⌘S) to one `ManagedDocumentMenuGuard` held in a
- `static let`, because `NSMenuItem.target` is weak. It skips an item that already has the guard as
- its target, so it can run again.
- - The guard has `@objc` methods for the same four actions. Each forwards with
- `NSApp.sendAction(original, to: nil, from: sender)`.
- - `validateMenuItem` returns false when `NSDocumentController.shared.currentDocument?.fileURL` is a
- sourcetape project (`SourcetapeFolder.location(ofProjectAt:)`), which still works when a sheet
- or panel is key. Otherwise it resolves the responder with `NSApp.target(forAction: original, to:
- nil, from: item)`. With no responder it returns false, so File ▸ Duplicate stays greyed when no
- document can handle it, as it is today. With a responder it returns that responder's
- `validateUserInterfaceItem(item)` when it has one, else its `validateMenuItem(item)` when it has
- one, else true. The document lookup and the responder lookup are injected closures so tests can
- replace them.
- - `guardDocumentItems` walks submenus too, so an item inside File ▸ Duplicate's group is found.
- - The four guard methods are declared `@objc(duplicateDocument:)`, `@objc(renameDocument:)`,
- `@objc(moveDocument:)` and `@objc(saveDocumentAs:)`. The original selectors are used to forward, so the Objective-C names must
- match the ones AppKit sends.
- - `AppDelegate` calls it in `applicationDidFinishLaunching` and from `menuDidAddItem`, wherever it
- calls `removePlainSave`.
- **File menu.** `Views/Commands/SourcetapeCommands.swift`: add a Mark Sourcetape as Done item (no
- shortcut) in `CommandGroup(after: .saveItem)`, which puts it at the bottom of the File menu after
- Revert To, as `menus--sourcetapes.png` shows. Its title is
- `@FocusedValue(\.projectModel)?.markDoneMenuTitle` ("Mark Sourcetape as Not Done" for a done
- sourcetape). It is enabled when `@FocusedValue(\.projectModel)?.isSourcetape == true`, and calls
- `markSourcetapeDoneTapped()`.
- "Check for New Sourcetapes" stays in `CommandGroup(after: .newItem)`.
- `changelog.d/sourcetape-window.md`.

**Tests**

- `TESTS/Project/ProjectModelTests.swift`:
- - a project URL inside `Sourcetapes/` gives `isSourcetape`, `windowTitle` = the entry name and
- `showsSaveStatus == false`; with no entry, `windowTitle` is the file name without its extension;
- - a URL outside gives `isSourcetape == false`; `showsSaveStatus` stays true when loaded and false
- for empty and transcribing windows, as today;
- - `markSourcetapeDoneTapped` on a not-done sourcetape calls the stubbed `close`, and when it
- returns true sets `doneAt` to now and then calls `showSourcetapesWindow`;
- - when the stubbed `close` returns false, `doneAt` stays nil and `showSourcetapesWindow` is not
- called;
- - `markSourcetapeDoneTapped` commits an in-progress slice-name edit before `close` runs, and a
- second call while the first awaits `close` does nothing (one `close`, one `doneAt` write);
- - for a sourcetape with `doneAt` set, `markDoneButtonTitle` is "Mark as Not Done" and
- `markDoneMenuTitle` is "Mark Sourcetape as Not Done"; the action clears `doneAt`, does not call
- `close` or `showSourcetapesWindow`, and a not-done one reads "Mark as Done" and "Mark Sourcetape
- as Done".
- `TESTS/Project/SaveStatusTests.swift`:
- - `markFailed(generation:)` sets `didFail`;
- - a later `markSaved` clears it;
- - a failure from an older generation than a completed save is ignored.
- `TESTS/Documents/ProjectDocumentTests.swift`: `buildFileWrapper` with a snapshot that
- `makeFileWrapper` rejects (for example mismatched audio size) calls `onFailure` with the snapshot's
- generation and rethrows. It does not call `fileWrapper(snapshot:configuration:)`, because
- `FileDocumentWriteConfiguration` cannot be built in tests.
- `TESTS/Documents/SaveMenuSurgeryTests.swift`:
- - `guardDocumentItems` retargets exactly the four items (Duplicate, Rename, Move To and Save As),
- leaves the others alone, and is safe to run twice;
- - the Save As guard is disabled for a sourcetape URL, so ⌥⇧⌘S opens no Save dialog;
- - the guard disables them for a sourcetape URL;
- - for a local document it follows the injected responder: enabled when its validator says yes, and
- disabled when it says no;
- - with no responder for the action it is disabled;
- - a responder that only implements `validateMenuItem` is honoured.
- `TESTS/Views/Commands/…`: Mark Sourcetape as Done is disabled with no sourcetape in front, and
- reads "Mark Sourcetape as Not Done" for a done one.
- A test for the live `close` is not possible without a window; the stubbed false path above covers
- the model, and the manual check below covers AppKit.
- Manual check (in the PR body):
- - a sourcetape window shows its name, no proxy icon, no title rename popover (also after an
- autosave), and no Save dialog on close or quit;
- - editing a slice name and then clicking Mark as Done at once keeps the edit after reopening the
- sourcetape (the dirty-marking before `canClose`), marking done right after any other edit keeps it too, and a failed save keeps the window open and the
- sourcetape in To Do;
- - a done sourcetape's window shows Mark as Not Done, and clicking it leaves the window open;
- - edits survive close and relaunch;
- - a sourcetape opened from the list does not appear in File ▸ Open Recent;
- - local project windows still show Saving/Saved;
- - Import Local Audio File… and Open Project File… work, and an empty project window shows the file
- picker, not a welcome screen.

**Screenshots it must match**

- `screenshots/sourcetape-window--default.png`
- `screenshots/sourcetape-window--couldnt-save.png`
- `screenshots/menus--sourcetapes.png`

**"Done when" items it delivers**

- 5. Opening a ready sourcetape shows its transcript and cut suggestions at once, in a window titled with the sourcetape's name, with no Save dialog ever.
- 6. Edits to a sourcetape are still there after closing its window and after quitting and relaunching the app.
- 19. In a sourcetape window there is no "Saving…/Saved" label, File ▸ Duplicate / Rename… / Move To… are greyed, and a failed save shows "Couldn't save" until the next save works.
- 20. Import Local Audio File… and Open Project File… (in the Sourcetapes window and the File menu) work as before, and local project windows look and behave as before, except that an empty one no longer shows the welcome sign-in screen first.

## PR 4 — feature: right-click a sourcetape to retry or start it over, and get notified when one is ready

Right-clicking a row offers Open, Mark as Done, Retry and Process Again From Scratch…. The last one
asks first, then rebuilds the sourcetape from a fresh download. When a sourcetape becomes ready while
the app is in the background, a "Ready to edit" notification appears, and clicking it opens the
sourcetape.

**Changes**

- **Row menu.** `SourcetapesPageView`: add `.contextMenu` on each row with the four A8 items. Their
- titles and enabled states come from `SourcetapesPageModel.menu(for: id) -> SourcetapeRowMenu`.
- The menu buttons call the id-taking actions from PR 1 and PR 2, `openTapped(id)`,
- `markDoneTapped(id)` / `markNotDoneTapped(id)` and `retryTapped(id)`, plus `processAgainTapped(id)`
- below, so a right-click never depends on the selected row. With this PR Mark as Done works from
- the row menu, which completes the whole Mark as Done / Mark as Not Done item.
- - Open is enabled whenever the project `.pie` exists (PR 2's rule).
- - Retry is enabled only when the row failed.
- - Process Again is enabled when the project `.pie` exists (ready, in progress, or done after
- processing), `!removedFromPlayola`, and `!documentOpener.isOpen(projectURL)`.
- **Process Again.** `SourcetapesPageModel.processAgainTapped(id)` sets
- `presentedAlert = .processAgain(id: id, name: name)`, a new case on the page's alert enum carrying
- the A8 title, message and buttons, with Process Again destructive and Cancel as default.
- - `processAgainConfirmed(id)` calls `inbox.processAgain(id)`. The alert can sit open while things
- change, so it first re-checks that the entry still exists, `!removedFromPlayola` and
- `!documentOpener.isOpen(projectURL)`, and does nothing otherwise.
- - `inbox.processAgain(id)` captures `(folder, generation)` before its first `await`. It then inserts `id` into `reprocessingIDs: Set<UUID>` (removed in a `defer`), cancels `currentItemTask` if `currentItemID == id` (a build or a backfill) and awaits its teardown, so the
- runner's cleanup cannot race the delete. The runner loop skips any id in `reprocessingIDs`, for both
- the normal queue and backfill selection, so `processingTask` waking first never restarts a backfill on `id` before the delete. Sign-out and environment changes reset it with the other in-memory state. After that `await` it re-verifies `folder`, `generation`,
- that the entry still exists, `!removedFromPlayola` and `!documentOpener.isOpen(projectURL)`, and
- returns without deleting or changing anything if any of them changed (a sign-out, server switch,
- opened window or removal during the teardown). It then deletes `projects/<id>.pie` and
- `staging/<id>/`. If `removeItem` fails it stops and leaves the list and the statuses untouched,
- so the row is not left claiming a project that is still there.
- - After a successful delete it sets `wasOpened = false` and `doneAt = nil`, so a done row goes
- back to To Do, clears the id's `statuses` entry and its `skippedUntilNextCheck` entry, bumps
- `summaryRevision`, adds the id to `forceFreshIDs`, and calls `wakeRunner()`.
- - `forceFreshIDs: Set<UUID>` is introduced here. The runner builds an id in it with
- `CachePolicy.forceFresh`. A transcription-failure Retry keeps the id in the set, so the retry is
- still from scratch. The id is removed when its build reports `.findingSuggestions` through `onProgress` or returns.
- Sign-out and environment changes reset it with the other in-memory state.
- **Notifications.** New `Core/UserNotificationClient.swift`:
- - `requestAuthorization: () async -> Bool`;
- - `postReady: (_ id: UUID, _ name: String) async -> Void` (title "Ready to edit", body = the name,
- `userInfo["sourcetapeID"]`);
- - `openedSourcetapeIDs: () -> AsyncStream<UUID>`.
- - The live value uses `UNUserNotificationCenter.current()` with one delegate object held in a
- `static let`, because the center keeps its delegate weakly. `QuickInterviewEditorApp.init()` sets
- it as the center's delegate at launch (skipped when `isRunningUnitTests`), so a notification click
- that launched the app is not missed. Its `willPresent` returns `[]`, so nothing shows while the
- app is frontmost, and its `didReceive` yields the id into an `AsyncStream` that buffers until the
- inbox reads it.
- - `testValue` uses `unimplemented`.
- **Inbox wiring.** `SourcetapeInbox`:
- - calls `requestAuthorization` once, before the first sourcetape starts processing; a refusal
- changes nothing;
- - calls `postReady` after each commit to `projects/`;
- - `appLaunched()` runs three concurrent child tasks, the account loop, PR 2's `apiKeyDidChange` loop
- (which stays) and a loop over `openedSourcetapeIDs`, so none blocks the others;
- - ids from `openedSourcetapeIDs` go into `pendingOpenIDs`. Each is handled once `folder != nil`:
- when its entry and `projects/<id>.pie` exist in the current folder, it calls
- `documentOpener.open` and calls `markOpened(id)` only when that returns true (the same rule as
- `openTapped(id)`); otherwise it is dropped. Setting the folder also drains the pending ids, so a
- click that launched the app is not lost.
- - A click that arrives while `account.status` (from `@Shared(.playolaAccount)`; the session model has
- no `status` of its own) is `.signedOut` is dropped at once, so a stale id cannot open a sourcetape
- for the wrong account after the next sign-in. Ids are buffered only while the status is
- `.restoring` or `.signedIn` with the user still loading. Buffered ids are also dropped when
- `folder == nil` and the account is signed out or `userLoadFailed` (an offline launch with no
- remembered user), so a stale id never pops a window open when the user later comes online.
- - The live delegate's `userNotificationCenter(_:didReceive:)` calls a testable
- `handleResponse(actionIdentifier: String, userInfo: [AnyHashable: Any])`, which yields an id only when
- `actionIdentifier == UNNotificationDefaultActionIdentifier` (a plain click, not a dismiss or custom
- action) and `userInfo["sourcetapeID"]` is a valid UUID.
- Update the shared `SourcetapeInboxTests` helper to override `userNotifications` with a stub, so every
- PR 1 and PR 2 test that commits a project keeps passing.
- `changelog.d/sourcetapes-row-menu-and-notifications.md`.

**Tests**

- `TESTS/Views/Pages/Sourcetapes/SourcetapesPageTests.swift`:
- - menu items and enabled states for a ready, failed, waiting, processed done, unprocessed done,
- removed and open-window row;
- - Process Again shows the alert with the A8 copy, carrying the id and name;
- - Cancel changes nothing;
- - confirming deletes the project, clears `wasOpened` and `doneAt` (a done row returns to To Do), and
- queues it.
- `TESTS/Views/Pages/Sourcetapes/SourcetapeInboxTests.swift`:
- - Process Again uses `.forceFresh`, and a transcription-failure Retry keeps it until
- `.findingSuggestions` is reported or the build returns;
- - it refuses while the window is open, when the entry is gone, and when it was removed on Playola;
- - it cancels a build or backfill running for the same id, waits for its teardown, and clears the
- id's status and `skippedUntilNextCheck` entry;
- - calling `processAgain(id)` while `processingTask` is running a backfill on `id` does not restart
- that backfill before the delete (`reprocessingIDs` makes the runner skip `id`), and `id` is
- queued again only after the delete;
- - when `removeItem` fails the list and statuses are unchanged;
- - a sign-out, a server switch, the window being opened, or a removal on Playola while the cancelled
- task is tearing down makes `processAgain` delete nothing and change nothing;
- - authorization is requested once, at the first processing start;
- - a ready commit posts "Ready to edit" with the name;
- - an id from `openedSourcetapeIDs` opens that project and sets `wasOpened`, but leaves `wasOpened`
- alone when the stubbed `open` returns false;
- - an id delivered before the folder is set waits and then opens;
- - an id delivered while signed out is dropped, and is not opened after a later sign-in;
- - an id buffered during an offline launch with no remembered user (`.signedIn(nil)`,
- `userLoadFailed`, `folder == nil`) is dropped, and is not opened when the user later comes online;
- - the live notification delegate yields an id for the default action only, not for a dismiss or
- custom action (tests call `handleResponse(actionIdentifier:userInfo:)` directly with
- `UNNotificationDefaultActionIdentifier`, `UNNotificationDismissActionIdentifier` and a custom
- identifier, because `UNNotificationResponse` cannot be instantiated in tests);
- - an id whose project is not in the current folder is dropped;
- - the account loop still reacts to a sign-out after an opened id was handled.

**Screenshots it must match**

- `screenshots/sourcetapes--row-menu.png`

**"Done when" items it delivers**

- 7. Mark as Done (row, footer, menu, or the sourcetape window's button) moves it to Done with today's date; Mark as Not Done moves it back.
- 15. Process Again From Scratch… asks first, then rebuilds the sourcetape from a fresh download.
- 17. When a sourcetape becomes ready while the app is in the background, a "Ready to edit" notification appears, and clicking it opens that sourcetape.

<!-- factory: finished plan for design 4b7013541ee7ae225b8eb8b436f0c2bc824720b56a74cdcb6ed9131e5d92a6bc, plan 963c1e8b7f9a48ff8ab4463e6ff5f7d1d5ebcdb9e7900569bf4aff0a9d2d9ca3. Any edit to this file or the design undoes it; run "factory finalize" again. -->
