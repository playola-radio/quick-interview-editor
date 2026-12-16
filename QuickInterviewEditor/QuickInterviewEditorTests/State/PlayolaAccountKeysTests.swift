import CustomDump
import Dependencies
import Foundation
import Sharing
import Testing

@testable import PlayolaInterviewEditor

struct PlayolaAccountKeysTests {

  @Test func autoDownloadNewSourcetapesDefaultsToOn() {
    withDependencies {
      $0.defaultAppStorage = UserDefaults(suiteName: "playola-keys-\(UUID())")!
    } operation: {
      @Shared(.autoDownloadNewSourcetapes) var autoDownload

      expectNoDifference(autoDownload, true)
    }
  }

  @Test func autoDownloadNewSourcetapesReadsItsStoredKey() {
    let defaults = UserDefaults(suiteName: "playola-keys-\(UUID())")!
    defaults.set(false, forKey: "autoDownloadNewSourcetapes")
    withDependencies {
      $0.defaultAppStorage = defaults
    } operation: {
      @Shared(.autoDownloadNewSourcetapes) var autoDownload

      expectNoDifference(autoDownload, false)
    }
  }
}
