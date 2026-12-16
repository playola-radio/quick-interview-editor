import Foundation

@testable import PlayolaInterviewEditor

/// Captures every call a `ProjectModel` makes to its `ProjectDocumentSink`, so phase/commit/
/// dirtiness behavior is asserted without a real document.
@MainActor
final class ProjectDocumentSinkRecorder {
  struct Commit: Equatable {
    var file: ProjectFile
    var plan: EditPlan?
    var audio: CanonicalAudioSource?
  }
  private(set) var commits: [Commit] = []
  private(set) var registerChangeCount = 0
  private(set) var managedSaves: [URL] = []
  /// When set, every managed save throws this error (after being recorded).
  var managedSaveError: (any Error)?
  private(set) var recoveries: [(file: ProjectFile, archive: Data?)] = []
  // swiftlint:disable:next inclusive_language
  private(set) var masteringCommits:
    [(file: ProjectFile, staged: [String: StagedMasteringArtifact])] = []

  fileprivate func recordRecovery(_ file: ProjectFile, _ archive: Data?) {
    recoveries.append((file, archive))
  }
  // swiftlint:disable:next inclusive_language
  fileprivate func recordMastering(_ file: ProjectFile, _ staged: [String: StagedMasteringArtifact])
  {
    masteringCommits.append((file, staged))
  }

  fileprivate func recordCommit(
    _ file: ProjectFile, _ plan: EditPlan?, _ audio: CanonicalAudioSource?
  ) {
    commits.append(Commit(file: file, plan: plan, audio: audio))
  }
  fileprivate func recordManagedSave(_ url: URL) throws {
    managedSaves.append(url)
    if let managedSaveError { throw managedSaveError }
  }
  fileprivate func recordRegisterChange() {
    registerChangeCount += 1
  }
}

extension ProjectDocumentSink {
  /// A sink wired to a fresh recorder; the tests read the recorder to assert what was committed
  /// and how many changes were registered.
  @MainActor
  static func recorder() -> (sink: ProjectDocumentSink, record: ProjectDocumentSinkRecorder) {
    let record = ProjectDocumentSinkRecorder()
    let sink = ProjectDocumentSink(
      commit: { file, plan, audio in record.recordCommit(file, plan, audio) },
      commitRecovery: { file, archive in record.recordRecovery(file, archive) },
      commitMastering: { file, staged in record.recordMastering(file, staged) },
      registerChange: { record.recordRegisterChange() },
      saveToManagedURL: { url in try record.recordManagedSave(url) }
    )
    return (sink, record)
  }
}
