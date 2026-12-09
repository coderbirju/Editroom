import Foundation

/// Captions as a file beside the video (SRT or WebVTT), for YouTube and other players that show them as a track
/// the viewer can turn on, rather than burned into the picture.
///
/// The cues come from the same words as the caption track (each captioned clip's transcript, with every fix), but
/// are laid out for reading on a player: up to two lines of about 42 characters each, held at least a moment, and
/// cut at the end of a sentence, as YouTube and broadcast captions are.
enum CaptionFile {
    enum Format: String, CaseIterable, Codable {
        case srt, vtt
        var fileExtension: String { rawValue }
        var label: String { self == .srt ? "SRT" : "WebVTT" }
    }

    struct Cue: Equatable {
        var start: Double
        var end: Double
        var text: String
    }

    /// Longest line, in characters; a cue has at most two.
    static let lineChars = 42
    /// Longest and shortest time a cue is on screen.
    static let maxSeconds = 7.0
    static let minSeconds = 0.8
    /// A pause at least this long starts a new cue.
    static let pause = 0.6

    /// The captions on the timeline. Without a caption track (captions not burned in), everyone talking is
    /// captioned anyway: the sound of clips from video files and voiceover tracks, as Add Captions would.
    static func blocks(_ project: Project, transcript: (MediaAsset) -> Transcript?) -> [CaptionBlock] {
        var p = project
        if p.captions == nil { p.addCaptions(p.defaultCaptionTargets) }
        return CaptionLayout.blocks(p, transcript: transcript)
    }

    /// The language the captions are in, from the transcripts of the captioned clips ("mr", "en-US"…), or nil
    /// when nothing's been heard.
    static func language(_ project: Project, transcript: (MediaAsset) -> Transcript?) -> String? {
        var p = project
        if p.captions == nil { p.addCaptions(p.defaultCaptionTargets) }
        var counts: [String: Int] = [:]
        for c in p.captionedClips {
            guard let a = p.asset(c.assetID), let t = transcript(a), !t.isEmpty else { continue }
            counts[t.language, default: 0] += t.words.count
        }
        return counts.max { $0.value < $1.value }?.key
    }

    /// Caption phrases joined into reading-length cues.
    static func cues(_ blocks: [CaptionBlock]) -> [Cue] {
        var out: [Cue] = []
        var sentenceEnded = true
        for b in blocks.sorted(by: { $0.start < $1.start }) {
            let text = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, b.end > b.start else { continue }
            if let last = out.last, !sentenceEnded, b.start - last.end < pause,
               (last.text + " " + text).count <= lineChars * 2, b.end - last.start <= maxSeconds {
                out[out.count - 1].text += " " + text
                out[out.count - 1].end = b.end
            } else {
                out.append(Cue(start: b.start, end: b.end, text: text))
            }
            sentenceEnded = endsSentence(text)
        }
        // Held at least a moment, never into the next cue.
        for i in out.indices where out[i].end - out[i].start < minSeconds {
            let next = i + 1 < out.count ? out[i + 1].start : .infinity
            out[i].end = max(out[i].end, min(out[i].start + minSeconds, next))
        }
        return out
    }

    static func endsSentence(_ s: String) -> Bool {
        // "।" ends a sentence in Marathi and Hindi.
        guard let c = s.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".?!।…".contains(c)
    }

    /// A cue's text on one line, or two of about even length when it's longer than a line.
    static func lines(_ text: String) -> [String] {
        guard text.count > lineChars else { return [text] }
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [text] }
        var best = 1, bestScore = Int.max
        for i in 1..<words.count {
            let a = words[..<i].joined(separator: " ").count, b = words[i...].joined(separator: " ").count
            let score = abs(a - b) + (max(a, b) > lineChars ? 1000 : 0)
            if score < bestScore { bestScore = score; best = i }
        }
        return [words[..<best].joined(separator: " "), words[best...].joined(separator: " ")]
    }

    static func timestamp(_ t: Double, _ format: Format) -> String {
        let ms = max(0, Int((t * 1000).rounded()))
        let h = ms / 3_600_000, m = ms / 60_000 % 60, s = ms / 1000 % 60, f = ms % 1000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, format == .srt ? "," : ".", f)
    }

    /// The file's text.
    static func text(_ cues: [Cue], format: Format) -> String {
        var out = format == .vtt ? "WEBVTT\n\n" : ""
        for (i, c) in cues.enumerated() {
            if format == .srt { out += "\(i + 1)\n" }
            out += "\(timestamp(c.start, format)) --> \(timestamp(c.end, format))\n"
            out += lines(c.text).joined(separator: "\n") + "\n\n"
        }
        return out
    }

    /// Where the captions for a video go: beside it, named for their language as players expect
    /// ("Keema.mr.srt"), or just "Keema.srt" when the language isn't known.
    static func url(beside video: URL, language: String?, format: Format) -> URL {
        let base = video.deletingPathExtension()
        let code = language.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 }
        let name = base.lastPathComponent + (code.map { "." + $0 } ?? "") + "." + format.fileExtension
        return base.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// Writes the captions beside a video. Returns the file, or nil when nothing's said.
    @discardableResult
    static func write(_ blocks: [CaptionBlock], beside video: URL, language: String?, format: Format) throws -> URL? {
        let cues = cues(blocks)
        guard !cues.isEmpty else { return nil }
        let url = url(beside: video, language: language, format: format)
        try text(cues, format: format).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
