import Darwin
import Foundation
import Testing
import KontrolUSB
import KontrolSimulatorCore
@testable import KompleteKontrol

@Suite("Verified hardware surface settings")
struct SurfaceSettingsTests {
    @Test("MK3 model mirrors coupled backlights, preserves other bytes, and keeps sensitivity separate")
    func settingsRoundTrip() throws {
        let device = Fixture()
        let initial = try KontrolSurfaceSettingsController.read(device)
        #expect(initial[.displayBrightness]?.value == 100)
        #expect(initial[.padSensitivity]?.value == 75)
        let original = device.reports
        let brightness = try KontrolSurfaceSettingsController.set(device, setting: .displayBrightness, value: 23)
        #expect(brightness.value == 23)
        #expect(device.reports[0xf8]?[8] == 23)
        #expect(device.reports[0xf9]?[8] == 23)
        #expect(device.reports[0xd0] == original[0xd0])
        let sensitivity = try KontrolSurfaceSettingsController.set(device, setting: .padSensitivity, value: 100)
        #expect(sensitivity.value == 100)
        var expected = try #require(original[0xd0]); expected[7] = 100
        #expect(device.reports[0xd0] == expected)
        #expect(device.reports[0xf8]?[8] == 23)
        #expect(device.writes == [0xf8, 0xd0])
    }

    @Test("Unsupported model/firmware, invalid values and malformed reports never write")
    func rejectUnsafeWrites() throws {
        let device = Fixture()
        device.firmwareVersion = 0x0147
        #expect(try KontrolSurfaceSettingsController.read(device).settings.isEmpty)
        #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.set(device, setting: .padSensitivity, value: 25) }
        device.firmwareVersion = 0x0146
        for value in [-1, 0, 24, 26, 99, 101, Int.max] {
            #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.set(device, setting: .padSensitivity, value: value) }
        }
        device.reports[0xd0]?.removeLast()
        #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.set(device, setting: .padSensitivity, value: 25) }
        device.reports[0xf8]?[0] = 0
        #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.read(device) }
        #expect(device.writes.isEmpty)
        device.productID = 0x1620
        #expect(try KontrolSurfaceSettingsController.read(device).unavailableReason?.contains("Komplete Kontrol") == true)
    }

    @Test("Partial SET and unrelated-byte readback corruption restore the full original report")
    func rollback() throws {
        for fault in [Fixture.Fault.shortWrite, .corruptReadback, .uncoupled] {
            let device = Fixture(); let originals = device.reports
            device.fault = fault
            #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.set(device, setting: .displayBrightness, value: 20) }
            #expect(device.reports == originals)
            #expect(device.writes.count == 2)
        }
    }

    @Test("A no-op does not write and divergent panel values are rejected")
    func noOpAndDivergence() throws {
        let device = Fixture()
        _ = try KontrolSurfaceSettingsController.set(device, setting: .padSensitivity, value: 75)
        #expect(device.writes.isEmpty)
        device.reports[0xf9]?[8] = 99
        #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.read(device) }
        #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.set(device, setting: .displayBrightness, value: 50) }
        #expect(device.writes.isEmpty)
    }

    @Test("Actual simulator session implements feature semantics below the device seam")
    func simulatorFeatures() throws {
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer { Darwin.close(fds[0]); Darwin.close(fds[1]) }
        let descriptor = SimulatorDeviceDefinition.definition(for: .maschineMK3).descriptor
        let session = SimulatorDeviceSession(fd: fds[0], descriptor: descriptor)
        #expect(try KontrolSurfaceSettingsController.read(session)[.padSensitivity]?.value == 75)
        _ = try KontrolSurfaceSettingsController.set(session, setting: .displayBrightness, value: 30)
        #expect(try KontrolSurfaceSettingsController.read(session)[.displayBrightness]?.value == 30)
    }

    @Test("S61 0.6.0 exposes brightness only and never reads/writes pad settings")
    func s61Brightness() throws {
        let device = Fixture(); device.productID = 0x1620; device.firmwareVersion = 0x0060
        let initial = try KontrolSurfaceSettingsController.read(device)
        #expect(initial.settings.map(\.setting) == [.displayBrightness])
        #expect(!device.reads.contains(0xd0))
        #expect(throws: KKSurfaceSettingsError.self) { try KontrolSurfaceSettingsController.set(device, setting: .padSensitivity, value: 50) }
        #expect(device.writes.isEmpty)
        _ = try KontrolSurfaceSettingsController.set(device, setting: .displayBrightness, value: 20)
        #expect(device.reports[0xf8]?[8] == 20 && device.reports[0xf9]?[8] == 20)
        #expect(device.writes == [0xf8])
        device.productID = 0x1610
        #expect(try KontrolSurfaceSettingsController.read(device).settings.isEmpty)
    }

    @Test("Binary dispatch rejects wrong channels and malformed requests before opening USB")
    func protocolValidation() throws {
        let hardware = KompleteKontrolLibUSBServer.DaemonHardware()
        for (channel, type, payload) in [
            (KKDaemonBinaryChannel.event, KKDaemonBinaryMessageType.surfaceSettings, [UInt8]()),
            (.control, .surfaceSettings, [1]), (.control, .setSurfaceSetting, []),
            (.control, .setSurfaceSetting, [1]), (.control, .setSurfaceSetting, [99, 1]),
            (.control, .setSurfaceSetting, [1, 101]), (.control, .setSurfaceSetting, [2, 0]),
            (.control, .setSurfaceSetting, [2, 51]), (.control, .setSurfaceSetting, [1, 50, 0])
        ] {
            let response = hardware.handleBinaryFrame(.init(channel: channel, type: type, sequence: 99, payload: payload), clientID: 9, channel: channel)
            #expect(response.sequence == 99)
            #expect(KKDaemonBinaryCodec.parseAckPayload(response.payload)?.status == -1)
        }
    }
}

private final class Fixture: KontrolDeviceSession {
    enum Fault { case shortWrite, corruptReadback, uncoupled }
    var fault: Fault?
    var writes: [UInt8] = []
    var reads: [UInt8] = []
    var reports: [UInt8: [UInt8]] = [
        0xf8: [0xf8, 0xe0, 1, 0x10, 1, 0x10, 0x60, 1, 100, 0x32, 0],
        0xf9: [0xf9, 0xe0, 1, 0x10, 1, 0x10, 0x60, 1, 100, 0x32, 0],
        0xd0: [0xd0, 2, 0, 0, 0x16, 100, 100, 75, 3, 1] + [UInt8](repeating: 0xff, count: 23)
    ]
    var productID: UInt16 = 0x1600
    var keyCount: UInt8 { 0 }
    var firmwareVersion: UInt16 = 0x0146
    var deviceProfile: KontrolDeviceProfile { .productID(productID)! }
    var isDeviceLost: Bool { false }
    var status: KontrolUSBResult { KontrolUSBResult() }
    var health: KontrolUSBResult { status }
    func getFeature(reportID: UInt8, count: Int) -> (result: KontrolUSBResult, bytes: [UInt8]) { reads.append(reportID); return (status, reports[reportID] ?? []) }
    func setFeature(reportID: UInt8, bytes: [UInt8]) -> KontrolUSBResult {
        writes.append(reportID); reports[reportID] = bytes
        let nextFault = fault; fault = nil
        if nextFault == .corruptReadback { reports[reportID]?[1] ^= 1 }
        if nextFault != .uncoupled && (reportID == 0xf8 || reportID == 0xf9) { reports[reportID == 0xf8 ? 0xf9 : 0xf8]?[8] = bytes[8] }
        var result = status; result.transferredBytes = UInt32(bytes.count - (nextFault == .shortWrite ? 1 : 0)); return result
    }
    func write(reportID: UInt8, payload: [UInt8]) -> KontrolUSBResult { status }
    func writeMK2DisplayBytes(screen: UInt8, x: UInt16, y: UInt16, width: UInt16, height: UInt16, pixels: [UInt8], timeoutMs: UInt32) -> KontrolUSBResult { status }
    func writeMK2DisplayPixels(screen: UInt8, x: UInt16, y: UInt16, width: UInt16, height: UInt16, pixels: [UInt16], timeoutMs: UInt32) -> KontrolUSBResult { status }
    func fillMK2Display(screen: UInt8, x: UInt16, y: UInt16, width: UInt16, height: UInt16, rgb565: UInt16, timeoutMs: UInt32) -> KontrolUSBResult { status }
    func read(maxBytes: Int, timeoutMs: UInt32) -> (result: KontrolUSBResult, bytes: [UInt8]) { (status, []) }
    func readMIDI(maxBytes: Int, timeoutMs: UInt32) -> (result: KontrolUSBResult, bytes: [UInt8]) { (status, []) }
    func startAsyncInput(_ sink: @escaping (UnsafePointer<UInt8>, UInt32) -> Void) -> Int32 { 0 }
    func startAsyncMIDI(_ sink: @escaping (UnsafePointer<UInt8>, UInt32) -> Void) -> Int32 { 0 }
    func pollFds() -> [KontrolUSBPollFd] { [] }
    func handleEvents(timeoutMs: Int) {}
    func cancelPendingOutput() -> Int32 { 0 }
    func close() {}
}

@Suite("Surface-settings client wire contract")
struct SurfaceSettingsClientTests {
    @Test("Typed clients encode requests and validate confirmed ACK values")
    func typedClient() throws {
        let snapshot = KKSurfaceSettings(settings: [.init(setting: .displayBrightness, value: 42)])
        try withServer(message: String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self), expectedType: .surfaceSettings, expectedPayload: []) { client in
            let actual = try client.surfaceSettings()
            #expect(actual == snapshot)
        }
        let state = KKSurfaceSettingState(setting: .padSensitivity, value: 25)
        try withServer(message: String(decoding: JSONEncoder().encode(state), as: UTF8.self), expectedType: .setSurfaceSetting, expectedPayload: [2, 25]) { client in
            let actual = try client.setSurfaceSetting(.padSensitivity, value: 25)
            #expect(actual == state)
        }
    }

    @Test("Input pushed before binary classification cannot poison a settings response")
    func legacyInputPrelude() throws {
        let snapshot = KKSurfaceSettings(settings: [.init(setting: .displayBrightness, value: 42)])
        let prelude = Array("in @123 01 00 00\nmidi @124 09 90 3c 7f\ndevice reconnected\n".utf8)
        try withServer(message: String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self), prelude: prelude,
                       expectedType: .surfaceSettings, expectedPayload: []) { client in
            let actual = try client.surfaceSettings()
            #expect(actual == snapshot)
        }
    }

    @Test("Corrupt headers fail promptly rather than spinning until the 3-second deadline")
    func corruptHeaderFailsPromptly() throws {
        try withServer(message: "{}", prelude: Array("broken protocol bytes".utf8), expectedType: .surfaceSettings, expectedPayload: []) { client in
            let start = Date()
            #expect(throws: KKSurfaceSettingsError.self) { try client.surfaceSettings() }
            #expect(Date().timeIntervalSince(start) < 1)
        }
    }

    @Test("Malformed success responses and daemon rejections remain distinguishable")
    func rejectedResponses() throws {
        for message in ["not json", "{\"settings\":[{\"setting\":1,\"value\":200,\"minimum\":0,\"maximum\":100}]}",
                        "{\"settings\":[{\"setting\":1,\"value\":50,\"minimum\":100,\"maximum\":0}]}"] {
            try withServer(message: message, expectedType: .surfaceSettings, expectedPayload: []) { client in
                #expect(throws: KKSurfaceSettingsError.self) { try client.surfaceSettings() }
            }
        }
        try withServer(message: "firmware unsupported", status: -3, expectedType: .surfaceSettings, expectedPayload: []) { client in
            do { _ = try client.surfaceSettings(); Issue.record("expected daemon rejection") }
            catch let KKSurfaceSettingsError.rejected(status, message) {
                #expect(status == -3); #expect(message == "firmware unsupported")
            }
        }
        let wrong = KKSurfaceSettingState(setting: .displayBrightness, value: 25)
        try withServer(message: String(decoding: JSONEncoder().encode(wrong), as: UTF8.self), expectedType: .setSurfaceSetting, expectedPayload: [2, 25]) { client in
            #expect(throws: KKSurfaceSettingsError.self) { try client.setSurfaceSetting(.padSensitivity, value: 25) }
        }
    }

    private func withServer(message: String, prelude: [UInt8] = [], status: Int32 = 0, expectedType: KKDaemonBinaryMessageType, expectedPayload: [UInt8], body: (KompleteKontrolDaemonBinaryClient) throws -> Void) throws {
        let path = "/tmp/cc-settings-\(UUID().uuidString.prefix(8)).sock"
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(listener >= 0)
        defer { Darwin.close(listener); unlink(path) }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        #expect(KompleteKontrolLibUSBServer.fillSunPath(&address, socketPath: path))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, KompleteKontrolLibUSBServer.sockaddrLength(for: path))
            }
        }
        #expect(bound == 0); #expect(listen(listener, 1) == 0)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer { done.signal() }
            let fd = accept(listener, nil, nil); guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            var buffer: [UInt8] = []
            while true {
                var chunk = [UInt8](repeating: 0, count: 1024)
                let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                guard count > 0 else { return }
                buffer += chunk.prefix(count)
                guard let frames = KKDaemonBinaryCodec.decodeFrames(from: &buffer), let request = frames.first else { continue }
                #expect(request.type == expectedType); #expect(request.payload == expectedPayload)
                let response = prelude + KKDaemonBinaryFrame(channel: .control, type: .ack, sequence: request.sequence,
                    payload: KKDaemonBinaryCodec.ackPayload(status: status, message: message)).encoded()
                _ = response.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                return
            }
        }
        let client = try #require(KompleteKontrolDaemonBinaryClient(channel: .control, socketPath: path))
        try body(client)
        #expect(done.wait(timeout: .now() + 2) == .success)
    }
}


@Suite("Control socket startup prelude")
struct ControlPreludeTests {
    @Test("Partial text, repeated text, partial magic and binary boundaries")
    func incrementalPrelude() {
        var buffer = Array("in @123 01".utf8)
        #expect(KKDaemonControlPrelude.consume(from: &buffer) == false)
        buffer += Array(" 02\nmidi @124 09 90 3c 7f\nKK".utf8)
        #expect(KKDaemonControlPrelude.consume(from: &buffer) == false)
        #expect(buffer == Array("KK".utf8))
        buffer += [0x32, 0]
        #expect(KKDaemonControlPrelude.consume(from: &buffer) == true)
        #expect(buffer == [0x4b, 0x4b, 0x32, 0])
    }

    @Test("Unknown and oversized preludes are rejected")
    func malformedPrelude() {
        var garbage = Array("unknown\n".utf8)
        #expect(KKDaemonControlPrelude.consume(from: &garbage) == nil)
        var longLine = Array("in @".utf8) + [UInt8](repeating: 0x30, count: 32_768)
        #expect(KKDaemonControlPrelude.consume(from: &longLine) == nil)
    }
}
