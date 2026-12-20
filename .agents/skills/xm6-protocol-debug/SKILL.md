---
name: xm6-protocol-debug
description: >-
  Runbook for capturing, decoding, and extending Sony MDR V2 Bluetooth RFCOMM commands
  on live WH-1000XM6 hardware using XM6Control's built-in Protocol Log.
---

# XM6 Protocol Extension & Debugging Runbook

## 1. Capture Real Hardware Frames
1. Launch `open build/XM6Control.app` and connect to the paired WH-1000XM6.
2. Trigger the target state change on the headset (physical button or Sony Sound Connect app) or click the control in XM6Control.
3. Open the **Device** tab → click **Copy** on the **Protocol Log**.

## 2. Verify Frame Anatomy
- Outer frame: `3E <escaped body> 3C` (`3D 2C/2D/2E` unescapes to `3C/3D/3E`).
- Inner body: `[type: 0x0C=Table1, 0x01=ACK] [seq: 0|1] [len: 4B BE] [payload...] [checksum: sum & 0xFF]`.
- Always check whether the headset echoed a `RET` (`0xX3`/`0xX7`) or `NTFY` (`0xX4`/`0xX5`/`0xX9`) with updated bytes.

## 3. Add a New Command Safely
1. Add strict domain types to `Sources/XM6Protocol/Domain/HeadsetModels.swift`.
2. Add `MDRCommandID`, `MDRInquiredType`, `OutgoingCommand`, and `MDRPayloadDecoder` cases in `Sources/XM6Protocol/Commands/MDRCommand.swift`.
3. Update `MDRSession.apply(_:)` (and `initialSyncCommands` if queried on connect) in `Sources/XM6Protocol/Session/MDRSession.swift`.
4. Add unit tests with the real captured hex bytes in `Tests/XM6ProtocolTests/XM6ProtocolTests.swift`.
5. Run `swift test` and `./scripts/bundle.sh`.
