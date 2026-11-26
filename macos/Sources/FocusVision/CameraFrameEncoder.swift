import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import FocusCore

/// Encodes the whole field of view, preserving hands/desk. No image files or raw-image bridge messages.
public final class CameraFrameEncoder {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    public init() {}
    public func encode(_ buffer: CVPixelBuffer, at time: Double) -> CameraFrame? {
        let image = CIImage(cvPixelBuffer: buffer)
        guard image.extent.width > 0, image.extent.height > 0 else { return nil }
        let ratio = min(1, 960 / max(image.extent.width, image.extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        // RGB grid follows See Now's low-resolution change scoring approach. Whole-frame change
        // is only a trigger: FrameWindow's heartbeat independently protects subtle/still actions.
        let grid = image.transformed(by: CGAffineTransform(scaleX: 64 / image.extent.width, y: 36 / image.extent.height))
        var signature = [UInt8](repeating: 0, count: 64 * 36 * 4)
        signature.withUnsafeMutableBytes { bytes in
            context.render(grid, toBitmap: bytes.baseAddress!, rowBytes: 64 * 4,
                           bounds: CGRect(x: 0, y: 0, width: 64, height: 36), format: .RGBA8, colorSpace: colorSpace)
        }
        return CameraFrame(jpeg: data as Data, signature: signature, capturedAt: time, width: cgImage.width, height: cgImage.height)
    }
}
