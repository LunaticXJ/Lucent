"""Offline checks for the player HDR presets and linear-light subtitle/danmaku pixels."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[1] / "Sources/LucentApp"
view = (app / "PlaybackView.swift").read_text()
overlay = (app / "DanmakuView.swift").read_text()
swift = """import Foundation
import CoreText
import CoreImage
struct DanmakuComment { let text: String; let color: UInt32 }
"""
swift += view[view.index("enum PlaybackHDRBrightness"):view.index("private struct SubtitleBitmapView")]
swift += overlay[overlay.index("private actor DanmakuPainter"):overlay.index("struct DanmakuSettingsView")]
swift += """
typealias HDR = PlaybackHDRBrightness
precondition(HDR.choices == [1, 1.5, 2, 2.5, 3])
precondition(HDR.defaultValue == 1.5)
precondition(HDR.migrated(1.35) == 1.5)
precondition(HDR.effective(1.35, available: 8) == 1.5)
precondition(HDR.choices.allSatisfy { HDR.migrated($0) == $0 })
precondition(HDR.effective(4, available: 8) == 1)
precondition(HDR.effective(3, available: 1.8) == 1.8)
let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setFillColor(CGColor(gray: 1, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
let source = ctx.makeImage()!
func check(_ img: CGImage, _ gain: Double, alpha: Bool) {
    precondition(abs(Double(img.contentHeadroom) - gain) < 0.01)
    let bytes = img.dataProvider!.data!
    let data = CFDataGetBytePtr(bytes)!
    var peak = 0.0
    for row in 0..<img.height {
        for x in 0..<img.width {
            let i = row * img.bytesPerRow + x * 8
            func pixel(_ j: Int) -> Double {
                Double(Float16(bitPattern: UInt16(data[j]) | (UInt16(data[j+1]) << 8)))
            }
            peak = max(peak, pixel(i))
            if alpha { precondition(pixel(i+6) == (x < 4 ? 1 : 0)) }
        }
    }
    precondition(abs(peak - gain) < 0.01, "peak=\\(peak), gain=\\(gain)")
}
for gain in HDR.choices {
    precondition(HDR.effective(gain, available: 1) == 1)
    precondition(HDR.effective(gain, available: 8) == gain)
    let comment = DanmakuComment(text: "弹幕", color: 0xffffff)
    let image = await DanmakuPainter().draw(comment, font: 16, scale: 3, headroom: gain)!
    if gain == 1 { precondition(image.bitsPerComponent == 8); continue }
    check(image, gain, alpha: false)
    guard let bitmap = await SubtitleBitmapRenderer.shared.render(source, gain: gain) else {
        print("FAIL: Core Image could not render the bitmap. Run with access to the system graphics services.")
        exit(1)
    }
    check(bitmap, gain, alpha: true)
}
print("PASS: HDR presets, display limits, SDR fallback, bitmap alpha and EDR pixel peaks")
"""
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "check.swift"
    path.write_text(swift)
    subprocess.run(["swift", str(path)], check=True)
