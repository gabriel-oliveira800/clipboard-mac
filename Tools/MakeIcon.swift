#!/usr/bin/env swift
import AppKit

// Gera o .iconset do app: squircle com gradiente violeta e um clipe branco.
// Uso: swift Tools/MakeIcon.swift <diretório.iconset>

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

func renderIcon(pixelSize: CGFloat) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(pixelSize), pixelsHigh: Int(pixelSize),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Proporções do macOS Big Sur: conteúdo em 824/1024, raio 185/1024.
    let inset = pixelSize * 0.0977
    let radius = pixelSize * 0.1807
    let body = NSRect(x: inset, y: inset, width: pixelSize - inset * 2, height: pixelSize - inset * 2)
    let squircle = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(red: 0.55, green: 0.47, blue: 1.00, alpha: 1),
        NSColor(red: 0.33, green: 0.25, blue: 0.90, alpha: 1)
    ])
    gradient?.draw(in: squircle, angle: -90)

    // Brilho sutil na borda superior.
    NSGraphicsContext.current?.saveGraphicsState()
    squircle.addClip()
    NSColor.white.withAlphaComponent(0.18).setFill()
    NSBezierPath(ovalIn: NSRect(
        x: body.minX - body.width * 0.2, y: body.midY,
        width: body.width * 1.4, height: body.height * 0.9
    )).fill()
    NSGraphicsContext.current?.restoreGraphicsState()

    // Clipe central, levemente inclinado — mais amigável que um glifo reto.
    // A cor vem da configuração de paleta: pintar por cima com `.sourceAtop`
    // encheria todo o retângulo, já que o fundo abaixo é opaco.
    let glyphSize = pixelSize * 0.52
    let configuration = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)?
        .withSymbolConfiguration(configuration) {
        let drawSize = symbol.size
        let glyphRect = NSRect(
            x: -drawSize.width / 2, y: -drawSize.height / 2,
            width: drawSize.width, height: drawSize.height
        )

        NSGraphicsContext.current?.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: pixelSize / 2, yBy: pixelSize / 2)
        transform.rotate(byDegrees: -20)
        transform.concat()

        // Sombra suave para o clipe descolar do fundo.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = pixelSize * 0.03
        shadow.shadowOffset = NSSize(width: 0, height: -pixelSize * 0.012)
        shadow.set()

        symbol.draw(in: glyphRect)
        NSGraphicsContext.current?.restoreGraphicsState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let variants: [(name: String, pixels: CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

for variant in variants {
    guard let data = renderIcon(pixelSize: variant.pixels) else {
        FileHandle.standardError.write(Data("falha ao renderizar \(variant.name)\n".utf8))
        exit(1)
    }
    try data.write(to: outputDirectory.appendingPathComponent("\(variant.name).png"))
}
