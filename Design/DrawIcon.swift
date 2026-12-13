// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Draws the app icon, B · Wind: swift Design/DrawIcon.swift <output.png> [--ipad [--dark | --tinted]]
// The iPad's is a full square without a shadow, as iPadOS rounds its corners itself.
// Its dark variant has a transparent background and its tinted one is grayscale on black,
// as Xcode's "Configuring your app icon" asks.
import AppKit
import SwiftUI

enum Variant {
    case mac, ipad, ipadDark, ipadTinted

    var background: CGColor? {
        switch self {
        case .mac, .ipad: srgb(0xF7F3EB)
        case .ipadDark: nil
        case .ipadTinted: CGColor(gray: 0, alpha: 1)
        }
    }

    var film: CGColor {
        switch self {
        case .mac, .ipad: srgb(0xDC6048)
        case .ipadDark: srgb(0xF57055)
        case .ipadTinted: CGColor(gray: 1, alpha: 1)
        }
    }
}

func srgb(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// The art on a 1024-point square, from the brand preview's geometry.
func drawArt(_ context: CGContext, variant: Variant) {
    if let background = variant.background {
        context.setFillColor(background)
        context.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    }

    let lineWidth = 100.0, stripWidth = 112.0
    let pitch = 25.0, innerRadius = 34.0, turns = 4.25 * Double.pi
    func spiral(_ t: Double) -> CGPoint {
        let r = innerRadius + pitch * t
        return CGPoint(x: r * cos(t), y: r * sin(t))
    }
    // Centre the spiral's bounding box on the canvas; the strip runs off the right edge.
    let samples = Array(stride(from: 0, through: turns, by: 0.01)) + [turns]
    let xs = samples.map { spiral($0).x }, ys = samples.map { spiral($0).y }
    let offset = CGPoint(x: 512 - (xs.min()! + xs.max()!) / 2, y: 512 - (ys.min()! + ys.max()!) / 2)
    func point(_ t: Double) -> CGPoint {
        let p = spiral(t)
        return CGPoint(x: p.x + offset.x, y: p.y + offset.y)
    }
    func direction(_ t: Double) -> CGVector {
        let r = innerRadius + pitch * t
        let dx = pitch * cos(t) - r * sin(t), dy = pitch * sin(t) + r * cos(t)
        let length = hypot(dx, dy)
        return CGVector(dx: dx / length, dy: dy / length)
    }

    let film = CGMutablePath()
    film.move(to: point(0))
    for t in samples.dropFirst() { film.addLine(to: point(t)) }
    context.addPath(film)
    context.setStrokeColor(variant.film)
    context.setLineWidth(lineWidth)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    let end = point(turns)
    context.setFillColor(variant.film)
    context.fillEllipse(in: CGRect(x: end.x - stripWidth / 2, y: end.y - stripWidth / 2, width: stripWidth, height: stripWidth))
    context.fill(CGRect(x: end.x, y: end.y - stripWidth / 2, width: 1100 - end.x, height: stripWidth))

    // A concave fillet so the spiral's inner edge flows into the strip's rounded end:
    // a circle tangent to both, found by walking back along the spiral.
    let fillet = 260.0
    func filletCentre(_ t: Double) -> CGPoint {
        let p = point(t), d = direction(t), reach = lineWidth / 2 + fillet
        return CGPoint(x: p.x - d.dy * reach, y: p.y + d.dx * reach)
    }
    var t = turns
    while hypot(filletCentre(t).x - end.x, filletCentre(t).y - end.y) < stripWidth / 2 + fillet { t -= 0.0005 }
    let centre = filletCentre(t), onSpiral = point(t), d = direction(t)
    let spiralTouch = CGPoint(x: onSpiral.x - d.dy * lineWidth / 2, y: onSpiral.y + d.dx * lineWidth / 2)
    let share = stripWidth / 2 / (stripWidth / 2 + fillet)
    let endTouch = CGPoint(x: end.x + (centre.x - end.x) * share, y: end.y + (centre.y - end.y) * share)
    let from = atan2(spiralTouch.y - centre.y, spiralTouch.x - centre.x)
    let to = atan2(endTouch.y - centre.y, endTouch.x - centre.x)
    let web = CGMutablePath()
    web.move(to: spiralTouch)
    web.addArc(center: centre, radius: fillet, startAngle: from, endAngle: to, clockwise: remainder(to - from, 2 * .pi) < 0)
    web.addLine(to: end)
    web.addLine(to: onSpiral)
    web.closeSubpath()
    context.addPath(web)
    context.fillPath()

    // Holes show the background, so they're cut out rather than painted.
    context.setBlendMode(variant.background == nil ? .clear : .normal)
    context.setFillColor(variant.background ?? CGColor(gray: 0, alpha: 1))
    var x = end.x + 40
    while x < 1024 {
        for y in [end.y - 45, end.y + 23] {
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 34, height: 22), cornerWidth: 7, cornerHeight: 7, transform: nil))
        }
        x += 70
    }
    context.fillPath()
    context.setBlendMode(.normal)
}

func render(_ variant: Variant) -> CGImage {
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // The preview's SVG runs y downwards.
    context.translateBy(x: 0, y: 1024)
    context.scaleBy(x: 1, y: -1)

    if variant == .mac {
        // macOS icon grid: an 824-point rounded square on a 1024 canvas.
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: tile).cgPath
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
        context.addPath(shape)
        context.setFillColor(variant.background!)
        context.fillPath()
        context.restoreGState()
        context.addPath(shape)
        context.clip()
        context.translateBy(x: tile.minX, y: tile.minY)
        context.scaleBy(x: tile.width / 1024, y: tile.height / 1024)
    }
    drawArt(context, variant: variant)
    return context.makeImage()!
}

/// iPadOS icons other than the dark one can't have transparency.
func opaque(_ image: CGImage) -> CGImage {
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()!
}

func grayscale(_ image: CGImage) -> CGImage {
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()!
}

let arguments = CommandLine.arguments
let variant: Variant = !arguments.contains("--ipad") ? .mac
    : arguments.contains("--dark") ? .ipadDark
    : arguments.contains("--tinted") ? .ipadTinted
    : .ipad
let image = render(variant)
let output = switch variant {
case .mac, .ipadDark: image
case .ipad: opaque(image)
case .ipadTinted: grayscale(image)
}
let rep = NSBitmapImageRep(cgImage: output)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: arguments[1]))
