import Foundation

/// Checks of the YouTube details and caption files, with no media needed: `Editroom --publish-check`, and part of
/// `--selftest`. Prints one line a check and PUBLISH OK or PUBLISH FAIL.
@MainActor
enum PublishCheck {
    @discardableResult
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: @autoclosure () -> String = "") {
            ok = ok && pass
            FileHandle.standardError.write(Data("PUBLISH \(pass ? "ok  " : "FAIL") \(name) \(pass ? "" : detail())\n".utf8))
        }

        // Caption phrases become reading-length cues: joined within a sentence, cut at its end and at a pause.
        let id = UUID()
        func block(_ s: Double, _ e: Double, _ text: String) -> CaptionBlock {
            let words = text.split(separator: " ").map { CaptionBlock.Word(start: s, end: e, text: String($0), source: s, covers: [s]) }
            return CaptionBlock(clipID: id, assetID: id, start: s, end: e, words: words)
        }
        let blocks = [block(0.5, 1.8, "so today we are making"), block(1.9, 3.2, "chicken keema with peas."),
                      block(3.3, 4.0, "First the onions"), block(6.0, 6.3, "okay"), block(7.2, 9.0, "now the ginger garlic paste and")]
        let cues = CaptionFile.cues(blocks)
        check("cues join within a sentence", cues.first?.text == "so today we are making chicken keema with peas.", "\(cues.map(\.text))")
        check("cues cut at a sentence end", cues.count > 1 && cues[1].text == "First the onions", "\(cues.map(\.text))")
        check("cues cut at a pause", cues.count == 4 && cues[2].text == "okay", "\(cues.map(\.text))")
        check("short cue held a moment", cues.count == 4 && abs(cues[2].end - 6.8) < 1e-9, "\(cues.map(\.end))")
        check("no cue overlaps the next", zip(cues, cues.dropFirst()).allSatisfy { $0.end <= $1.start + 1e-9 })
        check("Devanagari full stop ends a sentence", CaptionFile.endsSentence("आता कांदा घाला।"))

        // Lines: two of about even length, none over the limit when it can be helped.
        let long = "now add the ginger garlic paste and cook it for about a minute"
        let lines = CaptionFile.lines(long)
        check("long cue in two lines", lines.count == 2 && lines.allSatisfy { $0.count <= CaptionFile.lineChars } && lines.joined(separator: " ") == long, "\(lines)")
        check("short cue in one line", CaptionFile.lines("okay") == ["okay"])

        // File text.
        check("SRT time", CaptionFile.timestamp(3725.5, .srt) == "01:02:05,500", CaptionFile.timestamp(3725.5, .srt))
        check("VTT time", CaptionFile.timestamp(0.0004, .vtt) == "00:00:00.000", CaptionFile.timestamp(0.0004, .vtt))
        let srt = CaptionFile.text([.init(start: 0, end: 1.5, text: "hello")], format: .srt)
        check("SRT layout", srt == "1\n00:00:00,000 --> 00:00:01,500\nhello\n\n", srt)
        let vtt = CaptionFile.text([.init(start: 0, end: 1.5, text: "hello")], format: .vtt)
        check("VTT layout", vtt == "WEBVTT\n\n00:00:00.000 --> 00:00:01.500\nhello\n\n", vtt)
        let named = CaptionFile.url(beside: URL(fileURLWithPath: "/x/Keema.mp4"), language: "mr-IN", format: .srt).path
        check("named for language", named == "/x/Keema.mr.srt", named)

        // Chapters: as YouTube takes them.
        typealias C = VideoDetails.Chapter
        let raw = [C(time: 3, title: "Intro"), C(time: 40, title: "Onions"), C(time: 45, title: "Too soon"), C(time: 90, title: "Keema"),
                   C(time: 200, title: "Serving"), C(time: 295, title: "Too late")]
        let valid = VideoDetails.validChapters(raw, duration: 300)
        check("chapters start at 0:00, 10s apart, not at the very end", valid.map(\.title) == ["Intro", "Onions", "Keema", "Serving"] && valid[0].time == 0,
              "\(valid)")
        check("fewer than 3 chapters gives none", VideoDetails.validChapters(Array(raw.prefix(2)), duration: 300).isEmpty)
        check("clock", VideoDetails.clock(0) == "0:00" && VideoDetails.clock(65.9) == "1:05" && VideoDetails.clock(3723) == "1:02:03")
        check("clock read back", VideoDetails.seconds("1:05") == 65 && VideoDetails.seconds("1:02:03") == 3723 && VideoDetails.seconds("1:75") == nil)

        // Composed the channel's way.
        var style = ChannelStyle()
        style.titleSuffix = "Simple Indian Home-Style Recipe | Jay's Kitchen and Garden"
        style.footer = "👍 Like, Share and Subscribe!"
        style.hashtags = ["IndianFood", "HomeCooking"]
        var draft = DetailsDraft()
        draft.title = "Chicken Keema and Peas Bhurji"
        draft.summary = "A quick keema."
        draft.ingredients = ["Onions", "Peas", " "]
        draft.chapters = [C(time: 0, title: "Intro"), C(time: 30, title: "Onions"), C(time: 90, title: "Keema")]
        draft.hashtags = ["#Chicken Keema", "indianfood"]
        draft.tags = ["keema", "Keema", "peas, bhurji"]
        let v = VideoDetails.compose(draft, style: style, music: ["Aftertune – Late Bloomer"], language: "mr")
        check("title gets the channel's ending", v.title == "Chicken Keema and Peas Bhurji | Simple Indian Home-Style Recipe | Jay's Kitchen and Garden", v.title)
        let full = v.fullDescription(duration: 300)
        let expected = """
        A quick keema.

        Ingredients
        • Onions
        • Peas

        👉 Watch the full video for step-by-step cooking instructions.

        Chapters
        0:00 Intro
        0:30 Onions
        1:30 Keema

        Music used:
        • Aftertune – Late Bloomer

        👍 Like, Share and Subscribe!

        #ChickenKeema #indianfood #HomeCooking
        """
        check("description laid out", full == expected, full)
        check("tags without repeats or commas", v.uploadTags == ["keema", "peas bhurji"], "\(v.uploadTags)")
        var noChapters = v
        noChapters.chapters = []
        check("no chapters leaves no gap", !noChapters.fullDescription(duration: 300).contains("\n\n\n") && !noChapters.fullDescription(duration: 300).contains("{chapters}"))
        var refused = VideoDetails()
        refused.title = "<b>Keema</b>"
        check("YouTube's refused characters taken out", !refused.uploadTitle.contains("<") && !refused.uploadTitle.contains(">"))
        refused.title = String(repeating: "word ", count: 30)
        check("title cut at a word", refused.uploadTitle.count <= VideoDetails.maxTitle && refused.uploadTitle.hasSuffix("word"))
        var many = VideoDetails()
        many.tags = (0..<100).map { "tag number \($0)" }
        let tagChars = many.uploadTags.reduce(0) { $0 + $1.count + 2 } + many.uploadTags.count - 1
        check("tags kept under 500 characters", tagChars <= 500 && !many.uploadTags.isEmpty, "\(tagChars)")
        check("problems name a missing title", VideoDetails().problems(duration: 60).contains { $0.contains("title") })
        check("hashtags at most 15", VideoDetails.hashtagList((0..<30).map { "h\($0)" }).count == 15)

        // Saved in the project and read back; older projects (without it) still open.
        var project = Project()
        project.youtube = v
        let data = try? JSONEncoder().encode(project)
        let back = data.flatMap { try? JSONDecoder().decode(Project.self, from: $0) }
        check("details kept in the project", back?.youtube == v)
        if let data, var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj.removeValue(forKey: "youtube")
            let old = try? JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: obj))
            check("older projects open", old != nil && old?.youtube == nil)
        }

        // Signing in: the code read from Google's redirect, only with the state sent.
        let back = "GET /?state=abc&code=4%2F0Ab_x&scope=x HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
        check("redirect code read", YouTubeAuth.readRedirect(back, state: "abc").code == "4/0Ab_x")
        check("redirect with another state refused", YouTubeAuth.readRedirect(back, state: "xyz").code == nil)
        check("redirect error read", YouTubeAuth.readRedirect("GET /?error=access_denied HTTP/1.1\r\n", state: "abc").error == "access_denied")
        let favicon = YouTubeAuth.readRedirect("GET /favicon.ico HTTP/1.1\r\n", state: "abc")
        check("favicon request ignored", favicon.code == nil && favicon.error == nil)
        let form = String(data: YouTubeAuth.form(["b": "x y/z", "a": "1+1"]), encoding: .utf8)
        check("form encoding", form == "a=1%2B1&b=x%20y%2Fz", form ?? "")
        check("PKCE base64url", Data([0xfb, 0xff, 0xfe]).base64URL == "-__-")
        check("verifier length and characters", YouTubeAuth.randomString(64).count == 64
              && YouTubeAuth.randomString(64).allSatisfy { $0.isLetter || $0.isNumber || "-._~".contains($0) })

        // Uploading: how much YouTube has, and what it's sent.
        check("308 range read", YouTubeUploader.received("bytes=0-8388607") == 8_388_608 && YouTubeUploader.received(nil) == nil)
        let resource = YouTubeUploader.resource(v, duration: 300, privacy: .unlisted)
        let snippet = resource["snippet"] as? [String: Any], status = resource["status"] as? [String: Any]
        check("video resource", snippet?["title"] as? String == v.uploadTitle && snippet?["categoryId"] as? String == "26"
              && snippet?["defaultAudioLanguage"] as? String == "mr" && status?["privacyStatus"] as? String == "unlisted"
              && (snippet?["description"] as? String)?.contains("0:30 Onions") == true)
        check("chunks are 256 KB multiples", YouTubeUploader.chunk % (256 * 1024) == 0)
        let quota = YouTubeUploader.apiError(Data(#"{"error":{"errors":[{"reason":"quotaExceeded"}],"message":"x"}}"#.utf8), nil, doing: "upload")
        check("quota error in words", quota.contains("daily limit"), quota)
        let locked = YouTubeUploader.Result(videoID: "a", privacy: "private", asked: .public, captionsAdded: [], captionProblems: [])
        check("kept private is noticed", locked.lockedPrivate && !YouTubeUploader.Result(videoID: "a", privacy: "private", asked: .private, captionsAdded: [], captionProblems: []).lockedPrivate)

        // Caption files found beside a video: named for it, with a language or none, not another video's.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("publish-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["Keema.mp4", "Keema.srt", "Keema.mr.srt", "Keema.en.vtt", "Keema.v2.srt", "Keema2.srt", "Keema.txt"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }
        let found = UploadSheet.captionFiles(beside: dir.appendingPathComponent("Keema.mp4"), fallbackLanguage: "mr")
        check("caption files beside the video", found.map { "\($0.url.lastPathComponent):\($0.language)" } == ["Keema.en.vtt:en", "Keema.mr.srt:mr", "Keema.srt:mr"],
              "\(found.map { "\($0.url.lastPathComponent):\($0.language)" })")
        try? FileManager.default.removeItem(at: dir)

        FileHandle.standardError.write(Data((ok ? "PUBLISH OK\n" : "PUBLISH FAIL\n").utf8))
        return ok
    }
}
