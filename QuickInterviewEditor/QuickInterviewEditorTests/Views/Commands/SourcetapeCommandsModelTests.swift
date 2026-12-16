import CustomDump
import Dependencies
import Foundation
import Testing

@testable import PlayolaInterviewEditor

/// File ▸ Refresh Sourcetapes follows the queue's Refresh button; File ▸ Mark Sourcetape
/// Finished acts only on a front sourcetape project window and matches its tape's state.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SourcetapeCommandsModelTests {
  typealias Harness = SourcetapeQueueHarness

  private func project(
    linkedTo id: String?, queue: SourcetapeQueueModel
  ) -> ProjectModel {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = id.map { Harness.link($0) }
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      sink: sink)
    model.sourcetapeBridge = queue.projectBridge
    return model
  }

  @Test func signedOutDisablesBoth() async {
    let harness = Harness()
    harness.tokens.setValue([:])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(
        queue: queue, project: project(linkedTo: "a", queue: queue))

      expectNoDifference(commands.refreshMenuLabel, "Refresh Sourcetapes")
      expectNoDifference(commands.isRefreshDisabled, true)
      expectNoDifference(commands.markMenuLabel, "Mark Sourcetape Finished")
      expectNoDifference(commands.isMarkDisabled, true)
    }
  }

  @Test func noFrontWindowEnablesRefreshOnly() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(queue: queue, project: nil)

      expectNoDifference(commands.isRefreshDisabled, false)
      expectNoDifference(commands.markMenuLabel, "Mark Sourcetape Finished")
      expectNoDifference(commands.isMarkDisabled, true)
    }
  }

  @Test func refreshIsDisabledDuringTheFirstCheck() async {
    let harness = Harness()
    let gate = QueueGate()
    harness.listGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let session = PlayolaSessionModel(allowsServerSwitching: true)
      await session.appLaunched()
      let queue = SourcetapeQueueModel(session: session)
      let start = Task { await queue.start() }
      await gate.waitUntilStarted()

      expectNoDifference(
        SourcetapeCommandsModel(queue: queue, project: nil).isRefreshDisabled, true)

      gate.open()
      await start.value
      await queue.backgroundWorkFinished()
      expectNoDifference(
        SourcetapeCommandsModel(queue: queue, project: nil).isRefreshDisabled, false)
    }
  }

  @Test func localProjectDisablesMarkFinished() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(
        queue: queue, project: project(linkedTo: nil, queue: queue))

      expectNoDifference(commands.isRefreshDisabled, false)
      expectNoDifference(commands.markMenuLabel, "Mark Sourcetape Finished")
      expectNoDifference(commands.isMarkDisabled, true)
    }
  }

  @Test func activeSourcetapeMarksItFinished() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(
        queue: queue, project: project(linkedTo: "a", queue: queue))

      expectNoDifference(commands.markMenuLabel, "Mark Sourcetape Finished")
      expectNoDifference(commands.isMarkDisabled, false)

      await commands.markTapped()

      expectNoDifference(harness.statusRequests.value.map(\.status), [.processingCompleted])
      expectNoDifference(queue.finishedRows.map(\.id), ["a"])
      expectNoDifference(commands.markMenuLabel, "Move Sourcetape Back to Active")
    }
  }

  @Test func finishedSourcetapeMovesItBackToActive() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .processingCompleted)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(
        queue: queue, project: project(linkedTo: "a", queue: queue))

      expectNoDifference(commands.markMenuLabel, "Move Sourcetape Back to Active")
      expectNoDifference(commands.isMarkDisabled, false)

      await commands.markTapped()

      expectNoDifference(harness.statusRequests.value.map(\.status), [.inProgress])
      expectNoDifference(queue.activeRows.map(\.id), ["a"])
    }
  }

  @Test func removedSourcetapeDisablesMarkFinished() async throws {
    let harness = Harness()
    let entry = try harness.localTape("a", pie: true)
    harness.playolaLinks.setValue([harness.pieURL("a").path: Harness.link("a")])
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(
        queue: queue, project: project(linkedTo: "a", queue: queue))

      expectNoDifference(queue.activeRows.map(\.statusTone), [.removed])
      expectNoDifference(commands.markMenuLabel, "Mark Sourcetape Finished")
      expectNoDifference(commands.isMarkDisabled, true)
    }
  }

  @Test func refreshTappedChecksPlayola() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let queue = await harness.startedModel()
      let commands = SourcetapeCommandsModel(queue: queue, project: nil)

      await commands.refreshTapped()

      expectNoDifference(harness.listRequests.value.count, 2)
    }
  }
}
