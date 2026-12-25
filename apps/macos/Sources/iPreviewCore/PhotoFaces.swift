import Accelerate
import Foundation
import ImageIO
import Vision

// Bounds are normalized to the upright image, with the origin at its top left.
struct FaceDescriptor: Sendable {
    let bounds: CGRect
    let feature: [Float]

    static func detect(_ photo: ClassifiedPhoto) async throws -> [Self] {
        let url = try photo.media.readableURL()
        guard let stamp = photo.liveStamp, PhotoStamp(url) == stamp,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
            ] as CFDictionary) else { throw FileError.unavailable }
        let detect = VNDetectFaceLandmarksRequest()
        detect.preferBackgroundProcessing = true
        try VNImageRequestHandler(cgImage: image).perform([detect])
        var faces: [Self] = []
        for face in detect.results ?? [] {
            try Task.checkCancellation()
            let box = face.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !box.isEmpty, let crop = alignedCrop(image, face: face) else { continue }
            let request = VNGenerateImageFeaturePrintRequest()
            request.revision = VNGenerateImageFeaturePrintRequestRevision2
            request.preferBackgroundProcessing = true
            try VNImageRequestHandler(cgImage: crop).perform([request])
            guard let result = request.results?.first, result.elementType == .float,
                  result.elementCount > 0 else { throw PhotoEditError(message: "无法生成人脸特征。") }
            let feature = result.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            faces.append(Self(bounds: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height),
                              feature: feature))
        }
        guard PhotoStamp(url) == stamp else { throw FileError.unavailable }
        return faces
    }

    // Align eye centers to (70, 134) and (154, 134) in a 224 px Quartz canvas.
    // This reduces roll, scale and background differences before generating the image feature print.
    private static func alignedCrop(_ image: CGImage, face: VNFaceObservation) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        func center(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let points = region?.pointsInImage(imageSize: size), !points.isEmpty else { return nil }
            let count = CGFloat(points.count)
            return CGPoint(x: points.map(\.x).reduce(0, +) / count, y: points.map(\.y).reduce(0, +) / count)
        }
        guard let context = CGContext(data: nil, width: 224, height: 224, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        if let a = center(face.landmarks?.leftEye), let b = center(face.landmarks?.rightEye),
           abs(a.x - b.x) > 1 {
            let (left, right) = a.x < b.x ? (a, b) : (b, a)
            let scale = 84 / hypot(left.x - right.x, left.y - right.y)
            context.translateBy(x: 112, y: 134)
            context.scaleBy(x: scale, y: scale)
            context.rotate(by: -atan2(right.y - left.y, right.x - left.x))
            context.translateBy(x: -(left.x + right.x) / 2, y: -(left.y + right.y) / 2)
        } else {
            let box = VNImageRectForNormalizedRect(face.boundingBox, image.width, image.height)
            context.translateBy(x: 112, y: 112)
            context.scaleBy(x: 224 / box.width, y: 224 / box.width)
            context.translateBy(x: -box.midX, y: -box.midY)
        }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}

struct FaceGroups {
    private struct Center {
        var mean: [Float]
        var count: Float
    }
    private var centers: [Int64: Center] = [:]

    mutating func include(_ feature: [Float], in id: Int64) {
        guard var center = centers[id], center.mean.count == feature.count else {
            centers[id] = Center(mean: feature, count: 1)
            return
        }
        center.count += 1
        center.mean = vDSP.linearInterpolate(center.mean, feature, using: 1 / center.count)
        centers[id] = center
    }

    // Match the clearest pairs first. Two faces in one image cannot claim the same person.
    func assignments(for faces: [FaceDescriptor]) -> [Int: Int64] {
        var candidates: [(distance: Float, face: Int, person: Int64)] = []
        for (index, face) in faces.enumerated() {
            for (id, center) in centers where center.mean.count == face.feature.count {
                let d = vDSP.distanceSquared(face.feature, center.mean)
                if d <= 0.60 * 0.60 { candidates.append((d, index, id)) }
            }
        }
        var used: Set<Int64> = []
        var assigned: [Int: Int64] = [:]
        for candidate in candidates.sorted(by: { ($0.distance, $0.face, $0.person) < ($1.distance, $1.face, $1.person) }) {
            if assigned[candidate.face] == nil, used.insert(candidate.person).inserted {
                assigned[candidate.face] = candidate.person
            }
        }
        return assigned
    }
}
