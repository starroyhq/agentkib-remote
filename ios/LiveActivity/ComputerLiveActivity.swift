import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

@main
struct AgentKibLiveActivities: WidgetBundle {
  var body: some Widget {
    activity
    AgentKibInboxWidget()
  }

  private var activity: some Widget {
    // Both definitions use the same attributes. Register exactly one on each OS.
    if #available(iOSApplicationExtension 18.0, *) {
      return WidgetBundleBuilder.buildOptional(
        WidgetBundleBuilder.buildLimitedAvailability(SmallFamilyComputerLiveActivity()))
    }
    return WidgetBundleBuilder.buildOptional(
      WidgetBundleBuilder.buildLimitedAvailability(ComputerLiveActivity()))
  }
}

@available(iOSApplicationExtension 18.0, *)
private struct SmallFamilyComputerLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ComputerLiveActivity().body.supplementalActivityFamilies([.small])
  }
}

struct ComputerLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: ComputerActivityAttributes.self) { context in
      let summary = ActivitySummary(context)
      if #available(iOSApplicationExtension 18.0, *) {
        FamilyActivityView(summary: summary).widgetURL(summary.inbox.url)
      } else {
        LockScreenActivity(summary: summary).widgetURL(summary.inbox.url)
      }
    } dynamicIsland: { context in
      let summary = ActivitySummary(context)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          ActivityHeader(summary: summary, island: true)
        }
        DynamicIslandExpandedRegion(.trailing) {
          ActivityClock(summary: summary, palette: .island)
            .frame(maxWidth: 112, alignment: .trailing)
        }
        // The camera occupies the center. Details start below it.
        DynamicIslandExpandedRegion(.center) { EmptyView() }
        DynamicIslandExpandedRegion(.bottom) {
          ActivityBody(summary: summary, island: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        ActivityBadge(summary: summary, minimal: false)
      } compactTrailing: {
        if summary.kind == .waiting {
          ActivityNumber(summary.state.waiting, tint: summary.kind.islandTint)
        } else {
          ActivityClock(summary: summary, palette: .island, compact: true)
            .frame(maxWidth: 48)
        }
      } minimal: {
        ActivityBadge(summary: summary, minimal: true)
      }
      .widgetURL(summary.inbox.url)
      .keylineTint(summary.kind.islandTint)
    }
  }
}

private enum ActivityKind {
  case running, waiting, done, stale, idle

  var symbol: String {
    switch self {
    case .running: return "arrow.clockwise"
    case .waiting: return "exclamationmark.circle.fill"
    case .done: return "checkmark.circle.fill"
    case .stale: return "clock.arrow.circlepath"
    case .idle: return "terminal"
    }
  }

  var label: String {
    switch self {
    case .running: return text("ACTIVITY_RUNNING")
    case .waiting: return text("ACTIVITY_NEEDS_YOU")
    case .done: return text("ACTIVITY_DONE")
    case .stale: return text("ACTIVITY_STALE")
    case .idle: return text("ACTIVITY_IDLE")
    }
  }

  var islandTint: Color { ActivityPalette.island.tint(self) }
}

private struct ActivitySummary {
  typealias State = ComputerActivityAttributes.ContentState
  typealias Item = ActivityEnvelopePayload.Item

  let state: State
  let device: String
  let kind: ActivityKind
  let details: ActivityEnvelopePayload?
  private let multipleComputers: Bool

  init(_ context: ActivityViewContext<ComputerActivityAttributes>) {
    self.init(state: context.state, device: context.attributes.deviceId, stale: context.isStale)
  }

  init(state: State, device: String, stale: Bool) {
    self.state = state
    self.device = device
    if state.endedAt != nil {
      kind = .done
    } else if stale {
      kind = .stale
    } else if state.waiting > 0 {
      kind = .waiting
    } else {
      kind = state.running > 0 ? .running : .idle
    }
    if let envelope = state.activityEnvelope, let key = PushKeychain.sharedAgreementKey() {
      details = try? PushEnvelope.openActivity(envelope, with: key, deviceId: device)
    } else {
      details = nil
    }
    multipleComputers = details?.c != nil && LiveActivityShared.multipleComputers
  }

  var computer: String? {
    guard multipleComputers, hasDetails || kind == .done else { return nil }
    return activityLine(details?.c)
  }

  var inbox: LiveActivityLink { .init(device: device) }
  var staleInbox: LiveActivityLink { .init(device: device, refresh: true) }
  var priority: Item? {
    guard let need = state.need, let item = details?.p, item.k == need.rawValue,
      activityLine(item.t) != nil
    else { return nil }
    return item
  }

  var rows: [Item] { details?.r?.filter { activityLine($0.t) != nil } ?? [] }

  var runningMore: Int {
    let undisplayed = (details?.r?.count ?? 0) - rows.count
    let remaining = max(0, max(0, state.running) - rows.count)
    let hidden = min(remaining, undisplayed)
    return hidden + min(remaining - hidden, max(0, details?.rm ?? 0))
  }

  var hasDetails: Bool {
    if state.waiting > 0 { return priority != nil }
    return state.running > 0 && !rows.isEmpty
  }

  var height: CGFloat {
    if kind == .done { return 96 }
    if !hasDetails { return 104 }
    return kind == .running && rows.count == 3 && runningMore > 0 ? 152 : 144
  }

  var waitingCategory: String? {
    guard state.waiting > 0 else { return nil }
    switch state.need {
    case .approval: return text("ACTIVITY_NEED_APPROVAL")
    case .question: return text("ACTIVITY_NEED_QUESTION")
    case .verify: return text("ACTIVITY_NEED_VERIFY")
    case .delegation: return text("ACTIVITY_NEED_DELEGATION")
    case nil: return nil
    }
  }

  var initials: String? {
    guard let computer else { return nil }
    if let first = computer.first, first.unicodeScalars.first?.properties.isIdeographic == true {
      return String(first)
    }
    let parts = computer.split { $0 == "-" || $0.isWhitespace }
    let letters =
      parts.count >= 2
      ? parts.prefix(2).compactMap(\.first).map(String.init).joined()
      : String(computer.prefix(2))
    return String(letters.uppercased().prefix(2))
  }

  func link(for item: Item, focus: Bool = false) -> LiveActivityLink {
    let link = LiveActivityLink(device: device, sessionId: item.id, focus: focus)
    return link.url.flatMap(LiveActivityLink.parse) == nil ? inbox : link
  }
}

private func activityLine(_ value: String?) -> String? {
  let line = value?.split(whereSeparator: \.isNewline).first?
    .trimmingCharacters(in: .whitespacesAndNewlines)
  return line?.isEmpty == false ? line : nil
}

private struct ActivityPalette {
  let dark: Bool
  var reduced = false
  static let island = Self(dark: true)

  var primary: Color { hex(dark || reduced ? 0xF5F5F7 : 0x0B0B0C) }
  var secondary: Color { hex(reduced ? 0xF5F5F7 : dark ? 0xC4C4CC : 0x4B4B53) }
  var waitingBackground: Color {
    dark ? hex(0xFBBF24).opacity(0.18) : hex(0xFEF3C7)
  }

  func tint(_ kind: ActivityKind) -> Color {
    if reduced { return primary }
    switch kind {
    case .waiting: return hex(dark ? 0xFBBF24 : 0x92400E)
    case .running: return hex(dark ? 0x60A5FA : 0x1D4ED8)
    case .done: return hex(dark ? 0x4ADE80 : 0x15803D)
    case .idle, .stale: return hex(dark ? 0x98989D : 0x57575F)
    }
  }

  private func hex(_ value: UInt32) -> Color {
    Color(
      red: Double((value >> 16) & 255) / 255,
      green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
  }
}

@available(iOSApplicationExtension 18.0, *)
private struct FamilyActivityView: View {
  let summary: ActivitySummary
  @Environment(\.activityFamily) private var family

  var body: some View {
    if family == .small {
      SmallActivity(summary: summary)
    } else {
      LockScreenActivity(summary: summary)
    }
  }
}

private struct LockScreenActivity: View {
  let summary: ActivitySummary
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isLuminanceReduced) private var reduced

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        ActivityHeader(summary: summary)
        Spacer(minLength: 4)
        ActivityClock(summary: summary, palette: .init(dark: scheme == .dark, reduced: reduced))
      }
      .frame(height: 18)
      ActivityBody(summary: summary)
        .frame(maxHeight: .infinity, alignment: .center)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(height: summary.height)
    .background {
      if !reduced { RoundedRectangle(cornerRadius: 24).fill(.regularMaterial) }
    }
    .activityBackgroundTint(.clear)
  }
}

private struct ActivityHeader: View {
  let summary: ActivitySummary
  var island = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isLuminanceReduced) private var reduced

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "terminal")
        .renderingMode(.template)
        .accessibilityHidden(true)
      Text("AgentKib").fixedSize()
      if let computer = summary.computer {
        Text("·").accessibilityHidden(true)
        SensitiveActivityText(computer)
      }
    }
    .font(.system(size: island ? 12 : 13, weight: .semibold))
    .foregroundStyle(ActivityPalette(dark: island || scheme == .dark, reduced: reduced).primary)
    .lineLimit(1)
  }
}

private struct ActivityBody: View {
  let summary: ActivitySummary
  var island = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isLuminanceReduced) private var reduced
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var palette: ActivityPalette { .init(dark: island || scheme == .dark, reduced: reduced) }

  var body: some View {
    Group {
      switch summary.kind {
      case .done:
        Label {
          Text(summary.kind.label)
        } icon: {
          Image(systemName: summary.kind.symbol).foregroundStyle(palette.tint(.done))
        }
        .font(.system(size: 16, weight: .semibold))
      case .waiting: waiting
      case .running: running
      case .stale: stale
      case .idle: Text(summary.kind.label).font(.subheadline)
      }
    }
    .foregroundStyle(palette.primary)
    .contentTransition(reduceMotion ? .identity : .opacity)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: summary.kind)
  }

  private var waiting: some View {
    VStack(alignment: .leading, spacing: summary.hasDetails ? 8 : 4) {
      waitingPrimary()
      HStack(spacing: 4) {
        if summary.hasDetails && summary.state.waiting > 1 {
          CountLabel("ACTIVITY_OTHER_WAITING", value: summary.state.waiting - 1)
        }
        if summary.hasDetails && summary.state.waiting > 1 && summary.state.running > 0 {
          Text("·").accessibilityHidden(true)
        }
        if summary.state.running > 0 {
          CountLabel("ACTIVITY_RUNNING_COUNT", value: summary.state.running)
        }
        Spacer(minLength: 4)
        action(
          "ACTIVITY_OPEN_ACTION",
          link: summary.priority.map {
            summary.link(for: $0, focus: $0.k == "approval" || $0.k == "question")
          } ?? summary.inbox)
      }
      .frame(height: 28)
      .font(.system(size: 12))
      .foregroundStyle(palette.secondary)
    }
  }

  private func waitingPrimary(stale: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 5) {
        if let item = summary.priority, let title = activityLine(item.t) {
          ActivityAgentMark(agent: item.a)
          SensitiveActivityText(title)
            .font(.system(size: 14, weight: .semibold))
        } else {
          Image(systemName: ActivityKind.waiting.symbol)
            .renderingMode(.template)
            .foregroundStyle(palette.tint(stale ? .stale : .waiting))
            .accessibilityHidden(true)
          CountLabel("ACTIVITY_WAITING_COUNT", value: summary.state.waiting)
            .font(.system(size: 17, weight: .semibold))
        }
        Spacer(minLength: 2)
        if let category = summary.waitingCategory { badge(category, stale: stale) }
      }
      if let item = summary.priority, let message = activityLine(item.m),
        item.k == "approval" || item.k == "question"
      {
        SensitiveActivityText(message)
          .font(.system(size: 13, design: item.k == "approval" ? .monospaced : .default))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 9)
          .frame(height: 30)
          .background {
            if !reduced { RoundedRectangle(cornerRadius: 8).fill(palette.secondary.opacity(0.12)) }
          }
      }
    }
  }

  private var running: some View {
    VStack(alignment: .leading, spacing: 3) {
      if summary.rows.isEmpty {
        HStack(spacing: 5) {
          Image(systemName: ActivityKind.running.symbol)
            .renderingMode(.template)
            .foregroundStyle(palette.tint(.running))
            .accessibilityHidden(true)
          CountLabel("ACTIVITY_RUNNING_COUNT", value: summary.state.running)
            .font(.system(size: 18, weight: .semibold))
        }
      } else {
        ForEach(Array(summary.rows.enumerated()), id: \.offset) { _, item in
          if let url = summary.link(for: item).url {
            Link(destination: url) { runningRow(item) }
              .buttonStyle(.plain)
          } else {
            runningRow(item)
          }
        }
        if summary.runningMore > 0 {
          CountLabel("ACTIVITY_MORE_RUNNING", value: summary.runningMore)
            .font(.system(size: 12))
            .foregroundStyle(palette.secondary)
        }
      }
    }
  }

  private func runningRow(_ item: ActivitySummary.Item) -> some View {
    HStack(spacing: 6) {
      ActivityAgentMark(agent: item.a, workers: item.w ?? 0)
      SensitiveActivityText(activityLine(item.t) ?? "")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.primary)
      Spacer(minLength: 3)
      if let workers = item.w, workers > 0 {
        CountLabel("ACTIVITY_WORKERS_RUNNING", value: workers)
      }
      if let start = item.s, start > 0, start <= Date.now.timeIntervalSince1970 {
        Text(Date(timeIntervalSince1970: start), style: .timer)
          .multilineTextAlignment(.trailing)
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.75)
          .frame(width: 52, alignment: .trailing)
      }
    }
    .font(.system(size: 12))
    .foregroundStyle(palette.tint(.running))
    .frame(height: 21)
  }

  private var stale: some View {
    VStack(alignment: .leading, spacing: 6) {
      if summary.priority != nil {
        waitingPrimary(stale: true).opacity(0.72)
      } else if let item = summary.rows.first, let title = activityLine(item.t) {
        SensitiveActivityText(title)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(palette.secondary)
      }
      HStack(spacing: 4) {
        Text(text("ACTIVITY_STALE_PREFIX"))
        if summary.state.waiting > 0 {
          CountLabel("ACTIVITY_WAITING_COUNT", value: summary.state.waiting)
        }
        if summary.state.running > 0 {
          CountLabel("ACTIVITY_RUNNING_COUNT", value: summary.state.running)
        }
        Spacer(minLength: 4)
        action("ACTIVITY_OPEN_CHECK", link: summary.staleInbox, secondary: true)
      }
      .font(.system(size: 12))
      .foregroundStyle(palette.secondary)
      .frame(height: 28)
    }
  }

  private func badge(_ title: String, stale: Bool) -> some View {
    Text(title)
      .font(.system(size: 11, weight: .semibold))
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .padding(.horizontal, 7)
      .padding(.vertical, 4)
      .foregroundStyle(palette.tint(stale ? .stale : .waiting))
      .background {
        if !reduced {
          Capsule().fill(stale ? palette.secondary.opacity(0.12) : palette.waitingBackground)
        }
      }
  }

  @ViewBuilder private func action(
    _ key: String, link: LiveActivityLink, secondary: Bool = false
  ) -> some View {
    if let url = link.url {
      Link(destination: url) {
        Text(text(key))
          .font(.system(size: 12, weight: .semibold))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .padding(.horizontal, 10)
          .frame(height: 28)
          .foregroundStyle(secondary || reduced ? palette.primary : palette.dark ? .black : .white)
          .background {
            if reduced {
              Capsule().strokeBorder(palette.primary, lineWidth: 1)
            } else {
              Capsule().fill(secondary ? palette.secondary.opacity(0.17) : palette.primary)
            }
          }
      }
      .buttonStyle(.plain)
    }
  }
}

private struct SmallActivity: View {
  let summary: ActivitySummary
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let palette = ActivityPalette(dark: scheme == .dark)
    let item = summary.kind == .waiting ? summary.priority : summary.rows.first
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 5) {
        Image(systemName: summary.kind.symbol)
          .renderingMode(.template)
          .foregroundStyle(palette.tint(summary.kind))
          .accessibilityHidden(true)
        if summary.kind == .done || summary.kind == .stale {
          Text(summary.kind.label)
        } else if let title = activityLine(item?.t) {
          SensitiveActivityText(title)
        } else if summary.state.waiting > 0 {
          CountLabel("ACTIVITY_WAITING_COUNT", value: summary.state.waiting)
        } else if summary.state.running > 0 {
          CountLabel("ACTIVITY_RUNNING_COUNT", value: summary.state.running)
        } else {
          Text(summary.kind.label)
        }
      }
      .font(.system(size: 14, weight: .semibold))
      HStack(spacing: 4) {
        if let category = summary.waitingCategory, summary.kind == .waiting {
          Text(category)
        } else if let workers = item?.w, workers > 0, summary.kind == .running {
          CountLabel("ACTIVITY_WORKERS_RUNNING", value: workers)
        } else if let computer = summary.computer {
          SensitiveActivityText(computer)
        }
        Spacer(minLength: 2)
        ActivityClock(summary: summary, palette: palette, compact: true)
      }
      .font(.system(size: 12))
      .foregroundStyle(palette.secondary)
    }
    .lineLimit(1)
    .padding(8)
  }
}

private struct ActivityBadge: View {
  let summary: ActivitySummary
  let minimal: Bool
  @Environment(\.redactionReasons) private var redaction

  var body: some View {
    let tint = summary.kind.islandTint
    Group {
      if minimal, let initials = summary.initials, !redaction.contains(.privacy) {
        SensitiveActivityText(initials)
          .font(.system(size: 10, weight: .bold, design: .monospaced))
      } else if minimal && summary.kind == .waiting {
        ActivityNumber(summary.state.waiting, tint: tint)
      } else {
        let symbol =
          summary.kind == .running && summary.rows.contains { ($0.w ?? 0) > 0 }
          ? "point.3.connected.trianglepath.dotted" : summary.kind.symbol
        Image(systemName: symbol)
          .renderingMode(.template)
          .font(.system(size: 13, weight: .bold))
      }
    }
    .foregroundStyle(tint)
    .frame(width: 22, height: 22)
    .overlay { if minimal { Circle().strokeBorder(tint, lineWidth: 1.5) } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(
        summary.kind == .waiting
          ? count("ACTIVITY_WAITING_COUNT", summary.state.waiting) : summary.kind.label))
  }
}

private struct ActivityClock: View {
  let summary: ActivitySummary
  let palette: ActivityPalette
  var compact = false

  var body: some View {
    Group {
      if summary.kind == .stale {
        if compact {
          Text("—").accessibilityLabel(Text(summary.kind.label))
        } else {
          Label(summary.kind.label, systemImage: summary.kind.symbol)
        }
      } else if let end = summary.state.endedAt, summary.state.startedAt > 0,
        end >= summary.state.startedAt
      {
        Text(duration(end - summary.state.startedAt))
      } else if summary.kind != .done && summary.state.startedAt > 0,
        summary.state.startedAt <= Date.now.timeIntervalSince1970
      {
        Text(Date(timeIntervalSince1970: summary.state.startedAt), style: .timer)
          .multilineTextAlignment(.trailing)
      }
    }
    .font(.system(size: 12, weight: .semibold))
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.75)
    .foregroundStyle(palette.tint(summary.kind))
  }

  private func duration(_ seconds: TimeInterval) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = compact ? .positional : .abbreviated
    formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
    return formatter.string(from: seconds) ?? ""
  }
}

private struct ActivityNumber: View {
  init(_ value: Int, tint: Color) {
    self.value = value
    self.tint = tint
  }

  let value: Int
  let tint: Color
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Text(value, format: .number)
      .font(.system(size: 13, weight: .bold))
      .foregroundStyle(tint)
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      .contentTransition(reduceMotion ? .identity : .numericText())
      .accessibilityLabel(Text(count("ACTIVITY_WAITING_COUNT", value)))
  }
}

private struct CountLabel: View {
  init(_ key: String, value: Int) {
    self.key = key
    self.value = value
  }

  let key: String
  let value: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Text(count(key, value))
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .contentTransition(reduceMotion ? .identity : .numericText())
  }
}

private struct SensitiveActivityText: View {
  init(_ value: String) { self.value = value }

  let value: String
  @Environment(\.redactionReasons) private var redaction

  var body: some View {
    if redaction.contains(.privacy) {
      // The masked view never contains the source string, even in its accessibility tree.
      Text(verbatim: "••••••••••••")
        .lineLimit(1)
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    } else {
      Text(value).lineLimit(1).privacySensitive()
    }
  }
}

private struct ActivityAgentMark: View {
  let agent: String
  var workers = 0

  var body: some View {
    let known: Set<String> = [
      "antigravity", "claude-code", "codex", "cursor", "deepseek-harness", "devin",
      "grok-build", "hermes", "open-claw", "opencode",
    ]
    Group {
      if workers > 0 {
        Image(systemName: "point.3.connected.trianglepath.dotted")
          .resizable().scaledToFit()
      } else if known.contains(agent),
        let url = Bundle.main.url(forResource: agent, withExtension: "png"),
        let icon = UIImage(contentsOfFile: url.path)
      {
        Image(uiImage: icon)
          .renderingMode(.template).resizable().scaledToFit()
      } else {
        Image(systemName: "terminal")
          .renderingMode(.template).resizable().scaledToFit()
      }
    }
    .frame(width: 15, height: 15)
    .accessibilityHidden(true)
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
