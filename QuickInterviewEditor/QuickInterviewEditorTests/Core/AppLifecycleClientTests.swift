import AppKit
import CustomDump
import Foundation
import Testing

@testable import PlayolaInterviewEditor

struct AppLifecycleClientTests {

  @Test func didBecomeActiveYieldsForEachActivation() async {
    let center = NotificationCenter()
    let client = AppLifecycleClient.live(center: center)
    let stream = client.didBecomeActive()
    var iterator = stream.makeAsyncIterator()

    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    let first: Void? = await iterator.next()
    let second: Void? = await iterator.next()

    #expect(first != nil)
    #expect(second != nil)
  }
}
