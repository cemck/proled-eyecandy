// Applies the macOS icon shape to a full-bleed 1024 px master and writes an .icns file.
// Usage: swift icon/make-icns.swift icon/icon-master.png AppIcon.icns
import SwiftUI
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let master = NSImage(contentsOfFile: args[1]) else { fatalError("usage: make-icns.swift master.png out.icns") }

// Apple's icon grid: an 824 pt body on a 1024 pt canvas.
struct Icon: View {
    let image: NSImage
    var body: some View {
        Image(nsImage: image).resizable().interpolation(.high)
            .frame(width: 824, height: 824)
            .clipShape(RoundedRectangle(cornerRadius: 185.4, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 10)
            .frame(width: 1024, height: 1024)
    }
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }

MainActor.assumeIsolated {
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let renderer = ImageRenderer(content: Icon(image: master).scaleEffect(CGFloat(points * scale) / 1024)
                .frame(width: CGFloat(points * scale), height: CGFloat(points * scale)))
            renderer.colorMode = .nonLinear
            let rep = NSBitmapImageRep(cgImage: renderer.cgImage!)
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try! rep.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
        }
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", args[2]]
try tool.run(); tool.waitUntilExit()
exit(tool.terminationStatus)
