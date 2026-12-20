import Foundation

/// Side effects produced by the pure `MDRSession` state machine.
public enum SessionEffect: Equatable, Sendable {
    case sendWireData(Data, description: String)
    case startAckTimer
    case cancelAckTimer
    case handshakeCompleted
    case stateChanged
    case receivedEvent(IncomingEvent)
    case protocolError(ProtocolError)
    case log(direction: LogDirection, hex: String, summary: String)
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
    private struct InFlightCommand: Equatable, Sendable {
        let command: OutgoingCommand
        let frame: MDRFrame
        let wireData: Data
        var retriesRemaining: Int
    }

    public private(set) var confirmedState: HeadsetState
    public private(set) var detectedNcAsmFormat: NCASMFormat = .xm6
    public private(set) var hasCompletedHandshake: Bool = false

    private var txSequence: UInt8 = 0
    private var lastReceivedSequence: UInt8?
    private var inFlight: InFlightCommand?
    private var pendingQueue: [OutgoingCommand] = []
    private var parser = MDRFrameParser()
    private let maxRetries: Int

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
            Self.applyOptimistic(current.command, to: &effective)
        }
        for queued in pendingQueue {
            Self.applyOptimistic(queued, to: &effective)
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
            if let key = command.coalesceKey,
                let existingIndex = pendingQueue.firstIndex(where: { $0.coalesceKey == key })
            {
                pendingQueue[existingIndex] = command
            } else {
                pendingQueue.append(command)
            }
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
                summary: String(format: "Send failed for 0x%02X; rolling back pending state", failed.command.commandByte)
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
                current.command.commandByte,
                current.frame.sequenceNumber,
                current.retriesRemaining
            )
            return [
                .log(direction: .tx, hex: current.wireData.hexString, summary: summary),
                .sendWireData(current.wireData, description: summary),
                .startAckTimer,
            ]
        } else {
            let previousState = state
            let timedOutCmd = current.command.commandByte
            inFlight = nil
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
            effects.append(contentsOf: flushNextIfIdle())
            if state != previousState {
                effects.append(.stateChanged)
            }
            return effects
        }
    }

    // MARK: - Internal State Machine

    private mutating func handleFrame(_ frame: MDRFrame) -> [SessionEffect] {
        if frame.dataType == .ack {
            return handleAckFrame(frame)
        }

        var effects: [SessionEffect] = []

        // Always ACK non-ACK frames (including duplicates so the headset stops retransmitting).
        let ackFrame = MDRFrame.ack(forReceivedSequence: frame.sequenceNumber)
        let ackWire = ackFrame.encode()
        effects.append(.sendWireData(ackWire, description: "ACK (nextSeq=\(ackFrame.sequenceNumber))"))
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
            applyConfirmed(event)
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
        // Promote optimistic mutation to confirmed upon ACK (a subsequent NTFY will refine if needed).
        Self.applyOptimistic(current.command, to: &confirmedState)
        txSequence = expectedNextSeq
        inFlight = nil
        effects.append(.cancelAckTimer)
        effects.append(contentsOf: flushNextIfIdle())
        if state != previousState {
            effects.append(.stateChanged)
        }
        return effects
    }

    private mutating func flushNextIfIdle() -> [SessionEffect] {
        guard inFlight == nil, !pendingQueue.isEmpty else { return [] }
        let nextCommand = pendingQueue.removeFirst()
        let payload = nextCommand.encodePayload()
        let frame = MDRFrame(dataType: nextCommand.dataType, sequenceNumber: txSequence, payload: payload)
        let wire = frame.encode()

        inFlight = InFlightCommand(
            command: nextCommand,
            frame: frame,
            wireData: wire,
            retriesRemaining: maxRetries
        )

        let summary = String(format: "CMD 0x%02X (seq=%d, %dB)", nextCommand.commandByte, txSequence, payload.count)
        return [
            .log(direction: .tx, hex: wire.hexString, summary: summary),
            .sendWireData(wire, description: summary),
            .startAckTimer,
        ]
    }

    private mutating func applyConfirmed(_ event: IncomingEvent) {
        switch event {
        case .protocolInfo, .supportFunctions, .unhandled:
            break
        case .deviceModelName(let name):
            if !name.isEmpty { confirmedState.deviceName = name }
        case .firmwareVersion(let version):
            if !version.isEmpty { confirmedState.firmwareVersion = version }
        case .audioCodec(let codec):
            confirmedState.audioCodec = codec
        case .battery(let battery):
            confirmedState.battery = battery
        case .noiseControl(let mode, let format):
            detectedNcAsmFormat = format
            confirmedState.noiseControl = mode
            if case .ambientSound(let level, let focus, let autoAmbient) = mode {
                confirmedState.lastAmbientLevel = level
                confirmedState.lastFocusOnVoice = focus
                confirmedState.lastAutoAmbient = autoAmbient
            }
        case .equalizer(let eq):
            confirmedState.equalizer = eq
        case .dseeExtreme(let enabled):
            confirmedState.smartFeatures.dseeExtremeEnabled = enabled
        case .speakToChat(let enabled):
            confirmedState.smartFeatures.speakToChatEnabled = enabled
        case .multipoint(let enabled):
            confirmedState.smartFeatures.multipointEnabled = enabled
        case .connectedDevices(let devices):
            confirmedState.smartFeatures.connectedDevices = devices
        case .pauseWhenRemoved(let enabled):
            confirmedState.smartFeatures.pauseWhenTakenOff = enabled
        case .autoPowerOff(let mode):
            confirmedState.smartFeatures.autoPowerOff = mode
        }
    }

    private static func applyOptimistic(_ command: OutgoingCommand, to target: inout HeadsetState) {
        switch command {
        case .setNoiseControl(let mode, _):
            target.noiseControl = mode
            if case .ambientSound(let level, let focus, let autoAmbient) = mode {
                target.lastAmbientLevel = level
                target.lastFocusOnVoice = focus
                target.lastAutoAmbient = autoAmbient
            }
        case .setEqualizerPreset(let preset):
            var eq = target.equalizer ?? EqualizerState()
            eq.preset = preset
            target.equalizer = eq
        case .setEqualizerCustom(let preset, let bands):
            target.equalizer = EqualizerState(preset: preset, bands: bands)
        case .setDSEE(let enabled):
            target.smartFeatures.dseeExtremeEnabled = enabled
        case .setSpeakToChat(let enabled):
            target.smartFeatures.speakToChatEnabled = enabled
        case .setMultipoint(let enabled):
            target.smartFeatures.multipointEnabled = enabled
        case .setPauseWhenRemoved(let enabled):
            target.smartFeatures.pauseWhenTakenOff = enabled
        case .setAutoPowerOff(let mode):
            target.smartFeatures.autoPowerOff = mode
        case .getProtocolInfo, .getDeviceModelName, .getFirmwareVersion, .getSupportFunctions,
            .getAudioCodec, .getBattery, .getNoiseControl, .getEqualizer, .getDSEE,
            .getSpeakToChat, .getMultipoint, .getConnectedDevices, .getPauseWhenRemoved, .getAutoPowerOff, .powerOff:
            break
        }
    }
}

extension Data {
    public var hexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
