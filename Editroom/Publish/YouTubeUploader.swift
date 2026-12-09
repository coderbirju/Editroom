import Foundation

/// Uploads a video to the signed-in YouTube channel with its details, then its caption files: YouTube's resumable
/// upload, sent in pieces, so a dropped connection carries on where it stopped rather than starting again.
///
/// A video uploaded through the API by a Google Cloud project YouTube hasn't audited yet is kept private by YouTube,
/// whatever was asked. The result says so (`lockedPrivate`), so the person can publish it in YouTube Studio.
@MainActor
final class YouTubeUploader: ObservableObject {
    enum Privacy: String, CaseIterable, Codable {
        case `public`, unlisted, `private`
        var label: String { rawValue.capitalized }
    }

    enum Phase: Equatable {
        case idle
        case uploading(Double)
        case captions
        case checking
        case done(Result)
        case failed(String)
    }

    struct Result: Equatable {
        var videoID: String
        /// What YouTube set, which may not be what was asked.
        var privacy: String
        var asked: Privacy
        var captionsAdded: [String]
        var captionProblems: [String]

        var watchURL: URL { URL(string: "https://youtu.be/\(videoID)")! }
        var studioURL: URL { URL(string: "https://studio.youtube.com/video/\(videoID)/edit")! }
        /// Asked for public or unlisted, kept private: the project hasn't passed YouTube's audit.
        var lockedPrivate: Bool { asked != .private && privacy == "private" }
    }

    struct Caption {
        var url: URL
        /// BCP-47 ("mr", "en").
        var language: String
        /// The track's name on YouTube; "" for the language alone.
        var name: String
    }

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @Published private(set) var phase = Phase.idle
    private var task: Task<Void, Never>?

    var busy: Bool {
        switch phase {
        case .uploading, .captions, .checking: return true
        default: return false
        }
    }

    /// Pieces of 8 MB (YouTube wants multiples of 256 KB).
    static let chunk = 32 * 256 * 1024

    func start(file: URL, details: VideoDetails, duration: Double, privacy: Privacy, captions: [Caption]) {
        guard !busy else { return }
        phase = .uploading(0)
        task = Task { @MainActor in
            do {
                let result = try await upload(file: file, details: details, duration: duration, privacy: privacy, captions: captions)
                phase = .done(result)
            } catch is CancellationError {
                phase = .failed("Upload stopped.")
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() { task?.cancel() }
    func reset() { if !busy { phase = .idle } }

    /// The video's metadata, as videos.insert takes it.
    static func resource(_ d: VideoDetails, duration: Double, privacy: Privacy) -> [String: Any] {
        var snippet: [String: Any] = [
            "title": d.uploadTitle,
            "description": d.fullDescription(duration: duration),
            "tags": d.uploadTags,
            "categoryId": d.category,
        ]
        if let l = d.language {
            snippet["defaultLanguage"] = l
            snippet["defaultAudioLanguage"] = l
        }
        return ["snippet": snippet,
                "status": ["privacyStatus": privacy.rawValue, "selfDeclaredMadeForKids": d.madeForKids, "embeddable": true] as [String: Any]]
    }

    private func upload(file: URL, details: VideoDetails, duration: Double, privacy: Privacy, captions: [Caption]) async throws -> Result {
        let size = try (FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw Failure(message: "\(file.lastPathComponent) is empty.") }
        let auth = YouTubeAuth.shared

        // 1. Start the upload session with the details.
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status")!)
        start.httpMethod = "POST"
        start.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("\(size)", forHTTPHeaderField: "X-Upload-Content-Length")
        start.setValue("video/*", forHTTPHeaderField: "X-Upload-Content-Type")
        start.httpBody = try JSONSerialization.data(withJSONObject: Self.resource(details, duration: duration, privacy: privacy))
        let (startData, startResponse) = try await URLSession.shared.data(for: start)
        guard let http = startResponse as? HTTPURLResponse, http.statusCode == 200,
              let location = http.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)) else {
            throw Failure(message: Self.apiError(startData, startResponse, doing: "start the upload"))
        }

        // 2. Send the file in pieces; after a dropped connection or a 5xx, ask how much arrived and carry on.
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var sent: Int64 = 0
        var retries = 0
        var videoJSON: [String: Any]?
        while videoJSON == nil {
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(sent))
            let piece = try handle.read(upToCount: Self.chunk) ?? Data()
            var put = URLRequest(url: location)
            put.httpMethod = "PUT"
            put.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
            put.setValue("bytes \(sent)-\(sent + Int64(piece.count) - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            put.timeoutInterval = 300
            do {
                let (data, response) = try await URLSession.shared.upload(for: put, from: piece)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                switch code {
                case 200, 201:
                    videoJSON = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                case 308:
                    sent = Self.received((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Range")) ?? (sent + Int64(piece.count))
                    retries = 0
                    phase = .uploading(Double(sent) / Double(size))
                case 500...599:
                    throw URLError(.networkConnectionLost)
                default:
                    throw Failure(message: Self.apiError(data, response, doing: "upload the video"))
                }
            } catch let e as URLError where e.code != .cancelled {
                retries += 1
                guard retries <= 8 else { throw Failure(message: "The connection kept dropping: \(e.localizedDescription)") }
                try await Task.sleep(nanoseconds: UInt64(min(60, 1 << retries)) * 1_000_000_000)
                sent = try await askReceived(location, size: size) ?? sent
            }
        }
        guard let videoID = videoJSON?["id"] as? String else { throw Failure(message: "YouTube didn't say what the video's id is.") }
        phase = .uploading(1)

        // 3. Captions, each its own track.
        phase = .captions
        var added: [String] = [], problems: [String] = []
        for c in captions {
            do {
                try await addCaption(c, to: videoID)
                added.append(c.name.isEmpty ? c.language : c.name)
            } catch {
                problems.append("\(c.url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // 4. What YouTube made of it.
        phase = .checking
        let status = ((videoJSON?["status"] as? [String: Any])?["privacyStatus"] as? String)
        let now = (try? await privacyNow(videoID)) ?? status ?? privacy.rawValue
        return Result(videoID: videoID, privacy: now, asked: privacy, captionsAdded: added, captionProblems: problems)
    }

    /// How many bytes YouTube has, from a 308's Range header ("bytes=0-1048575").
    nonisolated static func received(_ range: String?) -> Int64? {
        guard let range, let last = range.split(separator: "-").last, let n = Int64(last) else { return nil }
        return n + 1
    }

    private func askReceived(_ location: URL, size: Int64) async throws -> Int64? {
        var r = URLRequest(url: location)
        r.httpMethod = "PUT"
        r.setValue("Bearer \(try await YouTubeAuth.shared.token())", forHTTPHeaderField: "Authorization")
        r.setValue("bytes */\(size)", forHTTPHeaderField: "Content-Range")
        let (_, response) = try await URLSession.shared.upload(for: r, from: Data())
        guard let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 308 { return Self.received(http.value(forHTTPHeaderField: "Range")) ?? 0 }
        return nil
    }

    private func addCaption(_ c: Caption, to videoID: String) async throws {
        let boundary = "editroom-" + YouTubeAuth.randomString(16).filter { $0.isLetter || $0.isNumber }
        let meta: [String: Any] = ["snippet": ["videoId": videoID, "language": c.language, "name": c.name, "isDraft": false]]
        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".data(using: .utf8)!)
        body.append(try JSONSerialization.data(withJSONObject: meta))
        body.append("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(try Data(contentsOf: c.url))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/captions?uploadType=multipart&part=snippet")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(try await YouTubeAuth.shared.token())", forHTTPHeaderField: "Authorization")
        r.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: r, from: body)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: Self.apiError(data, response, doing: "add the captions"))
        }
    }

    private func privacyNow(_ videoID: String) async throws -> String? {
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/youtube/v3/videos?part=status&id=\(videoID)")!)
        r.setValue("Bearer \(try await YouTubeAuth.shared.token())", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: r)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let item = (json?["items"] as? [[String: Any]])?.first
        return (item?["status"] as? [String: Any])?["privacyStatus"] as? String
    }

    /// YouTube's reason, in words: quota, a channel that can't upload, and the rest.
    nonisolated static func apiError(_ data: Data, _ response: URLResponse?, doing: String) -> String {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let error = json["error"] as? [String: Any]
        let reason = ((error?["errors"] as? [[String: Any]])?.first?["reason"] as? String) ?? ""
        let message = error?["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: code)
        switch reason {
        case "quotaExceeded", "uploadLimitExceeded":
            return "YouTube's daily limit for your Google Cloud project is used up; try again tomorrow."
        case "youtubeSignupRequired":
            return "This Google account has no YouTube channel yet. Make one on youtube.com, then try again."
        case "forbidden" where doing.contains("caption"):
            return "YouTube didn't allow adding captions: \(message)"
        default:
            return "Couldn't \(doing) (\(code)): \(message)"
        }
    }
}
