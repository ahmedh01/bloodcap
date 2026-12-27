// Draws the app icon, a play button that melts and lets one drop go: swift scripts/icon.swift OUT.iconset
import AppKit
import simd
typealias P = SIMD2<Float>
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

// Shapes are distances on a 1024 grid with y up: negative inside, so joins can flow together like liquid.
func join(_ a: Float, _ b: Float, _ k: Float) -> Float { let h = max(k - abs(a - b), 0) / k; return min(a, b) - h * h * h * k / 6 }
func circle(_ p: P, _ c: P, _ r: Float) -> Float { simd_length(p - c) - r }
func strand(_ p: P, _ a: P, _ b: P, _ ra: Float, _ rb: Float) -> Float {
    let h = simd_clamp(simd_dot(p - a, b - a) / simd_length_squared(b - a), 0, 1)
    return simd_length(p - a - (b - a) * h) - (ra + (rb - ra) * h)
}
func tile(_ p: P) -> Float { let q = abs(p - P(512, 512)) - P(226, 226); return simd_length(simd_max(q, P(0, 0))) + min(max(q.x, q.y), 0) - 186 }
func triangle(_ p: P, _ c: [P], _ r: Float) -> Float {
    var near = Float.infinity, inside = true
    for i in 0..<3 {
        let a = c[i], b = c[(i + 1) % 3]
        near = min(near, strand(p, a, b, 0, 0))
        inside = inside && (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < 0
    }
    return (inside ? -near : near) - r
}
func blood(_ p: P) -> Float {
    let play = triangle(p, [P(384, 780), P(706, 596), P(384, 412)], 64)
    let drip = join(strand(p, P(432, 470), P(432, 329), 43.7, 31.2), circle(p, P(432, 329), 45), 34)
    let drop = join(circle(p, P(432, 176), 40), strand(p, P(432, 176), P(432, 256), 28.8, 1.6), 20)
    return min(join(play, drip, 110), drop)
}
func hex(_ h: Int) -> SIMD3<Float> { SIMD3(Float(h >> 16 & 255), Float(h >> 8 & 255), Float(h & 255)) / 255 }
func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * simd_clamp(t, 0, 1) }

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: px * 4, bitsPerPixel: 32)!
    let out = rep.bitmapData!, unit = 1024 / Float(px)
    DispatchQueue.concurrentPerform(iterations: px) { row in
        for x in 0..<px {
            let p = P(Float(x) + 0.5, Float(px - row) - 0.5) * unit
            let edge = tile(p), alpha = simd_clamp(0.5 - edge / unit, 0, 1)
            var c = mix(hex(0x0b0406), hex(0x3a121c), (p.y - 100) / 824)
            // A thin lit rim keeps the dark tile visible on a dark Dock.
            c = mix(c, hex(0x8a3040), 0.55 * exp(edge / 7) * (0.35 + 0.65 * p.y / 1024))
            let d = blood(p)
            c = mix(c, hex(0xe0112b), 0.35 * exp(-max(d, 0) / 60))
            var red = mix(hex(0xd01029), hex(0xff5a6c), (p.y - 150) / 700)
            if d < 0 {
                let slope = P(blood(p + P(2, 0)) - blood(p - P(2, 0)), blood(p + P(0, 2)) - blood(p - P(0, 2))) / 4
                let light = simd_dot(slope, simd_normalize(P(-0.5, 0.85))), rim = exp(d / 16)
                red = light > 0 ? mix(red, hex(0xffc4c8), 0.5 * rim * light) : mix(red, hex(0x6d0312), -0.4 * rim * light)
            }
            c = mix(c, red, 0.5 - d / unit)
            for j in 0..<3 { out[(row * px + x) * 4 + j] = UInt8(simd_clamp(c[j] * alpha, 0, 1) * 255) }
            out[(row * px + x) * 4 + 3] = UInt8(alpha * 255)
        }
    }
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! draw(s).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s).png"))
    try! draw(s * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(s)x\(s)@2x.png"))
}
