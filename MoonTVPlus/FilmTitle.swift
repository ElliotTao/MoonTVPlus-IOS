import Foundation

struct FilmTitle {
    // Preferred source order within the same release year.
    enum Match: CaseIterable { case exact, yearSuffix, doubanID }

    let normalized: String
    private let seasons: [Int]

    // Match before removing spaces so the final 's' in an English word isn't a season prefix.
    private static let season = try! NSRegularExpression(pattern: #"""
        (?x)
        第\s*(?:[一二两三四五六七八九]?十[一二三四五六七八九]?|[一二两三四五六七八九])\s*季
        | (?:第\s*|(?<![0-9]))[0-9]{1,3}\s*季
        | (?<![a-z])s(?:eason)?\s*[0-9]{1,3}(?=(?:[0-9]{4})?(?:[^a-z0-9]|$))
        """#)
    private static let separators = Set("·•・‧.:,、。/‐‑–—-_()[]【】《》「」")

    init(_ title: String) {
        let text = title.precomposedStringWithCompatibilityMapping.lowercased()
        let matches = Self.season.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var value = text
        var numbers = [Int]()
        for match in matches.reversed() {
            guard let range = Range(match.range, in: value) else { continue }
            let digits = value[range].filter { $0.wholeNumberValue != nil }
            let number = Int(digits) ?? Self.chineseNumber(digits)
            numbers.append(number)
            value.replaceSubrange(range, with: "第\(number)季")
        }
        seasons = numbers.reversed()
        let compact = value.filter { !$0.isWhitespace && !Self.separators.contains($0) }
        normalized = compact.isEmpty ? text.trimmed : compact
    }

    private static func chineseNumber(_ digits: String) -> Int {
        guard let ten = digits.firstIndex(of: "十") else { return digits.first?.wholeNumberValue ?? 0 }
        let tens = digits[..<ten].first?.wholeNumberValue ?? 1
        let units = digits[digits.index(after: ten)...].first?.wholeNumberValue ?? 0
        return tens * 10 + units
    }

    var withoutYearSuffix: String? {
        guard normalized.count > 4, normalized.suffix(4).allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(normalized.dropLast(4))
    }

    func match(_ expected: FilmTitle, sameDouban: Bool = false) -> Match? {
        guard seasons == expected.seasons else { return nil }
        if normalized == expected.normalized { return .exact }
        if withoutYearSuffix == expected.normalized { return .yearSuffix }
        return sameDouban ? .doubanID : nil
    }

    // The shorter title is only a search term. Matching still requires the original seasons.
    var searchAlternative: String {
        let series = normalized.replacingOccurrences(of: #"第[0-9]+季"#, with: "", options: .regularExpression)
        return series.isEmpty ? normalized : series
    }
}
