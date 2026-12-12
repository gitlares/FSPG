import AppKit
import SwiftUI
import zlib

/// Rasterizes/vectorizes the diagram to PNG or PDF by running the same
/// `ERDDiagramContentView` used on screen through SwiftUI's `ImageRenderer`.
/// Rendering the full-extent content view (not the zoomed viewport) means
/// exports always capture the entire diagram at full fidelity.
///
/// `@MainActor` because `ImageRenderer` must build the SwiftUI view tree on the
/// main actor.
@MainActor
enum ERDImageExporter {
    /// Limit one 32-bit raster to 128 MiB before allocating the SwiftUI renderer.
    static func fitsSingleBitmap(size: CGSize, scale: CGFloat) -> Bool {
        let width = ceil(size.width * scale)
        let height = ceil(size.height * scale)
        return scale > 0 && width > 0 && height > 0 && width * height <= 32 * 1024 * 1024
    }

    /// PNG data at `scale`× pixel density (e.g. 2 for retina-quality output),
    /// or `nil` if the renderer could not produce an image.
    static func pngData(nodes: [ERDNode], edges: [ERDEdge], scale: CGFloat) -> Data? {
        guard fitsSingleBitmap(size: ERDGeometry.contentBounds(of: nodes), scale: scale) else { return nil }
        let renderer = ImageRenderer(content: content(nodes: nodes, edges: edges))
        renderer.scale = scale
        guard let cgImage = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: cgImage.width, height: cgImage.height)
        return rep.representation(using: .png, properties: [:])
    }

    /// Single-page vector PDF sized to the diagram bounds, or `nil` on failure.
    static func pdfData(nodes: [ERDNode], edges: [ERDEdge]) -> Data? {
        let renderer = ImageRenderer(content: content(nodes: nodes, edges: edges))
        let data = NSMutableData()
        var produced = false
        renderer.render { size, renderInContext in
            var mediaBox = CGRect(origin: .zero, size: size)
            guard
                let consumer = CGDataConsumer(data: data as CFMutableData),
                let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
            else {
                return
            }
            context.beginPDFPage(nil)
            renderInContext(context)
            context.endPDFPage()
            context.closePDF()
            produced = true
        }
        return produced ? (data as Data) : nil
    }

    private static func content(nodes: [ERDNode], edges: [ERDEdge]) -> some View {
        ERDDiagramContentView(nodes: nodes, edges: edges, selectedNodeID: nil, background: Theme.bg)
    }
}

/// Render a vector snapshot in horizontal strips. IDAT chunks all belong to
/// one zlib stream, so the resulting PNG can be read by ordinary image viewers.
enum DiagramPNG {
    enum Failure: LocalizedError {
        case render
        var errorDescription: String? { "Could not rasterize the diagram. Try PDF or SVG." }
    }

    static func write(pdf: Data, scale: CGFloat, to url: URL, stripBytes: Int = 4 * 1024 * 1024) throws {
        guard let provider = CGDataProvider(data: pdf as CFData),
              let document = CGPDFDocument(provider), let page = document.page(at: 1) else { throw Failure.render }
        let size = page.getBoxRect(.mediaBox).size
        guard let width = Int(exactly: ceil(size.width * scale)),
              let height = Int(exactly: ceil(size.height * scale)),
              width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max) else { throw Failure.render }
        let files = FileManager.default
        let dir = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? files.removeItem(at: dir) }
        let temp = dir.appendingPathComponent("diagram.png")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: temp)
        let file = try FileHandle(forWritingTo: temp)
        try file.seekToEnd()
        func integer(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        func chunk(_ type: String, _ payload: Data) throws {
            let tag = Data(type.utf8)
            let crc = tag.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, 4) }
            let checksum = payload.isEmpty ? crc : payload.withUnsafeBytes {
                crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))
            }
            try file.write(contentsOf: integer(UInt32(payload.count)))
            try file.write(contentsOf: tag)
            try file.write(contentsOf: payload)
            try file.write(contentsOf: integer(UInt32(checksum)))
        }

        try chunk("IHDR", integer(UInt32(width)) + integer(UInt32(height)) + Data([8, 6, 0, 0, 0]))
        var stream = z_stream()
        guard deflateInit_(&stream, Z_BEST_SPEED, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Failure.render }
        defer { deflateEnd(&stream) }
        let stride = width * 4
        let lines = max(1, stripBytes / stride)
        var top = 0
        while top < height {
            try Task.checkCancellation()
            let count = min(lines, height - top)
            let last = top + count == height
            try autoreleasepool {
                guard let context = CGContext(data: nil, width: width, height: count, bitsPerComponent: 8,
                                              bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      let pixels = context.data else { throw Failure.render }
                // The diagram has an opaque background. Fill fractional edge pixels too.
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: width, height: count))
                context.translateBy(x: 0, y: CGFloat(top + count) - size.height * scale)
                context.scaleBy(x: scale, y: scale)
                context.drawPDFPage(page)
                context.flush()
                var input = Data(capacity: (stride + 1) * count)
                for line in 0..<count {
                    input.append(0) // PNG filter None
                    input.append(pixels.advanced(by: line * stride).assumingMemoryBound(to: UInt8.self), count: stride)
                }
                try input.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    guard let length = uInt(exactly: raw.count) else { throw Failure.render }
                    stream.next_in = raw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_in = length
                    repeat {
                        var output = Data(count: 65_536)
                        let status = output.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                            stream.next_out = dest.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(dest.count)
                            return deflate(&stream, last ? Z_FINISH : Z_NO_FLUSH)
                        }
                        guard status == Z_OK || status == Z_STREAM_END else { throw Failure.render }
                        output.removeLast(Int(stream.avail_out))
                        if !output.isEmpty { try chunk("IDAT", output) }
                        if status == Z_STREAM_END { break }
                    } while last || stream.avail_in > 0
                }
            }
            top += count
        }
        try chunk("IEND", Data())
        try file.close()
        try Task.checkCancellation()
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: temp) }
        else { try files.moveItem(at: temp, to: url) }
    }
}
