import CustomDump
import Foundation
import Testing

@testable import PlayolaInterviewEditor

struct TapeIndexStoreClientTests {
  private let productionKey = TapeIndexKey(
    environment: .production, sourceTapeId: "9a2b4d6e-0000-4000-8000-000000000002")
  private let stagingKey = TapeIndexKey(
    environment: .staging, sourceTapeId: "9a2b4d6e-0000-4000-8000-000000000002")
  private let stationId = "77c1f0aa-0000-4000-8000-000000000001"
  private let downloadedAt = Date(timeIntervalSince1970: 1_797_282_240)

  // MARK: - Persistence

  @Test func entriesSurviveAReloadFromDisk() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let audio = try writeAudio(client.audioDestination(productionKey, "wav"))
    let pie = try makePie(root.appending(component: "Wildflowers Interview.pie"))
    try await client.recordDownload(productionKey, stationId, audio, downloadedAt)
    try await client.recordPiePath(productionKey, stationId, pie)

    let reloaded = TapeIndexStoreClient.store(.live(root: root))
    let entries = try await reloaded.loadAll()
    let expectedEntry = TapeIndexEntry(
      environment: .production, sourceTapeId: productionKey.sourceTapeId, stationId: stationId,
      audioPath: "Playola Sourcetapes/production/\(productionKey.sourceTapeId).wav",
      downloadedAt: downloadedAt, piePath: pie.standardizedFileURL.path)
    expectNoDifference(entries.map(\.entry), [expectedEntry])
    expectNoDifference(entries.first?.resolvedAudioURL?.standardizedFileURL, audio)
    expectNoDifference(entries.first?.resolvedPieURL?.path, pie.standardizedFileURL.path)
    #expect(entries.first?.pieModifiedAt != nil)

    let json = try #require(
      try JSONSerialization.jsonObject(
        with: Data(contentsOf: root.appending(component: "tape-index.json"))) as? [String: Any])
    expectNoDifference(json["schemaVersion"] as? Int, 1)
    let written = try #require((json["entries"] as? [[String: Any]])?.first)
    expectNoDifference(written["downloadedAt"] as? String, "2026-12-14T21:04:00.000Z")
    expectNoDifference(written["environment"] as? String, "production")
  }

  @Test func aMissingIndexReadsAsEmpty() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let entries = try await client.loadAll()
    let entry = try await client.entry(productionKey)
    expectNoDifference(entries, [])
    expectNoDifference(entry, nil)
  }

  @Test func entriesAreIsolatedPerEnvironment() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let productionAudio = try writeAudio(client.audioDestination(productionKey, "wav"))
    try await client.recordDownload(productionKey, stationId, productionAudio, downloadedAt)

    let stagingBefore = try await client.entry(stagingKey)
    expectNoDifference(stagingBefore, nil)
    let pie = try makePie(root.appending(component: "Staging.pie"))
    try await client.recordPiePath(stagingKey, "staging-station", pie)

    let production = try #require(try await client.entry(productionKey))
    let staging = try #require(try await client.entry(stagingKey))
    expectNoDifference(production.entry.piePath, nil)
    expectNoDifference(production.entry.stationId, stationId)
    expectNoDifference(staging.entry.audioPath, nil)
    expectNoDifference(staging.entry.stationId, "staging-station")
  }

  @Test func theSameTapeIdOnTwoServersGetsTwoAudioDestinations() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let production = client.audioDestination(productionKey, "wav")
    let staging = client.audioDestination(stagingKey, "wav")
    #expect(production != staging)
    expectNoDifference(
      production.path,
      root.standardizedFileURL.path
        + "/Playola Sourcetapes/production/9a2b4d6e-0000-4000-8000-000000000002.wav")
    expectNoDifference(
      staging.path,
      root.standardizedFileURL.path
        + "/Playola Sourcetapes/staging/9a2b4d6e-0000-4000-8000-000000000002.wav")
  }

  @Test func audioOutsideTheStoreIsRefused() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    await #expect(throws: TapeIndexError.audioOutsideStore("elsewhere.wav")) {
      try await client.recordDownload(
        productionKey, stationId, URL(filePath: "/tmp/elsewhere.wav"), downloadedAt)
    }
  }

  // MARK: - Resolution

  @Test func aDeletedOrMovedPieResolvesNilButKeepsItsPointerAndTheAudio() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let audio = try writeAudio(client.audioDestination(productionKey, "wav"))
    let pie = try makePie(root.appending(component: "Interview.pie"))
    try await client.recordDownload(productionKey, stationId, audio, downloadedAt)
    try await client.recordPiePath(productionKey, stationId, pie)

    try FileManager.default.moveItem(at: pie, to: root.appending(component: "Moved.pie"))
    let moved = try #require(try await client.entry(productionKey))
    expectNoDifference(moved.resolvedPieURL, nil)
    expectNoDifference(moved.pieModifiedAt, nil)
    expectNoDifference(moved.resolvedAudioURL?.standardizedFileURL, audio)
    expectNoDifference(moved.entry.piePath, pie.standardizedFileURL.path)

    try FileManager.default.removeItem(at: root.appending(component: "Moved.pie"))
    let deleted = try #require(try await client.loadAll().first)
    expectNoDifference(deleted.resolvedPieURL, nil)
    expectNoDifference(deleted.entry.piePath, pie.standardizedFileURL.path)
  }

  @Test func deletedAudioResolvesNilButKeepsItsPointer() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let audio = try writeAudio(client.audioDestination(productionKey, "m4a"))
    try await client.recordDownload(productionKey, stationId, audio, downloadedAt)
    try FileManager.default.removeItem(at: audio)

    let entry = try #require(try await client.entry(productionKey))
    expectNoDifference(entry.resolvedAudioURL, nil)
    expectNoDifference(
      entry.entry.audioPath, "Playola Sourcetapes/production/\(productionKey.sourceTapeId).m4a")
  }

  // MARK: - Merging

  @Test func concurrentDownloadsAreAllRecorded() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TapeIndexStore.live(root: root)
    let client = TapeIndexStoreClient.store(store)
    let keys = (0..<20).map {
      TapeIndexKey(environment: .production, sourceTapeId: "tape-\($0)")
    }
    try await withThrowingTaskGroup(of: Void.self) { group in
      for key in keys {
        group.addTask {
          try await client.recordDownload(
            key, "station", client.audioDestination(key, "wav"), Date(timeIntervalSince1970: 0))
        }
      }
      try await group.waitForAll()
    }
    let reloaded = try await TapeIndexStoreClient.store(.live(root: root)).loadAll()
    expectNoDifference(Set(reloaded.map(\.key)), Set(keys))
  }

  @Test func aReDownloadKeepsTheProjectLink() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let pie = try makePie(root.appending(component: "Interview.pie"))
    try await client.recordPiePath(productionKey, stationId, pie)
    let audio = try writeAudio(client.audioDestination(productionKey, "wav"))
    try await client.recordDownload(productionKey, stationId, audio, downloadedAt)

    let later = Date(timeIntervalSince1970: 1_797_300_000)
    try await client.recordDownload(productionKey, stationId, audio, later)

    let entry = try #require(try await client.entry(productionKey))
    expectNoDifference(entry.entry.piePath, pie.standardizedFileURL.path)
    expectNoDifference(entry.entry.downloadedAt, later)
    expectNoDifference(entry.resolvedPieURL?.path, pie.standardizedFileURL.path)
  }

  // MARK: - Managed project paths

  @Test(
    arguments: [
      ("Wildflowers Interview", "Wildflowers Interview.pie"),
      ("AC/DC: Live", "AC-DC- Live.pie"),
      ("  ..hidden take  ", "hidden take.pie"),
      ("Tab\tand\nnewline", "Tabandnewline.pie"),
      ("   ", "Untitled Sourcetape.pie"),
      ("...", "Untitled Sourcetape.pie"),
    ])
  func managedNamesAreSanitised(_ name: String, _ expected: String) async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let url = try await client.managedPieURL(name)
    expectNoDifference(url.lastPathComponent, expected)
    expectNoDifference(url.deletingLastPathComponent().lastPathComponent, "Playola Projects")
  }

  @Test func aVeryLongNameIsShortened() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let url = try await client.managedPieURL(String(repeating: "a", count: 400))
    expectNoDifference(url.lastPathComponent, String(repeating: "a", count: 120) + ".pie")
  }

  @Test func managedNamesSkipPathsOnDiskInTheIndexAndReserved() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let projects = root.appending(component: "Playola Projects")
    _ = try makePie(projects.appending(component: "Interview.pie"))
    try await client.recordPiePath(
      productionKey, stationId, projects.appending(component: "interview 2.pie"))

    let first = try await client.managedPieURL("Interview")
    let second = try await client.managedPieURL("Interview")
    expectNoDifference(
      [first.lastPathComponent, second.lastPathComponent], ["Interview 3.pie", "Interview 4.pie"])
  }

  @Test func concurrentManagedNamesForTheSameTapeNameAreDistinct() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let urls = try await withThrowingTaskGroup(of: URL.self) { group in
      for _ in 0..<10 {
        group.addTask { try await client.managedPieURL("Wildflowers Interview") }
      }
      return try await group.reduce(into: [URL]()) { $0.append($1) }
    }
    expectNoDifference(Set(urls).count, 10)
  }

  @Test func reservingAManagedNamePersistsNothing() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    _ = try await client.managedPieURL("Interview")
    let entries = try await client.loadAll()
    expectNoDifference(entries, [])
    #expect(
      !FileManager.default.fileExists(atPath: root.appending(component: "tape-index.json").path))
  }

  @Test func recordingTheSavedPathClearsItsReservation() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TapeIndexStore.live(root: root)
    let client = TapeIndexStoreClient.store(store)
    let url = try await client.managedPieURL("Interview")
    let reservedBefore = await store.reservedPaths
    expectNoDifference(reservedBefore.count, 1)
    _ = try makePie(url)
    try await client.recordPiePath(productionKey, stationId, url)
    let reservedAfter = await store.reservedPaths
    let piePath = try await client.entry(productionKey)?.entry.piePath
    expectNoDifference(reservedAfter, [])
    expectNoDifference(piePath, url.standardizedFileURL.path)
  }

  @Test func releasingAFailedSaveFreesTheName() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TapeIndexStore.live(root: root)
    let client = TapeIndexStoreClient.store(store)
    let reserved = try await client.managedPieURL("Interview")
    await client.releaseManagedPieURL(reserved)
    let reservedAfter = await store.reservedPaths
    expectNoDifference(reservedAfter, [])
    let next = try await client.managedPieURL("Interview")
    let entries = try await client.loadAll()
    expectNoDifference(next, reserved)
    expectNoDifference(entries, [])
  }

  // MARK: - Playola link

  @Test func readPlayolaLinkReadsALinkedPackage() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var file = Fixtures.projectFile()
    file.playolaLink = Fixtures.playolaTapeLink()
    let url = try writePackage(file, to: root.appending(component: "Linked.pie"))
    let client = TapeIndexStoreClient.store(.live(root: root))
    let link = await client.readPlayolaLink(url)
    expectNoDifference(link, Fixtures.playolaTapeLink())
  }

  @Test func readPlayolaLinkIsNilForAnUnlinkedPackage() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = try writePackage(
      Fixtures.projectFile(), to: root.appending(component: "Unlinked.pie"))
    let client = TapeIndexStoreClient.store(.live(root: root))
    let link = await client.readPlayolaLink(url)
    expectNoDifference(link, nil)
  }

  @Test func readPlayolaLinkIsNilForAMissingPath() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let client = TapeIndexStoreClient.store(.live(root: root))
    let link = await client.readPlayolaLink(root.appending(component: "Missing.pie"))
    expectNoDifference(link, nil)
  }

  // MARK: - In-memory variant

  @Test func inMemoryStoreRoundTripsWithoutWritingAnIndex() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let seeded = TapeIndexEntry(
      environment: .staging, sourceTapeId: "seeded", stationId: stationId)
    let client = TapeIndexStoreClient.inMemory(root: root, [seeded])
    let audio = try writeAudio(client.audioDestination(productionKey, "wav"))
    try await client.recordDownload(productionKey, stationId, audio, downloadedAt)

    let entries = try await client.loadAll()
    expectNoDifference(entries.map(\.key), [seeded.key, productionKey])
    expectNoDifference(entries.last?.resolvedAudioURL?.standardizedFileURL, audio)
    #expect(
      !FileManager.default.fileExists(atPath: root.appending(component: "tape-index.json").path))
  }

  // MARK: - Helpers

  private func makeRoot() throws -> URL {
    let root = URL.temporaryDirectory.appending(
      component: "qie-tape-index-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root.standardizedFileURL
  }

  private func writeAudio(_ url: URL) throws -> URL {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("audio".utf8).write(to: url)
    return url.standardizedFileURL
  }

  private func makePie(_ url: URL) throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func writePackage(_ file: ProjectFile, to url: URL) throws -> URL {
    try ProjectPackage.encode(
      file: file, plan: Fixtures.editPlan(),
      audio: FileWrapper(regularFileWithContents: Data("audio".utf8))
    ).write(to: url, options: [], originalContentsURL: nil)
    return url
  }
}
