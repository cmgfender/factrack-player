import Foundation

// Quality tiers (SPEC 3.8): Bronze, Silver, Gold, Platinum. A repository's build (or a server, for a repository
// that publishes none) grades each title per language; apps only read the result and show it.

/// A title's quality tier in one language, worst first so `<` means "lower tier".
public enum Tier: String, Codable, CaseIterable, Comparable, Hashable, Sendable {
    case bronze, silver, gold, platinum

    public static func < (a: Tier, b: Tier) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    /// "Silver".
    public var name: String { rawValue.capitalized }

    /// What the tier means, in plain words (the same sentence the server's pages use).
    public var meaning: String {
        switch self {
        case .bronze: return "Every note has proof, but people haven't checked enough of them yet."
        case .silver: return "People have checked facts across the whole title."
        case .gold: return "A ranked set of checked facts with strong proof, spread through the whole title."
        case .platinum: return "Every note checked, plenty of them, timing confirmed against real subtitles, "
            + "signed off by a reviewer, and liked by the people who rated it."
        }
    }

    /// The tier above, nil at Platinum.
    public var next: Tier? {
        let all = Tier.allCases
        let i = all.firstIndex(of: self)!
        return i + 1 < all.count ? all[i + 1] : nil
    }
}

/// One title's grade in one language: its tier (nil when it has none) and what the next tier still needs.
public struct Quality: Codable, Hashable, Sendable {
    public var tier: Tier?
    public var next: [Need]

    public init(tier: Tier?, next: [Need] = []) { self.tier = tier; self.next = next }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A tier this library doesn't know (a later spec) reads as no tier rather than failing the whole file.
        tier = (try? c.decodeIfPresent(String.self, forKey: .tier)).flatMap { Tier(rawValue: $0) }
        next = (try? c.decodeIfPresent([Need].self, forKey: .next)) ?? []
    }

    enum CodingKeys: String, CodingKey { case tier, next }

    /// One thing the next tier needs. `need` is a code ("coverage", "gap", "master", "proof", "timing", ...);
    /// the other fields are set only for the codes that carry them.
    public struct Need: Codable, Hashable, Sendable {
        public var need: String
        public var windowMs: Int?
        public var have: Double?
        public var want: Double?
        public var fromMs: Int?
        public var toMs: Int?
        public var longestMs: Int?
        /// The longest stretch without a checked fact, as [from_ms, to_ms] (on "coverage" before Silver).
        public var gap: [Int]?
        /// False when the count leaves spoilers out.
        public var spoilers: Bool?
        /// The note ids concerned ("check", "proof", "repeats", "timing", "voted-down").
        public var notes: [String]

        public init(need: String, notes: [String] = []) { self.need = need; self.notes = notes }

        enum CodingKeys: String, CodingKey {
            case need, windowMs = "window_ms", have, want, fromMs = "from_ms", toMs = "to_ms",
                 longestMs = "longest_ms", gap, spoilers, notes
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            need = (try? c.decode(String.self, forKey: .need)) ?? ""
            windowMs = try? c.decodeIfPresent(Int.self, forKey: .windowMs)
            have = try? c.decodeIfPresent(Double.self, forKey: .have)
            want = try? c.decodeIfPresent(Double.self, forKey: .want)
            fromMs = try? c.decodeIfPresent(Int.self, forKey: .fromMs)
            toMs = try? c.decodeIfPresent(Int.self, forKey: .toMs)
            longestMs = try? c.decodeIfPresent(Int.self, forKey: .longestMs)
            gap = try? c.decodeIfPresent([Int].self, forKey: .gap)
            spoilers = try? c.decodeIfPresent(Bool.self, forKey: .spoilers)
            // "notes" is a list of ids, a map of id to proof problems ("proof"), or pairs of ids ("repeats").
            if let ids = try? c.decode([String].self, forKey: .notes) {
                notes = ids
            } else if let map = try? c.decode([String: [String]].self, forKey: .notes) {
                notes = map.keys.sorted()
            } else if let pairs = try? c.decode([[String]].self, forKey: .notes) {
                var seen = Set<String>()
                notes = pairs.flatMap { $0 }.filter { seen.insert($0).inserted }
            } else {
                notes = []
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(need, forKey: .need)
            try c.encodeIfPresent(windowMs, forKey: .windowMs)
            try c.encodeIfPresent(have, forKey: .have)
            try c.encodeIfPresent(want, forKey: .want)
            try c.encodeIfPresent(fromMs, forKey: .fromMs)
            try c.encodeIfPresent(toMs, forKey: .toMs)
            try c.encodeIfPresent(longestMs, forKey: .longestMs)
            try c.encodeIfPresent(gap, forKey: .gap)
            try c.encodeIfPresent(spoilers, forKey: .spoilers)
            if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
        }

        /// The need in plain words, worded exactly as on the server's title page.
        public var explanation: String {
            func mins(_ ms: Int?) -> Int { Int((Double(ms ?? 0) / 60000).rounded()) }
            func pct(_ x: Double?) -> String { "\(Int(((x ?? 0) * 100).rounded()))%" }
            func num(_ x: Double?) -> String { String(Int((x ?? 0).rounded())) }
            let noSpoilers = spoilers == false
            switch need {
            case "notes": return "No notes in this language yet."
            case "coverage":
                // A file without the stretch length still reads as a sentence, never "0-minute stretches".
                let stretches = (windowMs ?? 0) > 0 ? "of its \(mins(windowMs))-minute stretches" : "of the title"
                var s = "Checked facts in \(pct(have)) \(stretches)"
                    + (noSpoilers ? " (spoilers aside)" : "") + "; needs \(pct(want))."
                if let gap, gap.count == 2 {
                    s += " The longest stretch without one is \(Quality.clock(gap[0])) to \(Quality.clock(gap[1]))."
                }
                return s
            case "runtime": return "The title's running time isn't recorded yet."
            case "master": return "No ranked set of best notes yet."
            case "master-coverage": return "The ranked notes cover \(pct(have)) of 5-minute stretches; needs \(pct(want))."
            case "gap":
                return "No fact from \(Quality.clock(fromMs ?? 0)) to \(Quality.clock(toMs ?? 0))"
                    + (noSpoilers ? " with spoilers hidden" : "")
                    + ((longestMs ?? 0) > 0 ? "; at most \(mins(longestMs)) minutes." : ".")
            case "proof":
                return "\(notes.count) ranked notes need stronger proof (a permanent link, the original source, "
                    + "every number in the quote)."
            case "repeats": return "The ranked notes say the same fact twice (\(notes.count))."
            case "check": return "\(notes.count) notes still need a person to check them."
            case "facts": return "\(num(have)) checked facts; needs \(num(want))."
            case "timing": return "Note times haven't been confirmed against real subtitles yet."
            case "timing-runtime": return "The subtitles checked don't match the running time."
            case "signoff": return "A reviewer hasn't watched it through and signed it off yet."
            case "voted-down": return "\(notes.count) notes were voted down."
            case "people": return "\(num(have)) people have rated it; needs \(num(want))."
            case "liked": return "\(pct(have)) of the people who rated it liked it; needs \(pct(want))."
            default: return need
            }
        }
    }

    /// 1:27:04.
    static func clock(_ ms: Int) -> String {
        let s = max(0, ms) / 1000
        return "\(s / 3600):" + String(format: "%02d:%02d", (s / 60) % 60, s % 60)
    }
}

extension FactrackClient {
    /// A title's tiers from the repository, by language (`{path}/quality.json`). Empty when the repository
    /// doesn't grade titles or the title has no notes. Show a medal only for a repository's notes, never for
    /// notes merged from several places or the viewer's own, and for a show only per episode.
    public func quality(imdb: String, season: Int? = nil, episode: Int? = nil) async throws -> [String: Quality] {
        try await get([String: Quality].self,
                      "\(Self.titlePath(imdb: imdb, season: season, episode: episode))/quality.json") ?? [:]
    }
}

extension FactrackServer {
    /// One repository's tiers for a title, as a server reports them.
    public struct RepositoryQuality: Codable, Hashable, Sendable {
        public var name: String
        public var url: String?
        public var quality: [String: Quality]

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = (try? c.decode(String.self, forKey: .name)) ?? ""
            url = try? c.decodeIfPresent(String.self, forKey: .url)
            quality = (try? c.decodeIfPresent([String: Quality].self, forKey: .quality)) ?? [:]
        }

        enum CodingKeys: String, CodingKey { case name, url, quality }
    }

    /// The title's tiers from each repository the server reads, its default repository first
    /// (`GET /api/v1/tracks/{path}/quality`). Empty when none grades it, or for a server older than this API.
    /// The server's own notes never have a tier.
    public func quality(imdb: String, season: Int? = nil, episode: Int? = nil) async throws -> [RepositoryQuality] {
        struct Body: Decodable { var repositories: [RepositoryQuality] }
        let path = FactrackClient.titlePath(imdb: imdb, season: season, episode: episode)
        return try await get(Body.self, "api/v1/tracks/\(path)/quality")?.repositories ?? []
    }
}
