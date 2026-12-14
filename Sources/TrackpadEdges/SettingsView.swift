// The settings window's contents: a live trackpad preview over a standard grouped form.

import SwiftUI
import EdgeCore

extension EdgeAction {
    var title: String {
        switch self {
        case .none: return "None"
        case .volume: return "Volume"
        case .brightness: return "Brightness"
        }
    }
}

extension CornerAction {
    var title: String {
        switch self {
        case .none: return "None"
        case .playPause: return "Play/Pause"
        case .mute: return "Mute"
        case .nextTrack: return "Next track"
        case .previousTrack: return "Previous track"
        }
    }
}

extension TapKind {
    var title: String {
        switch self {
        case .single: return "Single tap"
        case .double: return "Double tap"
        }
    }
}

extension Corner {
    var title: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }

    var isTop: Bool { self == .topLeft || self == .topRight }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let settings = model.binding
        VStack(spacing: 0) {
            TrackpadPreview(settings: model.settings, surface: model.surface,
                            trackpadFound: model.trackpadFound, touches: model.touches)
                .frame(width: 320)
                .padding(.top, 18)
                .padding(.bottom, 6)

            Form {
                // While the permission is missing it comes first, where a new user will see it.
                if !model.trusted { permissionSection }

                Section("General") {
                    Toggle("Enabled", isOn: settings.enabled)
                    Toggle(isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) })) {
                        Text("Open at login")
                        if let note = model.openAtLoginNote {
                            Text(note)
                        }
                    }
                    .disabled(!model.openAtLoginAvailable)
                    Toggle("Show level pill", isOn: settings.showLevelPill)
                    Toggle("Haptic feedback", isOn: settings.hapticFeedback)
                }

                Section("Edges") {
                    Picker("Left edge", selection: settings.leftEdge) { edgeActions }
                    Picker("Right edge", selection: settings.rightEdge) { edgeActions }
                    SliderRow(title: "Edge width",
                              value: rounded(settings.edgeWidth, to: 0.005),
                              range: 0.02...0.15,
                              readout: String(format: "%.1f mm", model.settings.edgeWidth * model.surface.widthMM))
                    SliderRow(title: "Travel for full range",
                              value: rounded(settings.travelForFullRange, to: 0.05),
                              range: 0.3...2.0,
                              readout: String(format: "%.0f%% of height", model.settings.travelForFullRange * 100))
                    Toggle("Reverse direction", isOn: settings.invertDirection)
                }

                Section("Corners") {
                    ForEach(Corner.allCases, id: \.self) { corner in
                        CornerRow(corner: corner, binding: cornerBinding(corner))
                    }
                    SliderRow(title: "Corner size",
                              value: rounded(settings.cornerSizeMM, to: 0.5),
                              range: 6...25,
                              readout: String(format: "%.1f mm", model.settings.cornerSizeMM))
                }

                if model.trusted { permissionSection }

                Section {
                    HStack {
                        Spacer()
                        Button("Restore defaults") { model.restoreDefaults() }
                            .disabled(model.settings == Settings())
                    }
                }
            }
            .formStyle(.grouped)
        }
    }

    private var permissionSection: some View {
        Section("Permission") {
            LabeledContent {
                if model.trusted {
                    Text("Granted")
                } else {
                    Button("Open System Settings…") { model.grantAccessibility() }
                }
            } label: {
                Text("Accessibility")
                Text(model.trusted
                     ? "Holds the cursor still, holds back corner clicks, sends media keys."
                     : "Levels still work without it, but the cursor moves, corner taps click and media keys aren't sent. If Trackpad Edges is already switched on in the list, remove it with the minus button and add it again.")
            }
        }
    }

    @ViewBuilder private var edgeActions: some View {
        ForEach(EdgeAction.allCases, id: \.self) { action in
            Text(action.title).tag(action)
        }
    }

    private func cornerBinding(_ corner: Corner) -> Binding<CornerBinding> {
        Binding(get: { model.settings.binding(for: corner) },
                set: { new in
                    var changed = model.settings
                    changed.setBinding(new, for: corner)
                    model.binding.wrappedValue = changed
                })
    }

    /// The same binding, writing values snapped to a step (a stepped Slider would draw a tick per step).
    private func rounded(_ binding: Binding<Double>, to step: Double) -> Binding<Double> {
        Binding(get: { binding.wrappedValue },
                set: { binding.wrappedValue = ($0 / step).rounded() * step })
    }
}

private struct SliderRow: View {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let readout: String

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: value, in: range) { Text(title) }
                    .labelsHidden()
                    .frame(width: 170)
                Text(readout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 96, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}

private struct CornerRow: View {
    let corner: Corner
    let binding: Binding<CornerBinding>

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Picker("\(corner.title) action", selection: binding.action) {
                    ForEach(CornerAction.allCases, id: \.self) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
                .frame(width: 150)

                Picker("\(corner.title) tap", selection: binding.tap) {
                    ForEach(TapKind.allCases, id: \.self) { tap in
                        Text(tap.title).tag(tap)
                    }
                }
                .labelsHidden()
                .frame(width: 118)
                .disabled(binding.wrappedValue.action == .none)
            }
        } label: {
            Text(corner.title)
        }
    }
}

/// The trackpad drawn to scale: armed edge strips, armed corner squares, and a dot per finger.
struct TrackpadPreview: View {
    let settings: Settings
    let surface: SurfaceSize
    let trackpadFound: Bool
    @ObservedObject var touches: TouchPreviewModel

    private static let padRadius: CGFloat = 12
    private static let dot: CGFloat = 16

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let stripWidth = size.width * settings.edgeWidth
            let cornerSize = CGSize(width: size.width * min(settings.cornerSizeMM / surface.widthMM, 0.5),
                                    height: size.height * min(settings.cornerSizeMM / surface.heightMM, 0.5))
            // Strong when the app is on, washed out when it is switched off.
            let tint = settings.enabled ? Color.accentColor : Color.secondary

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Self.padRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.06))

                // Zones, clipped to the pad's rounded outline.
                ZStack(alignment: .topLeading) {
                    ForEach(Edge.allCases, id: \.self) { edge in
                        if settings.action(for: edge) != .none {
                            Rectangle()
                                .fill(tint.opacity(0.3))
                                .frame(width: stripWidth, height: size.height)
                                .offset(x: edge == .left ? 0 : size.width - stripWidth)
                        }
                    }
                    ForEach(Corner.allCases, id: \.self) { corner in
                        if settings.binding(for: corner).action != .none {
                            Rectangle()
                                .fill(tint.opacity(0.55))
                                .frame(width: cornerSize.width, height: cornerSize.height)
                                .offset(x: corner.isLeft ? 0 : size.width - cornerSize.width,
                                        y: corner.isTop ? 0 : size.height - cornerSize.height)
                        }
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: Self.padRadius, style: .continuous))

                RoundedRectangle(cornerRadius: Self.padRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.25), lineWidth: 1)

                // Labels sit just inside each zone, since the zones are too small to hold them.
                ForEach(Edge.allCases, id: \.self) { edge in
                    let action = settings.action(for: edge)
                    if action != .none {
                        Text(action.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .rotationEffect(.degrees(edge == .left ? -90 : 90))
                            .position(x: edge == .left ? stripWidth + 9 : size.width - stripWidth - 9,
                                      y: size.height / 2)
                    }
                }
                ForEach(Corner.allCases, id: \.self) { corner in
                    let binding = settings.binding(for: corner)
                    if binding.action != .none {
                        let labelWidth = max(0, size.width / 2 - cornerSize.width - 10)
                        VStack(alignment: corner.isLeft ? .leading : .trailing, spacing: 0) {
                            Text(binding.action.title)
                            if binding.tap == .double {
                                Text("double tap").foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption2)
                        .lineLimit(1)
                        .frame(width: labelWidth, height: max(cornerSize.height, 26),
                               alignment: corner.isLeft ? .leading : .trailing)
                        .position(x: corner.isLeft ? cornerSize.width + 6 + labelWidth / 2
                                                   : size.width - cornerSize.width - 6 - labelWidth / 2,
                                  y: corner.isTop ? max(cornerSize.height, 26) / 2
                                                  : size.height - max(cornerSize.height, 26) / 2)
                    }
                }

                if !trackpadFound {
                    Text("No trackpad found")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .position(x: size.width / 2, y: size.height / 2)
                }

                ForEach(touches.touches, id: \.id) { touch in
                    Group {
                        if touch.isTouching {
                            Circle().fill(Color.primary.opacity(0.8))
                        } else {
                            Circle().strokeBorder(Color.primary.opacity(0.5), lineWidth: 1.5)
                        }
                    }
                    .frame(width: Self.dot, height: Self.dot)
                    .position(x: size.width * min(max(touch.x, 0), 1),
                              y: size.height * (1 - min(max(touch.y, 0), 1)))
                }
            }
        }
        .aspectRatio(surface.widthMM / max(surface.heightMM, 1), contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Trackpad preview")
    }
}
