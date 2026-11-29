import AppKit
import Foundation
import WebKit

// Run from any directory: swift macos/gustty/branding/generate.swift
let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let assets = directory.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Assets.xcassets", isDirectory: true)
let repository = assets.deletingLastPathComponent().deletingLastPathComponent()

func loadSVG(_ name: String) -> NSImage {
    guard let image = NSImage(contentsOf: directory.appendingPathComponent(name)) else {
        fatalError("Cannot read \(name)")
    }
    return image
}

// The flat icon has three drawings. The main one has gusts as fine as those in
// the woodblock print. A bolder one holds at 32 pixels, and one is fitted to
// the 16-pixel grid.
let regular = loadSVG("Gustty.svg")
let bold = loadSVG("Gustty-32.svg")
let small = loadSVG("Gustty-16.svg")

func source(for pixels: Int) -> NSImage {
    if pixels <= 16 { return small }
    return pixels <= 32 ? bold : regular
}

func renderPNG(_ source: NSImage, pixels: Int) -> Data {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Cannot create the \(pixels)-pixel icon")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Cannot encode the \(pixels)-pixel icon")
    }
    return data
}

var rendered: [Int: Data] = [:]

func renderPNG(pixels: Int) -> Data {
    if let data = rendered[pixels] { return data }
    let data = renderPNG(source(for: pixels), pixels: pixels)
    rendered[pixels] = data
    return data
}

func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var littleEndian = value.littleEndian
    withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
}

// ICO stores a six-byte header, sixteen-byte directory entries, then image data.
// PNG entries work with the Windows versions supported by the inherited build.
func makeWindowsIcon(_ images: [(pixels: Int, png: Data)]) -> Data {
    var data = Data()
    appendLittleEndian(UInt16(0), to: &data)
    appendLittleEndian(UInt16(1), to: &data)
    appendLittleEndian(UInt16(images.count), to: &data)
    var offset = 6 + 16 * images.count
    for image in images {
        let dimension = UInt8(image.pixels == 256 ? 0 : image.pixels)
        data.append(contentsOf: [dimension, dimension, 0, 0])
        appendLittleEndian(UInt16(1), to: &data)
        appendLittleEndian(UInt16(32), to: &data)
        appendLittleEndian(UInt32(image.png.count), to: &data)
        appendLittleEndian(UInt32(offset), to: &data)
        offset += image.png.count
    }
    for image in images { data.append(image.png) }
    return data
}

final class PageLoad: NSObject, WKNavigationDelegate {
    var finished = false

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fatalError("Cannot load the woodblock master: \(error)")
    }
}

// AppKit does not draw SVG filter effects, which give the woodblock print its
// paper texture. WebKit does, so that one image is drawn in a web view that is
// never shown. The view is sized to produce 1024 pixels on any display.
func renderWithWebKit(_ file: URL, pixels: Int) -> Data {
    guard let svg = try? String(contentsOf: file, encoding: .utf8) else {
        fatalError("Cannot read \(file.lastPathComponent)")
    }
    NSApplication.shared.setActivationPolicy(.prohibited)
    let side = CGFloat(pixels) / (NSScreen.main?.backingScaleFactor ?? 2)
    let frame = NSRect(x: 0, y: 0, width: side, height: side)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: frame, configuration: configuration)
    web.setValue(false, forKey: "drawsBackground")
    window.contentView = web
    let load = PageLoad()
    web.navigationDelegate = load
    let style = "html,body{margin:0;height:100%;background:transparent}svg{display:block;width:100vw;height:100vh}"
    web.loadHTMLString("<!doctype html><meta charset=\"utf-8\"><style>\(style)</style>\(svg)", baseURL: nil)

    let deadline = Date(timeIntervalSinceNow: 60)
    func wait(until done: () -> Bool) {
        while !done(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
    }
    wait { load.finished }
    // Give the filters a moment to finish painting.
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
    var snapshot: NSImage?
    web.takeSnapshot(with: nil) { image, _ in snapshot = image }
    wait { snapshot != nil }
    guard let snapshot else { fatalError("Cannot draw \(file.lastPathComponent)") }
    return renderPNG(snapshot, pixels: pixels)
}

func writeJSON(_ object: [String: Any], to url: URL) throws {
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}

func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("\(tool) failed: \(text)") }
    return text
}

// Icon Composer comes with Xcode 26 and later. Its command-line tool draws an
// icon document the way macOS does.
func iconTool() throws -> String {
    let developer = try run("/usr/bin/xcode-select", ["-p"]).trimmingCharacters(in: .whitespacesAndNewlines)
    let tool = URL(fileURLWithPath: developer).deletingLastPathComponent()
        .appendingPathComponent("Applications/Icon Composer.app/Contents/Executables/ictool").path
    guard FileManager.default.isExecutableFile(atPath: tool) else {
        fatalError("Cannot find Icon Composer's ictool; it comes with Xcode 26 or later")
    }
    return tool
}

// The woodblock print is only ever a picture that the app sets on its Dock
// tile, so the picture has to carry the icon shape itself. Icon Composer's
// tool gives the artwork the same shape and edge as a system-drawn icon. The
// result goes on the standard grid, where the tile is 824 of 1024 pixels, so
// it sits at the same size as its neighbors in the Dock.
func renderWoodblockIcon(_ sourceURL: URL) throws -> Data {
    let work = FileManager.default.temporaryDirectory
        .appendingPathComponent("gustty-woodblock-\(UUID().uuidString)", isDirectory: true)
    let document = work.appendingPathComponent("Print.icon", isDirectory: true)
    try FileManager.default.createDirectory(at: document.appendingPathComponent("Assets"),
                                            withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    try renderWithWebKit(sourceURL, pixels: 1024).write(to: document.appendingPathComponent("Assets/print.png"))
    let group: [String: Any] = [
        "layers": [["glass": false, "image-name": "print.png", "name": "Print"] as [String: Any]],
        "shadow": ["kind": "neutral", "opacity": 0.5] as [String: Any],
        "translucency": ["enabled": false, "value": 0.5] as [String: Any],
    ]
    try writeJSON([
        "fill": ["solid": "srgb:0.05098,0.10980,0.22745,1.00000"],
        "groups": [group],
        "supported-platforms": ["circles": ["watchOS"], "squares": "shared"] as [String: Any],
    ], to: document.appendingPathComponent("icon.json"))
    let tile = work.appendingPathComponent("tile.png")
    _ = try run(iconTool(), [document.path, "--export-image", "--output-file", tile.path,
                             "--platform", "macOS", "--rendition", "Default",
                             "--width", "824", "--height", "824", "--scale", "1"])
    guard let shaped = NSImage(contentsOf: tile) else { fatalError("Cannot read the shaped woodblock print") }

    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Cannot create the woodblock icon")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 12
    shadow.shadowOffset = NSSize(width: 0, height: -6)
    shadow.set()
    shaped.draw(in: NSRect(x: 100, y: 100, width: 824, height: 824), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Cannot encode the woodblock icon")
    }
    return data
}

// macOS draws the app icon from the layered Gustty.icon document, which Xcode
// compiles into the app. The flat SVG stays as a fallback image inside the app.
let fallback = assets.appendingPathComponent("GusttyImage.imageset/Gustty.svg")
try Data(contentsOf: directory.appendingPathComponent("Gustty.svg")).write(to: fallback)

// The alternative icon, chosen with `gustty-app-icon = woodblock`.
let woodblock = assets.appendingPathComponent("GusttyWoodblockImage.imageset", isDirectory: true)
try FileManager.default.createDirectory(at: woodblock, withIntermediateDirectories: true)
try renderWoodblockIcon(directory.appendingPathComponent("Gustty-woodblock.svg"))
    .write(to: woodblock.appendingPathComponent("Gustty-woodblock.png"))
try writeJSON(["images": [["filename": "Gustty-woodblock.png", "idiom": "universal"]],
               "info": ["author": "xcode", "version": 1]],
              to: woodblock.appendingPathComponent("Contents.json"))

// Keep inherited resource paths working without retaining Ghostty's artwork.
let linuxIcons = repository.appendingPathComponent("images/gnome", isDirectory: true)
try FileManager.default.createDirectory(at: linuxIcons, withIntermediateDirectories: true)
for pixels in [16, 32, 64, 128, 256, 512, 1024, 2048] {
    try renderPNG(pixels: pixels).write(to: linuxIcons.appendingPathComponent("\(pixels).png"))
}
let snapIcons = repository.appendingPathComponent("images/icons", isDirectory: true)
try FileManager.default.createDirectory(at: snapIcons, withIntermediateDirectories: true)
try renderPNG(pixels: 512).write(to: snapIcons.appendingPathComponent("icon_512.png"))
try renderPNG(pixels: 32).write(to: repository.appendingPathComponent("dist/doxygen/favicon.png"))
let windowsImages = [16, 24, 32, 48, 256].map { pixels in
    (pixels: pixels, png: renderPNG(pixels: pixels))
}
try makeWindowsIcon(windowsImages).write(to: repository.appendingPathComponent("dist/windows/ghostty.ico"))
print("Generated Gustty artwork for macOS, inherited desktop resource paths, and documentation.")
