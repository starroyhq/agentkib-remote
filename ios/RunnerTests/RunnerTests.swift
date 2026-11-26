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
