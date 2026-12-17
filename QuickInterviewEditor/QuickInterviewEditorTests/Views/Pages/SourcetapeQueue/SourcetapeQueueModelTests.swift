import ConcurrencyExtras
import CustomDump
import Dependencies
import Foundation
import Sharing
import Testing

@testable import PlayolaInterviewEditor

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SourcetapeQueueModelTests {
  typealias Harness = SourcetapeQueueHarness
  typealias Row = SourcetapeQueueModel.Row

  static func row(
    _ id: String, _ statusText: String, _ tone: SourcetapeQueueModel.StatusTone,
    title: String? = nil, detail: String = "52:14 · Bri Bagwell Radio · Added today",
    errorText: String? = nil, progress: Double? = nil, button: String? = nil
  ) -> Row {
    Row(
      id: id, title: title ?? "Tape \(id.uppercased())", detail: detail, statusText: statusText,
      statusTone: tone, errorText: errorText, progress: progress,
      inlineButtonTitle: button)
  }

  static let ready = "New · ready to open"

  // MARK: - Sign-in states

  @Test func signedOutShowsSignInCopyAndHidesTapeActions() async {
    let harness = Harness()
    harness.tokens.setValue([:])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(model.screen, .signIn)
      expectNoDifference(model.windowTitle, "Sourcetapes")
      expectNoDifference(model.headerTitle, "Your Playola sourcetapes")
      expectNoDifference(model.headerSubtitle, nil)
      expectNoDifference(model.signInTitle, "Sign in to get your Playola sourcetapes")
      expectNoDifference(
        model.signInMessage, "Sourcetapes assigned to you on Playola download here on their own.")
      expectNoDifference(model.signInWarning, nil)
      expectNoDifference(model.signInButtonTitle, "Sign In with Playola…")
      expectNoDifference(model.isSignInButtonDisabled, false)
      expectNoDifference(model.shouldShowCancelSignIn, false)
      expectNoDifference(model.shouldShowRefreshButton, false)
      expectNoDifference(model.shouldShowBottomBarTapeActions, false)
      expectNoDifference(model.importLocalAudioButtonTitle, "Import Local Audio File…")
      expectNoDifference(model.openProjectFileButtonTitle, "Open Project File…")
      expectNoDifference(harness.listRequests.value, [])
    }
  }

  @Test func waitingForSignInShowsCancel() async {
    let harness = Harness()
    harness.tokens.setValue([:])
    let gate = QueueGate()
    await withDependencies {
      harness.install(&$0)
      $0.playolaBrowserAuth = PlayolaBrowserAuthClient(
        authenticate: { _, _ in
          await gate.pass()
          throw PlayolaBrowserAuthError.canceled
        },
        cancel: {})
    } operation: {
      let model = await harness.startedModel()
      let signIn = Task { await model.signInTapped() }
      await gate.waitUntilStarted()

      expectNoDifference(
        model.signInMessage,
        "Finish signing in in your browser. This window continues on its own when you're done.")
      expectNoDifference(model.signInButtonTitle, "Waiting for Playola…")
      expectNoDifference(model.isSignInButtonDisabled, true)
      expectNoDifference(model.shouldShowCancelSignIn, true)
      expectNoDifference(model.cancelSignInButtonTitle, "Cancel")

      model.cancelSignInTapped()
      expectNoDifference(model.shouldShowCancelSignIn, false)
      expectNoDifference(model.signInButtonTitle, "Sign In with Playola…")
      gate.open()
      await signIn.value
    }
  }

  @Test func failedSignInShowsTryAgain() async {
    let harness = Harness()
    harness.tokens.setValue([:])
    await withDependencies {
      harness.install(&$0)
      $0.playolaBrowserAuth = PlayolaBrowserAuthClient(
        authenticate: { _, _ in throw PlayolaBrowserAuthError.couldNotStart }, cancel: {})
    } operation: {
      let model = await harness.startedModel()

      await model.signInTapped()

      expectNoDifference(
        model.signInWarning, "Couldn't sign in to Playola. Check your connection and try again.")
      expectNoDifference(model.signInButtonTitle, "Try Again")
    }
  }

  @Test func signingInFetchesTheList() async {
    let harness = Harness()
    harness.tokens.setValue([:])
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let state = PlayolaPKCE.base64URL(Data(repeating: 7, count: 32))
    await withDependencies {
      harness.install(&$0)
      $0.playolaBrowserAuth = PlayolaBrowserAuthClient(
        authenticate: { _, _ in
          URL(string: "playola-interview-editor://auth/callback?code=C&state=\(state)")!
        },
        cancel: {})
    } operation: {
      let model = await harness.startedModel()

      await model.signInTapped()
      await model.backgroundWorkFinished()

      expectNoDifference(model.screen, .list)
      expectNoDifference(model.activeRows.map(\.id), ["a"])
      expectNoDifference(harness.listRequests.value.count, 1)
    }
  }

  @Test func restoringShowsLoading() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = SourcetapeQueueModel(session: PlayolaSessionModel())
      await model.start()

      expectNoDifference(model.screen, .loading)
      expectNoDifference(model.headerSubtitle, "Checking Playola…")
      expectNoDifference(model.loadingMessage, "Looking for your sourcetapes…")
      expectNoDifference(model.shouldShowBottomBarTapeActions, false)
      expectNoDifference(harness.listRequests.value, [])
    }
  }

  // MARK: - First load, empty, populated

  @Test func firstLoadShowsLoadingUntilTheListArrives() async {
    let harness = Harness()
    let gate = QueueGate()
    harness.listGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let session = PlayolaSessionModel()
      await session.appLaunched()
      let model = SourcetapeQueueModel(session: session)
      let start = Task { await model.start() }
      await gate.waitUntilStarted()

      expectNoDifference(model.screen, .loading)
      expectNoDifference(model.headerSubtitle, "Checking Playola…")
      expectNoDifference(model.isRefreshButtonDisabled, true)
      expectNoDifference(model.shouldShowBottomBarTapeActions, false)

      gate.open()
      await start.value
      await model.backgroundWorkFinished()
      expectNoDifference(model.screen, .list)
      expectNoDifference(model.headerSubtitle, "Checked just now · refreshes every minute")
      expectNoDifference(model.isRefreshButtonDisabled, false)
      expectNoDifference(model.refreshButtonTitle, "Refresh")
    }
  }

  @Test func emptyListShowsNothingToDo() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(model.screen, .list)
      expectNoDifference(model.activeRows, [])
      expectNoDifference(model.shouldShowEmptyState, true)
      expectNoDifference(model.emptyStateTitle, "Nothing to do")
      expectNoDifference(
        model.emptyStateMessage, "New sourcetapes appear here when Playola assigns them to you.")
      expectNoDifference(model.banner, nil)
      expectNoDifference(model.shouldShowBottomBarTapeActions, true)
      expectNoDifference(model.isOpenButtonDisabled, true)
      expectNoDifference(model.isMarkButtonDisabled, true)
      expectNoDifference(
        harness.listRequests.value,
        [
          Harness.ListRequest(
            environment: .production, token: "T", userId: "u1", limit: 25, offset: 0)
        ])
    }
  }

  @Test func populatedListSplitsActiveAndFinished() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a", createdAt: Harness.dec2),
      Harness.tape("b", status: .inProgress, durationMS: 3_725_000, updatedAt: Harness.yesterday),
      Harness.tape("c", status: .processingCompleted, durationMS: 0, updatedAt: Harness.nov25),
    ])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.activeRows,
        [
          Self.row("a", Self.ready, .new, detail: "52:14 · Bri Bagwell Radio · Added Dec 2"),
          Self.row(
            "b", "In progress · edited yesterday", .inProgress,
            detail: "1:02:05 · Bri Bagwell Radio · Added today"),
        ])
      expectNoDifference(
        model.finishedRows,
        [
          Self.row(
            "c", "Finished · Nov 25", .neutral, detail: "Bri Bagwell Radio · Added today")
        ])
      expectNoDifference(model.activeSectionTitle, "ACTIVE")
      expectNoDifference(model.activeCountText, "2")
      expectNoDifference(model.finishedSectionTitle, "FINISHED")
      expectNoDifference(model.finishedCountText, "1")
      expectNoDifference(model.isActiveExpanded, true)
      expectNoDifference(model.isFinishedExpanded, false)
      expectNoDifference(model.shouldShowEmptyState, false)
    }
  }

  @Test func pagingIncludesTheOldestTapeBeyondTheFirstPage() async {
    let harness = Harness()
    let tapes = (1...26).map { Harness.tape(String(format: "t%02d", $0), status: .inProgress) }
    harness.serverTapes.setValue(tapes)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(model.activeCountText, "26")
      expectNoDifference(model.activeRows.last?.id, "t26")
      expectNoDifference(harness.listRequests.value.map(\.offset), [0, 25])
    }
  }

  // MARK: - Auto-download on

  @Test func newTapesDownloadTwoAtATimeWithProgress() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a"), Harness.tape("b"), Harness.tape("c")])
    for id in ["a", "b", "c"] { harness.plan(Harness.downloadURL(id), .hold) }
    try await withDependencies {
      harness.install(&$0)
    } operation: {
      try await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()

        expectNoDifference(
          harness.downloadRequests.value, [Harness.downloadURL("a"), Harness.downloadURL("b")])
        expectNoDifference(
          model.activeRows,
          [
            Self.row("a", "Downloading · 0%", .downloading, progress: 0),
            Self.row("b", "Downloading · 0%", .downloading, progress: 0),
            Self.row("c", "Waiting to download", .neutral),
          ])

        harness.progress("a", received: 42, expected: 100)
        await Task.megaYield()
        expectNoDifference(
          model.activeRows[0], Self.row("a", "Downloading · 42%", .downloading, progress: 0.42))

        harness.completeHeld("a")
        await Task.megaYield()
        expectNoDifference(harness.downloadRequests.value.last, Harness.downloadURL("c"))
        expectNoDifference(model.activeRows[0], Self.row("a", Self.ready, .new))

        harness.completeHeld("b")
        harness.completeHeld("c")
        await model.backgroundWorkFinished()
        expectNoDifference(
          model.activeRows,
          [
            Self.row("a", Self.ready, .new), Self.row("b", Self.ready, .new),
            Self.row("c", Self.ready, .new),
          ])
        @Dependency(\.tapeIndexStore) var tapeIndexStore
        let entry = try #require(await tapeIndexStore.entry(Harness.key("a")))
        expectNoDifference(entry.resolvedAudioURL?.lastPathComponent, "a.wav")
        expectNoDifference(entry.entry.downloadedAt, Harness.now)
        expectNoDifference(harness.audioContents("a"), "new audio")
      }
    }
  }

  @Test func userDownloadJumpsAheadOfAutomaticOnes() async {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a"), Harness.tape("b"), Harness.tape("c"), Harness.tape("d"),
    ])
    for id in ["a", "b"] { harness.plan(Harness.downloadURL(id), .hold) }
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()

        model.downloadTapped("d")
        harness.completeHeld("a")
        harness.completeHeld("b")
        await model.backgroundWorkFinished()

        expectNoDifference(
          harness.downloadRequests.value,
          [
            Harness.downloadURL("a"), Harness.downloadURL("b"), Harness.downloadURL("d"),
            Harness.downloadURL("c"),
          ])
      }
    }
  }

  // MARK: - Auto-download off

  @Test func autoDownloadOffShowsBannerAndPerRowDownload() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.banner,
        SourcetapeQueueModel.Banner(
          kind: .autoDownloadOff,
          message:
            "Auto-download is off. New sourcetapes download only when you choose Download.",
          buttonTitle: "Open Settings…"))
      expectNoDifference(
        model.activeRows, [Self.row("a", "New · not downloaded", .neutral, button: "Download")])
      expectNoDifference(harness.downloadRequests.value, [])

      model.downloadTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
      expectNoDifference(harness.statusRequests.value, [])
    }
  }

  @Test func openOnANotDownloadedTapeDownloadsThenOpens() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.openTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(
        harness.documentEvents.value,
        [
          .openNewSourcetape(
            SourcetapeLaunchRequest(link: Harness.link("a"), audioURL: harness.audioURL("a")))
        ])
      expectNoDifference(
        harness.statusRequests.value,
        [
          Harness.StatusRequest(
            environment: .production, token: "T", stationId: "s1", sourceTapeId: "a",
            status: .inProgress)
        ])
      expectNoDifference(
        model.activeRows, [Self.row("a", "In progress · edited today", .inProgress)])
    }
  }

  @Test func reenablingAutoDownloadStartsWaitingDownloads() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = await harness.startedModel()
        expectNoDifference(harness.downloadRequests.value, [])

        harness.setAutoDownload(true)
        await Task.megaYield()
        await model.backgroundWorkFinished()

        expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("a")])
        expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
        expectNoDifference(model.banner, nil)
      }
    }
  }

  @Test func turningAutoDownloadOffDropsQueuedAutomaticDownloads() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a"), Harness.tape("b"), Harness.tape("c")])
    for id in ["a", "b"] { harness.plan(Harness.downloadURL(id), .hold) }
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()

        harness.setAutoDownload(false)
        await Task.megaYield()
        harness.completeHeld("a")
        harness.completeHeld("b")
        await model.backgroundWorkFinished()

        expectNoDifference(
          harness.downloadRequests.value, [Harness.downloadURL("a"), Harness.downloadURL("b")])
        expectNoDifference(
          model.activeRows[2], Self.row("c", "New · not downloaded", .neutral, button: "Download"))
      }
    }
  }

  // MARK: - Download failures and retries

  @Test func expiredLinkRetriesOnceWithAFreshLink() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .hold)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()

        harness.serverTapes.setValue([Harness.tape("a", version: 2)])
        harness.failHeld("a", TapeDownloadError.expiredURL)
        await model.backgroundWorkFinished()

        expectNoDifference(
          harness.downloadRequests.value,
          [Harness.downloadURL("a"), Harness.downloadURL("a", version: 2)])
        expectNoDifference(harness.listRequests.value.count, 2)
        expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
      }
    }
  }

  @Test func linkExpiringTwiceFailsTheDownload() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .fail(TapeDownloadError.expiredURL))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        harness.downloadRequests.value, [Harness.downloadURL("a"), Harness.downloadURL("a")])
      expectNoDifference(
        model.activeRows,
        [
          Self.row(
            "a", "Download failed", .failed,
            errorText: "Couldn't download — the download link expired", button: "Retry")
        ])
      expectNoDifference(model.contextMenu(for: "a").isRetryDisabled, false)
    }
  }

  @Test func tapeVanishingDuringTheExpiredLinkRetryDropsItQuietly() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .hold)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()

        harness.serverTapes.setValue([])
        harness.failHeld("a", TapeDownloadError.expiredURL)
        await model.backgroundWorkFinished()

        expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("a")])
        expectNoDifference(model.activeRows, [])
        expectNoDifference(model.errorMessage, nil)
      }
    }
  }

  @Test func retryAfterALostConnectionDownloadsAgain() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .fail(URLError(.networkConnectionLost)))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(
        model.activeRows,
        [
          Self.row(
            "a", "Download failed", .failed, errorText: "Couldn't download — connection lost",
            button: "Retry")
        ])

      harness.plan(Harness.downloadURL("a"), .complete)
      model.downloadTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
      expectNoDifference(model.contextMenu(for: "a").isRetryDisabled, true)
    }
  }

  @Test func storageFailuresSayTheAudioCouldNotBeSaved() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a"), Harness.tape("b")])
    harness.plan(Harness.downloadURL("a"), .fail(TapeDownloadError.couldNotStore(reason: "full")))
    harness.plan(Harness.downloadURL("b"), .fail(PlayolaAPIError.badStatus(500)))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.activeRows.map(\.errorText),
        [
          "Couldn't download — couldn't save the audio",
          "Couldn't download — Playola returned an error",
        ])
    }
  }

  @Test func failedIndexWriteRemovesTheNewAudioButKeepsIndexedAudio() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a"), Harness.tape("b", status: .inProgress)])
    harness.recordDownloadError.setValue(CocoaError(.fileWriteOutOfSpace))
    let entry = try harness.localTape("b")
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()
      await model.redownloadTapped("b")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.audioContents("a"), nil)
      expectNoDifference(harness.audioContents("b"), "new audio")
      expectNoDifference(
        model.activeRows.map(\.errorText),
        [
          "Couldn't download — couldn't save the audio",
          "Couldn't download — couldn't save the audio",
        ])
    }
  }

  @Test func tapeWithoutADownloadLinkFails() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.serverTapes.withValue { $0[0].downloadUrl = nil }
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.activeRows.first?.errorText, "Couldn't download — Playola didn't provide the audio")
      expectNoDifference(harness.downloadRequests.value, [])
    }
  }

  // MARK: - Re-download

  @Test func redownloadReplacesTheAudioAndKeepsTheProject() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let entry = try harness.localTape("a", pie: true, pieModifiedAt: Harness.dec2)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(
        model.activeRows, [Self.row("a", "In progress · edited Dec 2", .inProgress)])
      expectNoDifference(model.contextMenu(for: "a").redownloadTitle, "Re-download From Playola…")
      expectNoDifference(model.contextMenu(for: "a").isRedownloadDisabled, false)

      await model.redownloadTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.listRequests.value.count, 2)
      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("a")])
      expectNoDifference(harness.audioContents("a"), "new audio")
      expectNoDifference(FileManager.default.fileExists(atPath: harness.pieURL("a").path), true)
      expectNoDifference(
        model.activeRows, [Self.row("a", "In progress · edited Dec 2", .inProgress)])
    }
  }

  @Test func failedRedownloadKeepsTheOldAudioAndRetriesAsARedownload() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.plan(Harness.downloadURL("a"), .fail(URLError(.timedOut)))
    let entry = try harness.localTape("a")
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()

      await model.redownloadTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.audioContents("a"), "old audio")
      expectNoDifference(model.activeRows.first?.statusText, "Download failed")

      harness.plan(Harness.downloadURL("a"), .complete)
      model.downloadTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.audioContents("a"), "new audio")
      expectNoDifference(
        model.activeRows, [Self.row("a", "In progress · edited today", .inProgress)])
    }
  }

  @Test func redownloadIsDisabledWhileDownloading() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .hold)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()

        expectNoDifference(model.contextMenu(for: "a").isRedownloadDisabled, true)
        await model.redownloadTapped("a")
        expectNoDifference(harness.listRequests.value.count, 1)

        harness.completeHeld("a")
        await model.backgroundWorkFinished()
        expectNoDifference(model.contextMenu(for: "a").isRedownloadDisabled, false)
      }
    }
  }

  // MARK: - Low disk space

  @Test func lowDiskPausesDownloadsUntilSpaceIsFreed() async {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.banner,
        SourcetapeQueueModel.Banner(
          kind: .lowDisk,
          message:
            "Downloads are paused. Free up at least 5 GB of disk space, then try again (2.1 GB free now).",
          buttonTitle: "Try Again"))
      expectNoDifference(
        model.activeRows, [Self.row("a", "Paused · not enough disk space", .neutral)])
      expectNoDifference(harness.downloadRequests.value, [])

      await model.bannerButtonTapped()
      await model.backgroundWorkFinished()
      expectNoDifference(model.banner?.kind, .lowDisk)
      expectNoDifference(harness.downloadRequests.value, [])

      harness.freeBytes.setValue(100_000_000_000)
      await model.bannerButtonTapped()
      await model.backgroundWorkFinished()

      expectNoDifference(model.banner, nil)
      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("a")])
      expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
    }
  }

  // MARK: - Refresh triggers

  @Test func comingToTheForegroundRefreshesWithTheWindowClosed() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = await harness.startedModel()
        expectNoDifference(harness.listRequests.value.count, 1)

        harness.foreground.continuation.yield()
        await Task.megaYield()
        await model.backgroundWorkFinished()

        expectNoDifference(harness.listRequests.value.count, 2)
      }
    }
  }

  @Test func timerRefreshesEveryMinuteOnlyWhileTheWindowIsOpen() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = await harness.startedModel()
        await model.windowOpened()
        expectNoDifference(harness.listRequests.value.count, 1)

        await Task.megaYield()
        await harness.clock.advance(by: .seconds(59))
        await model.backgroundWorkFinished()
        expectNoDifference(harness.listRequests.value.count, 1)

        await harness.clock.advance(by: .seconds(1))
        await Task.megaYield()
        await model.backgroundWorkFinished()
        expectNoDifference(harness.listRequests.value.count, 2)

        model.windowClosed()
        await harness.clock.advance(by: .seconds(120))
        await Task.megaYield()
        await model.backgroundWorkFinished()
        expectNoDifference(harness.listRequests.value.count, 2)

        await model.windowOpened()
        expectNoDifference(harness.listRequests.value.count, 3)
        model.windowClosed()
      }
    }
  }

  @Test func closingTheWindowKeepsDownloading() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .hold)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await model.windowOpened()
        await Task.megaYield()

        model.windowClosed()
        harness.completeHeld("a")
        await model.backgroundWorkFinished()

        expectNoDifference(harness.cancelledDownloads.value, [])
        expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
      }
    }
  }

  @Test func refreshTappedWhileRefreshingJoinsTheRefreshInFlight() async {
    let harness = Harness()
    let gate = QueueGate()
    harness.listGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = SourcetapeQueueModel(session: await Self.launchedSession())
      let start = Task { await model.start() }
      await gate.waitUntilStarted()
      expectNoDifference(model.isRefreshButtonDisabled, true)

      let tapped = Task { await model.refreshTapped() }
      gate.open()
      await start.value
      await tapped.value
      await model.backgroundWorkFinished()

      expectNoDifference(harness.listRequests.value.count, 1)

      await model.refreshTapped()
      expectNoDifference(harness.listRequests.value.count, 2)
    }
  }

  @Test func signingOutCancelsDownloadsAndClearsTheList() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .hold)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let session = await Self.launchedSession()
        let model = SourcetapeQueueModel(session: session)
        await model.start()
        await Task.megaYield()

        await session.signOutTapped()
        await Task.megaYield()
        await model.backgroundWorkFinished()

        expectNoDifference(harness.cancelledDownloads.value, ["a"])
        expectNoDifference(model.screen, .signIn)
        expectNoDifference(model.activeRows, [])
      }
    }
  }

  @Test func switchingServersDropsTheOldServersList() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let gate = QueueGate()
    harness.listGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let session = await Self.launchedSession()
      let model = SourcetapeQueueModel(session: session)
      let start = Task { await model.start() }
      await gate.waitUntilStarted()

      await session.environmentPicked(.staging)
      gate.open()
      await start.value
      await model.backgroundWorkFinished()

      expectNoDifference(model.screen, .signIn)
      expectNoDifference(model.activeRows, [])
    }
  }

  // MARK: - Offline

  @Test func offlineOnFirstCheckShowsNotCheckedYetThenRecovers() async throws {
    let harness = Harness()
    harness.listError.setValue(URLError(.notConnectedToInternet))
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let entry = try harness.localTape("x", pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(model.screen, .list)
      expectNoDifference(model.banner?.kind, .offline)
      expectNoDifference(
        model.banner?.message, "Couldn't reach Playola. Trying again in 1 minute.")
      expectNoDifference(model.banner?.buttonTitle, "Try Again")
      expectNoDifference(model.headerSubtitle, "Not checked yet")
      expectNoDifference(model.activeRows, [])
      expectNoDifference(model.shouldShowEmptyState, true)
      expectNoDifference(model.emptyStateTitle, "Not checked yet")
      expectNoDifference(model.emptyStateMessage, nil)

      harness.listError.setValue(nil)
      await model.bannerButtonTapped()
      await model.backgroundWorkFinished()

      expectNoDifference(model.banner, nil)
      expectNoDifference(model.activeRows.map(\.id), ["a", "x"])
    }
  }

  @Test func offlineAfterACheckKeepsTheListAndWaitsForAConnection() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress), Harness.tape("b")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      harness.listError.setValue(URLError(.notConnectedToInternet))
      await model.refreshTapped()
      model.downloadTapped("b")

      expectNoDifference(model.headerSubtitle, "Last checked today at 9:14 AM")
      expectNoDifference(model.banner?.kind, .offline)
      expectNoDifference(
        model.banner?.message,
        "Couldn't reach Playola. Showing your sourcetapes from the last check. Trying again in 1 minute."
      )
      expectNoDifference(
        model.activeRows,
        [
          Self.row("a", "In progress · edited today", .inProgress),
          Self.row("b", "Waiting for a connection", .neutral),
        ])
      expectNoDifference(model.contextMenu(for: "a").isRedownloadDisabled, true)
      expectNoDifference(harness.downloadRequests.value, [])

      harness.listError.setValue(nil)
      await model.bannerButtonTapped()
      await model.backgroundWorkFinished()

      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("b")])
      expectNoDifference(model.activeRows[1], Self.row("b", Self.ready, .new))
    }
  }

  @Test func listRejectedByPlayolaSignsOut() async {
    let harness = Harness()
    harness.listError.setValue(PlayolaAPIError.unauthorized)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(model.screen, .signIn)
      expectNoDifference(
        model.signInWarning, "You were signed out of Playola. Sign in again to continue.")
    }
  }

  @Test func userLoadedLaterWhenLaunchWasOffline() async {
    let harness = Harness()
    harness.currentUserError.setValue(URLError(.notConnectedToInternet))
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.banner?.kind, .offline)
      expectNoDifference(harness.listRequests.value, [])

      harness.currentUserError.setValue(nil)
      await model.refreshTapped()

      expectNoDifference(model.banner, nil)
      expectNoDifference(model.activeRows.map(\.id), ["a"])
    }
  }

  // MARK: - Status updates

  @Test func openingANewTapeMarksItInProgressOnce() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    let entry = try harness.localTape("a")
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])

      model.rowTapped("a")
      await model.openButtonTapped()
      await model.openTapped("a")

      expectNoDifference(
        harness.documentEvents.value,
        [
          .openNewSourcetape(
            SourcetapeLaunchRequest(link: Harness.link("a"), audioURL: harness.audioURL("a")))
        ])
      expectNoDifference(harness.statusRequests.value.map(\.status), [.inProgress])
      expectNoDifference(
        model.activeRows, [Self.row("a", "In progress · edited today", .inProgress)])
    }
  }

  @Test func openingATapeWhoseDownloadFailsNeverMarksIt() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .fail(URLError(.networkConnectionLost)))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.openTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.documentEvents.value, [])
      expectNoDifference(harness.statusRequests.value, [])
      expectNoDifference(model.activeRows.first?.statusText, "Download failed")

      harness.plan(Harness.downloadURL("a"), .complete)
      model.downloadTapped("a")
      await model.backgroundWorkFinished()
      expectNoDifference(harness.documentEvents.value, [])
    }
  }

  @Test func markFinishedThenMoveBackToActive() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress, updatedAt: Harness.dec2)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      model.rowTapped("a")
      expectNoDifference(model.markButtonTitle, "Mark Finished")
      expectNoDifference(model.isMarkButtonDisabled, false)

      await model.markButtonTapped()

      expectNoDifference(
        harness.statusRequests.value,
        [
          Harness.StatusRequest(
            environment: .production, token: "T", stationId: "s1", sourceTapeId: "a",
            status: .processingCompleted)
        ])
      expectNoDifference(model.activeRows, [])
      expectNoDifference(model.finishedRows, [Self.row("a", "Finished · today", .neutral)])
      expectNoDifference(model.selectedTapeID, nil)

      model.finishedSectionToggled()
      model.rowTapped("a")
      expectNoDifference(model.markButtonTitle, "Move Back to Active")
      await model.markButtonTapped()

      expectNoDifference(harness.statusRequests.value.last?.status, .inProgress)
      expectNoDifference(
        model.activeRows, [Self.row("a", "In progress · edited today", .inProgress)])
    }
  }

  @Test func failedStatusUpdateRollsBackWithAnError() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(URLError(.notConnectedToInternet))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.isPresentingAlert, false)

      await model.markTapped("a")

      expectNoDifference(model.activeRows.map(\.id), ["a"])
      expectNoDifference(model.finishedRows, [])
      expectNoDifference(
        model.presentedAlert,
        PlayolaAlert(
          title: "Couldn't Update Sourcetape",
          message:
            "Couldn't update this sourcetape on Playola. Check your connection and try again."))
      expectNoDifference(model.isPresentingAlert, true)
      expectNoDifference(model.alertDismissLabel, "OK")

      model.errorDismissed()
      expectNoDifference(model.presentedAlert, nil)
      expectNoDifference(model.isPresentingAlert, false)
    }
  }

  @Test func statusUpdateRejectedByPlayolaSignsOut() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(PlayolaAPIError.unauthorized)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.markTapped("a")

      expectNoDifference(model.screen, .signIn)
      expectNoDifference(model.errorMessage, nil)
    }
  }

  @Test func conflictWithAProjectTurnsTheRowIntoARemovedRow() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(PlayolaAPIError.conflict)
    let entry = try harness.localTape("a", pie: true)
    harness.playolaLinks.setValue([harness.pieURL("a").path: Harness.link("a")])
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()

      await model.markTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(
        model.activeRows,
        [Self.row("a", "Removed from Playola · your edits are kept", .removed)])
      expectNoDifference(model.errorMessage, nil)
      expectNoDifference(harness.listRequests.value.count, 2)
      expectNoDifference(
        model.contextMenu(for: "a"),
        SourcetapeQueueModel.ContextMenu(
          openTitle: "Open", markTitle: "Mark Finished", isMarkDisabled: true,
          retryTitle: "Retry Download", isRetryDisabled: true,
          redownloadTitle: "Re-download From Playola…", isRedownloadDisabled: true))

      await model.openTapped("a")
      expectNoDifference(harness.documentEvents.value, [.openProject(harness.pieURL("a"))])
      expectNoDifference(harness.statusRequests.value.count, 1)
    }
  }

  @Test func conflictWithoutAProjectDropsTheRowWithAnError() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(PlayolaAPIError.conflict)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.markTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(model.activeRows, [])
      expectNoDifference(model.errorMessage, "This sourcetape was removed on Playola.")
    }
  }

  @Test func refreshDuringAStatusUpdateKeepsTheNewStatus() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let gate = QueueGate()
    harness.statusGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let mark = Task { await model.markTapped("a") }
      await gate.waitUntilStarted()
      await model.refreshTapped()
      expectNoDifference(model.finishedRows.map(\.id), ["a"])

      gate.open()
      await mark.value
      expectNoDifference(model.finishedRows.map(\.id), ["a"])
      expectNoDifference(model.activeRows, [])
    }
  }

  // MARK: - Removed tapes

  @Test func tapesGoneFromPlayolaKeepOnlyTheOnesWithProjects() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a", status: .inProgress), Harness.tape("b", status: .inProgress),
    ])
    let entries = [
      try harness.localTape("a", pie: true),
      try harness.localTape("b"),
      try harness.localTape("z", audio: nil, pie: true),
      try harness.localTape("y"),
    ]
    harness.playolaLinks.setValue([harness.pieURL("z").path: Harness.link("z", name: "Old Tape")])
    await withDependencies {
      harness.install(&$0, entries: entries)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(
        model.activeRows.map(\.id), ["a", "b", "z"])
      expectNoDifference(
        model.activeRows[2],
        Self.row(
          "z", "Removed from Playola · your edits are kept", .removed, title: "Old Tape",
          detail: "Bri Bagwell Radio"))

      harness.serverTapes.setValue([])
      await model.refreshTapped()

      expectNoDifference(
        model.activeRows,
        [
          Self.row("a", "Removed from Playola · your edits are kept", .removed),
          Self.row(
            "z", "Removed from Playola · your edits are kept", .removed, title: "Old Tape",
            detail: "Bri Bagwell Radio"),
        ])
      expectNoDifference(model.contextMenu(for: "a").isMarkDisabled, true)
    }
  }

  @Test func unreadableIndexKeepsTheLastKnownTapesAndQueuesNothing() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    let entries = [
      try harness.localTape("a"),
      try harness.localTape("z", audio: nil, pie: true),
    ]
    await withDependencies {
      harness.install(&$0, entries: entries)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(
        model.activeRows.map(\.statusText),
        [Self.ready, "Removed from Playola · your edits are kept"])

      harness.loadAllError.setValue(CocoaError(.fileReadCorruptFile))
      harness.serverTapes.setValue([Harness.tape("a"), Harness.tape("c")])
      await model.refreshTapped()
      await model.backgroundWorkFinished()

      expectNoDifference(model.activeRows.map(\.id), ["a", "c", "z"])
      expectNoDifference(model.activeRows[0].statusText, Self.ready)
      expectNoDifference(
        model.activeRows[2].statusText, "Removed from Playola · your edits are kept")
      expectNoDifference(harness.downloadRequests.value, [])

      harness.loadAllError.setValue(nil)
      await model.refreshTapped()
      await model.backgroundWorkFinished()

      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("c")])
    }
  }

  @Test func removedTapeCannotBeDownloaded() async throws {
    let harness = Harness()
    let entry = try harness.localTape("z", audio: nil, pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()

      model.downloadTapped("z")
      await model.redownloadTapped("z")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.downloadRequests.value, [])
    }
  }

  // MARK: - Opening

  @Test func openPrefersTheProject() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let entry = try harness.localTape("a", pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()

      await model.openTapped("a")

      expectNoDifference(harness.documentEvents.value, [.openProject(harness.pieURL("a"))])
      expectNoDifference(harness.statusRequests.value, [])
    }
  }

  @Test func openFallsBackToTheAudioWhenTheProjectWasDeleted() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let entry = try harness.localTape("a", pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()
      try? FileManager.default.removeItem(at: harness.pieURL("a"))

      await model.openTapped("a")

      expectNoDifference(
        harness.documentEvents.value,
        [
          .openNewSourcetape(
            SourcetapeLaunchRequest(link: Harness.link("a"), audioURL: harness.audioURL("a")))
        ])
    }
  }

  @Test func openBringsAnOpenWindowForward() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.openWindows.setValue([Harness.key("a")])
    let entry = try harness.localTape("a")
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()

      await model.openTapped("a")

      expectNoDifference(harness.documentEvents.value, [])
      expectNoDifference(harness.statusRequests.value, [])
    }
  }

  @Test func openShowsAnErrorWhenTheProjectWontOpen() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let entry = try harness.localTape("a", pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
      $0.sourcetapeDocuments.openProject = { _ in throw CocoaError(.fileReadCorruptFile) }
    } operation: {
      let model = await harness.startedModel()

      await model.openTapped("a")

      expectNoDifference(
        model.presentedAlert,
        PlayolaAlert(
          title: "Couldn't Open Sourcetape",
          message: "Couldn't open the project for this sourcetape."))
    }
  }

  @Test func removedTapeWithoutItsProjectShowsAnError() async throws {
    let harness = Harness()
    let entry = try harness.localTape("z", audio: nil, pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()
      try? FileManager.default.removeItem(at: harness.pieURL("z"))

      await model.openTapped("z")

      expectNoDifference(
        model.presentedAlert,
        PlayolaAlert(
          title: "Couldn't Open Sourcetape", message: "This sourcetape's audio isn't on this Mac."))
      expectNoDifference(harness.documentEvents.value, [])
    }
  }

  @Test func bottomBarFileButtonsOpenThePanels() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.importLocalAudioTapped()
      await model.openProjectFileTapped()

      expectNoDifference(harness.documentEvents.value, [.importLocalAudio, .openLocalProject])
    }
  }

  @Test func droppedAudioOpensInANewProjectWindow() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      let notes = URL(fileURLWithPath: "/tmp/notes.txt")
      let audio = URL(fileURLWithPath: "/tmp/interview.wav")

      expectNoDifference(model.filesDropped([notes]), false)
      expectNoDifference(harness.documentEvents.value, [])

      expectNoDifference(model.filesDropped([notes, audio]), true)
      expectNoDifference(harness.documentEvents.value, [.openLocalAudio(audio)])
    }
  }

  // MARK: - Sections, search and selection

  @Test func arrowKeysMoveTheSelectionThroughVisibleRows() async {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a", status: .inProgress),
      Harness.tape("b", status: .inProgress),
      Harness.tape("c", status: .processingCompleted),
    ])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      let active = model.activeRows.map(\.id)
      expectNoDifference(Set(active), ["a", "b"])

      model.downArrowPressed()
      expectNoDifference(model.selectedTapeID, active[0])
      model.downArrowPressed()
      expectNoDifference(model.selectedTapeID, active[1])
      model.downArrowPressed()
      expectNoDifference(model.selectedTapeID, active[1])

      model.finishedSectionToggled()
      model.downArrowPressed()
      expectNoDifference(model.selectedTapeID, "c")
      model.upArrowPressed()
      expectNoDifference(model.selectedTapeID, active[1])

      model.rowTapped(nil)
      model.upArrowPressed()
      expectNoDifference(model.selectedTapeID, "c")
    }
  }

  @Test func searchFiltersFinishedTapesAndHiddenSelectionClears() async {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a", status: .processingCompleted, name: "Morning Show"),
      Harness.tape("b", status: .processingCompleted, name: "Evening Show"),
      Harness.tape("c", status: .inProgress),
    ])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.shouldShowFinishedSearch, false)

      model.finishedSectionToggled()
      expectNoDifference(model.shouldShowFinishedSearch, true)
      expectNoDifference(model.finishedSearchPlaceholder, "Search finished sourcetapes")
      model.rowTapped("a")
      expectNoDifference(model.isOpenButtonDisabled, false)

      model.finishedSearchText = "evening"
      expectNoDifference(model.finishedRows.map(\.id), ["b"])
      expectNoDifference(model.finishedCountText, "2")
      expectNoDifference(model.selectedTapeID, nil)

      model.rowTapped("c")
      model.activeSectionToggled()
      expectNoDifference(model.isActiveExpanded, false)
      expectNoDifference(model.selectedTapeID, nil)
      expectNoDifference(model.isOpenButtonDisabled, true)
    }
  }

  // MARK: - Overlapping work

  @Test func markIsDisabledWhileAStatusUpdateIsInFlight() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let gate = QueueGate()
    harness.statusGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let mark = Task { await model.markTapped("a") }
      await gate.waitUntilStarted()
      expectNoDifference(model.contextMenu(for: "a").isMarkDisabled, true)
      await model.markTapped("a")

      gate.open()
      await mark.value
      expectNoDifference(harness.statusRequests.value.map(\.status), [.processingCompleted])
      expectNoDifference(model.finishedRows.map(\.id), ["a"])
      expectNoDifference(model.contextMenu(for: "a").isMarkDisabled, false)
    }
  }

  @Test func statusConfirmedDuringAListFetchOutlivesTheOlderList() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      let gate = QueueGate()
      harness.listGate.setValue(gate)

      let refresh = Task { await model.refreshTapped() }
      await gate.waitUntilStarted()
      await model.markTapped("a")
      gate.open()
      await refresh.value

      expectNoDifference(model.finishedRows.map(\.id), ["a"])
      expectNoDifference(model.activeRows, [])
    }
  }

  @Test func turningAutoDownloadOffLiftsAnEmptyLowDiskPause() async {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = await harness.startedModel()
        expectNoDifference(model.banner?.kind, .lowDisk)

        harness.setAutoDownload(false)
        await Task.megaYield()

        expectNoDifference(model.banner?.kind, .autoDownloadOff)
      }
    }
  }

  @Test func userDownloadRechecksDiskSpaceWhilePaused() async {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.banner?.kind, .lowDisk)

      harness.freeBytes.setValue(100_000_000_000)
      model.downloadTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(model.banner, nil)
      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("a")])
      expectNoDifference(model.activeRows, [Self.row("a", Self.ready, .new)])
    }
  }

  @Test func markingAWaitingNewTapeFinishedDropsItsDownload() async {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    harness.serverTapes.setValue([Harness.tape("a"), Harness.tape("b")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.markTapped("a")
      expectNoDifference(model.finishedRows, [Self.row("a", "Finished · today", .neutral)])
      expectNoDifference(model.banner?.kind, .lowDisk)

      harness.freeBytes.setValue(100_000_000_000)
      await model.bannerButtonTapped()
      await model.backgroundWorkFinished()
      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("b")])
    }
  }

  @Test func markingAFailedNewTapeFinishedClearsTheFailure() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .fail(URLError(.networkConnectionLost)))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.activeRows.map(\.statusText), ["Download failed"])

      await model.markTapped("a")

      expectNoDifference(model.finishedRows, [Self.row("a", "Finished · today", .neutral)])
    }
  }

  @Test func tapeFinishedOnPlayolaClearsItsFailedDownload() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.plan(Harness.downloadURL("a"), .fail(URLError(.networkConnectionLost)))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      expectNoDifference(model.activeRows.map(\.statusText), ["Download failed"])
      harness.serverTapes.setValue([Harness.tape("a", status: .processingCompleted)])

      await model.refreshTapped()

      expectNoDifference(model.finishedRows, [Self.row("a", "Finished · today", .neutral)])
    }
  }

  @Test func missingTokenShowsTheOfflineBanner() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      @Dependency(\.playolaTokenStore) var tokenStore
      let model = await harness.startedModel()
      try? await tokenStore.delete(.production)

      await model.refreshTapped()

      expectNoDifference(model.banner?.kind, .offline)
    }
  }

  @Test func firstWindowOpenRefreshesAStaleList() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      await withMainSerialExecutor {
        let model = await harness.startedModel()
        harness.currentDate.setValue(Harness.now.addingTimeInterval(600))

        await model.windowOpened()

        expectNoDifference(harness.listRequests.value.count, 2)
        model.windowClosed()
      }
    }
  }

  @Test func statusConfirmedDuringAFailedListFetchDoesNotOutliveIt() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      let gate = QueueGate()
      harness.listGate.setValue(gate)
      harness.listError.setValue(URLError(.timedOut))

      let refresh = Task { await model.refreshTapped() }
      await gate.waitUntilStarted()
      await model.markTapped("a")
      gate.open()
      await refresh.value
      harness.listGate.setValue(nil)
      harness.listError.setValue(nil)

      await model.markTapped("a")
      await model.refreshTapped()

      expectNoDifference(model.activeRows.map(\.id), ["a"])
      expectNoDifference(model.finishedRows, [])
    }
  }

  @Test func failedMarkFinishedKeepsAPausedDownload() async {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    harness.serverTapes.setValue([Harness.tape("a")])
    harness.statusError.setValue(URLError(.notConnectedToInternet))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      await model.markTapped("a")

      expectNoDifference(
        model.activeRows, [Self.row("a", "Paused · not enough disk space", .neutral)])
      expectNoDifference(model.banner?.kind, .lowDisk)
    }
  }

  @Test func downloadFinishingDuringARefreshUpdatesAnIndexedTape() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress), Harness.tape("b")])
    harness.plan(Harness.downloadURL("b"), .hold)
    let entries = [try harness.localTape("a", pie: true), try harness.localTape("b", audio: nil)]
    await withDependencies {
      harness.install(&$0, entries: entries)
    } operation: {
      await withMainSerialExecutor {
        let model = SourcetapeQueueModel(session: await Self.launchedSession())
        await model.start()
        await Task.megaYield()
        let gate = QueueGate()
        harness.linkGate.setValue(gate)
        harness.serverTapes.setValue([Harness.tape("b")])

        let refresh = Task { await model.refreshTapped() }
        await gate.waitUntilStarted()
        harness.completeHeld("b")
        await Task.megaYield()
        gate.open()
        await refresh.value
        await model.backgroundWorkFinished()

        expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("b")])
        expectNoDifference(model.activeRows.first, Self.row("b", Self.ready, .new))
      }
    }
  }

  @Test func conflictDuringARefreshKeepsTheTapeDropped() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a", status: .inProgress), Harness.tape("c", status: .inProgress),
    ])
    let entry = try harness.localTape("a", pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      await withMainSerialExecutor {
        let model = await harness.startedModel()
        let gate = QueueGate()
        harness.linkGate.setValue(gate)
        harness.serverTapes.setValue([Harness.tape("c", status: .inProgress)])
        harness.statusError.setValue(PlayolaAPIError.conflict)

        let refresh = Task { await model.refreshTapped() }
        await gate.waitUntilStarted()
        let mark = Task { await model.markTapped("c") }
        await Task.megaYield()
        gate.open()
        await refresh.value
        await mark.value

        expectNoDifference(model.activeRows.map(\.id), ["a"])
      }
    }
  }

  @Test func tapeRestoredOnPlayolaAfterAConflictComesBack() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(PlayolaAPIError.conflict)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      await model.markTapped("a")
      await model.backgroundWorkFinished()

      await model.refreshTapped()

      expectNoDifference(model.activeRows.map(\.id), ["a"])
    }
  }

  @Test func openingAgainAfterFreeingDiskSpaceDownloadsAndOpens() async {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      await model.openTapped("a")
      expectNoDifference(harness.downloadRequests.value, [])

      harness.freeBytes.setValue(100_000_000_000)
      await model.openTapped("a")
      await model.backgroundWorkFinished()

      expectNoDifference(harness.downloadRequests.value, [Harness.downloadURL("a")])
      expectNoDifference(harness.documentEvents.value.count, 1)
    }
  }

  @Test func selectedTapeRemovedOnPlayolaStaysSelected() async throws {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let entry = try harness.localTape("a", pie: true)
    await withDependencies {
      harness.install(&$0, entries: [entry])
    } operation: {
      let model = await harness.startedModel()
      model.selectedTapeID = "a"

      harness.serverTapes.setValue([])
      await model.refreshTapped()

      expectNoDifference(model.selectedTapeID, "a")
    }
  }

  // MARK: - Helpers

  static func launchedSession() async -> PlayolaSessionModel {
    let session = PlayolaSessionModel(allowsServerSwitching: true)
    await session.appLaunched()
    return session
  }

  // MARK: - Project window bridge

  @Test func bridgeSnapshotIsUnavailableBeforeTheFirstLoadAndWhenSignedOut() async {
    let harness = Harness()
    harness.tokens.setValue([:])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.bridgeSnapshot(for: Harness.key("a")),
        SourcetapeQueueBridge.Snapshot(
          environment: nil, tapeState: .unavailable, isUpdating: false))
    }
  }

  @Test func bridgeSnapshotReadsActiveFinishedAndMissingTapes() async {
    let harness = Harness()
    harness.serverTapes.setValue([
      Harness.tape("a", status: .inProgress),
      Harness.tape("b", status: .processingCompleted),
    ])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      expectNoDifference(
        model.bridgeSnapshot(for: Harness.key("a")),
        SourcetapeQueueBridge.Snapshot(
          environment: .production, tapeState: .active, isUpdating: false))
      expectNoDifference(
        model.bridgeSnapshot(for: Harness.key("b")),
        SourcetapeQueueBridge.Snapshot(
          environment: .production, tapeState: .finished, isUpdating: false))
      expectNoDifference(
        model.bridgeSnapshot(for: Harness.key("z")),
        SourcetapeQueueBridge.Snapshot(
          environment: .production, tapeState: .unavailable, isUpdating: false))
      expectNoDifference(
        model.bridgeSnapshot(for: Harness.key("a", .staging)),
        SourcetapeQueueBridge.Snapshot(
          environment: .production, tapeState: .unavailable, isUpdating: false))
    }
  }

  @Test func bridgeSnapshotIsUpdatingWhileTheStatusUpdateRuns() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    let gate = QueueGate()
    harness.statusGate.setValue(gate)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let toggle = Task { await model.projectBridge.toggleFinished(Harness.key("a")) }
      await gate.waitUntilStarted()
      expectNoDifference(model.bridgeSnapshot(for: Harness.key("a")).isUpdating, true)

      gate.open()
      let outcome = await toggle.value
      expectNoDifference(outcome, .updated)
      expectNoDifference(
        model.bridgeSnapshot(for: Harness.key("a")),
        SourcetapeQueueBridge.Snapshot(
          environment: .production, tapeState: .finished, isUpdating: false))
      expectNoDifference(model.finishedRows.map(\.id), ["a"])
    }
  }

  @Test func bridgeToggleMovesAFinishedTapeBackToActive() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .processingCompleted)])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let outcome = await model.projectBridge.toggleFinished(Harness.key("a"))
      expectNoDifference(outcome, .updated)
      expectNoDifference(harness.statusRequests.value.last?.status, .inProgress)
      expectNoDifference(model.activeRows.map(\.id), ["a"])
    }
  }

  @Test func bridgeToggleFailureLeavesTheQueueErrorAlone() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(URLError(.notConnectedToInternet))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let outcome = await model.projectBridge.toggleFinished(Harness.key("a"))
      expectNoDifference(outcome, .failed)
      expectNoDifference(model.errorMessage, nil)
      expectNoDifference(model.activeRows.map(\.id), ["a"])
    }
  }

  @Test func bridgeToggleRejectedByPlayolaSignsOutAndReportsSignedOut() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(PlayolaAPIError.unauthorized)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let outcome = await model.projectBridge.toggleFinished(Harness.key("a"))
      expectNoDifference(outcome, .signedOut)
      expectNoDifference(model.screen, .signIn)
      expectNoDifference(model.errorMessage, nil)
    }
  }

  @Test func bridgeToggleConflictReportsRemovedWithoutAQueueError() async {
    let harness = Harness()
    harness.serverTapes.setValue([Harness.tape("a", status: .inProgress)])
    harness.statusError.setValue(PlayolaAPIError.conflict)
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let outcome = await model.projectBridge.toggleFinished(Harness.key("a"))
      expectNoDifference(outcome, .removed)
      await model.backgroundWorkFinished()
      expectNoDifference(model.errorMessage, nil)
    }
  }

  @Test func bridgeToggleOnATapeNotInTheListReportsRemoved() async {
    let harness = Harness()
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()

      let outcome = await model.projectBridge.toggleFinished(Harness.key("a"))
      expectNoDifference(outcome, .removed)
      expectNoDifference(harness.statusRequests.value, [])
    }
  }

  // MARK: - Open Settings…

  @Test func autoDownloadOffBannerOpensSettingsOnThePlayolaTab() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.serverTapes.setValue([Harness.tape("a")])
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      @Shared(.settingsTab) var settingsTab
      expectNoDifference(model.banner?.kind, .autoDownloadOff)

      let opensSettings = await model.bannerButtonTapped()

      expectNoDifference(opensSettings, true)
      expectNoDifference(settingsTab, .playola)
    }
  }

  @Test func recoveringFromTheOfflineBannerWithAutoDownloadOffDoesNotOpenSettings() async {
    let harness = Harness()
    harness.setAutoDownload(false)
    harness.listError.setValue(URLError(.notConnectedToInternet))
    await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      @Shared(.settingsTab) var settingsTab
      expectNoDifference(model.banner?.kind, .offline)

      harness.listError.setValue(nil)
      let opensSettings = await model.bannerButtonTapped()

      expectNoDifference(model.banner?.kind, .autoDownloadOff)
      expectNoDifference(opensSettings, false)
      expectNoDifference(settingsTab, .general)
    }
  }
}
