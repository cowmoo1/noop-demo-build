import WidgetKit
import SwiftUI
import StrandDesign

/// K10: A Lock Screen / Home Screen widget showing the stored Coach morning brief.
///
/// Design contract (see PRD-K10 + D8):
/// - The widget reads **stored** brief text from the App Group — it NEVER calls the network.
///   The brief is generated on a schedule by `CoachBriefScheduler` (K5) and mirrored into the
///   App Group via `publishToWidget`. The widget just displays whatever text is there.
/// - Tap → opens the Coach tab (via the app's URL scheme / deeplink).
/// - Supported families: `accessoryRectangular` (Lock Screen), `systemSmall` (Home Screen).
///   The Lock Screen accessory shows the first line; the Home Screen widget shows more.
struct CoachBriefEntry: TimelineEntry {
    let date: Date
    let briefText: String?
    let briefDate: Date?
    /// 12.2.4: the newest Coach exchange, for the large widget's chat preview.
    var lastQuestion: String? = nil
    var lastReply: String? = nil
    var lastReplyDate: Date? = nil
    /// 12.2.7: recent chat log, oldest first, and how many pages back the widget is scrolled.
    var chatLog: [CoachChatLine] = []
    var pageOffset: Int = 0
}

/// One chat message mirrored from the app (`r` = "u" for you, "a" for Coach).
struct CoachChatLine: Hashable {
    let fromUser: Bool
    let text: String
}

#if canImport(AppIntents)
import AppIntents

/// 12.2.7: widgets cannot scroll, so these buttons page through the chat log instead.
@available(iOS 17.0, *)
struct CoachChatPageIntent: AppIntent {
    static var title: LocalizedStringResource = "Scroll Coach chat"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Older") var older: Bool

    init() {}
    init(older: Bool) { self.older = older }

    func perform() async throws -> some IntentResult {
        let defaults = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        let current = defaults?.integer(forKey: "coachBrief.pageOffset") ?? 0
        defaults?.set(max(0, current + (older ? 1 : -1)), forKey: "coachBrief.pageOffset")
        return .result()
    }
}
#endif

struct CoachBriefProvider: TimelineProvider {
    /// App Group keys — must match `CoachBriefScheduler.K.widgetBriefKey` / `.widgetBriefDateKey`.
    private static let briefKey = "coachBrief.widgetText"
    private static let briefDateKey = "coachBrief.widgetDate"

    func placeholder(in context: Context) -> CoachBriefEntry {
        CoachBriefEntry(
            date: Date(),
            briefText: "Recovery is strong today — consider a higher-intensity session this afternoon.",
            briefDate: Date()
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (CoachBriefEntry) -> Void) {
        let entry = loadEntry()
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CoachBriefEntry>) -> Void) {
        let entry = loadEntry()
        // Refresh every 30 minutes — the app pushes a reload via WidgetCenter when a new brief is
        // published, so this is just a safety net for when the app isn't running.
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date())
            ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func loadEntry() -> CoachBriefEntry {
        let defaults = UserDefaults(suiteName: WidgetSnapshot.suiteName)
        let text = defaults?.string(forKey: CoachBriefProvider.briefKey)
        let date = defaults?.object(forKey: CoachBriefProvider.briefDateKey) as? Date
        var log: [CoachChatLine] = []
        if let data = defaults?.data(forKey: "coachBrief.chatLog"),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] {
            log = raw.compactMap { d in
                guard let t = d["t"], !t.isEmpty else { return nil }
                return CoachChatLine(fromUser: d["r"] == "u", text: t)
            }
        }
        // 12.2.8: a fresh install has no chat log yet. Build one from the newest exchange, or a hint, so the
        // new bubble layout always shows instead of silently falling back to the old preview.
        if log.isEmpty {
            if let q = defaults?.string(forKey: "coachBrief.lastQuestion"), !q.isEmpty {
                log.append(CoachChatLine(fromUser: true, text: q))
            }
            if let r = defaults?.string(forKey: "coachBrief.lastReply"), !r.isEmpty {
                log.append(CoachChatLine(fromUser: false, text: r))
            }
        }
        if log.isEmpty {
            log = [CoachChatLine(fromUser: false, text: "Ask Coach anything. Your chat shows here.")]
        }
        return CoachBriefEntry(
            date: Date(), briefText: text, briefDate: date,
            lastQuestion: defaults?.string(forKey: "coachBrief.lastQuestion"),
            lastReply: defaults?.string(forKey: "coachBrief.lastReply"),
            lastReplyDate: defaults?.object(forKey: "coachBrief.lastReplyDate") as? Date,
            chatLog: log, pageOffset: defaults?.integer(forKey: "coachBrief.pageOffset") ?? 0
        )
    }
}

struct CoachBriefWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CoachBriefEntry

    var body: some View {
        switch family {
        case .accessoryRectangular:
            rectangular
        case .accessoryInline:
            inline
        case .systemLarge:
            large
        default:
            small
        }
    }

    // MARK: - Lock Screen: accessoryRectangular

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(StrandPalette.accent)
                Text("Coach")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(StrandPalette.textSecondary)
                Spacer(minLength: 0)
                if let date = entry.briefDate {
                    Text(date, style: .time)
                        .font(.caption2)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
            }
            Text(briefDisplay)
                .font(.system(size: 11))
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(3)
                .minimumScaleFactor(0.8)
        }
    }

    // MARK: - Lock Screen: accessoryInline

    private var inline: some View {
        Text(briefOneLine)
    }

    // MARK: - Home Screen: systemSmall

    private var small: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(StrandPalette.accent)
                Text("Coach Brief")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(StrandPalette.textSecondary)
                Spacer()
            }
            if entry.briefText == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No brief yet")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(StrandPalette.textTertiary)
                    Text("Enable Morning Brief in Coach settings to see today's readiness here.")
                        .font(.system(size: 11))
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(briefDisplay)
                    .font(.system(size: 12))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(5)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            if let date = entry.briefDate {
                Text(date, format: .dateTime.hour().minute())
                    .font(.caption2)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .padding(12)
    }

    // MARK: - Home Screen: systemLarge (12.2.4)

    /// The full-square Coach: the latest reply (or today's brief), then the same chat box and buttons as
    /// the Coach composer. Widgets cannot take typing, so each control opens Coach and does that thing:
    /// the chat box raises the keyboard, the buttons open food, supplements, voice or the calendar.
    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(StrandPalette.accent)
                Text("Coach")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(StrandPalette.textSecondary)
                Spacer()
                if let date = entry.lastReplyDate ?? entry.briefDate {
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
            }

            if true {
                chatPager
            } else {
            Link(destination: Self.coachURL("chat")) {
                VStack(alignment: .leading, spacing: 6) {
                    if let reply = entry.lastReply {
                        if let q = entry.lastQuestion, !q.isEmpty {
                            Text(q)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(StrandPalette.textSecondary)
                                .lineLimit(1)
                        }
                        Text(Self.cleanReply(reply))
                            .font(.system(size: 13))
                            .foregroundStyle(StrandPalette.textPrimary)
                            .lineLimit(9)
                            .minimumScaleFactor(0.85)
                    } else if let brief = entry.briefText {
                        Text(brief)
                            .font(.system(size: 13))
                            .foregroundStyle(StrandPalette.textPrimary)
                            .lineLimit(9)
                            .minimumScaleFactor(0.85)
                    } else {
                        Text("Ask Coach anything about your charge, effort, rest and workouts.")
                            .font(.system(size: 13))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            }

            // Chat box + send, styled like the in-app composer.
            Link(destination: Self.coachURL("chat")) {
                HStack(spacing: 8) {
                    Text("Ask Coach about your data…")
                        .font(.system(size: 13))
                        .foregroundStyle(StrandPalette.textTertiary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(StrandPalette.surfaceInset,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(StrandPalette.hairline, lineWidth: 1))
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(StrandPalette.goldDeepText)
                        .frame(width: 44, height: 36)
                        .background(StrandPalette.accent,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .accessibilityLabel("Ask Coach")

            HStack(spacing: 8) {
                widgetButton("fork.knife", action: "food", label: "Log food")
                widgetButton("pills", action: "supplements", label: "Supplements")
                widgetButton("mic", action: "voice", label: "Speak to Coach")
                widgetButton("calendar", action: "schedule", label: "Schedule")
            }
        }
        .padding(8)
    }

    // MARK: - Chat log pager (12.2.7)

    /// Messages shown per page. Widgets cannot scroll, so the arrows move this window through the log.
    private static let pageSize = 3

    private var pageCount: Int { max(1, (entry.chatLog.count + Self.pageSize - 1) / Self.pageSize) }
    private var page: Int { min(max(0, entry.pageOffset), pageCount - 1) }

    /// The messages on the current page, oldest first. Page 0 is the newest.
    private var pageMessages: [CoachChatLine] {
        let end = entry.chatLog.count - page * Self.pageSize
        let start = max(0, end - Self.pageSize)
        guard start < end else { return [] }
        return Array(entry.chatLog[start..<end])
    }

    private var chatPager: some View {
        HStack(alignment: .top, spacing: 6) {
            Link(destination: Self.coachURL("chat")) {
                VStack(spacing: 5) {
                    ForEach(Array(pageMessages.enumerated()), id: \.offset) { _, msg in
                        bubble(msg)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if #available(iOS 17.0, *) {
                VStack(spacing: 6) {
                    pageButton("chevron.up", older: true, enabled: page < pageCount - 1)
                    Spacer(minLength: 0)
                    pageButton("chevron.down", older: false, enabled: page > 0)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func bubble(_ msg: CoachChatLine) -> some View {
        HStack(spacing: 0) {
            if msg.fromUser { Spacer(minLength: 24) }
            Text(Self.cleanReply(msg.text))
                .font(.system(size: 12))
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(msg.fromUser ? 2 : 5)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(msg.fromUser ? StrandPalette.accent.opacity(0.22) : StrandPalette.surfaceInset,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(StrandPalette.hairline, lineWidth: 1))
            if !msg.fromUser { Spacer(minLength: 24) }
        }
    }

    @available(iOS 17.0, *)
    private func pageButton(_ symbol: String, older: Bool, enabled: Bool) -> some View {
        Button(intent: CoachChatPageIntent(older: older)) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? StrandPalette.textPrimary : StrandPalette.textTertiary)
                .frame(width: 28, height: 34)
                .background(StrandPalette.surfaceInset,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(older ? "Older messages" : "Newer messages")
    }

    private func widgetButton(_ symbol: String, action: String, label: String) -> some View {
        Link(destination: Self.coachURL(action)) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(StrandPalette.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(StrandPalette.surfaceInset,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityLabel(label)
    }

    static func coachURL(_ action: String) -> URL {
        URL(string: "noop://coach?action=\(action)")!
    }

    /// Drops the app-only `PLAN:` lines (read back into the calendar) and markdown markers from a reply.
    static func cleanReply(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("PLAN:") }
            .map { $0.replacingOccurrences(of: "**", with: "") }
            .map { line in
                // 12.2.5: drop only a leading heading marker ("## Title"), never a "#" inside the text ("#1", "C#").
                var t = Substring(line)
                while t.hasPrefix("#") { t = t.dropFirst() }
                return t.count == line.count ? line : t.trimmingCharacters(in: .whitespaces)
            }
            .joined(separator: "\n")
    }

    // MARK: - Text helpers

    /// The full brief text for the widget body, or a placeholder when there's no brief.
    private var briefDisplay: String {
        entry.briefText ?? "No brief available."
    }

    /// One-line summary for the inline accessory (capped at ~100 chars).
    private var briefOneLine: String {
        guard let text = entry.briefText else { return "Coach: no brief yet" }
        let firstLine = text.split(separator: "\n", omittingEmptySubsequences: true)
            .first.map(String.init) ?? text
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 100 else { return "Coach: \(trimmed)" }
        let cut = trimmed.index(trimmed.startIndex, offsetBy: 100)
        return "Coach: \(trimmed[..<cut].trimmingCharacters(in: .whitespaces))…"
    }
}

struct CoachBriefWidget: Widget {
    static let kind = "CoachBriefWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: CoachBriefProvider()) { entry in
            if #available(iOS 17.0, *) {
                CoachBriefWidgetView(entry: entry)
                    .containerBackground(StrandPalette.surfaceBase, for: .widget)
            } else {
                CoachBriefWidgetView(entry: entry)
                    .padding()
                    .background(StrandPalette.surfaceBase)
            }
        }
        .configurationDisplayName("Coach Brief")
        .description("Today's brief and your latest Coach reply, with the chat box and buttons. Tap to open Coach.")
        .supportedFamilies([
            .systemSmall,
            .systemLarge,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}
