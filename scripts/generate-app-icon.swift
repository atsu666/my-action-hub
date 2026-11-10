#!/usr/bin/env swift
//
// MyActionHub のアプリアイコンを生成する。
//
//   swift scripts/generate-app-icon.swift [出力先の .appiconset ディレクトリ]
//
// デザイン: 角丸(スーパー楕円)の藍色グラデーションの上に、
// SF Symbols の `command`(メニューバーアイコンと同じ記号)を中央に置き、
// 上下左右へ向かう 4 つの三角形でウィンドウ操作/スワイプを表す。
//
// 画像を変更したいときはこのファイルの DesignSpec を編集して再生成する。
// PNG を直接加工しないこと(次回の生成で上書きされる)。
//

import AppKit
import CoreGraphics
import Foundation

// MARK: - デザイン定義 (すべて 1024pt 基準の座標)

enum DesignSpec {
    /// キャンバス。macOS のアイコングリッドに合わせ 1024 のうち中央 824 を図形に使う。
    static let canvas: CGFloat = 1024
    static let plateInset: CGFloat = 100
    /// スーパー楕円の指数。5 前後が macOS の角丸(squircle)に近い。
    static let squircleExponent: CGFloat = 5.6

    /// 背景グラデーション(上 → 下)。
    static let gradientTop = NSColor(srgbRed: 0.447, green: 0.459, blue: 1.000, alpha: 1)
    static let gradientBottom = NSColor(srgbRed: 0.231, green: 0.188, blue: 0.796, alpha: 1)

    /// 中央の ⌘ の目標幅。
    static let commandWidth: CGFloat = 300
    static let commandWeight: NSFont.Weight = .semibold

    /// 三角形。中心からの距離で頂点・底辺を決める。
    static let arrowTipRadius: CGFloat = 300
    static let arrowBaseRadius: CGFloat = 215
    static let arrowHalfWidth: CGFloat = 58
    /// 角を丸めるための輪郭の太さ。
    static let arrowCornerRounding: CGFloat = 16
    static let arrowAlpha: CGFloat = 0.92

    /// 書き出す PNG。(ファイル名, ピクセルサイズ)
    static let outputs: [(name: String, size: Int)] = [
        ("icon_16x16", 16),
        ("icon_16x16@2x", 32),
        ("icon_32x32", 32),
        ("icon_32x32@2x", 64),
        ("icon_128x128", 128),
        ("icon_128x128@2x", 256),
        ("icon_256x256", 256),
        ("icon_256x256@2x", 512),
        ("icon_512x512", 512),
        ("icon_512x512@2x", 1024),
    ]
}

// MARK: - 図形

/// スーパー楕円(|x/a|^n + |y/b|^n = 1)で角丸の板を作る。
/// CGPath の角丸は真円なので、macOS 純正アイコンの連続曲率に寄せるために自前で引く。
func squirclePath(in rect: CGRect, exponent n: CGFloat, steps: Int = 720) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2
    let b = rect.height / 2
    let cx = rect.midX
    let cy = rect.midY
    let power = 2 / n

    for i in 0...steps {
        let theta = 2 * CGFloat.pi * CGFloat(i) / CGFloat(steps)
        let c = cos(theta)
        let s = sin(theta)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), power)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), power)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

/// 中心から `angle` 方向に向く三角形。
func arrowPath(center: CGPoint, angle: CGFloat) -> CGPath {
    let dir = CGVector(dx: cos(angle), dy: sin(angle))
    let normal = CGVector(dx: -dir.dy, dy: dir.dx)

    func point(radius: CGFloat, offset: CGFloat) -> CGPoint {
        CGPoint(
            x: center.x + dir.dx * radius + normal.dx * offset,
            y: center.y + dir.dy * radius + normal.dy * offset
        )
    }

    let path = CGMutablePath()
    path.move(to: point(radius: DesignSpec.arrowTipRadius, offset: 0))
    path.addLine(to: point(radius: DesignSpec.arrowBaseRadius, offset: DesignSpec.arrowHalfWidth))
    path.addLine(to: point(radius: DesignSpec.arrowBaseRadius, offset: -DesignSpec.arrowHalfWidth))
    path.closeSubpath()
    return path
}

// MARK: - ⌘ の画像

/// SF Symbols の `command` を白く塗った NSImage にする。
/// SF Symbols はベクターなので、1 枚作れば全サイズで使い回せる。
func makeCommandGlyph() -> NSImage {
    let configuration = NSImage.SymbolConfiguration(pointSize: 512, weight: DesignSpec.commandWeight)
    guard let symbol = NSImage(systemSymbolName: "command", accessibilityDescription: "command")?
        .withSymbolConfiguration(configuration)
    else {
        FileHandle.standardError.write(Data("SF Symbols の command を読み込めなかった\n".utf8))
        exit(1)
    }

    let tinted = NSImage(size: symbol.size)
    tinted.lockFocus()
    symbol.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
    NSColor.white.set()
    NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
    tinted.unlockFocus()
    return tinted
}

// MARK: - 1 サイズ分の描画

func renderIcon(pixelSize: Int, glyph: NSImage) -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        FileHandle.standardError.write(Data("ビットマップを作れなかった\n".utf8))
        exit(1)
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else {
        FileHandle.standardError.write(Data("描画コンテキストを作れなかった\n".utf8))
        exit(1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high
    let ctx = graphics.cgContext

    // 以降は 1024 基準の座標で描く。
    let scale = CGFloat(pixelSize) / DesignSpec.canvas
    ctx.scaleBy(x: scale, y: scale)

    let inset = DesignSpec.plateInset
    let plate = CGRect(
        x: inset,
        y: inset,
        width: DesignSpec.canvas - inset * 2,
        height: DesignSpec.canvas - inset * 2
    )
    let center = CGPoint(x: DesignSpec.canvas / 2, y: DesignSpec.canvas / 2)

    // 背景の板
    ctx.saveGState()
    ctx.addPath(squirclePath(in: plate, exponent: DesignSpec.squircleExponent))
    ctx.clip()
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        DesignSpec.gradientTop.usingColorSpace(.sRGB)!.cgColor,
        DesignSpec.gradientBottom.usingColorSpace(.sRGB)!.cgColor,
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: plate.midX, y: plate.maxY),
            end: CGPoint(x: plate.midX, y: plate.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // 上下左右の三角形
    ctx.saveGState()
    ctx.setFillColor(NSColor.white.withAlphaComponent(DesignSpec.arrowAlpha).cgColor)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(DesignSpec.arrowAlpha).cgColor)
    ctx.setLineWidth(DesignSpec.arrowCornerRounding)
    ctx.setLineJoin(.round)
    for angle in [CGFloat.pi / 2, -CGFloat.pi / 2, CGFloat.pi, 0] {
        ctx.addPath(arrowPath(center: center, angle: angle))
        ctx.drawPath(using: .fillStroke)
    }
    ctx.restoreGState()

    // 中央の ⌘
    let glyphSize = glyph.size
    let glyphScale = DesignSpec.commandWidth / max(glyphSize.width, glyphSize.height)
    let drawSize = NSSize(width: glyphSize.width * glyphScale, height: glyphSize.height * glyphScale)
    let glyphRect = NSRect(
        x: center.x - drawSize.width / 2,
        y: center.y - drawSize.height / 2,
        width: drawSize.width,
        height: drawSize.height
    )
    glyph.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

// MARK: - 出力

let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("AppIcon.appiconset")

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

let glyph = makeCommandGlyph()
for output in DesignSpec.outputs {
    let rep = renderIcon(pixelSize: output.size, glyph: glyph)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        FileHandle.standardError.write(Data("PNG に変換できなかった: \(output.name)\n".utf8))
        exit(1)
    }
    let url = outputDirectory.appendingPathComponent("\(output.name).png")
    try data.write(to: url)
    print("\(output.name).png (\(output.size)px)")
}

print("出力先: \(outputDirectory.path)")
