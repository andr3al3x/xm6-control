import Foundation

/// Sony MDR V2 frame data types.
public enum MDRDataType: UInt8, Equatable, Sendable {
    case ack = 0x01
    case dataMdr = 0x0C
    case dataCommon = 0x0D
    case dataMdrNo2 = 0x0E
}

/// Decoded Sony MDR V2 protocol frame.
public struct MDRFrame: Equatable, Sendable {
    public static let startMarker: UInt8 = 0x3E
    public static let escapeByte: UInt8 = 0x3D
    public static let endMarker: UInt8 = 0x3C

    public let dataType: MDRDataType
    public let sequenceNumber: UInt8
    public let payload: Data

    public init(dataType: MDRDataType, sequenceNumber: UInt8, payload: Data = Data()) {
        self.dataType = dataType
        self.sequenceNumber = sequenceNumber & 0x01
        self.payload = payload
    }

    /// Creates an ACK frame acknowledging receipt of `receivedSequence`.
    /// Sony MDR V2 ACKs carry the next expected alternating sequence bit (`1 - receivedSequence`).
    public static func ack(forReceivedSequence receivedSequence: UInt8) -> MDRFrame {
        MDRFrame(dataType: .ack, sequenceNumber: (receivedSequence ^ 0x01) & 0x01, payload: Data())
    }

    /// Encodes the frame into wire bytes:
    /// `[0x3E] ESCAPE([TYPE][SEQ][LEN:4B BE][PAYLOAD][CHECKSUM]) [0x3C]`
    public func encode() -> Data {
        var inner = Data(capacity: 6 + payload.count + 1)
        inner.append(dataType.rawValue)
        inner.append(sequenceNumber)

        var bigEndianLength = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &bigEndianLength) { bytes in
            inner.append(contentsOf: bytes)
        }
        inner.append(payload)

        let checksum = Self.computeChecksum(inner)
        inner.append(checksum)

        var wire = Data(capacity: inner.count + 8)
        wire.append(Self.startMarker)
        for byte in inner {
            switch byte {
            case Self.endMarker, Self.escapeByte, Self.startMarker:
                wire.append(Self.escapeByte)
                wire.append(byte - 0x10)
            default:
                wire.append(byte)
            }
        }
        wire.append(Self.endMarker)
        return wire
    }

    /// Decodes a single complete wire frame (including `0x3E` start and `0x3C` end markers).
    public static func decode(_ wire: Data) throws -> MDRFrame {
        guard wire.count >= 2 else {
            throw ProtocolError.frameTooShort(actual: wire.count)
        }
        guard wire.first == startMarker && wire.last == endMarker else {
            throw ProtocolError.invalidDelimiters
        }

        let inner = try unescape(wire.dropFirst().dropLast())

        // Minimum unescaped inner length: type(1) + seq(1) + len(4) + checksum(1) = 7
        guard inner.count >= 7, let receivedChecksum = inner.last else {
            throw ProtocolError.frameTooShort(actual: inner.count)
        }

        let bodyWithoutChecksum = inner.dropLast()
        let expectedChecksum = computeChecksum(bodyWithoutChecksum)
        guard receivedChecksum == expectedChecksum else {
            throw ProtocolError.checksumMismatch(expected: expectedChecksum, actual: receivedChecksum)
        }

        let rawType = inner[inner.startIndex]
        guard let dataType = MDRDataType(rawValue: rawType) else {
            throw ProtocolError.unknownDataType(rawType)
        }

        let seq = inner[inner.index(inner.startIndex, offsetBy: 1)]
        guard seq == 0 || seq == 1 else {
            throw ProtocolError.invalidSequenceNumber(seq)
        }

        let lenStart = inner.index(inner.startIndex, offsetBy: 2)
        let declaredLength = Int(
            (UInt32(inner[lenStart]) << 24)
                | (UInt32(inner[inner.index(lenStart, offsetBy: 1)]) << 16)
                | (UInt32(inner[inner.index(lenStart, offsetBy: 2)]) << 8)
                | UInt32(inner[inner.index(lenStart, offsetBy: 3)])
        )

        let payloadStart = inner.index(inner.startIndex, offsetBy: 6)
        let payloadEnd = inner.index(before: inner.endIndex)
        let payload = Data(inner[payloadStart..<payloadEnd])

        guard payload.count == declaredLength else {
            throw ProtocolError.lengthMismatch(declared: declaredLength, actual: payload.count)
        }

        return MDRFrame(dataType: dataType, sequenceNumber: seq, payload: payload)
    }

    private static func unescape(_ escapedBody: Data.SubSequence) throws -> Data {
        var inner = Data(capacity: escapedBody.count)
        var idx = escapedBody.startIndex
        while idx < escapedBody.endIndex {
            let byte = escapedBody[idx]
            if byte == escapeByte {
                let nextIdx = escapedBody.index(after: idx)
                guard nextIdx < escapedBody.endIndex else {
                    throw ProtocolError.invalidEscapeSequence(byte: byte)
                }
                let escapedVal = escapedBody[nextIdx]
                let unescaped = escapedVal &+ 0x10
                guard unescaped == endMarker || unescaped == escapeByte || unescaped == startMarker else {
                    throw ProtocolError.invalidEscapeSequence(byte: escapedVal)
                }
                inner.append(unescaped)
                idx = escapedBody.index(after: nextIdx)
            } else {
                inner.append(byte)
                idx = escapedBody.index(after: idx)
            }
        }
        return inner
    }

    public static func computeChecksum<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        var sum: UInt8 = 0
        for b in bytes {
            sum &+= b
        }
        return sum
    }
}

/// Incremental stream parser for RFCOMM byte chunks.
/// Handles arbitrary fragmentation, coalesced frames, resynchronization, and max-buffer bounds.
public struct MDRFrameParser: Sendable {
    public static let defaultMaxFrameBytes = 65_536

    private let maxFrameBytes: Int
    private var buffer = Data()
    private var inFrame = false

    public init(maxFrameBytes: Int = defaultMaxFrameBytes) {
        self.maxFrameBytes = max(maxFrameBytes, 16)
    }

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        inFrame = false
    }

    /// Feeds incoming bytes and returns all complete frames (or decode errors) discovered.
    public mutating func feed(_ chunk: Data) -> [Result<MDRFrame, ProtocolError>] {
        var results: [Result<MDRFrame, ProtocolError>] = []

        for byte in chunk {
            if byte == MDRFrame.startMarker {
                // Start of a new frame (resets any truncated previous frame)
                buffer.removeAll(keepingCapacity: true)
                buffer.append(byte)
                inFrame = true
            } else if inFrame {
                if buffer.count >= maxFrameBytes {
                    buffer.removeAll(keepingCapacity: true)
                    inFrame = false
                    results.append(.failure(.frameTooLarge(maxBytes: maxFrameBytes)))
                    continue
                }
                buffer.append(byte)
                if byte == MDRFrame.endMarker {
                    let wire = buffer
                    buffer.removeAll(keepingCapacity: true)
                    inFrame = false
                    do {
                        let frame = try MDRFrame.decode(wire)
                        results.append(.success(frame))
                    } catch let error as ProtocolError {
                        results.append(.failure(error))
                    } catch {
                        results.append(.failure(.invalidDelimiters))
                    }
                }
            }
        }

        return results
    }
}
