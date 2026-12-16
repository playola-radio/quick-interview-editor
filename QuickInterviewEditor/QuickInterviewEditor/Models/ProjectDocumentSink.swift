import Foundation

/// The seam between a `ProjectModel` and whatever owns persistence. In PR 4 this is backed by
/// the `ReferenceFileDocument` (commit writes the package values back; `registerChange`
/// registers one `UndoManager` action so the document goes dirty and autosaves). Keeping the
/// model behind two `@MainActor` closures means every phase/commit/dirtiness path is tested with
/// a recorder and never touches a document type (spec A2).
struct ProjectDocumentSink: Sendable {
  /// Writes new project values into the document. `plan`/`audio` are `nil` when unchanged (an
  /// editor content edit rewrites only `file`), non-nil on transcription/import/re-transcribe.
  var commit: @MainActor @Sendable (ProjectFile, EditPlan?, CanonicalAudioSource?) -> Void
  /// Marks the document dirty for the current change so NSDocument autosaves it (spec A7).
  var commitRecovery: @MainActor @Sendable (ProjectFile, Data?) -> Void = { _, _ in }
  // swiftlint:disable:next inclusive_language
  var commitMastering:
    @MainActor @Sendable (ProjectFile, [String: StagedMasteringArtifact]) -> Void =
      { _, _ in }
  var registerChange: @MainActor @Sendable () -> Void
  /// Saves the untitled project into the managed Playola Projects location (a programmatic
  /// Save As). Throws when the window isn't ready or the disk write fails.
  var saveToManagedURL: @MainActor @Sendable (URL) async throws -> Void = { _ in }
}
