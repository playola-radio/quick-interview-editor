import Dependencies
import Foundation
import Observation
import Sharing

/// The app's one Playola sign-in: restore at launch, sign in through the browser, sign
/// out, and server switching. It is the only writer of `@Shared(.playolaAccount)`.
///
/// Every async step captures the environment and `generation` before it awaits and drops
/// its result when either changed, so a late answer from an old attempt or server never
/// publishes or saves anything. Every abort bumps `generation`.
@MainActor
@Observable
final class PlayolaSessionModel: ViewModel {
  enum Attempt: Equatable {
    case idle, waiting, failed
  }

  // MARK: - Dependencies
  @ObservationIgnored @Dependency(\.playolaTokenStore) var tokenStore
  @ObservationIgnored @Dependency(\.playolaAPI) var api
  @ObservationIgnored @Dependency(\.playolaBrowserAuth) var browserAuth
  @ObservationIgnored @Dependency(\.secureRandom) var secureRandom

  // MARK: - Shared State
  @ObservationIgnored @Shared(.playolaAccount) var account
  @ObservationIgnored @Shared(.playolaEnvironment) var environmentSetting

  // MARK: - Initialization
  init(allowsServerSwitching: Bool = PlayolaEnvironment.allowsSwitching) {
    self.allowsServerSwitching = allowsServerSwitching
    super.init()
    let environment = PlayolaEnvironment.resolved(
      environmentSetting, allowsSwitching: allowsServerSwitching)
    $account.withLock { $0.environment = environment }
  }

  // MARK: - Properties
  let allowsServerSwitching: Bool
  private(set) var attempt: Attempt = .idle
  private(set) var signOutFailed = false
  private var generation = 0
  private var didLaunch = false
  private var signOutInProgress = false
  /// The restore or `/v1/users/me` load in flight, so a retry joins it instead of racing it.
  private var userLoad: Task<UserLoadResult, Never>?

  /// A user load's outcome: the user, `nil` when it ended signed out, or the error that stopped
  /// it (`CancellationError` when a sign-out or server switch superseded it).
  typealias UserLoadResult = Result<PlayolaUser?, any Error>

  // MARK: - User Actions
  func appLaunched() async {
    guard !didLaunch else { return }
    didLaunch = true
    let environment = account.environment
    let generation = generation
    await trackUserLoad { await $0.restore(environment: environment, generation: generation) }
  }

  /// Loads the signed-in user if a launch or sign-in couldn't (Playola was unreachable). Joins
  /// any restore or user load already in flight and reports that one's outcome instead of
  /// starting another.
  /// - Returns: The signed-in user, or `nil` when signed out — including just now, because
  ///   Playola rejected the token — or before the launch restore has started.
  /// - Throws: Why the user couldn't be loaded, e.g. a `URLError` while offline.
  func retryLoadCurrentUserIfNeeded() async throws -> PlayolaUser? {
    if let userLoad, !account.isSignedOut { return try await userLoad.value.get() }
    guard case .signedIn(let loaded) = account.status else { return nil }
    if let loaded { return loaded }
    let environment = account.environment
    let generation = generation
    return try await trackUserLoad { model in
      let token: String?
      do {
        token = try await model.tokenStore.load(environment)
      } catch {
        return .failure(error)
      }
      guard model.isCurrent(environment, generation) else { return .failure(CancellationError()) }
      guard let token else {
        model.setStatus(.signedOut(nil))
        return .success(nil)
      }
      return await model.loadCurrentUser(
        token: token, environment: environment, generation: generation)
    }.get()
  }

  /// A Playola request made with `token` came back 401. Signs out as rejected only when the token
  /// belongs to the current server's live sign-in, so a stale token's late 401 never signs out a
  /// newer session.
  func handleUnauthorized(token: String, environment: PlayolaEnvironment) async {
    guard environment == account.environment, case .signedIn = account.status else { return }
    let generation = generation
    let deleted: Bool
    do {
      deleted = try await tokenStore.deleteIfMatching(token, environment)
    } catch {
      AppLog.playola.error(
        "Couldn't delete the rejected Playola sign-in: \(String(describing: error), privacy: .public)"
      )
      return
    }
    guard deleted, isCurrent(environment, generation), case .signedIn = account.status else {
      return
    }
    supersedeUserLoad()
    setStatus(.signedOut(.rejectedByPlayola))
  }

  func signInTapped() async {
    guard attempt != .waiting, account.isSignedOut else { return }
    generation += 1
    attempt = .waiting
    let environment = account.environment
    let generation = generation
    let authAttempt = PlayolaPKCE.makeAttempt(
      stateBytes: secureRandom.bytes(32), verifierBytes: secureRandom.bytes(32))
    do {
      let callback = try await browserAuth.authenticate(
        PlayolaPKCE.authorizeURL(environment: environment, attempt: authAttempt),
        PlayolaPKCE.callbackScheme)
      guard isCurrent(environment, generation) else { return }
      let code = try PlayolaPKCE.code(fromCallback: callback, expectedState: authAttempt.state)
      let newToken = try await api.exchangeCode(environment, code, authAttempt.verifier)
      guard isCurrent(environment, generation) else { return }
      try await tokenStore.save(newToken, environment)
      guard isCurrent(environment, generation) else {
        await discardCanceledSignIn(newToken, environment)
        return
      }
      setStatus(.signedIn(nil))
      attempt = .idle
      signOutFailed = false
      await trackUserLoad {
        await $0.loadCurrentUser(token: newToken, environment: environment, generation: generation)
      }
    } catch {
      guard isCurrent(environment, generation) else { return }
      if error as? PlayolaBrowserAuthError == .canceled {
        attempt = .idle
      } else {
        AppLog.playola.error(
          "Playola sign-in failed: \(Self.typeName(of: error), privacy: .public)")
        attempt = .failed
      }
    }
  }

  func cancelSignInTapped() {
    abortBrowserSignIn()
  }

  func signOutTapped() async {
    guard case .signedIn = account.status, !signOutInProgress else { return }
    signOutInProgress = true
    defer { signOutInProgress = false }
    supersedeUserLoad()
    let environment = account.environment
    let generation = generation
    do {
      try await tokenStore.delete(environment)
    } catch {
      guard isCurrent(environment, generation) else { return }
      AppLog.playola.error(
        "Couldn't delete the Playola sign-in: \(String(describing: error), privacy: .public)")
      signOutFailed = true
      return
    }
    guard isCurrent(environment, generation) else { return }
    setStatus(.signedOut(nil))
    signOutFailed = false
  }

  func environmentPicked(_ environment: PlayolaEnvironment) async {
    guard allowsServerSwitching, environment != account.environment else { return }
    supersedeUserLoad()
    abortBrowserSignIn()
    attempt = .idle
    signOutFailed = false
    $environmentSetting.withLock { $0 = environment }
    $account.withLock { $0 = PlayolaAccount(environment: environment, status: .restoring) }
    let generation = generation
    await trackUserLoad { await $0.restore(environment: environment, generation: generation) }
  }

  // MARK: - Private Helpers
  @discardableResult
  private func trackUserLoad(
    _ work: @escaping @MainActor (PlayolaSessionModel) async -> UserLoadResult
  ) async -> UserLoadResult {
    let task = Task { await work(self) }
    userLoad = task
    let result = await task.value
    if userLoad == task { userLoad = nil }
    return result
  }

  private func restore(environment: PlayolaEnvironment, generation: Int) async -> UserLoadResult {
    let loaded: String?
    do {
      loaded = try await tokenStore.load(environment)
    } catch {
      guard isCurrent(environment, generation) else { return .failure(CancellationError()) }
      AppLog.playola.error(
        "Couldn't read the Playola sign-in: \(String(describing: error), privacy: .public)")
      setStatus(.signedOut(nil))
      return .success(nil)
    }
    guard isCurrent(environment, generation) else { return .failure(CancellationError()) }
    guard let loaded else {
      setStatus(.signedOut(nil))
      return .success(nil)
    }
    setStatus(.signedIn(nil))
    return await loadCurrentUser(token: loaded, environment: environment, generation: generation)
  }

  private func loadCurrentUser(
    token: String, environment: PlayolaEnvironment, generation: Int
  ) async -> UserLoadResult {
    do {
      let user = try await api.currentUser(environment, token)
      guard isCurrent(environment, generation) else { return .failure(CancellationError()) }
      setStatus(.signedIn(user))
      return .success(user)
    } catch PlayolaAPIError.unauthorized {
      guard isCurrent(environment, generation) else { return .failure(CancellationError()) }
      do {
        _ = try await tokenStore.deleteIfMatching(token, environment)
      } catch {
        AppLog.playola.error(
          "Couldn't delete the rejected Playola sign-in: \(String(describing: error), privacy: .public)"
        )
      }
      guard isCurrent(environment, generation) else { return .failure(CancellationError()) }
      setStatus(.signedOut(.rejectedByPlayola))
      return .success(nil)
    } catch {
      guard isCurrent(environment, generation) else { return .failure(CancellationError()) }
      AppLog.playola.error(
        "Couldn't load the Playola user: \(Self.typeName(of: error), privacy: .public)")
      return .failure(error)
    }
  }

  /// Ends the session's current attempt: bumps `generation` and cancels the user load in flight,
  /// so a caller joined to it isn't left waiting on a request whose answer will be dropped.
  private func supersedeUserLoad() {
    generation += 1
    userLoad?.cancel()
  }

  /// Cancelling the caller's `Task` doesn't end the browser session, so every abort
  /// while waiting has to close it explicitly.
  private func abortBrowserSignIn() {
    guard attempt == .waiting else { return }
    generation += 1
    attempt = .idle
    browserAuth.cancel()
  }

  private func discardCanceledSignIn(_ token: String, _ environment: PlayolaEnvironment) async {
    do {
      _ = try await tokenStore.deleteIfMatching(token, environment)
    } catch {
      AppLog.playola.error(
        "Couldn't delete the canceled Playola sign-in: \(String(describing: error), privacy: .public)"
      )
    }
  }

  private func isCurrent(_ environment: PlayolaEnvironment, _ generation: Int) -> Bool {
    environment == account.environment && generation == self.generation
  }

  private func setStatus(_ status: PlayolaAccount.Status) {
    $account.withLock { $0.status = status }
  }

  private static func typeName(of error: any Error) -> String {
    String(describing: type(of: error))
  }
}
