import AppKit
import SwiftUI
import XM6AppCore
import XM6Protocol

/// Renders a single composite Retina `NSImage` for the macOS menu bar:
/// mode-aware SF Symbol on the left + compact colored vertical battery bar on the right.
enum MenuBarIconRenderer {
    static func makeMenuBarImage(
        iconName: String,
        battery: BatteryStatus?,
        isConnected: Bool,
        colorScheme: ColorScheme
    ) -> NSImage {
        let hasBattery = isConnected && battery != nil
        let totalWidth: CGFloat = hasBattery ? 27 : 18
        let height: CGFloat = 18
        let size = NSSize(width: totalWidth, height: height)

        let symbolTint: NSColor =
            colorScheme == .dark
            ? NSColor.white.withAlphaComponent(isConnected ? 0.95 : 0.65)
            : NSColor.black.withAlphaComponent(isConnected ? 0.90 : 0.55)

        let image = NSImage(size: size, flipped: false) { _ in
            // 1. Draw the mode SF Symbol on the left (hierarchical preserves multi-layer cutout detail)
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
                .applying(NSImage.SymbolConfiguration(hierarchicalColor: symbolTint))
            if let symbol = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            {
                let symSize = symbol.size
                let symX = (18.0 - symSize.width) / 2.0
                let symY = (height - symSize.height) / 2.0
                symbol.draw(in: NSRect(x: symX, y: symY, width: symSize.width, height: symSize.height))
            }

            // 2. Draw the vertical colored battery gauge bar on the right
            if let battery, isConnected {
                let trackRect = NSRect(x: 20.5, y: 2.5, width: 4.5, height: 13.0)
                let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 2.25, yRadius: 2.25)

                let trackFill =
                    colorScheme == .dark
                    ? NSColor.white.withAlphaComponent(0.18)
                    : NSColor.black.withAlphaComponent(0.14)
                trackFill.setFill()
                trackPath.fill()

                NSGraphicsContext.saveGraphicsState()
                trackPath.addClip()

                let fraction = CGFloat(min(max(battery.level, 0), 100)) / 100.0
                let fillHeight = max(trackRect.height * fraction, battery.level > 0 ? 2.5 : 0.0)
                let fillRect = NSRect(
                    x: trackRect.minX,
                    y: trackRect.minY,
                    width: trackRect.width,
                    height: fillHeight
                )
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 2.0, yRadius: 2.0)
                fillColor(for: battery).setFill()
                fillPath.fill()

                // Bright top cap highlight when charging
                if battery.isCharging == true {
                    let capRect = NSRect(
                        x: trackRect.minX + 0.75,
                        y: min(trackRect.minY + fillHeight - 2.0, trackRect.maxY - 2.5),
                        width: trackRect.width - 1.5,
                        height: 1.75
                    )
                    NSColor.white.withAlphaComponent(0.85).setFill()
                    NSBezierPath(roundedRect: capRect, xRadius: 0.9, yRadius: 0.9).fill()
                }

                NSGraphicsContext.restoreGraphicsState()

                let borderColor =
                    colorScheme == .dark
                    ? NSColor.white.withAlphaComponent(0.28)
                    : NSColor.black.withAlphaComponent(0.22)
                borderColor.setStroke()
                trackPath.lineWidth = 0.6
                trackPath.stroke()
            }

            return true
        }

        // Preserve vibrant battery colors (non-template) when connected; template when disconnected
        image.isTemplate = !hasBattery
        return image
    }

    private static func fillColor(for battery: BatteryStatus) -> NSColor {
        if battery.isCharging == true {
            return NSColor(srgbRed: 0.19, green: 0.85, blue: 0.36, alpha: 1.0)
        }
        switch BatteryLevelBand(level: battery.level) {
        case .normal:
            return NSColor(srgbRed: 0.20, green: 0.80, blue: 0.35, alpha: 1.0) // macOS green
        case .low:
            return NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1.0) // macOS amber
        case .critical:
            return NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1.0) // macOS red
        }
    }
}
