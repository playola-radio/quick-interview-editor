import SwiftUI

/// The Sourcetapes window: sign-in, the first check, or the ACTIVE / FINISHED list with its
/// banner, over a bottom bar with the local-file flows and the selected tape's actions. Every
/// string and every decision comes from `SourcetapeQueueModel`.
struct SourcetapeQueueView: View {
  @Bindable var model: SourcetapeQueueModel
  @Environment(\.openSettings) private var openSettings

  var body: some View {
    VStack(spacing: 0) {
      content
      bottomBar
    }
    .frame(minWidth: 760, minHeight: 480)
    .background(Color.black)
    .dropDestination(for: URL.self) { urls, _ in model.filesDropped(urls) }
    .alert(
      model.presentedAlert?.title ?? "",
      isPresented: Binding(
        get: { model.isPresentingAlert }, set: { if !$0 { model.errorDismissed() } })
    ) {
      Button(model.alertDismissLabel) { model.errorDismissed() }
    } message: {
      Text(model.presentedAlert?.message ?? "")
    }
  }

  @ViewBuilder private var content: some View {
    switch model.screen {
    case .signIn:
      signIn
    case .loading:
      header
      loading
    case .list:
      header
      if let banner = model.banner {
        bannerView(banner)
      }
      list
    }
  }

  // MARK: - Header

  private var header: some View {
    HStack(alignment: .center) {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.headerTitle)
          .font(.system(size: 17, weight: .bold))
        if let subtitle = model.headerSubtitle {
          Text(subtitle)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      if model.shouldShowRefreshButton {
        Button(model.refreshButtonTitle) { Task { await model.refreshTapped() } }
          .disabled(model.isRefreshButtonDisabled)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
    .background(Color(white: 0.12))
  }

  // MARK: - Sign in

  private var signIn: some View {
    VStack(spacing: 14) {
      Image(systemName: "dot.radiowaves.left.and.right")
        .font(.system(size: 34, weight: .semibold))
        .foregroundStyle(Color.accentColor)
      Text(model.signInTitle)
        .font(.system(size: 17, weight: .bold))
      Text(model.signInMessage)
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
      if let warning = model.signInWarning {
        Text(warning)
          .font(.system(size: 12))
          .foregroundStyle(Color.orange)
          .multilineTextAlignment(.center)
      }
      HStack(spacing: 10) {
        Button(model.signInButtonTitle) { Task { await model.signInTapped() } }
          .buttonStyle(.borderedProminent)
          .disabled(model.isSignInButtonDisabled)
        if model.shouldShowCancelSignIn {
          Button(model.cancelSignInButtonTitle) { model.cancelSignInTapped() }
        }
      }
    }
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Loading

  private var loading: some View {
    VStack(spacing: 14) {
      ProgressView()
        .controlSize(.regular)
      Text(model.loadingMessage)
        .font(.system(size: 15, weight: .semibold))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Banner

  private func bannerView(_ banner: SourcetapeQueueModel.Banner) -> some View {
    HStack(spacing: 12) {
      Image(systemName: banner.kind.symbol)
        .foregroundStyle(Color.orange)
      Text(banner.message)
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 12)
      Button(banner.buttonTitle) { Task { await bannerButtonTapped() } }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 10)
    .background(Color(red: 0.16, green: 0.11, blue: 0.02))
  }

  private func bannerButtonTapped() async {
    if await model.bannerButtonTapped() { openSettings() }
  }

  // MARK: - List

  private var list: some View {
    ScrollViewReader { proxy in
      scrollingList
        .onChange(of: model.selectedTapeID) { _, id in
          if let id { proxy.scrollTo(id) }
        }
    }
  }

  private var scrollingList: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        sectionHeader(
          title: model.activeSectionTitle, count: model.activeCountText,
          isExpanded: model.isActiveExpanded, toggled: model.activeSectionToggled)
        if model.isActiveExpanded {
          if model.shouldShowEmptyState {
            emptyState
          }
          rows(model.activeRows)
        }
        HStack {
          sectionHeader(
            title: model.finishedSectionTitle, count: model.finishedCountText,
            isExpanded: model.isFinishedExpanded, toggled: model.finishedSectionToggled)
          Spacer()
          if model.shouldShowFinishedSearch {
            TextField(model.finishedSearchPlaceholder, text: $model.finishedSearchText)
              .textFieldStyle(.roundedBorder)
              .frame(width: 220)
          }
        }
        .padding(.top, 14)
        if model.isFinishedExpanded {
          rows(model.finishedRows)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .onTapGesture { model.rowTapped(nil) }
    .focusable()
    .focusEffectDisabled()
    .onKeyPress(.upArrow) {
      model.upArrowPressed()
      return .handled
    }
    .onKeyPress(.downArrow) {
      model.downArrowPressed()
      return .handled
    }
  }

  private func sectionHeader(
    title: String, count: String, isExpanded: Bool, toggled: @escaping () -> Void
  ) -> some View {
    Button(action: toggled) {
      HStack(spacing: 8) {
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .frame(width: 12)
        Text(title)
          .font(.system(size: 12, weight: .semibold))
          .kerning(0.6)
        Text(count)
          .font(.system(size: 12))
          .foregroundStyle(.tertiary)
      }
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private var emptyState: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(model.emptyStateTitle)
        .font(.system(size: 14, weight: .semibold))
      if let message = model.emptyStateMessage {
        Text(message)
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
      }
    }
    .padding(.leading, 28)
    .padding(.vertical, 12)
  }

  private func rows(_ rows: [SourcetapeQueueModel.Row]) -> some View {
    ForEach(rows) { row in
      SourcetapeRowView(
        row: row, isSelected: model.isRowSelected(row.id),
        inlineButtonTapped: { model.downloadTapped(row.id) }
      )
      .onTapGesture(count: 2) { Task { await model.openTapped(row.id) } }
      .simultaneousGesture(TapGesture().onEnded { model.rowTapped(row.id) })
      .contextMenu { contextMenu(for: row.id) }
    }
  }

  @ViewBuilder private func contextMenu(for id: SourceTape.ID) -> some View {
    let menu = model.contextMenu(for: id)
    Button(menu.openTitle) { Task { await model.openTapped(id) } }
    Button(menu.markTitle) { Task { await model.markTapped(id) } }
      .disabled(menu.isMarkDisabled)
    Divider()
    Button(menu.retryTitle) { model.downloadTapped(id) }
      .disabled(menu.isRetryDisabled)
    Button(menu.redownloadTitle) { Task { await model.redownloadTapped(id) } }
      .disabled(menu.isRedownloadDisabled)
  }

  // MARK: - Bottom bar

  private var bottomBar: some View {
    HStack(spacing: 10) {
      Button(model.importLocalAudioButtonTitle) {
        Task { await model.importLocalAudioTapped() }
      }
      Button(model.openProjectFileButtonTitle) { Task { await model.openProjectFileTapped() } }
      Spacer()
      if model.shouldShowBottomBarTapeActions {
        Button(model.markButtonTitle) { Task { await model.markButtonTapped() } }
          .disabled(model.isMarkButtonDisabled)
        Button(model.openButtonTitle) { Task { await model.openButtonTapped() } }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(model.isOpenButtonDisabled)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(Color(white: 0.12))
  }
}

extension SourcetapeQueueModel.Banner.Kind {
  /// The banner's leading icon.
  var symbol: String {
    switch self {
    case .offline: "wifi.slash"
    case .lowDisk: "externaldrive.badge.exclamationmark"
    case .autoDownloadOff: "arrow.down.to.line"
    }
  }
}

/// The Sourcetapes window scene's content: the queue plus its window lifecycle. Opening it
/// starts the launch-time work (move-to-Applications prompt, updater) and the 60-second
/// refresh; closing it stops the timer. Hands the window's `openWindow` to the app delegate so a
/// Dock-icon reopen can bring it back.
struct SourcetapeQueueWindowContent: View {
  let model: SourcetapeQueueModel
  @Environment(AppLaunchModel.self) private var launch
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    SourcetapeQueueView(model: model)
      .onAppear {
        let openSourcetapes = openWindow
        SourcetapeQueueWindowOpener.shared.queueWindowAppeared { openSourcetapes(id: $0) }
        launch.viewAppeared()
      }
      .task { await model.windowOpened() }
      .onDisappear { model.windowClosed() }
  }
}

/// Reaches the Sourcetapes `Window` scene from outside it, through an `openWindow` action
/// captured from whichever SwiftUI window appeared last.
@MainActor
final class SourcetapeQueueWindowOpener {
  static let windowID = "sourcetapes"
  static let shared = SourcetapeQueueWindowOpener()

  private var openWindow: ((String) -> Void)?
  private var queueWindowHasAppeared = false

  func queueWindowAppeared(_ openWindow: @escaping (String) -> Void) {
    self.openWindow = openWindow
    queueWindowHasAppeared = true
  }

  /// The Sourcetapes window is the launch window, but macOS window restoration skips its
  /// `.presented` launch behavior; the first project window to appear brings it up instead.
  func projectWindowAppeared(_ openWindow: @escaping (String) -> Void) {
    self.openWindow = openWindow
    guard !queueWindowHasAppeared else { return }
    queueWindowHasAppeared = true
    openWindow(Self.windowID)
  }

  /// For a Dock-icon reopen; `false` when no window has appeared yet.
  func open() -> Bool {
    guard let openWindow else { return false }
    openWindow(Self.windowID)
    return true
  }
}
