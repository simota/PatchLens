// Harness-only stand-ins for CoreGraphics bitmap types and os.Logger, used by
// scripts/portable-swift-test.sh on Linux. Never part of the app; any pixel operation is a no-op or traps.
import Foundation

public final class CGColorSpace {
    public static let sRGB = "sRGB"
    public init?(name: String) {}
    public init() {}
}
public func CGColorSpaceCreateDeviceRGB() -> CGColorSpace { CGColorSpace() }
public func CGColorSpaceCreateDeviceGray() -> CGColorSpace { CGColorSpace() }

public enum CGImageAlphaInfo: UInt32 {
    case none = 0, premultipliedLast = 1, premultipliedFirst = 2, last = 3, first = 4, noneSkipLast = 5, noneSkipFirst = 6, alphaOnly = 7
}
public enum CGInterpolationQuality { case `default`, none, low, medium, high }

public final class CGImage {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
    public func cropping(to rect: CGRect) -> CGImage? { fatalError("CGImage shim") }
}

public final class CGContext {
    public var interpolationQuality: CGInterpolationQuality = .default
    public var data: UnsafeMutableRawPointer? { nil }
    public init?(data: UnsafeMutableRawPointer?, width: Int, height: Int, bitsPerComponent: Int,
                 bytesPerRow: Int, space: CGColorSpace, bitmapInfo: UInt32) { return nil }
    public func draw(_ image: CGImage, in rect: CGRect) {}
    public func makeImage() -> CGImage? { nil }
    public func translateBy(x: CGFloat, y: CGFloat) {}
    public func scaleBy(x: CGFloat, y: CGFloat) {}
    public func setFillColor(gray: CGFloat, alpha: CGFloat) {}
    public func setFillColor(_ c: CGColor) {}
    public func setStrokeColor(_ c: CGColor) {}
    public func fill(_ rect: CGRect) {}
    public func clip(to rect: CGRect) {}
    public func saveGState() {}
    public func restoreGState() {}
}

// os.Logger stand-in.
public struct OSLogPrivacy { public static let `public` = OSLogPrivacy(); public static let `private` = OSLogPrivacy() }
public struct OSLogMessage: ExpressibleByStringInterpolation {
    public struct StringInterpolation: StringInterpolationProtocol {
        var s = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ l: String) { s += l }
        public mutating func appendInterpolation<T>(_ v: T, privacy: OSLogPrivacy = .private) { s += "\(v)" }
    }
    let s: String
    public init(stringLiteral value: String) { s = value }
    public init(stringInterpolation: StringInterpolation) { s = stringInterpolation.s }
}
public struct Logger {
    public init(subsystem: String, category: String) {}
    public func error(_ m: OSLogMessage) {}
    public func warning(_ m: OSLogMessage) {}
    public func info(_ m: OSLogMessage) {}
    public func debug(_ m: OSLogMessage) {}
    public func notice(_ m: OSLogMessage) {}
    public func fault(_ m: OSLogMessage) {}
}

public enum CGColorRenderingIntent { case defaultIntent }
public final class CGColor {
    public let components: [CGFloat]?
    public var numberOfComponents: Int { components?.count ?? 0 }
    public var alpha: CGFloat { components?.last ?? 1 }
    public init(srgbRed r: CGFloat, green g: CGFloat, blue b: CGFloat, alpha a: CGFloat) { components = [r, g, b, a] }
    public init(red r: CGFloat, green g: CGFloat, blue b: CGFloat, alpha a: CGFloat) { components = [r, g, b, a] }
    public init(gray: CGFloat, alpha: CGFloat) { components = [gray, gray, gray, alpha] }
    public func converted(to: CGColorSpace, intent: CGColorRenderingIntent, options: Any?) -> CGColor? { self }
    public func copy(alpha: CGFloat) -> CGColor? { CGColor(srgbRed: components![0], green: components![1], blue: components![2], alpha: alpha) }
}
