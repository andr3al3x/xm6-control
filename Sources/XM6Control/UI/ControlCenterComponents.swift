import SwiftUI
import XM6AppCore
import XM6Protocol

/// Local hover tracker (avoids `@State` macro dependency under CommandLineTools SDK).
final class HoverState: ObservableObject {
    @Published var isHovered = false
}

/// Modern macOS Control Center grouped card surface with continuous corners and hairline stroke.
struct ControlCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

/// Subtle uppercase section caption matching macOS Control Center & Settings typography.
struct SectionCaption: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }
}

/// Control Center-style tile button for ANC / Ambient / Off selection.
struct NoiseControlTile: View {
    let icon: String
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.white.opacity(0.22) : Color.primary.opacity(hover.isHovered ? 0.12 : 0.08))
                        .frame(width: 30, height: 30)
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }

                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : Color.primary.opacity(hover.isHovered ? 0.09 : 0.05)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.white.opacity(0.18) : Color.primary.opacity(0.07),
                        lineWidth: 0.75
                    )
            )
            .animation(.easeOut(duration: 0.14), value: isSelected)
            .animation(.easeOut(duration: 0.12), value: hover.isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Modern macOS Control Center setting row with circular icon badge and switch toggle.
struct ControlToggleRow: View {
    let icon: String
    let title: String
    let subtitle: String
    let value: Bool?
    let onChange: (Bool) -> Void

    private var isOn: Bool { ReportedToggle(value) == .on }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isOn ? Color.accentColor : Color.primary.opacity(0.09))
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isOn ? Color.white : Color.secondary)
            }
            .animation(.easeOut(duration: 0.15), value: isOn)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if ReportedToggle(value) == .unknown {
                Text("Not reported")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(title): not reported")
            } else {
                Toggle(title, isOn: Binding(get: { isOn }, set: { onChange($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }
}

/// Compact pill badge displaying battery percentage and charging indicator.
struct BatteryPill: View {
    let battery: BatteryStatus

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tintColor)
            Text("\(battery.level)%")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if battery.isCharging == nil {
                Image(systemName: "questionmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.08))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .help(battery.isCharging == nil ? "Charging state unknown" : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery")
        .accessibilityValue(
            ["\(battery.level)%", battery.chargingDescription].compactMap { $0 }.joined(separator: ", "))
    }

    private var tintColor: Color {
        if battery.isCharging == true { return .green }
        switch BatteryLevelBand(level: battery.level) {
        case .normal: return .green
        case .low: return .orange
        case .critical: return .red
        }
    }

    private var iconName: String {
        if battery.isCharging == true { return "battery.100.bolt" }
        switch battery.level {
        case 85...100: return "battery.100"
        case 60..<85: return "battery.75"
        case 35..<60: return "battery.50"
        case 15..<35: return "battery.25"
        default: return "battery.0"
        }
    }
}

/// Compact modern capsule tab strip for switching popover sections.
struct PopoverTabBar: View {
    @Binding var selection: ControlTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ControlTab.allCases) { tab in
                PopoverTabItem(
                    tab: tab,
                    isSelected: selection == tab
                ) {
                    selection = tab
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }
}

private struct PopoverTabItem: View {
    let tab: ControlTab
    let isSelected: Bool
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: tab.iconName)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(tab.rawValue)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.primary.opacity(0.14)
                            : Color.primary.opacity(hover.isHovered ? 0.06 : 0.0)
                    )
            )
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Compact discrete vertical slider for the 10-band graphic EQ.
private final class SliderDragState: ObservableObject {
    @Published var dragValue: Int?
}

struct VerticalGainSlider: View {
    let label: String
    /// `nil` draws the empty track: no thumb and no fill.
    let value: Int?
    let range: ClosedRange<Int>
    let onChange: (Int) -> Void

    @StateObject private var dragState = SliderDragState()

    private var activeValue: Int { dragState.dragValue ?? value ?? 0 }

    private var spokenValue: String {
        guard value != nil else { return "Not reported" }
        return activeValue > 0 ? "+\(activeValue) dB" : "\(activeValue) dB"
    }

    private func step(by delta: Int) {
        guard let value else { return }
        let next = min(max(value + delta, range.lowerBound), range.upperBound)
        if next != value {
            onChange(next)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let height = max(geo.size.height - 14, 1)
            let span = CGFloat(range.upperBound - range.lowerBound)
            let normalized = CGFloat(activeValue - range.lowerBound) / span
            let thumbY = (1 - normalized) * height + 7
            let zeroNormalized = CGFloat(0 - range.lowerBound) / span
            let zeroY = (1 - zeroNormalized) * height + 7

            ZStack {
                // Zero-dB reference tick
                Rectangle()
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: 12, height: 1)
                    .position(x: geo.size.width / 2, y: zeroY)

                // Track
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 4, height: height)

                if value != nil {
                    // Active gain fill from 0 dB to current value
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 4, height: max(abs(thumbY - zeroY), 2))
                        .position(x: geo.size.width / 2, y: (thumbY + zeroY) / 2)

                    // Thumb
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.accentColor, lineWidth: dragState.dragValue != nil ? 2 : 1.25)
                        )
                        .frame(width: 12, height: 12)
                        .position(x: geo.size.width / 2, y: thumbY)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let clampedY = min(max(gesture.location.y - 7, 0), height)
                        let ratio = 1 - (clampedY / height)
                        let stepped = Int((ratio * span).rounded()) + range.lowerBound
                        let bounded = min(max(stepped, range.lowerBound), range.upperBound)
                        dragState.dragValue = bounded
                    }
                    .onEnded { _ in
                        if let finalVal = dragState.dragValue {
                            dragState.dragValue = nil
                            if finalVal != value {
                                onChange(finalVal)
                            }
                        }
                    }
            )
        }
        .focusable(value != nil)
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            step(by: press.key == .upArrow ? 1 : -1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(by: 1)
            case .decrement: step(by: -1)
            @unknown default: break
            }
        }
    }
}
