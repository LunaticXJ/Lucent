import AppKit
import SwiftUI

// Render the local build's icon before signing, so Dock can use it without a running app.
try MainActor.assumeIsolated {
    let source = URL(fileURLWithPath: CommandLine.arguments[1])
    let directory = URL(fileURLWithPath: CommandLine.arguments[2])
    guard let artwork = NSImage(contentsOf: source) else { exit(1) }
    let icon = Image(nsImage: artwork)
        .resizable()
        .frame(width: 440, height: 440)
        .clipShape(RoundedRectangle(cornerRadius: 100, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 9, y: 5)
        .frame(width: 512, height: 512)
    let renderer = ImageRenderer(content: icon)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            renderer.scale = CGFloat(size * scale) / 512
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                exit(1)
            }
            let suffix = scale == 2 ? "@2x" : ""
            try data.write(to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
        }
    }
}
