# Demo

This repo is a native macOS app, so its demo is not a running server. It is the
`ScreenRenders` test harness: it builds real views from bundled fixtures, draws
each one offscreen in dark mode, and writes a PNG per screen. Nothing starts and
nothing needs tearing down.

```bash
make -C QuickInterviewEditor screens OUT="$TMPDIR/evidence" DERIVED_DATA="$TMPDIR/DerivedData"
```

`OUT` must be an absolute folder. Each case writes `<OUT>/<screen>--<state>.png`.
The harness is skipped in normal test runs; it only runs when `OUT` is set.

## No outside services

Every model is built from `Fixtures` (`QuickInterviewEditorTests/Support/Fixtures.swift`)
inside `withDependencies`, so the WhisperX engine, Anthropic (`cut_suggester`), the
Playola API and Sparkle are never called. Features gated on outside state still need
that state in fixtures — for example, automatic cut suggestions start only when an
Anthropic API key resolves, so rendering a suggestions state needs
`$0.keychain = .inMemory("...")` and a `$0.cutSuggest` stub (as in
`SuggestionRunModelTests` and `ProjectModelTests`). Most clients' `testValue` fails the
test when it is used, so give a view whatever its `.task` calls needs, such as
`$0.waveform = .previewValue`, and await the load before rendering.

The Sourcetapes queue screens stand in for Playola with `SourcetapeQueueHarness`
(`QuickInterviewEditorTests/Views/Pages/SourcetapeQueue/`): `harness.install(&$0)`
swaps the Playola API, downloads, disk space and the clock for in-memory doubles, and
`SourcetapeFixtures` (in `Fixtures.swift`) holds the design's tapes. Hold a download
with `harness.plan(url, .hold)` and set its bar with `harness.progress(...)` to render a
mid-download row; set `harness.freeBytes` low for the paused banner.

## Adding a screen

In `QuickInterviewEditor/QuickInterviewEditorTests/ScreenRenders/ScreenRenders.swift`
add one `@Test` per screen and state, named after the design's screenshot:

```swift
@Test func editorWithClips() async throws {
  let model = await editor()
  markClip(model, words: 0...12)
  try render(EditorView(model: model), named: "editor--with-clips")
}
```

Drive state through the model's own user actions, as the existing cases do. A new
file in the test folder needs `make -C QuickInterviewEditor generate`.

## Proof

PNGs with `"kind": "visual"` are the complete proof for this repo; see `## QA` in
`CLAUDE.md` for the `evidence.json` manifest. There is no video and no HTTP route
to check, and that is never a reason to stop the build.
