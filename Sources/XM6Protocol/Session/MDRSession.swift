import Foundation

/// Side effects produced by the pure `MDRSession` state machine.
public enum SessionEffect: Equatable, Sendable {
    case sendWireData(Data, description: String)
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
/// Contains zero I/O, timers, or platform dependencies.
public struct MDRSession: Sendable {
    public struct InFlightCommand: Equatable, Sendable {
        public let command: OutgoingCommand
        public let frame: MDRFrame
        public let wireData: Data
        public var retriesRemaining: Int
    }

    public private(set) var state: HeadsetState
    public private(set) var detectedNcAsmType: UInt8 = MDRInquiredType.ncAsmModeXM6
    public private(set) var txSequence: UInt8 = 0
    public private(set) var inFlight: InFlightCommand?
    public private(set) var pendingQueue: [OutgoingCommand] = []

    private var parser = MDRFrameParser()
    private let maxRetries: Int

    public init(initialState: HeadsetState = HeadsetState(), maxRetries: Int = 2) {
        self.state = initialState
        self.maxRetries = maxRetries
    }

    /// Standard initialization and telemetry sync sequence after RFCOMM opens.
    public static let initialSyncCommands: [OutgoingCommand] = [
        .getProtocolInfo,
        .getDeviceModelName,
        .getFirmwareVersion,
        .getAudioCodec,
        .getBattery,
        .getNoiseControl(inquiredType: MDRInquiredType.ncAsmModeXM6),
        .getEqualizer,
        .getDSEE,
        .getSpeakToChat,
        .getMultipoint,
        .getPauseWhenRemoved,
        .getAutoPowerOff,
    ]

    /// Resets framing, sequence counters, and queues on a fresh connection.
    public mutating func reset() {
        parser.reset()
        detectedNcAsmType = MDRInquiredType.ncAsmModeXM6
        txSequence = 0
        inFlight = nil
        pendingQueue.removeAll()
    }

    /// Enqueues one or more commands and immediately flushes if the channel is idle.
    public mutating func enqueue(_ commands: [OutgoingCommand]) -> [SessionEffect] {
        pendingQueue.append(contentsOf: commands)
        return flushNextIfIdle()
    }

    public mutating func enqueue(_ command: OutgoingCommand) -> [SessionEffect] {
        enqueue([command])
    }

    /// Feeds raw RFCOMM bytes into the parser, processes ACKs and incoming events,
    /// and returns all wire responses and state updates to execute.
    public mutating func receive(_ rawBytes: Data) -> [SessionEffect] {
        var effects: [SessionEffect] = []
        let parsedFrames = parser.feed(rawBytes)

        for result in parsedFrames {
            switch result {
            case .failure(let error):
                effects.append(.protocolError(error))
                effects.append(
                    .log(direction: .info, hex: rawBytes.hexString, summary: "Decode error: \(error.localizedDescription)"))

            case .success(let frame):
                effects.append(contentsOf: handleFrame(frame))
            }
        }

        return effects
    }

    /// Called by the outer transport/timer layer when an in-flight command's ACK timer expires.
    public mutating func handleAckTimeout() -> [SessionEffect] {
        guard var current = inFlight else { return [] }

        if current.retriesRemaining > 0 {
            current.retriesRemaining -= 1
            inFlight = current
            let summary = String(
                format: "Retry cmd 0x%02X (seq=%d, left=%d)", current.command.commandByte, current.frame.sequenceNumber,
                current.retriesRemaining)
            return [
                .log(direction: .tx, hex: current.wireData.hexString, summary: summary),
                .sendWireData(current.wireData, description: summary),
            ]
        } else {
            let timedOutCmd = current.command.commandByte
            inFlight = nil
            // Advance sequence bit anyway so subsequent commands aren't stuck if ACK was lost.
            txSequence = (txSequence ^ 0x01) & 0x01
            var effects: [SessionEffect] = [
                .protocolError(.ackTimeout(command: timedOutCmd)),
                .log(direction: .info, hex: "", summary: String(format: "ACK timeout for 0x%02X; advancing queue", timedOutCmd)),
            ]
            effects.append(contentsOf: flushNextIfIdle())
            return effects
        }
    }

    // MARK: - Internal State Machine

    private mutating func handleFrame(_ frame: MDRFrame) -> [SessionEffect] {
        var effects: [SessionEffect] = []

        if frame.dataType == .ack {
            effects.append(.log(direction: .rx, hex: frame.encode().hexString, summary: "ACK (nextSeq=\(frame.sequenceNumber))"))
            if let current = inFlight {
                let expectedNextSeq = (current.frame.sequenceNumber ^ 0x01) & 0x01
                if frame.sequenceNumber == expectedNextSeq {
                    txSequence = expectedNextSeq
                    inFlight = nil
                    effects.append(contentsOf: flushNextIfIdle())
                }
            }
            return effects
        }

        // Non-ACK frame: always reply with an explicit ACK carrying (1 - rxSeq).
        let ackFrame = MDRFrame.ack(forReceivedSequence: frame.sequenceNumber)
        let ackWire = ackFrame.encode()
        effects.append(.sendWireData(ackWire, description: "ACK (nextSeq=\(ackFrame.sequenceNumber))"))
        effects.append(.log(direction: .tx, hex: ackWire.hexString, summary: "ACK (nextSeq=\(ackFrame.sequenceNumber))"))

        do {
            let event = try MDRPayloadDecoder.decode(frame.payload)
            apply(event)
            effects.append(.log(direction: .rx, hex: frame.payload.hexString, summary: "\(event)"))
            effects.append(.receivedEvent(event))
        } catch let error as ProtocolError {
            effects.append(.protocolError(error))
            effects.append(
                .log(direction: .rx, hex: frame.payload.hexString, summary: "Payload error: \(error.localizedDescription)"))
        } catch {
            effects.append(.log(direction: .rx, hex: frame.payload.hexString, summary: "Unexpected decode error"))
        }

        return effects
    }

    private mutating func flushNextIfIdle() -> [SessionEffect] {
        guard inFlight == nil, !pendingQueue.isEmpty else { return [] }
        let nextCommand = pendingQueue.removeFirst()
        let payload = nextCommand.encodePayload()
        let frame = MDRFrame(dataType: .dataMdr, sequenceNumber: txSequence, payload: payload)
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
        ]
    }

    private mutating func apply(_ event: IncomingEvent) {
        switch event {
        case .protocolInfo(let version):
            state.protocolVersion = version
        case .deviceModelName(let name):
            if !name.isEmpty { state.deviceName = name }
        case .firmwareVersion(let version):
            if !version.isEmpty { state.firmwareVersion = version }
        case .supportFunctions:
            break
        case .audioCodec(let codec):
            state.audioCodec = codec
        case .battery(let battery):
            state.battery = battery
        case .noiseControl(let mode, let inquiredType):
            detectedNcAsmType = inquiredType
            state.noiseControl = mode
            if case .ambientSound(let level, let focus, let autoAmbient) = mode {
                state.lastAmbientLevel = level
                state.lastFocusOnVoice = focus
                state.lastAutoAmbient = autoAmbient
            }
        case .equalizer(let eq):
            state.equalizer = eq
        case .dseeExtreme(let enabled):
            state.smartFeatures.dseeExtremeEnabled = enabled
        case .speakToChat(let enabled):
            state.smartFeatures.speakToChatEnabled = enabled
        case .multipoint(let enabled):
            state.smartFeatures.multipointEnabled = enabled
        case .pauseWhenRemoved(let enabled):
            state.smartFeatures.pauseWhenTakenOff = enabled
        case .autoPowerOff(let mode):
            state.smartFeatures.autoPowerOff = mode
        case .unhandled:
            break
        }
    }
}

extension Data {
    public var hexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
