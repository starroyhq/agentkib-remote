#!/usr/bin/env swift
import AppKit
import Foundation
import WebKit

// The SVGs are checked in unchanged from AgentKib Web. Theme treatment belongs
// to the Flutter widget, so these assets retain the source colors and alpha.
let names = [
    "antigravity", "claude-code", "codex", "cursor", "deepseek-harness",
    "devin", "grok-build", "hermes", "open-claw", "opencode",
]
let root = URL(fileURLWithPath: CommandLine.arguments[0])
    .standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("assets/agents", isDirectory: true)
let files = FileManager.default

struct GenerationError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// CoreSVG misparses compressed arc flags in some upstream paths. WebKit uses
// browser SVG semantics without altering the source or adding dependencies.
final class SVGRenderer: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private var ready = false
    private var loadError: Error?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 96, height: 96), configuration: config)
        super.init()
        view.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadError = error
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) { loadError = error }

    private func wait(until completed: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(15)
        while !completed(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        guard completed() else { throw GenerationError("WebKit SVG rendering timed out") }
    }

    func start() throws {
        view.loadHTMLString("<!doctype html><meta charset='utf-8'><title>Local SVG renderer</title>", baseURL: nil)
        try wait { self.ready || self.loadError != nil }
        if let error = loadError { throw error }
    }

    func render(_ svg: Data, size: Int) throws -> Data {
        var rendered: Result<Any, Error>?
        view.callAsyncJavaScript("""
            const text = new TextDecoder().decode(Uint8Array.from(atob(source), c => c.charCodeAt(0)));
            const svg = new DOMParser().parseFromString(text, 'image/svg+xml');
            if (svg.querySelector('parsererror')) throw new Error('Invalid SVG');
            const root = svg.documentElement;
            const box = root.viewBox.baseVal;
            if (box.width <= 0 || box.height <= 0) throw new Error('Invalid viewBox');
            const scale = Math.min(size / box.width, size / box.height);
            // A 1em intrinsic viewport would rasterize filter/mask buffers at
            // 16px before canvas scaling. Only set the in-memory raster viewport.
            root.setAttribute('width', String(box.width * scale));
            root.setAttribute('height', String(box.height * scale));
            const image = new Image();
            image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(new XMLSerializer().serializeToString(svg));
            await image.decode();
            if (!image.naturalWidth || !image.naturalHeight) throw new Error('Empty SVG');
            const canvas = document.createElement('canvas');
            canvas.width = size;
            canvas.height = size;
            const context = canvas.getContext('2d');
            if (!context) throw new Error('Canvas unavailable');
            const ratio = Math.min(size / image.naturalWidth, size / image.naturalHeight);
            const width = image.naturalWidth * ratio;
            const height = image.naturalHeight * ratio;
            context.drawImage(image, (size - width) / 2, (size - height) / 2, width, height);
            return canvas.toDataURL('image/png');
            """, arguments: ["source": svg.base64EncodedString(), "size": size],
            in: nil, in: .page) { rendered = $0 }
        try wait { rendered != nil }
        guard let result = rendered else { throw GenerationError("Missing WebKit result") }
        let value = try result.get()
        let prefix = "data:image/png;base64,"
        guard let url = value as? String, url.hasPrefix(prefix),
            let data = Data(base64Encoded: String(url.dropFirst(prefix.count))), !data.isEmpty else {
            throw GenerationError("Invalid WebKit PNG output")
        }
        return data
    }
}

func bitmap(width: Int, height: Int) throws -> NSBitmapImageRep {
    guard let result = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: width * 4, bitsPerPixel: 32
    ) else { throw GenerationError("Cannot allocate \(width)x\(height) bitmap") }
    return result
}

func draw(in target: NSBitmapImageRep, body: () -> Void) throws {
    guard let context = NSGraphicsContext(bitmapImageRep: target) else {
        throw GenerationError("Cannot create drawing context")
    }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.clear(CGRect(x: 0, y: 0, width: target.pixelsWide, height: target.pixelsHigh))
    body()
    context.flushGraphics()
}

func writePNG(_ bitmap: NSBitmapImageRep, to output: URL) throws {
    guard let data = bitmap.representation(using: .png, properties: [:]), !data.isEmpty else {
        throw GenerationError("PNG encoding failed: \(output.lastPathComponent)")
    }
    try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: output, options: .atomic)
}

func validatePNG(at url: URL, size: Int) throws -> String {
    let data = try Data(contentsOf: url)
    guard let image = NSBitmapImageRep(data: data), image.hasAlpha,
        image.pixelsWide == size, image.pixelsHigh == size else {
        throw GenerationError("Invalid PNG dimensions or alpha: \(url.path)")
    }
    var visible = 0
    var transparent = 0
    for y in 0..<size {
        for x in 0..<size {
            guard let color = image.colorAt(x: x, y: y) else {
                throw GenerationError("Unreadable pixel: \(url.path)")
            }
            if color.alphaComponent > 0 { visible += 1 }
            if color.alphaComponent == 0 { transparent += 1 }
        }
    }
    guard visible > 0, transparent > 0 else {
        throw GenerationError("Expected visible artwork and transparent background: \(url.path)")
    }
    return "\(size)x\(size), \(visible) visible pixels, \(transparent) transparent pixels"
}

func generateContactSheet() throws {
    let sheet = try bitmap(width: 1000, height: 80 + names.count * 100)
    try draw(in: sheet) {
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: sheet.pixelsWide, height: sheet.pixelsHigh).fill()
        for (index, name) in names.enumerated() {
            let y = CGFloat(sheet.pixelsHigh - 80 - (index + 1) * 100)
            for (column, background) in [NSColor.white, NSColor(white: 0.10, alpha: 1)].enumerated() {
                let x = CGFloat(column * 500)
                background.setFill()
                NSRect(x: x, y: y, width: 500, height: 100).fill()
                let titleColor: NSColor = column == 0 ? .black : .white
                (name as NSString).draw(at: NSPoint(x: x + 16, y: y + 42), withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                    .foregroundColor: titleColor,
                ])
                for (position, size) in [32, 64, 96].enumerated() {
                    let width = CGFloat(size)
                    let relative = position == 0 ? "\(name).png" : "\(position + 1).0x/\(name).png"
                    let image = NSImage(contentsOf: assets.appendingPathComponent(relative))!
                    image.draw(in: NSRect(x: x + 180 + CGFloat(position * 100), y: y + (100 - width) / 2,
                                         width: width, height: width), from: .zero,
                               operation: .sourceOver, fraction: 1)
                }
            }
        }
        ("Original colors on light / dark backgrounds (no widget theme treatment)" as NSString)
            .draw(at: NSPoint(x: 16, y: sheet.pixelsHigh - 42), withAttributes: [
                .font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black,
            ])
    }
    let output = root.appendingPathComponent("build/agent-icons-contact-sheet.png")
    try writePNG(sheet, to: output)
    print("Contact sheet: \(output.path)")
}

do {
    let inputs = try files.contentsOfDirectory(at: assets.appendingPathComponent("source"),
                                               includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "svg" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    guard inputs == names else { throw GenerationError("Unexpected SVG inventory: \(inputs)") }
    _ = NSApplication.shared
    let renderer = SVGRenderer()
    try renderer.start()
    for name in names {
        let source = assets.appendingPathComponent("source/\(name).svg")
        let svg = try Data(contentsOf: source)
        for scale in 1...3 {
            let size = 32 * scale
            let relative = scale == 1 ? "\(name).png" : "\(scale).0x/\(name).png"
            let output = assets.appendingPathComponent(relative)
            let png = try renderer.render(svg, size: size)
            try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: output, options: .atomic)
            print("\(relative): \(try validatePNG(at: output, size: size))")
        }
    }
    try generateContactSheet()
} catch {
    fputs("Agent icon generation failed: \(error)\n", stderr)
    exit(1)
}
