---
name: xm6-protocol-debug
description: >-
  Runbook for capturing, decoding, and extending Sony MDR V2 Bluetooth RFCOMM commands
  on live WH-1000XM6 hardware using XM6Control's built-in Protocol Log and read-only probe.
---

# XM6 Protocol Extension & Debugging Runbook

## 1. Capture Real Hardware Frames
- **What the headset reports now**: `make probe` sends the GETs in `ProbeRequest.readOnlyCatalog` (`Sources/XM6AppCore/Probe/ProbeRequest.swift`) and prints each request and reply in hex, with `unsolicited`, `no response` and missing-ACK lines.
- **What changes on an action**:
  1. `make run` and connect to the paired WH-1000XM6.
  2. Trigger the change on the headset (physical button or Sony Sound Connect app) or click the control in XM6Control.
  3. Open the **Device** tab → click **Copy** on the **Protocol Log**.

## 2. Verify Frame Anatomy
- Outer frame: `3E <escaped body> 3C` (`3D 2C/2D/2E` unescapes to `3C/3D/3E`).
- Inner body: `[type: 0x0C=Table1, 0x0E=Table2, 0x01=ACK] [seq: 0|1] [len: 4B BE] [payload...] [checksum: sum & 0xFF]`.
- A `RET` is the GET opcode + 1 (`12`→`13`, Table 2 `36`→`37`). `NTFY` opcodes are listed in `MDRFrame.isNotification` (`Session/MDRReadBack.swift`); Table 2 uses `39`.
- Check the unverified entries and uncaptured SET forms in `AGENTS.md` before relying on a constant.

## 3. Add a New Command Safely
All paths are under `Sources/XM6Protocol/` unless noted.
1. Add domain types to `Domain/HeadsetModels.swift`.
2. In `Commands/MDRCommand.swift`, add the `MDRCommandID`/`MDRInquiredType` constants, `OutgoingCommand` case (`encodePayload`, `dataType`, `coalesceKey`) and `IncomingEvent` case.
3. Decode it in `Commands/MDRPayloadDecoder.swift`: `decode` for Table 1, `decodeTable2` for Table 2.
4. Apply the event and command in `HeadsetState.apply(_:)` (`Session/HeadsetStateUpdates.swift`) and map the SET to its GET in `readBack` (`Session/MDRReadBack.swift`).
5. If queried on connect or refresh, add it to `MDRSession.initialSyncCommands` and `HeadsetConnection.refreshAllState()` (`Sources/XM6AppCore/Connection/`).
6. Add unit tests with the captured hex bytes in `Tests/XM6ProtocolTests/`.
7. To probe a new GET, add it to `ProbeRequest.readOnlyCatalog`. `ProtocolProbe` refuses opcodes outside its allowlist; never add a SET opcode to it.
8. Run `make verify` and `make bundle`.
