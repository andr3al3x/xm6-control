import Foundation

/// Side effects produced by the pure `MDRSession` state machine.
public enum SessionEffect: Equatable, Sendable {
    case sendWireData(Data, kind: OutgoingFrameKind, description: String)
    case startAckTimer
    case cancelAckTimer
    case handshakeCompleted
    /// Consecutive commands went unacknowledged with nothing valid received in between.
    case linkUnresponsive
    case stateChanged
    case receivedEvent(IncomingEvent)
    case protocolError(ProtocolError)
    case log(direction: LogDirection, hex: String, summary: String)
}

public enum OutgoingFrameKind: Equatable, Sendable {
    case ack
    case command
}

public enum LogDirection: String, Equatable, Sendable {
    case tx = "TX"
    case rx = "RX"
    case info = "INFO"
}

/// Pure Sony MDR V2 Stop-and-Wait ARQ session state machine.
/// Owns `HeadsetState` (confirmed state overlaid with pending user mutations),
/// emits explicit timer start/cancel effects, deduplicates retransmitted RX frames,
/// and coalesces queued continuous commands. Zero I/O or clocks.
public struct MDRSession: Sendable {
    private struct PendingCommand: Equatable, Sendable {
        let command: OutgoingCommand
        /// Ambient settings of an unsent Ambient SET that this ANC or Off SET replaced.
        var ambient: AmbientSettings?

        func apply(to state: inout HeadsetState) {
            state.apply(command)
            if let ambient {
                state.ambientSettings = ambient
            }
        }
    }

    private struct InFlightCommand: Equatable, Sendable {
        let pending: PendingCommand
        let frame: MDRFrame
        let wireData: Data
        var retriesRemaining: Int
        var isSuperseded = false
    }

    public private(set) var confirmedState: HeadsetState
    public private(set) var detectedNcAsmFormat: NCASMFormat = .xm6
    public private(set) var hasCompletedHandshake: Bool = false

    private var txSequence: UInt8 = 0
    private var lastReceivedSequence: UInt8?
    private var inFlight: InFlightCommand?
    private var pendingQueue: [PendingCommand] = []
    /// Kept until the headset's NTFY echoing it arrives, which may be after the next SET has been sent.
    private var lastAcknowledgedSet: PendingCommand?
    private var parser = MDRFrameParser()
    private let maxRetries: Int
    private var consecutiveTimeouts = 0
    private static let unresponsiveTimeoutCount = 2

    public init(initialState: HeadsetState = HeadsetState(), maxRetries: Int = 2) {
        self.confirmedState = initialState
        self.maxRetries = maxRetries
    }

    /// Effective headset state: confirmed state overlaid with any in-flight and queued user mutations.
    /// Unrelated incoming notifications (such as battery polls) update `confirmedState` without
    /// clobbering pending user mutations; timeouts or send failures automatically roll back.
    public var state: HeadsetState {
        var effective = confirmedState
        if let current = inFlight {
            current.pending.apply(to: &effective)
        }
        for queued in pendingQueue {
            queued.apply(to: &effective)
        }
        return effective
    }

    /// Standard initialization and telemetry sync sequence after RFCOMM opens.
    public static let initialSyncCommands: [OutgoingCommand] = [
        .getProtocolInfo,
        .getDeviceModelName,
        .getFirmwareVersion,
        .getAudioCodec,
        .getBattery,
        .getNoiseControl(format: .xm6),
        .getEqualizer,
        .getDSEE,
        .getSpeakToChat,
        .getMultipoint,
        .getConnectedDevices,
        .getPauseWhenRemoved,
        .getAutoPowerOff,
    ]

    /// Resets framing, state, handshake flag, sequence counters, and queues on a fresh connection.
    @discardableResult
    public mutating func reset() -> [SessionEffect] {
        let hadInFlight = inFlight != nil
        let hadState = confirmedState != HeadsetState() || !pendingQueue.isEmpty || hadInFlight
        parser.reset()
        confirmedState = HeadsetState()
        detectedNcAsmFormat = .xm6
        hasCompletedHandshake = false
        txSequence = 0
        lastReceivedSequence = nil
        inFlight = nil
        lastAcknowledgedSet = nil
        consecutiveTimeouts = 0
        pendingQueue.removeAll()

        var effects: [SessionEffect] = []
        if hadInFlight {
            effects.append(.cancelAckTimer)
        }
        if hadState {
            effects.append(.stateChanged)
        }
        return effects
    }

    /// Enqueues one or more commands (coalescing continuous mutations of the same category)
    /// and flushes the next command if the channel is idle.
    public mutating func enqueue(_ commands: [OutgoingCommand]) -> [SessionEffect] {
        let previousState = state
        for command in commands {
            append(command)
        }
        var effects = flushNextIfIdle()
        if state != previousState {
            effects.append(.stateChanged)
        }
        return effects
    }

    /// Feeds raw RFCOMM bytes into the parser, processes ACKs and incoming events,
    /// and returns all wire responses, timer actions, and state updates to execute.
    public mutating func receive(_ rawBytes: Data) -> [SessionEffect] {
        var effects: [SessionEffect] = []
        let parsedFrames = parser.feed(rawBytes)

        for result in parsedFrames {
            switch result {
            case .failure(let error):
                effects.append(.protocolError(error))
                effects.append(
                    .log(direction: .info, hex: rawBytes.hexString, summary: "Decode error: \(error.localizedDescription)")
                )

            case .success(let frame):
                effects.append(contentsOf: handleFrame(frame))
            }
        }

        return effects
    }

    /// Called by the outer transport layer when `transport.send` fails for the in-flight command.
    /// Rolls back the failed command's optimistic state and advances the queue.
    public mutating func handleSendFailure() -> [SessionEffect] {
        guard let failed = inFlight else { return [] }
        let previousState = state
        inFlight = nil
        var effects: [SessionEffect] = [
            .cancelAckTimer,
            .log(
                direction: .info,
                hex: "",
                summary: String(
                    format: "Send failed for 0x%02X; rolling back pending state", failed.pending.command.commandByte)
            ),
        ]
        effects.append(contentsOf: flushNextIfIdle())
        if state != previousState {
            effects.append(.stateChanged)
        }
        return effects
    }

    /// Called by the outer timer layer when the in-flight command's ACK timer expires.
    public mutating func handleAckTimeout() -> [SessionEffect] {
        guard var current = inFlight else { return [] }

        if current.retriesRemaining > 0 {
            current.retriesRemaining -= 1
            inFlight = current
            let summary = String(
                format: "Retry cmd 0x%02X (seq=%d, left=%d)",
                current.pending.command.commandByte,
                current.frame.sequenceNumber,
                current.retriesRemaining
            )
            return [
                .log(direction: .tx, hex: current.wireData.hexString, summary: summary),
                .sendWireData(current.wireData, kind: .command, description: summary),
                .startAckTimer,
            ]
        } else {
            let previousState = state
            let timedOutCmd = current.pending.command.commandByte
            inFlight = nil
            consecutiveTimeouts += 1
            // Advance sequence bit anyway so subsequent commands aren't stuck if ACK was lost.
            txSequence = (txSequence ^ 0x01) & 0x01
            var effects: [SessionEffect] = [
                .cancelAckTimer,
                .protocolError(.ackTimeout(command: timedOutCmd)),
                .log(
                    direction: .info,
                    hex: "",
                    summary: String(format: "ACK timeout for 0x%02X; rolling back & advancing queue", timedOutCmd)
                ),
            ]
            queueReadBack(for: current.pending.command)
            effects.append(contentsOf: flushNextIfIdle())
            if state != previousState {
                effects.append(.stateChanged)
            }
            // Last, so the caller may tear the session down without stale effects following.
            if consecutiveTimeouts == Self.unresponsiveTimeoutCount {
                consecutiveTimeouts = 0
                effects.append(.linkUnresponsive)
            }
            return effects
        }
    }

    // MARK: - Internal State Machine

    private mutating func handleFrame(_ frame: MDRFrame) -> [SessionEffect] {
        consecutiveTimeouts = 0
        if frame.dataType == .ack {
            return handleAckFrame(frame)
        }

        var effects: [SessionEffect] = []

        // Always ACK non-ACK frames (including duplicates so the headset stops retransmitting).
        let ackFrame = MDRFrame.ack(forReceivedSequence: frame.sequenceNumber)
        let ackWire = ackFrame.encode()
        effects.append(.sendWireData(ackWire, kind: .ack, description: "ACK (nextSeq=\(ackFrame.sequenceNumber))"))
        effects.append(.log(direction: .tx, hex: ackWire.hexString, summary: "ACK (nextSeq=\(ackFrame.sequenceNumber))"))

        if lastReceivedSequence == frame.sequenceNumber {
            effects.append(
                .log(
                    direction: .rx, hex: frame.payload.hexString,
                    summary: "Duplicate RX frame (seq=\(frame.sequenceNumber)) ignored"))
            return effects
        }
        lastReceivedSequence = frame.sequenceNumber

        guard frame.dataType == .dataMdr || frame.dataType == .dataMdrNo2 else {
            effects.append(
                .log(
                    direction: .rx,
                    hex: frame.payload.hexString,
                    summary: String(format: "Unhandled dataType 0x%02X (%dB)", frame.dataType.rawValue, frame.payload.count)
                )
            )
            return effects
        }

        let previousState = state
        do {
            let event =
                frame.dataType == .dataMdrNo2
                ? try MDRPayloadDecoder.decodeTable2(frame.payload)
                : try MDRPayloadDecoder.decode(frame.payload)
            let isEcho = frame.isNotification && isEchoOfLastAcknowledgedSet(event)
            applyConfirmed(event)
            if isEcho {
                lastAcknowledgedSet = nil
            } else if frame.isNotification, let query = event.readBack, query == inFlight?.pending.command.readBack {
                inFlight?.isSuperseded = true
            }
            effects.append(.log(direction: .rx, hex: frame.payload.hexString, summary: "\(event)"))
            effects.append(.receivedEvent(event))
            if !hasCompletedHandshake {
                hasCompletedHandshake = true
                effects.append(.handshakeCompleted)
            }
            if state != previousState {
                effects.append(.stateChanged)
            }
        } catch let error as ProtocolError {
            effects.append(.protocolError(error))
            effects.append(
                .log(direction: .rx, hex: frame.payload.hexString, summary: "Payload error: \(error.localizedDescription)")
            )
        } catch {
            effects.append(.log(direction: .rx, hex: frame.payload.hexString, summary: "Unexpected decode error"))
        }

        return effects
    }

    private mutating func handleAckFrame(_ frame: MDRFrame) -> [SessionEffect] {
        var effects: [SessionEffect] = [
            .log(direction: .rx, hex: frame.encode().hexString, summary: "ACK (nextSeq=\(frame.sequenceNumber))")
        ]
        guard let current = inFlight else { return effects }

        let expectedNextSeq = (current.frame.sequenceNumber ^ 0x01) & 0x01
        guard frame.sequenceNumber == expectedNextSeq else {
            return effects
        }

        let previousState = state
        // A NTFY received while the SET was in flight is newer than the value we sent.
        if !current.isSuperseded {
            current.pending.apply(to: &confirmedState)
        }
        if current.pending.command.readBack != nil {
            lastAcknowledgedSet = current.pending
        }
        txSequence = expectedNextSeq
        inFlight = nil
        effects.append(.cancelAckTimer)
        queueReadBack(for: current.pending.command)
        effects.append(contentsOf: flushNextIfIdle())
        if state != previousState {
            effects.append(.stateChanged)
        }
        return effects
    }

    /// True when the event reports the setting of the last acknowledged SET and changes nothing beyond it.
    private func isEchoOfLastAcknowledgedSet(_ event: IncomingEvent) -> Bool {
        guard let acknowledged = lastAcknowledgedSet, event.readBack == acknowledged.command.readBack else {
            return false
        }
        var reported = confirmedState
        reported.apply(event)
        var expected = reported
        acknowledged.apply(to: &expected)
        return expected == reported
    }

    /// Coalesced commands move to the back so dependent writes keep the order they were last issued in.
    private mutating func append(_ command: OutgoingCommand) {
        var pending = PendingCommand(command: command)
        if let key = command.coalesceKey {
            if case .setNoiseControl(let mode, _) = command, mode.ambientSettings == nil,
                let replaced = pendingQueue.first(where: { $0.command.coalesceKey == key })
            {
                pending.ambient = replaced.command.ambientSettings ?? replaced.ambient
            }
            pendingQueue.removeAll { $0.command.coalesceKey == key }
        } else if pendingQueue.contains(pending) {
            return
        }
        pendingQueue.append(pending)
    }

    /// Skipped while a newer SET of the same setting is queued, so a slider drag reads back once.
    private mutating func queueReadBack(for command: OutgoingCommand) {
        guard let query = command.readBack, !pendingQueue.contains(where: { $0.command.readBack == query }) else {
            return
        }
        append(query)
    }

    private mutating func flushNextIfIdle() -> [SessionEffect] {
        guard inFlight == nil, !pendingQueue.isEmpty else { return [] }
        let next = pendingQueue.removeFirst()
        let nextCommand = next.command
        let payload = nextCommand.encodePayload(ambient: next.ambient ?? confirmedState.ambientSettings)
        let frame = MDRFrame(dataType: nextCommand.dataType, sequenceNumber: txSequence, payload: payload)
        let wire = frame.encode()

        inFlight = InFlightCommand(
            pending: next,
            frame: frame,
            wireData: wire,
            retriesRemaining: maxRetries
        )

        let summary = String(format: "CMD 0x%02X (seq=%d, %dB)", nextCommand.commandByte, txSequence, payload.count)
        return [
            .log(direction: .tx, hex: wire.hexString, summary: summary),
            .sendWireData(wire, kind: .command, description: summary),
            .startAckTimer,
        ]
    }

    private mutating func applyConfirmed(_ event: IncomingEvent) {
        if case .noiseControl(_, let format, _) = event {
            detectedNcAsmFormat = format
        }
        confirmedState.apply(event)
    }
}

extension Data {
    public var hexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
