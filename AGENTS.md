# XM6Control — Repository Architecture & Commands

## Architecture Map

Unidirectional dependency graph: `XM6Control` → `XM6AppCore` → `XM6Protocol` (`XM6ProtocolTests` → `XM6Protocol`, `XM6AppCoreTests` → `XM6AppCore` + `XM6Protocol`).

- `Sources/XM6Protocol/`: **Pure Swift Sony MDR V2 wire protocol library.** Must NOT import `IOBluetooth`, `AppKit`, `SwiftUI`, or `ServiceManagement`.
  - `Domain/HeadsetModels.swift`: Strict value types, enums (`NCASMFormat`, `NoiseControlMode`, `AudioCodec`, `EQPreset` with `.unknown`, `AutoPowerOffMode` with `.unknown`, optional unsynced `HeadsetState`), and `ProtocolError`.
  - `Framing/MDRFrame.swift`: Sony MDR V2 framing (`0x3E`/`0x3C`, `0x3D` byte stuffing, 4-byte BE length, mod-256 checksum, strict `0`/`1` sequence validation) and bounded streaming `MDRFrameParser`.
  - `Commands/MDRCommand.swift` & `Commands/MDRPayloadDecoder.swift`: Exhaustive encoders (`OutgoingCommand`) and Table 1/Table 2 decoders (`MDRPayloadDecoder`) for Handshake, Codec, Battery, NC/ASM (`NCASMFormat.xm6` `0x19` + `.legacyV2` `0x17`), 10-band EQ, DSEE, System settings, and Table 2 (`0x0E`) Multipoint & Connected Devices.
  - `Session/MDRSession.swift`: Pure Stop-and-Wait ARQ state machine and **single owner of `HeadsetState`** (confirmed state overlaid with pending mutations, rollback on send failure/timeout, explicit `startAckTimer`/`cancelAckTimer` & `handshakeCompleted` effects, duplicate RX frame deduplication, queue coalescing).
- `Sources/XM6AppCore/`: **Testable macOS app logic library.**
  - `Bluetooth/BluetoothTypes.swift` & `Bluetooth/RFCOMMTransport.swift`: `BluetoothTransport` boundary + `@MainActor`-isolated non-blocking `IOBluetoothRFCOMMTransport` (async SDP + `openRFCOMMChannelAsync`, FIFO channel-guarded callbacks).
  - `Connection/HeadsetConnection.swift`: Owns `BluetoothTransport`, `MDRSession`, ACK/handshake/battery timers, unified disconnect, auto-connect on launch, and wake/drop auto-reconnect backoff.
  - `App/HeadsetViewModel.swift`, `Services/LaunchAtLoginService.swift`, `Models/CuratedEQProfile.swift`: Thin SwiftUI adapter, `SMAppService.mainApp` wrapper, and curated XM6 EQ profiles.
- `Sources/XM6Control/`: **Thin macOS menu bar executable.**
  - `App/XM6ControlApp.swift`, `App/StatusBarController.swift`: AppKit `@main` entry point, `NSStatusItem` (left-click `NSPopover`, right-click `NSMenu`).
  - `UI/`: Modular Control Center-style SwiftUI views (`ControlCenterComponents`, `MenuBarContentView`, `MenuBarIconRenderer`, `SoundTabView`, `EqualizerTabView`, `SystemTabView`, `DeviceTabView`).
- `Tests/XM6ProtocolTests/` & `Tests/XM6AppCoreTests/`: Swift Testing suites for protocol framing/codecs/ARQ and `HeadsetConnection` with `FakeBluetoothTransport`.
- `scripts/bundle.sh`: Release build + standalone `build/XM6Control.app` packager (`LSUIElement`, `NSBluetoothAlwaysUsageDescription`, strict ad-hoc codesign).

## Commands

- **Install tools**: `make setup` (`mise install` for `swiftlint`, `periphery`)
- **Full verification gate**: `make verify` (`SwiftLint` AST complexity/safety/boundaries, Apple `swift format lint --strict`, `swift test --enable-code-coverage -Xswiftc -warnings-as-errors` + `llvm-cov` >= 65% on `XM6Protocol`, `Periphery` dead-code scan, release build)
- **Auto-format**: `make format`
- **Lint only**: `make lint`
- **Test**: `make test`
- **Package `.app` bundle**: `make bundle`
- **Build & launch**: `make run`
- **Live read-only protocol probe**: `make probe` (launches `XM6Control.app --probe` via LaunchServices for macOS Bluetooth TCC)
- **Install to `/Applications`**: `make install`

## Project-Specific Invariants

- **IOBluetooth thread safety**: macOS `IOBluetooth` is not thread-safe. Keep all `IOBluetooth` calls on `@MainActor`, and copy `Data` synchronously inside `nonisolated` `IOBluetoothRFCOMMChannelDelegate` callbacks before dispatching to `@MainActor`.
- **CommandLineTools compatibility**: Do not use `@State` (which invokes `SwiftUIMacros.StateMacro` unavailable in CommandLineTools-only environments). Use `@ObservedObject` or `@StateObject` with small `ObservableObject` holders in `Sources/XM6Control/UI/`.
- **Verified WH-1000XM6 (`v3.1.5`) wire contracts**:
  - `0x04` = `CONNECT_GET_DEVICE_INFO` (`0x01` model, `0x02` firmware → `0x05`); `0x06` = `CONNECT_GET_SUPPORT_FUNCTION` (→ `0x07`).
  - `0x12 0x02` = `COMMON_GET_STATUS` audio codec (→ `0x13 0x02` / `0x15 0x02`).
  - `0x68 0x19` = 9-byte NC/ASM payload: `[0x68, 0x19, valueChange(0x01), totalEffect(0=Off,1=On), mode(0=ANC,1=Ambient), focusOnVoice(0/1), asmLevel(1..20), autoAsm(0/1), autoAsmSensitivity(0)]`.
  - `0xF6 0x05` = Speak-to-Chat (`→ 0xF7 0x05 <0|1>`); `0xF6 0x0F` = Wearing Detection / Pause when taken off (`→ 0xF7 0x0F <0|1>`).
  - Table 2 (`dataMdrNo2` = `0x0E`): `0x36 0x01` = Multipoint GET (`→ 0x37 0x01 <0|1>`, SET `0x38 0x01 <0|1>`, NTFY `0x39 0x01 <0|1>`); `0x36 0x00` = Connected Devices GET (`→ 0x37 0x00 <count> [<17B MAC> <1B flag> <1B len> <UTF-8 name>]...`).
- **Menu bar chrome**: Keep the AppKit `@main` `AppDelegate` entry point (no SwiftUI `Settings` scene) and render the mode icon + colored battery gauge as a single composite `NSImage` in `MenuBarIconRenderer`.
