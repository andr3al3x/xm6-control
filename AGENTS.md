# XM6Control — Repository Architecture & Commands

## Architecture Map

Unidirectional dependency graph: `XM6Control` → `XM6AppCore` → `XM6Protocol` (`XM6ProtocolTests` → `XM6Protocol`, `XM6AppCoreTests` → `XM6AppCore` + `XM6Protocol`).

- `Sources/XM6Protocol/`: **Pure Swift Sony MDR V2 wire protocol library.** May import only `Foundation`.
  - `Domain/HeadsetModels.swift`: Value types and enums (`EQPreset` and `AutoPowerOffMode` keep `.unknown`, unsynced `HeadsetState` fields stay optional) and `ProtocolError`.
  - `Framing/MDRFrame.swift`: Framing (`0x3E`/`0x3C`, `0x3D` byte stuffing, 4-byte BE length, mod-256 checksum, `0`/`1` sequence) and bounded streaming `MDRFrameParser`.
  - `Commands/MDRCommand.swift` & `Commands/MDRPayloadDecoder.swift`: `OutgoingCommand` encoders and Table 1/Table 2 decoders.
  - `Session/MDRSession.swift`: Pure Stop-and-Wait ARQ state machine and **single owner of `HeadsetState`** (confirmed state overlaid with pending mutations, rollback on send failure/timeout, timer effects, RX deduplication, queue coalescing). `HeadsetStateUpdates.swift` applies events and commands to the state; `MDRReadBack.swift` maps each SET to the GET that confirms it.
- `Sources/XM6AppCore/`: **Testable macOS app logic library.** No `SwiftUI`.
  - `Bluetooth/`: `BluetoothTransport` boundary and the `@MainActor` non-blocking `IOBluetoothRFCOMMTransport` (async SDP + `openRFCOMMChannelAsync`, channel-guarded callbacks).
  - `Connection/`: `HeadsetConnection` owns transport, session, timers, teardown, auto-connect on launch and the protocol log. Reconnection is decided only by the pure `ReconnectPolicy` (backoff, user-disconnect hold, wake, headset appearing); `HeadsetConnection+Reconnect.swift` feeds it events and runs the retries.
  - `Probe/`: `ProtocolProbe` (read-only GET exchange behind `BluetoothTransport`, opcode allowlist) and `ProbeRequest.readOnlyCatalog`.
  - `App/`, `Models/`, `Services/`: `HeadsetViewModel` (thin SwiftUI adapter, `+Presentation`), `HeadsetStatus`/`ReportedToggle`, `BatteryPresentation`, `CuratedEQProfile`, `LaunchAtLoginService` (`SMAppService.mainApp`).
- `Sources/XM6Control/`: **Thin menu bar executable.** No `IOBluetooth`.
  - `App/`: AppKit `@main` entry point (`XM6ControlApp`), `StatusBarController` (left-click `NSPopover`, right-click `NSMenu`), `ProtocolProbeRunner` (`--probe` CLI, output file, exit code).
  - `UI/`: Control Center-style SwiftUI views.
- `Tests/`: Swift Testing suites; app-core tests drive `FakeBluetoothTransport`.
- `scripts/bundle.sh`: Release build packaged as `build/XM6Control.app` (`LSUIElement`, `NSBluetoothAlwaysUsageDescription`), ad-hoc signed (no hardened runtime) and checked with `codesign --verify --strict`.
- `scripts/generate-icon.swift [out.png]`: renders the icon PNG (default `Resources/AppIcon-1024.png`); it does not rebuild the bundled `Resources/AppIcon.icns`.

## Commands

- **Install tools**: `make setup` (`mise install`; `mise.toml` pins SwiftLint and Periphery)
- **Full verification gate**: `make verify` (`scripts/verify.sh`), in order:
  1. SwiftLint `--strict`: complexity, safety, and the import boundaries above (`XM6Protocol` only `Foundation`, `XM6AppCore` no `SwiftUI`, `XM6Control` no `IOBluetooth`, no `@State`)
  2. `swift format lint --strict`
  3. Tests with warnings as errors; line coverage >= 65% on `XM6Protocol` and >= 52% on `XM6AppCore` (excluding `RFCOMMTransport.swift`)
  4. Periphery dead-code scan
  5. Release build with warnings as errors
- **CI**: `.github/workflows/ci.yml` runs `make verify` on pull requests and pushes to `main` (Xcode, mise and actions pinned)
- **Auto-format / lint / test**: `make format`, `make lint`, `make test`
- **Package `.app` bundle**: `make bundle`
- **Build & launch**: `make run` (stops a running copy of `build/XM6Control.app` first)
- **Live read-only protocol probe**: `make probe` (launches `XM6Control.app --probe` via LaunchServices for Bluetooth TCC; fails unless the output has `Done. Disconnecting.`)
- **Install to `/Applications`**: `make install`

## Project-Specific Invariants

- **IOBluetooth thread safety**: macOS `IOBluetooth` is not thread-safe. Keep all `IOBluetooth` calls on `@MainActor`, and copy `Data` synchronously inside `nonisolated` `IOBluetoothRFCOMMChannelDelegate` callbacks before dispatching to `@MainActor`.
- **CommandLineTools compatibility**: Do not use `@State` (which invokes `SwiftUIMacros.StateMacro` unavailable in CommandLineTools-only environments). Use `@ObservedObject` or `@StateObject` with small `ObservableObject` holders in `Sources/XM6Control/UI/`.
- **Probe safety**: the probe sends GETs only. Never add a SET opcode to its allowlist; public sources report `0x24` as power off.
- **Verified WH-1000XM6 (`v3.1.5`) wire contracts**:
  - `0x04` = `CONNECT_GET_DEVICE_INFO` (`0x01` model, `0x02` firmware → `0x05`); `0x06` = `CONNECT_GET_SUPPORT_FUNCTION` (→ `0x07`).
  - `0x12 0x02` = `COMMON_GET_STATUS` audio codec (→ `0x13 0x02` / `0x15 0x02`).
  - `0x68 0x19` = 9-byte NC/ASM payload: `[0x68, 0x19, valueChange(0x01), totalEffect(0=Off,1=On), mode(0=ANC,1=Ambient), focusOnVoice(0/1), asmLevel(1..20), autoAsm(0/1), autoAsmSensitivity(0)]`.
  - `0x22 0x00` = battery GET (`→ 0x23 0x00 <level 0..100> <charging 0|1>`).
  - `0xE6 0x01` = DSEE GET (`→ 0xE7 0x01 <00=off|01=on>`).
  - `0x56 0x00` = EQ GET (`→ 0x57 0x00 <preset> 0x0A <10 bands, 06 = 0 dB>`); preset `A0` = Manual, `A1` = Custom 1.
  - `0xF6 0x0C` = Speak-to-Chat GET (`→ 0xF7 0x0C <00=on|01=off> 0x01`).
  - `0xF6 0x01` = Pause when taken off GET (`→ 0xF7 0x01 <00=on|01=off>`). Speak-to-Chat and this one are the inverted booleans.
  - `0x26 0x05` = Auto power off GET (`→ 0x27 0x05 <10=when taken off|11=never> 0x00`); Sony's app offers no other value on this model. `0x22 0x05` is unrelated (always `0x23 0x05 0x00`).
  - Table 2 (`dataMdrNo2` = `0x0E`): `0x36 0x01` = Multipoint GET (`→ 0x37 0x01 <00=off|01=on>`); `0x36 0x00` = Connected Devices GET (`→ 0x37 0x00 <count> [<17B MAC> <1B flag> <1B len> <UTF-8 name>]...`).
- **SET forms still not captured** (sent as publicly reported, along with their NTFY forms): Speak-to-Chat `F8 0C <00|01> 01`, Pause when taken off `F8 01 <00|01>`, Auto power off `28 05 <value> 00` (NTFY `29 05`). No capture covers the EQ `58 00`, DSEE `E8 01` or Multipoint (Table 2) `38 01 <00|01>` SETs, or the Multipoint NTFY `39 01`, either.
- **Unverified, needs capture** (do not change the code without a capture):
  - Battery NTFY `25 00`: inferred from the `22`/`23`/`24`/`25` GET/RET/SET/NTFY family.
  - Custom 2 = `A2`: inferred from Manual `A0` and Custom 1 `A1`.
  - EQ presets Bright to Speech: code `01`–`08` vs publicly reported `10`–`17`; the XM6 may accept only `30`–`33`, `A0` and user slots.
  - Sources: `github.com/mos9527/SonyHeadphonesClient`, Gadgetbridge (Codeberg), `github.com/ChrisCheng888/XM6Connect-Xiaomi14`.
- **Menu bar chrome**: Keep the AppKit `@main` `AppDelegate` entry point (no SwiftUI `Settings` scene) and render the mode icon + colored battery gauge as a single composite `NSImage` in `MenuBarIconRenderer`.
