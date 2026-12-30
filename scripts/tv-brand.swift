// Run from the repository root with swift scripts/tv-brand.swift.
// Render each tvOS surface directly at its display size from the same 1024-unit outline.
import CoreGraphics
import Foundation
import ImageIO

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func gradient(_ colors: [Int]) -> CGGradient {
    let components = colors.flatMap { value -> [CGFloat] in
        [16, 8, 0].map { CGFloat((value >> $0) & 255) / 255 } + [CGFloat(1)]
    }
    return CGGradient(colorSpace: space, colorComponents: components, locations: nil, count: colors.count)!
}

func render(_ path: String, width: Int, height: Int) throws {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.translateBy(x: CGFloat(width - height) / 2, y: CGFloat(height))
    c.scaleBy(x: CGFloat(height) / 1024, y: -CGFloat(height) / 1024)
    let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    c.drawRadialGradient(gradient([0xd9faf7,0xeaf1fc,0xeaf1fc]), startCenter: CGPoint(x: 900,y: 0),
                         startRadius: 40, endCenter: CGPoint(x: 900,y: 0), endRadius: 1700, options: extend)
    c.setAlpha(0.55)
    c.drawRadialGradient(gradient([0xd1e6ff,0xe7f0fc]), startCenter: CGPoint(x: 320,y: 970),
                         startRadius: 0, endCenter: CGPoint(x: 320,y: 970), endRadius: 1160, options: extend)
    c.setAlpha(1)
    let mark = CGMutablePath()
    mark.move(to: CGPoint(x: 429, y: 275))
    mark.addCurve(to: CGPoint(x: 509, y: 236), control1: CGPoint(x: 429,y: 233), control2: CGPoint(x: 475,y: 211))
    mark.addLine(to: CGPoint(x: 708, y: 387))
    mark.addCurve(to: CGPoint(x: 733, y: 438), control1: CGPoint(x: 726,y: 400), control2: CGPoint(x: 733,y: 414))
    mark.addLine(to: CGPoint(x: 733,y: 586))
    mark.addCurve(to: CGPoint(x: 707,y: 638), control1: CGPoint(x: 733,y: 610), control2: CGPoint(x: 725,y: 625))
    mark.addLine(to: CGPoint(x: 508,y: 789))
    mark.addCurve(to: CGPoint(x: 428,y: 751), control1: CGPoint(x: 474,y: 814), control2: CGPoint(x: 428,y: 793))
    mark.addLine(to: CGPoint(x: 428,y: 685))
    mark.addQuadCurve(to: CGPoint(x: 455,y: 639), control: CGPoint(x: 428,y: 655))
    mark.addLine(to: CGPoint(x: 623,y: 535))
    mark.addCurve(to: CGPoint(x: 623,y: 480), control1: CGPoint(x: 645,y: 522), control2: CGPoint(x: 645,y: 493))
    mark.addLine(to: CGPoint(x: 456,y: 380))
    mark.addQuadCurve(to: CGPoint(x: 429,y: 334), control: CGPoint(x: 429,y: 365))
    mark.closeSubpath()
    c.addPath(mark)
    c.clip()
    c.drawLinearGradient(gradient([0x484848,0x242424,0x101010,0x252525]), start: CGPoint(x: 455,y: 225),
                         end: CGPoint(x: 645,y: 750), options: extend)
    c.resetClip()
    for (x,y,w,h): (CGFloat,CGFloat,CGFloat,CGFloat) in [(105,456,54,114),(194,404,62,215),
        (303,328,73,364),(777,419,60,190),(867,456,53,113)] {
        c.addPath(CGPath(roundedRect: CGRect(x:x,y:y,width:w,height:h), cornerWidth:w/2, cornerHeight:w/2, transform:nil))
        c.clip()
        c.drawLinearGradient(gradient([0x353535,0x141414,0x1b1b1b]), start: CGPoint(x:x,y:y), end: CGPoint(x:x+w,y:y+h), options: extend)
        c.resetClip()
    }
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, c.makeImage()!, nil)
    guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
}

for scale in 1...2 {
    let suffix = scale == 1 ? ".png" : "@2x.png"
    try render("Sources/TVLaunch/Launch.xcassets/TVBrandPreview.imageset/icon" + suffix, width: 420*scale, height: 420*scale)
    try render("Sources/LucentTopShelf/LucentBanner-\(scale)x.png", width: 1740*scale, height: 560*scale)
    for (slot,width) in [("Top Shelf",1920),("Top Shelf Wide",2320)] {
        try render("Sources/LucentApp/Resources/Assets.xcassets/AppIconTV.brandassets/\(slot).imageset/image" + suffix,
                   width: width*scale, height: 720*scale)
    }
}
