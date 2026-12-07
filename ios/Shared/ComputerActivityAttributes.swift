import ActivityKit
import Foundation

enum AgentKibWidget {
  static let inboxKind = "AgentKibInbox"
}

/// A computer's Live Activity: what its sessions are doing. The computer starts and updates it
/// by push through the relay. The relay fills the attributes and names this type in
/// `attributes-type`; the computer sends `ContentState` as plain JSON, so the property names are
/// part of the protocol.
@available(iOS 16.1, *)
struct ComputerActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    enum Need: String, Codable {
      case approval, question, verify, delegation
    }

    /// Sessions with a turn running.
    let running: Int
    /// Sessions waiting for the person.
    let waiting: Int
    /// The highest-priority waiting category the host supplies, when present.
    let need: Need?
    /// UNIX seconds when the work began.
    let startedAt: Double
    /// UNIX seconds when the work ended, once it has.
    let endedAt: Double?
    /// Optional encrypted details, available only to the phone that subscribed.
    let activityEnvelope: String?

    init(
      running: Int, waiting: Int, need: Need?, startedAt: Double, endedAt: Double? = nil,
      activityEnvelope: String? = nil
    ) {
      self.running = running
      self.waiting = waiting
      self.need = need
      self.startedAt = startedAt
      self.endedAt = endedAt
      self.activityEnvelope = activityEnvelope
    }

    private enum CodingKeys: String, CodingKey {
      case running, waiting, need, startedAt, endedAt, activityEnvelope
    }

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      running = try values.decode(Int.self, forKey: .running)
      waiting = try values.decode(Int.self, forKey: .waiting)
      // A future category still leaves usable counts and time on an older phone.
      need = try? values.decode(Need.self, forKey: .need)
      startedAt = try values.decode(Double.self, forKey: .startedAt)
      endedAt = try values.decodeIfPresent(Double.self, forKey: .endedAt)
      // Only a supplied category that we cannot decode invalidates the details.
      if need == nil, values.contains(.need), try values.decodeNil(forKey: .need) == false {
        activityEnvelope = nil
      } else {
        activityEnvelope = try? values.decode(String.self, forKey: .activityEnvelope)
      }
    }
  }

  /// Token registration still needs the relay device ID. It is never rendered.
  let deviceId: String
}
