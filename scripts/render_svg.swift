// Renders an SVG to a transparent square PNG using WebKit.
// Usage: swift render_svg.swift input.svg output.png [size]
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write("usage: render_svg.swift input.svg output.png [size]\n".data(using: .utf8)!)
    exit(2)
}
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2])
let size = CGFloat(Double(args.count > 3 ? args[3] : "1024") ?? 1024)

final class Renderer: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    init(size: CGFloat) {
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        super.init()
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: size, height: size)
        config.snapshotWidth = NSNumber(value: Double(size) / Double(NSScreen.main?.backingScaleFactor ?? 1))
        webView.takeSnapshot(with: config) { image, error in
            guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
                FileHandle.standardError.write("snapshot failed: \(String(describing: error))\n".data(using: .utf8)!)
                exit(1)
            }
            let resized = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: resized)
            rep.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
            NSGraphicsContext.restoreGraphicsState()
            try! resized.representation(using: .png, properties: [:])!.write(to: output)
            exit(0)
        }
    }
}

let svg = try String(contentsOf: input, encoding: .utf8)
let html = "<html><head><style>html,body{margin:0;background:transparent}svg{display:block;width:\(Int(size))px;height:\(Int(size))px}</style></head><body>\(svg)</body></html>"
let app = NSApplication.shared
let renderer = Renderer(size: size)
renderer.webView.loadHTMLString(html, baseURL: nil)
app.run()
