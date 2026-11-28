import XCTest

@testable import Runner

@available(iOS 16.1, *)
final class ComputerActivityAttributesTests: XCTestCase {
  typealias State = ComputerActivityAttributes.ContentState

  func testOldPushKeepsCountersAndIgnoresDetails() throws {
    let decoder = JSONDecoder()
    let attributes = try decoder.decode(
      ComputerActivityAttributes.self,
      from: Data(#"{"deviceId":"relay-device","computerName":"Legacy computer name"}"#.utf8))
    let state = try decoder.decode(
      State.self,
      from: Data(#"{"running":2,"waiting":1,"need":"approval","startedAt":100,"title":"Legacy session title"}"#.utf8))

    XCTAssertEqual(attributes.deviceId, "relay-device")
    XCTAssertEqual(state, State(running: 2, waiting: 1, need: .approval, startedAt: 100))
    XCTAssertEqual(try encodedKeys(attributes), ["deviceId"])
    XCTAssertEqual(try encodedKeys(state), ["running", "waiting", "need", "startedAt"])
  }

  func testNewOrUnsupportedCategoryFallsBackToCountsAndTime() throws {
    let state = try JSONDecoder().decode(
      State.self,
      from: Data(#"{"running":0,"waiting":1,"need":"future-category","startedAt":100,"endedAt":200,"version":3,"activityEnvelope":"opaque"}"#.utf8))

    XCTAssertEqual(state, State(running: 0, waiting: 1, need: nil, startedAt: 100, endedAt: 200))
    XCTAssertEqual(try encodedKeys(state), ["running", "waiting", "startedAt", "endedAt"])
  }

  func testDelegationCategoryIsRecognized() throws {
    let state = try JSONDecoder().decode(
      State.self,
      from: Data(#"{"running":0,"waiting":1,"need":"delegation","startedAt":100}"#.utf8))
    XCTAssertEqual(state.need, .delegation)
  }

  private func encodedKeys(_ value: some Encodable) throws -> Set<String> {
    let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    return Set(try XCTUnwrap(raw as? [String: Any]).keys)
  }
}

@available(iOS 17.2, *)
final class ActivityTokenTests: XCTestCase {
  func testReportsCurrentStartTokenBeforeAnUpdateAndPrefersItToAnOlderEvent() {
    var nativeToken = Data([0x01])
    let bridge = PushBridge(currentActivityStartToken: { nativeToken })
    XCTAssertEqual(bridge.reportedActivityStartToken, "01")
    nativeToken = Data([0x02])
    bridge.receiveActivityStartToken("01")
    XCTAssertEqual(bridge.reportedActivityStartToken, "02")
  }

  func testRetriesTransientActivityReportWithIdenticalPayload() async throws {
    let relay = FakeActivityRelay(replies: [nil, 503, 200])
    let reporter = makeReporter(relay)
    await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "01")
    let requests = await relay.requests
    XCTAssertEqual(requests.count, 3)
    let first = try XCTUnwrap(requests.first)
    XCTAssertEqual(first.url?.path, "/v1/push/activity")
    XCTAssertTrue(requests.allSatisfy { $0.httpBody == first.httpBody })
  }

  func testDoesNotRetryDeniedActivityReport() async {
    for status in [401, 403] {
      let relay = FakeActivityRelay(replies: [status, 200])
      let reporter = makeReporter(relay)
      await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "01")
      await reporter.flush()
      let requests = await relay.requests
      XCTAssertEqual(requests.count, 1)
    }
  }

  func testDoesNotRetryWhileTheRelayIsThrottling() async {
    let relay = FakeActivityRelay(replies: [429, 200])
    let reporter = makeReporter(relay)
    await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "01")
    let requestCount = await relay.requests.count
    XCTAssertEqual(requestCount, 1)
  }

  func testAnUpdatedTokenSupersedesTheUnconfirmedReport() async throws {
    let relay = FakeActivityRelay(replies: [200], holdFirst: true)
    let reporter = makeReporter(relay)
    let first = Task {
      await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "01")
    }
    await relay.waitForFirst()
    await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "02")
    await relay.completeFirst(with: nil)
    await first.value
    let requests = await relay.requests
    let tokens = try requests.map { request in
      let fields = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
      return (fields as? [String: Any])?["updateToken"] as? String
    }
    XCTAssertEqual(tokens, ["01", "02"])
  }

  private func makeReporter(_ relay: FakeActivityRelay) -> ActivityReporter {
    ActivityReporter(
      credentials: { (URL(string: "https://relay.invalid")!, "fixture-registration", "fixture-key") },
      send: { await relay.send($0) })
  }
}

private actor FakeActivityRelay {
  private var replies: [Int?]
  private let holdFirst: Bool
  private var waiter: CheckedContinuation<Void, Never>?
  private var held: CheckedContinuation<Int?, Never>?
  private(set) var requests: [URLRequest] = []

  init(replies: [Int?], holdFirst: Bool = false) {
    self.replies = replies
    self.holdFirst = holdFirst
  }

  func send(_ request: URLRequest) async -> Int? {
    requests.append(request)
    if holdFirst, requests.count == 1 {
      return await withCheckedContinuation { continuation in
        held = continuation
        waiter?.resume()
        waiter = nil
      }
    }
    return replies.isEmpty ? nil : replies.removeFirst()
  }

  func waitForFirst() async {
    if held != nil { return }
    await withCheckedContinuation { waiter = $0 }
  }

  func completeFirst(with status: Int?) {
    held?.resume(returning: status)
    held = nil
  }
}
