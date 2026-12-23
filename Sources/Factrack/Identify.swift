import Foundation

// Finding the title of a video file (SPEC Appendix D), the same rules as the Python, JavaScript and Dart libraries:
// ids in the names first, then the .nfo files, then (outside this function) the OpenSubtitles hash, a search by
// title and year, and last the viewer's own pick.

/// What a video file is, worked out from its path (and its .nfo files when there are any).
public struct FileIdentity: Codable, Hashable, Sendable {
    public struct IDs: Codable, Hashable, Sendable {
        public var imdb: String?
        public var tmdb: Int?
        public var tvdb: Int?
        public init(imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil) {
            self.imdb = imdb; self.tmdb = tmdb; self.tvdb = tvdb
        }
        public var isEmpty: Bool { imdb == nil && tmdb == nil && tvdb == nil }
    }

    /// "movie" or "episode".
    public var kind: String
    /// The title path (SPEC 9.1), such as `movies/tt0111161` or `tv/tt0903747/s01e02`, when the ids say it.
    public var key: String?
    /// For an episode, the show's ids.
    public var ids: IDs
    /// The movie's (or show's) title as the name gives it, for a search when there is no key.
    public var title: String
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    /// How it was found: "tag" (an id in a name), "nfo" or "name" (only a title to search for).
    public var by: String
}

extension Factrack {
    /// File extensions treated as video.
    public static let videoExtensions: Set<String> = [
        "3gp", "avi", "divx", "flv", "iso", "m2ts", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "mts",
        "ogm", "ogv", "ts", "vob", "webm", "wmv",
    ]

    /// What a video file is, from its path (SPEC Appendix D). `nfo` is the text of the .nfo file beside the video,
    /// `showNfo` of tvshow.nfo in the show's folder. `key` is nil when no id was found: then search for `title`
    /// and `year`, or ask the viewer.
    public static func identify(path: String, nfo: String? = nil, showNfo: String? = nil) -> FileIdentity {
        IdentifyRules.identify(path: path, nfo: nfo, showNfo: showNfo)
    }

    /// Bytes read from each end of a file for its hash.
    public static let hashChunk = 65536

    /// The OpenSubtitles hash (SPEC Appendix D): the file's size plus every little-endian 64-bit word of its first
    /// and last 64 KiB (`head` and `tail`; a short last word is padded with zeros), modulo 2^64, as 16 hex digits.
    /// With a file on another machine, fetch `head` and `tail` with two HTTP range requests.
    public static func hashParts(size: Int64, head: Data, tail: Data) -> String {
        var h = UInt64(bitPattern: size)
        for chunk in [head, tail] {
            let bytes = [UInt8](chunk)
            var i = 0
            while i < bytes.count {
                var word: UInt64 = 0
                for j in 0..<8 where i + j < bytes.count {
                    word |= UInt64(bytes[i + j]) << (8 * UInt64(j))
                }
                h = h &+ word
                i += 8
            }
        }
        let hex = String(h, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    /// The hash and size of a file on this device.
    public static func fileHash(_ url: URL) throws -> (hash: String, size: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        let n = Int(min(Int64(hashChunk), size))
        try handle.seek(toOffset: 0)
        let head = try handle.read(upToCount: n) ?? Data()
        try handle.seek(toOffset: UInt64(size - Int64(n)))
        let tail = try handle.read(upToCount: n) ?? Data()
        return (hashParts(size: size, head: head, tail: tail), size)
    }
}

/// A small regular expression helper over NSString ranges (works the same on every Apple platform and Linux).
struct Rx: @unchecked Sendable {
    let re: NSRegularExpression
    init(_ pattern: String, caseInsensitive: Bool = true) {
        re = try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }
    func first(_ s: String) -> NSTextCheckingResult? {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }
    func all(_ s: String) -> [NSTextCheckingResult] {
        re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }
    func replace(_ s: String, with t: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                    withTemplate: t)
    }
    func fullMatch(_ s: String) -> Bool {
        guard let m = first(s) else { return false }
        return m.range.location == 0 && m.range.length == (s as NSString).length
    }
    static func group(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String? {
        let r = m.range(at: i)
        return r.location == NSNotFound ? nil : (s as NSString).substring(with: r)
    }
}

enum IdentifyRules {
    static let tag = Rx(#"[\[{](imdb|tmdb|tvdb)(?:id)?[-=](tt\d{7,9}|\d{1,12})[\]}]"#)
    static let bareImdb = Rx(#"(?<![a-z0-9])(tt\d{7,9})(?![a-z0-9])"#)
    static let sxxexx = Rx(#"(?<![a-z0-9])s(\d{1,3})[ ._-]?e(\d{1,4})"#)
    static let nxnn = Rx(#"(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![a-z0-9])"#)
    static let dated = Rx(#"(?<![a-z0-9])(?:18[89][0-9]|19[0-9][0-9]|20[0-9][0-9])([ ._-])(?:0[1-9]|1[0-2])\1(?:0[1-9]|[12][0-9]|3[01])(?![a-z0-9])"#)
    static let numbered = Rx(#" - ([0-9]{2,4})(?:v[0-9])?(?=$| *[\[(]| +- )"#)
    static let yearOnly = Rx(#"^(?:18[89][0-9]|19[0-9][0-9]|20[0-9][0-9])$"#, caseInsensitive: false)
    static let group = Rx(#"^(?:\s*\[[^\]]*\])+"#, caseInsensitive: false)
    static let seasonDir = Rx(#"^(?:(season|series|staffel|saison|temporada)[ ._-]*\d{1,4}|specials|s\d{1,3})$"#)
    static let year = Rx(#"(?<![0-9])(18[89][0-9]|19[0-9][0-9]|20[0-9][0-9])(?![0-9]|x[0-9])"#)
    static let release = Rx(#"(?<![a-z0-9])(2160p|1080p|1080i|720p|576p|480p|4k|uhd|bluray|blu-ray|bdrip|brrip|bdremux|web-dl|webdl|webrip|hdtv|dvdrip|dvd|remux|x264|x265|h264|h265|h\.264|h\.265|hevc|avc|hdr|hdr10|dv|proper|repack|extended|unrated|imax)(?![a-z0-9])"#)
    static let ext = Rx(#"\.[a-z0-9]{2,5}$"#)
    static let nfoUnique = Rx(#"<uniqueid\b[^>]*\btype\s*=\s*["'](imdb|tmdb|tvdb)["'][^>]*>\s*([^<\s]+)\s*</uniqueid>"#)
    static let nfoID = Rx(#"<(imdb|tmdb|tvdb)id>\s*([^<\s]+)\s*<"#)
    static let nfoTmdbURL = Rx(#"themoviedb\.org/(?:movie|tv)/(\d{1,12})"#)
    static let nfoSeason = Rx(#"<season>\s*(\d{1,4})\s*</season>"#)
    static let nfoEpisode = Rx(#"<episode>\s*(\d{1,4})\s*</episode>"#)
    static let episodeDetails = Rx(#"<episodedetails\b"#)
    static let imdbOK = Rx(#"^tt\d{7,9}$"#, caseInsensitive: false)
    static let numOK = Rx(#"^[1-9]\d{0,11}$"#, caseInsensitive: false)
    static let spaces = Rx(#"[ \t]+"#, caseInsensitive: false)
    static let dotsUnderscores = Rx(#"[._]"#, caseInsensitive: false)
    static let leadJunk = Rx(#"^[\s\-\[\](){}.,]+"#, caseInsensitive: false)
    static let trailJunk = Rx(#"[\s\-\[\](){}.,]+$"#, caseInsensitive: false)

    static func add(_ ids: inout FileIdentity.IDs, _ kind: String, _ raw: String) {
        let kind = kind.lowercased()
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case "imdb":
            value = value.lowercased()
            if ids.imdb == nil, imdbOK.fullMatch(value) { ids.imdb = value }
        case "tmdb":
            if ids.tmdb == nil, numOK.fullMatch(value) { ids.tmdb = Int(value) }
        case "tvdb":
            if ids.tvdb == nil, numOK.fullMatch(value) { ids.tvdb = Int(value) }
        default: break
        }
    }

    static func tagIDs(_ text: String) -> FileIdentity.IDs {
        var ids = FileIdentity.IDs()
        for m in tag.all(text) {
            add(&ids, Rx.group(m, 1, in: text) ?? "", Rx.group(m, 2, in: text) ?? "")
        }
        if ids.imdb == nil, let m = bareImdb.first(text) { add(&ids, "imdb", Rx.group(m, 1, in: text) ?? "") }
        return ids
    }

    static func nfoIDs(_ nfo: String?) -> FileIdentity.IDs {
        var ids = FileIdentity.IDs()
        guard let nfo, !nfo.isEmpty else { return ids }
        for m in nfoUnique.all(nfo) { add(&ids, Rx.group(m, 1, in: nfo) ?? "", Rx.group(m, 2, in: nfo) ?? "") }
        for m in nfoID.all(nfo) { add(&ids, Rx.group(m, 1, in: nfo) ?? "", Rx.group(m, 2, in: nfo) ?? "") }
        if ids.imdb == nil, let m = bareImdb.first(nfo) { add(&ids, "imdb", Rx.group(m, 1, in: nfo) ?? "") }
        if ids.tmdb == nil, let m = nfoTmdbURL.first(nfo) { add(&ids, "tmdb", Rx.group(m, 1, in: nfo) ?? "") }
        return ids
    }

    static func cleanName(_ s: String) -> String {
        let s = tag.replace(s, with: " ")
        return s.contains(" ") ? s.replacingOccurrences(of: "_", with: " ") : dotsUnderscores.replace(s, with: " ")
    }

    static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    static let junk: Set<Character> = [" ", "\t", "\n", "\r", "\u{0C}", "\u{0B}", "-", "[", "]", "(", ")", "{", "}", ".", ","]

    /// Spaces, dashes, dots, commas and brackets trimmed from both ends, first the end, then the start, except a
    /// bracket that is part of the name: "The Office (US)", "(500) Days of Summer" and "[REC]" keep theirs.
    static func tidy(_ s: String) -> String {
        var c = Array(spaces.replace(s, with: " ").trimmingCharacters(in: .whitespacesAndNewlines))
        func count(_ ch: Character) -> Int { c.reduce(0) { $0 + ($1 == ch ? 1 : 0) } }
        while let last = c.last, junk.contains(last) {
            if let opener = pairs.first(where: { $0.value == last })?.key, count(opener) >= count(last) { break }
            c.removeLast()
        }
        while let first = c.first, junk.contains(first) {
            if let closer = pairs[first], count(closer) >= count(first) { break }
            c.removeFirst()
        }
        return String(c)
    }

    static func suffix(_ s: String, _ n: Int) -> String { (s as NSString).substring(from: n) }

    static func prefix(_ s: String, _ n: Int) -> String { (s as NSString).substring(to: n) }

    static func titleYear(_ name: String) -> (String, Int?) {
        let s = cleanName(name)
        let years = year.all(s).filter { !tidy(prefix(s, $0.range.location)).isEmpty }
        if let m = years.last {
            return (tidy(prefix(s, m.range.location)), Int(Rx.group(m, 1, in: s) ?? ""))
        }
        if let r = release.first(s) { return (tidy(prefix(s, r.range.location)), nil) }
        return (tidy(s), nil)
    }

    static func identify(path: String, nfo: String?, showNfo: String?) -> FileIdentity {
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        let file = parts.last ?? ""
        let stem = ext.replace(file, with: "")
        let folders = Array(parts.dropLast().reversed())  // nearest first
        var m = sxxexx.first(stem) ?? nxnn.first(stem)
        var season: Int?, episode: Int?
        var byNumber = false
        let nfoIsEpisode = nfo.map { episodeDetails.first($0) != nil } ?? false
        if let m {
            season = Int(Rx.group(m, 1, in: stem) ?? ""); episode = Int(Rx.group(m, 2, in: stem) ?? "")
        } else if let nfo, nfoIsEpisode {
            season = nfoSeason.first(nfo).flatMap { Int(Rx.group($0, 1, in: nfo) ?? "") }
            episode = nfoEpisode.first(nfo).flatMap { Int(Rx.group($0, 1, in: nfo) ?? "") }
        }
        let inSeason = !folders.isEmpty && seasonDir.fullMatch(tidy(folders[0]))
        if m == nil {
            // A show named by date, or by a number with no season: an episode, though which one isn't known.
            m = dated.all(stem).first { inSeason || !tidy(cleanName(prefix(stem, $0.range.location))).isEmpty }
            if m == nil, let n = numbered.first(stem) {
                let digits = Rx.group(n, 1, in: stem) ?? ""
                let end = n.range.location + n.range.length
                if !yearOnly.fullMatch(digits), year.first(suffix(stem, end)) == nil,
                   !tidy(cleanName(group.replace(prefix(stem, n.range.location), with: ""))).isEmpty,
                   digits.count > 2 || inSeason || !(showNfo ?? "").isEmpty || group.first(stem) != nil {
                    m = n
                    byNumber = true
                    if season == nil && episode == nil { episode = Int(digits) }
                }
            }
        }
        let kind = (m != nil || inSeason || nfoIsEpisode) ? "episode" : "movie"
        var ids = FileIdentity.IDs()
        var by = "name"
        var title = ""
        var yr: Int?
        var key: String?
        if kind == "movie" {
            for text in [stem] + folders.prefix(1) {
                ids = tagIDs(text)
                if !ids.isEmpty { break }
            }
            if !ids.isEmpty {
                by = "tag"
            } else {
                ids = nfoIDs(nfo)
                by = ids.isEmpty ? "name" : "nfo"
            }
            (title, yr) = titleYear(stem)
            if yr == nil || title.isEmpty, let folder = folders.first {
                let (ft, fy) = titleYear(folder)
                if !ft.isEmpty && (fy != nil || title.isEmpty) { (title, yr) = (ft, fy) }
            }
            key = ids.imdb.map { "movies/\($0)" } ?? ids.tmdb.map { "movies/tmdb-\($0)" }
        } else {
            let showDir = inSeason && folders.count > 1 ? folders[1] : (!folders.isEmpty && !inSeason ? folders[0] : "")
            for text in folders.prefix(2) {
                ids = tagIDs(text)
                if !ids.isEmpty { break }
            }
            if !ids.isEmpty {
                by = "tag"
            } else {
                ids = nfoIDs(showNfo)
                by = ids.isEmpty ? "name" : "nfo"
            }
            let before = m.map { (r: NSTextCheckingResult) -> String in
                let text = prefix(stem, r.range.location)
                return tidy(cleanName(byNumber ? group.replace(text, with: "") : text))
            } ?? ""
            if !before.isEmpty { (title, yr) = titleYear(before) }
            if title.isEmpty && !showDir.isEmpty { (title, yr) = titleYear(showDir) }
            let show = ids.imdb ?? ids.tmdb.map { "tmdb-\($0)" } ?? ids.tvdb.map { "tvdb-\($0)" }
            if let show, let season, let episode {
                key = "tv/\(show)/" + String(format: "s%02de%02d", season, episode)
            }
            if key == nil && by != "name" && show == nil { by = "name" }
        }
        return FileIdentity(kind: kind, key: key, ids: ids, title: title, year: yr, season: season,
                            episode: episode, by: by)
    }
}
