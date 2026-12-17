import CustomDump
import Testing

@testable import PlayolaInterviewEditor

@MainActor
struct SourcetapeQueueWindowOpenerTests {
  let opener = SourcetapeQueueWindowOpener()

  @Test func restoredProjectWindowBringsUpTheSourcetapesWindowOnce() {
    var opened: [String] = []

    opener.projectWindowAppeared { opened.append($0) }
    opener.projectWindowAppeared { opened.append($0) }

    expectNoDifference(opened, [SourcetapeQueueWindowOpener.windowID])
  }

  @Test func projectWindowLeavesAnAlreadyShownSourcetapesWindowAlone() {
    var opened: [String] = []

    opener.queueWindowAppeared { opened.append($0) }
    opener.projectWindowAppeared { opened.append($0) }

    expectNoDifference(opened, [])
  }

  @Test func reopenUsesTheLastCapturedAction() {
    var opened: [String] = []
    expectNoDifference(opener.open(), false)

    opener.queueWindowAppeared { opened.append($0) }

    expectNoDifference(opener.open(), true)
    expectNoDifference(opened, [SourcetapeQueueWindowOpener.windowID])
  }
}
