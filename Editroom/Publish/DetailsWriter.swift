import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Writes a video's YouTube details from what's in the cut: what's said (with its times, for chapters), what the
/// shots show (notes saved from looking at them), the markers, and the music on the timeline. Claude (through the
/// Claude Code program on this Mac, with no tools: it reads the brief and answers) when it's installed, which reads
/// any language; otherwise Apple Intelligence, on this Mac, which reads English and a few others.
@MainActor
enum DetailsWriter {
    enum Writer: String { case claude = "Claude", apple = "Apple Intelligence" }

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Who'll write, or nil when neither can on this Mac.
    static var writer: Writer? {
        if AgentConnect.shared.claudeCLI != nil { return .claude }
        if LocalBrain.available { return .apple }
        return nil
    }

    /// The music on the timeline, for crediting: sound files placed on their own (not a video's sound), by name.
    static func music(_ p: Project) -> [String] {
        var out: [String] = []
        for c in p.clips where c.kind == .audio {
            guard let a = p.asset(c.assetID), a.kind == .audio else { continue }
            let name = (a.name as NSString).deletingPathExtension
            if !out.contains(name) { out.append(name) }
        }
        return out
    }

    /// Everything the writer is told about the cut, as text.
    static func brief(_ p: Project, transcript: (MediaAsset) -> Transcript?, style: ChannelStyle, language: String?, limit: Int = 24_000) -> String {
        var s = "The video is \(VideoDetails.clock(p.duration)) long."
        if let language, let name = Locale(identifier: "en").localizedString(forIdentifier: language) {
            s += " The speech is in \(name)."
        }
        s += "\n\nWhat's said, with the time on the timeline each line starts:\n"
        let cues = CaptionFile.cues(CaptionFile.blocks(p, transcript: transcript))
        var said = cues.map { "[\(VideoDetails.clock($0.start))] \($0.text)" }.joined(separator: "\n")
        if said.isEmpty { said = "(Nothing heard yet. Write from the shots and markers.)" }
        if said.count > limit { said = String(said.prefix(limit)) + "\n…" }
        s += said

        var shots: [String] = []
        var seen = Set<UUID>()
        for c in p.clips.sorted(by: { $0.start < $1.start }) where c.kind == .video || c.kind == .image {
            guard let a = p.asset(c.assetID), seen.insert(a.id).inserted else { continue }
            if let note = MediaNotes.note(for: a.path)?.text { shots.append("[\(VideoDetails.clock(c.start))] \(note)") }
        }
        if !shots.isEmpty { s += "\n\nWhat the shots show (notes from looking at them):\n" + shots.joined(separator: "\n") }
        let markers = p.markerList.filter { !$0.name.isEmpty }
        if !markers.isEmpty {
            s += "\n\nMarkers the editor placed (good chapter starts):\n" + markers.map { "[\(VideoDetails.clock($0.time))] \($0.name)" }.joined(separator: "\n")
        }
        if !style.example.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s += "\n\nA description the channel wrote before, to match in voice:\n" + style.example
        }
        return s
    }

    static let instructions = """
    You write the YouTube title, description parts, hashtags, tags and chapters for a home cooking channel's video \
    (usually a recipe), from what's said and shown in it. Write in English, warm and plain, like the channel. \
    title: the dish or subject, short (under 60 characters), no channel name, no clickbait, no emoji. \
    summary: one or two sentences on what's made and what it goes with. \
    ingredients: each ingredient mentioned or shown, in the order used, as short names ("Ginger garlic paste"); empty \
    if it isn't a recipe. \
    chapters: 4 to 8 steps of the video with the timeline second each starts at, the first at 0 ("Intro"), in order, \
    each at least 15 seconds after the one before, named as short steps ("Frying the onions"); only times from the \
    transcript, shots or markers. \
    hashtags: 5 to 8, one word each, no # sign. tags: 10 to 15 search phrases people would type to find this video. \
    Never invent facts that aren't in the brief.
    """

    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "title": ["type": "string"],
            "summary": ["type": "string"],
            "ingredients": ["type": "array", "items": ["type": "string"]],
            "chapters": ["type": "array", "items": ["type": "object",
                                                     "properties": ["seconds": ["type": "number"], "title": ["type": "string"]],
                                                     "required": ["seconds", "title"]]],
            "hashtags": ["type": "array", "items": ["type": "string"]],
            "tags": ["type": "array", "items": ["type": "string"]],
        ],
        "required": ["title", "summary", "ingredients", "chapters", "hashtags", "tags"],
    ]

    /// Reads the writer's answer (the schema's object) into a draft.
    static func draft(from json: [String: Any]) -> DetailsDraft {
        var d = DetailsDraft()
        d.title = json["title"] as? String ?? ""
        d.summary = json["summary"] as? String ?? ""
        d.ingredients = json["ingredients"] as? [String] ?? []
        d.hashtags = json["hashtags"] as? [String] ?? []
        d.tags = json["tags"] as? [String] ?? []
        d.chapters = (json["chapters"] as? [[String: Any]] ?? []).compactMap { c in
            guard let title = c["title"] as? String else { return nil }
            let t = (c["seconds"] as? Double) ?? (c["seconds"] as? Int).map(Double.init) ?? 0
            return VideoDetails.Chapter(time: t, title: title)
        }
        return d
    }

    /// Writes the details for this cut, laid out the channel's way.
    static func write(_ p: Project, transcript: (MediaAsset) -> Transcript?, style: ChannelStyle = .saved) async throws -> VideoDetails {
        let language = CaptionFile.language(p, transcript: transcript)
        let draft: DetailsDraft
        switch writer {
        case .claude:
            draft = try await claude(brief(p, transcript: transcript, style: style, language: language))
        case .apple:
            draft = try await apple(brief(p, transcript: transcript, style: style, language: language, limit: 5_000))
        case nil:
            throw Failure(message: "Writing details needs Claude Code installed (Settings › Magic) or Apple Intelligence turned on.")
        }
        return VideoDetails.compose(draft, style: style, music: music(p), language: language.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 })
    }

    // MARK: Claude

    private static func claude(_ brief: String) async throws -> DetailsDraft {
        guard let cli = AgentConnect.shared.claudeCLI else { throw Failure(message: "Claude Code isn't installed.") }
        let schemaText = String(data: try JSONSerialization.data(withJSONObject: schema), encoding: .utf8) ?? "{}"
        let fm = FileManager.default
        // An empty folder of its own, so it reads no project's settings or notes.
        let folder = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Editroom/Details", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let args = ["-p", "--output-format", "json", "--json-schema", schemaText, "--no-session-persistence",
                    "--tools", "", "--strict-mcp-config", "--permission-mode", "dontAsk",
                    "--append-system-prompt", instructions]
        let (code, out) = await Task.detached { () -> (Int32, Data) in
            let p = Process()
            p.executableURL = cli
            p.arguments = args
            p.currentDirectoryURL = folder
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "")
            p.environment = env
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return (-1, Data(error.localizedDescription.utf8)) }
            input.fileHandleForWriting.write(Data(("Write the details for this video.\n\n" + brief).utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, data)
        }.value
        guard let json = try? JSONSerialization.jsonObject(with: out) as? [String: Any] else {
            let said = String(data: out, encoding: .utf8)?.split(separator: "\n").first.map(String.init)
            throw Failure(message: said.map { "Claude couldn't write them: \($0)" } ?? "Claude couldn't write them (exit \(code)).")
        }
        if MagicAgent.signInExpired(json["result"] as? String ?? "") {
            throw Failure(message: "Claude Code needs you to sign in again (Settings › Magic).")
        }
        guard let structured = json["structured_output"] as? [String: Any] else {
            throw Failure(message: (json["result"] as? String).map { "Claude didn't write them: \($0)" } ?? "Claude didn't write them.")
        }
        return draft(from: structured)
    }

    // MARK: Apple Intelligence

    private static func apple(_ brief: String) async throws -> DetailsDraft {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let session = LanguageModelSession(instructions: instructions)
            do {
                let out = try await session.respond(to: brief, generating: DetailsOut.self).content
                var d = DetailsDraft()
                d.title = out.title
                d.summary = out.summary
                d.ingredients = out.ingredients
                d.hashtags = out.hashtags
                d.tags = out.tags
                d.chapters = out.chapters.map { VideoDetails.Chapter(time: Double($0.seconds), title: $0.title) }
                return d
            } catch {
                throw Failure(message: "Apple Intelligence couldn't write them: \(error.localizedDescription)")
            }
        }
        #endif
        throw Failure(message: LocalBrain.unavailableReason ?? "Apple Intelligence isn't available.")
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
@Generable(description: "YouTube details for a cooking video")
struct DetailsOut {
    @Guide(description: "The dish or subject, under 60 characters")
    var title: String
    @Guide(description: "One or two sentences on what's made")
    var summary: String
    @Guide(description: "Each ingredient, in the order used")
    var ingredients: [String]
    @Guide(description: "Steps of the video, the first at 0 seconds", .count(3...8))
    var chapters: [ChapterOut]
    @Guide(description: "One-word hashtags without #", .count(3...8))
    var hashtags: [String]
    @Guide(description: "Search phrases", .count(5...15))
    var tags: [String]
}

@available(macOS 26, *)
@Generable
struct ChapterOut {
    @Guide(description: "Timeline second the step starts at")
    var seconds: Int
    var title: String
}
#endif
