import Sharing

/// The Settings window's tabs, so other windows can choose which one Settings opens on.
enum SettingsTab: String, Hashable, Sendable {
  case general, suggestions, clipBoundaries, playbackLatency, playola
}

extension SharedKey where Self == InMemoryKey<SettingsTab>.Default {
  static var settingsTab: Self {
    Self[.inMemory("settingsTab"), default: .general]
  }
}
