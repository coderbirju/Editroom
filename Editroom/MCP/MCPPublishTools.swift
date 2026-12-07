import Foundation

// MARK: - YouTube details and caption files

extension MCPTools {
    static var publishDefinitions: [[String: Any]] {
        func tool(_ name: String, _ title: String, _ description: String, _ props: [String: Any] = [:], readOnly: Bool = false) -> [String: Any] {
            ["name": name, "title": title, "description": description,
             "inputSchema": ["type": "object", "properties": props, "required": [String]()] as [String: Any],
             "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false]]
        }
        return [
            tool("get_youtube_details", "Get YouTube details", "The video's saved YouTube title, description, tags and chapters (File › YouTube Details…), the description as it will be uploaded (chapters in place), anything YouTube would refuse, and the channel's own ways (end of every title, foot of every description, hashtags and tags on every video).", readOnly: true),
            tool("set_youtube_details", "Set YouTube details", "Saves the video's YouTube details in the project. Give only what changes. Write in the channel's way (see get_youtube_details' channel). Chapters: at least 3, the first at 0, each at least 10 seconds long, times on the timeline; YouTube ignores them otherwise. In the description, {chapters} marks where the chapter list goes (else it goes at the end).",
                 ["title": ["type": "string", "description": "At most 100 characters; no < or >."],
                  "description": ["type": "string", "description": "At most 5,000 bytes with the chapters; no < or >."],
                  "tags": ["type": "array", "items": ["type": "string"], "description": "Search phrases, 500 characters in all."],
                  "chapters": ["type": "array", "items": ["type": "object", "properties": ["time": ["type": "number"], "title": ["type": "string"]]],
                               "description": "Each {time, title}, time in timeline seconds."],
                  "category": ["type": "string", "description": "YouTube category id: 26 Howto & Style (recipes, the default), 22 People & Blogs, 24 Entertainment."]]),
            tool("export_captions", "Export captions", "Saves what's said in the cut as a captions file (SRT or WebVTT) for YouTube, with times on the timeline, in up to two lines of about 42 characters. Uses the caption track if there is one, otherwise everyone talking. Not burned into the picture.",
                 ["path": ["type": "string", "description": "Absolute path of the file to write. Default: beside the last export, named for its language (\"Keema.mr.srt\")."],
                  "format": ["type": "string", "enum": ["srt", "vtt"], "description": "Default srt."],
                  "range_only": ["type": "boolean", "description": "Just the in/out range, timed from its start (to go with an export of it)."]]),
        ]
    }

    static func callPublish(_ name: String, _ args: [String: Any], model: EditorModel, draft: MCPDraft?) async throws -> [[String: Any]]? {
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return [["type": "text", "text": String(data: d, encoding: .utf8) ?? "{}"]]
        }
        let p = draft?.project ?? model.project
        let heard: (MediaAsset) -> Transcript? = { model.media.transcript($0.id) }

        switch name {
        case "get_youtube_details":
            let d = p.youtube ?? VideoDetails()
            let style = ChannelStyle.saved
            return json([
                "saved": p.youtube != nil,
                "title": d.title, "description": d.description, "tags": d.tags,
                "chapters": d.chapters.map { ["time": $0.time, "title": $0.title] as [String: Any] },
                "category": d.category,
                "upload_title": d.uploadTitle,
                "upload_description": d.fullDescription(duration: p.duration),
                "problems": d.problems(duration: p.duration),
                "music_on_timeline": DetailsWriter.music(p),
                "channel": ["title_suffix": style.titleSuffix, "footer": style.footer, "hashtags": style.hashtags, "tags": style.tags,
                            "example_description": style.example] as [String: Any],
            ] as [String: Any])

        case "set_youtube_details":
            if draft != nil { throw MCPToolError("set_youtube_details isn't available while making a Magic edit.") }
            var d = p.youtube ?? VideoDetails()
            if let t = args["title"] as? String { d.title = t }
            if let t = args["description"] as? String { d.description = t }
            if let t = args["tags"] as? [String] { d.tags = t }
            if let c = args["category"] as? String { d.category = c }
            if let list = args["chapters"] as? [[String: Any]] {
                d.chapters = list.compactMap { c in
                    guard let title = c["title"] as? String else { return nil }
                    let t = (c["time"] as? Double) ?? (c["time"] as? Int).map(Double.init) ?? 0
                    return VideoDetails.Chapter(time: t, title: title)
                }
            }
            if d.language == nil { d.language = CaptionFile.language(p, transcript: heard) }
            let saved = d
            model.mutate { $0.youtube = saved }
            return json(["saved": true, "upload_title": d.uploadTitle, "upload_description": d.fullDescription(duration: p.duration),
                         "problems": d.problems(duration: p.duration)] as [String: Any])

        case "export_captions":
            let format = CaptionFile.Format(rawValue: (args["format"] as? String) ?? "srt") ?? .srt
            var q = p
            if args["range_only"] as? Bool == true, let r = p.playRange { q = p.cropped(to: r) }
            let blocks = CaptionFile.blocks(q, transcript: heard)
            guard !blocks.isEmpty else {
                throw MCPToolError(model.captionsWaiting ? "What's said is still being heard; try again shortly."
                                   : "Nothing said on the timeline has been heard (get_transcript says why for a file).")
            }
            let language = CaptionFile.language(q, transcript: heard)
            let url: URL
            if let path = args["path"] as? String, path.hasPrefix("/") {
                url = URL(fileURLWithPath: path)
            } else {
                let dir = p.exportDir.map { URL(fileURLWithPath: $0) }
                    ?? model.fileURL?.deletingLastPathComponent()
                    ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
                url = CaptionFile.url(beside: dir.appendingPathComponent((p.exportName ?? model.title) + ".mp4"), language: language, format: format)
            }
            let cues = CaptionFile.cues(blocks)
            do {
                try CaptionFile.text(cues, format: format).write(to: url, atomically: true, encoding: .utf8)
            } catch {
                throw MCPToolError("Couldn't write \(url.path): \(error.localizedDescription)")
            }
            return json(["path": url.path, "cues": cues.count, "language": language.map { $0 as Any } ?? NSNull(), "format": format.rawValue] as [String: Any])

        default:
            return nil
        }
    }
}
