import Foundation
import Darwin
import IOKit
import IOKit.pwr_mgt
import KontrolUSB

public struct KKRGB: Equatable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let off = KKRGB(red: 0, green: 0, blue: 0)

    public static func hsv(_ h: Double, _ s: Double, _ v: Double) -> KKRGB {
        let c = v * s
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c
        let r: Double
        let g: Double
        let b: Double
        switch h {
            case ..<60:   (r, g, b) = (c, x, 0)
            case ..<120:  (r, g, b) = (x, c, 0)
            case ..<180:  (r, g, b) = (0, c, x)
            case ..<240:  (r, g, b) = (0, x, c)
            case ..<300:  (r, g, b) = (x, 0, c)
            default:      (r, g, b) = (c, 0, x)
        }
        return KKRGB(
            red: UInt8(((r + m) * 255).rounded()),
            green: UInt8(((g + m) * 255).rounded()),
            blue: UInt8(((b + m) * 255).rounded())
        )
    }
}

enum KKWrappedDelta {
    static func wrappedDelta(from old: Int, to new: Int, modulo: Int = 1024) -> Int {
        var delta = new - old
        let half = modulo / 2
        if delta > half {
            delta -= modulo
        } else if delta < -half {
            delta += modulo
        }
        return delta
    }
}

public struct KKUSBResult: Sendable, CustomStringConvertible {
    public var status: Int32
    public var opened: Bool
    public var pipeRef: UInt8
    public var endpointAddress: UInt8
    public var numEndpoints: UInt8
    public var transferredBytes: UInt32
    public var message: String

    public var succeeded: Bool { status == 0 }

    public var description: String {
        let hex = String(format: "0x%08x", UInt32(bitPattern: status))
        return "\(hex) opened=\(opened ? 1 : 0) pipe=\(pipeRef) ep=0x\(String(format: "%02x", endpointAddress)) endpoints=\(numEndpoints) transferred=\(transferredBytes) \(message)"
    }

    public init(status: Int32, opened: Bool = false, pipeRef: UInt8 = 0, endpointAddress: UInt8 = 0, numEndpoints: UInt8 = 0, transferredBytes: UInt32 = 0, message: String = "") {
        self.status = status
        self.opened = opened
        self.pipeRef = pipeRef
        self.endpointAddress = endpointAddress
        self.numEndpoints = numEndpoints
        self.transferredBytes = transferredBytes
        self.message = message
    }

    public init(_ result: KontrolUSBResult) {
        var copy = result
        let message = withUnsafeBytes(of: &copy.message) { raw in
            let cString = raw.bindMemory(to: CChar.self).baseAddress!
            return String(cString: cString)
        }
        self.init(
            status: result.status,
            opened: result.opened != 0,
            pipeRef: result.pipeRef,
            endpointAddress: result.endpointAddress,
            numEndpoints: result.numEndpoints,
            transferredBytes: result.transferredBytes,
            message: message
        )
    }
}

public struct KKMIDIEvent: Sendable, Equatable {
    public enum Kind: Sendable {
        case noteOn
        case noteOff
        case polyphonicPressure
        case controlChange
        case channelPressure
        case pitchBend
    }

    public let kind: Kind
    public let channel: UInt8
    public let data1: UInt8
    public let data2: UInt8
    public let receptionTimestamp: UInt64

    public init(kind: Kind, channel: UInt8, note: UInt8, velocity: UInt8, receptionTimestamp: UInt64 = 0) {
        self.kind = kind
        self.channel = channel
        self.data1 = note
        self.data2 = velocity
        self.receptionTimestamp = receptionTimestamp
    }

    public init(control: UInt8, value: UInt8, channel: UInt8, receptionTimestamp: UInt64 = 0) {
        self.kind = .controlChange
        self.channel = channel
        self.data1 = control
        self.data2 = value
        self.receptionTimestamp = receptionTimestamp
    }

    public init(polyphonicPressure pressure: UInt8, note: UInt8, channel: UInt8, receptionTimestamp: UInt64 = 0) {
        self.kind = .polyphonicPressure
        self.channel = channel
        self.data1 = note
        self.data2 = pressure
        self.receptionTimestamp = receptionTimestamp
    }

    public init(pitchBendLSB: UInt8, msb: UInt8, channel: UInt8, receptionTimestamp: UInt64 = 0) {
        self.kind = .pitchBend
        self.channel = channel
        self.data1 = pitchBendLSB
        self.data2 = msb
        self.receptionTimestamp = receptionTimestamp
    }

    public init(channelPressure pressure: UInt8, channel: UInt8, receptionTimestamp: UInt64 = 0) {
        self.kind = .channelPressure
        self.channel = channel
        self.data1 = pressure
        self.data2 = 0
        self.receptionTimestamp = receptionTimestamp
    }

    public var note: UInt8 { data1 }
    public var velocity: UInt8 { data2 }
    public var control: UInt8 { data1 }
    public var controlValue: UInt8 { data2 }
    public var pressure: UInt8 { kind == .polyphonicPressure ? data2 : data1 }
    public var pitchBendValue: Int { Int(data1) | (Int(data2) << 7) }
    public var pitchBendCentered: Int { pitchBendValue - 8192 }

    public var description: String {
        switch kind {
            case .noteOn:
                "note on ch \(channel + 1) note \(note) velocity \(velocity)"
            case .noteOff:
                "note off ch \(channel + 1) note \(note) velocity \(velocity)"
            case .polyphonicPressure:
                "poly pressure ch \(channel + 1) note \(note) pressure \(pressure)"
            case .controlChange:
                "cc ch \(channel + 1) \(control)=\(controlValue)"
            case .channelPressure:
                "channel pressure ch \(channel + 1) \(pressure)"
            case .pitchBend:
                "pitch bend ch \(channel + 1) \(pitchBendCentered)"
        }
    }
}

public enum KKTiming {
    public static var traceEnabled: Bool {
        #if KK_DEBUG
        let env = ProcessInfo.processInfo.environment
        return env["LOGLEVEL"]?.uppercased() == "TRACE"
            || env["KK_DAEMON_DEBUG"] == "1"
            || env["KK_USB_DEBUG"] == "1"
        #else
        return false
        #endif
    }

    public static func now() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    public static func msSince(_ start: UInt64) -> String {
        String(format: "%.3fms", Double(now() - start) / 1_000_000.0)
    }

    public static func short(_ payload: [UInt8]) -> String {
        payload.prefix(8).map(KKHex.byte).joined(separator: " ")
    }

    public static func clipped(_ text: String, limit: Int = 512) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + " ...[+\(text.count - limit) chars]"
    }
}

private enum KKBuildInfo {
    static let daemonVersionBase = "1.0"

    static func daemonVersion() -> String {
        "\(daemonVersionBase).\(KKGeneratedBuildInfo.revisionCount)"
    }

    static func gitRevisionSummary() -> (count: String, label: String, hash: String, dirtySuffix: String) {
        (
            KKGeneratedBuildInfo.revisionCount,
            KKGeneratedBuildInfo.revisionLabel,
            KKGeneratedBuildInfo.revisionHash,
            KKGeneratedBuildInfo.revisionDirtySuffix
        )
    }
}

enum DaemonUSBReadinessAction: Equatable {
    case pumpOnly
    case pumpAndReconnect
}

enum DaemonReactorScheduler {
    static func usbReadinessAction(flags: UInt16) -> DaemonUSBReadinessAction {
        // Normal libusb readiness is the input hot path. Health/reconnect work only belongs on error edges.
        let hasError = (flags & UInt16(EV_ERROR)) != 0 || (flags & UInt16(EV_EOF)) != 0
        return hasError ? .pumpAndReconnect : .pumpOnly
    }

    static func shouldInvalidateSessionOnSystemWake() -> Bool {
        true
    }
}

enum DaemonClientSessionRole {
    case outputHelper
    case inputPush
}

enum DaemonClientRegistrationPolicy {
    static func shouldRegister(role: DaemonClientSessionRole) -> Bool {
        switch role {
            case .outputHelper, .inputPush:
                return true
        }
    }

    static func shouldTrackHelperRegistration(role: DaemonClientSessionRole) -> Bool {
        role == .outputHelper
    }
}

struct DaemonIdleDiagnosticFlushDecision: Equatable {
    var writeDisplay: Bool
    var writeLightGuide: Bool
}

struct DaemonIdleDiagnosticFlushGate {
    var lastDisplayFlushAt: UInt64 = 0
    var minimumDisplayFlushIntervalNs: UInt64 = 50_000_000

    mutating func decide(
        now: UInt64,
        needsDisplay: Bool,
        needsLightGuide: Bool
    ) -> DaemonIdleDiagnosticFlushDecision {
        let displayDue = needsDisplay
            && (lastDisplayFlushAt == 0 || now &- lastDisplayFlushAt >= minimumDisplayFlushIntervalNs)
        if displayDue {
            lastDisplayFlushAt = now
        }
        return DaemonIdleDiagnosticFlushDecision(
            writeDisplay: displayDue,
            writeLightGuide: needsLightGuide
        )
    }

    mutating func reset() {
        lastDisplayFlushAt = 0
    }
}

enum DaemonClientCommandPump {
    static func processCompleteLines(
        buffer: inout [UInt8],
        clientID: Int,
        handle: (String, Int) -> String,
        handleBinary: (String, [UInt8], Int) -> String = { _, _, _ in "err binary unsupported" },
        writeResponse: (String) -> Void,
        pumpUSB: () -> Void
    ) {
        while let newline = buffer.firstIndex(of: 0x0a) {
            let lineBytes = buffer.prefix(upTo: newline)
            guard let line = String(bytes: lineBytes, encoding: .utf8) else {
                buffer.removeSubrange(...newline)
                writeResponse("err utf8")
                continue
            }
            let response: String
            if line.hasPrefix("mk2blitbin ") {
                let tokens = line.split(separator: " ").map(String.init)
                guard tokens.count >= 8, let byteCount = Int(tokens[7], radix: 16), byteCount >= 0 else {
                    buffer.removeSubrange(...newline)
                    writeResponse("err binary parse")
                    pumpUSB()
                    continue
                }
                let payloadStart = newline + 1
                let totalLength = payloadStart + byteCount
                guard buffer.count >= totalLength else { return }
                let payload = Array(buffer[payloadStart..<totalLength])
                buffer.removeSubrange(0..<totalLength)
                response = handleBinary(line, payload, clientID)
            } else {
                buffer.removeSubrange(...newline)
                response = handle(line, clientID)
            }
            writeResponse(response)
            pumpUSB()
        }
    }
}

private enum KKStderrLogLevel: String {
    case error = "ERROR"
    case info = "INFO"
    case debug = "DEBUG"
    case trace = "TRACE"
}

private enum KKStderrLog {
    private static let lock = NSLock()
    private static let queue = DispatchQueue(label: "media.vanille.kompletekontrol.log", qos: .background)
    private static let maxPending = 2_048
    private static let maxMessageLength = 2_048
    private static var pending = 0
    private static var dropped = 0
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    // Opened once and kept for the process lifetime: reopening per line (fopen+fclose)
    // under a burst of TRACE traffic made the background queue itself the bottleneck,
    // which back-dated each line's timestamp to whenever the queue finally got to it —
    // a real multi-second logging lag that read as a reactor stall during diagnosis.
    private static let logFile: UnsafeMutablePointer<FILE>? = {
        guard let path = ProcessInfo.processInfo.environment["KK_DAEMON_LOG_FILE"] else { return nil }
        return fopen(path, "a")
    }()

    // Flight recorder (KK_LOG_RING=<seconds>): formatted lines stay in an in-RAM ring
    // and reach stderr/logFile only on a flush — via SIGUSR1, or automatically when an
    // error-level line arrives. Keeps TRACE runs free of log I/O, so timing-sensitive
    // bugs stay reproducible while the recent history remains retrievable on demand.
    private static let ringSeconds: Double? = {
        guard let raw = ProcessInfo.processInfo.environment["KK_LOG_RING"],
              let seconds = Double(raw), seconds > 0 else { return nil }
        return seconds
    }()
    private static let ringCapacity = 65_536
    private static var ringLines: [(timestamp: Date, line: String)?] = []
    private static var ringWriteIndex = 0
    private static let ringSignalSource: DispatchSourceSignal? = {
        guard ringSeconds != nil else { return nil }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: queue)
        source.setEventHandler { flushRing(reason: "SIGUSR1") }
        source.resume()
        return source
    }()

    // Only ever called on `queue`, hence no locking around the ring state.
    private static func ringAppend(timestamp: Date, line: String) {
        if ringLines.count != ringCapacity {
            ringLines = Array(repeating: nil, count: ringCapacity)
        }
        ringLines[ringWriteIndex % ringCapacity] = (timestamp, line)
        ringWriteIndex += 1
    }

    // Only ever called on `queue`. Replays the buffered window (original timestamps)
    // to the regular destinations, then clears the ring so a subsequent flush never
    // repeats lines.
    private static func flushRing(reason: String) {
        guard let ringSeconds else { return }
        let cutoff = Date(timeIntervalSinceNow: -ringSeconds)
        let count = min(ringWriteIndex, ringCapacity)
        var lines: [String] = []
        lines.reserveCapacity(count)
        for index in (ringWriteIndex - count)..<ringWriteIndex {
            guard let entry = ringLines[index % ringCapacity], entry.timestamp >= cutoff else { continue }
            lines.append(entry.line)
        }
        ringLines = []
        ringWriteIndex = 0
        let timestamp = formatter.string(from: Date())
        let header = "timestamp=\(timestamp) group=log level=INFO message=ring flush reason=\(reason) lines=\(lines.count) keep=\(ringSeconds)s\n"
        fputs(header, stderr)
        for line in lines { fputs(line, stderr) }
        fflush(stderr)
        if let logFile {
            fputs(header, logFile)
            for line in lines { fputs(line, logFile) }
            fflush(logFile)
        }
    }

    static func write(group: String, level: KKStderrLogLevel, _ message: String) {
        lock.lock()
        guard pending < maxPending else {
            dropped += 1
            lock.unlock()
            return
        }
        pending += 1
        lock.unlock()

        queue.async {
            let droppedBefore: Int
            lock.lock()
            droppedBefore = dropped
            dropped = 0
            lock.unlock()

            var cleanMessage = message.replacingOccurrences(of: "\n", with: "\\n")
            if cleanMessage.count > maxMessageLength {
                cleanMessage = String(cleanMessage.prefix(maxMessageLength)) + " ...[truncated]"
            }
            if droppedBefore > 0 {
                cleanMessage = "droppedLogs=\(droppedBefore) " + cleanMessage
            }

            let now = Date()
            let timestamp = formatter.string(from: now)
            let line = "timestamp=\(timestamp) group=\(group) level=\(level.rawValue) message=\(cleanMessage)\n"
            if ringSeconds != nil {
                _ = ringSignalSource
                ringAppend(timestamp: now, line: line)
                if level == .error { flushRing(reason: "error") }
            } else {
                fputs(line, stderr)
                fflush(stderr)
                if let logFile {
                    fputs(line, logFile)
                    fflush(logFile)
                }
            }

            lock.lock()
            pending -= 1
            lock.unlock()
        }
    }
}

enum KKUSBMIDIParser {
    static func events(_ bytes: [UInt8], receptionTimestamp: UInt64 = 0) -> [KKMIDIEvent] {
        guard bytes.count >= 4 else { return [] }
        var events: [KKMIDIEvent] = []
        var offset = 0
        while offset + 3 < bytes.count {
            let status = bytes[offset + 1]
            let data1 = bytes[offset + 2]
            let data2 = bytes[offset + 3]
            let channel = status & 0x0f
            switch status & 0xf0 {
                case 0x90 where data2 > 0:
                    events.append(KKMIDIEvent(kind: .noteOn, channel: channel, note: data1, velocity: data2, receptionTimestamp: receptionTimestamp))
                case 0x90, 0x80:
                    events.append(KKMIDIEvent(kind: .noteOff, channel: channel, note: data1, velocity: data2, receptionTimestamp: receptionTimestamp))
                case 0xa0:
                    events.append(KKMIDIEvent(polyphonicPressure: data2, note: data1, channel: channel, receptionTimestamp: receptionTimestamp))
                case 0xb0:
                    events.append(KKMIDIEvent(control: data1, value: data2, channel: channel, receptionTimestamp: receptionTimestamp))
                case 0xd0:
                    events.append(KKMIDIEvent(channelPressure: data1, channel: channel, receptionTimestamp: receptionTimestamp))
                case 0xe0:
                    events.append(KKMIDIEvent(pitchBendLSB: data1, msb: data2, channel: channel, receptionTimestamp: receptionTimestamp))
                default:
                    break
            }
            offset += 4
        }
        return events
    }

    static func format(_ events: [KKMIDIEvent]) -> String {
        events.isEmpty ? "[]" : "[" + events.map(\.description).joined(separator: " | ") + "]"
    }
}

public enum KKDriverError: Error {
    case openFailed
}

public enum KompleteKontrolLibUSBServer {
    public static let daemonLabel = "media.vanille.kompletekontrol-libusb"
    /// Clients and the daemon default resolve through `KK_DAEMON_SOCKET`, so a
    /// user-level simulator daemon on a /tmp socket can coexist with the installed
    /// hardware daemon without sudo or reconfiguration.
    public static let defaultDaemonSocketPath =
        ProcessInfo.processInfo.environment["KK_DAEMON_SOCKET"] ?? "/var/run/kompletekontrol-libusb.sock"
    public static let daemonLogPath = "/tmp/media.vanille.kompletekontrol-libusb.foreground.log"
    public static let protocolVersion = 4
    public static var daemonVersion: String { KKBuildInfo.daemonVersion() }

    static var daemonProtocolMessage: String {
        "kk-daemon \(protocolVersion)"
    }

    static var daemonVersionMessage: String {
        let revision = KKBuildInfo.gitRevisionSummary()
        return "\(daemonProtocolMessage) version \(daemonVersion) git \(revision.hash)\(revision.dirtySuffix)"
    }

    public static func isCurrentProtocolMessage(_ message: String?) -> Bool {
        guard let message else { return false }
        return message == daemonProtocolMessage || message.hasPrefix("\(daemonProtocolMessage) ")
    }

    /// The lock lives beside the socket it guards (`…libusb.sock` → `…libusb.lock`),
    /// so per-socket daemons — hardware on /var/run, simulator on /tmp — cannot
    /// block each other and non-root simulator daemons stay out of /var/run.
    private static func daemonLockPath(for socketPath: String) -> String {
        socketPath.hasSuffix(".sock")
            ? String(socketPath.dropLast(5)) + ".lock"
            : socketPath + ".lock"
    }
    private static let daemonStartLock = NSLock()

    public static func daemonSocketPath(
        base socketPath: String = defaultDaemonSocketPath,
        channel: KKDaemonBinaryChannel
    ) -> String {
        switch channel {
            case .control: return socketPath
            case .event: return socketPath + ".events"
            case .display: return socketPath + ".display"
            case .automation: return socketPath + ".automation"
        }
    }

    private enum DaemonControlEvent: UInt8 {
        case systemSleep = 0x73
        case systemWake = 0x77
    }

    private enum IOPowerMessage {
        // Swift cannot import these IOMessage.h macros directly.
        static let canSystemSleep: UInt32 = 0xe0000270
        static let systemWillSleep: UInt32 = 0xe0000280
        static let systemWillNotSleep: UInt32 = 0xe0000290
        static let systemWillPowerOn: UInt32 = 0xe0000320
        static let systemHasPoweredOn: UInt32 = 0xe0000300
    }

    private struct LibUSBKqueueRegistration: Hashable {
        var fd: Int32
        var filter: Int16
    }

    private final class DaemonPowerObserver: @unchecked Sendable {
        private let controlWriteFD: Int32
        private let queue = DispatchQueue(label: "media.vanille.kompletekontrol.power")
        private var notifyPort: IONotificationPortRef?
        private var notifier: io_object_t = 0
        private var rootPort: io_connect_t = 0

        init(controlWriteFD: Int32) {
            self.controlWriteFD = controlWriteFD
        }

        func start() {
            var localNotifyPort: IONotificationPortRef?
            var localNotifier: io_object_t = 0
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let root = IORegisterForSystemPower(refcon, &localNotifyPort, Self.callback, &localNotifier)
            guard root != 0, let localNotifyPort else {
                daemonLog("power notifications unavailable", group: "power", level: .error)
                return
            }
            rootPort = root
            notifyPort = localNotifyPort
            notifier = localNotifier
            IONotificationPortSetDispatchQueue(localNotifyPort, queue)
            daemonLog("power notifications registered", group: "power")
        }

        deinit {
            if notifier != 0 {
                var localNotifier = notifier
                IODeregisterForSystemPower(&localNotifier)
            }
            if let notifyPort {
                IONotificationPortDestroy(notifyPort)
            }
            if rootPort != 0 {
                IOServiceClose(rootPort)
            }
        }

        private static let callback: IOServiceInterestCallback = { refcon, _, messageType, messageArgument in
            guard let refcon else { return }
            let observer = Unmanaged<DaemonPowerObserver>.fromOpaque(refcon).takeUnretainedValue()
            observer.handlePowerMessage(messageType, argument: messageArgument)
        }

        private func handlePowerMessage(_ messageType: UInt32, argument: UnsafeMutableRawPointer?) {
            let notificationID = argument.map { Int(bitPattern: $0) } ?? 0
            switch messageType {
                case IOPowerMessage.canSystemSleep:
                    daemonDebugLog("system can sleep", group: "power")
                    allowPowerChange(notificationID)
                case IOPowerMessage.systemWillSleep:
                    daemonLog("system will sleep; notifying hardware reactor", group: "power")
                    writeControlEvent(.systemSleep)
                    allowPowerChange(notificationID)
                case IOPowerMessage.systemWillNotSleep:
                    daemonDebugLog("system sleep cancelled", group: "power")
                case IOPowerMessage.systemWillPowerOn:
                    daemonDebugLog("system will power on", group: "power")
                case IOPowerMessage.systemHasPoweredOn:
                    daemonLog("system has powered on; notifying hardware reactor", group: "power")
                    writeControlEvent(.systemWake)
                default:
                    daemonTraceLog("power message type=0x\(String(messageType, radix: 16))", group: "power")
            }
        }

        private func allowPowerChange(_ notificationID: Int) {
            guard rootPort != 0 else { return }
            IOAllowPowerChange(rootPort, notificationID)
        }

        private func writeControlEvent(_ event: DaemonControlEvent) {
            var byte = event.rawValue
            withUnsafeBytes(of: &byte) { raw in
                _ = Darwin.write(controlWriteFD, raw.baseAddress, 1)
            }
        }
    }

    /// Parsed daemon command line. Internal so the option grammar has focused
    /// tests without spinning up a daemon.
    struct DaemonInvocation: Equatable {
        var socketPath: String
        var product: KontrolDeviceFamily?

        enum ParseOutcome: Equatable {
            case success(DaemonInvocation)
            case failure(String)
        }

        /// Parses the tokens after `--kk-libusb-daemon`: an optional positional
        /// socket path and an optional `--product <family>`. An invalid product
        /// is a hard error — silently opening another family's device would be
        /// worse than refusing to start.
        static func parse(argumentsAfterFlag tokens: [String]) -> ParseOutcome {
            var invocation = DaemonInvocation(socketPath: defaultDaemonSocketPath, product: nil)
            var index = 0
            while index < tokens.count {
                let token = tokens[index]
                if token == "--product" {
                    guard index + 1 < tokens.count else {
                        return .failure("--product requires a value (kontrol-mk2 | maschine-mk3)")
                    }
                    guard let family = KontrolDeviceFamily(cliToken: tokens[index + 1]) else {
                        return .failure("unknown --product '\(tokens[index + 1])' (kontrol-mk2 | maschine-mk3)")
                    }
                    invocation.product = family
                    index += 2
                } else if token.hasPrefix("-") {
                    return .failure("unknown daemon option '\(token)'")
                } else {
                    invocation.socketPath = token
                    index += 1
                }
            }
            return .success(invocation)
        }
    }

    public static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        let args = Array(arguments.dropFirst())
        if args.first == "--revision" {
            // The embedded build revision, one line: "<rev-list count><+ if dirty> <short hash>".
            // Lets `make daemon-preflight` compare the installed daemon against the
            // workspace without building a fresh binary just for a byte comparison.
            print("\(KKGeneratedBuildInfo.revisionLabel) \(KKGeneratedBuildInfo.revisionHash)")
            exit(0)
        }
        if args.first == "--kk-libusb-daemon" || args.first == "--libusb-daemon" {
            switch DaemonInvocation.parse(argumentsAfterFlag: Array(args.dropFirst())) {
                case let .success(invocation):
                    runDaemon(socketPath: invocation.socketPath, product: invocation.product)
                case let .failure(message):
                    fputs("ccd: \(message)\n", stderr)
                    exit(2)
            }
        }
        return false
    }

    private static func makeDaemonServerSocket(socketPath: String, mode: mode_t = 0o666) -> Int32? {
        let serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            daemonLog("socket() failed path=\(socketPath) errno=\(errno)")
            return nil
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard fillSunPath(&addr, socketPath: socketPath) else {
            daemonLog("socket path too long path=\(socketPath)")
            close(serverFD)
            return nil
        }

        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(serverFD, sockaddrPointer, sockaddrLength(for: socketPath))
            }
        }
        guard bindResult == 0 else {
            daemonLog("bind failed path=\(socketPath) errno=\(errno)")
            close(serverFD)
            return nil
        }
        chmod(socketPath, mode)
        guard listen(serverFD, 16) == 0 else {
            daemonLog("listen failed path=\(socketPath) errno=\(errno)")
            close(serverFD)
            return nil
        }
        _ = fcntl(serverFD, F_SETFL, O_NONBLOCK)
        return serverFD
    }

    public static func runDaemon(socketPath: String = defaultDaemonSocketPath, product: KontrolDeviceFamily? = nil) -> Never {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        daemonDebugLog("process start pid=\(getpid()) socket=\(socketPath) product=\(product?.rawValue ?? "any")", group: "daemon")
        daemonDebugLog("process scan begin", group: "daemon")
        let otherPIDs = runningDaemonPIDs(socketPath: socketPath).filter { $0 != getpid() }
        daemonDebugLog("process scan complete otherPIDs=\(otherPIDs.map(String.init).joined(separator: ","))", group: "daemon")
        if !otherPIDs.isEmpty {
            daemonLog("refusing to start: other daemon process already running pid=\(otherPIDs.map(String.init).joined(separator: ","))", level: .error)
            exit(6)
        }
        daemonDebugLog("socket probe begin path=\(socketPath)", group: "daemon")
        if daemonSocketIsReachable(socketPath: socketPath) {
            daemonLog("refusing to start: daemon socket already responds at \(socketPath)", level: .error)
            exit(6)
        }
        daemonDebugLog("socket probe complete", group: "daemon")
        daemonDebugLog("lock acquire begin path=\(daemonLockPath(for: socketPath))", group: "daemon")
        guard acquireDaemonLock(socketPath: socketPath) != nil else {
            daemonLog("refusing to start: another daemon holds \(daemonLockPath(for: socketPath))", level: .error)
            exit(6)
        }
        daemonDebugLog("lock acquire complete", group: "daemon")
        // Opt-in only, mirroring CCD_SIMULATE's shape: absent, the daemon never binds the
        // socket at all, so test-automation input injection adds zero exposure in production.
        let automationEnabled = ProcessInfo.processInfo.environment["CCD_ENABLE_AUTOMATION"] != nil
        var socketPaths: [KKDaemonBinaryChannel: String] = [
            .control: daemonSocketPath(base: socketPath, channel: .control),
            .event: daemonSocketPath(base: socketPath, channel: .event),
            .display: daemonSocketPath(base: socketPath, channel: .display),
        ]
        if automationEnabled {
            socketPaths[.automation] = daemonSocketPath(base: socketPath, channel: .automation)
        }
        for path in socketPaths.values {
            unlink(path)
        }
        let displayEncoding = MK2DisplayEncodingSelection.resolve()
        daemonLog("starting kqueue daemon control=\(socketPaths[.control] ?? socketPath) event=\(socketPaths[.event] ?? "-") display=\(socketPaths[.display] ?? "-") automation=\(socketPaths[.automation] ?? "-") product=\(product?.rawValue ?? "any") displayEncoding=\(displayEncoding.mode.rawValue)")
        if displayEncoding.fellBackToLegacy {
            daemonLog(
                "invalid \(MK2DisplayEncodingSelection.environmentKey)=\(displayEncoding.requestedValue ?? ""); using legacy",
                group: "mk2",
                level: .error
            )
        }

        var serverFDs: [Int32: KKDaemonBinaryChannel] = [:]
        var listenChannels: [KKDaemonBinaryChannel] = [.control, .event, .display]
        if automationEnabled {
            listenChannels.append(.automation)
        }
        for channel in listenChannels {
            guard let path = socketPaths[channel] else { continue }
            // Every enabled daemon channel must remain usable by unprivileged clients even
            // when ccd itself runs as a root-owned LaunchDaemon. Automation remains gated by
            // CCD_ENABLE_AUTOMATION; when that opt-in is absent, this socket is never created.
            guard let fd = makeDaemonServerSocket(socketPath: path, mode: 0o666) else {
                exit(channel == .control ? 1 : 4)
            }
            serverFDs[fd] = channel
        }
        daemonLog("listening control/event/display\(automationEnabled ? "/automation" : "")")

        let hardware = DaemonHardware(boundProduct: product)
        hardware.runStartupAnimationThenIdle()
        hardware.startAsyncTransfers()

        let kq = kqueue()
        guard kq >= 0 else {
            daemonLog("kqueue() failed errno=\(errno)")
            exit(5)
        }

        for signalNumber in [SIGINT, SIGTERM] {
            var signalKev = kevent(ident: UInt(signalNumber), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
            kevent(kq, &signalKev, 1, nil, 0, nil)
            daemonDebugLog("register signal \(signalNumber)", group: "reactor")
        }

        var controlPipe = [Int32](repeating: -1, count: 2)
        guard pipe(&controlPipe) == 0 else {
            daemonLog("control pipe failed errno=\(errno)")
            exit(5)
        }
        _ = fcntl(controlPipe[0], F_SETFL, O_NONBLOCK)
        _ = fcntl(controlPipe[1], F_SETFL, O_NONBLOCK)
        _ = fcntl(controlPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(controlPipe[1], F_SETFD, FD_CLOEXEC)

        for (serverFD, channel) in serverFDs {
            var serverKev = kevent(ident: UInt(serverFD), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
            kevent(kq, &serverKev, 1, nil, 0, nil)
            daemonDebugLog("register \(channel) server fd=\(serverFD) filter=\(EVFILT_READ)", group: "reactor")
        }

        var controlKev = kevent(ident: UInt(controlPipe[0]), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
        kevent(kq, &controlKev, 1, nil, 0, nil)
        daemonDebugLog("register control fd=\(controlPipe[0]) filter=\(EVFILT_READ)", group: "reactor")

        let powerObserver = DaemonPowerObserver(controlWriteFD: controlPipe[1])
        powerObserver.start()

        // Register libusb poll fds
        let initialUsbRegistrations = kqueueRegistrations(for: hardware.currentLibusbPollFds())
        var trackedUsbRegistrations = initialUsbRegistrations
        hardware.updateTrackedLibusbFds(Set(initialUsbRegistrations.map(\.fd)))
        for registration in initialUsbRegistrations {
            var kev = kevent(ident: UInt(registration.fd), filter: registration.filter, flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
            kevent(kq, &kev, 1, nil, 0, nil)
            daemonDebugLog("register libusb fd=\(registration.fd) filter=\(registration.filter)", group: "reactor")
        }
        daemonLog("tracking \(initialUsbRegistrations.count) libusb kqueue registrations")

        var clientBuffers: [Int32: [UInt8]] = [:]
        var clientIDs: [Int32: Int] = [:]
        var clientChannels: [Int32: KKDaemonBinaryChannel] = [:]
        var nextClientID = 0
        var events = Array<kevent>(repeating: kevent(ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: nil), count: 32)
        let reconnectTimerIdent = UInt.max - 42
        var reconnectTimerArmed = false

        func syncLibUSBRegistrations() {
            let currentRegistrations = kqueueRegistrations(for: hardware.currentLibusbPollFds())
            let toAdd = currentRegistrations.subtracting(trackedUsbRegistrations)
            let toRemove = trackedUsbRegistrations.subtracting(currentRegistrations)
            for registration in toAdd {
                var kev = kevent(ident: UInt(registration.fd), filter: registration.filter, flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
                kevent(kq, &kev, 1, nil, 0, nil)
                daemonDebugLog("register libusb fd=\(registration.fd) filter=\(registration.filter)", group: "reactor")
            }
            for registration in toRemove {
                var kev = kevent(ident: UInt(registration.fd), filter: registration.filter, flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
                kevent(kq, &kev, 1, nil, 0, nil)
                daemonDebugLog("unregister libusb fd=\(registration.fd) filter=\(registration.filter)", group: "reactor")
            }
            if currentRegistrations != trackedUsbRegistrations {
                daemonLog("tracking \(currentRegistrations.count) libusb kqueue registrations")
            }
            trackedUsbRegistrations = currentRegistrations
            hardware.updateTrackedLibusbFds(Set(currentRegistrations.map(\.fd)))
        }

        func cancelReconnectTimer() {
            guard reconnectTimerArmed else { return }
            var kev = kevent(ident: reconnectTimerIdent, filter: Int16(EVFILT_TIMER), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
            kevent(kq, &kev, 1, nil, 0, nil)
            reconnectTimerArmed = false
            daemonTraceLog("reconnect timer cancelled", group: "reactor")
        }

        func armReconnectTimer(afterNs delayNs: UInt64) {
            let clampedDelay = max(100_000_000, min(delayNs, UInt64(Int.max)))
            cancelReconnectTimer()
            var kev = kevent(
                ident: reconnectTimerIdent,
                filter: Int16(EVFILT_TIMER),
                flags: UInt16(EV_ADD | EV_ENABLE | EV_ONESHOT),
                fflags: UInt32(NOTE_NSECONDS),
                data: Int(clampedDelay),
                udata: nil
            )
            let status = kevent(kq, &kev, 1, nil, 0, nil)
            if status == 0 {
                reconnectTimerArmed = true
                daemonDebugLog("reconnect timer armed delayNs=\(clampedDelay)", group: "reactor")
            } else {
                daemonLog("reconnect timer arm failed errno=\(errno)", group: "reactor", level: .error)
            }
        }

        func scheduleReconnectIfNeeded() {
            guard let delay = hardware.reconnectDelayNs() else {
                cancelReconnectTimer()
                return
            }
            if !reconnectTimerArmed {
                armReconnectTimer(afterNs: delay)
            }
        }

        func runReconnect(reason: String, forceOpen: Bool) {
            daemonDebugLog("reconnect attempt reason=\(reason) force=\(forceOpen ? 1 : 0)", group: "reactor")
            let connected = hardware.maintainConnection(forceOpen: forceOpen)
            // maintainConnection may have closed the old session's fds and opened a new one.
            // BSD kqueue silently drops a fd's registrations when it's closed, and the OS is
            // very likely to hand the new session back the same fd numbers (routine fd reuse
            // after close). A plain diff against the stale trackedUsbRegistrations would then
            // see "no change" for those recycled numbers and skip re-issuing EV_ADD — the
            // kqueue never gets re-armed even though the daemon still thinks it's watching
            // that fd, so surface/MIDI input goes silently dead after a real unplug/replug.
            // Forgetting everything tracked here forces every current fd to be re-added
            // unconditionally, regardless of whether its number happens to be a repeat.
            trackedUsbRegistrations = []
            syncLibUSBRegistrations()
            if connected {
                cancelReconnectTimer()
            } else {
                scheduleReconnectIfNeeded()
            }
        }

        func drainControlEvents() -> [DaemonControlEvent] {
            var result: [DaemonControlEvent] = []
            var buffer = [UInt8](repeating: 0, count: 32)
            let bufferCount = buffer.count
            while true {
                let count = buffer.withUnsafeMutableBytes { raw in
                    Darwin.read(controlPipe[0], raw.baseAddress, bufferCount)
                }
                if count > 0 {
                    for byte in buffer.prefix(count) {
                        if let event = DaemonControlEvent(rawValue: byte) {
                            result.append(event)
                        }
                    }
                    continue
                }
                if count < 0 && errno != EAGAIN && errno != EWOULDBLOCK {
                    daemonLog("control pipe read failed errno=\(errno)", group: "reactor", level: .error)
                }
                break
            }
            return result
        }

        scheduleReconnectIfNeeded()

        while true {
            let nReady = events.withUnsafeMutableBufferPointer { buf -> Int32 in
                kevent(kq, nil, 0, buf.baseAddress, Int32(buf.count), nil)
            }

            if nReady < 0 {
                if errno != EINTR {
                    daemonLog("kevent wait failed errno=\(errno)")
                }
                continue
            }
            daemonTraceLog("kevent ready count=\(nReady)", group: "reactor")

            for i in 0..<Int(nReady) {
                let event = events[i]
                daemonTraceLog("event ident=\(event.ident) filter=\(event.filter) flags=\(event.flags) fflags=\(event.fflags) data=\(event.data)", group: "reactor")

                if event.filter == Int16(EVFILT_SIGNAL) {
                    daemonLog("signal \(event.ident) received; shutting down", group: "daemon")
                    hardware.shutdown()
                    for fd in clientIDs.keys {
                        close(fd)
                    }
                    close(controlPipe[0])
                    close(controlPipe[1])
                    for fd in serverFDs.keys {
                        close(fd)
                    }
                    close(kq)
                    for path in socketPaths.values {
                        unlink(path)
                    }
                    exit(0)
                }

                if event.filter == Int16(EVFILT_TIMER), event.ident == reconnectTimerIdent {
                    reconnectTimerArmed = false
                    runReconnect(reason: "timer", forceOpen: true)
                    continue
                }

                guard event.ident <= UInt(Int32.max) else {
                    daemonLog("unexpected kqueue ident=\(event.ident) filter=\(event.filter)", group: "reactor", level: .error)
                    continue
                }
                let fd = Int32(event.ident)

                if let channel = serverFDs[fd] {
                    daemonTraceLog("\(channel) server fd ready", group: "reactor")
                    let clientFD = accept(fd, nil, nil)
                    if clientFD >= 0 {
                        nextClientID += 1
                        _ = fcntl(clientFD, F_SETFL, O_NONBLOCK)
                        clientIDs[clientFD] = nextClientID
                        clientChannels[clientFD] = channel
                        clientBuffers[clientFD] = []
                        hardware.addClient(fd: clientFD, clientID: nextClientID, channel: channel)
                        var kev = kevent(ident: UInt(clientFD), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
                        kevent(kq, &kev, 1, nil, 0, nil)
                        daemonLog("client \(nextClientID) connected channel=\(channel)")
                    }
                } else if fd == controlPipe[0] {
                    for controlEvent in drainControlEvents() {
                        switch controlEvent {
                            case .systemSleep:
                                daemonDebugLog("reactor received system sleep", group: "reactor")
                                cancelReconnectTimer()
                                hardware.prepareForSystemSleep()
                                syncLibUSBRegistrations()
                            case .systemWake:
                                daemonDebugLog("reactor received system wake", group: "reactor")
                                hardware.noteSystemWake()
                                syncLibUSBRegistrations()
                                armReconnectTimer(afterNs: 750_000_000)
                        }
                    }
                } else if hardware.isLibusbFd(fd) {
                    let action = DaemonReactorScheduler.usbReadinessAction(flags: event.flags)
                    daemonDebugLog("libusb fd ready fd=\(fd) filter=\(event.filter) action=\(action)", group: "reactor")
                    hardware.handleUsbEvents(timeoutMs: 0)
                    if action == .pumpAndReconnect {
                        runReconnect(reason: "libusb-fd-error", forceOpen: true)
                    } else if hardware.sessionDeviceLost() {
                        runReconnect(reason: "device-lost", forceOpen: true)
                    } else {
                        syncLibUSBRegistrations()
                    }
                } else if clientIDs[fd] != nil {
                    let cid = clientIDs[fd]!
                    let channel = clientChannels[fd] ?? .control
                    daemonTraceLog("client fd ready client=\(cid) fd=\(fd)", group: "client")
                    let shouldClose = processClientCommands(fd, clientID: cid, channel: channel, hardware: hardware, buffer: &clientBuffers[fd, default: []])
                    syncLibUSBRegistrations()
                    if shouldClose {
                        hardware.removeClient(clientID: cid)
                        hardware.disconnect(clientID: cid)
                        var kev = kevent(ident: UInt(fd), filter: Int16(EVFILT_READ), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
                        kevent(kq, &kev, 1, nil, 0, nil)
                        close(fd)
                        clientIDs.removeValue(forKey: fd)
                        clientChannels.removeValue(forKey: fd)
                        clientBuffers.removeValue(forKey: fd)
                        daemonLog("client \(cid) disconnected")
                    }
                    // A register may have evicted the previous session; its notices are
                    // already written, so tear the connections down here.
                    for evictedFD in hardware.drainPendingEvictionFDs() {
                        var kev = kevent(ident: UInt(evictedFD), filter: Int16(EVFILT_READ), flags: UInt16(EV_DELETE), fflags: 0, data: 0, udata: nil)
                        kevent(kq, &kev, 1, nil, 0, nil)
                        close(evictedFD)
                        if let evictedID = clientIDs.removeValue(forKey: evictedFD) {
                            clientChannels.removeValue(forKey: evictedFD)
                            clientBuffers.removeValue(forKey: evictedFD)
                            daemonLog("client \(evictedID) connection closed after eviction")
                        }
                    }
                }
            }
            scheduleReconnectIfNeeded()
            _ = powerObserver
        }
    }

    private static func kqueueRegistrations(for pollFds: [KontrolUSBPollFd]) -> Set<LibUSBKqueueRegistration> {
        var registrations = Set<LibUSBKqueueRegistration>()
        for pollFd in pollFds {
            var added = false
            if (pollFd.events & UInt16(POLLIN)) != 0 {
                registrations.insert(LibUSBKqueueRegistration(fd: pollFd.fd, filter: Int16(EVFILT_READ)))
                added = true
            }
            if (pollFd.events & UInt16(POLLOUT)) != 0 {
                registrations.insert(LibUSBKqueueRegistration(fd: pollFd.fd, filter: Int16(EVFILT_WRITE)))
                added = true
            }
            if !added {
                registrations.insert(LibUSBKqueueRegistration(fd: pollFd.fd, filter: Int16(EVFILT_READ)))
            }
        }
        return registrations
    }

    private static func processClientCommands(
        _ fd: Int32,
        clientID: Int,
        channel: KKDaemonBinaryChannel,
        hardware: DaemonHardware,
        buffer: inout [UInt8]
    ) -> Bool {
        var scratch = [UInt8](repeating: 0, count: 64 * 1024)
        let scratchCount = scratch.count
        let count = scratch.withUnsafeMutableBytes { raw in
            Darwin.read(fd, raw.baseAddress!, scratchCount)
        }
        if count <= 0 {
            return true
        }
        buffer.append(contentsOf: scratch.prefix(count))

        // The automation channel is always the text REPL — never binary-sniffed like .control,
        // and never always-binary like .event/.display.
        let isBinaryConnection = channel == .automation
            ? false
            : channel != .control || buffer.readUInt32LEIfAvailable(at: 0) == KKDaemonBinaryFrame.magic
        if channel == .control, isBinaryConnection {
            hardware.markControlClientBinary(clientID: clientID)
        }
        if isBinaryConnection {
            guard let frames = KKDaemonBinaryCodec.decodeFrames(from: &buffer, onReject: { rejection in
                switch rejection {
                    case let .malformedHeader(headBytes):
                        daemonLog("client \(clientID) binary frame rejected: malformed header bytes=\(KKTiming.short(headBytes))", group: "client", level: .error)
                    case let .payloadTooLarge(rejectedChannel, type, sequence, payloadCount):
                        daemonLog("client \(clientID) binary frame rejected: payload too large channel=\(rejectedChannel) type=\(type) sequence=\(sequence) payloadCount=\(payloadCount) max=\(KKDaemonBinaryCodec.maxPayloadByteCount)", group: "client", level: .error)
                }
            }) else {
                writeBinaryFrame(
                    KKDaemonBinaryFrame(channel: channel, type: .ack, sequence: 0, payload: KKDaemonBinaryCodec.ackPayload(status: -1, message: "binary parse")),
                    to: fd
                )
                return true
            }
            // No USB pump here: kqueue already watches the libusb fds and wakes the
            // reactor on actual activity — pumping inline only adds latency to the ack.
            // (The text protocol's read/midiread pumps are different: those are polls.)
            for frame in frames {
                let response = hardware.handleBinaryFrame(frame, clientID: clientID, channel: channel)
                writeBinaryFrame(response, to: fd)
            }
            return false
        }

        DaemonClientCommandPump.processCompleteLines(
            buffer: &buffer,
            clientID: clientID,
            handle: { line, clientID in
                daemonTraceLog("client \(clientID) recv \(KKTiming.clipped(line))")
                return channel == .automation
                    ? hardware.handleAutomation(line, clientID: clientID)
                    : hardware.handle(line, clientID: clientID)
            },
            handleBinary: { line, payload, clientID in
                daemonTraceLog("client \(clientID) recv \(KKTiming.clipped(line)) payloadBytes=\(payload.count)")
                return hardware.handleBinary(line, payload: payload, clientID: clientID)
            },
            writeResponse: { response in
                writeDaemonResponse(response, to: fd)
            },
            pumpUSB: {
                hardware.handleUsbEvents(timeoutMs: 0)
            }
        )
        return false
    }

    /// The user-level simulator daemon's well-known socket (started from the
    /// KontrolSimulator Daemon menu; no sudo involved).
    public static let simulatorDaemonSocketPath = "/tmp/kontrol-simulator-daemon.sock"

    /// Client-side socket resolution, evaluated per connection attempt: the
    /// configured stock socket when it responds, otherwise the user-level simulator
    /// daemon when that one does. Clients attach to whichever stack is actually
    /// alive — hardware daemon preferred — without per-app KK_DAEMON_SOCKET
    /// plumbing, and a daemon appearing later is picked up by the retry loop.
    public static func clientDaemonSocketPath() -> String {
        let configured = defaultDaemonSocketPath
        if daemonSocketIsReachable(socketPath: configured) { return configured }
        if configured != simulatorDaemonSocketPath, daemonSocketIsReachable(socketPath: simulatorDaemonSocketPath) {
            return simulatorDaemonSocketPath
        }
        return configured
    }

    public static func daemonSocketIsAvailable(socketPath: String = clientDaemonSocketPath()) -> Bool {
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        guard let session = KompleteKontrolDaemonClient(socketPath: socketPath) else { return false }
        return sessionHasCurrentProtocol(session)
    }

    private static func daemonSocketIsReachable(socketPath: String = defaultDaemonSocketPath) -> Bool {
        guard FileManager.default.fileExists(atPath: socketPath) else { return false }
        return KompleteKontrolDaemonClient(socketPath: socketPath) != nil
    }

    fileprivate static func sessionHasCurrentProtocol(_ session: KompleteKontrolDaemonClient) -> Bool {
        guard let response = session.request("version\n", timeoutUsec: 250_000) else {
            return false
        }
        guard response.hasPrefix("ok ") else { return false }
        return isCurrentProtocolMessage(String(response.dropFirst(3)))
    }

    public static func startDaemonWithAdministratorPrivileges(
        executablePath requestedExecutablePath: String? = nil,
        socketPath: String = defaultDaemonSocketPath,
        forceRestart: Bool = false,
        logger: (@Sendable (String) -> Void)? = nil
    ) -> Bool {
        daemonStartLock.lock()
        defer { daemonStartLock.unlock() }

        if !forceRestart && daemonSocketIsAvailable(socketPath: socketPath) {
            return true
        }

        let plistPath = launchdPlistPath()
        let daemonIsInstalled = FileManager.default.fileExists(atPath: plistPath)
        if daemonIsInstalled {
            guard geteuid() == 0 else {
                logger?("Launchd service is installed but not running. Run 'sudo make install-daemon' to restart the system daemon.")
                return false
            }
            return tryStartDaemonViaLaunchctl(socketPath: socketPath, forceRestart: true, logger: logger)
        }

        // Fall back to osascript method for one-time setup
        logger?("Launchd service not found, falling back to osascript method.")
        logger?("Run 'sudo ./install-daemon.sh' in the KompleteKontrol-Swift directory for passwordless daemon startup.")

        guard let executablePath = daemonExecutablePath(requestedExecutablePath) else {
            logger?("No Komplete Kontrol daemon executable found.")
            return false
        }

        var commandParts: [String] = []
        if forceRestart {
            commandParts += [
                "/usr/bin/pkill -f", shellQuote("kk-libusb-daemon"), "2>/dev/null || true", ";",
            ]
        }
        commandParts += [
            "rm -f", shellQuote(socketPath), ";",
            shellQuote(executablePath), "--kk-libusb-daemon", shellQuote(socketPath),
            ">>", shellQuote(daemonLogPath), "2>&1", "&",
        ]
        let command = commandParts.joined(separator: " ")

        let script = "do shell script \(appleScriptString(command)) with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            logger?("Failed to request administrator daemon startup: \(error)")
            return false
        }

        guard process.terminationStatus == 0 else {
            logger?("Administrator daemon startup was cancelled or failed with status \(process.terminationStatus).")
            return false
        }

        for _ in 0..<60 {
            if daemonSocketIsAvailable(socketPath: socketPath) {
                return true
            }
            usleep(50_000)
        }
        logger?("Komplete Kontrol daemon did not create \(socketPath). See \(daemonLogPath).")
        return false
    }

    private static func tryStartDaemonViaLaunchctl(socketPath: String, forceRestart: Bool, logger: (@Sendable (String) -> Void)?) -> Bool {
        let plistPath = launchdPlistPath()
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: plistPath) else {
            return false
        }

        logger?("Found launchd service at \(plistPath)")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")

        if forceRestart {
            process.arguments = ["kickstart", "-k", "system/\(daemonLabel)"]
            logger?("Restarting daemon via launchctl...")
        } else {
            process.arguments = ["bootstrap", "system", plistPath]
            logger?("Starting daemon via launchctl...")
        }

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            logger?("Failed to run launchctl: \(error)")
            return false
        }

        // Wait for socket to appear
        for _ in 0..<60 {
            if daemonSocketIsAvailable(socketPath: socketPath) {
                logger?("Daemon started successfully via launchctl")
                return true
            }
            usleep(50_000)
        }

        logger?("Daemon did not start via launchctl, socket not found")
        return false
    }

    private static func launchdPlistPath() -> String {
        "/Library/LaunchDaemons/\(daemonLabel).plist"
    }

    private static func acquireDaemonLock(socketPath: String) -> Int32? {
        let lockPath = daemonLockPath(for: socketPath)
        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else {
            daemonLog("daemon lock open failed path=\(lockPath) errno=\(errno)")
            return nil
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    /// The daemon singleton is scoped per socket: a hardware daemon on the /var/run
    /// socket and a user-level simulator daemon on a /tmp socket coexist on purpose.
    private static func runningDaemonPIDs(socketPath: String) -> [pid_t] {
        let patterns = [
            "ccd .*--kk-libusb-daemon",
            "ccd .*--libusb-daemon",
        ]
        var candidates = Set<pid_t>()
        for pattern in patterns {
            for pid in pgrep(pattern: pattern) {
                candidates.insert(pid)
            }
        }
        return candidates
            .compactMap { pid -> pid_t? in
                guard let command = commandLine(for: pid),
                      isDaemonProcessCommand(command),
                      daemonCommandSocketPath(command) == socketPath else {
                    return nil
                }
                return pid
            }
            .sorted()
    }

    private static func daemonCommandSocketPath(_ command: String) -> String {
        let tokens = command.split(separator: " ").map(String.init)
        for (index, token) in tokens.enumerated() where token == "--kk-libusb-daemon" || token == "--libusb-daemon" {
            if index + 1 < tokens.count, !tokens[index + 1].hasPrefix("-") {
                return tokens[index + 1]
            }
        }
        // A daemon launched without an explicit socket argument sits on the stock path.
        return "/var/run/kompletekontrol-libusb.sock"
    }

    private static func pgrep(pattern: String) -> [pid_t] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", pattern]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            daemonLog("daemon process scan failed pattern=\(pattern): \(error)")
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if process.terminationStatus == 1 {
            return []
        }
        guard process.terminationStatus == 0 else {
            daemonLog("daemon process scan failed pattern=\(pattern) status=\(process.terminationStatus)", level: .error)
            return []
        }
        guard let output = String(data: data, encoding: .utf8) else {
            return []
        }
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func commandLine(for pid: pid_t) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-p", String(pid), "-o", "command="]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            daemonLog("daemon process command scan failed pid=\(pid): \(error)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8) else {
            return nil
        }
        let command = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : command
    }

    private static func isDaemonProcessCommand(_ command: String) -> Bool {
        let executable = command
            .split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            .first
            .map(String.init) ?? ""
        let executableName = URL(fileURLWithPath: executable).lastPathComponent
        let ignoredWrappers: Set<String> = ["sudo", "sh", "zsh", "bash", "make", "awk", "env", "pgrep"]
        guard !ignoredWrappers.contains(executableName) else {
            return false
        }
        return command.contains("--kk-libusb-daemon") || command.contains("--libusb-daemon")
    }

    // Guards the libusb session's *lifetime*, not its use: libusb is documented
    // thread-safe for concurrent transfers and event pumping (shared access), but
    // close/reopen must exclude every user (exclusive access). A plain mutex here
    // serialized the reactor's event pump behind 10-20 ms display blits, so input
    // events arrived in bursts aligned to blit completions.
    final class SessionUseLock: @unchecked Sendable {
        private let condition = NSCondition()
        private var activeReaders = 0
        private var writerActive = false
        private var waitingWriters = 0

        var isWritePending: Bool {
            condition.lock()
            defer { condition.unlock() }
            return writerActive || waitingWriters > 0
        }

        func lockShared() {
            condition.lock()
            while writerActive || waitingWriters > 0 {
                condition.wait()
            }
            activeReaders += 1
            condition.unlock()
        }

        func lockExclusive() {
            lockExclusive(preparing: {})
        }

        /// Announces the writer before running preparation, preventing any late reader from
        /// entering while preparation cancels already-active I/O. The writer can then wait
        /// for those cancelled readers to unwind without the device-loss reactor deadlocking.
        func lockExclusive(preparing: () -> Void) {
            condition.lock()
            waitingWriters += 1
            condition.unlock()

            preparing()

            condition.lock()
            while writerActive || activeReaders > 0 {
                condition.wait()
            }
            waitingWriters -= 1
            writerActive = true
            condition.unlock()
        }

        func unlock() {
            condition.lock()
            if writerActive {
                writerActive = false
                condition.broadcast()
            } else {
                precondition(activeReaders > 0, "unbalanced shared session unlock")
                activeReaders -= 1
                if activeReaders == 0, waitingWriters > 0 {
                    // Readers and writers share one condition. Wake everybody so a writer
                    // is guaranteed to observe the transition; late readers remain gated by
                    // waitingWriters until that writer has completed.
                    condition.broadcast()
                }
            }
            condition.unlock()
        }
    }

    // Internal rather than private so `@testable import KompleteKontrol` can drive
    // `handleAutomation(_:clientID:)` directly over an in-process socketpair, mirroring how
    // SimulatorDeviceSessionTests exercises SimulatorDeviceSession — no listening socket needed.
    final class DaemonHardware: @unchecked Sendable {
        private struct RegisteredClient {
            var pid: Int32
            var name: String
        }

        private struct PendingDisplayBlit {
            var sequence: UInt32
            var clientID: Int
            var screen: UInt8
            var x: UInt16
            var y: UInt16
            var width: UInt16
            var height: UInt16
            var timeoutMs: UInt32
            var pixels: [UInt8]
        }

        private enum PushKind {
            case input
            case midi
            case device
        }

        private let lock = NSLock()
        private let sessionIOLock = SessionUseLock()
        private let maxQueuedPushes = 64
        private let daemonSurfaceEnabled = ProcessInfo.processInfo.environment["KK_DAEMON_DISABLE_SURFACE"] != "1"
        /// Restricts session opens (initial and every reconnect) to one device
        /// family, so product-bound daemons never steal each other's hardware.
        private let boundProduct: KontrolDeviceFamily?
        private var libusbSession: (any KontrolDeviceSession)?
        private var asyncTransfersStarted = false
        private let initialOpenRetryDelayNs: UInt64 = 1_000_000_000
        private let maxOpenRetryDelayNs: UInt64 = 10_000_000_000
        private var nextSessionOpenAttemptAt: UInt64 = 0
        private var sessionOpenRetryDelayNs: UInt64 = 1_000_000_000
        private var systemSleeping = false
        private var registeredClients: [Int: RegisteredClient] = [:]
        private var activeClientID: Int?
        private var clientFDs: [Int: Int32] = [:]
        // Control connections that speak the binary protocol. Text push lines must
        // never reach them: an ASCII line in the length-prefixed binary stream is a
        // parse error, and since the client distinguishes EOF from garbage it tears
        // the session down — one hardware input reconnected every binary client.
        // Binary clients receive pushes as frames on their event channel instead.
        private var binaryControlClientIDs: Set<Int> = []
        private var eventClientFDs: [Int: Int32] = [:]
        private var displayClientFDs: [Int: Int32] = [:]
        private var automationClientFDs: [Int: Int32] = [:]
        // Persistent button/encoder/4-D state for synthetic input, mirroring the role
        // SimulatorDeviceSession's own builder plays for the sim wire — held here (not per
        // connection) so e.g. a button held by one automation command and released by a later
        // one behaves like a real keypress regardless of which client sent which line.
        private var automationInputBuilder = MK2InputReportBuilder()
        private var pendingEvictionFDs: [Int32] = []
        private var trackedLibusbFds: Set<Int32> = []
        private var queuedInputMessages: [String] = []
        private var queuedMIDIMessages: [String] = []
        private var inputPushSequence: UInt64 = 0
        private var midiPushSequence: UInt64 = 0
        private var latestMaschineSurfaceInput: (timestamp: UInt64, bytes: [UInt8])?
        private let displayQueue = DispatchQueue(label: "media.vanille.kompletekontrol.display", qos: .userInitiated)
        private var pendingDisplayBlits: [UInt8: PendingDisplayBlit] = [:]
        private var displayDrainScheduled = false
        private var displayTransportMetrics = MK2DisplayTransportMetrics()
        private var displayTransportMetricsEnabled = false
        private let displayTransportEncoding = MK2DisplayEncodingSelection.resolve().mode.rawValue
        // Separate queue from displayQueue: LEDs/guide use a different USB endpoint
        // (interrupt) than display blits (bulk), and sessionIOLock already permits
        // concurrent shared holders, so there's no reason to make a "tiny and
        // feel-critical" LED write sit behind an in-flight ~1-17ms display blit on a
        // shared serial queue. Measured on hardware: a report enqueued mid-blit was
        // gated until the blit's own drain pass finished before this split existed.
        private let stateReportQueue = DispatchQueue(label: "media.vanille.kompletekontrol.statereport", qos: .userInitiated)
        private var pendingStateReports: [UInt8: [UInt8]] = [:]
        private var pendingStateReportOrder: [UInt8] = []
        private var stateReportDrainScheduled = false
        private let clientHandoffPauseNs: UInt64 = 1_000_000_000
        private var clientHandoffUntilNs: UInt64 = 0
        private var clientHandoffGeneration: UInt64 = 0
        private let idleRightArtworkFrame = MK2IdleArtwork.bundledFrame
        private let idleRevisionSummary = KKBuildInfo.gitRevisionSummary()
        private var idleSurfacePreviousReport: [UInt8]?
        private var idleMaschinePreviousReports: [UInt8: [UInt8]] = [:]
        private var idleSurfaceSummary = "PRESS ANY SURFACE"
        private var idleMIDISummary = "OR MIDI KEY FOR TEST"
        private var idleHasReceivedInput = false
        private var idleRawSurfaceLines: [String] = []
        private struct MK2IdleLogEntry {
            var timestamp: UInt64
            var message: String
        }
        private var idleMK2EventLog: [MK2IdleLogEntry] = []
        private var idleMK2ButtonLEDs = [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.buttonLEDMapSize)
        private var idleMK2LightGuide = [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.lightGuideKeyMapSize)
        private var idleMaschineButtonLEDs = MaschineMK3Protocol.clearedButtonLEDPayload()
        private var idleMaschineStripPadLEDs = MaschineMK3Protocol.clearedStripLEDPayload()
        private var idleMaschineTouchPositions = [Int?](repeating: nil, count: 2)
        private var idleMaschinePadState = MaschineMK3PadStateTracker()
        private var idleMK2JogTouched = false
        private var idleMK2JogActiveLEDs: Set<KKMK2ButtonLED> = []
        private var idleDiagnosticNeedsFlush = false
        private var idleDiagnosticNeedsLightGuideFlush = false
        private var idleDiagnosticNeedsButtonLEDFlush = false
        private var idleDiagnosticDrainScheduled = false
        private var idleDiagnosticDisplayScheduled = false
        private var idleDiagnosticFlushGate = DaemonIdleDiagnosticFlushGate()

        private enum MK2DaemonChrome {
            static let noClientBooted: UInt16 = 0x39e7
            static let idleInput: UInt16 = 0xffe0
            static let clientConnected: UInt16 = 0x07e0
            static let footer: UInt16 = 0x2104
        }

        init(boundProduct: KontrolDeviceFamily? = nil) {
            self.boundProduct = boundProduct
        }

        deinit {
            shutdown()
        }

        private func cancelPendingOutput(_ session: any KontrolDeviceSession, reason: String) {
            let cancelled = session.cancelPendingOutput()
            daemonDebugLog(
                "pending output cancellation reason=\(reason) accepted=\(cancelled)",
                group: "usb"
            )
        }

        func shutdown() {
            sessionIOLock.lockExclusive { [self] in
                lock.lock()
                let session = libusbSession
                lock.unlock()
                if let session {
                    cancelPendingOutput(session, reason: "shutdown")
                }
            }
            lock.lock()
            let session = libusbSession
            libusbSession = nil
            asyncTransfersStarted = false
            trackedLibusbFds.removeAll()
            lock.unlock()
            if let session {
                restoreDeviceState(session)
                daemonLog("hardware session closed for daemon shutdown", group: "usb")
                session.close()
            }
            sessionIOLock.unlock()
        }

        private func restoreDeviceState(_ session: any KontrolDeviceSession) {
            switch session.deviceProfile.family {
                case .kompleteKontrolMK2:
                    restoreMK2StandaloneState(session)
                case .maschineMK3:
                    clearMaschineMK3OwnedState(session)
            }
        }

        // Called with sessionIOLock held exclusively (must not use writeReport, which re-locks).
        // Hands the keyboard back as a standalone controller: mapping engine on with
        // factory-like templates (knob CCs, wheels, strip CC11), our LED/guide state
        // cleared, displays blanked instead of frozen on stale frames.
        private func restoreMK2StandaloneState(_ session: any KontrolDeviceSession) {
            func write(_ reportID: UInt8, _ payload: [UInt8]) {
                var bytes = payload
                _ = bytes.withUnsafeMutableBufferPointer { buffer in
                    session.write(reportID: reportID, payload: Array(buffer))
                }
            }
            write(KompleteKontrolMK2Protocol.initReportID, KompleteKontrolMK2Protocol.initModeMappingEngineOn)
            write(KompleteKontrolMK2Protocol.buttonKnobMapReportID, KompleteKontrolMK2Protocol.standaloneButtonKnobMapPayload)
            write(KompleteKontrolMK2Protocol.wheelStripMapReportID, KompleteKontrolMK2Protocol.defaultWheelStripMapPayload)
            write(KompleteKontrolMK2Protocol.mapCommitReportID, KompleteKontrolMK2Protocol.mapCommitPayload)
            write(KompleteKontrolMK2Protocol.buttonLEDReportID, [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.buttonLEDMapSize))
            write(KompleteKontrolMK2Protocol.lightGuideReportID, [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.lightGuideKeyMapSize))
            for screen: UInt8 in [0, 1] {
                _ = session.fillMK2Display(
                    screen: screen,
                    x: 0,
                    y: 0,
                    width: UInt16(KompleteKontrolMK2Protocol.displayWidth),
                    height: UInt16(KompleteKontrolMK2Protocol.displayHeight),
                    rgb565: 0x0000,
                    timeoutMs: 1_000
                )
            }
            daemonLog("MK2 handed back to standalone controller state", group: "mk2")
        }

        // Called with sessionIOLock held exclusively (must not use writeReport, which re-locks).
        private func clearMaschineMK3OwnedState(_ session: any KontrolDeviceSession) {
            _ = session.write(
                reportID: MaschineMK3Protocol.buttonLEDReportID,
                payload: MaschineMK3Protocol.clearedButtonLEDPayload()
            )
            _ = session.write(
                reportID: MaschineMK3Protocol.stripLEDReportID,
                payload: MaschineMK3Protocol.clearedStripLEDPayload()
            )
            for screen: UInt8 in [0, 1] {
                _ = session.fillMK2Display(
                    screen: screen,
                    x: 0,
                    y: 0,
                    width: UInt16(MaschineMK3Protocol.displayWidth),
                    height: UInt16(MaschineMK3Protocol.displayHeight),
                    rgb565: 0x0000,
                    timeoutMs: 1_000
                )
            }
            daemonLog("MASCHINE MK3 host-owned output cleared", group: "maschine-mk3")
        }

        func handle(_ line: String, clientID: Int) -> String {
            let tokens = line.split(separator: " ").map(String.init)
            guard let command = tokens.first else { return "err parse" }
            guard command != "quit" else { return "ok quit" }
            if command == "version" {
                return "ok \(KompleteKontrolLibUSBServer.daemonVersionMessage)"
            }

            if command == "register" {
                return register(tokens: tokens, clientID: clientID)
            }
            if command == "unregister" {
                return unregister(clientID: clientID)
            }

            if command == "read" {
                guard ensureSession() != nil else { return "timeout" }
                handleUsbEvents(timeoutMs: 0)
                return dequeueQueuedInputMessage() ?? "timeout"
            }
            if command == "midiread" {
                guard ensureSession() != nil else { return "timeout" }
                handleUsbEvents(timeoutMs: 0)
                return dequeueQueuedMIDIMessage() ?? "timeout"
            }

            guard let session = ensureSession() else {
                return "err no session"
            }

            // mk2text <line0a> <line0b> <line1a> <line1b> [accent0] [accent1] [label0…label7]
            // Lines/labels are UTF8-hex ("-" = empty); accents are RGB565. Labels render in a
            // small font under the eight physical function buttons for legacy socket clients.
            if command == "mk2text" {
                guard tokens.count >= 5 else { return "err parse" }
                func text(_ token: String) -> String {
                    token == "-" ? "" : (KKHex.decodeUTF8Hex(token) ?? "")
                }
                let accent0 = UInt16((tokens.count > 5 ? KKHex.parse(tokens[5]) ?? 0x001f : 0x001f) & 0xffff)
                let accent1 = UInt16((tokens.count > 6 ? KKHex.parse(tokens[6]) ?? 0xf800 : 0xf800) & 0xffff)
                let labels = tokens.count > 7 ? tokens.dropFirst(7).prefix(8).map(text) : []
                writeMK2IdleSurface(
                    session: session,
                    screen0: [text(tokens[1]), text(tokens[2])],
                    screen1: [text(tokens[3]), text(tokens[4])],
                    accent0: accent0,
                    accent1: accent1,
                    buttonLabels: labels
                )
                return "ok"
            }

            let response = handleDaemonCommand(line, ifCurrentSession: session)
            guard dropSession(session, after: response) else {
                return response
            }

            guard let reconnectedSession = ensureSession(forceOpen: true) else {
                return response
            }
            let retryResponse = handleDaemonCommand(line, ifCurrentSession: reconnectedSession)
            _ = dropSession(reconnectedSession, after: retryResponse)
            return retryResponse
        }

        // Automation-socket command REPL — plain text lines, "ok"/"err ..." responses (same
        // convention as `handle(_:clientID:)`). Never touches session/registration state: every
        // command lowers a synthetic gesture through `MK2InputFrameLowering` and calls the same
        // `pushInputToClients`/`pushMidiToClients` sinks real (or simulated) hardware input
        // already flows through, so every connected client — including a real Paulinche
        // instance — cannot tell the difference. Opt-in only; see `runDaemon`'s
        // `CCD_ENABLE_AUTOMATION` gate, which is the only thing standing between this and every
        // client on the machine being able to fake a keypress.
        func handleAutomation(_ line: String, clientID: Int) -> String {
            let tokens = line.split(separator: " ").map(String.init)
            guard let command = tokens.first else { return "err parse" }

            func onOff(_ token: String) -> Bool? {
                switch token {
                    case "on", "down": true
                    case "off", "up": false
                    default: nil
                }
            }

            switch command {
                case "help":
                    return "ok button <name> down|up | encoder <1-8> <delta> | encodertouch <1-8> on|off | " +
                        "fourdwheel <delta> | fourd left|up|down|right|click|touch|release | " +
                        "note <midiNote> <velocity> on|off | midi <statusHex> <data1> <data2> | " +
                        "strip <position 0-1024|release> [timeMs]"

                case "button":
                    guard tokens.count >= 3, let led = KKMK2ButtonLED(protocolName: tokens[1]),
                          let pressed = onOff(tokens[2]) else {
                        return "err parse"
                    }
                    injectAutomationFrame(.button(led: led, pressed: pressed))
                    return "ok"

                case "encoder":
                    guard tokens.count >= 3, let index = Int(tokens[1]), (1...8).contains(index),
                          let delta = Int(tokens[2]) else {
                        return "err parse"
                    }
                    injectAutomationFrame(.encoder(index: index, delta: delta))
                    return "ok"

                case "encodertouch":
                    guard tokens.count >= 3, let index = Int(tokens[1]), (1...8).contains(index),
                          let touched = onOff(tokens[2]) else {
                        return "err parse"
                    }
                    injectAutomationFrame(.encoderTouch(index: index, touched: touched))
                    return "ok"

                case "fourdwheel":
                    guard tokens.count >= 2, let delta = Int(tokens[1]) else { return "err parse" }
                    injectAutomationFrame(.fourDWheel(delta: delta))
                    return "ok"

                case "fourd":
                    guard tokens.count >= 2 else { return "err parse" }
                    let state: MK2InputReportBuilder.FourDState?
                    switch tokens[1] {
                        case "left": state = .pushLeft
                        case "up": state = .pushUp
                        case "down": state = .pushDown
                        case "right": state = .pushRight
                        case "click": state = .click
                        case "touch": state = .touched
                        case "release": state = .released
                        default: state = nil
                    }
                    guard let state else { return "err parse" }
                    injectAutomationFrame(.fourDState(state.rawValue))
                    return "ok"

                case "note":
                    guard tokens.count >= 4,
                          let noteValue = Int(tokens[1]), (0...127).contains(noteValue),
                          let velocityValue = Int(tokens[2]), (0...127).contains(velocityValue),
                          let on = onOff(tokens[3]) else {
                        return "err parse"
                    }
                    injectAutomationFrame(.note(UInt8(noteValue), velocity: UInt8(velocityValue), on: on))
                    return "ok"

                case "midi":
                    guard tokens.count >= 4,
                          let status = KKHex.parse(tokens[1]),
                          let data1 = KKHex.parse(tokens[2]),
                          let data2 = KKHex.parse(tokens[3]) else {
                        return "err parse"
                    }
                    injectAutomationFrame(.midi(status: UInt8(status & 0xff), data1: UInt8(data1 & 0xff), data2: UInt8(data2 & 0xff)))
                    return "ok"

                case "strip":
                    guard tokens.count >= 2 else { return "err parse" }
                    let position: Int?
                    if tokens[1] == "release" {
                        position = nil
                    } else if let value = Int(tokens[1]), (0...1024).contains(value) {
                        position = value
                    } else {
                        return "err parse"
                    }
                    let time = tokens.count >= 3 ? (Int(tokens[2]) ?? 0) : 0
                    injectAutomationFrame(.strip(position: position, time: time))
                    return "ok"

                default:
                    return "err unknown command \(command)"
            }
        }

        private func injectAutomationFrame(_ frame: SimFrame) {
            MK2InputFrameLowering.apply(
                frame,
                builder: &automationInputBuilder,
                emitInput: pushInputToClients,
                emitMIDI: pushMidiToClients
            )
        }

        func handleBinary(_ line: String, payload: [UInt8], clientID: Int) -> String {
            let tokens = line.split(separator: " ").map(String.init)
            guard tokens.first == "mk2blitbin",
                  tokens.count >= 8,
                  let screen = KKHex.parse(tokens[1]),
                  let x = KKHex.parse(tokens[2]),
                  let y = KKHex.parse(tokens[3]),
                  let width = KKHex.parse(tokens[4]),
                  let height = KKHex.parse(tokens[5]),
                  let timeout = KKHex.parse(tokens[6]),
                  let byteCount = KKHex.parse(tokens[7]) else {
                return "err binary parse"
            }
            guard payload.count == byteCount, payload.count.isMultiple(of: 2) else {
                return "err binary byte-count expected \(byteCount) actual \(payload.count)"
            }
            guard (0...1).contains(screen),
                  (0..<480).contains(x),
                  (0..<272).contains(y),
                  (1...480).contains(width),
                  (1...272).contains(height),
                  x + width <= 480,
                  y + height <= 272 else {
                return "err binary rect screen=\(screen) x=\(x) y=\(y) w=\(width) h=\(height)"
            }
            let pixelCount = width * height
            guard payload.count == pixelCount * 2 else {
                return "err pixel-count expected \(pixelCount * 2) actual \(payload.count)"
            }
            guard let session = ensureSession() else {
                return "err no session"
            }

            let writeStart = KKTiming.now()
            let result = session.writeMK2DisplayBytes(
                screen: UInt8(screen & 0xff),
                x: UInt16(x & 0xffff),
                y: UInt16(y & 0xffff),
                width: UInt16(width & 0xffff),
                height: UInt16(height & 0xffff),
                pixels: payload,
                timeoutMs: UInt32(max(1, min(timeout, 10_000))))
            daemonTraceLog("mk2blitbin client=\(clientID) screen=\(screen) rect=\(x),\(y) \(width)x\(height) bytes=\(payload.count) status=\(result.status) elapsed=\(KKTiming.msSince(writeStart))", group: "mk2")
            if result.status == 0 {
                return "ok"
            }
            let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
            return "err \(result.status) \(message)"
        }

        func handleBinaryFrame(
            _ frame: KKDaemonBinaryFrame,
            clientID: Int,
            channel: KKDaemonBinaryChannel
        ) -> KKDaemonBinaryFrame {
            func ack(_ status: Int32 = 0, _ message: String = "ok") -> KKDaemonBinaryFrame {
                KKDaemonBinaryFrame(
                    channel: channel,
                    type: .ack,
                    sequence: frame.sequence,
                    payload: KKDaemonBinaryCodec.ackPayload(status: status, message: message)
                )
            }

            switch frame.type {
                case .version:
                    return ack(0, KompleteKontrolLibUSBServer.daemonVersionMessage)
                case .deviceInfo:
                    guard let session = ensureSession() else {
                        return ack(-2, "no session")
                    }
                    let profile = session.deviceProfile
                    let info = KKDeviceInfo(
                        productID: session.productID,
                        name: profile.name,
                        family: profile.family,
                        keyCount: profile.capabilities.keyCount,
                        padCount: profile.capabilities.padCount,
                        screenCount: profile.capabilities.screenCount,
                        firmwareVersionRaw: session.firmwareVersion
                    )
                    return ack(0, info.message)
                case .surfaceSettings, .setSurfaceSetting:
                    guard channel == .control else { return ack(-1, "surface settings require control channel") }
                    guard (frame.type == .surfaceSettings && frame.payload.isEmpty) ||
                          (frame.type == .setSurfaceSetting && frame.payload.count == 2 &&
                           KKSurfaceSetting(rawValue: frame.payload[0])?.accepts(Int(frame.payload[1])) == true) else {
                        return ack(-1, "invalid surface-settings payload")
                    }
                    guard let session = ensureSession() else { return ack(-2, "no session") }
                    sessionIOLock.lockShared()
                    defer { sessionIOLock.unlock() }
                    lock.lock()
                    let isCurrent = libusbSession === session
                    lock.unlock()
                    guard isCurrent else { return ack(-2, "device session changed") }
                    do {
                        let data: Data
                        if frame.type == .surfaceSettings {
                            data = try JSONEncoder().encode(KontrolSurfaceSettingsController.read(session))
                        } else {
                            data = try JSONEncoder().encode(KontrolSurfaceSettingsController.set(
                                session, setting: KKSurfaceSetting(rawValue: frame.payload[0])!, value: Int(frame.payload[1])))
                        }
                        return ack(0, String(decoding: data, as: UTF8.self))
                    } catch let KKSurfaceSettingsError.rejected(status, message) {
                        return ack(status, message)
                    } catch { return ack(-3, error.localizedDescription) }
                case .register:
                    guard let registration = KKDaemonBinaryCodec.parseRegisterPayload(frame.payload) else {
                        return ack(-1, "register parse")
                    }
                    let result = binaryRegister(pid: registration.pid, name: registration.name, clientID: clientID, channel: channel)
                    return ack(result.status, result.message)
                case .unregister:
                    return ack(binaryUnregister(clientID: clientID), "unregistered")
                case .writeReport:
                    guard channel == .control,
                          let command = KKDaemonBinaryCodec.parseWriteReportPayload(frame.payload) else {
                        return ack(-1, "write parse")
                    }
                    return ack(binaryWriteReport(reportID: command.reportID, payload: command.payload))
                case .displayBlit:
                    guard channel == .display,
                          let command = KKDaemonBinaryCodec.parseDisplayBlitPayload(frame.payload) else {
                        return ack(-1, "display parse")
                    }
                    return ack(enqueueDisplayBlit(command, sequence: frame.sequence, clientID: clientID), "display queued")
                case .displayBarrier:
                    guard channel == .display else {
                        return ack(-1, "display barrier channel")
                    }
                    let action = frame.payload.first
                    guard frame.payload.count <= 1, action == nil || action == 0 || action == 1 else {
                        return ack(-1, "display barrier action")
                    }
                    let barrier = waitForDisplayBarrier(action: action)
                    return ack(barrier.status, barrier.message)
                case .displaySnapshot:
                    // Deliberately session-free: the shadow is read under its own lock and
                    // no registration happens, so a snapshot can never evict or stall the
                    // connected client.
                    guard channel == .control, let screen = frame.payload.first else {
                        return ack(-1, "snapshot parse")
                    }
                    guard let pixels = MK2DisplayShadow.shared.snapshot(screen: screen) else {
                        return ack(-2, "no frame recorded for screen \(screen)")
                    }
                    daemonTraceLog("display snapshot client=\(clientID) screen=\(screen) bytes=\(pixels.count)", group: "mk2")
                    return KKDaemonBinaryFrame(
                        channel: channel,
                        type: .displaySnapshot,
                        sequence: frame.sequence,
                        payload: KKDaemonBinaryCodec.displaySnapshotResponsePayload(
                            screen: screen,
                            width: UInt16(MK2DisplayShadow.width),
                            height: UInt16(MK2DisplayShadow.height),
                            pixelsRGB565BE: pixels
                        )
                    )
                case .ack, .input, .midi, .device:
                    return ack(-1, "unexpected type")
            }
        }

        private func binaryRegister(
            pid: Int32,
            name: String,
            clientID: Int,
            channel: KKDaemonBinaryChannel
        ) -> (status: Int32, message: String) {
            let client = RegisteredClient(pid: pid, name: name)
            lock.lock()
            let tookOverFromAnotherClient = evictOtherSessionsLocked(newClientID: clientID, newPID: pid)
            registeredClients[clientID] = client
            if channel == .control {
                activeClientID = clientID
                queuedInputMessages.removeAll()
                queuedMIDIMessages.removeAll()
            }
            let inputSnapshot = channel == .event && libusbSession?.deviceProfile.family == .maschineMK3
                ? latestMaschineSurfaceInput
                : nil
            lock.unlock()

            daemonLog(
                "client \(clientID) binary registered channel=\(channel) name=\(name) pid=\(pid)" +
                    (inputSnapshot.map { " inputSnapshot=\($0.bytes.count)B" } ?? "")
            )
            if channel == .control {
                showConnectedClient(client, precededByEviction: tookOverFromAnotherClient)
            }
            let message = inputSnapshot.map {
                KKDaemonBinaryCodec.registrationAckMessage(
                    inputSnapshotTimestamp: $0.timestamp,
                    bytes: $0.bytes
                )
            } ?? "registered"
            return (0, message)
        }

        private func binaryUnregister(clientID: Int) -> Int32 {
            lock.lock()
            let removed = registeredClients.removeValue(forKey: clientID)
            if activeClientID == clientID {
                activeClientID = registeredClients.keys.sorted().last
            }
            let shouldShowNoClient = registeredClients.isEmpty && clientFDs.isEmpty && eventClientFDs.isEmpty && displayClientFDs.isEmpty
            lock.unlock()
            if removed != nil {
                daemonLog("client \(clientID) binary unregistered")
            }
            if shouldShowNoClient {
                showNoClient()
            }
            return 0
        }

        private func binaryWriteReport(reportID: UInt8, payload: [UInt8]) -> Int32 {
            guard let session = ensureSession() else { return -1 }
            if session.deviceProfile.family == .maschineMK3 {
                let expectedPayloadCount: Int?
                switch reportID {
                    case MaschineMK3Protocol.buttonLEDReportID:
                        expectedPayloadCount = MaschineMK3Protocol.buttonLEDPayloadSize
                    case MaschineMK3Protocol.stripLEDReportID:
                        expectedPayloadCount = MaschineMK3Protocol.stripLEDPayloadSize
                    default:
                        expectedPayloadCount = nil
                }
                guard expectedPayloadCount == payload.count else {
                    daemonLog(
                        "rejected unverified MASCHINE MK3 output report=0x\(KKHex.byte(reportID)) bytes=\(payload.count)",
                        group: "maschine-mk3",
                        level: .error
                    )
                    return -2
                }
            }
            // Full-state maps at animation rate go through their own async output worker
            // (latest-wins per report), on a queue separate from display blits: a
            // synchronous write here would wait on sessionIOLock behind an in-flight
            // ~1-17 ms blit and stall the client's surface actor. Config reports keep the
            // synchronous path — they are rare and their relative ordering matters.
            if reportID == KompleteKontrolMK2Protocol.buttonLEDReportID || reportID == KompleteKontrolMK2Protocol.lightGuideReportID {
                var shouldSchedule = false
                lock.lock()
                if pendingStateReports[reportID] == nil {
                    pendingStateReportOrder.append(reportID)
                }
                pendingStateReports[reportID] = payload
                if !stateReportDrainScheduled {
                    stateReportDrainScheduled = true
                    shouldSchedule = true
                }
                lock.unlock()
                if shouldSchedule {
                    stateReportQueue.async { [weak self] in
                        self?.drainStateReports()
                    }
                }
                return 0
            }
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return -1
            }
            var payload = payload
            let result = payload.withUnsafeMutableBufferPointer { buffer in
                session.write(reportID: reportID, payload: Array(buffer))
            }
            sessionIOLock.unlock()
            return result.status
        }

        private func enqueueDisplayBlit(
            _ command: (screen: UInt8, x: UInt16, y: UInt16, width: UInt16, height: UInt16, timeoutMs: UInt32, pixels: [UInt8]),
            sequence: UInt32,
            clientID: Int
        ) -> Int32 {
            guard command.screen <= 1,
                  command.width > 0,
                  command.height > 0,
                  command.x < 480,
                  command.y < 272,
                  UInt32(command.x) + UInt32(command.width) <= 480,
                  UInt32(command.y) + UInt32(command.height) <= 272 else {
                return -1
            }
            let expectedBytes = Int(command.width) * Int(command.height) * 2
            guard command.pixels.count == expectedBytes, command.pixels.count.isMultiple(of: 2) else {
                return -1
            }
            let blit = PendingDisplayBlit(
                sequence: sequence,
                clientID: clientID,
                screen: command.screen,
                x: command.x,
                y: command.y,
                width: command.width,
                height: command.height,
                timeoutMs: command.timeoutMs,
                pixels: command.pixels
            )
            var shouldSchedule = false
            lock.lock()
            if let pending = pendingDisplayBlits[command.screen] {
                pendingDisplayBlits[command.screen] = coalesceDisplayBlits(pending, blit)
            } else {
                pendingDisplayBlits[command.screen] = blit
            }
            if !displayDrainScheduled {
                displayDrainScheduled = true
                shouldSchedule = true
            }
            lock.unlock()
            if shouldSchedule {
                displayQueue.async { [weak self] in
                    self?.drainDisplayBlits()
                }
            }
            return 0
        }

        /// Preserve every not-yet-written pixel while keeping one pending transfer per screen.
        /// A later small row band must not replace an earlier full/broad band: doing so leaves
        /// the untouched part of the physical display at its old scene even though the client
        /// reconciler has already advanced past it.
        private func coalesceDisplayBlits(
            _ older: PendingDisplayBlit,
            _ newer: PendingDisplayBlit
        ) -> PendingDisplayBlit {
            guard older.screen == newer.screen, older.clientID == newer.clientID else {
                return newer
            }
            let combined = DaemonDisplayBlitCoalescer.coalesce(
                older: DaemonDisplayBlitRegion(
                    x: Int(older.x), y: Int(older.y),
                    width: Int(older.width), height: Int(older.height), pixels: older.pixels
                ),
                newer: DaemonDisplayBlitRegion(
                    x: Int(newer.x), y: Int(newer.y),
                    width: Int(newer.width), height: Int(newer.height), pixels: newer.pixels
                ),
                shadow: MK2DisplayShadow.shared.snapshot(screen: newer.screen),
                screenWidth: MK2DisplayShadow.width,
                screenHeight: MK2DisplayShadow.height
            )
            return PendingDisplayBlit(
                sequence: newer.sequence,
                clientID: newer.clientID,
                screen: newer.screen,
                x: UInt16(combined.x),
                y: UInt16(combined.y),
                width: UInt16(combined.width),
                height: UInt16(combined.height),
                timeoutMs: max(older.timeoutMs, newer.timeoutMs),
                pixels: combined.pixels
            )
        }

        private func drainDisplayBlits() {
            while true {
                let blits: [PendingDisplayBlit]
                lock.lock()
                if let delayNs = clientHandoffRemainingNsLocked(), !pendingDisplayBlits.isEmpty {
                    lock.unlock()
                    scheduleDisplayDrain(afterNs: delayNs)
                    return
                }
                blits = pendingDisplayBlits.values.sorted { $0.screen < $1.screen }
                pendingDisplayBlits.removeAll(keepingCapacity: true)
                if blits.isEmpty {
                    displayDrainScheduled = false
                    lock.unlock()
                    return
                }
                lock.unlock()

                for blit in blits {
                    performDisplayBlit(blit)
                }
            }
        }

        private func scheduleDisplayDrain(afterNs delayNs: UInt64) {
            let delay = DispatchTimeInterval.nanoseconds(Int(min(delayNs, UInt64(Int.max))))
            displayQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.drainDisplayBlits()
            }
        }

        private func waitForDisplayBarrier(action: UInt8?) -> (status: Int32, message: String) {
            // FIFO on the serial display queue makes this block run after every
            // drain submitted by earlier display-blit requests.
            displayQueue.sync {}
            lock.lock()
            defer { lock.unlock() }
            guard pendingDisplayBlits.isEmpty, !displayDrainScheduled else {
                return (-11, "display barrier busy")
            }
            if action == 1 {
                displayTransportMetrics = MK2DisplayTransportMetrics()
                displayTransportMetricsEnabled = true
            } else if !displayTransportMetricsEnabled {
                return (-12, "display measurement session inactive")
            }
            let snapshot = MK2DisplayTransportSnapshot(
                encoding: displayTransportEncoding,
                metrics: displayTransportMetrics
            )
            if action == 0 {
                displayTransportMetricsEnabled = false
            }
            return (0, snapshot.barrierMessage)
        }

        // Own serial queue from drainDisplayBlits: LEDs/guide use a different USB
        // endpoint than pixels, and sessionIOLock's shared lock already allows the two
        // to run concurrently — see the stateReportQueue declaration for why this is
        // split out rather than sharing displayQueue.
        private func drainStateReports() {
            while true {
                let reports: [(UInt8, [UInt8])]
                lock.lock()
                if let delayNs = clientHandoffRemainingNsLocked(), !pendingStateReports.isEmpty {
                    lock.unlock()
                    scheduleStateReportDrain(afterNs: delayNs)
                    return
                }
                reports = pendingStateReportOrder.compactMap { id in
                    pendingStateReports[id].map { (id, $0) }
                }
                pendingStateReports.removeAll(keepingCapacity: true)
                pendingStateReportOrder.removeAll(keepingCapacity: true)
                if reports.isEmpty {
                    stateReportDrainScheduled = false
                    lock.unlock()
                    return
                }
                lock.unlock()

                for (reportID, payload) in reports {
                    performStateReportWrite(reportID: reportID, payload: payload)
                }
            }
        }

        private func scheduleStateReportDrain(afterNs delayNs: UInt64) {
            let delay = DispatchTimeInterval.nanoseconds(Int(min(delayNs, UInt64(Int.max))))
            stateReportQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.drainStateReports()
            }
        }

        private func clientHandoffRemainingNsLocked(now: UInt64 = KKTiming.now()) -> UInt64? {
            guard clientHandoffUntilNs > now else { return nil }
            return clientHandoffUntilNs - now
        }

        private func performStateReportWrite(reportID: UInt8, payload: [UInt8]) {
            guard let session = ensureSession() else { return }
            let start = KKTiming.now()
            daemonTraceLog(
                "state report worker begin report=0x\(KKHex.byte(reportID)) bytes=\(payload.count)",
                group: "mk2"
            )
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return
            }
            var payload = payload
            let result = payload.withUnsafeMutableBufferPointer { buffer in
                session.write(reportID: reportID, payload: Array(buffer))
            }
            sessionIOLock.unlock()
            daemonTraceLog("state report worker report=0x\(KKHex.byte(reportID)) bytes=\(payload.count) status=\(result.status) elapsed=\(KKTiming.msSince(start))", group: "mk2")
            if result.status != 0 {
                daemonLog("state report worker failed report=0x\(KKHex.byte(reportID)) status=\(result.status)", group: "mk2", level: .error)
            }
        }

        private func performDisplayBlit(_ blit: PendingDisplayBlit) {
            guard let session = ensureSession() else {
                recordDisplayTransport(status: -2, transferredBytes: 0, nanoseconds: 0)
                return
            }
            let start = KKTiming.now()
            daemonTraceLog(
                "display worker begin client=\(blit.clientID) seq=\(blit.sequence) screen=\(blit.screen) rect=\(blit.x),\(blit.y) \(blit.width)x\(blit.height) bytes=\(blit.pixels.count) timeoutMs=\(blit.timeoutMs)",
                group: "mk2"
            )
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            let measuresTransport = displayTransportMetricsEnabled
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                recordDisplayTransport(status: -2, transferredBytes: 0, nanoseconds: 0)
                return
            }
            let result = session.writeMK2DisplayBytes(
                screen: blit.screen,
                x: blit.x,
                y: blit.y,
                width: blit.width,
                height: blit.height,
                pixels: blit.pixels,
                timeoutMs: max(1, min(blit.timeoutMs, 10_000)))
            sessionIOLock.unlock()
            let elapsed = KKTiming.now() &- start
            if measuresTransport {
                recordDisplayTransport(
                    status: result.status,
                    transferredBytes: result.transferredBytes,
                    nanoseconds: elapsed
                )
            }
            daemonTraceLog("display worker client=\(blit.clientID) seq=\(blit.sequence) screen=\(blit.screen) rect=\(blit.x),\(blit.y) \(blit.width)x\(blit.height) bytes=\(blit.pixels.count) status=\(result.status) elapsed=\(Double(elapsed) / 1_000_000.0) transport=\(KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " "))", group: "mk2")
            if result.status != 0 {
                let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
                daemonLog("display worker failed status=\(result.status) \(message)", group: "mk2", level: .error)
            }
        }

        private func recordDisplayTransport(status: Int32, transferredBytes: UInt32, nanoseconds: UInt64) {
            lock.lock()
            guard displayTransportMetricsEnabled else {
                lock.unlock()
                return
            }
            displayTransportMetrics.writeCount &+= 1
            displayTransportMetrics.byteCount &+= UInt64(transferredBytes)
            displayTransportMetrics.transportNanoseconds &+= nanoseconds
            if status != 0 {
                displayTransportMetrics.failureCount &+= 1
            }
            lock.unlock()
        }

        private func handleDaemonCommand(_ line: String, ifCurrentSession session: any KontrolDeviceSession) -> String {
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return "err no session"
            }
            let response = KompleteKontrolLibUSBServer.handleDaemonCommand(line, session: session)
            sessionIOLock.unlock()
            return response
        }

        func disconnect(clientID: Int) {
            let nextClient: RegisteredClient?
            let shouldShowConnectedClient: Bool
            let shouldShowNoClient: Bool
            lock.lock()
            guard registeredClients.removeValue(forKey: clientID) != nil else {
                lock.unlock()
                return
            }
            if activeClientID == clientID {
                activeClientID = registeredClients.keys.sorted().last
                nextClient = activeClientID.flatMap { registeredClients[$0] }
                shouldShowConnectedClient = nextClient != nil
            } else {
                nextClient = nil
                shouldShowConnectedClient = false
            }
            // No display channel left to paint anything real — a connected-client banner
            // here would just freeze on stale/misleading content forever once its one-shot
            // paint completes, so this takes priority over the failover above: a banner for
            // a client with no way to reach the screen is worse than the idle diagnostic.
            shouldShowNoClient = displayClientFDs.isEmpty
            lock.unlock()

            daemonLog("client \(clientID) registration removed on disconnect")
            if shouldShowNoClient {
                showNoClient()
            } else if shouldShowConnectedClient, let nextClient {
                showConnectedClient(nextClient)
            }
        }

        func runStartupAnimationThenIdle() {
            runStartupAnimation()
            if shouldDaemonShowIdleSurface() {
                showNoClient()
            }
        }

        private func register(tokens: [String], clientID: Int) -> String {
            guard tokens.count >= 3,
                  let pidValue = Int32(tokens[1]),
                  let name = KKHex.decodeUTF8Hex(tokens[2]),
                  !name.isEmpty else {
                return "err register"
            }
            let client = RegisteredClient(pid: pidValue, name: name)
            lock.lock()
            let tookOverFromAnotherClient = evictOtherSessionsLocked(newClientID: clientID, newPID: pidValue)
            registeredClients[clientID] = client
            activeClientID = clientID
            queuedInputMessages.removeAll()
            queuedMIDIMessages.removeAll()
            lock.unlock()

            daemonLog("client \(clientID) registered name=\(name) pid=\(pidValue)")
            showConnectedClient(client, precededByEviction: tookOverFromAnotherClient)
            return "ok registered"
        }

        private func unregister(clientID: Int) -> String {
            let nextClient: RegisteredClient?
            let shouldShowConnectedClient: Bool
            let shouldShowNoClient: Bool
            lock.lock()
            guard let client = registeredClients.removeValue(forKey: clientID) else {
                lock.unlock()
                return "ok unregistered"
            }
            if activeClientID == clientID {
                activeClientID = registeredClients.keys.sorted().last
                nextClient = activeClientID.flatMap { registeredClients[$0] }
                shouldShowConnectedClient = nextClient != nil
            } else {
                nextClient = nil
                shouldShowConnectedClient = false
            }
            // See the matching comment in disconnect(clientID:): no display channel means
            // no way to paint anything real, so fall back to the idle diagnostic rather
            // than a connected-client banner that would freeze on stale content forever.
            shouldShowNoClient = displayClientFDs.isEmpty
            lock.unlock()

            daemonLog("client \(clientID) unregistered name=\(client.name) pid=\(client.pid)")
            if shouldShowNoClient {
                showNoClient()
            } else if shouldShowConnectedClient, let nextClient {
                showConnectedClient(nextClient)
            }
            return "ok unregistered"
        }

        // The device seam's single construction point: the real libusb device today; the
        // simulator backend hooks in here in sim mode (Phase C), keeping the rest of the
        // reconnect machinery unaware of which kind of device it opened.
        private func openDeviceSession() -> (session: (any KontrolDeviceSession)?, result: KontrolUSBResult) {
            // Simulation mode (transparent to clients): CCD_SIMULATE selects the simulator
            // backend; its value is the socket path, or empty for the default. Everything
            // downstream — reconnect, reactor, socket protocol — is unaware of the choice.
            if let simulate = ProcessInfo.processInfo.environment["CCD_SIMULATE"] {
                let path = simulate.isEmpty ? SimulatorDeviceSession.defaultSocketPath : simulate
                let opened = SimulatorDeviceSession.open(socketPath: path)
                return (opened.session, opened.result)
            }
            let opened = boundProduct.map(LibUSBDeviceSession.open(family:)) ?? LibUSBDeviceSession.open()
            return (opened.session, opened.result)
        }

        private func ensureSession(forceOpen: Bool = false) -> (any KontrolDeviceSession)? {
            lock.lock()
            if let libusbSession {
                lock.unlock()
                return libusbSession
            }
            if systemSleeping {
                lock.unlock()
                daemonTraceLog("hardware session open skipped: system sleeping", group: "usb")
                return nil
            }
            let now = KKTiming.now()
            if !forceOpen, nextSessionOpenAttemptAt > now {
                let remaining = nextSessionOpenAttemptAt - now
                lock.unlock()
                daemonTraceLog("hardware session open skipped: backoff remainingNs=\(remaining)", group: "usb")
                return nil
            }
            lock.unlock()

            sessionIOLock.lockExclusive()
            lock.lock()
            if let libusbSession {
                lock.unlock()
                sessionIOLock.unlock()
                return libusbSession
            }
            if systemSleeping {
                lock.unlock()
                sessionIOLock.unlock()
                daemonTraceLog("hardware session open skipped: system sleeping", group: "usb")
                return nil
            }
            lock.unlock()

            let (session, result) = openDeviceSession()
            let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
            daemonLog("hardware session open status=\(result.status) ep=0x\(String(format: "%02x", result.endpointAddress)) \(message)")
            guard result.status == 0, let session else {
                sessionIOLock.unlock()
                recordSessionOpenFailure()
                return nil
            }

            lock.lock()
            if let existingSession = libusbSession {
                lock.unlock()
                session.close()
                sessionIOLock.unlock()
                return existingSession
            }
            libusbSession = session
            latestMaschineSurfaceInput = nil
            nextSessionOpenAttemptAt = 0
            sessionOpenRetryDelayNs = initialOpenRetryDelayNs
            lock.unlock()
            sessionIOLock.unlock()

            let profile = session.deviceProfile
            daemonLog(
                "device session ready model=\(profile.family.rawValue) product=0x\(String(profile.productID, radix: 16)) midi=\(profile.capabilities.claimsUSBMIDI ? "claimed" : "not-claimed")",
                group: "usb"
            )
            startAsyncTransfersIfNeeded(session)
            return session
        }

        private func recordSessionOpenFailure() {
            let now = KKTiming.now()
            lock.lock()
            nextSessionOpenAttemptAt = now + sessionOpenRetryDelayNs
            sessionOpenRetryDelayNs = min(maxOpenRetryDelayNs, sessionOpenRetryDelayNs * 2)
            let retryAt = nextSessionOpenAttemptAt
            let nextDelay = sessionOpenRetryDelayNs
            lock.unlock()
            daemonDebugLog("hardware session open backoff retryAt=0x\(String(retryAt, radix: 16)) nextDelayNs=\(nextDelay)", group: "usb")
        }

        private func shouldDropSession(after response: String) -> Bool {
            response.hasPrefix("err -1 ")
                || response.hasPrefix("err -4 ")
                || response.hasPrefix("err -5 ")
                || response.hasPrefix("err -6 ")
                || response.hasPrefix("err -9 ")
                || response.hasPrefix("err -10 ")
        }

        @discardableResult
        private func dropSession(_ session: any KontrolDeviceSession, after response: String) -> Bool {
            guard shouldDropSession(after: response) else { return false }
            daemonDebugLog("hardware session drop waiting for exclusive access", group: "usb")
            sessionIOLock.lockExclusive { [self] in
                cancelPendingOutput(session, reason: "device-lost")
            }
            daemonDebugLog("hardware session drop acquired exclusive access", group: "usb")
            lock.lock()
            let shouldClose = libusbSession === session
            if shouldClose {
                libusbSession = nil
                asyncTransfersStarted = false
            }
            lock.unlock()
            if shouldClose {
                session.close()
            }
            sessionIOLock.unlock()
            daemonDebugLog("hardware session drop complete closed=\(shouldClose ? 1 : 0)", group: "usb")
            return shouldClose
        }

        func maintainConnection(forceOpen: Bool = false) -> Bool {
            lock.lock()
            let session = libusbSession
            let sleeping = systemSleeping
            lock.unlock()
            guard !sleeping else { return true }

            if let session {
                sessionIOLock.lockShared()
                lock.lock()
                let isCurrent = libusbSession === session
                lock.unlock()
                guard isCurrent else {
                    sessionIOLock.unlock()
                    return false
                }
                let health = session.health
                sessionIOLock.unlock()
                let message = KKUSBResult(health).message.replacingOccurrences(of: "\n", with: " ")
                if health.status != 0 {
                    daemonLog("hardware session health failed status=\(health.status) \(message); reconnecting", group: "usb", level: .error)
                    notifyDeviceDisconnected()
                    if dropSession(session, after: "err \(health.status) \(message)") {
                        return restoreHardwareAfterReconnect(forceOpen: true)
                    }
                    return false
                }
                return true
            }

            return restoreHardwareAfterReconnect(forceOpen: forceOpen)
        }

        private func notifyDeviceDisconnected() {
            pushToClients("device disconnected @\(String(KKTiming.now(), radix: 16))", kind: .device)
        }

        private func restoreHardwareAfterReconnect(forceOpen: Bool = false) -> Bool {
            guard let session = ensureSession(forceOpen: forceOpen) else { return false }
            daemonLog("hardware session reconnected", group: "usb")
            configureDeviceHostControl(session: session)
            notifyDeviceReconnected()
            if shouldDaemonShowIdleSurface() {
                showNoClient()
            }
            return true
        }

        private func notifyDeviceReconnected() {
            pushToClients("device reconnected @\(String(KKTiming.now(), radix: 16))", kind: .device)
        }

        func prepareForSystemSleep() {
            sessionIOLock.lockExclusive { [self] in
                lock.lock()
                let session = libusbSession
                lock.unlock()
                if let session {
                    cancelPendingOutput(session, reason: "system-sleep")
                }
            }
            lock.lock()
            systemSleeping = true
            nextSessionOpenAttemptAt = 0
            sessionOpenRetryDelayNs = initialOpenRetryDelayNs
            let session = libusbSession
            libusbSession = nil
            asyncTransfersStarted = false
            trackedLibusbFds.removeAll()
            lock.unlock()

            if let session {
                daemonLog("hardware session closed for system sleep", group: "usb")
                session.close()
            }
            sessionIOLock.unlock()
        }

        func noteSystemWake() {
            let shouldInvalidateSession = DaemonReactorScheduler.shouldInvalidateSessionOnSystemWake()
            sessionIOLock.lockExclusive { [self] in
                guard shouldInvalidateSession else { return }
                lock.lock()
                let session = libusbSession
                lock.unlock()
                if let session {
                    cancelPendingOutput(session, reason: "system-wake")
                }
            }
            lock.lock()
            systemSleeping = false
            nextSessionOpenAttemptAt = 0
            sessionOpenRetryDelayNs = initialOpenRetryDelayNs
            let session = shouldInvalidateSession ? libusbSession : nil
            if shouldInvalidateSession {
                libusbSession = nil
                asyncTransfersStarted = false
                trackedLibusbFds.removeAll()
            }
            lock.unlock()

            if let session {
                daemonLog("hardware session invalidated for system wake", group: "usb")
                session.close()
            }
            sessionIOLock.unlock()
        }

        func reconnectDelayNs(now: UInt64 = KKTiming.now()) -> UInt64? {
            lock.lock()
            defer { lock.unlock() }
            guard libusbSession == nil, !systemSleeping else { return nil }
            guard nextSessionOpenAttemptAt > now else { return 0 }
            return nextSessionOpenAttemptAt - now
        }

        // Async transfers stop resubmitting on device loss, but nothing else drops the
        // session — without this check a dead session blocks the reconnect timer forever.
        func sessionDeviceLost() -> Bool {
            lock.lock()
            let session = libusbSession
            lock.unlock()
            guard let session else { return false }
            return session.isDeviceLost
        }

        private func runStartupAnimation() {
            guard let session = ensureSession() else { return }
            prepareIdleSurface(session: session)
        }

        private func configureDeviceHostControl(session: any KontrolDeviceSession) {
            switch session.deviceProfile.family {
                case .kompleteKontrolMK2:
                    configureMK2HostControl(session: session)
                case .maschineMK3:
                    break
            }
        }

        private func prepareIdleSurface(session: any KontrolDeviceSession) {
            switch session.deviceProfile.family {
                case .kompleteKontrolMK2:
                    prepareMK2IdleSurface(session: session)
                case .maschineMK3:
                    daemonLog("MASCHINE MK3 idle surface prepare", group: "maschine-mk3")
                    clearMaschineMK3SurfaceLights(session: session)
                    resetIdleDiagnosticState()
                    writeMK2NoClientDiagnostic(session: session)
            }
        }

        // Host-control mode: all LEDs (function buttons + ribbon included) belong to the
        // host via 0x80, and the ribbon streams raw on report 0x02. The mapping engine and
        // its templates are only re-armed when the daemon hands the device back at shutdown.
        private func configureMK2HostControl(session: any KontrolDeviceSession) {
            writeReport(session: session, reportID: KompleteKontrolMK2Protocol.initReportID, payload: KompleteKontrolMK2Protocol.initModeHostControl)
        }

        private func prepareMK2IdleSurface(session: any KontrolDeviceSession) {
            daemonLog("MK2 idle surface prepare", group: "mk2")
            configureMK2HostControl(session: session)
            clearMK2SurfaceLights(session: session)
            resetIdleDiagnosticState()
            writeMK2NoClientDiagnostic(session: session)
        }

        private func clearMK2SurfaceLights(session: any KontrolDeviceSession) {
            writeReport(session: session, reportID: KompleteKontrolMK2Protocol.buttonLEDReportID, payload: mk2ButtonLEDPayload(fill: 0x00))
            writeReport(session: session, reportID: KompleteKontrolMK2Protocol.lightGuideReportID, payload: mk2LightGuidePayload(fill: 0x00))
        }

        private func clearMaschineMK3SurfaceLights(session: any KontrolDeviceSession) {
            writeReport(
                session: session,
                reportID: MaschineMK3Protocol.buttonLEDReportID,
                payload: MaschineMK3Protocol.clearedButtonLEDPayload()
            )
            writeReport(
                session: session,
                reportID: MaschineMK3Protocol.stripLEDReportID,
                payload: MaschineMK3Protocol.clearedStripLEDPayload()
            )
        }

        private func clearDeviceSurfaceLights(session: any KontrolDeviceSession) {
            switch session.deviceProfile.family {
                case .kompleteKontrolMK2:
                    clearMK2SurfaceLights(session: session)
                case .maschineMK3:
                    clearMaschineMK3SurfaceLights(session: session)
            }
        }

        private func mk2ButtonLEDPayload(fill: UInt8) -> [UInt8] {
            [UInt8](repeating: fill, count: KompleteKontrolMK2Protocol.buttonLEDMapSize)
        }

        private func mk2LightGuidePayload(fill: UInt8) -> [UInt8] {
            [UInt8](repeating: fill, count: KompleteKontrolMK2Protocol.lightGuideKeyMapSize)
        }

        private func mk2RainbowLightGuidePayload(session: any KontrolDeviceSession) -> [UInt8] {
            var payload = mk2LightGuidePayload(fill: 0x00)
            let keyCount = max(0, min(Int(session.keyCount), payload.count))
            guard keyCount > 0 else { return payload }
            for index in 0..<keyCount {
                let colorIndex = UInt8(index % 17)
                payload[index] = (colorIndex << 2) | 0x03
            }
            return payload
        }

        private func shortMK2IdleSummary(_ report: KKMK2InputReport) -> String {
            if let event = report.events.first {
                return mk2IdleSummary(for: event, bytes: report.bytes)
            }
            return "INPUT"
        }

        private func mk2IdleSummary(for event: KKMK2InputEvent, bytes: [UInt8] = []) -> String {
            switch event {
                case let .button(led, pressed):
                    return "\(led.protocolName.uppercased()) \(pressed ? "DOWN" : "UP")"
                case let .knob(index, delta, _):
                    return "KNOB \(index) \(delta >= 0 ? "+" : "")\(delta)"
                case let .jog(direction):
                    return "JOG \(direction.rawValue.uppercased())"
                case .jogCenter:
                    return "JOG CENTER"
                case let .jogTouch(touched):
                    return "JOG TOUCH \(touched ? "ON" : "OFF")"
                case let .strip(position, _):
                    return position.map { "STRIP \($0)" } ?? "STRIP UP"
                case let .jogScroll(delta, value):
                    return "JOG \(delta >= 0 ? "+" : "")\(delta) V\(value)"
                case let .touchEncoder(index, touched):
                    return "TOUCH E\(index) \(touched ? "ON" : "OFF")"
                case let .rawChanged(indices):
                    let values = indices.prefix(3).map { index -> String in
                        guard bytes.indices.contains(index) else { return "\(index)=??" }
                        return "\(index)=\(KKHex.byte(bytes[index]))"
                    }.joined(separator: " ")
                    return "RAW \(values)"
            }
        }

        private func appendMK2IdleLogLocked(timestamp: UInt64, messages: [String]) {
            guard !messages.isEmpty else { return }
            for message in messages {
                idleMK2EventLog.append(MK2IdleLogEntry(timestamp: timestamp, message: message))
            }
            if idleMK2EventLog.count > 80 {
                idleMK2EventLog.removeFirst(idleMK2EventLog.count - 80)
            }
        }

        private func writeMK2Solid(session: any KontrolDeviceSession, screen: UInt8, color: UInt16) {
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return
            }
            let start = KKTiming.now()
            let result = session.fillMK2Display(
                screen: screen,
                x: 0,
                y: 0,
                width: UInt16(KompleteKontrolMK2Protocol.displayWidth),
                height: UInt16(KompleteKontrolMK2Protocol.displayHeight),
                rgb565: color,
                timeoutMs: 1_000
            )
            sessionIOLock.unlock()
            daemonLog("MK2 display fill screen=\(screen) color=0x\(String(format: "%04x", color)) status=\(result.status) elapsed=\(KKTiming.msSince(start))", group: "mk2")
        }

        private func writeMK2IdleSurface(
            session: any KontrolDeviceSession,
            screen0: [String],
            screen1: [String],
            accent0: UInt16,
            accent1: UInt16,
            buttonLabels: [String] = []
        ) {
            let left = makeMK2Frame(lines: screen0, background: 0x0000, foreground: 0xffff, accent: accent0, buttonLabels: Array(buttonLabels.prefix(4)))
            let right = makeMK2Frame(lines: screen1, background: 0x0000, foreground: 0xffff, accent: accent1, buttonLabels: Array(buttonLabels.dropFirst(4).prefix(4)))
            writeMK2Frame(session: session, screen: 0, pixels: left)
            writeMK2Frame(session: session, screen: 1, pixels: right)
        }

        private func writeMK2NoClientDiagnostic(session: any KontrolDeviceSession) {
            lock.lock()
            let hasInput = idleHasReceivedInput
            let surfaceSummary = idleSurfaceSummary
            let midiSummary = idleMIDISummary
            let rawLines = idleRawSurfaceLines
            let log = idleMK2EventLog
            lock.unlock()

            let profile = session.deviceProfile
            let isMaschineMK3 = profile.family == .maschineMK3
            // A client that connects takes the display over immediately, so idle is the only
            // time this screen is free to show identity instead of "NO CLIENT" — the firmware
            // revision a client would otherwise have to ask for via deviceInfo.
            let title = "\(profile.name) \(KKDeviceInfo.formatBCDVersion(session.firmwareVersion))"
            let left = makeMK2IdleStatusFrame(
                hasInput: hasInput,
                surfaceSummary: surfaceSummary,
                midiSummary: midiSummary,
                rawLines: rawLines,
                title: title
            )
            let right = MK2IdleArtwork.frameBeforeFirstEvent(
                idleRightArtworkFrame,
                eventCount: log.count
            ) ?? makeMK2IdleLogFrame(
                log,
                hasInput: hasInput,
                waitingHint: isMaschineMK3
                    ? "PRESS CONTROLS OR PADS; RAW MODE"
                    : "CMD-CLICK ENCODERS FOR TOUCH ONLY"
            )
            writeMK2Frame(session: session, screen: 0, pixels: left)
            writeMK2Frame(session: session, screen: 1, pixels: right)
        }

        private func writeMK2Frame(session: any KontrolDeviceSession, screen: UInt8, pixels: [UInt16]) {
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return
            }
            let start = KKTiming.now()
            let result = session.writeMK2DisplayPixels(
                screen: screen,
                x: 0,
                y: 0,
                width: UInt16(KompleteKontrolMK2Protocol.displayWidth),
                height: UInt16(KompleteKontrolMK2Protocol.displayHeight),
                pixels: pixels,
                timeoutMs: 1_000)
            sessionIOLock.unlock()
            daemonLog("MK2 display frame screen=\(screen) status=\(result.status) elapsed=\(KKTiming.msSince(start))", group: "mk2")
        }

        private func writeMK2FrameRect(
            session: any KontrolDeviceSession,
            screen: UInt8,
            x: UInt16,
            y: UInt16,
            width: UInt16,
            height: UInt16,
            pixels: [UInt16]
        ) {
            guard pixels.count == Int(width) * Int(height) else { return }
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return
            }
            let start = KKTiming.now()
            let result = session.writeMK2DisplayPixels(
                screen: screen,
                x: x,
                y: y,
                width: width,
                height: height,
                pixels: pixels,
                timeoutMs: 1_000)
            sessionIOLock.unlock()
            daemonLog("MK2 display rect screen=\(screen) rect=\(x),\(y) \(width)x\(height) status=\(result.status) elapsed=\(KKTiming.msSince(start))", group: "mk2")
        }

        private func writeMK2ConnectedClientTitle(session: any KontrolDeviceSession, client: RegisteredClient) {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let frame = makeMK2ConnectedClientFrame(client)
            writeMK2FrameRect(
                session: session,
                screen: 0,
                x: 0,
                y: 0,
                width: UInt16(width),
                height: 10,
                pixels: mk2FrameRectPixels(frame, x: 0, y: 0, width: width, height: 10)
            )
            writeMK2FrameRect(
                session: session,
                screen: 0,
                x: 0,
                y: 18,
                width: UInt16(width),
                height: 38,
                pixels: mk2FrameRectPixels(frame, x: 0, y: 18, width: width, height: 38)
            )
        }

        private func makeMK2ConnectedClientFrame(_ client: RegisteredClient) -> [UInt16] {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let height = KompleteKontrolMK2Protocol.displayHeight
            var pixels = [UInt16](repeating: 0x0000, count: width * height)
            fillMK2Rect(x: 0, y: 0, width: width, height: 10, color: MK2DaemonChrome.clientConnected, pixels: &pixels)

            let pid = "\(client.pid)"
            let pidScale = 2
            let pidWidth = mk2TextPixelWidth(pid, scale: pidScale)
            let pidX = max(28, width - 28 - pidWidth)
            let nameMaxWidth = max(80, pidX - 42)
            drawMK2Text(mk2ConnectedClientName(client, maxWidth: nameMaxWidth), x: 28, y: 24, scale: 3, color: 0xffff, maxWidth: nameMaxWidth, pixels: &pixels)
            drawMK2Text(pid, x: pidX, y: 32, scale: pidScale, color: 0x8410, pixels: &pixels)
            return pixels
        }

        private func mk2FrameRectPixels(_ frame: [UInt16], x: Int, y: Int, width rectWidth: Int, height rectHeight: Int) -> [UInt16] {
            let frameWidth = KompleteKontrolMK2Protocol.displayWidth
            let frameHeight = KompleteKontrolMK2Protocol.displayHeight
            guard x >= 0,
                  y >= 0,
                  rectWidth > 0,
                  rectHeight > 0,
                  x + rectWidth <= frameWidth,
                  y + rectHeight <= frameHeight,
                  frame.count == frameWidth * frameHeight else {
                return []
            }
            var rect: [UInt16] = []
            rect.reserveCapacity(rectWidth * rectHeight)
            for row in y..<(y + rectHeight) {
                let start = row * frameWidth + x
                rect.append(contentsOf: frame[start..<(start + rectWidth)])
            }
            return rect
        }

        private func beginMK2ClientHandoffPause() {
            let generation: UInt64
            lock.lock()
            clientHandoffGeneration &+= 1
            generation = clientHandoffGeneration
            clientHandoffUntilNs = KKTiming.now() &+ clientHandoffPauseNs
            lock.unlock()

            stateReportQueue.async { [weak self] in
                self?.runMK2ClientHandoffLightGuideSlide(generation: generation)
            }
        }

        private func runMK2ClientHandoffLightGuideSlide(generation: UInt64) {
            let frames = 24
            let sleepUsec = useconds_t(max(1, clientHandoffPauseNs / UInt64(frames) / 1_000))
            for frame in 0..<frames {
                guard isCurrentClientHandoff(generation: generation) else { return }
                performStateReportWrite(
                    reportID: KompleteKontrolMK2Protocol.lightGuideReportID,
                    payload: mk2ClientHandoffLightGuidePayload(frame: frame, frameCount: frames)
                )
                usleep(sleepUsec)
            }
            guard isCurrentClientHandoff(generation: generation) else { return }
            performStateReportWrite(
                reportID: KompleteKontrolMK2Protocol.lightGuideReportID,
                payload: [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.lightGuideKeyMapSize)
            )
        }

        private func isCurrentClientHandoff(generation: UInt64) -> Bool {
            lock.lock()
            let isCurrent = clientHandoffGeneration == generation
            lock.unlock()
            return isCurrent
        }

        private func mk2ClientHandoffLightGuidePayload(frame: Int, frameCount: Int) -> [UInt8] {
            var payload = [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.lightGuideKeyMapSize)
            let keyCount = currentMK2LightGuideKeyCount()
            guard keyCount > 0 else { return payload }
            let cometWidth = min(7, max(1, keyCount))
            let span = max(1, keyCount + cometWidth - 1)
            let head = (frame * span) / max(1, frameCount - 1)
            let color = KompleteKontrolSSeriesMK2.paletteCode(for: .hsv(132, 0.72, 0.86))
            for offset in 0..<cometWidth {
                let index = head - offset
                guard (0..<keyCount).contains(index), payload.indices.contains(index) else { continue }
                payload[index] = color
            }
            return payload
        }

        /// Physical Pad 1...16 reading order, expressed as MK3 hardware indices — the
        /// bench-verified mapping also encoded in `MaschineMK3PadLED`: Pads 1-4 are hardware
        /// indices 12-15, 5-8 are 8-11, 9-12 are 4-7, 13-16 are 0-3.
        private static let mk3PhysicalPadHardwareIndexOrder: [Int] = [
            12, 13, 14, 15,
            8, 9, 10, 11,
            4, 5, 6, 7,
            0, 1, 2, 3,
        ]

        private func beginMK3ClientHandoffPause() {
            let generation: UInt64
            lock.lock()
            clientHandoffGeneration &+= 1
            generation = clientHandoffGeneration
            clientHandoffUntilNs = KKTiming.now() &+ clientHandoffPauseNs
            lock.unlock()

            stateReportQueue.async { [weak self] in
                self?.runMK3ClientHandoffPadChase(generation: generation)
            }
        }

        private func runMK3ClientHandoffPadChase(generation: UInt64) {
            let order = Self.mk3PhysicalPadHardwareIndexOrder
            let sleepUsec = useconds_t(max(1, clientHandoffPauseNs / UInt64(order.count) / 1_000))
            for hardwareIndex in order {
                guard isCurrentClientHandoff(generation: generation) else { return }
                performStateReportWrite(
                    reportID: MaschineMK3Protocol.stripLEDReportID,
                    payload: mk3ClientHandoffPadLEDPayload(litHardwareIndex: hardwareIndex)
                )
                usleep(sleepUsec)
            }
            guard isCurrentClientHandoff(generation: generation) else { return }
            performStateReportWrite(
                reportID: MaschineMK3Protocol.stripLEDReportID,
                payload: MaschineMK3Protocol.clearedStripLEDPayload()
            )
        }

        private func mk3ClientHandoffPadLEDPayload(litHardwareIndex: Int) -> [UInt8] {
            var payload = MaschineMK3Protocol.clearedStripLEDPayload()
            if let led = MaschineMK3PadLED(hardwareIndex: litHardwareIndex), payload.indices.contains(led.rawValue) {
                payload[led.rawValue] = MaschineMK3Protocol.whiteColorLEDValue
            }
            return payload
        }

        private func currentMK2LightGuideKeyCount() -> Int {
            lock.lock()
            let count = libusbSession.map { Int($0.keyCount) } ?? KompleteKontrolMK2Protocol.lightGuideKeyMapSize
            lock.unlock()
            return max(0, min(count, KompleteKontrolMK2Protocol.lightGuideKeyMapSize))
        }

        private func makeMK2IdleStatusFrame(
            hasInput: Bool,
            surfaceSummary: String,
            midiSummary: String,
            rawLines: [String],
            title: String = "NO CLIENT",
            chromeColor: UInt16? = nil
        ) -> [UInt16] {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let height = KompleteKontrolMK2Protocol.displayHeight
            var pixels = [UInt16](repeating: 0x0000, count: width * height)
            fillMK2Rect(
                x: 0,
                y: 0,
                width: width,
                height: 10,
                color: chromeColor ?? mk2IdleChromeColor(hasInput: hasInput),
                pixels: &pixels
            )
            fillMK2Rect(x: 0, y: height - 10, width: width, height: 10, color: MK2DaemonChrome.footer, pixels: &pixels)

            let titleScale = title.count > 18 ? 2 : 3
            drawMK2Text(title, x: 28, y: 24, scale: titleScale, color: 0xffff, maxWidth: 420, pixels: &pixels)
            drawMK2Text("CCD \(KompleteKontrolLibUSBServer.daemonVersion)", x: 28, y: 62, scale: 2, color: 0x8410, pixels: &pixels)
            drawMK2Text("GIT \(idleRevisionSummary.hash)\(idleRevisionSummary.dirtySuffix)", x: 28, y: 84, scale: 2, color: 0x8410, maxWidth: 420, pixels: &pixels)

            drawMK2Text("LATEST SURFACE", x: 28, y: 120, scale: 1, color: 0x07ff, pixels: &pixels)
            drawMK2Text(hasInput ? surfaceSummary : "PRESS SURFACE FOR HID TEST", x: 28, y: 136, scale: 2, color: 0xffff, maxWidth: 420, pixels: &pixels)
            drawMK2Text("MIDI", x: 28, y: 172, scale: 1, color: 0x07e0, pixels: &pixels)
            drawMK2Text(midiSummary, x: 28, y: 188, scale: 2, color: 0xdefb, maxWidth: 420, pixels: &pixels)

            let visibleRawLines = Array(rawLines.suffix(3))
            if visibleRawLines.isEmpty {
                drawMK2Text("RAW --", x: 28, y: 218, scale: 1, color: 0x8410, maxWidth: 420, pixels: &pixels)
            } else {
                for (index, rawLine) in visibleRawLines.enumerated() {
                    let color: UInt16 = index == visibleRawLines.count - 1 ? 0xbdf7 : 0x8410
                    drawMK2Text(rawLine, x: 28, y: 216 + index * 12, scale: 1, color: color, maxWidth: 420, pixels: &pixels)
                }
            }
            return pixels
        }

        private func makeMK2IdleLogFrame(
            _ log: [MK2IdleLogEntry],
            hasInput: Bool,
            waitingHint: String = "CMD-CLICK ENCODERS FOR TOUCH ONLY"
        ) -> [UInt16] {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let height = KompleteKontrolMK2Protocol.displayHeight
            var pixels = [UInt16](repeating: 0x0000, count: width * height)
            fillMK2Rect(x: 0, y: 0, width: width, height: 10, color: mk2IdleChromeColor(hasInput: hasInput), pixels: &pixels)
            fillMK2Rect(x: 0, y: height - 10, width: width, height: 10, color: MK2DaemonChrome.footer, pixels: &pixels)
            drawMK2Text("EVENT LOG", x: 18, y: 18, scale: 3, color: 0xffff, pixels: &pixels)
            drawMK2Text("TIME", x: 18, y: 48, scale: 1, color: 0x8410, pixels: &pixels)
            drawMK2Text("EVENT", x: 92, y: 48, scale: 1, color: 0x8410, pixels: &pixels)
            strokeMK2Rect(x: 12, y: 42, width: width - 24, height: height - 60, color: 0x39e7, pixels: &pixels)

            let visible = Array(log.suffix(19))
            if visible.isEmpty {
                drawMK2Text("WAITING FOR EVENTS", x: 32, y: 116, scale: 2, color: 0x8410, pixels: &pixels)
                drawMK2Text(waitingHint, x: 32, y: 146, scale: 1, color: 0x8410, pixels: &pixels)
                return pixels
            }

            let firstY = 62
            let rowStep = 10
            for (index, entry) in visible.enumerated() {
                let y = firstY + index * rowStep
                let isLatest = index == visible.count - 1
                let timeColor: UInt16 = isLatest ? 0x07ff : 0x8410
                let eventColor: UInt16 = isLatest ? 0xffff : 0xbdf7
                drawMK2Text(mk2IdleTimestamp(entry.timestamp), x: 18, y: y, scale: 1, color: timeColor, pixels: &pixels)
                drawMK2Text(entry.message, x: 92, y: y, scale: 1, color: eventColor, maxWidth: width - 110, pixels: &pixels)
            }
            return pixels
        }

        private func mk2IdleChromeColor(hasInput: Bool) -> UInt16 {
            hasInput ? MK2DaemonChrome.idleInput : MK2DaemonChrome.noClientBooted
        }

        private func mk2IdleTimestamp(_ timestamp: UInt64) -> String {
            let ms = timestamp / 1_000_000
            return String(format: "%03llu.%03llu", (ms / 1_000) % 1_000, ms % 1_000)
        }

        private func fillMK2Rect(x: Int, y: Int, width rectWidth: Int, height rectHeight: Int, color: UInt16, pixels: inout [UInt16]) {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let height = KompleteKontrolMK2Protocol.displayHeight
            let minX = max(0, x)
            let minY = max(0, y)
            let maxX = min(width, x + rectWidth)
            let maxY = min(height, y + rectHeight)
            guard minX < maxX, minY < maxY else { return }
            for py in minY..<maxY {
                for px in minX..<maxX {
                    pixels[py * width + px] = color
                }
            }
        }

        private func strokeMK2Rect(x: Int, y: Int, width: Int, height: Int, color: UInt16, pixels: inout [UInt16]) {
            fillMK2Rect(x: x, y: y, width: width, height: 1, color: color, pixels: &pixels)
            fillMK2Rect(x: x, y: y + height - 1, width: width, height: 1, color: color, pixels: &pixels)
            fillMK2Rect(x: x, y: y, width: 1, height: height, color: color, pixels: &pixels)
            fillMK2Rect(x: x + width - 1, y: y, width: 1, height: height, color: color, pixels: &pixels)
        }

        private func drawMK2Text(_ text: String, x: Int, y: Int, scale: Int, color: UInt16, maxWidth: Int? = nil, pixels: inout [UInt16]) {
            let scale = max(1, scale)
            let glyphWidth = 5 * scale
            let spacing = 2 * scale
            let limit = maxWidth.map { x + $0 } ?? KompleteKontrolMK2Protocol.displayWidth
            var cursor = x
            for char in text.uppercased() {
                if cursor >= limit { break }
                if char == " " {
                    cursor += 3 * scale + spacing
                    continue
                }
                drawMK2Glyph(char, x: cursor, y: y, scale: scale, color: color, pixels: &pixels)
                cursor += glyphWidth + spacing
            }
        }

        private func mk2ConnectedClientName(_ client: RegisteredClient, maxWidth: Int) -> String {
            var name = client.name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if name.isEmpty {
                name = "CLIENT"
            }
            let scale = 3
            if mk2TextPixelWidth(name, scale: scale) <= maxWidth {
                return name
            }
            while !name.isEmpty {
                let candidate = "\(name)..."
                if mk2TextPixelWidth(candidate, scale: scale) <= maxWidth {
                    return candidate
                }
                name.removeLast()
            }
            return ""
        }

        private func mk2TextPixelWidth(_ text: String, scale: Int) -> Int {
            let scale = max(1, scale)
            let spacing = 2 * scale
            let units = text.uppercased().reduce(0) { width, char in
                width + (char == " " ? 3 * scale : 5 * scale) + spacing
            }
            return max(0, units - spacing)
        }

        private func makeMK2Frame(lines: [String], background: UInt16, foreground: UInt16, accent: UInt16, buttonLabels: [String] = []) -> [UInt16] {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let height = KompleteKontrolMK2Protocol.displayHeight
            var pixels = [UInt16](repeating: background, count: width * height)

            for y in 0..<height {
                let inTop = y < 10
                let inBottom = y >= height - 10
                if inTop || inBottom {
                    for x in 0..<width {
                        pixels[y * width + x] = accent
                    }
                }
            }

            // Small-font labels directly under the four physical function buttons above
            // this display: one 120px slot per button, scale 2 (10x14px glyphs).
            let hasLabels = buttonLabels.contains { !$0.isEmpty }
            if hasLabels {
                let labelScale = 2
                let labelY = 16
                let slotWidth = width / 4
                for (slot, label) in buttonLabels.prefix(4).enumerated() where !label.isEmpty {
                    let chars = Array(label.uppercased())
                    let charAdvance = 5 * labelScale + labelScale
                    let labelWidth = chars.reduce(0) { total, char in
                        total + (char == " " ? 3 * labelScale + labelScale : charAdvance)
                    } - labelScale
                    var x = slot * slotWidth + max(2, (slotWidth - max(0, labelWidth)) / 2)
                    for char in chars {
                        if char == " " {
                            x += 3 * labelScale + labelScale
                            continue
                        }
                        drawMK2Glyph(char, x: x, y: labelY, scale: labelScale, color: foreground, pixels: &pixels)
                        x += charAdvance
                    }
                }
            }

            let sanitized = lines.prefix(2).map { $0.uppercased() }
            let maxUnits = sanitized
                .map { line in
                    Array(line).reduce(0) { units, char in
                        units + (char == " " ? 5 : 7)
                    }
                }
                .max() ?? 1
            // Long lines (raw hex dumps) drop to scale 2 instead of overflowing the panel.
            let scale = max(2, min(8, (width - 32) / max(1, maxUnits)))
            let glyphWidth = 5 * scale
            let glyphHeight = 7 * scale
            let spacing = 2 * scale
            let lineGap = 22
            let totalHeight = sanitized.isEmpty ? 0 : sanitized.count * glyphHeight + max(0, sanitized.count - 1) * lineGap
            var y = max(hasLabels ? 38 : 24, (height - totalHeight) / 2)
            for line in sanitized {
                let chars = Array(line)
                let lineWidth = chars.reduce(0) { width, char in
                    width + (char == " " ? 3 * scale : glyphWidth) + spacing
                } - spacing
                var x = max(12, (KompleteKontrolMK2Protocol.displayWidth - max(0, lineWidth)) / 2)
                for char in chars {
                    if char == " " {
                        x += 3 * scale + spacing
                        continue
                    }
                    drawMK2Glyph(char, x: x, y: y, scale: scale, color: foreground, pixels: &pixels)
                    x += glyphWidth + spacing
                }
                y += glyphHeight + lineGap
            }
            return pixels
        }

        private func drawMK2Glyph(_ char: Character, x originX: Int, y originY: Int, scale: Int, color: UInt16, pixels: inout [UInt16]) {
            let width = KompleteKontrolMK2Protocol.displayWidth
            let height = KompleteKontrolMK2Protocol.displayHeight
            let rows = mk2GlyphRows(char)
            for row in 0..<rows.count {
                let bits = rows[row]
                for column in 0..<5 where (bits & (1 << (4 - column))) != 0 {
                    let x0 = originX + column * scale
                    let y0 = originY + row * scale
                    for py in y0..<(y0 + scale) where py >= 0 && py < height {
                        for px in x0..<(x0 + scale) where px >= 0 && px < width {
                            pixels[py * width + px] = color
                        }
                    }
                }
            }
        }

        private func mk2GlyphRows(_ char: Character) -> [UInt8] {
            switch char {
                case "+": return [0x00, 0x04, 0x04, 0x1f, 0x04, 0x04, 0x00]
                case "-": return [0x00, 0x00, 0x00, 0x1f, 0x00, 0x00, 0x00]
                case ".": return [0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x0c]
                case ":": return [0x00, 0x0c, 0x0c, 0x00, 0x0c, 0x0c, 0x00]
                case "#": return [0x0a, 0x0a, 0x1f, 0x0a, 0x1f, 0x0a, 0x0a]
                case "(": return [0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02]
                case ")": return [0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08]
                case "0": return [0x0e, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0e]
                case "1": return [0x04, 0x0c, 0x04, 0x04, 0x04, 0x04, 0x0e]
                case "2": return [0x0e, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1f]
                case "3": return [0x1e, 0x01, 0x01, 0x0e, 0x01, 0x01, 0x1e]
                case "4": return [0x02, 0x06, 0x0a, 0x12, 0x1f, 0x02, 0x02]
                case "5": return [0x1f, 0x10, 0x10, 0x1e, 0x01, 0x01, 0x1e]
                case "6": return [0x0e, 0x10, 0x10, 0x1e, 0x11, 0x11, 0x0e]
                case "7": return [0x1f, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08]
                case "8": return [0x0e, 0x11, 0x11, 0x0e, 0x11, 0x11, 0x0e]
                case "9": return [0x0e, 0x11, 0x11, 0x0f, 0x01, 0x01, 0x0e]
                case "A": return [0x0e, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11]
                case "B": return [0x1e, 0x11, 0x11, 0x1e, 0x11, 0x11, 0x1e]
                case "C": return [0x0e, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0e]
                case "D": return [0x1e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1e]
                case "E": return [0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x1f]
                case "F": return [0x1f, 0x10, 0x10, 0x1e, 0x10, 0x10, 0x10]
                case "G": return [0x0e, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0f]
                case "H": return [0x11, 0x11, 0x11, 0x1f, 0x11, 0x11, 0x11]
                case "I": return [0x0e, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0e]
                case "J": return [0x01, 0x01, 0x01, 0x01, 0x11, 0x11, 0x0e]
                case "K": return [0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11]
                case "L": return [0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1f]
                case "M": return [0x11, 0x1b, 0x15, 0x15, 0x11, 0x11, 0x11]
                case "N": return [0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11]
                case "O": return [0x0e, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e]
                case "P": return [0x1e, 0x11, 0x11, 0x1e, 0x10, 0x10, 0x10]
                case "Q": return [0x0e, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0d]
                case "R": return [0x1e, 0x11, 0x11, 0x1e, 0x14, 0x12, 0x11]
                case "S": return [0x0f, 0x10, 0x10, 0x0e, 0x01, 0x01, 0x1e]
                case "T": return [0x1f, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04]
                case "U": return [0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0e]
                case "V": return [0x11, 0x11, 0x11, 0x11, 0x11, 0x0a, 0x04]
                case "W": return [0x11, 0x11, 0x11, 0x15, 0x15, 0x1b, 0x11]
                case "X": return [0x11, 0x11, 0x0a, 0x04, 0x0a, 0x11, 0x11]
                case "Y": return [0x11, 0x11, 0x0a, 0x04, 0x04, 0x04, 0x04]
                case "Z": return [0x1f, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1f]
                default: return [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
            }
        }

        private func showConnectedClient(_ client: RegisteredClient, precededByEviction: Bool = false) {
            guard daemonSurfaceEnabled else { return }
            guard let session = ensureSession() else { return }
            // A takeover overlays only the title bar; without repainting the idle background
            // first, the evicted client's stale content would stay visible underneath the
            // new title, instead of the clean NO CLIENT -> connected transition a fresh
            // connect already shows.
            if precededByEviction {
                writeMK2NoClientDiagnostic(session: session)
            }
            writeMK2ConnectedClientTitle(session: session, client: client)
            if session.deviceProfile.capabilities.hasLightGuide {
                beginMK2ClientHandoffPause()
            } else if session.deviceProfile.family == .maschineMK3 {
                // MK3 has no light guide to sweep, so the equivalent handoff greeting is a
                // one-shot chase across the pad LEDs instead.
                beginMK3ClientHandoffPause()
            }
        }

        private func showNoClient() {
            guard shouldDaemonShowIdleSurface() else { return }
            guard let session = ensureSession() else { return }
            clearDeviceSurfaceLights(session: session)
            resetIdleDiagnosticState()
            writeMK2NoClientDiagnostic(session: session)
        }

        private func shouldDaemonShowIdleSurface() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return daemonSurfaceEnabled && registeredClients.isEmpty && clientFDs.isEmpty && eventClientFDs.isEmpty && displayClientFDs.isEmpty
        }

        private func resetIdleDiagnosticState() {
            lock.lock()
            idleSurfacePreviousReport = nil
            idleMaschinePreviousReports.removeAll(keepingCapacity: true)
            idleSurfaceSummary = "PRESS ANY SURFACE"
            idleMIDISummary = libusbSession?.deviceProfile.capabilities.claimsUSBMIDI == true
                ? "OR MIDI KEY FOR TEST"
                : "NOT CLAIMED"
            idleHasReceivedInput = false
            idleMK2ButtonLEDs = [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.buttonLEDMapSize)
            idleMK2LightGuide = [UInt8](repeating: 0, count: KompleteKontrolMK2Protocol.lightGuideKeyMapSize)
            idleMaschineButtonLEDs = MaschineMK3Protocol.clearedButtonLEDPayload()
            idleMaschineStripPadLEDs = MaschineMK3Protocol.clearedStripLEDPayload()
            idleMaschineTouchPositions = [Int?](repeating: nil, count: 2)
            idleMaschinePadState = MaschineMK3PadStateTracker()
            idleMK2JogTouched = false
            idleMK2JogActiveLEDs = []
            idleRawSurfaceLines = []
            idleMK2EventLog = []
            clientHandoffGeneration &+= 1
            clientHandoffUntilNs = 0
            pendingDisplayBlits.removeAll(keepingCapacity: true)
            pendingStateReports.removeAll(keepingCapacity: true)
            pendingStateReportOrder.removeAll(keepingCapacity: true)
            idleDiagnosticNeedsFlush = false
            idleDiagnosticNeedsLightGuideFlush = false
            idleDiagnosticNeedsButtonLEDFlush = false
            idleDiagnosticDrainScheduled = false
            idleDiagnosticDisplayScheduled = false
            idleDiagnosticFlushGate.reset()
            lock.unlock()
        }

        private func acknowledgeIdleSurfaceInput(_ bytes: [UInt8]) {
            guard shouldDaemonShowIdleSurface() else { return }
            lock.lock()
            let family = libusbSession?.deviceProfile.family
            lock.unlock()
            switch family {
                case .kompleteKontrolMK2:
                    acknowledgeIdleMK2SurfaceInput(bytes)
                case .maschineMK3:
                    acknowledgeIdleMaschineMK3SurfaceInput(bytes)
                case nil:
                    break
            }
        }

        private func acknowledgeIdleMaschineMK3SurfaceInput(_ bytes: [UInt8]) {
            let timestamp = KKTiming.now()
            let reportID = bytes.first

            lock.lock()
            let previous = reportID.flatMap { idleMaschinePreviousReports[$0] }
            if let reportID {
                idleMaschinePreviousReports[reportID] = bytes
            }
            if previous == bytes {
                lock.unlock()
                return
            }

            let observation = MaschineMK3InputReportDecoder.observe(previous: previous, current: bytes)
            let surfaceEvents = observation.kind == .surface
                ? MaschineMK3InputReportDecoder.surfaceEvents(previous: previous, current: bytes)
                : []
            let padInputs = observation.kind == .pads
                ? MaschineMK3InputReportDecoder.padInputs(in: bytes)
                : []
            let padEvents = observation.kind == .pads
                ? idleMaschinePadState.events(for: padInputs)
                : []
            let reportName = observation.kind.rawValue.uppercased()
            let summary: String
            let logMessages: [String]
            if let expectedLength = observation.expectedLength,
               expectedLength != observation.actualLength {
                summary = "\(reportName) LEN \(observation.actualLength)/\(expectedLength)"
                logMessages = [summary]
            } else if observation.kind == .pads {
                let records = MaschineMK3InputReportDecoder.padRecords(in: bytes)
                let undecodedRecords = records.filter {
                    !$0.isKnownNeutralSentinel && $0.inputValue == nil
                }
                if let event = padEvents.first {
                    summary = event.description.uppercased()
                    logMessages = padEvents.prefix(8).map { $0.description.uppercased() }
                } else if padInputs.isEmpty, !undecodedRecords.isEmpty {
                    let preview = undecodedRecords.prefix(3).map { record in
                        record.bytes.map(KKHex.byte).joined(separator: "/")
                    }.joined(separator: " ")
                    summary = "PADS RAW \(preview)"
                    logMessages = [summary]
                } else {
                    lock.unlock()
                    return
                }
            } else if let event = surfaceEvents.first {
                summary = event.description.uppercased()
                logMessages = surfaceEvents.map { $0.description.uppercased() }
            } else if observation.changedIndices.isEmpty {
                summary = "\(reportName) SNAPSHOT \(observation.actualLength)B"
                logMessages = [summary]
            } else {
                let changed = observation.changedIndices.prefix(8).map(String.init).joined(separator: ",")
                let suffix = observation.changedIndices.count > 8 ? ",..." : ""
                summary = "\(reportName) CHG \(changed)\(suffix)"
                logMessages = [summary]
            }

            idleHasReceivedInput = true
            idleSurfaceSummary = summary
            idleRawSurfaceLines.append(mk2IdleRawLine(bytes))
            if idleRawSurfaceLines.count > 3 {
                idleRawSurfaceLines.removeFirst(idleRawSurfaceLines.count - 3)
            }
            for event in surfaceEvents {
                updateIdleMaschineMK3LEDs(for: event)
            }
            for event in padEvents {
                updateIdleMaschineMK3PadLED(for: event)
            }
            appendMK2IdleLogLocked(timestamp: timestamp, messages: logMessages)
            idleDiagnosticNeedsFlush = true
            lock.unlock()
        }

        /// Called with `lock` held. NO CLIENT deliberately mirrors only controls
        /// whose output slot is documented; ambiguous input bits are log-only.
        private func updateIdleMaschineMK3LEDs(for event: MaschineMK3SurfaceEvent) {
            switch event {
                case let .button(button, pressed):
                    guard let led = button.led else { return }
                    let index = led.rawValue
                    guard idleMaschineButtonLEDs.indices.contains(index) else { return }
                    let value = pressed ? led.pressedEchoValue : 0
                    guard idleMaschineButtonLEDs[index] != value else { return }
                    idleMaschineButtonLEDs[index] = value
                    idleDiagnosticNeedsButtonLEDFlush = true
                case let .touchStrip(finger, position):
                    let fingerIndex = finger - 1
                    guard idleMaschineTouchPositions.indices.contains(fingerIndex) else { return }
                    idleMaschineTouchPositions[fingerIndex] = position
                    renderIdleMaschineMK3StripLEDs()
                case .encoder, .encoderTouch, .analog, .rawChanged:
                    break
            }
        }

        /// Called with `lock` held. The hardware-index-to-LED ordering and the
        /// explicit strike/release lifecycle are bench-verified.
        private func updateIdleMaschineMK3PadLED(for event: MaschineMK3PadEvent) {
            guard let led = MaschineMK3PadLED(hardwareIndex: event.hardwareIndex) else { return }
            let index = led.rawValue
            guard idleMaschineStripPadLEDs.indices.contains(index) else { return }
            let value = event.phase != .up
                ? MaschineMK3Protocol.whiteColorLEDValue
                : 0
            guard idleMaschineStripPadLEDs[index] != value else { return }
            idleMaschineStripPadLEDs[index] = value
            idleDiagnosticNeedsLightGuideFlush = true
        }

        /// Called with `lock` held. Both source-documented finger fields are
        /// retained so two simultaneous contacts can light two ribbon positions.
        private func renderIdleMaschineMK3StripLEDs() {
            var next = idleMaschineStripPadLEDs
            for index in 0..<MaschineMK3Protocol.stripLEDCount {
                next[index] = 0
            }
            for position in idleMaschineTouchPositions.compactMap({ $0 }) {
                guard let index = MaschineMK3Protocol.stripLEDIndex(for: position) else { continue }
                next[index] = MaschineMK3Protocol.whiteColorLEDValue
            }
            guard next != idleMaschineStripPadLEDs else { return }
            idleMaschineStripPadLEDs = next
            idleDiagnosticNeedsLightGuideFlush = true
        }

        private func currentMK2LightGuideNoteOffset() -> Int? {
            lock.lock()
            let productID = libusbSession?.productID
            lock.unlock()
            guard let productID,
                  let model = KompleteKontrolDeviceModel.productID(Int(productID)) else {
                return nil
            }
            return model.lightGuideNoteOffset
        }

        private func acknowledgeIdleMK2SurfaceInput(_ bytes: [UInt8]) {
            // 0xAA controller mirrors flood at input rate and carry no news for the idle ack.
            guard bytes.first != KompleteKontrolMK2Protocol.controllerMirrorReportID else { return }
            let timestamp = KKTiming.now()
            let previous: [UInt8]?
            let events: [KKMK2InputEvent]
            lock.lock()
            previous = idleSurfacePreviousReport
            events = KKMK2InputReportDecoder.eventsForReport(previous: previous, current: bytes)
            if bytes.first == UInt8(KompleteKontrolMK2Protocol.inputReportID) {
                idleSurfacePreviousReport = bytes
            }
            if events.isEmpty, previous != nil, previous == bytes {
                lock.unlock()
                return
            }
            idleHasReceivedInput = true
            idleRawSurfaceLines.append(mk2IdleRawLine(bytes))
            if idleRawSurfaceLines.count > 3 {
                idleRawSurfaceLines.removeFirst(idleRawSurfaceLines.count - 3)
            }
            let report = KKMK2InputReport(bytes: bytes, previous: previous, events: events, receptionTimestamp: timestamp)
            idleSurfaceSummary = events.isEmpty ? idleRawSurfaceSummary(bytes) : shortMK2IdleSummary(report)
            appendMK2IdleLogLocked(
                timestamp: timestamp,
                messages: events.isEmpty ? [idleRawSurfaceSummary(bytes)] : events.map { mk2IdleSummary(for: $0, bytes: bytes) }
            )
            if idleMIDISummary == "OR MIDI KEY FOR TEST" {
                idleMIDISummary = "--"
            }
            for event in events {
                updateIdleMK2ControlLEDs(for: event)
            }
            idleDiagnosticNeedsFlush = true
            lock.unlock()
        }

        private func acknowledgeIdleMIDIInput(_ bytes: [UInt8], timestamp: UInt64) {
            guard shouldDaemonShowIdleSurface() else { return }
            lock.lock()
            let hasLightGuide = libusbSession?.deviceProfile.capabilities.hasLightGuide == true
            lock.unlock()
            guard hasLightGuide else { return }
            let lightGuideNoteOffset = currentMK2LightGuideNoteOffset()
            let events = KKUSBMIDIParser.events(bytes, receptionTimestamp: timestamp)
            guard !events.isEmpty || !bytes.isEmpty else { return }

            lock.lock()
            idleHasReceivedInput = true
            idleMIDISummary = events.first.map(idleMIDISummary(for:)) ?? idleRawMIDISummary(bytes)
            appendMK2IdleLogLocked(
                timestamp: timestamp,
                messages: events.isEmpty ? [idleRawMIDISummary(bytes)] : events.map { "MIDI \(idleMIDISummary(for: $0))" }
            )
            if idleSurfaceSummary == "PRESS ANY SURFACE" {
                idleSurfaceSummary = "--"
            }
            for event in events {
                updateIdleMK2LightGuide(for: event, noteOffset: lightGuideNoteOffset)
            }
            idleDiagnosticNeedsFlush = true
            idleDiagnosticNeedsLightGuideFlush = true
            lock.unlock()
        }

        private func idleMIDISummary(for event: KKMIDIEvent) -> String {
            switch event.kind {
                case .noteOn:
                    return "ON \(idleNoteName(event.note)) V\(event.velocity)"
                case .noteOff:
                    return "OFF \(idleNoteName(event.note))"
                case .polyphonicPressure:
                    return "POLY \(idleNoteName(event.note)) \(event.pressure)"
                case .controlChange:
                    return "CC \(event.control) \(event.controlValue)"
                case .channelPressure:
                    return "PRESS \(event.pressure)"
                case .pitchBend:
                    return "BEND \(event.pitchBendCentered)"
            }
        }

        private func idleRawSurfaceSummary(_ bytes: [UInt8]) -> String {
            "RAW " + bytes.prefix(6).map(KKHex.byte).joined(separator: " ")
        }

        private func idleRawMIDISummary(_ bytes: [UInt8]) -> String {
            "RAW " + bytes.prefix(6).map(KKHex.byte).joined(separator: " ")
        }

        private func mk2IdleRawLine(_ bytes: [UInt8]) -> String {
            "RAW " + bytes.prefix(16).map(KKHex.byte).joined(separator: " ")
        }

        private func idleNoteName(_ note: UInt8) -> String {
            let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
            let value = Int(note)
            let octave = value / 12 - 1
            return "\(names[value % 12])\(octave)"
        }

        private func updateIdleMK2ControlLEDs(for event: KKMK2InputEvent) {
            switch event {
                case let .button(led, pressed):
                    setIdleMK2ButtonLED(led, color: pressed ? .hsv(192, 0.72, 0.72) : .off)
                case let .jog(direction):
                    switch direction {
                        case .left:
                            idleMK2JogActiveLEDs = [.jogLeft]
                        case .up:
                            idleMK2JogActiveLEDs = [.jogUp]
                        case .down:
                            idleMK2JogActiveLEDs = [.jogDown]
                        case .right:
                            idleMK2JogActiveLEDs = [.jogRight]
                    }
                    renderIdleMK2JogLEDs()
                case .jogCenter:
                    idleMK2JogActiveLEDs = []
                    renderIdleMK2JogLEDs()
                case let .jogTouch(touched):
                    idleMK2JogTouched = touched
                    if !touched {
                        idleMK2JogActiveLEDs = []
                    }
                    renderIdleMK2JogLEDs()
                case let .strip(position, _):
                    renderIdleMK2StripLEDs(position: position)
                case .touchEncoder(_, _), .jogScroll(_, _), .knob(_, _, _), .rawChanged(_):
                    break
            }
        }

        private var idleMK2JogLEDs: [KKMK2ButtonLED] {
            [.jogLeft, .jogUp, .jogDown, .jogRight]
        }

        private var idleMK2StripLEDs: [KKMK2ButtonLED] {
            (KKMK2ButtonLED.strip1.rawValue...KKMK2ButtonLED.strip25.rawValue)
                .compactMap(KKMK2ButtonLED.init(rawValue:))
        }

        private func renderIdleMK2JogLEDs() {
            let activeLEDs = idleMK2JogActiveLEDs.isEmpty && idleMK2JogTouched
                ? Set(idleMK2JogLEDs)
                : idleMK2JogActiveLEDs
            for led in idleMK2JogLEDs {
                setIdleMK2ButtonLED(led, color: activeLEDs.contains(led) ? .hsv(192, 0.72, 0.72) : .off)
            }
        }

        private func renderIdleMK2StripLEDs(position: Int?) {
            let stripLEDs = idleMK2StripLEDs
            guard !stripLEDs.isEmpty else { return }
            let activeIndex = position.map {
                max(0, min(stripLEDs.count - 1, (($0 - 1) * stripLEDs.count) / 1024))
            }
            for (index, led) in stripLEDs.enumerated() {
                setIdleMK2ButtonLED(led, color: index == activeIndex ? .hsv(192, 0.72, 0.72) : .off)
            }
        }

        private func setIdleMK2ButtonLED(_ led: KKMK2ButtonLED, color: KKRGB) {
            let index = led.rawValue
            guard idleMK2ButtonLEDs.indices.contains(index) else { return }
            let value = led.ledByte(for: color)
            guard idleMK2ButtonLEDs[index] != value else { return }
            idleMK2ButtonLEDs[index] = value
            idleDiagnosticNeedsButtonLEDFlush = true
        }

        private func updateIdleMK2LightGuide(for event: KKMIDIEvent, noteOffset: Int?) {
            guard event.kind == .noteOn || event.kind == .noteOff else { return }
            let keyIndex = Int(event.note) + (noteOffset ?? -36)
            guard idleMK2LightGuide.indices.contains(keyIndex) else { return }
            let color: KKRGB
            if event.kind == .noteOn, event.velocity > 0 {
                let intensity = Double(max(32, Int(event.velocity))) / 127.0
                color = .hsv(192, 0.72, min(1.0, intensity))
            } else {
                color = .off
            }
            let value = KompleteKontrolSSeriesMK2.paletteCode(for: color)
            guard idleMK2LightGuide[keyIndex] != value else { return }
            idleMK2LightGuide[keyIndex] = value
        }

        private func writeIdleDiagnosticSurface() {
            guard shouldDaemonShowIdleSurface() else { return }
            guard let session = ensureSession() else { return }
            writeMK2NoClientDiagnostic(session: session)
        }

        private func scheduleIdleDiagnosticFlush() {
            var shouldSchedule = false
            lock.lock()
            let hasPendingState = idleDiagnosticNeedsFlush
                || idleDiagnosticNeedsLightGuideFlush
                || idleDiagnosticNeedsButtonLEDFlush
            if hasPendingState, !idleDiagnosticDrainScheduled {
                idleDiagnosticDrainScheduled = true
                shouldSchedule = true
            }
            lock.unlock()
            guard shouldSchedule else { return }
            stateReportQueue.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.idleDiagnosticDrainScheduled = false
                self.lock.unlock()
                self.flushIdleDiagnosticIfNeeded()
            }
        }

        private func scheduleIdleDiagnosticSurfaceWrite() {
            displayQueue.async { [weak self] in
                guard let self else { return }
                self.writeIdleDiagnosticSurface()
                self.lock.lock()
                self.idleDiagnosticDisplayScheduled = false
                self.lock.unlock()
                // A display transfer may dispatch a surface callback reentrantly
                // and consume the libusb readiness edge. Explicitly drain any
                // state that callback left pending instead of awaiting another edge.
                self.scheduleIdleDiagnosticFlush()
            }
        }

        private func flushIdleDiagnosticIfNeeded() {
            // Synchronous libusb writes can dispatch async MIDI/surface callbacks reentrantly.
            // Drain any idle state those callbacks mark pending before the reactor sleeps again.
            while true {
                guard shouldDaemonShowIdleSurface() else { return }
                let now = KKTiming.now()
                let buttonLEDs: [UInt8]
                let secondaryLEDs: [UInt8]
                let buttonLEDReportID: UInt8
                let secondaryLEDReportID: UInt8
                let needsButtonLEDs: Bool
                let shouldScheduleDisplay: Bool
                let decision: DaemonIdleDiagnosticFlushDecision

                lock.lock()
                guard idleDiagnosticNeedsFlush || idleDiagnosticNeedsLightGuideFlush || idleDiagnosticNeedsButtonLEDFlush else {
                    lock.unlock()
                    return
                }
                decision = idleDiagnosticFlushGate.decide(
                    now: now,
                    needsDisplay: idleDiagnosticNeedsFlush && !idleDiagnosticDisplayScheduled,
                    needsLightGuide: idleDiagnosticNeedsLightGuideFlush
                )
                needsButtonLEDs = idleDiagnosticNeedsButtonLEDFlush
                shouldScheduleDisplay = decision.writeDisplay
                guard shouldScheduleDisplay || decision.writeLightGuide || needsButtonLEDs else {
                    lock.unlock()
                    return
                }
                switch libusbSession?.deviceProfile.family {
                    case .kompleteKontrolMK2:
                        buttonLEDs = idleMK2ButtonLEDs
                        secondaryLEDs = idleMK2LightGuide
                        buttonLEDReportID = KompleteKontrolMK2Protocol.buttonLEDReportID
                        secondaryLEDReportID = KompleteKontrolMK2Protocol.lightGuideReportID
                    case .maschineMK3:
                        buttonLEDs = idleMaschineButtonLEDs
                        secondaryLEDs = idleMaschineStripPadLEDs
                        buttonLEDReportID = MaschineMK3Protocol.buttonLEDReportID
                        secondaryLEDReportID = MaschineMK3Protocol.stripLEDReportID
                    case nil:
                        lock.unlock()
                        return
                }
                if shouldScheduleDisplay {
                    idleDiagnosticNeedsFlush = false
                    idleDiagnosticDisplayScheduled = true
                }
                if decision.writeLightGuide {
                    idleDiagnosticNeedsLightGuideFlush = false
                }
                if needsButtonLEDs {
                    idleDiagnosticNeedsButtonLEDFlush = false
                }
                lock.unlock()

                if decision.writeLightGuide {
                    writeIdleDiagnosticLEDReport(reportID: secondaryLEDReportID, payload: secondaryLEDs)
                }
                if needsButtonLEDs {
                    writeIdleDiagnosticLEDReport(reportID: buttonLEDReportID, payload: buttonLEDs)
                }
                if shouldScheduleDisplay {
                    scheduleIdleDiagnosticSurfaceWrite()
                }
            }
        }

        private func writeIdleDiagnosticLEDReport(reportID: UInt8, payload: [UInt8]) {
            guard shouldDaemonShowIdleSurface() else { return }
            guard let session = ensureSession() else { return }
            writeReport(session: session, reportID: reportID, payload: payload)
        }

        private func writeReport(session: any KontrolDeviceSession, reportID: UInt8, payload: [UInt8]) {
            var payload = payload
            daemonTraceLog("write report begin report=0x\(KKHex.byte(reportID)) bytes=\(payload.count) head=\(KKTiming.short(payload))", group: "usb-out")
            let start = KKTiming.now()
            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                daemonTraceLog("write report skipped report=0x\(KKHex.byte(reportID)) stale session", group: "usb-out")
                return
            }
            let result = payload.withUnsafeMutableBufferPointer { buffer in
                session.write(reportID: reportID, payload: Array(buffer))
            }
            sessionIOLock.unlock()
            daemonTraceLog("write report end report=0x\(KKHex.byte(reportID)) status=\(result.status) elapsed=\(KKTiming.msSince(start))", group: "usb-out")
        }

        func markControlClientBinary(clientID: Int) {
            lock.lock()
            binaryControlClientIDs.insert(clientID)
            lock.unlock()
        }

        func addClient(fd: Int32, clientID: Int, channel: KKDaemonBinaryChannel) {
            lock.lock()
            switch channel {
                case .event:
                    eventClientFDs[clientID] = fd
                case .control:
                    clientFDs[clientID] = fd
                case .display:
                    displayClientFDs[clientID] = fd
                case .automation:
                    automationClientFDs[clientID] = fd
            }
            lock.unlock()
        }

        // Called with `lock` held. Queues every connection of other sessions (pids) for
        // closing by the reactor and tells them why: event channels get a binary device
        // frame, legacy text control channels a text push — both before the fd closes.
        // Returns whether it actually evicted anyone, so callers can tell a takeover from
        // a first connection.
        @discardableResult
        private func evictOtherSessionsLocked(newClientID: Int, newPID: Int32) -> Bool {
            let victims = KKDaemonSessionPolicy.evictionVictims(
                registeredPIDs: registeredClients.mapValues(\.pid),
                newClientID: newClientID,
                newPID: newPID
            )
            for victim in victims {
                let name = registeredClients[victim]?.name ?? "?"
                registeredClients.removeValue(forKey: victim)
                if activeClientID == victim {
                    activeClientID = nil
                }
                if let fd = eventClientFDs.removeValue(forKey: victim) {
                    let frame = KKDaemonBinaryFrame(
                        channel: .event,
                        type: .device,
                        sequence: 0,
                        payload: Array(KKDaemonSessionPolicy.evictionNotice.utf8)
                    )
                    KompleteKontrolLibUSBServer.writeBinaryFrameBestEffort(frame, to: fd)
                    pendingEvictionFDs.append(fd)
                }
                binaryControlClientIDs.remove(victim)
                if let fd = clientFDs.removeValue(forKey: victim) {
                    let notice = Array("device \(KKDaemonSessionPolicy.evictionNotice) @\(String(KKTiming.now(), radix: 16))\n".utf8)
                    notice.withUnsafeBytes { raw in
                        _ = Darwin.write(fd, raw.baseAddress, notice.count)
                    }
                    pendingEvictionFDs.append(fd)
                }
                if let fd = displayClientFDs.removeValue(forKey: victim) {
                    displayTransportMetricsEnabled = false
                    displayTransportMetrics = MK2DisplayTransportMetrics()
                    pendingEvictionFDs.append(fd)
                }
                daemonLog("client \(victim) (\(name)) evicted by pid \(newPID)")
            }
            return !victims.isEmpty
        }

        func drainPendingEvictionFDs() -> [Int32] {
            lock.lock()
            defer { lock.unlock() }
            let fds = pendingEvictionFDs
            pendingEvictionFDs.removeAll()
            return fds
        }

        func removeClient(clientID: Int) {
            let shouldShowNoClient: Bool
            lock.lock()
            clientFDs.removeValue(forKey: clientID)
            binaryControlClientIDs.remove(clientID)
            eventClientFDs.removeValue(forKey: clientID)
            automationClientFDs.removeValue(forKey: clientID)
            if displayClientFDs.removeValue(forKey: clientID) != nil {
                // A benchmark client may disappear before it can send the closing
                // barrier. Never leave measurement overhead enabled after that.
                displayTransportMetricsEnabled = false
                displayTransportMetrics = MK2DisplayTransportMetrics()
            }
            // No display channel means no way to paint anything real — see the matching
            // comment in disconnect(clientID:).
            shouldShowNoClient = displayClientFDs.isEmpty
            lock.unlock()
            if shouldShowNoClient {
                showNoClient()
            }
        }

        func startAsyncTransfers() {
            guard let session = ensureSession() else { return }
            startAsyncTransfersIfNeeded(session)
        }

        private func startAsyncTransfersIfNeeded(_ session: any KontrolDeviceSession) {
            lock.lock()
            guard !asyncTransfersStarted else {
                lock.unlock()
                return
            }
            asyncTransfersStarted = true
            lock.unlock()

            sessionIOLock.lockShared()
            lock.lock()
            let isCurrent = libusbSession === session
            lock.unlock()
            guard isCurrent else {
                sessionIOLock.unlock()
                return
            }
            let inputStatus = session.startAsyncInput { [weak self] data, length in
                self?.pushInputToClients(data, length: length)
            }
            let midiStatus: Int32? = session.deviceProfile.capabilities.claimsUSBMIDI
                ? session.startAsyncMIDI { [weak self] data, length in
                    self?.pushMidiToClients(data, length: length)
                }
                : nil
            sessionIOLock.unlock()

            lock.lock()
            asyncTransfersStarted = inputStatus == 0 || midiStatus == 0
            lock.unlock()
            daemonLog("async transfers started input=\(inputStatus) midi=\(midiStatus.map(String.init) ?? "disabled")", group: "usb")
        }

        func handleUsbEvents(timeoutMs: Int) {
            sessionIOLock.lockShared()
            lock.lock()
            let session = libusbSession
            lock.unlock()
            guard let session else {
                sessionIOLock.unlock()
                daemonDebugLog("handle_events skipped: no session", group: "usb")
                return
            }
            daemonTraceLog("handle_events begin timeoutMs=\(timeoutMs)", group: "usb")
            session.handleEvents(timeoutMs: timeoutMs)
            sessionIOLock.unlock()
            daemonTraceLog("handle_events end timeoutMs=\(timeoutMs)", group: "usb")
            scheduleIdleDiagnosticFlush()
        }

        func currentLibusbPollFds() -> [KontrolUSBPollFd] {
            sessionIOLock.lockShared()
            lock.lock()
            let session = libusbSession
            lock.unlock()
            guard let session else {
                sessionIOLock.unlock()
                daemonTraceLog("pollfds skipped: no session", group: "usb")
                return []
            }
            let result = session.pollFds()
            sessionIOLock.unlock()
            let summary = result
                .map { "fd=\($0.fd)/events=0x\(String(format: "%04x", Int($0.events)))" }
                .joined(separator: ",")
            daemonTraceLog("pollfds count=\(result.count) \(summary)", group: "usb")
            return result
        }

        func isLibusbFd(_ fd: Int32) -> Bool {
            trackedLibusbFds.contains(fd)
        }

        func updateTrackedLibusbFds(_ fds: Set<Int32>) {
            trackedLibusbFds = fds
        }

        fileprivate func pushInputToClients(_ data: UnsafePointer<UInt8>, length: UInt32) {
            let timestamp = KKTiming.now()
            let bytes = (0..<Int(length)).map { data[$0] }
            lock.lock()
            if libusbSession?.deviceProfile.family == .maschineMK3,
               bytes.first == MaschineMK3Protocol.surfaceReportID {
                latestMaschineSurfaceInput = (timestamp, bytes)
            }
            lock.unlock()
            let hex = bytes.map(KKHex.byte).joined(separator: " ")
            let sequence = nextInputPushSequence()
            daemonDebugLog(
                "push surface seq=\(sequence) ts=0x\(String(timestamp, radix: 16)) len=\(length) raw=\(hex)",
                group: "surface",
                level: .info
            )
            daemonDebugLog("async input len=\(length) head=\((0..<min(Int(length), 12)).map { KKHex.byte(data[$0]) }.joined(separator: " "))", group: "surface", level: .info)
            acknowledgeIdleSurfaceInput(bytes)
            scheduleIdleDiagnosticFlush()
            pushToClients("in @\(String(timestamp, radix: 16)) \(hex)", kind: .input)
        }

        fileprivate func pushMidiToClients(_ data: UnsafePointer<UInt8>, length: UInt32) {
            let timestamp = KKTiming.now()
            let bytes = (0..<Int(length)).map { data[$0] }
            let hex = bytes.map(KKHex.byte).joined(separator: " ")
            let sequence = nextMIDIPushSequence()
            daemonDebugLog(
                "push midi seq=\(sequence) ts=0x\(String(timestamp, radix: 16)) len=\(length) raw=\(hex) parsed=\(KKUSBMIDIParser.format(KKUSBMIDIParser.events(bytes, receptionTimestamp: timestamp)))",
                group: "midi",
                level: .info
            )
            daemonDebugLog("async midi len=\(length) head=\((0..<min(Int(length), 12)).map { KKHex.byte(data[$0]) }.joined(separator: " "))", group: "midi", level: .info)
            acknowledgeIdleMIDIInput(bytes, timestamp: timestamp)
            scheduleIdleDiagnosticFlush()
            pushToClients("midi @\(String(timestamp, radix: 16)) \(hex)", kind: .midi)
        }

        private func nextInputPushSequence() -> UInt64 {
            lock.lock()
            inputPushSequence &+= 1
            let sequence = inputPushSequence
            lock.unlock()
            return sequence
        }

        private func nextMIDIPushSequence() -> UInt64 {
            lock.lock()
            midiPushSequence &+= 1
            let sequence = midiPushSequence
            lock.unlock()
            return sequence
        }

        private func pushToClients(_ message: String, kind: PushKind) {
            let eventType: KKDaemonBinaryMessageType
            let eventPayload: [UInt8]
            lock.lock()
            switch kind {
                case .input:
                    queuedInputMessages.append(message)
                    trimQueuedMessages(&queuedInputMessages)
                    eventType = .input
                    eventPayload = binaryEventPayload(fromTextPush: message)
                case .midi:
                    queuedMIDIMessages.append(message)
                    trimQueuedMessages(&queuedMIDIMessages)
                    eventType = .midi
                    eventPayload = binaryEventPayload(fromTextPush: message)
                case .device:
                    eventType = .device
                    eventPayload = Array(message.utf8)
            }
            let fds = clientFDs.filter { !binaryControlClientIDs.contains($0.key) }.map(\.value)
            // Serialize text pushes with markControlClientBinary. A callback can
            // run on another USB worker: no captured legacy fd may write text
            // after binary classification (and potentially after its ACK).
            let bytes = Array((message + "\n").utf8)
            for fd in fds {
                bytes.withUnsafeBytes { raw in
                    _ = Darwin.write(fd, raw.baseAddress, bytes.count)
                }
            }
            // An accepted event socket is not live until its register request has
            // completed. Sending sooner can place a hardware event before the
            // register ack, where the synchronous request reader must discard it.
            let eventFDs = eventClientFDs.compactMap { clientID, fd in
                registeredClients[clientID] == nil ? nil : fd
            }
            lock.unlock()
            daemonTraceLog("push clients=\(fds.count) eventClients=\(eventFDs.count) message=\(message)", group: "client")
            guard !eventFDs.isEmpty else { return }
            let sequence = UInt32(truncatingIfNeeded: kind == .midi ? midiPushSequence : inputPushSequence)
            let frame = KKDaemonBinaryFrame(channel: .event, type: eventType, sequence: sequence, payload: eventPayload)
            for fd in eventFDs {
                KompleteKontrolLibUSBServer.writeBinaryFrameBestEffort(frame, to: fd)
            }
        }

        private func binaryEventPayload(fromTextPush message: String) -> [UInt8] {
            let parts = message.split(separator: " ")
            let timestamp = parts.dropFirst().first.flatMap { token -> UInt64? in
                guard token.hasPrefix("@") else { return nil }
                return UInt64(token.dropFirst(), radix: 16)
            } ?? KKTiming.now()
            let bytes = parts.dropFirst(2).compactMap { UInt8($0, radix: 16) }
            return KKDaemonBinaryCodec.eventPayload(timestamp: timestamp, bytes: bytes)
        }

        private func dequeueQueuedInputMessage() -> String? {
            lock.lock()
            defer { lock.unlock() }
            guard !queuedInputMessages.isEmpty else { return nil }
            return queuedInputMessages.removeFirst()
        }

        private func dequeueQueuedMIDIMessage() -> String? {
            lock.lock()
            defer { lock.unlock() }
            guard !queuedMIDIMessages.isEmpty else { return nil }
            return queuedMIDIMessages.removeFirst()
        }

        private func trimQueuedMessages(_ messages: inout [String]) {
            if messages.count > maxQueuedPushes {
                messages.removeFirst(messages.count - maxQueuedPushes)
            }
        }
    }

    private static func handleDaemonCommand(_ line: String, session: (any KontrolDeviceSession)?) -> String {
        let tokens = line.split(separator: " ").map(String.init)
        guard let command = tokens.first else { return "err parse" }
        guard command != "quit" else { return "ok quit" }
        if command == "version" {
            return "ok \(daemonVersionMessage)"
        }

        if command == "status" {
            guard let session else { return "err no session" }
            let result = session.status
            let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
            if result.status == 0 {
                return "ok \(message)"
            }
            return "err \(result.status) \(message)"
        }

        if command == "read" {
            guard let session else { return "timeout" }
            let timeoutMs = tokens.dropFirst().first.flatMap(KKHex.parse).map { UInt32(max(1, min($0, 1000))) } ?? 100
            let readStart = KKTiming.now()
            let (result, bytes) = session.read(maxBytes: 64, timeoutMs: timeoutMs)
            let transferred = UInt32(bytes.count)
            if result.status != -7 {
                daemonTraceLog("libusb read status=\(result.status) transferred=\(transferred) timeoutMs=\(timeoutMs) elapsed=\(KKTiming.msSince(readStart))")
            }
            if result.status == -7 {
                return "timeout"
            }
            guard result.status == 0, transferred > 0 else {
                let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
                return "err \(result.status) \(message)"
            }
            return (["in"] + bytes.prefix(Int(transferred)).map(KKHex.byte)).joined(separator: " ")
        }

        if command == "midiread" {
            guard let session else { return "timeout" }
            let timeoutMs = tokens.dropFirst().first.flatMap(KKHex.parse).map { UInt32(max(1, min($0, 1000))) } ?? 20
            let readStart = KKTiming.now()
            let (result, bytes) = session.readMIDI(maxBytes: 128, timeoutMs: timeoutMs)
            let transferred = UInt32(bytes.count)
            if result.status != -7 {
                daemonTraceLog("libusb midi read status=\(result.status) transferred=\(transferred) timeoutMs=\(timeoutMs) elapsed=\(KKTiming.msSince(readStart))")
            }
            if result.status == -7 {
                return "timeout"
            }
            guard result.status == 0, transferred > 0 else {
                let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
                return "err \(result.status) \(message)"
            }
            return (["midi"] + bytes.prefix(Int(transferred)).map(KKHex.byte)).joined(separator: " ")
        }

        if command == "mk2fill" {
            guard let session else { return "err no session" }
            guard tokens.count >= 8,
                  let screen = KKHex.parse(tokens[1]),
                  let x = KKHex.parse(tokens[2]),
                  let y = KKHex.parse(tokens[3]),
                  let width = KKHex.parse(tokens[4]),
                  let height = KKHex.parse(tokens[5]),
                  let color = KKHex.parse(tokens[6]) else {
                return "err parse"
            }
            let timeoutMs = tokens.dropFirst(7).first.flatMap(KKHex.parse).map { UInt32(max(1, min($0, 10_000))) } ?? 1_000
            let writeStart = KKTiming.now()
            let result = session.fillMK2Display(
                screen: UInt8(screen & 0xff),
                x: UInt16(x & 0xffff),
                y: UInt16(y & 0xffff),
                width: UInt16(width & 0xffff),
                height: UInt16(height & 0xffff),
                rgb565: UInt16(color & 0xffff),
                timeoutMs: timeoutMs)
            daemonTraceLog("mk2fill screen=\(screen) rect=\(x),\(y) \(width)x\(height) color=0x\(String(format: "%04x", color & 0xffff)) status=\(result.status) elapsed=\(KKTiming.msSince(writeStart))")
            if result.status == 0 {
                return "ok"
            }
            let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
            return "err \(result.status) \(message)"
        }

        guard command == "write", tokens.count >= 2, let reportID = KKHex.parse(tokens[1]) else {
            return "err parse"
        }
        let payload = tokens.dropFirst(2).compactMap { KKHex.parse($0).map { UInt8($0 & 0xff) } }
        daemonTraceLog("libusb write begin report=0x\(KKHex.byte(UInt8(reportID & 0xff))) bytes=\(payload.count) head=\(KKTiming.short(payload))")
        let writeStart = KKTiming.now()
        guard let session else { return "err no session" }
        let result = session.write(reportID: UInt8(reportID & 0xff), payload: payload)
        daemonTraceLog("libusb write end report=0x\(KKHex.byte(UInt8(reportID & 0xff))) status=\(result.status) elapsed=\(KKTiming.msSince(writeStart))")
        if result.status == 0 {
            return "ok"
        }
        let message = KKUSBResult(result).message.replacingOccurrences(of: "\n", with: " ")
        return "err \(result.status) \(message)"
    }

    private static func writeDaemonResponse(_ response: String, to fd: Int32) {
        let bytes = Array((response + "\n").utf8)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
            }
            guard count > 0 else { return }
            written += count
        }
    }

    private static func writeBinaryFrame(_ frame: KKDaemonBinaryFrame, to fd: Int32) {
        let bytes = frame.encoded()
        var written = 0
        // Client fds are non-blocking; responses larger than the socket buffer
        // (a display snapshot is ~260 KB) hit EAGAIN mid-frame. Wait briefly for
        // writability instead of truncating. The poll budget refills on every
        // successful write: a draining client can take as many cycles as the
        // frame needs, while a wedged one costs the reactor at most ~1 s.
        let pollBudgetPerStall = 5
        var pollBudget = pollBudgetPerStall
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if count > 0 {
                written += count
                pollBudget = pollBudgetPerStall
                continue
            }
            if errno == EINTR {
                continue
            }
            if count < 0, errno == EAGAIN || errno == EWOULDBLOCK, pollBudget > 0 {
                pollBudget -= 1
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&descriptor, 1, 200) > 0, (descriptor.revents & Int16(POLLOUT)) != 0 else {
                    return
                }
                continue
            }
            return
        }
    }

    private static func writeBinaryFrameBestEffort(_ frame: KKDaemonBinaryFrame, to fd: Int32) {
        let bytes = frame.encoded()
        bytes.withUnsafeBytes { raw in
            _ = Darwin.write(fd, raw.baseAddress, bytes.count)
        }
    }

    private static func logDaemonCommand(_ line: String, response: String, clientID: Int) {
        let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if command.hasPrefix("read ") && response == "timeout" {
            return
        }
        if command.hasPrefix("midiread ") && response == "timeout" {
            return
        }
        if command.hasPrefix("read ") && response.hasPrefix("in ") {
            daemonTraceLog("client \(clientID) read -> \(response)", group: "client")
            return
        }
        if command.hasPrefix("midiread ") && response.hasPrefix("midi ") {
            daemonTraceLog("client \(clientID) midiread -> \(response)", group: "client")
            return
        }
        if command.hasPrefix("write ") {
            daemonTraceLog("client \(clientID) \(command) -> \(response)", group: "client")
        } else {
            daemonLog("client \(clientID) \(command) -> \(response)", group: "client")
        }
    }

    // Cached once: ProcessInfo.environment bridges the whole environ into a fresh
    // dictionary on every access, which is too expensive for a per-blit log gate.
    private static let releaseDaemonLogEnabled = ProcessInfo.processInfo.environment["KK_DAEMON_LOG"] == "1"

    private static func daemonLog(
        _ message: @autoclosure () -> String,
        group: String = "daemon",
        level: KKStderrLogLevel = .info
    ) {
        #if KK_DEBUG
        KKStderrLog.write(group: group, level: level, message())
        #else
        guard releaseDaemonLogEnabled else { return }
        KKStderrLog.write(group: group, level: level, message())
        #endif
    }

    private static func daemonDebugLog(
        _ message: @autoclosure () -> String,
        group: String = "daemon",
        level: KKStderrLogLevel = .debug
    ) {
        #if KK_DEBUG
        guard KKTiming.traceEnabled else { return }
        KKStderrLog.write(group: group, level: level, message())
        #endif
    }

    private static func daemonTraceLog(_ message: @autoclosure () -> String, group: String = "daemon") {
        #if KK_DEBUG
        daemonDebugLog(message(), group: group, level: .trace)
        #endif
    }

    static func fillSunPath(_ addr: inout sockaddr_un, socketPath: String) -> Bool {
        let path = Array(socketPath.utf8CString)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard path.count <= capacity else { return false }
        withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                for index in 0..<capacity {
                    destination[index] = 0
                }
                for index in 0..<path.count {
                    destination[index] = CChar(path[index])
                }
            }
        }
        return true
    }

    static func sockaddrLength(for socketPath: String) -> socklen_t {
        socklen_t(MemoryLayout<sa_family_t>.size + Array(socketPath.utf8CString).count)
    }

    private static func daemonExecutablePath(_ requestedExecutablePath: String?) -> String? {
        let fileManager = FileManager.default
        let currentExecutable = CommandLine.arguments.first
        let currentExecutableDirectory = currentExecutable.map {
            URL(fileURLWithPath: $0).deletingLastPathComponent().path
        }
        let candidates = [
            requestedExecutablePath,
            currentExecutableDirectory.map { $0 + "/ccd" },
            fileManager.currentDirectoryPath + "/.build/debug/ccd",
            "/usr/local/bin/ccd",
            currentExecutable?.hasSuffix("/ccd") == true ? currentExecutable : nil,
        ].compactMap { $0 }

        return candidates.compactMap { path -> String? in
            let absolutePath: String
            if path.hasPrefix("/") {
                absolutePath = path
            } else {
                absolutePath = URL(fileURLWithPath: fileManager.currentDirectoryPath)
                    .appendingPathComponent(path)
                    .standardizedFileURL
                    .path
            }
            return fileManager.isExecutableFile(atPath: absolutePath) ? absolutePath : nil
        }
        .first
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func appleScriptString(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

public enum KKHex {
    public static func parse(_ string: String) -> Int? {
        if string.hasPrefix("0x") {
            return Int(string.dropFirst(2), radix: 16)
        }
        if string.hasPrefix("#") {
            return Int(string.dropFirst())
        }
        return Int(string, radix: 16)
    }

    public static func byte(_ value: UInt8) -> String {
        String(format: "%02x", value)
    }

    public static func byte(_ value: Int) -> String {
        String(format: "%02x", value & 0xff)
    }

    public static func bytes(_ values: [UInt8]) -> String {
        values.map(byte).joined(separator: " ")
    }

    public static func utf8(_ value: String) -> String {
        value.utf8.map { byte($0) }.joined()
    }

    public static func decodeUTF8Hex(_ value: String) -> String? {
        guard value.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

public final class KompleteKontrolDaemonClient: @unchecked Sendable {
    let fd: Int32
    var responseBuffer: [UInt8] = []
    private let lock = NSLock()
    public var asyncPushHandler: ((String) -> Void)?

    public init?(socketPath: String = KompleteKontrolLibUSBServer.defaultDaemonSocketPath) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        guard KompleteKontrolLibUSBServer.fillSunPath(&addr, socketPath: socketPath) else {
            close(fd)
            return nil
        }

        let status = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, KompleteKontrolLibUSBServer.sockaddrLength(for: socketPath))
            }
        }
        guard status == 0 else {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        self.fd = fd
    }

    deinit {
        close(fd)
    }

    public func request(_ line: String, timeoutUsec: useconds_t = 250_000) -> String? {
        let start = KKTiming.now()
        let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        let lockedAt = KKTiming.now()
        defer { lock.unlock() }
        guard sendLine(line, timeoutUsec: timeoutUsec) else {
            trace("request send failed command=\(command) lockWait=\(String(format: "%.3fms", Double(lockedAt - start) / 1_000_000.0))")
            return nil
        }
        let response = readResponse(timeoutUsec: timeoutUsec)
        if !((command.hasPrefix("read ") || command.hasPrefix("midiread ")) && response == "timeout") {
            trace("request command=\(command) response=\(response ?? "nil") lockWait=\(String(format: "%.3fms", Double(lockedAt - start) / 1_000_000.0)) elapsed=\(KKTiming.msSince(start))")
        }
        return response
    }

    public func request(headerLine: String, payload: [UInt8], timeoutUsec: useconds_t = 250_000) -> String? {
        let start = KKTiming.now()
        let command = headerLine.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        let lockedAt = KKTiming.now()
        defer { lock.unlock() }
        var bytes = Array(headerLine.utf8)
        bytes.append(contentsOf: payload)
        guard sendBytes(bytes, timeoutUsec: timeoutUsec) else {
            trace("binary request send failed command=\(command) payload=\(payload.count) lockWait=\(String(format: "%.3fms", Double(lockedAt - start) / 1_000_000.0))")
            return nil
        }
        let response = readResponse(timeoutUsec: timeoutUsec)
        trace("binary request command=\(command) payload=\(payload.count) response=\(response ?? "nil") lockWait=\(String(format: "%.3fms", Double(lockedAt - start) / 1_000_000.0)) elapsed=\(KKTiming.msSince(start))")
        return response
    }

    private func trace(_ message: @autoclosure () -> String) {
        #if KK_DEBUG
        guard KKTiming.traceEnabled else { return }
        KKStderrLog.write(group: "client", level: .trace, message())
        #endif
    }

    private func sendLine(_ line: String, timeoutUsec: useconds_t = 250_000) -> Bool {
        sendBytes(Array(line.utf8), timeoutUsec: timeoutUsec)
    }

    private func sendBytes(_ bytes: [UInt8], timeoutUsec: useconds_t = 250_000) -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutUsec) / 1_000_000.0)
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
            }
            if count > 0 {
                written += count
                continue
            }
            if count == 0 {
                return false
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                guard waitForWritable(until: deadline) else { return false }
                continue
            }
            if errno == EINTR {
                continue
            }
            return false
        }
        return true
    }

    private func readResponse(timeoutUsec: useconds_t = 250_000) -> String? {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutUsec) / 1_000_000.0)
        while Date() < deadline {
            if let newline = responseBuffer.firstIndex(of: 0x0a) {
                let lineBytes = responseBuffer.prefix(upTo: newline)
                responseBuffer.removeSubrange(...newline)
                let line = String(bytes: lineBytes, encoding: .utf8)
                // Dispatch async push messages to handler, keep reading for actual response
                if let line, (line.hasPrefix("in ") || line.hasPrefix("midi ") || line.hasPrefix("device ")) {
                    asyncPushHandler?(line)
                    continue
                }
                return line
            }

            var scratch = [UInt8](repeating: 0, count: 512)
            let scratchCount = scratch.count
            let count = scratch.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, scratchCount)
            }
            if count > 0 {
                responseBuffer.append(contentsOf: scratch.prefix(count))
            } else if count == 0 {
                return nil
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                guard waitForReadable(until: deadline) else { return nil }
            } else {
                return nil
            }
        }
        return nil
    }

    @discardableResult
    public func readPushes(timeoutUsec: useconds_t = 1_000_000) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutUsec) / 1_000_000.0)
        while Date() < deadline {
            if let newline = responseBuffer.firstIndex(of: 0x0a) {
                let lineBytes = responseBuffer.prefix(upTo: newline)
                responseBuffer.removeSubrange(...newline)
                if let line = String(bytes: lineBytes, encoding: .utf8) {
                    asyncPushHandler?(line)
                }
                continue
            }

            var scratch = [UInt8](repeating: 0, count: 512)
            let scratchCount = scratch.count
            let count = scratch.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!, scratchCount)
            }
            if count > 0 {
                responseBuffer.append(contentsOf: scratch.prefix(count))
            } else if count == 0 {
                return false
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                guard waitForReadable(until: deadline) else { return true }
            } else {
                return false
            }
        }
        return true
    }

    private func waitForReadable(until deadline: Date) -> Bool {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return false }
        let timeoutMs = Int32(max(1, min(remaining * 1000.0, Double(Int32.max))))
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let result = poll(&descriptor, 1, timeoutMs)
        guard result > 0 else { return false }
        let readableEvents = Int16(POLLIN | POLLERR | POLLHUP)
        return (descriptor.revents & readableEvents) != 0
    }

    private func waitForWritable(until deadline: Date) -> Bool {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return false }
        let timeoutMs = Int32(max(1, min(remaining * 1000.0, Double(Int32.max))))
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let result = poll(&descriptor, 1, timeoutMs)
        guard result > 0 else { return false }
        let writableEvents = Int16(POLLOUT | POLLERR | POLLHUP)
        return (descriptor.revents & writableEvents) != 0
    }
}
