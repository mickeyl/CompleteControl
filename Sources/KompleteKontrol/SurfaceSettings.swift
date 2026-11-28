import Foundation

/// Device settings, independent from framebuffer rendering, LED palette intensity,
/// and the host's MIDI velocity/pressure mapping. Values are hardware percentages.
public enum KKSurfaceSetting: UInt8, Codable, CaseIterable, Sendable {
    case displayBrightness = 1
    case padSensitivity = 2

    /// nil means a continuous integer range; pad sensitivity is a four-step control.
    public var allowedValues: [Int]? { self == .padSensitivity ? [25, 50, 75, 100] : nil }
    public var defaultValue: Int? { self == .padSensitivity ? 75 : nil }

    func accepts(_ value: Int) -> Bool {
        (0...100).contains(value) && (allowedValues?.contains(value) ?? true)
    }
}

public struct KKSurfaceSettingState: Codable, Equatable, Sendable {
    public let setting: KKSurfaceSetting
    public let value: Int
    public let minimum: Int
    public let maximum: Int
    public let allowedValues: [Int]?
    public let defaultValue: Int?

    public init(setting: KKSurfaceSetting, value: Int, minimum: Int = 0, maximum: Int = 100) {
        self.setting = setting; self.value = value; self.minimum = minimum; self.maximum = maximum
        allowedValues = setting.allowedValues; defaultValue = setting.defaultValue
    }
}

/// Empty settings plus a reason means this device/firmware has no verified support.
/// A transport/read failure throws instead: it must never masquerade as unsupported.
public struct KKSurfaceSettings: Codable, Equatable, Sendable {
    public let settings: [KKSurfaceSettingState]
    public let unavailableReason: String?

    public init(settings: [KKSurfaceSettingState], unavailableReason: String? = nil) {
        self.settings = settings; self.unavailableReason = unavailableReason
    }
    public subscript(_ setting: KKSurfaceSetting) -> KKSurfaceSettingState? {
        settings.first { $0.setting == setting }
    }
}

public enum KKSurfaceSettingsError: Error, LocalizedError, Sendable {
    case disconnected
    case noResponse
    case invalidResponse
    case rejected(status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
            case .disconnected: "Device disconnected"
            case .noResponse: "No surface-settings response from ccd; check daemon version/connection"
            case .invalidResponse: "Invalid surface-settings response from ccd"
            case let .rejected(_, message): message
        }
    }
}

extension KompleteKontrolDaemonBinaryClient {
    /// Discover supported controls and read their current hardware values. No registration
    /// or ownership change is needed. Older daemons return an explicit request failure.
    public func surfaceSettings() throws -> KKSurfaceSettings {
        let snapshot = try settingsRequest(.surfaceSettings, payload: [], as: KKSurfaceSettings.self)
        guard Set(snapshot.settings.map(\.setting)).count == snapshot.settings.count,
              snapshot.settings.allSatisfy(Self.validSettingState),
              snapshot.settings.isEmpty || snapshot.unavailableReason == nil else {
            throw KKSurfaceSettingsError.invalidResponse
        }
        return snapshot
    }

    /// Set one control, preserving every other field in its feature report. Success means
    /// the daemon read back and verified the complete report, not just USB acceptance.
    @discardableResult
    public func setSurfaceSetting(_ setting: KKSurfaceSetting, value: Int) throws -> KKSurfaceSettingState {
        guard setting.accepts(value) else {
            throw KKSurfaceSettingsError.rejected(status: -1, message: "Setting outside supported values")
        }
        let state = try settingsRequest(.setSurfaceSetting, payload: [setting.rawValue, UInt8(value)], as: KKSurfaceSettingState.self)
        guard Self.validSettingState(state), state.setting == setting, state.value == value else {
            throw KKSurfaceSettingsError.invalidResponse
        }
        return state
    }

    private static func validSettingState(_ state: KKSurfaceSettingState) -> Bool {
        state.minimum == 0 && state.maximum == 100 && (0...100).contains(state.value) &&
            state.allowedValues == state.setting.allowedValues && state.defaultValue == state.setting.defaultValue
    }

    private func settingsRequest<T: Decodable>(_ type: KKDaemonBinaryMessageType, payload: [UInt8], as: T.Type) throws -> T {
        guard let response = request(type: type, payload: payload, timeoutUsec: 3_000_000) else {
            throw KKSurfaceSettingsError.noResponse
        }
        guard response.status == 0 else {
            throw KKSurfaceSettingsError.rejected(status: response.status, message: response.message)
        }
        guard let result = try? JSONDecoder().decode(T.self, from: Data(response.message.utf8)) else {
            throw KKSurfaceSettingsError.invalidResponse
        }
        return result
    }
}

/// Runs under the daemon's session-use lock, serialized with other settings requests.
/// No cached defaults are written: every change starts from a fresh hardware report.
enum KontrolSurfaceSettingsController {
    static func supportedSettings(_ session: any KontrolDeviceSession) -> [KKSurfaceSetting] {
        if session.productID == 0x1600 && session.firmwareVersion == 0x0146 {
            return [.displayBrightness, .padSensitivity]
        }
        if session.productID == 0x1620 && session.firmwareVersion == 0x0060 {
            return [.displayBrightness]
        }
        return []
    }

    static func unsupportedReason(_ session: any KontrolDeviceSession) -> String? {
        guard supportedSettings(session).isEmpty else { return nil }
        if session.deviceProfile.family == .maschineMK3 {
            return "Surface settings require verified MASCHINE MK3 firmware 1.4.6"
        }
        return "Surface settings not yet verified for this Komplete Kontrol MK2 model/firmware"
    }

    static func read(_ session: any KontrolDeviceSession) throws -> KKSurfaceSettings {
        if let reason = unsupportedReason(session) { return .init(settings: [], unavailableReason: reason) }
        let a = try report(session, id: 0xf8, count: 11)
        let b = try report(session, id: 0xf9, count: 11)
        guard a[8] == b[8], a[8] <= 100 else {
            throw failure("Unexpected surface-settings values; no writes performed")
        }
        var settings = [KKSurfaceSettingState(setting: .displayBrightness, value: Int(a[8]))]
        if supportedSettings(session).contains(.padSensitivity) {
            let d = try report(session, id: 0xd0, count: 33)
            guard d[7] <= 100 else { throw failure("Unexpected pad sensitivity value; no writes performed") }
            settings.append(.init(setting: .padSensitivity, value: Int(d[7])))
        }
        return .init(settings: settings)
    }

    static func set(_ session: any KontrolDeviceSession, setting: KKSurfaceSetting, value: Int) throws -> KKSurfaceSettingState {
        if let reason = unsupportedReason(session) { throw failure(reason) }
        guard supportedSettings(session).contains(setting) else { throw failure("Setting not supported on this device") }
        guard setting.accepts(value) else { throw failure("Setting outside supported values") }
        let brightness = setting == .displayBrightness
        let id: UInt8 = brightness ? 0xf8 : 0xd0
        let count = brightness ? 11 : 33
        let offset = brightness ? 8 : 7
        let original = try report(session, id: id, count: count)
        let peer = brightness ? try report(session, id: 0xf9, count: 11) : nil
        guard original[offset] <= 100, peer == nil || peer![8] == original[offset] else {
            throw failure("Unexpected surface-settings values; no writes performed")
        }
        var changed = original
        changed[offset] = UInt8(value)
        if changed != original {
            do {
                try write(session, id: id, bytes: changed)
                guard try report(session, id: id, count: count) == changed else {
                    throw failure("Setting readback mismatch")
                }
                if var expectedPeer = peer {
                    expectedPeer[8] = UInt8(value)
                    guard try report(session, id: 0xf9, count: 11) == expectedPeer else {
                        throw failure("Coupled display brightness readback mismatch")
                    }
                }
            } catch {
                // A short/failed SET may still have changed the device. Attempt rollback
                // and verify it; callers still get an error and must refresh their state.
                let restored: Bool
                do {
                    try write(session, id: id, bytes: original)
                    let ownRestored = try report(session, id: id, count: count) == original
                    let peerRestored = try peer.map { try report(session, id: 0xf9, count: 11) == $0 } ?? true
                    restored = ownRestored && peerRestored
                } catch { restored = false }
                throw failure("\(error.localizedDescription); \(restored ? "original setting restored" : "restore unconfirmed; re-read hardware")")
            }
        }
        return .init(setting: setting, value: value)
    }

    private static func report(_ session: any KontrolDeviceSession, id: UInt8, count: Int) throws -> [UInt8] {
        let read = session.getFeature(reportID: id, count: count)
        guard read.result.status == 0, read.bytes.count == count, read.bytes.first == id else {
            throw failure("Feature 0x\(String(id, radix: 16)) read failed or had an unexpected length/ID")
        }
        return read.bytes
    }
    private static func write(_ session: any KontrolDeviceSession, id: UInt8, bytes: [UInt8]) throws {
        let result = session.setFeature(reportID: id, bytes: bytes)
        guard result.status == 0, result.transferredBytes == bytes.count else {
            throw failure("Feature 0x\(String(id, radix: 16)) write failed")
        }
    }
    private static func failure(_ message: String) -> KKSurfaceSettingsError {
        .rejected(status: -3, message: message)
    }
}
