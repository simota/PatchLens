import XCTest
import Foundation
import CoreGraphics
@testable import PatchLens

/// 意味色は変えず、ID の小さな文字に 4.5:1 以上のコントラストを確保する。
final class BadgeStyleContrastTests: XCTestCase {
    func testTextChoiceForKnownLightAndDarkFills() {
        XCTAssertEqual(BadgeStyle.textHex(on: BadgeStyle.color(0xFFFFFF)), 0x000000)
        XCTAssertEqual(BadgeStyle.textHex(on: BadgeStyle.color(0x000000)), 0xFFFFFF)
        XCTAssertEqual(BadgeStyle.textHex(on: BadgeStyle.color(0x22C55E)), 0x000000, "AFTER の緑に白文字では 2.28:1 しかない")
        XCTAssertEqual(BadgeStyle.textHex(on: BadgeStyle.color(0xEA580C)), 0x000000, "高優先度のオレンジに白文字では 3.56:1 しかない")
        XCTAssertEqual(BadgeStyle.textHex(on: BadgeStyle.color(0x2563EB)), 0xFFFFFF)
    }

    func testAllPriorityConstraintAndPanelFillsHaveReadableText() {
        var fills: [CGColor] = AnnotationPriority.allCases.map {
            BadgeStyle.fillColor(for: annotation(priority: $0))
        }
        var constraint = annotation(priority: .high)
        constraint.type = .constraint
        fills.append(BadgeStyle.fillColor(for: constraint))
        var doNotChange = annotation(priority: .medium)
        doNotChange.doNotChange = true
        fills.append(BadgeStyle.fillColor(for: doNotChange))
        fills.append(contentsOf: [AnnotationRectRole.before.overrideColor!, AnnotationRectRole.after.overrideColor!])
        // correspondence reference/target、Zoom Inset、source/ignored、redaction の色。
        fills.append(contentsOf: [0xF97316, 0x8B5CF6, 0x22C55E, 0x64748B, 0x6B7280, 0x1E293B].map { BadgeStyle.color(UInt32($0)) })

        for fill in fills {
            let text = BadgeStyle.textColor(on: fill)
            let lighter = max(luminance(fill), luminance(text))
            let darker = min(luminance(fill), luminance(text))
            XCTAssertGreaterThanOrEqual((lighter + 0.05) / (darker + 0.05), 4.5)
            XCTAssertEqual(text.alpha, 1, "ID の文字色は不透明")
        }
    }

    /// トークンの 16 進値は sRGB。Generic RGB で作ると sRGB の書き出し先で別の色に変換される。
    func testHexColorsAreSRGBAndRenderUnchangedIntoSRGBBitmap() throws {
        for hex: UInt32 in [0x2563EB, 0xEA580C, 0x22C55E, 0x7C3AED, 0x0F172A] {
            let color = BadgeStyle.color(hex)
            XCTAssertEqual(color.colorSpace?.name, CGColorSpace.sRGB)

            var pixel = [UInt8](repeating: 0, count: 4)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertEqual(
                pixel, [UInt8((hex >> 16) & 0xFF), UInt8((hex >> 8) & 0xFF), UInt8(hex & 0xFF), 0xFF],
                String(format: "#%06X", hex)
            )
        }
    }

    func testGrayscaleColorsAreConvertedBeforeChoosingText() {
        XCTAssertEqual(BadgeStyle.textHex(on: CGColor(gray: 0.9, alpha: 1)), 0x000000)
        XCTAssertEqual(BadgeStyle.textHex(on: CGColor(gray: 0.1, alpha: 1)), 0xFFFFFF)
    }

    private func annotation(priority: AnnotationPriority) -> Annotation {
        Annotation(
            id: "A1", type: .layout, mode: .single,
            targetRect: nil, beforeRect: nil, afterRect: nil, callout: nil,
            instruction: "Synthetic contrast fixture", before: nil, after: nil,
            priority: priority, classification: nil, doNotChange: false, tags: [], status: .confirmed
        )
    }

    private func luminance(_ color: CGColor) -> Double {
        let components = color.components!
        let linear = components.prefix(3).map { value -> Double in
            let channel = Double(value)
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }
}
