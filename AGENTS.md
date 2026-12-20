# XM6Control — Repository Architecture & Commands

## Architecture Map

Unidirectional dependency graph: `XM6Control` → `XM6Protocol` (and `XM6ProtocolTests` → `XM6Protocol`).

- `Sources/XM6Protocol/`: **Pure Swift domain & Sony MDR V2 protocol library.** Must NOT import `IOBluetooth`, `AppKit`, `SwiftUI`, or `ServiceManagement`.
  - `Domain/HeadsetModels.swift`: Strict value types, enums (`NoiseControlMode`, `AudioCodec`, `EqualizerState`, `CuratedEQProfile`, `HeadsetState`), and `ProtocolError`.
  - `Framing/MDRFrame.swift`: Sony MDR V2 framing (`0x3E`/`0x3C`, `0x3D` byte stuffing, 4-byte BE length, mod-256 checksum) and streaming `MDRFrameParser`.
  - `Commands/MDRCommand.swift`: Encoders (`OutgoingCommand`) and decoders (`MDRPayloadDecoder`) for Handshake, Codec, Battery, NC/ASM (`0x19` XM6 + `0x17` legacy), 10-band EQ, DSEE, and System settings.
  - `Session/MDRSession.swift`: Pure Stop-and-Wait ARQ state machine (alternating-bit `0↔1` sequence tracking, ACK generation, retry/timeout handling, state projection).
- `Sources/XM6Control/`: **macOS menu bar executable.**
  - `Bluetooth/RFCOMMTransport.swift`: `BluetoothTransport` boundary + `@MainActor`-isolated `IOBluetoothRFCOMMTransport` with SDP UUID discovery and RFCOMM channel 9 fallback.
  - `App/XM6ControlApp.swift`, `App/StatusBarController.swift`, `App/HeadsetViewModel.swift`, `App/LaunchAtLoginService.swift`: AppKit `@main` entry point, `NSStatusItem` (left-click `NSPopover`, right-click `NSMenu`), state bridge, debounced sliders, and `SMAppService.mainApp` Launch at Login.
  - `UI/`: Modular Control Center-style SwiftUI views (`ControlCenterComponents`, `MenuBarContentView`, `MenuBarIconRenderer`, `SoundTabView`, `EqualizerTabView`, `SystemTabView`, `DeviceTabView`).
- `Tests/XM6ProtocolTests/`: Swift Testing suite for framing, escaping, stream fragmentation, command codecs, curated EQ profiles, and ARQ session transitions.
- `scripts/bundle.sh`: Release build + standalone `build/XM6Control.app` packager (`LSUIElement`, `NSBluetoothAlwaysUsageDescription`, ad-hoc codesign).

## Commands

- **Install tools**: `mise install` (`swiftlint`, `periphery` declared in `mise.toml`)
- **Full verification gate**: `./scripts/verify.sh` (`SwiftLint` AST complexity/safety/boundaries, Apple `swift format lint --strict`, `swift test --enable-code-coverage -Xswiftc -warnings-as-errors` + `llvm-cov` >= 65% on `XM6Protocol`, `Periphery` dead-code scan, release build)
- **Auto-format**: `swift format format --in-place --configuration .swift-format -r -p Sources Tests`
- **Test (full)**: `swift test`
- **Package `.app` bundle**: `./scripts/bundle.sh`
- **Launch app**: `open build/XM6Control.app`

## Project-Specific Invariants

- **IOBluetooth thread safety**: macOS `IOBluetooth` is not thread-safe. Keep all `IOBluetooth` calls on `@MainActor`, and copy `Data` synchronously inside `nonisolated` `IOBluetoothRFCOMMChannelDelegate` callbacks before dispatching to `@MainActor`.
- **CommandLineTools compatibility**: Do not use `@State` (which invokes `SwiftUIMacros.StateMacro` unavailable in CommandLineTools-only environments). Use `@ObservedObject` or `@StateObject` with small `ObservableObject` holders in `Sources/XM6Control/UI/`.
- **Verified WH-1000XM6 (`v3.1.5`) wire contracts**:
  - `0x04` = `CONNECT_GET_DEVICE_INFO` (`0x01` model, `0x02` firmware → `0x05`); `0x06` = `CONNECT_GET_SUPPORT_FUNCTION` (→ `0x07`).
  - `0x12 0x02` = `COMMON_GET_STATUS` audio codec (→ `0x13 0x02` / `0x15 0x02`).
  - `0x68 0x19` = 9-byte NC/ASM payload: `[0x68, 0x19, valueChange(0x01), totalEffect(0=Off,1=On), mode(0=ANC,1=Ambient), focusOnVoice(0/1), asmLevel(1..20), autoAsm(0/1), autoAsmSensitivity(0)]`.
- **Menu bar chrome**: Keep the AppKit `@main` `AppDelegate` entry point (no SwiftUI `Settings` scene) and render the mode icon + colored battery gauge as a single composite `NSImage` in `MenuBarIconRenderer`.
