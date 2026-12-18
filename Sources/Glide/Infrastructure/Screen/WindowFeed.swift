import AppKit
import os
import ScreenCaptureKit
import Vision
import CoreImage

struct Label {
    let text: String
    let rect: CGRect // normalized, top left
    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    static func locate(_ name: String, in labels: [Label]) throws -> Label {
        let matches = labels.filter { $0.text.caseInsensitiveCompare(name) == .orderedSame }
        guard matches.count == 1 else {
            throw Problem(matches.isEmpty ? "No exact match for “\(name)”. Try the full visible label." : "Multiple matches. Choose a unique label.")
        }
        return matches[0]
    }
    func check(_ current: [Label]) throws -> Label {
        let next = try Label.locate(text, in: current)
        guard rect.contains(next.center), next.rect.contains(center) else {
            throw Problem("The control moved. Ask again.")
        }
        return next
    }
}

func recognize(_ image: CGImage) throws -> [Label] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap {
        guard let candidate = $0.topCandidates(1).first, candidate.confidence > 0.45 else { return nil }
        let box = $0.boundingBox
        return Label(text: candidate.string, rect: CGRect(x: box.minX, y: 1-box.maxY, width: box.width, height: box.height))
    }
}

typealias Feed = GlideWindowStream
