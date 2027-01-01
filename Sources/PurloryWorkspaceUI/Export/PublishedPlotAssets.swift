import CryptoKit
import Foundation
import ImageIO
import PurloryDocumentEngine
import PurloryFoundation
import UniformTypeIdentifiers

extension SavedMathPlot {
    var altText: String {
        let fields = settings.encodedDirective().dropFirst("% plot: v=1, ".count)
        return "\(equation) 그래프, \(fields)"
    }

    var publicationKey: String {
        let size = "\(MathPlotRasterizer.publicationWidth)x\(MathPlotRasterizer.publicationHeight)"
        let version = "light-v1/\(MathExpressionCompiler.grammarVersion)/settled/\(size)"
        let key = "\(version)\n\(settings.encodedDirective())\n\(equation)"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func publicationPNG() throws -> Data? {
        try autoreleasepool {
            try Task.checkCancellation()
            let data = NSMutableData()
            guard let image = try MathPlotRasterizer.render(
                self, width: MathPlotRasterizer.publicationWidth,
                height: MathPlotRasterizer.publicationHeight, palette: .publication
            ), let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            try Task.checkCancellation()
            return data as Data
        }
    }
}

/// Only retain paths. An earlier manuscript image can already own the generated name.
struct PublishedPlotAssets {
    private var paths: [String: String] = [:]

    mutating func write(_ plot: SavedMathPlot, into directory: URL) throws -> String? {
        try Task.checkCancellation()
        let key = plot.publicationKey
        if let path = paths[key] { return path }
        guard let bytes = try plot.publicationPNG() else { return nil }
        let images = try ProjectPaths.checked("images", under: directory)
        let fm = FileManager.default
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        var index = 0
        while true {
            try Task.checkCancellation()
            let suffix = index == 0 ? "" : "-\(index)"
            let name = "plot-\(key)\(suffix).png"
            let file = try ProjectPaths.checked(name, under: images)
            if !fm.fileExists(atPath: file.path) {
                try bytes.write(to: file, options: .withoutOverwriting)
            } else if try Data(contentsOf: file, options: .mappedIfSafe) != bytes {
                index += 1
                continue
            }
            let path = "images/" + name
            paths[key] = path
            return path
        }
    }
}
