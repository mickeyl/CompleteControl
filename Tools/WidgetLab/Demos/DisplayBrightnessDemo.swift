import Foundation
import KompleteKontrol
import KontrolSurfaceKit2

final class DisplayBrightnessDemo: LabDemo, @unchecked Sendable {
    let descriptor = DemoDescriptor(
        id: "display-brightness", title: "Display Brightness", category: .calibration,
        summary: "Common hardware backlight for both displays",
        detail: "E1 adjusts both display backlights together. Double-touch E1 restores the value read when this lab connection opened. Values are confirmed by hardware readback. Verified for MASCHINE MK3 firmware 1.4.6 and S61 MK2 firmware 0.6.0. F2 re-reads hardware settings.",
        snapshotVariants: ["unsupported"]
    )
    private var settings: LabHardwareSettings?
    private var snapshotVariant: String?

    func prepareSnapshot(variant: String) { snapshotVariant = variant }
    func demoWillClose() { snapshotVariant = nil }
    func testState() -> String? { settings?.state(.displayBrightness) }

    func buildScene(_ context: LabContext) -> MK2SurfaceScene2 {
        settings = context.hardwareSettings
        if let variant = snapshotVariant {
            context.hardwareSettings.prepareSnapshot(unsupported: variant == "unsupported")
            snapshotVariant = nil
        }
        else { context.hardwareSettings.ensureLoaded(context) }
        return MK2DoubleScreenDSL(left: screen(context, control: true), right: screen(context, control: false)).scene()
    }

    private func screen(_ context: LabContext, control: Bool) -> MK2ScreenBuildResult {
        MK2RegularScreenDSL(
            header: .title(title: control ? "Display Brightness" : "Backlight Reference", subtitle: "Both displays together"),
            footer: control ? .encoderArea() : .hint("SCENE returns to the lab browser")
        ) {
            MK2ContentText(control ? "E1 adjusts the hardware backlight." : "Compare neutral tones and fine text.", x: 8, y: 8, role: .body)
            MK2ContentText(control ? "Double-touch E1 restores the opening value." : "Backlight changes preserve pixel values.", x: 8, y: 32, role: .caption, color: Palette.dim)
            MK2AnyScreenElement { frame, elementContext, _ in
                guard let content = elementContext.layout?.contentRect else { return }
                let swatches: [UInt16] = [0x0000, 0x1082, 0x4208, 0x8410, 0xc618, 0xffff]
                for (index, color) in swatches.enumerated() {
                    frame.fill(MK2PixelRect(x: 8 + index * 77, y: content.y + 65, width: 70, height: 48), color)
                }
                BitmapLabel("0123456789   Aa Bb Cc   soft / bright", font: .grid, color: Palette.text)
                    .draw(into: &frame, x: 8, y: content.y + 126, clip: content)
            }
            if control { context.hardwareSettings.footer(setting: .displayBrightness, label: "BACKLIGHT", context: context) }
        }.build(renderer: context.renderer)
    }
}
