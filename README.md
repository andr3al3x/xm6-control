# XM6Control

A native macOS menu bar app (Swift / AppKit / SwiftUI / `IOBluetooth`) to monitor and control **Sony WH-1000XM6** over-ear headphones over Bluetooth RFCOMM using the Sony MDR V2 protocol.

## Features

- **Compact Menu Bar Icon**: Mode-aware icon (ANC / Ambient / Off) paired with a live colored vertical battery gauge bar (green / amber / red).
- **Left-Click Control Center Popover & Right-Click Quick Menu**: Left-click opens the full Control Center popover; right-click opens a native macOS quick-actions menu (ANC / Ambient / Off, DSEE, Speak-to-Chat, EQ Profiles, Refresh, Disconnect, Quit).
- **Live Telemetry**: Model name, firmware version, active Bluetooth audio codec (`AAC`, `SBC`, `LDAC`, `LC3`, etc.), and battery percentage with charging status.
- **Noise Control**: Switch between **ANC**, **Ambient Sound** (level 1–20 + **Focus on Voice** + **Auto Ambient Sound**), and **Off**.
- **10-Band Equalizer & Curated XM6 Profiles**: Adjust all 10 WH-1000XM6 bands (`31 Hz`–`16 kHz`, `-6` to `+6 dB`) or apply 1-click community & review-inspired EQ profiles (`Clean & Balanced`, `Harman Neutral`, `Hyper V-Shape`, `Clear Vocals`, `Punchy Bass`, `Flat`).
- **Audio & System Controls**: Toggle **DSEE Extreme**, **Speak-to-Chat**, **Multipoint**, **Wearing Detection**, **Auto Power Off**, **Power Off Headset**, and **Launch at Login** (off by default, via macOS `SMAppService`).
- **Built-in Protocol Inspector**: Inspect or copy raw TX/RX Sony MDR V2 frames in the **Device** tab.

## Architecture

See [AGENTS.md](AGENTS.md) for the full module map, dependency invariants, and protocol wire contracts.

- `Sources/XM6Protocol`: Pure Swift library (zero `IOBluetooth`, `AppKit`, `SwiftUI`, or `ServiceManagement` imports) containing domain models, MDR V2 framing/escaping, command codecs, and the Stop-and-Wait ARQ session state machine.
- `Sources/XM6Control`: macOS app target with `@MainActor`-isolated `IOBluetoothRFCOMMTransport`, `StatusBarController` (`NSStatusItem` + `NSPopover` + `NSMenu`), `HeadsetViewModel`, `LaunchAtLoginService`, and modular Control Center SwiftUI views.
- `Tests/XM6ProtocolTests`: Swift Testing unit test suite covering framing, stream parsing, codecs, curated EQ profiles, and ARQ state transitions.

## Build, Verify & Run

```bash
# Install SwiftLint & Periphery (via mise)
mise install

# Run full verification gate (SwiftLint, swift-format, tests + llvm-cov coverage, Periphery dead-code scan, release build)
./scripts/verify.sh

# Auto-format Swift sources
swift format format --in-place --configuration .swift-format -r -p Sources Tests

# Build and package as a standalone macOS .app bundle
./scripts/bundle.sh

# Launch the menu bar app
open build/XM6Control.app
```

> **Bluetooth Permission Note:** macOS requires `NSBluetoothAlwaysUsageDescription` in an `.app` bundle's `Info.plist` to access `IOBluetooth`. Always launch via `open build/XM6Control.app` (or copy `build/XM6Control.app` to `/Applications`) when connecting to real headphones. Pair your WH-1000XM6 in **System Settings → Bluetooth** first.
