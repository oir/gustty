import AppKit
import Foundation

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

// The editable layers are the source of truth. Flatten their SVG geometry for
// the fallback and inherited platform resources, without duplicating paths by
// hand. The viewBox leaves the same 100/1024 margin as the native icon export.
func writeFallbackSVG(document name: String, filename: String) throws {
    let document = directory.appendingPathComponent(name, isDirectory: true)
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: document.appendingPathComponent("icon.json")))
    guard let properties = json as? [String: Any], let groups = properties["groups"] as? [[String: Any]] else {
        fatalError("Cannot read icon groups in \(name)")
    }
    let side = 432.0 * 1024 / 824
    let origin = 40.0 - 432 * 100 / 824
    let svg = try XMLDocument(xmlString: """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024"
         viewBox="\(origin) \(origin) \(side) \(side)"></svg>
    """, options: [])
    // Icon Composer lists the foreground first; SVG paints it last.
    for group in groups.reversed() {
        guard let layers = group["layers"] as? [[String: Any]] else { fatalError("Missing icon layers") }
        for layer in layers.reversed() {
            guard let image = layer["image-name"] as? String else { fatalError("Missing icon image") }
            let source = try XMLDocument(contentsOf: document.appendingPathComponent("Assets/\(image)"), options: [])
            for child in source.rootElement()?.children ?? [] {
                if let copy = child.copy() as? XMLNode { svg.rootElement()?.addChild(copy) }
            }
        }
    }
    try svg.xmlData(options: .nodePrettyPrint).write(to: directory.appendingPathComponent(filename))
}

try writeFallbackSVG(document: "Gustty.icon", filename: "Gustty.svg")
try writeFallbackSVG(document: "GusttyLight.icon", filename: "Gustty-light.svg")
let regular = loadSVG("Gustty.svg")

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
    let data = renderPNG(regular, pixels: pixels)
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

// Alternative icons are fixed pictures on the Dock tile. Icon Composer gives
// them the native shape and edge. Put the exported tile on the standard grid
// (824 of 1024 pixels), so it matches its neighbors in the Dock.
func renderIconDocument(_ document: URL) throws -> Data {
    let work = FileManager.default.temporaryDirectory
        .appendingPathComponent("gustty-icon-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let tile = work.appendingPathComponent("tile.png")
    _ = try run(iconTool(), [document.path, "--export-image", "--output-file", tile.path,
                             "--platform", "macOS", "--rendition", "Default",
                             "--width", "824", "--height", "824", "--scale", "1"])
    guard let shaped = NSImage(contentsOf: tile) else { fatalError("Cannot read the shaped icon") }

    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Cannot create the icon bitmap")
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
        fatalError("Cannot encode the icon")
    }
    return data
}

// macOS draws the app icon from the layered Gustty.icon document, which Xcode
// compiles into the app. The flattened SVG stays as a fallback inside the app.
let fallback = assets.appendingPathComponent("GusttyImage.imageset/Gustty.svg")
try Data(contentsOf: directory.appendingPathComponent("Gustty.svg")).write(to: fallback)

// The cream alternative, chosen with `gustty-app-icon = light`.
let light = assets.appendingPathComponent("GusttyLightImage.imageset", isDirectory: true)
try FileManager.default.createDirectory(at: light, withIntermediateDirectories: true)
try renderIconDocument(directory.appendingPathComponent("GusttyLight.icon"))
    .write(to: light.appendingPathComponent("Gustty-light.png"))
try writeJSON(["images": [["filename": "Gustty-light.png", "idiom": "universal"]],
               "info": ["author": "xcode", "version": 1]],
              to: light.appendingPathComponent("Contents.json"))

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
