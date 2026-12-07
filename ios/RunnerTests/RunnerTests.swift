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

  func testAbsentOrNullCategoryPreservesActivityEnvelope() throws {
    for category in ["", #", "need": null"#] {
      let payload =
        #"{"running":1,"waiting":0,"startedAt":100,"activityEnvelope":"opaque""# + category + "}"
      let state = try JSONDecoder().decode(State.self, from: Data(payload.utf8))

      XCTAssertNil(state.need)
      XCTAssertEqual(state.activityEnvelope, "opaque")
      XCTAssertEqual(try encodedKeys(state), ["running", "waiting", "startedAt", "activityEnvelope"])
    }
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
final class ActivityStartTokenTests: XCTestCase {
  private var announced = 0

  private func makeBridge(_ nativeToken: @escaping () -> Data?) -> PushBridge {
    let bridge = PushBridge(currentActivityStartToken: nativeToken)
    _ = bridge.onListen(withArguments: nil) { [weak self] event in
      if (event as? [String: Any])?["type"] as? String == "tokens" { self?.announced += 1 }
    }
    return bridge
  }

  /// Events reach Flutter through the main queue.
  private func drainMainQueue() {
    let drained = expectation(description: "main queue")
    DispatchQueue.main.async { drained.fulfill() }
    wait(for: [drained], timeout: 1)
  }

  func testTheStreamWinsOverAnOlderSynchronousValue() {
    let bridge = makeBridge { Data([0x01]) }
    XCTAssertNil(bridge.reportedActivityStartToken)
    bridge.receiveActivityStartToken("02", sequence: 1)
    XCTAssertEqual(bridge.reportedActivityStartToken, "02")
    XCTAssertFalse(bridge.activityStartTokenPending)
    bridge.finishActivityStartTokenWait()
    XCTAssertEqual(bridge.reportedActivityStartToken, "02")
    drainMainQueue()
    XCTAssertEqual(announced, 1)
  }

  func testAStreamTokenAfterTheSynchronousFallbackReplacesIt() {
    var nativeToken = Data([0x01])
    let bridge = makeBridge { nativeToken }
    bridge.finishActivityStartTokenWait()
    XCTAssertEqual(bridge.reportedActivityStartToken, "01")
    drainMainQueue()
    XCTAssertEqual(announced, 1)
    // The same value from the stream is not announced again.
    bridge.receiveActivityStartToken("01", sequence: 1)
    drainMainQueue()
    XCTAssertEqual(announced, 1)
    bridge.receiveActivityStartToken("02", sequence: 2)
    nativeToken = Data([0x03])
    XCTAssertEqual(bridge.reportedActivityStartToken, "02")
    drainMainQueue()
    XCTAssertEqual(announced, 2)
  }

  func testTheSynchronousValueCoversAStreamThatNeverDelivers() {
    let bridge = makeBridge { Data([0x01]) }
    XCTAssertNil(bridge.reportedActivityStartToken)
    XCTAssertTrue(bridge.activityStartTokenPending)
    bridge.finishActivityStartTokenWait()
    bridge.finishActivityStartTokenWait()
    XCTAssertEqual(bridge.reportedActivityStartToken, "01")
    XCTAssertFalse(bridge.activityStartTokenPending)
    drainMainQueue()
    XCTAssertEqual(announced, 1)
  }

  func testTheEndOfTheWaitIsAnnouncedWhenNoTokenCame() {
    let bridge = makeBridge { nil }
    XCTAssertTrue(bridge.activityStartTokenPending)
    bridge.finishActivityStartTokenWait()
    XCTAssertNil(bridge.reportedActivityStartToken)
    XCTAssertFalse(bridge.activityStartTokenPending)
    drainMainQueue()
    XCTAssertEqual(announced, 1)
    bridge.finishActivityStartTokenWait()
    drainMainQueue()
    XCTAssertEqual(announced, 1)
  }

  func testALateStreamEventDoesNotReplaceANewerOne() {
    let bridge = makeBridge { Data([0x01]) }
    bridge.receiveActivityStartToken("03", sequence: 2)
    bridge.receiveActivityStartToken("02", sequence: 1)
    XCTAssertEqual(bridge.reportedActivityStartToken, "03")
    drainMainQueue()
    XCTAssertEqual(announced, 1)
  }
}

@available(iOS 17.2, *)
final class ActivityTokenTests: XCTestCase {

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

  func testActivityDiagnosticsDistinguishUpdateFailureFromRemovalSuccess() async {
    let relay = FakeActivityRelay(replies: [403, 200])
    let observations = ActivityReportObservations()
    let reporter = ActivityReporter(
      credentials: { (URL(string: "https://relay.invalid")!, "fixture-registration", "fixture-key") },
      send: { await relay.send($0) },
      onDiagnostic: { removing, status, hasCredentials in
        await observations.record(removing, status, hasCredentials)
      })
    await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "01")
    await reporter.remove(device: "fixture-computer", activity: "fixture-activity")
    let updates = await observations.updates
    let removals = await observations.removals
    XCTAssertEqual(updates, [403])
    XCTAssertEqual(removals, [200])
  }

  func testActivityDiagnosticsReportMissingCredentialsWithoutSending() async {
    let relay = FakeActivityRelay(replies: [])
    let observations = ActivityReportObservations()
    let reporter = ActivityReporter(
      credentials: { nil },
      send: { await relay.send($0) },
      onDiagnostic: { removing, status, hasCredentials in
        await observations.record(removing, status, hasCredentials)
      })
    await reporter.report(device: "fixture-computer", activity: "fixture-activity", token: "01")
    let requestCount = await relay.requests.count
    let unavailable = await observations.unavailable
    XCTAssertEqual(requestCount, 0)
    XCTAssertEqual(unavailable, 1)
  }

  private func makeReporter(_ relay: FakeActivityRelay) -> ActivityReporter {
    ActivityReporter(
      credentials: { (URL(string: "https://relay.invalid")!, "fixture-registration", "fixture-key") },
      send: { await relay.send($0) })
  }
}

private actor ActivityReportObservations {
  private(set) var updates: [Int?] = []
  private(set) var removals: [Int?] = []
  private(set) var unavailable = 0

  func record(_ removing: Bool, _ status: Int?, _ hasCredentials: Bool) {
    if !hasCredentials { unavailable += 1 }
    else if removing { removals.append(status) }
    else { updates.append(status) }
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
