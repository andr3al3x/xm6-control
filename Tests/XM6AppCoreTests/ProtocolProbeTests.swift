import Foundation
import Testing
import XM6AppCore
import XM6Protocol

@Suite("Read-only protocol probe")
@MainActor
struct ProtocolProbeTests {
    private static let battery = ProbeRequest(label: "BATTERY", payload: Data([0x22, 0x00]))
    private static let equalizer = ProbeRequest(label: "EQ", payload: Data([0x56, 0x00]))
    private static let successLine = "Done. Disconnecting."

    private static func transport(
        onCommand: @escaping @MainActor (FakeBluetoothTransport, MDRFrame) -> Void
    ) -> FakeBluetoothTransport {
        let transport = FakeBluetoothTransport(devices: [
            BluetoothDeviceInfo(id: "xm6", name: "WH-1000XM6", address: "AA:BB:CC:DD:EE:FF", isConnected: true)
        ])
        transport.onSend = { [unowned transport] data in
            guard let frame = try? MDRFrame.decode(data), frame.dataType != .ack else { return }
            MainActor.assumeIsolated { onCommand(transport, frame) }
        }
        return transport
    }

    private static func acknowledge(_ transport: FakeBluetoothTransport, _ command: MDRFrame) {
        transport.simulateAck(forReceivedSequence: command.sequenceNumber)
    }

    private static func answer(_ transport: FakeBluetoothTransport, _ command: MDRFrame) {
        acknowledge(transport, command)
        let bytes = Array(command.payload)
        transport.simulateIncomingPayload(Data([bytes[0] + 1, bytes[1], 0x55]), dataType: command.dataType)
    }

    private static func run(
        _ requests: [ProbeRequest], over transport: FakeBluetoothTransport
    ) async -> (succeeded: Bool, lines: [String]) {
        var lines: [String] = []
        let timing = ProbeTiming(replyTimeoutNanoseconds: 20_000_000)
        let probe = ProtocolProbe(transport: transport, timing: timing) { lines.append($0) }
        let succeeded = await probe.run(requests)
        return (succeeded, lines)
    }

    private static func commands(sentOver transport: FakeBluetoothTransport) -> [MDRFrame] {
        transport.sentFrames.compactMap { try? MDRFrame.decode($0) }.filter { $0.dataType != .ack }
    }

    private static func line(_ label: String, in lines: [String]) -> String {
        lines.last { $0.hasPrefix(label) } ?? ""
    }

    @Test("A late reply is logged as unsolicited, not under the next query")
    func lateReplyIsNotLoggedUnderTheNextQuery() async {
        let transport = Self.transport { transport, command in
            if command.payload.first == 0x22 {
                Self.acknowledge(transport, command)
            } else {
                Self.acknowledge(transport, command)
                transport.simulateIncomingPayload(Data([0x23, 0x00, 0x55, 0x00]))
                transport.simulateIncomingPayload(Data([0x57, 0x00, 0xA0, 0x00]))
            }
        }

        let result = await Self.run([Self.battery, Self.equalizer], over: transport)

        #expect(Self.line("BATTERY", in: result.lines).hasSuffix("no response (ACKed, no reply)"))
        #expect(Self.line("EQ", in: result.lines).hasSuffix("->  RX[0x0C 57 00 A0 00]"))
        #expect(result.lines.contains("unsolicited  RX[0x0C 23 00 55 00]"))
    }

    @Test(
        "A frame that is not the RET for the query is logged as unsolicited",
        arguments: [
            (MDRDataType.dataMdr, [UInt8]([0x25, 0x00, 0x55])),
            (MDRDataType.dataMdr, [UInt8]([0x23, 0x05, 0x55])),
            (MDRDataType.dataMdrNo2, [UInt8]([0x23, 0x00, 0x55])),
        ])
    func unrelatedFrameIsUnsolicited(dataType: MDRDataType, payload: [UInt8]) async {
        let transport = Self.transport { transport, command in
            Self.acknowledge(transport, command)
            transport.simulateIncomingPayload(Data(payload), dataType: dataType)
        }

        let result = await Self.run([Self.battery], over: transport)

        #expect(Self.line("BATTERY", in: result.lines).contains("no response"))
        #expect(result.lines.contains { $0.hasPrefix("unsolicited") && $0.contains(Data(payload).hexString) })
    }

    @Test("A query without an ACK is retransmitted once, and the next one flips the sequence bit")
    func missingAckRetransmitsThenResyncs() async {
        let transport = Self.transport { transport, command in
            if command.payload.first == 0x56 {
                Self.answer(transport, command)
            }
        }

        let result = await Self.run([Self.battery, Self.equalizer], over: transport)

        #expect(Self.commands(sentOver: transport).map(\.sequenceNumber) == [0, 0, 1])
        #expect(Self.line("BATTERY", in: result.lines).hasSuffix("no response (no ACK)"))
        #expect(Self.line("EQ", in: result.lines).contains("RX[0x0C 57 00 55]"))
    }

    @Test("An answered run ends with the success line")
    func answeredRunSucceeds() async {
        let transport = Self.transport(onCommand: Self.answer)

        let result = await Self.run([Self.battery], over: transport)

        #expect(result.succeeded)
        #expect(result.lines.last == Self.successLine)
    }

    @Test("A run in which nothing is answered fails without the success line")
    func unansweredRunFails() async {
        let transport = Self.transport(onCommand: Self.acknowledge)

        let result = await Self.run([Self.battery], over: transport)

        #expect(!result.succeeded)
        #expect(!result.lines.contains(Self.successLine))
    }

    @Test("A link lost mid-run stops the run without the success line")
    func lostLinkFails() async {
        let transport = Self.transport { transport, command in
            Self.answer(transport, command)
            transport.simulateDisconnect(reason: "gone")
        }

        let result = await Self.run([Self.battery, Self.equalizer], over: transport)

        #expect(!result.succeeded)
        #expect(Self.commands(sentOver: transport).count == 1)
        #expect(result.lines.last == "Link lost: gone")
    }

    @Test("A non-GET opcode is refused and never sent", arguments: [0x24, 0x28, 0x58, 0x68, 0xE8, 0xF8, 0x38] as [UInt8])
    func setOpcodeIsRefused(opcode: UInt8) async {
        let transport = Self.transport(onCommand: Self.answer)
        let request = ProbeRequest(label: "SET", payload: Data([opcode, 0x01, 0x01]))

        let result = await Self.run([request], over: transport)

        #expect(transport.sentFrames.isEmpty)
        #expect(Self.line("SET", in: result.lines).hasSuffix("refused: not a read-only GET"))
    }

    @Test("The default probe sends only GETs, including each disputed form")
    func defaultCatalogIsReadOnly() async {
        let transport = Self.transport(onCommand: Self.answer)

        let result = await Self.run(ProbeRequest.readOnlyCatalog, over: transport)

        let payloads = Self.commands(sentOver: transport).map { Array($0.payload) }
        let getOpcodes: Set<UInt8> = [0x00, 0x04, 0x06, 0x12, 0x22, 0x26, 0x36, 0x56, 0x66, 0xE6, 0xF6]
        #expect(payloads.allSatisfy { getOpcodes.contains($0[0]) })
        #expect(payloads.first == [0x00, 0x00])
        for disputed: [UInt8] in [
            [0x22, 0x00], [0x26, 0x05], [0x56, 0x00],
            [0xF6, 0x01], [0xF6, 0x05], [0xF6, 0x0C], [0xF6, 0x0F], [0xE6, 0x01],
        ] {
            #expect(payloads.contains(disputed))
        }
        #expect(!payloads.contains([0x22, 0x05]))
        #expect(!payloads.contains([0x26, 0x04]))
        #expect(result.succeeded)
    }
}
