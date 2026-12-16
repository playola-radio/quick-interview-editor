import ConcurrencyExtras
import CustomDump
import Foundation
import Testing

@testable import PlayolaInterviewEditor

/// How a save reports to the window's indicator: a failed package build reads "Couldn't save",
/// and during a managed Save As only that save's completion reports.
@MainActor
struct ProjectDocumentSaveReportingTests {
  @Test func aDocumentRemembersItsLaunchRequest() {
    let request = DocumentLaunchRequest.localAudio(URL(fileURLWithPath: "/tmp/interview.wav"))
    let document = ProjectDocument(launchRequest: request)
    expectNoDifference(document.launchRequest, request)
    #expect(ProjectDocument().launchRequest == nil)
  }

  @Test func aSaveWhosePackageCannotBeBuiltMarksTheIndicatorFailed() async throws {
    let (document, status) = editedDocument(audio: .packageChild(sessionCopy: nil))
    let snapshot = try document.snapshot(contentType: .pieProject)

    #expect(throws: ProjectDocumentError.self) {
      try document.buildSaveWrapper(snapshot: snapshot, existingFile: nil)
    }
    await Task.megaYield()

    expectNoDifference(status.state, .failed)
  }

  @Test func aSuccessfulBuildMarksTheIndicatorSaved() async throws {
    let audio = try tempAudio()
    let (document, status) = editedDocument(audio: .sessionFile(audio))
    let snapshot = try document.snapshot(contentType: .pieProject)

    _ = try document.buildSaveWrapper(snapshot: snapshot, existingFile: nil)
    await Task.megaYield()

    expectNoDifference(status.state, .saved)
  }

  @Test func duringAManagedSaveOnlyTheCompletionReports() async throws {
    let audio = try tempAudio()
    let (document, status) = editedDocument(audio: .sessionFile(audio))
    let generation = document.beginManagedSave()
    let snapshot = try document.snapshot(contentType: .pieProject)

    _ = try document.buildSaveWrapper(snapshot: snapshot, existingFile: nil)
    await Task.megaYield()
    expectNoDifference(status.state, .saving)

    document.finishManagedSave(generation: generation, error: CocoaError(.fileWriteNoPermission))
    expectNoDifference(status.state, .failed)
  }

  @Test func aSuccessfulManagedSaveMarksTheIndicatorSavedAndHandsBackReporting() async throws {
    let audio = try tempAudio()
    let (document, status) = editedDocument(audio: .sessionFile(audio))
    let generation = document.beginManagedSave()

    document.finishManagedSave(generation: generation, error: nil)
    expectNoDifference(status.state, .saved)

    document.sink.registerChange()
    let snapshot = try document.snapshot(contentType: .pieProject)
    _ = try document.buildSaveWrapper(snapshot: snapshot, existingFile: nil)
    await Task.megaYield()
    expectNoDifference(status.state, .saved)
  }

  @Test func theSinksManagedSaveThrowsUntilTheWindowInstallsASaver() async throws {
    let document = ProjectDocument()
    let url = URL(fileURLWithPath: "/tmp/Playola Projects/Tape.pie")
    await #expect(throws: ProjectDocumentError.windowNotReady) {
      try await document.sink.saveToManagedURL(url)
    }

    var saved: [URL] = []
    document.managedSaver = { saved.append($0) }
    try await document.sink.saveToManagedURL(url)
    expectNoDifference(saved, [url])
  }

  private func editedDocument(audio: CanonicalAudioSource) -> (ProjectDocument, SaveStatus) {
    let document = ProjectDocument()
    let status = SaveStatus()
    document.saveStatus = status
    let bytes = (try? Data(contentsOf: audioURL(of: audio))) ?? Data()
    document.sink.commit(
      Fixtures.projectFile(source: Fixtures.projectSource(canonicalByteCount: bytes.count)),
      Fixtures.editPlan(), audio)
    document.sink.registerChange()
    return (document, status)
  }

  private func audioURL(of audio: CanonicalAudioSource) -> URL {
    if case .sessionFile(let url) = audio { return url }
    return URL(fileURLWithPath: "/nonexistent")
  }

  private func tempAudio() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString + ".aiff")
    try Data("audio-bytes".utf8).write(to: url)
    return url
  }
}
