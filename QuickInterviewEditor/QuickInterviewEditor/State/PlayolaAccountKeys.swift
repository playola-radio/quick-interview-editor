import Sharing

extension SharedKey where Self == InMemoryKey<PlayolaAccount>.Default {
  static var playolaAccount: Self {
    Self[
      .inMemory("playolaAccount"),
      default: PlayolaAccount(environment: .production, status: .restoring)
    ]
  }
}

extension SharedKey where Self == AppStorageKey<PlayolaEnvironment>.Default {
  static var playolaEnvironment: Self {
    Self[.appStorage("playolaEnvironment"), default: .production]
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// Whether new sourcetapes download as soon as they're assigned (the Settings checkbox).
  static var autoDownloadNewSourcetapes: Self {
    Self[.appStorage("autoDownloadNewSourcetapes"), default: true]
  }
}
