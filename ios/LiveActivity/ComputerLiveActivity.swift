import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AgentKibLiveActivities: WidgetBundle {
  var body: some Widget {
    ComputerLiveActivity()
    AgentKibInboxWidget()
  }
}

struct ComputerLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: ComputerActivityAttributes.self) { context in
      let activity = ActivitySummary(state: context.state, stale: context.isStale)
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Label("AgentKib", systemImage: "terminal")
            .font(.subheadline.weight(.semibold))
          Spacer(minLength: 8)
          Elapsed(activity: activity)
            .font(.subheadline.weight(.semibold))
        }
        SessionActivityRows(activity: activity)
      }
      .padding(16)
    } dynamicIsland: { context in
      let activity = ActivitySummary(state: context.state, stale: context.isStale)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label("AgentKib", systemImage: "terminal")
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Elapsed(activity: activity)
            .font(.subheadline.weight(.semibold))
        }
        DynamicIslandExpandedRegion(.bottom) {
          SessionActivityRows(activity: activity)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        ActivityMark(activity: activity, ring: false)
      } compactTrailing: {
        CompactValue(activity: activity)
      } minimal: {
        ActivityMark(activity: activity, ring: true)
      }
      .keylineTint(activity.tint)
    }
  }
}

/// Only the public part of the push is used by the Lock Screen and the Dynamic Island.
private struct ActivitySummary {
  typealias State = ComputerActivityAttributes.ContentState

  let state: State
  let stale: Bool

  var isEnded: Bool { state.endedAt != nil }
  var isStale: Bool { stale && !isEnded }
  var isWaiting: Bool { state.waiting > 0 && !isEnded && !isStale }

  var tint: Color {
    if isEnded { return .green }
    if isStale { return .secondary }
    if isWaiting { return .orange }
    return state.running > 0 ? .blue : .secondary
  }

  var symbol: String {
    if isEnded { return "checkmark" }
    if isStale { return "clock.arrow.circlepath" }
    if isWaiting { return "exclamationmark" }
    return state.running > 0 ? "arrow.clockwise" : "terminal"
  }

  var waitingCategory: String? {
    guard state.waiting == 1 else { return nil }
    switch state.need {
    case .approval: return text("ACTIVITY_NEED_APPROVAL")
    case .question: return text("ACTIVITY_NEED_QUESTION")
    case .verify: return text("ACTIVITY_NEED_VERIFY")
    case .delegation: return text("ACTIVITY_NEED_DELEGATION")
    case nil: return nil
    }
  }
}

private struct SessionActivityRows: View {
  let activity: ActivitySummary

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if activity.isEnded {
        row(text("ACTIVITY_DONE"), image: "checkmark.circle.fill", tint: .green)
      } else {
        if activity.state.running > 0 {
          row(
            count("ACTIVITY_RUNNING_COUNT", activity.state.running),
            image: "arrow.clockwise.circle.fill",
            tint: activity.isStale ? .secondary : .blue)
        }
        if activity.state.waiting > 0 {
          row(
            count("ACTIVITY_WAITING_COUNT", activity.state.waiting),
            image: "exclamationmark.circle.fill",
            tint: activity.isStale ? .secondary : .orange,
            detail: activity.waitingCategory)
        }
        if activity.isStale {
          Label(text("ACTIVITY_STALE"), systemImage: "clock.arrow.circlepath")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if activity.state.running == 0 && activity.state.waiting == 0 {
          row(text("ACTIVITY_IDLE"), image: "terminal", tint: .secondary)
        }
      }
    }
  }

  private func row(_ title: String, image: String, tint: Color, detail: String? = nil) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: image)
        .foregroundStyle(tint)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.subheadline.weight(.semibold))
          .monospacedDigit()
        if let detail {
          Text(detail)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

private struct ActivityMark: View {
  let activity: ActivitySummary
  let ring: Bool

  var body: some View {
    Image(systemName: activity.symbol)
      .font(.system(size: 13, weight: .bold))
      .foregroundStyle(activity.tint)
      .frame(width: 22, height: 22)
      .overlay {
        if ring { Circle().strokeBorder(activity.tint, lineWidth: 1.5) }
      }
      .accessibilityLabel(Text(markLabel))
  }

  private var markLabel: String {
    if activity.isEnded { return text("ACTIVITY_DONE") }
    if activity.isStale { return text("ACTIVITY_STALE") }
    if activity.isWaiting { return activity.waitingCategory ?? text("ACTIVITY_NEEDS_YOU") }
    return text(activity.state.running > 0 ? "ACTIVITY_RUNNING" : "ACTIVITY_IDLE")
  }
}

private struct CompactValue: View {
  let activity: ActivitySummary

  var body: some View {
    if activity.isWaiting {
      Text(activity.state.waiting, format: .number)
        .monospacedDigit()
        .foregroundStyle(activity.tint)
        .accessibilityLabel(Text(count("ACTIVITY_WAITING_COUNT", activity.state.waiting)))
    } else {
      Elapsed(activity: activity)
        .frame(maxWidth: 56)
    }
  }
}

private struct Elapsed: View {
  let activity: ActivitySummary

  var body: some View {
    if !activity.isStale, activity.state.startedAt > 0 {
      let start = Date(timeIntervalSince1970: activity.state.startedAt)
      if let endedAt = activity.state.endedAt, endedAt >= activity.state.startedAt {
        Text(duration(endedAt - activity.state.startedAt))
          .monospacedDigit()
          .foregroundStyle(activity.tint)
      } else if !activity.isEnded, start <= Date.now {
        Text(start, style: .timer)
          .monospacedDigit()
          .foregroundStyle(activity.tint)
          .multilineTextAlignment(.trailing)
      }
    }
  }

  private func duration(_ seconds: TimeInterval) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
    return formatter.string(from: seconds) ?? ""
  }
}

/// The extension has no shared snapshot. Tapping this entry opens AgentKib via WidgetKit.
struct AgentKibInboxWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: AgentKibWidget.inboxKind, provider: InboxTimeline()) { _ in
      InboxWidgetView()
    }
    .configurationDisplayName(text("WIDGET_INBOX_TITLE"))
    .description(text("WIDGET_INBOX_DESCRIPTION"))
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular])
  }
}

private struct InboxTimeline: TimelineProvider {
  struct Entry: TimelineEntry { let date: Date }

  func placeholder(in context: Context) -> Entry { Entry(date: .now) }

  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(placeholder(in: context))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [placeholder(in: context)], policy: .never))
  }
}

private struct InboxWidgetView: View {
  @Environment(\.widgetFamily) private var family

  var body: some View {
    if family == .accessoryCircular {
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: "tray.fill")
          .font(.title3.weight(.semibold))
          .widgetAccentable()
      }
      .accessibilityLabel(Text(text("WIDGET_INBOX_TITLE")))
      .widgetBackground(.clear)
    } else {
      homeContent
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetBackground(Color(uiColor: .secondarySystemBackground))
    }
  }

  @ViewBuilder private var homeContent: some View {
    if family == .systemMedium {
      HStack(spacing: 12) {
        icon
        title
        Spacer(minLength: 0)
        arrow
      }
    } else {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          icon
          Spacer(minLength: 0)
          arrow
        }
        Spacer(minLength: 0)
        title
      }
    }
  }

  private var icon: some View {
    Image(systemName: "tray.fill")
      .font(.title2.weight(.semibold))
      .foregroundStyle(.blue)
      .widgetAccentable()
      .accessibilityHidden(true)
  }

  private var title: some View {
    Text(text("WIDGET_INBOX_TITLE"))
      .font(.headline)
      .lineLimit(2)
  }

  private var arrow: some View {
    Image(systemName: "arrow.up.right")
      .font(.caption.weight(.semibold))
      .foregroundStyle(.secondary)
      .accessibilityHidden(true)
  }
}

private extension View {
  @ViewBuilder func widgetBackground(_ color: Color) -> some View {
    if #available(iOSApplicationExtension 17.0, *) {
      self.containerBackground(color, for: .widget)
    } else {
      self.background(color)
    }
  }
}

private func count(_ key: String, _ value: Int) -> String {
  String.localizedStringWithFormat(text(key), value)
}

private func text(_ key: String) -> String {
  NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
}
