#if os(iOS)
import SwiftUI
import WidgetKit
import StrandDesign

/// Settings › Widget (12.2.4): pick the large NOOP widget's layout and what each slot shows.
/// Every change saves to the shared App Group straight away and asks the widget to redraw.
struct WidgetSettingsView: View {
    @State private var config = WidgetLayoutConfig.load()

    var body: some View {
        Form {
            Section {
                ForEach(WidgetLayoutTemplate.allCases) { template in
                    Button {
                        config.template = template
                    } label: {
                        HStack(spacing: 12) {
                            WidgetLayoutSketch(template: template,
                                               selected: config.template == template)
                                .frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(template.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(StrandPalette.textPrimary)
                                Text(template.blurb)
                                    .font(.caption)
                                    .foregroundStyle(StrandPalette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if config.template == template {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(StrandPalette.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(config.template == template ? .isSelected : [])
                }
            } header: {
                Text("Layout")
            } footer: {
                Text("This changes the large NOOP widget. Small and medium keep their rings.")
            }

            if config.template == .trend {
                Section("Chart") {
                    Picker("Chart shows", selection: $config.chart) {
                        ForEach(WidgetChartSource.allCases) { Text($0.title).tag($0) }
                    }
                }
            }

            Section {
                let names = config.template.slotNames
                let metrics = config.metrics(for: config.template)
                ForEach(names.indices, id: \.self) { i in
                    Picker(selection: Binding(
                        get: { metrics[i] },
                        set: { config.set($0, slot: i, in: config.template) }
                    )) {
                        ForEach(WidgetMetric.allCases) { m in
                            Label(m.title, systemImage: m.icon).tag(m)
                        }
                    } label: {
                        Text(names[i])
                    }
                }
                Button("Reset this layout") { config.reset(config.template) }
                    .foregroundStyle(StrandPalette.accent)
            } header: {
                Text("Data in \(config.template.title)")
            } footer: {
                Text(config.template == .rings
                     ? "Charge, Effort and Rest always sit in the rings. The widget redraws within a few seconds."
                     : "Pick Empty to leave a slot blank. The widget redraws within a few seconds.")
            }
        }
        .navigationTitle("Widget")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: config) { _, newValue in
            newValue.save()
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetLayoutConfig.widgetKind)
        }
    }
}

/// A tiny drawing of each layout so the choice is visual, not just a name.
private struct WidgetLayoutSketch: View {
    let template: WidgetLayoutTemplate
    let selected: Bool

    private var ink: Color { selected ? StrandPalette.accent : StrandPalette.textTertiary }

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(StrandPalette.textPrimary.opacity(0.06))
            .overlay(content.padding(6))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(selected ? StrandPalette.accent : .clear, lineWidth: 1.5))
    }

    private func block(_ n: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<n, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.55))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch template {
        case .rings:
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in Circle().stroke(ink, lineWidth: 2) }
                }
                block(4)
                block(4)
            }
        case .grid:
            VStack(spacing: 2) { block(3); block(3); block(3) }
        case .focus:
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    Circle().stroke(ink, lineWidth: 3)
                    RoundedRectangle(cornerRadius: 2).fill(ink.opacity(0.3))
                }
                block(3)
                block(3)
            }
        case .trend:
            VStack(spacing: 3) {
                block(4)
                Image(systemName: "waveform.path.ecg")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(ink)
                block(4)
            }
        }
    }
}
#endif
