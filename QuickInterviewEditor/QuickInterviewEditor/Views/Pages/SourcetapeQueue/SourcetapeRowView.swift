import SwiftUI

/// One sourcetape row: name, duration · station · added date, and its status line with an
/// optional progress bar, error line and inline Download/Retry button. Every string and state
/// comes from `SourcetapeQueueModel.Row`.
struct SourcetapeRowView: View {
  let row: SourcetapeQueueModel.Row
  let isSelected: Bool
  let inlineButtonTapped: () -> Void

  private static let progressWidth: CGFloat = 200

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: 3) {
        Text(row.title)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
        Text(row.detail)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 24)
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Circle()
            .fill(row.statusTone.color)
            .frame(width: 8, height: 8)
          Text(row.statusText)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .lineLimit(1)
        }
        if let progress = row.progress {
          ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.15))
            Capsule().fill(row.statusTone.color).frame(width: Self.progressWidth * progress)
          }
          .frame(width: Self.progressWidth, height: 4)
        }
        if let errorText = row.errorText {
          Text(errorText)
            .font(.system(size: 12))
            .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.42))
            .lineLimit(1)
        }
      }
      .frame(width: 300, alignment: .leading)
      HStack(spacing: 0) {
        Spacer(minLength: 0)
        if let title = row.inlineButtonTitle {
          Button(title, action: inlineButtonTapped)
        }
      }
      .frame(width: 96)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 6)
        .fill(isSelected ? Color(red: 0.02, green: 0.16, blue: 0.31) : Color.clear)
    )
    .contentShape(Rectangle())
  }
}

extension SourcetapeQueueModel.StatusTone {
  /// The status dot's color.
  var color: Color {
    switch self {
    case .new: Color(red: 0.33, green: 0.78, blue: 0.47)
    case .inProgress: Color(red: 0.96, green: 0.82, blue: 0.35)
    case .downloading: Color(red: 0.04, green: 0.52, blue: 1)
    case .neutral: Color(white: 0.45)
    case .failed: Color(red: 1, green: 0.27, blue: 0.23)
    case .removed: Color(red: 1, green: 0.58, blue: 0.0)
    }
  }
}
