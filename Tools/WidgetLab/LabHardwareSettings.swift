import Foundation
import KompleteKontrol
import KontrolSurfaceKit2

/// Shell-owned state, mutated only through LabContext on the shell executor.
/// Encoder bursts coalesce while one hardware request is in flight.
final class LabHardwareSettings: @unchecked Sendable {
    private(set) var snapshot: KKSurfaceSettings?
    private var originals: [KKSurfaceSetting: Int] = [:]
    private var desired: [KKSurfaceSetting: Int] = [:]
    private var busy = false
    private var loaded = false
    private var error: String?
    private var generation = 0

    func refresh(_ context: LabContext) {
        guard !busy else { return }
        busy = true
        error = nil
        let token = generation
        Task {
            let response = await Result { try await context.readSurfaceSettings() }
            context.update { [self] in
                guard generation == token else { return }
                busy = false
                loaded = true
                switch response {
                    case let .success(value):
                        snapshot = value
                        for state in value.settings where originals[state.setting] == nil { originals[state.setting] = state.value }
                    case let .failure(failure):
                        snapshot = nil
                        error = failure.localizedDescription
                        fputs("Widget Lab surface settings: \(failure.localizedDescription)\n", stderr)
                }
                pump(context)
            }
        }
    }

    func ensureLoaded(_ context: LabContext) {
        if !loaded && !busy { refresh(context) }
    }

    func set(_ setting: KKSurfaceSetting, value: Int, context: LabContext) {
        guard let state = snapshot?[setting], error == nil,
              state.allowedValues?.contains(value) ?? true else { return }
        desired[setting] = min(state.maximum, max(state.minimum, value))
        pump(context)
    }

    private func pump(_ context: LabContext) {
        guard !busy, let setting = desired.keys.sorted(by: { $0.rawValue < $1.rawValue }).first,
              let value = desired[setting] else { return }
        busy = true
        let token = generation
        Task {
            let response = await Result { try await context.setSurfaceSetting(setting, value) }
            context.update { [self] in
                guard generation == token else { return }
                busy = false
                switch response {
                    case let .success(state):
                        if let old = snapshot {
                            snapshot = .init(settings: old.settings.map { $0.setting == setting ? state : $0 }, unavailableReason: old.unavailableReason)
                        }
                        if desired[setting] == value { desired[setting] = nil }
                    case let .failure(failure):
                        desired.removeAll()
                        snapshot = nil // no stale value can be mistaken for a confirmed readback
                        error = failure.localizedDescription
                        fputs("Widget Lab surface settings: \(failure.localizedDescription)\n", stderr)
                        // A timed-out SET may have reached the device. Re-read once
                        // through a fresh connection; never retry the write blindly.
                        refresh(context)
                }
                pump(context)
            }
        }
    }

    func invalidate() {
        generation += 1
        snapshot = nil; originals = [:]; desired = [:]
        busy = false; loaded = false; error = nil
    }

    func prepareSnapshot(unsupported: Bool = false) {
        generation += 1
        busy = false; loaded = true; desired = [:]; error = nil
        snapshot = unsupported ? .init(settings: [], unavailableReason: "Surface settings not verified for this device") : .init(settings: [
            .init(setting: .displayBrightness, value: 65), .init(setting: .padSensitivity, value: 75)
        ])
        originals = [.displayBrightness: 100, .padSensitivity: 75]
    }

    func state(_ setting: KKSurfaceSetting) -> String {
        let confirmed = snapshot?[setting].map { String($0.value) } ?? "unavailable"
        return "\(setting)=\(confirmed) pending=\(desired[setting].map(String.init) ?? "none")"
    }

    func footer(setting: KKSurfaceSetting, label: String, context: LabContext) -> MK2AnyScreenElement {
        let state = error == nil ? snapshot?[setting] : nil
        let value = desired[setting] ?? state?.value ?? 0
        let text = state == nil ? "--" : "\(value)%\(desired[setting] == nil ? "" : "*")"
        let resetValue = state?.defaultValue ?? originals[setting] ?? state?.value ?? 0
        let confirmedHint = setting == .padSensitivity
            ? "25 / 50 / 75 / 100%. 2x touch E1: default 75%."
            : "Confirmed \(state?.value ?? 0)%. 2x touch E1: restore \(resetValue)%."
        let status = error.map { "F2 reload. " + $0 } ?? snapshot?.unavailableReason ?? (state == nil ? "Reading hardware settings..." :
            (desired[setting] == nil ? confirmedHint : "Applying to hardware; * = pending readback."))
        let display = MK2EncoderDiscreteValueDisplay(
            label: label, iconGlyph: MK2HIG.IconGlyph.gauge, value: text,
            rect: MK2ScreenLayout.encoderSlotRect(0), valueFont: .readoutBold, cornerRadius: 7,
            colors: labEditCellColors(value: state == nil ? Palette.dim : Palette.text)
        )
        let control = state.map { state in
            // Keep the current raw readback visible, even if older software wrote
            // an intermediate value. The next detent selects one supported stage.
            let staged = state.allowedValues != nil
            let controlValue = staged ? Int((Double(value) / 25).rounded()) * 25 : value
            return MK2EncoderDiscreteValue(encoder: 1, value: controlValue,
                bounds: staged ? 25...100 : state.minimum...state.maximum,
                step: staged ? 25 : 1, defaultValue: resetValue,
                countsPerStep: staged ? 42 : nil, onChange: { [weak self] value in
                    guard let self else { return }
                    context.update { self.set(setting, value: value, context: context) }
                })
        }
        // Disabled states carry no binding, use a muted value and explain why beside it.
        return MK2AnyScreenElement { [weak self] frame, elementContext, result in
            display.draw(into: &frame, renderer: elementContext.renderer)
            control?.apply(bindings: &result.bindings)
            result.bindings.onPress(.function2) { [weak self] in
                guard let self else { return }
                context.update { self.refresh(context) }
            }
            let rect = MK2ScreenLayout.encoderSlotRect(1)
            let lines = LabHardwareSettings.lines(status, width: 44)
            for (index, originalLine) in lines.prefix(2).enumerated() {
                let line = index == 1 && lines.count > 2 ? String(originalLine.prefix(41)) + "..." : originalLine
                BitmapLabel(line, font: .grid, color: state == nil ? Palette.dim : Palette.text)
                    .draw(into: &frame, x: rect.x + 8, y: rect.y + 5 + index * 16,
                          clip: MK2PixelRect(x: rect.x, y: rect.y, width: 480 - rect.x, height: rect.height))
            }
        }
    }

    private static func lines(_ text: String, width: Int) -> [String] {
        var lines = [String](); var line = ""
        for word in text.split(separator: " ") {
            if !line.isEmpty && line.count + word.count + 1 > width { lines.append(line); line = "" }
            line += (line.isEmpty ? "" : " ") + word
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }
}

// Async Result initializer keeps task completions value-based until shell mutation.
private extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
