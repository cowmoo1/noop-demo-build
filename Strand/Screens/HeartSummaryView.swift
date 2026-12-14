import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import Foundation

// MARK: - Heart summary for a clinician (12.2.2)
//
// The printable page and the in-app sheet for `HeartSummaryEngine`. Unlike the dark trends report,
// this page is black on white with plain system type, because it is meant to be printed or opened
// on a clinic computer and read in a few seconds. Rendered by the shared `TrendsReportRenderer`
// with a white page fill; nothing leaves the device unless the wearer shares it.

// MARK: - The rendered page

struct HeartSummaryPage: View {
    let summary: HeartSummary
    let generatedOn: String
    /// Age in years, shown in the header when the profile has a birth date.
    let age: Int?

    static let pageWidth: CGFloat = 612

    private let ink = Color.black
    private let muted = Color(white: 0.35)
    private let rule = Color(white: 0.8)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if summary.isEmpty {
                Text("Not enough heart data in this range yet. Wear the strap overnight for a few more nights, then export again.")
                    .font(.system(size: 11))
                    .foregroundStyle(ink)
            } else {
                vitalsSection
                exerciseSection
                questionsSection
            }
            footer
        }
        .padding(36)
        .frame(width: Self.pageWidth, alignment: .leading)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("Heart and exercise summary")
                    .font(.system(size: 18, weight: .bold))
                Spacer()
                Text("NOOP").font(.system(size: 10, weight: .semibold)).foregroundStyle(muted)
            }
            Text("\(pretty(summary.start)) to \(pretty(summary.end))  ·  \(summary.totalDays) days  ·  generated \(generatedOn)")
                .font(.system(size: 10))
                .foregroundStyle(muted)
            Text(profileLine)
                .font(.system(size: 10))
                .foregroundStyle(muted)
            Rectangle().fill(ink).frame(height: 1).padding(.top, 4)
        }
        .foregroundStyle(ink)
    }

    private var profileLine: String {
        var parts: [String] = []
        if let age, age > 0 { parts.append(String(localized: "Age \(age)")) }
        if let m = summary.hrMax, m > 0 {
            parts.append(summary.hrMaxMeasured
                ? String(localized: "Max HR \(m) bpm (entered by the wearer)")
                : String(localized: "Max HR \(m) bpm (age estimate, not measured)"))
        }
        parts.append(String(localized: "Wrist-worn sensors, measured during sleep and workouts"))
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Overnight vitals

    private var vitalsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(String(localized: "Overnight vitals"))
            if summary.vitals.isEmpty {
                Text("No overnight readings in this range.").font(.system(size: 10)).foregroundStyle(muted)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    GridRow {
                        head(String(localized: "Measure"))
                        head(String(localized: "Average"))
                        head(String(localized: "Low"))
                        head(String(localized: "High"))
                        head(String(localized: "First \(summary.compareDays)d"))
                        head(String(localized: "Last \(summary.compareDays)d"))
                        head(String(localized: "Change"))
                        head(String(localized: "Nights"))
                    }
                    GridRow { Rectangle().fill(rule).frame(height: 0.5).gridCellColumns(8) }
                    ForEach(summary.vitals, id: \.vital) { s in
                        GridRow {
                            cell(s.vital.label, bold: true)
                            cell("\(v(s.mean, s.vital)) \(s.vital.unit)")
                            cell("\(v(s.low.value, s.vital)) · \(pretty(s.low.day))")
                            cell("\(v(s.high.value, s.vital)) · \(pretty(s.high.day))")
                            cell(s.early.map { v($0, s.vital) } ?? "–")
                            cell(s.late.map { v($0, s.vital) } ?? "–")
                            cell(s.change.map { signed($0, s.vital) } ?? "–")
                            cell("\(s.nights)")
                        }
                    }
                }
            }
        }
    }

    // MARK: Exercise

    private var exerciseSection: some View {
        let e = summary.exercise
        return VStack(alignment: .leading, spacing: 6) {
            sectionTitle(String(localized: "Exercise tolerance"))
            if e.sessions == 0 {
                Text("No workouts of 10 minutes or more in this range.")
                    .font(.system(size: 10)).foregroundStyle(muted)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    row(String(localized: "Sessions (10 min or more)"),
                        String(localized: "\(e.sessions) total, \(HeartSummaryEngine.fmt(e.perWeek, 1)) per week, \(Int(e.totalMinutes.rounded())) min"))
                    row(String(localized: "First vs last \(summary.compareDays) days"),
                        String(localized: "\(e.earlySessions) sessions vs \(e.lateSessions) sessions"))
                    if let a = e.avgWorkoutHr {
                        row(String(localized: "Average workout heart rate"), "\(Int(a.rounded())) bpm")
                    }
                    if let p = e.peak {
                        row(String(localized: "Highest workout heart rate"),
                            "\(Int(p.value)) bpm · \(pretty(p.day))")
                    }
                    if let n = e.sessionsAt85 {
                        row(String(localized: "Sessions reaching 85% of max HR"), "\(n) of \(e.sessions)")
                    }
                    row(String(localized: "Heart-rate recovery, 1 min"),
                        e.hrr1Median.map {
                            String(localized: "median \(Int($0.rounded())) bpm drop over \(e.hrr1Count) hard sessions")
                        } ?? String(localized: "not measured (needs a hard finish and the strap worn for 5 minutes after)"))
                }
            }
        }
    }

    // MARK: Questions

    private var questionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(String(localized: "Questions for my cardiologist"))
            if summary.questions.isEmpty {
                Text("None of NOOP's simple change cutoffs were crossed in this range. That is not a clinical all-clear.")
                    .font(.system(size: 10)).foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(summary.questions.enumerated()), id: \.offset) { i, q in
                    HStack(alignment: .top, spacing: 6) {
                        Text("\(i + 1).").font(.system(size: 10, weight: .semibold))
                        Text(q).font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(ink)
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Rectangle().fill(rule).frame(height: 0.5)
            Text("How these were measured: one value per night for resting heart rate, HRV, breathing rate and SpO2, mostly from the WHOOP strap's optical sensor during sleep. Nights without strap data are filled from Apple Health or Garmin, so part of a change can come from a switch of device. Workout heart rates come from wrist sensors and can lag or spike. Recovery is how far heart rate fell in the minute after a hard session ended (strap kept on). Cutoffs that raise a question: resting HR up \(Int(HeartSummaryEngine.restingHrRise)) bpm or more, HRV down \(Int(HeartSummaryEngine.hrvDropFraction * 100))% or more, breathing rate up \(HeartSummaryEngine.fmt(HeartSummaryEngine.respRateRise, 1)) br/min or more, SpO2 under \(Int(HeartSummaryEngine.lowSpo2))%, two or more recoveries of \(HeartSummaryEngine.lowHrr1) bpm or less.")
                .font(.system(size: 8))
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
            Text("Consumer wearable data prepared by the patient. Not a diagnostic test, not medical advice, and not a substitute for an echocardiogram, ECG or exercise test.")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Bits

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(ink)
    }

    private func head(_ t: String) -> some View {
        Text(t).font(.system(size: 8, weight: .semibold)).foregroundStyle(muted)
    }

    private func cell(_ t: String, bold: Bool = false) -> some View {
        Text(t).font(.system(size: 9, weight: bold ? .semibold : .regular)).foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ k: String, _ val: String) -> some View {
        GridRow {
            Text(k).font(.system(size: 9, weight: .semibold)).foregroundStyle(ink)
            Text(val).font(.system(size: 9)).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func v(_ x: Double, _ vital: HeartVital) -> String {
        HeartSummaryEngine.fmt(x, vital.decimals)
    }

    private func signed(_ x: Double, _ vital: HeartVital) -> String {
        let s = HeartSummaryEngine.fmt(abs(x), vital.decimals)
        if s == HeartSummaryEngine.fmt(0, vital.decimals) { return "0" }
        return (x > 0 ? "+" : "−") + s
    }

    /// "Dec 14" from "2026-12-14".
    private func pretty(_ ymd: String) -> String {
        guard let p = WeeklyDigestEngine.parseYMD(ymd), (1...12).contains(p.1) else { return ymd }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[p.1 - 1]) \(p.2)"
    }
}

// MARK: - Sheet

/// Range picker, live preview and the Export button. Presented from Trends.
struct HeartSummarySheet: View {
    let days: [DailyMetric]
    @EnvironmentObject private var repo: Repository
    @StateObject private var profile = ProfileStore()
    @State private var range: ReportRange = .days90
    @State private var workouts: [HeartSummaryWorkout] = []
    @State private var loading = true

    static let ranges: [ReportRange] = [.days90, .days180, .days365]
    /// HRR needs a ten-minute HR read per session; cap the work so a year of daily runs stays quick.
    static let maxHrrSessions = 60

    private var window: (start: String, end: String) {
        let end = Repository.localDayKey(Date())
        return (HeartSummaryEngine.addDays(end, -(range.rawValue - 1)), end)
    }

    private var summary: HeartSummary {
        let w = window
        return HeartSummaryEngine.build(days: days, workouts: workouts, start: w.start, end: w.end,
                                        hrMax: profile.hrMax > 0 ? profile.hrMax : nil,
                                        hrMaxMeasured: profile.hrMaxOverride > 0)
    }

    private var generatedOn: String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: Date())
    }

    private func page(_ s: HeartSummary) -> HeartSummaryPage {
        HeartSummaryPage(summary: s, generatedOn: generatedOn, age: profile.age > 0 ? profile.age : nil)
    }

    var body: some View {
        let s = summary
        ScrollView {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    Text("Heart summary for your doctor")
                        .font(StrandFont.title2)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Text("A printable one-page PDF of resting heart rate, HRV, breathing, workout heart rate and heart-rate recovery, comparing the start and end of the range. Made on your \(Platform.deviceNoun); nothing is sent anywhere.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    Text("Range").strandOverline()
                    SegmentedPillControl(Self.ranges, selection: $range) { $0.label }
                }

                if profile.hrMaxOverride <= 0 {
                    Text("Tip: enter your real max heart rate in Profile. Without it the page uses an age estimate, and the 85% and recovery checks are less exact.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                    Text(loading ? "Preview (reading workouts…)" : "Preview").strandOverline()
                    page(s)
                        .scaleEffect(0.5, anchor: .topLeading)
                        .frame(width: HeartSummaryPage.pageWidth * 0.5, height: 792 * 0.5, alignment: .topLeading)
                        .clipped()
                        .frame(maxWidth: .infinity, alignment: .center)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(StrandPalette.hairline, lineWidth: 1)
                        )
                }

                NoopButton(loading ? "Reading workouts…" : "Export PDF",
                           systemImage: "square.and.arrow.up", kind: .primary, fullWidth: true) {
                    export(s)
                }
                .disabled(loading)
            }
            .screenPadding()
            .padding(.vertical, NoopMetrics.space6)
        }
        .background(StrandPalette.surfaceBase)
        .frame(width: 460, height: 680)
        #if os(iOS)
        .noopSheetPresentation(largeFirst: true)
        #endif
        .task(id: range) { await loadWorkouts() }
    }

    private func loadWorkouts() async {
        loading = true
        let w = window
        let rows = await repo.workoutRows(days: range.rawValue + 1)
        let maxHR = Double(profile.hrMax)
        var out: [HeartSummaryWorkout] = []
        var hrrBudget = Self.maxHrrSessions
        // Newest first so the recovery budget goes to the most recent sessions.
        for r in rows.sorted(by: { $0.startTs > $1.startTs }) {
            let day = HeartSummaryEngine.localDay(r.startTs)
            guard day >= w.start, day <= w.end else { continue }
            let minutes = (r.durationS ?? Double(r.endTs - r.startTs)) / 60
            guard minutes >= HeartSummaryEngine.minSessionMinutes else { continue }
            var hrr1: Int? = nil
            if hrrBudget > 0, maxHR > 0, Double(r.maxHr ?? 0) >= maxHR * HeartRateRecovery.eligibilityFractionOfMaxHR {
                hrrBudget -= 1
                hrr1 = await repo.workoutHeartRateRecovery(from: r.startTs, to: r.endTs, maxHR: maxHR,
                                                           source: r.source)?.after1Minute
            }
            out.append(HeartSummaryWorkout(day: day, durationMin: minutes, sport: r.sport,
                                           avgHr: r.avgHr, maxHr: r.maxHr, hrr1: hrr1))
        }
        if Task.isCancelled { return }
        workouts = out
        loading = false
    }

    @MainActor
    private func export(_ s: HeartSummary) {
        let name = "NOOP-heart-summary-\(s.start)_to_\(s.end).pdf"
        let white = CGColor(gray: 1, alpha: 1)
        TrendsReportRenderer.exportPDF(page: page(s), suggestedName: name, background: white)
    }
}
