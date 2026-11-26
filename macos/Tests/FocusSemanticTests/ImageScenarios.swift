import Foundation
import CoreVideo
import ImageIO
import FocusCore
import FocusVision

private func pixelBuffer(width: Int, height: Int, inverted: Bool = false) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let result = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    guard result == kCVReturnSuccess, let buffer else { throw SemanticTestFailure(description: "Could not allocate a synthetic camera frame") }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height {
        for x in 0..<width {
            let index = y * stride + x * 4
            bytes[index] = inverted ? 220 : 30
            bytes[index + 1] = x < width / 2 ? 80 : 160
            bytes[index + 2] = y < height / 2 ? 190 : 60
            bytes[index + 3] = 255
        }
    }
    return buffer
}

@MainActor
enum ImageScenarios {
    static func run() async {
        await SemanticChecks.check("The real camera encoder produces an in-memory decodable JPEG at bounded resolution") {
            let encoder = CameraFrameEncoder()
            let source = try pixelBuffer(width: 1280, height: 720)
            guard let frame = encoder.encode(source, at: 12.5),
                  let imageSource = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
                throw SemanticTestFailure(description: "The native frame encoder produced no decodable image")
            }
            try require(frame.width == 960 && frame.height == 540, "Camera scaling changed aspect ratio or exceeded its bound")
            try require(image.width == frame.width && image.height == frame.height, "JPEG metadata disagrees with the frame envelope")
            try require(frame.capturedAt == 12.5, "Encoding replaced capture time with completion time")
            try require(frame.jpeg.starts(with: [0xff, 0xd8]), "The output is not a JPEG")
            try require(frame.signature.count == 64 * 36 * 4, "The change signature is incomplete")
        }
        await SemanticChecks.check("Small images retain their size and real pixel changes affect the signature") {
            let encoder = CameraFrameEncoder()
            guard let first = encoder.encode(try pixelBuffer(width: 64, height: 36), at: 0),
                  let second = encoder.encode(try pixelBuffer(width: 64, height: 36, inverted: true), at: 2) else {
                throw SemanticTestFailure(description: "Small synthetic frames could not be encoded")
            }
            try require(first.width == 64 && first.height == 36, "The encoder upscaled a small camera frame")
            try require(FrameWindow.difference(first.signature, second.signature) > 8, "The signature does not represent actual camera pixels")
            try require(first.jpeg != second.jpeg, "Different camera pixels produced an unchanged image")
        }
    }
}
