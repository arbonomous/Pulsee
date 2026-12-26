import ApplicationServices
import CoreGraphics
import Foundation
import Vision

public struct TextExtractionResult: Sendable {
    public let text: String
    public let source: ExtractionSource
    public let windowTitle: String?
    public let documentPathOrURL: String?

    public init(
        text: String,
        source: ExtractionSource,
        windowTitle: String? = nil,
        documentPathOrURL: String? = nil
    ) {
        self.text = text
        self.source = source
        self.windowTitle = windowTitle
        self.documentPathOrURL = documentPathOrURL
    }
}

/// Extracts text from active windows via macOS Accessibility API first,
/// falling back to on-device Apple Vision OCR (`VNRecognizeTextRequest`).
/// Never writes or retains raw screenshot images.
public actor TextExtractor {
    private static let maxAXDepth = 14
    private static let maxAXNodes = 400
    private static let maxAXDurationSeconds: TimeInterval = 0.15
    private static let minimumAXCharacterCount = 40
    private static let maxExtractedCharacters = 4_000

    public init() {}

    // MARK: - Pass 1: Accessibility API

    public func extractViaAccessibility(pid: pid_t) -> TextExtractionResult? {
        guard AXIsProcessTrusted() else { return nil }

        let appElement = AXUIElementCreateApplication(pid)
        guard let windowObj = copyAXAttribute(appElement, attribute: kAXFocusedWindowAttribute as String),
              CFGetTypeID(windowObj) == AXUIElementGetTypeID() else {
            return nil
        }

        let focusedWindow = windowObj as! AXUIElement
        let windowTitle = copyAXString(focusedWindow, attribute: kAXTitleAttribute as String)
        let documentAttr = copyAXString(focusedWindow, attribute: kAXDocumentAttribute as String)

        var lines: [String] = []
        var seen: Set<String> = []
        var visitedNodes = 0
        let deadline = Date().addingTimeInterval(Self.maxAXDurationSeconds)

        func collect(_ element: AXUIElement, depth: Int) {
            guard depth <= Self.maxAXDepth,
                  visitedNodes < Self.maxAXNodes,
                  Date() < deadline else {
                return
            }
            visitedNodes += 1

            let role = copyAXString(element, attribute: kAXRoleAttribute as String) ?? ""
            // Never inspect secure password fields.
            if role == "AXSecureTextField" {
                return
            }

            if let sizeValue = copyAXAttribute(element, attribute: kAXSizeAttribute as String),
               CFGetTypeID(sizeValue) == AXValueGetTypeID() {
                var size = CGSize.zero
                if AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
                   (size.width <= 0 || size.height <= 0) && depth > 1 {
                    return
                }
            }

            for attr in [
                kAXSelectedTextAttribute as String,
                kAXValueAttribute as String,
                kAXTitleAttribute as String,
                kAXDescriptionAttribute as String
            ] {
                guard let value = copyAXString(element, attribute: attr) else { continue }
                let cleaned = value
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard cleaned.count >= 2, cleaned.count <= 2_000 else { continue }
                if seen.insert(cleaned).inserted {
                    lines.append(cleaned)
                }
            }

            guard let childrenObj = copyAXAttribute(element, attribute: kAXChildrenAttribute as String),
                  let children = childrenObj as? [AXUIElement] else {
                return
            }

            for child in children {
                if visitedNodes >= Self.maxAXNodes || Date() >= deadline {
                    break
                }
                collect(child, depth: depth + 1)
            }
        }

        collect(focusedWindow, depth: 0)

        let combined = String(lines.joined(separator: "\n").prefix(Self.maxExtractedCharacters))
        let nonWhitespaceCount = combined.filter { !$0.isWhitespace }.count
        guard nonWhitespaceCount >= Self.minimumAXCharacterCount else {
            return nil
        }

        return TextExtractionResult(
            text: combined,
            source: .accessibility,
            windowTitle: windowTitle,
            documentPathOrURL: documentAttr
        )
    }

    // MARK: - Pass 2: Apple Vision OCR Fallback

    public func extractViaVisionOCR(image: CGImage, fastMode: Bool = false) -> TextExtractionResult? {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = fastMode ? .fast : .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US"]
            request.minimumTextHeight = 0.008

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return nil
            }

            guard let observations = request.results, !observations.isEmpty else {
                return nil
            }

            // Sort in reading order: top-to-bottom (higher midY first), then left-to-right.
            let sorted = observations.sorted { lhs, rhs in
                let yDiff = lhs.boundingBox.midY - rhs.boundingBox.midY
                if abs(yDiff) > 0.015 {
                    return yDiff > 0
                }
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }

            var lines: [String] = []
            lines.reserveCapacity(sorted.count)
            for obs in sorted {
                guard let candidate = obs.topCandidates(1).first,
                      candidate.confidence >= 0.35 else {
                    continue
                }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    lines.append(text)
                }
            }

            let joined = String(lines.joined(separator: "\n").prefix(Self.maxExtractedCharacters))
            guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }

            return TextExtractionResult(
                text: joined,
                source: .visionOCR,
                windowTitle: nil,
                documentPathOrURL: nil
            )
        }
    }

    // MARK: - 32x32 Grayscale Fingerprint for Pixel-Diff Gating

    public static func computeFingerprint(image: CGImage, dimension: Int = 32) -> [UInt8]? {
        let count = dimension * dimension
        var pixels = [UInt8](repeating: 0, count: count)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(
            data: &pixels,
            width: dimension,
            height: dimension,
            bitsPerComponent: 8,
            bytesPerRow: dimension,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: dimension, height: dimension))
        return pixels
    }

    public static func meanAbsoluteDifference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 255.0 }
        var totalDiff: Int = 0
        for idx in 0..<lhs.count {
            totalDiff += abs(Int(lhs[idx]) - Int(rhs[idx]))
        }
        return Double(totalDiff) / Double(lhs.count)
    }

    // MARK: - AX Helpers

    private func copyAXAttribute(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success else { return nil }
        return value
    }

    private func copyAXString(_ element: AXUIElement, attribute: String) -> String? {
        guard let raw = copyAXAttribute(element, attribute: attribute) else { return nil }
        if let str = raw as? String {
            return str
        }
        if let attrStr = raw as? NSAttributedString {
            return attrStr.string
        }
        if let url = raw as? URL {
            return url.absoluteString
        }
        return nil
    }
}
