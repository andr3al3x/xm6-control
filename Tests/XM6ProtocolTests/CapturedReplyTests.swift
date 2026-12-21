import Foundation
import Testing
import XM6Protocol

/// RET payloads are captures from a WH-1000XM6 (v3.1.5). SET and NTFY forms have not been captured.
@Suite("WH-1000XM6 captured wire contracts")
struct CapturedReplyTests {
    private func decode(_ bytes: [UInt8]) throws -> IncomingEvent {
        try MDRPayloadDecoder.decode(Data(bytes))
    }

    private let tenFlatBands = [UInt8](repeating: 0x06, count: 10)

    @Test("Speak-to-Chat is read with 00 as on and 01 as off")
    func speakToChatReply() throws {
        #expect(OutgoingCommand.getSpeakToChat.encodePayload() == Data([0xF6, 0x0C]))
        #expect(try decode([0xF7, 0x0C, 0x01, 0x01]) == .speakToChat(false))
        #expect(try decode([0xF7, 0x0C, 0x00, 0x01]) == .speakToChat(true))
        #expect(try decode([0xF9, 0x0C, 0x00, 0x01]) == .speakToChat(true))
    }

    @Test("Speak-to-Chat is set with 00 as on and 01 as off")
    func speakToChatSet() {
        #expect(OutgoingCommand.setSpeakToChat(true).encodePayload() == Data([0xF8, 0x0C, 0x00, 0x01]))
        #expect(OutgoingCommand.setSpeakToChat(false).encodePayload() == Data([0xF8, 0x0C, 0x01, 0x01]))
    }

    @Test("Pause when taken off is read with 00 as on and 01 as off")
    func pauseWhenTakenOffReply() throws {
        #expect(OutgoingCommand.getPauseWhenRemoved.encodePayload() == Data([0xF6, 0x01]))
        #expect(try decode([0xF7, 0x01, 0x00]) == .pauseWhenRemoved(true))
        #expect(try decode([0xF7, 0x01, 0x01]) == .pauseWhenRemoved(false))
        #expect(try decode([0xF9, 0x01, 0x00]) == .pauseWhenRemoved(true))
    }

    @Test("Pause when taken off is set with 00 as on and 01 as off")
    func pauseWhenTakenOffSet() {
        #expect(OutgoingCommand.setPauseWhenRemoved(true).encodePayload() == Data([0xF8, 0x01, 0x00]))
        #expect(OutgoingCommand.setPauseWhenRemoved(false).encodePayload() == Data([0xF8, 0x01, 0x01]))
    }

    @Test("Auto power off is read from the power parameter reply")
    func autoPowerOffReply() throws {
        #expect(OutgoingCommand.getAutoPowerOff.encodePayload() == Data([0x26, 0x05]))
        #expect(try decode([0x27, 0x05, 0x10, 0x00]) == .autoPowerOff(.offWhenRemoved))
        #expect(try decode([0x27, 0x05, 0x11, 0x00]) == .autoPowerOff(.doNotTurnOff))
        #expect(try decode([0x29, 0x05, 0x11, 0x00]) == .autoPowerOff(.doNotTurnOff))
    }

    @Test("Auto power off values the XM6 does not offer are unknown", arguments: [0x00, 0x01, 0x04] as [UInt8])
    func unofferedAutoPowerOffValueIsUnknown(value: UInt8) throws {
        #expect(try decode([0x27, 0x05, value, 0x00]) == .autoPowerOff(.unknown(value)))
    }

    @Test("The power status reply for subtype 05 is not an auto power off setting")
    func powerStatusSubtypeFiveIsUnhandled() throws {
        #expect(try decode([0x23, 0x05, 0x00]) == .unhandled(command: 0x23, payload: Data([0x23, 0x05, 0x00])))
    }

    @Test("Auto power off is set with a trailing 00")
    func autoPowerOffSet() {
        #expect(OutgoingCommand.setAutoPowerOff(.offWhenRemoved).encodePayload() == Data([0x28, 0x05, 0x10, 0x00]))
        #expect(OutgoingCommand.setAutoPowerOff(.doNotTurnOff).encodePayload() == Data([0x28, 0x05, 0x11, 0x00]))
    }

    @Test("A0 is the Manual slot and keeps its captured curve")
    func manualEqualizerReply() throws {
        let reply: [UInt8] = [0x57, 0x00, 0xA0, 0x0A, 0x07, 0x03, 0x06, 0x06, 0x0A, 0x08, 0x08, 0x09, 0x07, 0x0B]
        #expect(
            try decode(reply)
                == .equalizer(EqualizerState(preset: .manual, bands: [1, -3, 0, 0, 4, 2, 2, 3, 1, 5]))
        )
    }

    @Test("A1 is the Custom 1 slot")
    func customOneEqualizerReply() throws {
        #expect(
            try decode([0x57, 0x00, 0xA1, 0x0A] + tenFlatBands)
                == .equalizer(EqualizerState(preset: .custom1, bands: Array(repeating: 0, count: 10)))
        )
    }

    @Test("Each user EQ slot is selected by its own ID")
    func userSlotSelection() {
        #expect(OutgoingCommand.setEqualizerPreset(.manual).encodePayload() == Data([0x58, 0x00, 0xA0, 0x00]))
        #expect(OutgoingCommand.setEqualizerPreset(.custom1).encodePayload() == Data([0x58, 0x00, 0xA1, 0x00]))
        #expect(OutgoingCommand.setEqualizerPreset(.custom2).encodePayload() == Data([0x58, 0x00, 0xA2, 0x00]))
    }

    @Test("Battery is read from the captured reply")
    func batteryReply() throws {
        #expect(try decode([0x23, 0x00, 0x5B, 0x00]) == .battery(BatteryStatus(level: 91, isCharging: false)))
    }

    @Test("Opcode 25 is the battery notification")
    func batteryNotification() throws {
        #expect(try decode([0x25, 0x00, 0x5B, 0x01]) == .battery(BatteryStatus(level: 91, isCharging: true)))
    }

    @Test("Opcode 24 is not read as a battery notification")
    func opcode24IsUnhandled() throws {
        let payload = Data([0x24, 0x00, 0x5B, 0x00])
        #expect(try MDRPayloadDecoder.decode(payload) == .unhandled(command: 0x24, payload: payload))
    }

    @Test("An auto power off notification arriving before the ACK is not overwritten by the ACK")
    func autoPowerOffNotificationSurvivesAck() {
        var session = MDRSession()
        _ = session.enqueue([.setAutoPowerOff(.offWhenRemoved)])
        let notification = MDRFrame(dataType: .dataMdr, sequenceNumber: 0, payload: Data([0x29, 0x05, 0x11, 0x00]))
        _ = session.receive(notification.encode())
        _ = session.receive(MDRFrame.ack(forReceivedSequence: 0).encode())
        #expect(session.state.smartFeatures.autoPowerOff == .doNotTurnOff)
    }
}
