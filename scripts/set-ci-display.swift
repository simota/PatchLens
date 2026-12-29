import CoreGraphics
import Foundation

let arguments = CommandLine.arguments.dropFirst()
let display = CGMainDisplayID()
let modes = (CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? [])
    .filter { $0.isUsableForDesktopGUI() }
    .sorted { ($0.width * $0.height, $0.pixelWidth) < ($1.width * $1.height, $1.pixelWidth) }

func fail(_ message: String) -> Never {
    let available = modes.map { "\($0.width)x\($0.height)" }.joined(separator: " ")
    FileHandle.standardError.write(Data("set-ci-display: \(message); available: \(available)\n".utf8))
    exit(1)
}

if arguments.first == "--list" {
    modes.forEach { print("\($0.width)x\($0.height)") }
    exit(0)
}

if arguments.first == "--current" {
    let bounds = CGDisplayBounds(display)
    print("\(Int(bounds.width))x\(Int(bounds.height))")
    exit(0)
}

let size = arguments.compactMap { Int($0) }
guard size.count == 2 else { fail("usage: set-ci-display.swift --list | --current | MIN_WIDTH MIN_HEIGHT") }
guard ProcessInfo.processInfo.environment["CI"] == "true" else { fail("changes the display only when CI=true") }
guard let mode = modes.first(where: { $0.width >= size[0] && $0.height >= size[1] }) else {
    fail("no mode of at least \(size[0])x\(size[1])")
}
var configuration: CGDisplayConfigRef?
guard CGBeginDisplayConfiguration(&configuration) == .success,
      CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil) == .success,
      CGCompleteDisplayConfiguration(configuration, .forSession) == .success
else { fail("could not select \(mode.width)x\(mode.height)") }
