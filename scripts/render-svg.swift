// Renders an SVG to one or more square sRGB PNG files with AppKit. Used by make-icon.sh.
//
//   swift scripts/render-svg.swift <file.svg> <pixels>=<file.png> [<pixels>=<file.png> …]
import AppKit

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("render-svg: \(message)\n".utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let svgPath = arguments.first else { fail("gebruik: render-svg.swift <file.svg> <pixels>=<file.png> …") }
guard let image = NSImage(contentsOf: URL(fileURLWithPath: svgPath)) else { fail("kan \(svgPath) niet laden") }
guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { fail("geen sRGB-kleurruimte") }

for job in arguments.dropFirst() {
    let parts = job.split(separator: "=", maxSplits: 1).map(String.init)
    guard parts.count == 2, let pixels = Int(parts[0]), pixels > 0 else { fail("ongeldige opdracht: \(job)") }
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("kan geen tekenvlak van \(pixels) px maken") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    guard let cgImage = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    else { fail("kan \(parts[1]) niet maken") }
    do {
        try png.write(to: URL(fileURLWithPath: parts[1]))
    } catch {
        fail("kan \(parts[1]) niet schrijven: \(error.localizedDescription)")
    }
}
