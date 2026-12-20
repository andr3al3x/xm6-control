import AppKit
import Foundation
import XM6AppCore
import XM6Protocol

/// Read-only Sony MDR V2 protocol probe runner invoked via `XM6Control --probe`
/// (reuses `XM6Control.app`'s signed bundle & Bluetooth permission; never sends SET commands).
@MainActor
enum ProtocolProbeRunner {
    static func runAndExit() async -> Never {
        setbuf(stdout, nil)
        let outputPath: String? = {
            let args = CommandLine.arguments
            if let idx = args.firstIndex(of: "--output"), idx + 1 < args.count {
                return args[idx + 1]
            }
            return nil
        }()
        var lines: [String] = []
        func log(_ message: String) {
            print(message)
            lines.append(message)
        }
        func finish(code: Int32) -> Never {
            if let outputPath {
                try? lines.joined(separator: "\n").appending("\n").write(toFile: outputPath, atomically: true, encoding: .utf8)
            }
            exit(code)
        }

        let transport = IOBluetoothRFCOMMTransport()
        let devices = transport.pairedDevices()
        guard let target = devices.first(where: { $0.isLikelyXM6 }) ?? devices.first(where: { $0.isLikelySonyHeadset }) else {
            log("No paired Sony WH-1000XM6 found.")
            finish(code: 1)
        }

        log("Connecting to \(target.name) (\(target.address), btConnected=\(target.isConnected))...")

        var parser = MDRFrameParser()
        var txSeq: UInt8 = 0
        var lastReceivedSeq: UInt8?
        var waitingForAck = false
        var responses: [(MDRDataType, Data)] = []

        transport.onDataReceived = { chunk in
            for result in parser.feed(chunk) {
                guard case .success(let frame) = result else { continue }
                if frame.dataType == .ack {
                    txSeq = frame.sequenceNumber
                    waitingForAck = false
                } else {
                    let ack = MDRFrame.ack(forReceivedSequence: frame.sequenceNumber).encode()
                    try? transport.send(ack)
                    if lastReceivedSeq != frame.sequenceNumber {
                        lastReceivedSeq = frame.sequenceNumber
                        responses.append((frame.dataType, frame.payload))
                    }
                }
            }
        }

        let connectTimeout = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            log("Connect timed out after 6s.")
            transport.disconnect()
            finish(code: 1)
        }

        do {
            try await transport.connect(to: target)
            connectTimeout.cancel()
        } catch {
            connectTimeout.cancel()
            log("Connect failed: \(error.localizedDescription)")
            finish(code: 1)
        }

        log("Connected! Sending read-only GET probes...")

        for probe in buildReadOnlyProbes() {
            responses.removeAll()
            let frame = MDRFrame(dataType: probe.dataType, sequenceNumber: txSeq, payload: probe.payload)
            waitingForAck = true
            do {
                try transport.send(frame.encode())
            } catch {
                log("[\(probe.label)] TX error: \(error.localizedDescription)")
                continue
            }

            let deadline = Date().addingTimeInterval(0.28)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 15_000_000)
                if !waitingForAck && !responses.isEmpty {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    break
                }
            }

            for (rxType, rxPayload) in responses {
                log(
                    String(
                        format: "%-22s  TX[0x%02X %@]  ->  RX[0x%02X %@]",
                        (probe.label as NSString).utf8String ?? "",
                        probe.dataType.rawValue,
                        probe.payload.hexString,
                        rxType.rawValue,
                        rxPayload.hexString
                    )
                )
            }
        }

        log("Done. Disconnecting.")
        transport.disconnect()
        finish(code: 0)
    }

    private struct ProbeRequest {
        let label: String
        let dataType: MDRDataType
        let payload: Data
    }

    private static func buildReadOnlyProbes() -> [ProbeRequest] {
        var list: [ProbeRequest] = [
            ProbeRequest(label: "T1 PROTOCOL_INFO", dataType: .dataMdr, payload: Data([0x00, 0x00])),
            ProbeRequest(label: "T1 MODEL_NAME", dataType: .dataMdr, payload: Data([0x04, 0x01])),
            ProbeRequest(label: "T1 FIRMWARE", dataType: .dataMdr, payload: Data([0x04, 0x02])),
            ProbeRequest(label: "T1 SUPPORT_FN", dataType: .dataMdr, payload: Data([0x06, 0x00])),
        ]

        // Table 1 SYSTEM_GET_PARAM (0xF6) subtypes 0x00..0x18
        for sub: UInt8 in 0x00...0x18 {
            list.append(
                ProbeRequest(label: String(format: "T1 SYS_GET 0x%02X", sub), dataType: .dataMdr, payload: Data([0xF6, sub])))
        }

        // Table 1 0xD6 / 0xC6 subtypes 0x00..0x0C
        for cmd: UInt8 in [0xD6, 0xC6] {
            for sub: UInt8 in 0x00...0x0C {
                list.append(
                    ProbeRequest(
                        label: String(format: "T1 0x%02X 0x%02X", cmd, sub), dataType: .dataMdr, payload: Data([cmd, sub]))
                )
            }
        }

        // Table 2 (dataMdrNo2 = 0x0E) support function & pairing/multipoint GETs
        list.append(ProbeRequest(label: "T2 SUPPORT_FN", dataType: .dataMdrNo2, payload: Data([0x06, 0x00])))
        for cmd: UInt8 in [0x36, 0x46, 0xF6] {
            for sub: UInt8 in 0x00...0x06 {
                list.append(
                    ProbeRequest(
                        label: String(format: "T2 0x%02X 0x%02X", cmd, sub),
                        dataType: .dataMdrNo2,
                        payload: Data([cmd, sub])
                    )
                )
            }
        }

        return list
    }
}
