import Foundation

/// What a video is called and says about itself on YouTube: title, description, tags and chapters. Kept in the
/// project, so it's written once (by hand, by Claude, or by Apple Intelligence) and used for every upload.
struct VideoDetails: Codable, Equatable {
    struct Chapter: Codable, Equatable, Hashable {
        /// Timeline seconds.
        var time: Double
        var title: String
    }

    var title = ""
    /// The description. Where it says `{chapters}` the chapter list goes; without it the chapters go at the end.
    var description = ""
    var tags: [String] = []
    var chapters: [Chapter] = []
    /// YouTube's category id: 26 is Howto & Style (recipes), 22 People & Blogs.
    var category = "26"
    /// The language spoken, as a BCP-47 code ("mr", "en").
    var language: String?
    var madeForKids = false

    static let chaptersToken = "{chapters}"

    // MARK: YouTube's limits

    static let maxTitle = 100
    static let maxDescriptionBytes = 5000
    static let maxTagChars = 500
    static let minChapters = 3
    static let minChapterSeconds = 10.0

    /// "0:00", "4:05", "1:02:03", as YouTube reads chapter times.
    static func clock(_ t: Double) -> String {
        let s = max(0, Int(t.rounded(.down)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Seconds from "1:05", "1:02:03" or "65"; nil for anything else.
    static func seconds(_ clock: String) -> Double? {
        let parts = clock.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (i, part) in parts.enumerated() {
            guard let n = Double(part), n >= 0, i == 0 || n < 60 else { return nil }
            total = total * 60 + n
        }
        return total
    }

    /// Chapters YouTube will take: in order, the first at 0:00, each at least 10 seconds long, at least three of
    /// them, the last starting 10 seconds before the end. Fewer than three gives none (YouTube ignores them).
    static func validChapters(_ chapters: [Chapter], duration: Double) -> [Chapter] {
        var out: [Chapter] = []
        for c in chapters.sorted(by: { $0.time < $1.time }) {
            let title = c.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, c.time < duration - minChapterSeconds else { continue }
            if out.isEmpty {
                out.append(Chapter(time: 0, title: title))
            } else if c.time - out[out.count - 1].time >= minChapterSeconds {
                out.append(Chapter(time: c.time.rounded(.down), title: title))
            }
        }
        return out.count >= minChapters ? out : []
    }

    func chapterText(duration: Double) -> String {
        Self.validChapters(chapters, duration: duration).map { "\(Self.clock($0.time)) \($0.title)" }.joined(separator: "\n")
    }

    /// The description as it's uploaded: the chapter list in place, without the characters YouTube refuses.
    func fullDescription(duration: Double) -> String {
        let list = chapterText(duration: duration)
        var text = description
        if text.contains(Self.chaptersToken) {
            text = text.replacingOccurrences(of: Self.chaptersToken, with: list.isEmpty ? "" : "Chapters\n" + list)
        } else if !list.isEmpty {
            text += (text.isEmpty ? "" : "\n\n") + "Chapters\n" + list
        }
        // Blank lines left where nothing went, and YouTube's two refused characters.
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return Self.clean(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The title, cut to YouTube's length (at a word) and cleaned.
    var uploadTitle: String {
        var t = Self.clean(title).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > Self.maxTitle {
            t = String(t.prefix(Self.maxTitle))
            if let space = t.lastIndex(of: " ") { t = String(t[..<space]) }
        }
        return t
    }

    /// The tags YouTube will take: each cleaned, no repeats, the list cut where it would pass 500 characters
    /// (counted as YouTube does: commas between, and quotes round a tag with a space).
    var uploadTags: [String] {
        var out: [String] = [], seen = Set<String>(), total = 0
        for raw in tags {
            let t = Self.clean(raw).split { $0 == "," || $0.isWhitespace }.joined(separator: " ")
            guard !t.isEmpty, seen.insert(t.lowercased()).inserted else { continue }
            let cost = t.count + (t.contains(" ") ? 2 : 0) + (out.isEmpty ? 0 : 1)
            guard total + cost <= Self.maxTagChars else { break }
            out.append(t)
            total += cost
        }
        return out
    }

    /// What's wrong with these details for YouTube, in words for the person; empty when they'll go up as they are.
    func problems(duration: Double) -> [String] {
        var out: [String] = []
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("The video needs a title.") }
        if Self.clean(title).count > Self.maxTitle { out.append("The title is over \(Self.maxTitle) characters; it'll be cut short.") }
        if fullDescription(duration: duration).utf8.count > Self.maxDescriptionBytes {
            out.append("The description is over YouTube's 5,000-byte limit.")
        }
        if uploadTags.count < tags.filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).count {
            out.append("The tags are over 500 characters in all; the last ones will be left off.")
        }
        let named = chapters.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
        if !named.isEmpty && Self.validChapters(chapters, duration: duration).isEmpty {
            out.append("YouTube needs at least 3 chapters, each 10 seconds or longer, for them to show.")
        }
        return out
    }

    /// Without < and >, which YouTube refuses in titles and descriptions.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
    }
}

/// How the channel writes its videos up, kept on this Mac and used for every video's details: the end of every
/// title, the lines at the foot of every description, and the hashtags and tags every video has.
struct ChannelStyle: Codable, Equatable {
    /// Added to every title after " | " ("Simple Indian Home-Style Recipe | Jay's Kitchen and Garden").
    var titleSuffix = ""
    /// The foot of every description (subscribe line, links).
    var footer = ""
    /// Hashtags on every video, without the #.
    var hashtags: [String] = []
    /// Tags on every video.
    var tags: [String] = []
    /// A description written before, for the AI to follow its layout and voice.
    var example = ""
    var category = "26"

    static let key = "channelStyle"

    static var saved: ChannelStyle {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let s = try? JSONDecoder().decode(ChannelStyle.self, from: data) else { return ChannelStyle() }
            return s
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    /// The title with the channel's ending, unless it already has it.
    func title(_ base: String) -> String {
        let b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = titleSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !b.isEmpty, !b.hasSuffix(s) else { return b }
        let joined = b + " | " + s
        // Kept whole if it fits; otherwise the video's own title comes first.
        return joined.count <= VideoDetails.maxTitle ? joined : b
    }
}

/// The parts a video's description is put together from, as the writer (Claude, Apple Intelligence or the person)
/// gives them; `VideoDetails.compose` lays them out in the channel's way.
struct DetailsDraft: Codable, Equatable {
    var title = ""
    /// One or two sentences about the dish or the video.
    var summary = ""
    /// What goes in, one item each.
    var ingredients: [String] = []
    var chapters: [VideoDetails.Chapter] = []
    var hashtags: [String] = []
    var tags: [String] = []
}

extension VideoDetails {
    /// Details laid out the channel's way: summary, ingredients, a pointer to the full video, the chapters, the music
    /// used (credited), the channel's footer, then hashtags.
    static func compose(_ d: DetailsDraft, style: ChannelStyle, music: [String], language: String?) -> VideoDetails {
        var parts: [String] = []
        let summary = d.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { parts.append(summary) }
        let items = d.ingredients.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !items.isEmpty {
            parts.append("Ingredients\n" + items.map { "• " + $0 }.joined(separator: "\n"))
            parts.append("👉 Watch the full video for step-by-step cooking instructions.")
        }
        parts.append(chaptersToken)
        let songs = music.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !songs.isEmpty { parts.append("Music used:\n" + songs.map { "• " + $0 }.joined(separator: "\n")) }
        let footer = style.footer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !footer.isEmpty { parts.append(footer) }
        let hashtags = hashtagList(d.hashtags + style.hashtags)
        if !hashtags.isEmpty { parts.append(hashtags.map { "#" + $0 }.joined(separator: " ")) }

        var v = VideoDetails()
        v.title = style.title(d.title)
        v.description = parts.joined(separator: "\n\n")
        v.tags = d.tags + style.tags
        v.chapters = d.chapters
        v.category = style.category
        v.language = language
        return v
    }

    /// Hashtags as YouTube links them: one word each (spaces and punctuation out), no repeats, at most 15
    /// (with more, YouTube ignores them all).
    static func hashtagList(_ raw: [String]) -> [String] {
        var out: [String] = [], seen = Set<String>()
        for h in raw {
            let word = h.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            guard !word.isEmpty, seen.insert(word.lowercased()).inserted else { continue }
            out.append(word)
            if out.count == 15 { break }
        }
        return out
    }
}
