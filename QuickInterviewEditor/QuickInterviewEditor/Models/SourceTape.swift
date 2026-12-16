import Foundation

/// A long recording on Playola assigned to an editor to cut into clips, as returned by
/// `GET /v1/users/:userId/source-tapes` and `PUT /v1/stations/:stationId/source-tapes/:id`.
/// Review state is server truth: it is never stored in a `.pie`.
struct SourceTape: Codable, Equatable, Identifiable, Sendable {
  var id: String
  var stationId: String
  var name: String
  var durationMS: Int
  var status: SourceTapeStatus
  var editorId: String?
  /// Presigned, so it expires; always taken from the freshest list response.
  var previewUrl: URL?
  /// Presigned, so it expires; always taken from the freshest list response.
  var downloadUrl: URL?
  var createdAt: Date
  var updatedAt: Date
  /// Present only when the list is requested with `includeStation=true`.
  var station: SourceTapeStation?
  /// Present only when the list is requested with `includeSubmissionCounts=true`.
  var submissionCounts: SubmissionCounts?
}

enum SourceTapeStatus: String, Codable, Equatable, Sendable {
  case new
  case inProgress
  case processingCompleted
}

struct SourceTapeStation: Codable, Equatable, Sendable {
  var id: String
  var name: String
  var curatorName: String?
  var imageUrl: URL?
}

struct SubmissionCounts: Codable, Equatable, Sendable {
  var total: Int
  var readyForReview: Int
  var changesRequested: Int
  var approved: Int
}
