import Foundation
import IdentifiedCollections

@testable import PlayolaInterviewEditor

private final class BundleToken {}

enum Fixtures {
  static func editPlan() -> EditPlan {
    let url = Bundle(for: BundleToken.self)
      .url(forResource: "edit-plan", withExtension: "json")!
    // A missing or corrupt bundled fixture should fail the test suite loudly.
    // swiftlint:disable:next force_try
    return try! EditPlan.decoded(from: url)
  }

  /// A schema-v2 solo transcript: per-word `confidence`, `transcript_segments`,
  /// and long inter-word silences at sentence ends.
  static func editPlanV2() -> EditPlan {
    let url = Bundle(for: BundleToken.self)
      .url(forResource: "edit-plan-v2", withExtension: "json")!
    // swiftlint:disable:next force_try
    return try! EditPlan.decoded(from: url)
  }

  /// The committed project-sidecar fixture: two pending cut suggestions and empty
  /// reserved speaker fields.
  static func projectStateData() -> Data {
    let url = Bundle(for: BundleToken.self)
      .url(forResource: "project-state", withExtension: "json")!
    // swiftlint:disable:next force_try
    return try! Data(contentsOf: url)
  }

  static func projectState() -> ProjectState {
    // swiftlint:disable:next force_try
    try! JSONDecoder().decode(ProjectState.self, from: projectStateData())
  }

  /// A `CutSuggestion` with sensible defaults; override only what a test cares about.
  static func cutSuggestion(
    id: UUID,
    productType: ProductType = .spotlight,
    title: String = "A story",
    song: String? = nil,
    songVerified: Bool = false,
    wordIDs: [Word.ID] = [1, 2, 3],
    startSample: Int = 44100,
    endSample: Int = 441000,
    startSec: Double = 1,
    endSec: Double = 10,
    durationSec: Double = 9,
    rank: Int = 0,
    score: Double = 0.5,
    status: CutSuggestion.Status = .pending
  ) -> CutSuggestion {
    CutSuggestion(
      id: id, productType: productType, title: title, song: song,
      songVerified: songVerified, wordIDs: wordIDs,
      startSample: startSample, endSample: endSample,
      startSec: startSec, endSec: endSec, durationSec: durationSec,
      rank: rank, score: score, status: status,
      provenance: CutSuggestion.Provenance(
        model: "claude-sonnet-5", promptVersion: "v1", productSpecVersion: "v1",
        transcriptHash: "t", sourceFingerprint: "fp", diarizationHash: nil))
  }

  static func uuid(_ index: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
  }

  static func slice(id: UUID = uuid(1), start: Int = 0, end: Int = 100) -> Slice {
    Slice(
      id: id, name: "Slice", startSample: start, endSample: end, wordIDs: [1, 2],
      snippet: "hello world")
  }

  static func timelineRemoval(id: UUID = uuid(2), range: Range<Int> = 100..<200) -> TimelineRemoval
  {
    TimelineRemoval(
      id: id, removedRange: range, crossfade: Crossfade(lengthSamples: 480, curve: .equalPower))
  }

  static func projectSource(
    originalFileName: String = "interview.mp3",
    originalPath: String? = "/Users/host/Desktop/interview.mp3",
    originalFingerprint: String = "orig-fp",
    canonicalFingerprint: String = "canonical-fp",
    canonicalByteCount: Int = 4096,
    importedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
    sampleRate: Int = 44100,
    channels: Int = 1,
    durationSamples: Int = 441_000
  ) -> ProjectSource {
    ProjectSource(
      originalFileName: originalFileName, originalPath: originalPath,
      originalFingerprint: originalFingerprint, canonicalFingerprint: canonicalFingerprint,
      canonicalByteCount: canonicalByteCount, importedAt: importedAt, sampleRate: sampleRate,
      channels: channels, durationSamples: durationSamples)
  }

  static func projectFile(
    schemaVersion: Int = ProjectFile.currentSchemaVersion,
    source: ProjectSource = projectSource(),
    engine: ProjectEngineInfo = ProjectEngineInfo(engineFingerprint: "engine-fp"),
    content: EditorDocumentState = editorDocumentState()
  ) -> ProjectFile {
    ProjectFile(schemaVersion: schemaVersion, source: source, engine: engine, content: content)
  }

  static func playolaTapeLink(
    environment: PlayolaEnvironment = .staging,
    stationId: String = "77c1f0aa-0000-4000-8000-000000000001",
    sourceTapeId: String = "9a2b4d6e-0000-4000-8000-000000000002",
    stationName: String = "Wildflowers Radio",
    sourceTapeName: String = "Wildflowers Interview"
  ) -> PlayolaTapeLink {
    PlayolaTapeLink(
      environment: environment, stationId: stationId, sourceTapeId: sourceTapeId,
      stationName: stationName, sourceTapeName: sourceTapeName)
  }

  static func editorDocumentState(
    slices: IdentifiedArrayOf<Slice> = [slice()],
    timelineRemovals: IdentifiedArrayOf<TimelineRemoval> = [timelineRemoval()],
    cutSuggestions: IdentifiedArrayOf<CutSuggestion> = [cutSuggestion(id: uuid(3))],
    speakerCountOverride: Int? = 2,
    speakerDisplayNames: [String: String] = ["0": "Host"]
  ) -> EditorDocumentState {
    EditorDocumentState(
      slices: slices, timelineRemovals: timelineRemovals, cutSuggestions: cutSuggestions,
      speakerCountOverride: speakerCountOverride, speakerDisplayNames: speakerDisplayNames)
  }

  /// A stand-in canonical audio URL for tests. A tiny real file backs it so export's
  /// pre-render existence check passes; its bytes are never decoded (audio I/O is mocked).
  static let canonicalAudioURL: URL = {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("qie-canonical.aiff")
    if !FileManager.default.fileExists(atPath: url.path) {
      try? Data("canonical".utf8).write(to: url)
    }
    return url
  }()

  static func transcriptionResult(
    _ plan: EditPlan = editPlan(), canonicalAudioURL: URL = canonicalAudioURL
  ) -> TranscriptionResult {
    TranscriptionResult(editPlan: plan, canonicalAudioURL: canonicalAudioURL)
  }
}

/// Stand-in for `exportRender.renderSlice`: writes a stub AIFF at the job's output URL,
/// exactly like the live `ExportAudioRenderer` would (but with no real audio content).
/// Free (non-isolated) function so it can be called directly from a `@Sendable` test
/// override without crossing back onto a `@MainActor` suite's isolation.
func writeStubAIFF(_ job: ExportRenderJob) throws {
  try Data("aiff".utf8).write(to: job.outputURL)
}

/// The sourcetapes a Playola editor sees in the Sourcetapes window, as the design draws them.
/// Dates are relative to `SourcetapeQueueHarness.now` (Dec 16, 2026), in UTC.
enum SourcetapeFixtures {
  static let briBagwell = SourceTapeStation(id: "s1", name: "Bri Bagwell Radio")
  static let jacobStelly = SourceTapeStation(id: "s2", name: "Jacob Stelly Radio")
  static let kaitlinButts = SourceTapeStation(id: "s3", name: "Kaitlin Butts Radio")

  static func day(_ month: Int, _ day: Int) -> Date {
    var components = DateComponents(year: 2026, month: month, day: day, hour: 15)
    components.timeZone = TimeZone(identifier: "UTC")
    return Calendar(identifier: .gregorian).date(from: components)!
  }

  static func tape(
    _ id: String, _ name: String, _ duration: String, _ station: SourceTapeStation,
    added: Date, updated: Date? = nil, status: SourceTapeStatus = .new
  ) -> SourceTape {
    var tape = SourcetapeQueueHarness.tape(
      id, status: status, name: name, durationMS: milliseconds(duration), createdAt: added,
      updatedAt: updated ?? added)
    tape.stationId = station.id
    tape.station = station
    return tape
  }

  static let wildflowers = tape(
    "wildflowers", "Wildflowers Interview — Tom Petty tribute", "52:14", briBagwell,
    added: SourcetapeQueueHarness.now)
  static let shakeyGraves = tape(
    "shakey", "Shakey Graves — ACL backstage", "1:12:40", jacobStelly, added: day(12, 2),
    status: .inProgress)
  static let kaceyMusgraves = tape(
    "kacey", "Kacey Musgraves — phone-in", "38:05", briBagwell, added: day(12, 1))
  static let waylon = tape(
    "waylon", "Waylon tribute night — raw", "1:47:22", kaitlinButts, added: day(11, 30))
  static let grueneHall = tape(
    "gruene", "Gruene Hall panel — session 3", "1:05:10", jacobStelly, added: day(11, 29))
  static let robertEarlKeen = tape(
    "rek", "Robert Earl Keen — farewell show", "1:05:12", briBagwell, added: day(12, 2),
    status: .inProgress)

  /// Thirty-one finished tapes; the first ten are the ones the design names.
  static let finished: [SourceTape] = {
    let named = [
      ("lyle", "Lyle Lovett — KUTX live hour", "58:31", briBagwell, day(11, 21), day(11, 25)),
      ("margo", "Margo Price — tour stop", "44:02", kaitlinButts, day(11, 18), day(11, 24)),
      (
        "billy", "Billy Joe Shaver tribute — panel", "1:31:55", jacobStelly, day(11, 12),
        day(11, 20)
      ),
      ("charley", "Charley Crockett — Gruene Hall", "49:40", briBagwell, day(11, 10), day(11, 14)),
      ("sierra", "Sierra Ferrell — studio visit", "36:12", jacobStelly, day(11, 6), day(11, 11)),
      (
        "turnpike", "Turnpike Troubadours — reunion", "1:08:03", kaitlinButts, day(11, 3),
        day(11, 7)
      ),
      ("colter", "Colter Wall — phone interview", "27:45", briBagwell, day(10, 30), day(11, 2)),
      (
        "asleep", "Asleep at the Wheel — 50 years", "1:22:18", jacobStelly, day(10, 26), day(10, 31)
      ),
      (
        "willie", "Willie Nelson birthday — callers", "2:04:10", kaitlinButts, day(10, 22),
        day(10, 29)
      ),
      ("molly", "Molly Tuttle — backstage", "41:37", briBagwell, day(10, 18), day(10, 24)),
    ]
    let stations = [briBagwell, jacobStelly, kaitlinButts]
    let older = (1...21).map { index in
      (
        "archive\(index)", "Station archive — session \(index)", "45:00", stations[index % 3],
        day(9, 30 - index), day(10, 1)
      )
    }
    return (named + older).map { id, name, duration, station, added, updated in
      tape(
        id, name, duration, station, added: added, updated: updated, status: .processingCompleted)
    }
  }()

  private static func milliseconds(_ duration: String) -> Int {
    duration.split(separator: ":").reduce(0) { $0 * 60 + Int($1)! } * 1000
  }
}
