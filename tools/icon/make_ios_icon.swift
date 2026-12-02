#!/usr/bin/env swift

// Render the existing desktop master for iOS, with an opaque full-bleed background.

import AppKit
import Foundation

let circleInk = NSColor(srgbRed: 0.025, green: 0.032, blue: 0.035, alpha: 1)
let background = NSColor(srgbRed: 0.97, green: 0.97, blue: 0.97, alpha: 1)
let center = 256.0
let circleCenterY = 256.0
let radius = 176.0

private let arrowPoints: [(x: Double, y: Double)] = [
    (0.407, 0.481),   // 尖端（右上）
    (-0.593, 0.000),  // 左侧斜边末端
    (-0.074, -0.111), // 尾翼折角
    (0.000, -0.556),  // 尾针末端
]

/// 画一个 size×size 的图标。
func makeIcon(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let scale = CGFloat(size) / 512.0

    background.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()

    circleInk.setFill()
    NSBezierPath(ovalIn: NSRect(x: (center - radius) * scale, y: (circleCenterY - radius) * scale,
                                width: radius * 2 * scale, height: radius * 2 * scale)).fill()

    // 导航箭头。顶点按半径比例给出，映射到画布坐标。
    let path = NSBezierPath()
    for (index, point) in arrowPoints.enumerated() {
        let x = (center + point.x * radius) * scale
        let y = (circleCenterY + point.y * radius) * scale
        if index == 0 {
            path.move(to: NSPoint(x: x, y: y))
        } else {
            path.line(to: NSPoint(x: x, y: y))
        }
    }
    path.close()
    background.setFill()
    path.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}


let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
let drawn = makeIcon(size: 1024)
let rgb = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
    bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
for y in 0..<1024 {
    for x in 0..<1024 { rgb.setColor(drawn.colorAt(x: x, y: y)!, atX: x, y: y) }
}
try rgb.representation(using: .png, properties: [:])!.write(to: output)
