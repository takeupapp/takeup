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

    let center = CGPoint(x: 470, y: 500)
    let turns = 4.25 * Double.pi
    func point(_ t: Double) -> CGPoint {
        let r = 40 + 21 * t
        return CGPoint(x: center.x + r * cos(t), y: center.y + r * sin(t))
    }
    let film = CGMutablePath()
    film.move(to: point(0))
    for t in stride(from: 0.04, through: turns, by: 0.04) { film.addLine(to: point(t)) }
    let end = point(turns)
    film.addLine(to: end)
    film.addLine(to: CGPoint(x: 1100, y: end.y))
    context.addPath(film)
    context.setStrokeColor(variant.film)
    context.setLineWidth(78)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()

    // Holes show the background, so they're cut out rather than painted.
    context.setBlendMode(variant.background == nil ? .clear : .normal)
    context.setFillColor(variant.background ?? CGColor(gray: 0, alpha: 1))
    var x = end.x + 40
    while x < 1024 {
        for y in [end.y - 30, end.y + 14] {
            context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 30, height: 16), cornerWidth: 5, cornerHeight: 5, transform: nil))
        }
        x += 74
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
