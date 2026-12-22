import AppKit
import Foundation
import ImageIO
import PDFKit
import Vision

enum ClipboardOCRSkipReason: String, Sendable, Equatable {
    case imageByteLimit
    case imagePixelLimit
    case pdfByteLimit
    case pdfPageLimit
    case pdfEncrypted
    case unsupportedItem
}

enum ClipboardOCRFailureReason: String, Sendable, Equatable {
    case sourceUnavailable
    case recognitionFailed
    case timedOut
    case pageTimedOut
}

enum ClipboardOCRExecutionOutcome: Sendable, Equatable {
    case completed
    case deferred
    case skipped(ClipboardOCRSkipReason)
    case failed(ClipboardOCRFailureReason)
}

enum ClipboardOCRInputDecision: Sendable, Equatable {
    case accepted
    case skipped(ClipboardOCRSkipReason)
}

enum ClipboardOCRServiceResult: Sendable, Equatable {
    case completed(ClipboardOCRMatch)
    case skipped(ClipboardOCRSkipReason)
    case failed(ClipboardOCRFailureReason)
}

enum ClipboardOCRInputPolicy {
    static let maximumImageBytes = 32 * 1_024 * 1_024
    static let maximumImagePixels = 32_000_000
    static let downsampleMaxPixelEdge = 4_096
    static let maximumPDFBytes = 50 * 1_024 * 1_024
    static let maximumPDFPages = 25
    static let itemTimeoutNanoseconds: UInt64 = 10_000_000_000
    static let pageTimeoutNanoseconds: UInt64 = 2_000_000_000

    static func imageDecision(
        byteCount: Int,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> ClipboardOCRInputDecision {
        guard byteCount <= maximumImageBytes else {
            return .skipped(.imageByteLimit)
        }
        let (pixelCount, overflow) = max(0, pixelWidth).multipliedReportingOverflow(
            by: max(0, pixelHeight)
        )
        guard !overflow, pixelCount <= maximumImagePixels else {
            return .skipped(.imagePixelLimit)
        }
        return .accepted
    }

    static func pdfDecision(
        byteCount: Int,
        pageCount: Int
    ) -> ClipboardOCRInputDecision {
        guard byteCount <= maximumPDFBytes else {
            return .skipped(.pdfByteLimit)
        }
        guard pageCount <= maximumPDFPages else {
            return .skipped(.pdfPageLimit)
        }
        return .accepted
    }
}

enum PreviewOCREntity: Hashable, Sendable {
    case email(String)
    case phone(String)
    case url(String)

    var displayText: String {
        switch self {
        case .email(let value), .phone(let value), .url(let value):
            return value
        }
    }

    var symbolName: String {
        switch self {
        case .email:
            return "envelope"
        case .phone:
            return "phone"
        case .url:
            return "link"
        }
    }
}

enum PreviewOCRActionURLBuilder {
    static func safeURL(for entity: PreviewOCREntity) -> URL? {
        switch entity {
        case .url(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
                  trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                return nil
            }
            let candidate = trimmed.lowercased().hasPrefix("www.") ? "https://\(trimmed)" : trimmed
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host,
                  !host.isEmpty else {
                return nil
            }
            return url
        case .email(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
                  trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  let atIndex = trimmed.firstIndex(of: "@"),
                  atIndex != trimmed.startIndex,
                  atIndex != trimmed.index(before: trimmed.endIndex),
                  trimmed[trimmed.index(after: atIndex)...].contains(".") else {
                return nil
            }
            var components = URLComponents()
            components.scheme = "mailto"
            components.path = trimmed
            return components.url
        case .phone(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
                return nil
            }
            var sanitized = ""
            var digitCount = 0
            for (index, scalar) in trimmed.unicodeScalars.enumerated() {
                if scalar == "+", index == 0, sanitized.isEmpty {
                    sanitized.append("+")
                } else if scalar.value >= 0x30 && scalar.value <= 0x39 {
                    sanitized.append(Character(scalar))
                    digitCount += 1
                } else if scalar == " " || scalar == "-" || scalar == "(" || scalar == ")" || scalar == "." {
                    continue
                } else {
                    return nil
                }
            }
            guard (7...15).contains(digitCount) else {
                return nil
            }
            return URL(string: "tel:\(sanitized)")
        }
    }
}

struct ClipboardOCRTextRegion: Codable, Sendable, Equatable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct ClipboardOCRMatch: Sendable, Equatable {
    let text: String
    let emails: [String]
    let phoneNumbers: [String]
    let urls: [String]
    let textRegions: [ClipboardOCRTextRegion]
}

actor ClipboardOCRService {
    static let shared = ClipboardOCRService()

    nonisolated func recognizeImage(at url: URL) async -> ClipboardOCRMatch? {
        guard case .completed(let match) = await recognizeImageResult(at: url) else {
            return nil
        }
        return match
    }

    nonisolated func recognizeImageResult(at url: URL) async -> ClipboardOCRServiceResult {
        let prepared: ClipboardOCRPreparation<ClipboardOCRSendableCGImage> = await Task.detached(priority: .utility) {
            guard !Task.isCancelled else {
                return .terminal(.failed(.recognitionFailed))
            }
            guard let byteCount = Self.fileByteCount(at: url),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
                return .terminal(.failed(.sourceUnavailable))
            }

            switch ClipboardOCRInputPolicy.imageDecision(
                byteCount: byteCount,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            ) {
            case .accepted:
                break
            case .skipped(let reason):
                return .terminal(.skipped(reason))
            }

            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: ClipboardOCRInputPolicy.downsampleMaxPixelEdge,
                kCGImageSourceShouldCacheImmediately: false
            ]
            guard !Task.isCancelled,
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return .terminal(.failed(.recognitionFailed))
            }
            return .ready(ClipboardOCRSendableCGImage(cgImage))
        }.value

        switch prepared {
        case .terminal(let terminal):
            return terminal
        case .ready(let imageBox):
            guard !Task.isCancelled,
                  let match = await Self.recognize(cgImage: imageBox.image, orientation: .up) else {
                return .failed(.recognitionFailed)
            }
            return .completed(match)
        }
    }

    nonisolated func recognizePDF(at url: URL) async -> ClipboardOCRMatch? {
        guard case .completed(let match) = await recognizePDFResult(at: url) else {
            return nil
        }
        return match
    }

    nonisolated func recognizePDFResult(at url: URL) async -> ClipboardOCRServiceResult {
        let opened: ClipboardOCRPreparation<ClipboardOCRSendablePDFDocument> = await Task.detached(priority: .utility) {
            guard !Task.isCancelled else {
                return .terminal(.failed(.recognitionFailed))
            }
            guard let byteCount = Self.fileByteCount(at: url),
                  let pdfDocument = PDFDocument(url: url) else {
                return .terminal(.failed(.sourceUnavailable))
            }
            if pdfDocument.isLocked {
                return .terminal(.skipped(.pdfEncrypted))
            }
            let pageCount = pdfDocument.pageCount
            guard pageCount > 0 else {
                return .terminal(.failed(.recognitionFailed))
            }
            switch ClipboardOCRInputPolicy.pdfDecision(
                byteCount: byteCount,
                pageCount: pageCount
            ) {
            case .accepted:
                return .ready(ClipboardOCRSendablePDFDocument(pdfDocument))
            case .skipped(let reason):
                return .terminal(.skipped(reason))
            }
        }.value

        let documentBox: ClipboardOCRSendablePDFDocument
        switch opened {
        case .terminal(let terminal):
            return terminal
        case .ready(let box):
            documentBox = box
        }

        var recognizedTexts: [String] = []
        var emailOrder: [String] = []
        var seenEmailsLowercased: Set<String> = []
        var phoneNumbers: Set<String> = []
        var urls: Set<String> = []
        var didTimeoutWithPartialResult = false

        let pageCount = documentBox.pageCount
        for index in 0..<pageCount {
            guard !Task.isCancelled else {
                return .failed(.recognitionFailed)
            }

            let extractedPage: ClipboardOCRPDFPagePayload = await Task.detached(priority: .utility) {
                guard !Task.isCancelled,
                      let page = documentBox.document.page(at: index) else {
                    return .missing
                }
                let nativeText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !nativeText.isEmpty {
                    return .nativeText(nativeText)
                }
                if let pageImage = page.thumbnail(
                    of: NSSize(width: 2048, height: 2048),
                    for: .mediaBox
                ).cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    return .renderedImage(ClipboardOCRSendableCGImage(pageImage))
                }
                return .missing
            }.value

            let pageMatch: ClipboardOCRMatch?
            switch extractedPage {
            case .nativeText(let nativeText):
                pageMatch = Self.extractMatches(from: nativeText)
            case .renderedImage(let imageBox):
                let pageTask = Task {
                    await Self.recognize(cgImage: imageBox.image, orientation: .up)
                }
                let pageResult = await ClipboardOCRTimeout.wait(
                    for: pageTask,
                    nanoseconds: ClipboardOCRInputPolicy.pageTimeoutNanoseconds
                )
                switch pageResult {
                case .value(let match):
                    pageMatch = match
                case .timedOut:
                    pageTask.cancel()
                    pageMatch = nil
                    let hasPartialResult = !recognizedTexts.isEmpty
                        || !emailOrder.isEmpty
                        || !phoneNumbers.isEmpty
                        || !urls.isEmpty
                    if hasPartialResult {
                        didTimeoutWithPartialResult = true
                        break
                    }
                    return .failed(.pageTimedOut)
                case .cancelled:
                    pageTask.cancel()
                    return .failed(.recognitionFailed)
                }
            case .missing:
                pageMatch = nil
            }

            if didTimeoutWithPartialResult {
                break
            }
            if let pageMatch {
                if !pageMatch.text.isEmpty {
                    recognizedTexts.append(pageMatch.text)
                }
                for email in pageMatch.emails where seenEmailsLowercased.insert(email.lowercased()).inserted {
                    emailOrder.append(email)
                }
                phoneNumbers.formUnion(pageMatch.phoneNumbers)
                urls.formUnion(pageMatch.urls)
            }
        }

        let text = recognizedTexts.joined(separator: "\n")
        return .completed(
            ClipboardOCRMatch(
                text: text,
                emails: emailOrder.sorted { $0.lowercased() < $1.lowercased() },
                phoneNumbers: Array(phoneNumbers).sorted(),
                urls: Array(urls).sorted(),
                textRegions: []
            )
        )
    }

    nonisolated private static func recognize(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) async -> ClipboardOCRMatch? {
        let imageBox = ClipboardOCRSendableCGImage(cgImage)
        let requestBox = ClipboardOCRCancellableRequestBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ClipboardOCRMatch?, Never>) in
                let resolution = ClipboardOCROneShotContinuation(continuation)
                requestBox.attachResolution(resolution)
                guard !Task.isCancelled else {
                    resolution.resolve(nil)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    guard !requestBox.isCancelled else {
                        resolution.resolve(nil)
                        return
                    }
                    let request = VNRecognizeTextRequest { request, error in
                        guard error == nil,
                              let observations = request.results as? [VNRecognizedTextObservation] else {
                            resolution.resolve(nil)
                            return
                        }

                        let recognized = observations.compactMap { observation -> (String, CGRect)? in
                            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !text.isEmpty else {
                                return nil
                            }

                            return (text, observation.boundingBox)
                        }
                        let texts = recognized.map(\.0)
                        let combinedText = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        let matches = Self.extractMatches(
                            from: combinedText,
                            textRegions: recognized.map { text, box in
                                ClipboardOCRTextRegion(
                                    text: text,
                                    x: box.minX,
                                    y: box.minY,
                                    width: box.width,
                                    height: box.height
                                )
                            }
                        )
                        resolution.resolve(matches)
                    }

                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = false
                    let preferredLanguages = ["zh-Hans", "en-US"]
                    if let supported = try? request.supportedRecognitionLanguages() {
                        let supportedSet = Set(supported)
                        let filtered = preferredLanguages.filter { supportedSet.contains($0) }
                        if !filtered.isEmpty {
                            request.recognitionLanguages = filtered
                        }
                    } else {
                        request.recognitionLanguages = preferredLanguages
                    }

                    guard requestBox.install(request) else {
                        request.cancel()
                        resolution.resolve(nil)
                        return
                    }

                    let handler = VNImageRequestHandler(
                        cgImage: imageBox.image,
                        orientation: orientation,
                        options: [:]
                    )
                    do {
                        try handler.perform([request])
                    } catch {
                        resolution.resolve(nil)
                    }
                }
            }
        } onCancel: {
            requestBox.cancel()
        }
    }

    nonisolated private static func fileByteCount(at url: URL) -> Int? {
        try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }

    nonisolated static func extractMatches(
        from text: String,
        textRegions: [ClipboardOCRTextRegion] = []
    ) -> ClipboardOCRMatch {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map(String.init)

        let rawEmails = matches(in: text, regex: ClipboardOCRRegexCache.email)
        var seenEmailsLowercased: Set<String> = []
        var uniqueEmails: [String] = []
        for email in rawEmails where seenEmailsLowercased.insert(email.lowercased()).inserted {
            uniqueEmails.append(email)
        }

        let urlScanText = mergeWrappedURLLines(lines)
        let rawURLs = matches(in: urlScanText, regex: ClipboardOCRRegexCache.url)
        var uniqueURLs: Set<String> = []
        for rawURL in rawURLs {
            if let normalized = normalizeExtractedURL(rawURL) {
                uniqueURLs.insert(normalized)
            }
        }

        let phoneNumbers = Set(extractPhoneNumbers(in: text))

        return ClipboardOCRMatch(
            text: lines.joined(separator: "\n"),
            emails: uniqueEmails.sorted { $0.lowercased() < $1.lowercased() },
            phoneNumbers: phoneNumbers.sorted(),
            urls: uniqueURLs.sorted(),
            textRegions: textRegions
        )
    }

    nonisolated private static func mergeWrappedURLLines(_ lines: [String]) -> String {
        guard lines.count > 1 else {
            return lines.joined(separator: "\n")
        }
        var merged: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if var previous = merged.last,
               shouldJoinWrappedURL(previous: previous, next: trimmed) {
                previous.append(trimmed)
                merged[merged.count - 1] = previous
            } else {
                merged.append(line)
            }
        }
        return merged.joined(separator: "\n")
    }

    nonisolated private static func shouldJoinWrappedURL(previous: String, next: String) -> Bool {
        guard !next.isEmpty,
              let lastChar = previous.last,
              "/?&=_-:%.".contains(lastChar),
              !next.lowercased().hasPrefix("http://"),
              !next.lowercased().hasPrefix("https://"),
              !next.lowercased().hasPrefix("www.") else {
            return false
        }
        let lowerPrevious = previous.lowercased()
        guard let urlRange = lowerPrevious.range(of: "https://", options: .backwards)
                ?? lowerPrevious.range(of: "http://", options: .backwards)
                ?? lowerPrevious.range(of: "www.", options: .backwards) else {
            return false
        }
        let tail = previous[urlRange.lowerBound...]
        guard tail.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return false
        }
        return next.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }

    nonisolated private static func normalizeExtractedURL(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailingPunctuation = Set<Character>("。，；：！,.;:!?\"'`】」》>]")
        while let last = cleaned.last {
            if trailingPunctuation.contains(last) {
                cleaned.removeLast()
            } else if last == ")" || last == "）" {
                let openChar: Character = (last == ")") ? "(" : "（"
                let opens = cleaned.filter { $0 == openChar }.count
                let closes = cleaned.filter { $0 == last }.count
                if closes > opens {
                    cleaned.removeLast()
                } else {
                    break
                }
            } else {
                break
            }
        }
        guard !cleaned.isEmpty else {
            return nil
        }
        let normalized = cleaned.lowercased().hasPrefix("www.") ? "https://\(cleaned)" : cleaned
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              host.contains(".") else {
            return nil
        }
        return normalized
    }

    nonisolated private static func extractPhoneNumbers(in text: String) -> [String] {
        ClipboardOCRPhoneDetectorCache.shared.matches(in: text).compactMap { candidate in
            guard isPlausiblePhoneNumber(candidate.matched, detected: candidate.detected) else {
                return nil
            }
            return candidate.matched
        }
    }

    nonisolated private static func isPlausiblePhoneNumber(_ matched: String, detected: String) -> Bool {
        let candidate = matched.isEmpty ? detected : matched
        guard !candidate.isEmpty,
              !matchesFullRegex(candidate, regex: ClipboardOCRRegexCache.datePattern),
              !matchesFullRegex(candidate, regex: ClipboardOCRRegexCache.timePattern),
              !matchesFullRegex(candidate, regex: ClipboardOCRRegexCache.dateTimePattern) else {
            return false
        }
        let digitCount = candidate.unicodeScalars.reduce(into: 0) { count, scalar in
            if scalar.value >= 0x30 && scalar.value <= 0x39 {
                count += 1
            }
        }
        guard (7...15).contains(digitCount) else {
            return false
        }
        return PreviewOCRActionURLBuilder.safeURL(for: .phone(candidate)) != nil
    }

    nonisolated private static func matchesFullRegex(_ text: String, regex: ClipboardOCRRegexBox?) -> Bool {
        guard let regex else {
            return false
        }
        return regex.hasFirstMatch(in: text)
    }

    nonisolated private static func matches(in text: String, regex: ClipboardOCRRegexBox?) -> [String] {
        guard let regex else {
            return []
        }
        return regex.matches(in: text)
    }
}

private enum ClipboardOCRPreparation<Value: Sendable>: Sendable {
    case ready(Value)
    case terminal(ClipboardOCRServiceResult)
}

private final class ClipboardOCRSendableCGImage: @unchecked Sendable {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }
}

private final class ClipboardOCRSendablePDFDocument: @unchecked Sendable {
    let document: PDFDocument
    let pageCount: Int

    init(_ document: PDFDocument) {
        self.document = document
        self.pageCount = document.pageCount
    }
}

private enum ClipboardOCRPDFPagePayload: Sendable {
    case nativeText(String)
    case renderedImage(ClipboardOCRSendableCGImage)
    case missing
}

private final class ClipboardOCRCancellableRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var resolution: ClipboardOCROneShotContinuation<ClipboardOCRMatch?>?
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func attachResolution(_ resolution: ClipboardOCROneShotContinuation<ClipboardOCRMatch?>) {
        let alreadyCancelled = lock.withLock { () -> Bool in
            self.resolution = resolution
            return cancelled
        }
        if alreadyCancelled {
            resolution.resolve(nil)
        }
    }

    func install(_ request: VNRecognizeTextRequest) -> Bool {
        lock.withLock {
            guard !cancelled else {
                return false
            }
            self.request = request
            return true
        }
    }

    func cancel() {
        let (requestToCancel, resolutionToResolve) = lock.withLock {
            () -> (VNRecognizeTextRequest?, ClipboardOCROneShotContinuation<ClipboardOCRMatch?>?) in
            cancelled = true
            let currentRequest = request
            request = nil
            return (currentRequest, resolution)
        }
        requestToCancel?.cancel()
        resolutionToResolve?.resolve(nil)
    }
}

private final class ClipboardOCRRegexBox: @unchecked Sendable {
    private let regex: NSRegularExpression

    init?(pattern: String) {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        self.regex = regex
    }

    func hasFirstMatch(in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    func matches(in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else {
                return nil
            }
            return String(text[matchRange])
        }
    }
}

private enum ClipboardOCRRegexCache {
    static let email = ClipboardOCRRegexBox(
        pattern: "(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}(?![A-Za-z0-9.-])"
    )
    static let url = ClipboardOCRRegexBox(
        pattern: "(?<![A-Za-z0-9@.-])(?:https?://|www\\.)[^\\s\\p{Han}。，；：！？、（）【】「」『』《》“”‘’]+"
    )
    static let datePattern = ClipboardOCRRegexBox(
        pattern: "^\\d{4}[-/.年]\\d{1,2}[-/.月]\\d{1,2}日?$"
    )
    static let timePattern = ClipboardOCRRegexBox(
        pattern: "^\\d{1,2}:\\d{2}(?::\\d{2})?$"
    )
    static let dateTimePattern = ClipboardOCRRegexBox(
        pattern: "^\\d{4}[-/.]\\d{1,2}[-/.]\\d{1,2}[ T]\\d{1,2}:\\d{2}(?::\\d{2})?$"
    )
}

private final class ClipboardOCRPhoneDetectorCache: @unchecked Sendable {
    static let shared = ClipboardOCRPhoneDetectorCache()

    private let lock = NSLock()
    private let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue
    )

    func matches(in text: String) -> [(matched: String, detected: String)] {
        guard let detector else {
            return []
        }
        return lock.withLock {
            let range = NSRange(text.startIndex..., in: text)
            return detector.matches(in: text, options: [], range: range).compactMap { result in
                guard let detected = result.phoneNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !detected.isEmpty,
                      let matchRange = Range(result.range, in: text) else {
                    return nil
                }
                let matched = String(text[matchRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (matched, detected)
            }
        }
    }
}

final class ClipboardOCROneShotContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func resolve(_ value: sending Value) -> Bool {
        let continuation = lock.withLock {
            () -> CheckedContinuation<Value, Never>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        guard let continuation else {
            return false
        }
        continuation.resume(returning: value)
        return true
    }
}

enum ClipboardOCRTimeoutResult<Value: Sendable>: Sendable {
    case value(Value)
    case timedOut
    case cancelled
}

enum ClipboardOCRTimeout {
    static func wait<Value: Sendable>(
        for task: Task<Value, Never>,
        nanoseconds: UInt64
    ) async -> ClipboardOCRTimeoutResult<Value> {
        let driver = ClipboardOCRTimeoutDriver<Value>()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                driver.install(continuation)
                let valueTask = Task {
                    let value = await task.value
                    driver.resolve(.value(value))
                }
                let sleepTask = Task {
                    do {
                        try await Task.sleep(nanoseconds: nanoseconds)
                        driver.resolve(.timedOut)
                    } catch {
                        // The result task or caller cancellation owns completion.
                    }
                }
                driver.attach(valueTask: valueTask, sleepTask: sleepTask)
            }
        } onCancel: {
            task.cancel()
            driver.resolve(.cancelled)
        }
        switch result {
        case .value:
            break
        case .timedOut, .cancelled:
            task.cancel()
        }
        return result
    }
}

private final class ClipboardOCRTimeoutDriver<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ClipboardOCRTimeoutResult<Value>, Never>?
    private var pendingResult: ClipboardOCRTimeoutResult<Value>?
    private var valueTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var isResolved = false

    func install(
        _ continuation: CheckedContinuation<ClipboardOCRTimeoutResult<Value>, Never>
    ) {
        lock.lock()
        if let pendingResult {
            lock.unlock()
            continuation.resume(returning: pendingResult)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func attach(valueTask: Task<Void, Never>, sleepTask: Task<Void, Never>) {
        let shouldCancelImmediately = lock.withLock { () -> Bool in
            if isResolved {
                return true
            }
            self.valueTask = valueTask
            self.sleepTask = sleepTask
            return false
        }
        if shouldCancelImmediately {
            valueTask.cancel()
            sleepTask.cancel()
        }
    }

    func resolve(_ result: ClipboardOCRTimeoutResult<Value>) {
        let (continuationToResume, valueTaskToCancel, sleepTaskToCancel) = lock.withLock {
            () -> (CheckedContinuation<ClipboardOCRTimeoutResult<Value>, Never>?, Task<Void, Never>?, Task<Void, Never>?) in
            guard !isResolved else {
                return (nil, nil, nil)
            }
            isResolved = true
            let currentValueTask = valueTask
            let currentSleepTask = sleepTask
            valueTask = nil
            sleepTask = nil
            guard let continuation else {
                pendingResult = result
                return (nil, currentValueTask, currentSleepTask)
            }
            self.continuation = nil
            return (continuation, currentValueTask, currentSleepTask)
        }
        valueTaskToCancel?.cancel()
        sleepTaskToCancel?.cancel()
        continuationToResume?.resume(returning: result)
    }
}
