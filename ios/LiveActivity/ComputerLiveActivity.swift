import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AgentKibLiveActivities: WidgetBundle {
  var body: some Widget { ComputerLiveActivity() }
}

/// What a computer's sessions are doing, on the Lock Screen and in the Dynamic Island. With one
/// session working it shows the session's title; with more, only how many run and wait.
struct ComputerLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: ComputerActivityAttributes.self) { context in
      LockScreenView(
        computer: context.attributes.computerName, state: context.state, stale: context.isStale)
    } dynamicIsland: { context in
      let state = context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label {
            Text(computerName(context.attributes.computerName)).lineLimit(1)
          } icon: {
            StatusSymbol(state: state)
          }
          .font(.subheadline.weight(.semibold))
        }
        DynamicIslandExpandedRegion(.trailing) {
          Elapsed(state: state).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
        DynamicIslandExpandedRegion(.bottom) {
          Summary(state: state, stale: context.isStale)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        StatusSymbol(state: state)
      } compactTrailing: {
        CompactValue(state: state)
      } minimal: {
        StatusSymbol(state: state)
      }
      .keylineTint(state.waiting > 0 ? Color.orange : nil)
    }
  }
}

private struct LockScreenView: View {
  let computer: String
  let state: ComputerActivityAttributes.ContentState
  let stale: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(computerName(computer), systemImage: "desktopcomputer")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer()
        Elapsed(state: state).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      HStack(alignment: .center, spacing: 12) {
        StatusSymbol(state: state).font(.title2)
        Summary(state: state, stale: stale)
        Spacer(minLength: 0)
      }
    }
    .padding(16)
  }
}

/// The headline (the session's title, or the counts) and what it waits for.
private struct Summary: View {
  let state: ComputerActivityAttributes.ContentState
  let stale: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(headline).font(.headline).lineLimit(2)
      if let detail {
        Text(detail).font(.subheadline).foregroundStyle(
          state.waiting > 0 && state.endedAt == nil ? .orange : .secondary
        )
        .lineLimit(1)
      }
      if stale && state.endedAt == nil {
        Text(text("ACTIVITY_STALE")).font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var headline: String {
    if state.endedAt != nil { return text("ACTIVITY_DONE") }
    if let title = state.title, !title.isEmpty { return title }
    return counts ?? text("ACTIVITY_RUNNING")
  }

  private var detail: String? {
    if state.endedAt != nil { return nil }
    // One session: its title is the headline, so say what it waits for or that it runs.
    if let title = state.title, !title.isEmpty {
      return state.waiting > 0 ? need : text("ACTIVITY_RUNNING")
    }
    return state.waiting == 1 && state.running == 0 ? need : nil
  }

  private var counts: String? {
    let parts = [
      state.running > 0 ? String(format: text("ACTIVITY_RUNNING_COUNT"), state.running) : nil,
      state.waiting > 0 ? String(format: text("ACTIVITY_WAITING_COUNT"), state.waiting) : nil,
    ].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var need: String {
    switch state.need {
    case "approval": return text("ACTIVITY_NEED_APPROVAL")
    case "question": return text("ACTIVITY_NEED_QUESTION")
    case "verify": return text("ACTIVITY_NEED_VERIFY")
    default: return text("ACTIVITY_NEEDS_YOU")
    }
  }
}

private struct StatusSymbol: View {
  let state: ComputerActivityAttributes.ContentState

  var body: some View {
    if state.endedAt != nil {
      Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
    } else if state.waiting > 0 {
      Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
    } else {
      Image(systemName: "desktopcomputer")
    }
  }
}

/// How many wait for the person, or how long the work has run.
private struct CompactValue: View {
  let state: ComputerActivityAttributes.ContentState

  var body: some View {
    if state.endedAt == nil && state.waiting > 0 {
      Text("\(state.waiting)").foregroundStyle(.orange).monospacedDigit()
    } else {
      Elapsed(state: state).monospacedDigit().frame(maxWidth: 52)
    }
  }
}

/// A running clock while the work goes on; its total once it ended.
private struct Elapsed: View {
  let state: ComputerActivityAttributes.ContentState

  var body: some View {
    let start = Date(timeIntervalSince1970: state.startedAt)
    if let endedAt = state.endedAt {
      Text(duration(from: start, to: Date(timeIntervalSince1970: endedAt)))
    } else {
      Text(start, style: .timer).multilineTextAlignment(.trailing)
    }
  }

  private func duration(from start: Date, to end: Date) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.allowedUnits = end.timeIntervalSince(start) >= 3600 ? [.hour, .minute] : [.minute, .second]
    return formatter.string(from: max(0, end.timeIntervalSince(start))) ?? ""
  }
}

private func computerName(_ name: String) -> String {
  name.isEmpty ? text("ACTIVITY_COMPUTER") : name
}

private func text(_ key: String) -> String {
  NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
}
