import ActivityKit
import Foundation

/// A computer's Live Activity: what its sessions are doing. The computer starts and updates it
/// by push through the relay. The relay fills the attributes and names this type in
/// `attributes-type`; the computer sends `ContentState` as plain JSON, so the property names are
/// part of the protocol.
@available(iOS 16.1, *)
struct ComputerActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    /// Sessions with a turn running.
    var running: Int
    /// Sessions waiting for the person.
    var waiting: Int
    /// What the only waiting session waits for: `approval`, `question` or `verify`.
    var need: String?
    /// The session's title, sent only while exactly one session works.
    var title: String?
    /// UNIX seconds when the work began.
    var startedAt: Double
    /// UNIX seconds when the work ended, once it has.
    var endedAt: Double?
  }

  /// The computer's relay device ID.
  var deviceId: String
  var computerName: String
}
