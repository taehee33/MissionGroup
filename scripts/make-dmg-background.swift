// DMG 창 배경: swift scripts/make-dmg-background.swift → Resources/dmg-background.tiff (1x + 2x)
import AppKit

let W: CGFloat = 640, H: CGFloat = 400
func render(scale: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W) * scale, pixelsHigh: Int(H) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = { (h: UInt32) in NSColor(srgbRed: CGFloat((h >> 16) & 0xff) / 255, green: CGFloat((h >> 8) & 0xff) / 255, blue: CGFloat(h & 0xff) / 255, alpha: 1) }
    NSGradient(colors: [c(0xf4f6fc), c(0xe3e8f6)])!.draw(in: CGRect(x: 0, y: 0, width: W, height: H), angle: -90)

    // 아이콘 중심: 앱 (170, 190), Applications (470, 190)  ← Finder 좌표(위에서부터)로는 y=210
    let arrow = NSBezierPath()
    arrow.move(to: CGPoint(x: 262, y: 210)); arrow.line(to: CGPoint(x: 368, y: 210))
    arrow.lineWidth = 6; arrow.lineCapStyle = .round
    c(0x3d5bd9).setStroke(); arrow.stroke()
    let head = NSBezierPath()
    head.move(to: CGPoint(x: 352, y: 228)); head.line(to: CGPoint(x: 376, y: 210)); head.line(to: CGPoint(x: 352, y: 192))
    head.lineWidth = 6; head.lineCapStyle = .round; head.lineJoinStyle = .round; head.stroke()

    let p = NSMutableParagraphStyle(); p.alignment = .center
    NSAttributedString(string: "MissionGroup을 Applications 폴더로 끌어 놓으세요", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: c(0x2a2f45), .paragraphStyle: p,
    ]).draw(in: CGRect(x: 0, y: 66, width: W, height: 24))
    NSAttributedString(string: "처음 실행하면 화면 기록 · 손쉬운 사용 권한을 허용해 주세요", attributes: [
        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: c(0x6b7190), .paragraphStyle: p,
    ]).draw(in: CGRect(x: 0, y: 42, width: W, height: 20))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let res = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".").appendingPathComponent("Resources")
let tmp = FileManager.default.temporaryDirectory
let one = tmp.appendingPathComponent("dmg-bg.png"), two = tmp.appendingPathComponent("dmg-bg@2x.png")
try render(scale: 1).write(to: one); try render(scale: 2).write(to: two)
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
p.arguments = ["-cathidpicheck", one.path, two.path, "-out", res.appendingPathComponent("dmg-background.tiff").path]
try p.run(); p.waitUntilExit()
print("✅ Resources/dmg-background.tiff")
