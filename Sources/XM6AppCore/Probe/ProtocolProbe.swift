import Foundation
import XM6Protocol

public struct ProbeTiming: Sendable {
    public let connectTimeoutNanoseconds: UInt64
    /// How long one transmission waits for its ACK and reply.
    public let replyTimeoutNanoseconds: UInt64

    public init(connectTimeoutNanoseconds: UInt64 = 6_000_000_000, replyTimeoutNanoseconds: UInt64 = 500_000_000) {
        self.connectTimeoutNanoseconds = connectTimeoutNanoseconds
        self.replyTimeoutNanoseconds = replyTimeoutNanoseconds
    }
}

/// One-shot read-only MDR V2 exchange: one GET at a time, its reply matched by table, command and subtype.
@MainActor
public final class ProtocolProbe {
    /// GET opcodes only. SETs must never be added: public sources report `0x24` as power off.
    private static let allowedOpcodes: Set<UInt8> = [0x00, 0x04, 0x06, 0x12, 0x22, 0x26, 0x36, 0x56, 0x66, 0xE6, 0xF6]
    private static let transmissionsPerRequest = 2

    private struct Pending {
        let request: ProbeRequest
        let sequence: UInt8
        var isAcked = false
        var reply: MDRFrame?
    }

    private let transport: BluetoothTransport
    private let timing: ProbeTiming
    private let log: (String) -> Void
    private var parser = MDRFrameParser()
    private var sequence: UInt8 = 0
    private var lastReceived: MDRFrame?
    private var pending: Pending?
    private var failure: String?

    public init(transport: BluetoothTransport, timing: ProbeTiming = ProbeTiming(), log: @escaping (String) -> Void) {
        self.transport = transport
        self.timing = timing
        self.log = log
    }

    /// Succeeds when the link held, everything was transmitted and at least one request was answered.
    public func run(_ requests: [ProbeRequest] = ProbeRequest.readOnlyCatalog) async -> Bool {
        let devices = transport.pairedDevices()
        guard let target = devices.first(where: \.isLikelyXM6) ?? devices.first(where: \.isLikelySonyHeadset) else {
            log("No paired Sony WH-1000XM6 found.")
            return false
        }
        log("Connecting to \(target.name) (\(target.address), btConnected=\(target.isConnected))...")

        transport.onDataReceived = { [weak self] in self?.receive($0) }
        transport.onDisconnected = { [weak self] reason in
            self?.failure = "Link lost: \(reason ?? "RFCOMM channel closed.")"
        }
        defer { transport.disconnect() }
        guard await connect(to: target) else { return false }
        log("Connected! Sending read-only GET probes...")

        var answered = 0
        for request in requests where failure == nil {
            if await exchange(request) {
                answered += 1
            }
        }
        // A reply to the last request may still be on its way.
        try? await Task.sleep(nanoseconds: timing.replyTimeoutNanoseconds)

        if let failure {
            log(failure)
            return false
        }
        guard answered > 0 else {
            log("No request was answered.")
            return false
        }
        log("Done. Disconnecting.")
        return true
    }

    private func connect(to device: BluetoothDeviceInfo) async -> Bool {
        let attempt = Task { try await transport.connect(to: device) }
        let deadline = Task {
            try? await Task.sleep(nanoseconds: timing.connectTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            attempt.cancel()
            transport.disconnect()
        }
        defer { deadline.cancel() }

        do {
            try await attempt.value
            if !attempt.isCancelled { return true }
            log("Connect timed out.")
        } catch {
            log(attempt.isCancelled ? "Connect timed out." : "Connect failed: \(error.localizedDescription)")
        }
        return false
    }

    private func exchange(_ request: ProbeRequest) async -> Bool {
        let label = request.label.padding(toLength: max(22, request.label.count), withPad: " ", startingAt: 0)
        let sent = "\(label)  TX\(Self.hex(request.dataType, request.payload))  ->  "
        guard let opcode = request.payload.first, Self.allowedOpcodes.contains(opcode) else {
            log(sent + "refused: not a read-only GET")
            return false
        }

        let wire = MDRFrame(dataType: request.dataType, sequenceNumber: sequence, payload: request.payload).encode()
        pending = Pending(request: request, sequence: sequence)
        // Advanced even without an ACK, so the next request is not dropped as a duplicate.
        defer {
            pending = nil
            sequence ^= 0x01
        }

        for transmission in 1...Self.transmissionsPerRequest {
            do {
                try transport.send(wire)
            } catch {
                failure = "TX error on \(request.label): \(error.localizedDescription)"
                return false
            }
            await waitForAckAndReply()
            if pending?.isAcked == true || pending?.reply != nil || failure != nil { break }
            if transmission < Self.transmissionsPerRequest {
                log("\(label)  no ACK, retransmitting")
            }
        }

        let isAcked = pending?.isAcked == true
        guard let reply = pending?.reply else {
            log(sent + "no response " + (isAcked ? "(ACKed, no reply)" : "(no ACK)"))
            return false
        }
        log(sent + "RX\(Self.hex(reply.dataType, reply.payload))" + (isAcked ? "" : "  (no ACK)"))
        return true
    }

    private func waitForAckAndReply() async {
        let deadline = ContinuousClock.now + .nanoseconds(timing.replyTimeoutNanoseconds)
        while pending?.isAcked != true || pending?.reply == nil, failure == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func receive(_ chunk: Data) {
        for result in parser.feed(chunk) {
            switch result {
            case .success(let frame): handle(frame)
            case .failure(let error): log("RX decode error: \(error.localizedDescription)")
            }
        }
    }

    private func handle(_ frame: MDRFrame) {
        if frame.dataType == .ack {
            if let current = pending, frame.sequenceNumber == current.sequence ^ 0x01 {
                pending?.isAcked = true
            }
            return
        }

        do {
            try transport.send(MDRFrame.ack(forReceivedSequence: frame.sequenceNumber).encode())
        } catch {
            log("TX error on ACK: \(error.localizedDescription)")
        }
        guard frame != lastReceived else { return }
        lastReceived = frame

        if let current = pending, current.reply == nil, current.request.isAnswered(by: frame) {
            pending?.reply = frame
        } else {
            log("unsolicited  RX\(Self.hex(frame.dataType, frame.payload))")
        }
    }

    private static func hex(_ dataType: MDRDataType, _ payload: Data) -> String {
        String(format: "[0x%02X %@]", dataType.rawValue, payload.hexString)
    }
}
