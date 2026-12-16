import CustomDump
import Testing

@testable import PlayolaInterviewEditor

@MainActor
struct SaveStatusTests {

  @Test func freshStatusReadsSaved() {
    let status = SaveStatus()
    #expect(!status.isSaving)
    expectNoDifference(status.label, "Saved")
  }

  @Test func editingFlipsToSaving() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    #expect(status.isSaving)
    expectNoDifference(status.label, "Saving…")
  }

  @Test func completingTheOnlyEditReturnsToSaved() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    status.markSaved(upToGeneration: 1)
    #expect(!status.isSaving)
    expectNoDifference(status.label, "Saved")
  }

  @Test func anEditLandingMidSaveKeepsSaving() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    status.markEdited(generation: 2)
    status.markSaved(upToGeneration: 1)
    #expect(status.isSaving)
    expectNoDifference(status.label, "Saving…")
  }

  @Test func theLaterSaveThenClearsTheMidSaveEdit() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    status.markEdited(generation: 2)
    status.markSaved(upToGeneration: 1)
    status.markSaved(upToGeneration: 2)
    #expect(!status.isSaving)
    expectNoDifference(status.label, "Saved")
  }

  @Test func aFailedSaveReadsCouldntSave() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    status.markFailed(generation: 1)
    #expect(status.hasFailed)
    #expect(!status.isSaving)
    expectNoDifference(status.state, .failed)
    expectNoDifference(status.label, "Couldn't save")
  }

  @Test func anEarlierSavesCompletionNeverClearsALaterFailure() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    status.markEdited(generation: 2)
    status.markFailed(generation: 2)
    status.markSaved(upToGeneration: 1)
    expectNoDifference(status.label, "Couldn't save")
  }

  @Test func aCompletionFromTheFailedGenerationCannotFlipBackToSaved() {
    let status = SaveStatus()
    status.markEdited(generation: 3)
    status.markFailed(generation: 3)
    status.markSaved(upToGeneration: 3)
    expectNoDifference(status.label, "Couldn't save")
  }

  @Test func anEditAfterAFailureKeepsShowingTheFailureUntilALaterSaveSucceeds() {
    let status = SaveStatus()
    status.markEdited(generation: 1)
    status.markFailed(generation: 1)
    status.markEdited(generation: 2)
    expectNoDifference(status.label, "Couldn't save")
    status.markSaved(upToGeneration: 2)
    expectNoDifference(status.state, .saved)
    expectNoDifference(status.label, "Saved")
  }

  @Test func markFailedWithoutAGenerationFailsTheLatestEdit() {
    let status = SaveStatus()
    status.markEdited(generation: 4)
    status.markFailed()
    status.markSaved(upToGeneration: 4)
    expectNoDifference(status.label, "Couldn't save")
    status.markSaved(upToGeneration: 5)
    expectNoDifference(status.label, "Saved")
  }
}
