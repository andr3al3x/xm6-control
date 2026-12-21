import Foundation
import XM6Protocol

public struct ProbeRequest: Equatable, Sendable {
    public let label: String
    public let dataType: MDRDataType
    public let payload: Data

    public init(label: String, dataType: MDRDataType = .dataMdr, payload: Data) {
        self.label = label
        self.dataType = dataType
        self.payload = payload
    }

    private init(label: String, query: OutgoingCommand) {
        self.init(label: label, dataType: query.dataType, payload: query.encodePayload())
    }

    /// A RET is its GET's opcode plus one and echoes the subtype; a NTFY is neither.
    func isAnswered(by frame: MDRFrame) -> Bool {
        guard let opcode = payload.first else { return false }
        return frame.dataType == dataType
            && frame.payload.first == opcode &+ 1
            && frame.payload.dropFirst().first == payload.dropFirst().first
    }
}

extension ProbeRequest {
    public static let readOnlyCatalog: [ProbeRequest] = identity + disputed + systemSweep + table2

    private static let identity: [ProbeRequest] = [
        ProbeRequest(label: "T1 PROTOCOL_INFO", query: .getProtocolInfo),
        ProbeRequest(label: "T1 MODEL_NAME", query: .getDeviceModelName),
        ProbeRequest(label: "T1 FIRMWARE", query: .getFirmwareVersion),
        ProbeRequest(label: "T1 SUPPORT_FN", query: .getSupportFunctions),
    ]

    /// Settings with conflicting public descriptions.
    private static let disputed: [ProbeRequest] = [
        ProbeRequest(label: "T1 BATTERY", query: .getBattery),
        ProbeRequest(label: "T1 AUTO_OFF", query: .getAutoPowerOff),
        ProbeRequest(label: "T1 EQ", query: .getEqualizer),
        ProbeRequest(label: "T1 DSEE", query: .getDSEE),
    ]

    private static let systemSweep: [ProbeRequest] = (UInt8(0x00)...0x18).map {
        ProbeRequest(label: String(format: "T1 SYS_GET 0x%02X", $0), payload: Data([0xF6, $0]))
    }

    private static let table2: [ProbeRequest] =
        [ProbeRequest(label: "T2 SUPPORT_FN", dataType: .dataMdrNo2, payload: Data([0x06, 0x00]))]
        + [UInt8(0x36), 0xF6].flatMap { opcode in
            (UInt8(0x00)...0x06).map {
                ProbeRequest(
                    label: String(format: "T2 0x%02X 0x%02X", opcode, $0),
                    dataType: .dataMdrNo2,
                    payload: Data([opcode, $0])
                )
            }
        }
}
