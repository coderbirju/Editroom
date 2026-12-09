import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// File › Upload to YouTube…: an exported video sent to the person's channel with its YouTube details and the
/// caption files beside it. Signs in to Google the first time (with the person's own Google Cloud OAuth client).
struct UploadSheet: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var auth = YouTubeAuth.shared
    @StateObject private var uploader = YouTubeUploader()
    @AppStorage("youtubePrivacy") private var privacyRaw = YouTubeUploader.Privacy.public.rawValue
    @State private var file: URL?
    @State private var captions: [(caption: YouTubeUploader.Caption, on: Bool)] = []
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var failure: String?

    static let setupGuide = URL(string: "https://github.com/coderbirju/Editroom/blob/main/docs/youtube-setup.md")!

    private var privacy: YouTubeUploader.Privacy { .init(rawValue: privacyRaw) ?? .public }
    private var details: VideoDetails { model.project.youtube ?? VideoDetails() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Upload to YouTube")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SheetStyle.text)

            account
            Divider()
            video
            Divider()
            result

            HStack(spacing: 8) {
                if let failure {
                    Text(failure).font(.system(size: 11.5)).foregroundStyle(Color(hex: 0xFF7A6B)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if uploader.busy {
                    PillButton(title: "Stop", prominent: false, large: true) { uploader.cancel() }
                } else {
                    PillButton(title: isDone ? "Close" : "Cancel", prominent: false, large: true, shortcut: .cancelAction) { model.showUpload = false }
                }
                PillButton(title: "Upload", prominent: true, large: true, shortcut: .defaultAction) { upload() }
                    .disabled(!canUpload)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(SheetStyle.text)
        .padding(22)
        .frame(width: 560)
        .background(SheetStyle.background)
        .preferredColorScheme(Theme.scheme)
        .onAppear(perform: setUp)
    }

    private var isDone: Bool { if case .done = uploader.phase { return true } else { return false } }

    private var canUpload: Bool {
        auth.signedIn && file != nil && !uploader.busy && !isDone && details.problems(duration: model.project.duration).allSatisfy { !$0.contains("needs a title") }
    }

    // MARK: Account

    @ViewBuilder private var account: some View {
        if auth.signedIn {
            HStack {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x6CC08B))
                Text(auth.channelName.map { "Signed in to \($0)" } ?? "Signed in to YouTube")
                Spacer()
                Button("Sign Out") { auth.signOut() }.buttonStyle(.link).disabled(uploader.busy)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Your Google Cloud project's OAuth client (Desktop app), with the YouTube Data API turned on.")
                        .foregroundStyle(SheetStyle.label)
                    Spacer()
                    Link("Setup steps", destination: Self.setupGuide).font(.system(size: 11.5))
                }
                TextField("Client ID (…apps.googleusercontent.com)", text: $clientID)
                    .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).sheetField()
                SecureField("Client secret", text: $clientSecret)
                    .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).sheetField()
                HStack {
                    if auth.signingIn {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in in your browser…").foregroundStyle(SheetStyle.label)
                    }
                    Spacer()
                    PillButton(title: "Sign In with Google", prominent: false, large: true) { signIn() }
                        .disabled(auth.signingIn || clientID.trimmingCharacters(in: .whitespaces).isEmpty || clientSecret.isEmpty)
                }
            }
        }
    }

    // MARK: Video

    private var video: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Video") {
                Text(file?.lastPathComponent ?? "Export the video first, or choose a file")
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(file == nil ? SheetStyle.label : SheetStyle.text)
                Spacer()
                Button("Choose…") { chooseFile() }.buttonStyle(.link)
            }
            row("Title") {
                Text(details.uploadTitle.isEmpty ? "No title yet" : details.uploadTitle).lineLimit(2)
                    .foregroundStyle(details.uploadTitle.isEmpty ? Color(hex: 0xF2B33D) : SheetStyle.text)
                Spacer()
                Button("Edit Details…") { model.showUpload = false; DispatchQueue.main.async { model.showDetails = true } }
                    .buttonStyle(.link)
            }
            row("Visibility") {
                Picker("", selection: $privacyRaw) {
                    ForEach(YouTubeUploader.Privacy.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
                Spacer()
            }
            row("Captions") {
                if captions.isEmpty {
                    Text("No caption files beside the video").foregroundStyle(SheetStyle.label)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(captions.indices, id: \.self) { i in
                            Toggle(isOn: Binding(get: { i < captions.count && captions[i].on },
                                                 set: { if i < captions.count { captions[i].on = $0 } })) {
                                Text("\(captions[i].caption.url.lastPathComponent) · \(Self.languageName(captions[i].caption.language))")
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                Spacer()
            }
            let problems = details.problems(duration: model.project.duration)
            if !problems.isEmpty {
                Text(problems.joined(separator: " ")).font(.system(size: 11.5)).foregroundStyle(Color(hex: 0xF2B33D))
            }
        }
        .disabled(uploader.busy)
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(title).foregroundStyle(SheetStyle.label).frame(width: 84, alignment: .leading)
            content()
        }
    }

    // MARK: Progress and result

    @ViewBuilder private var result: some View {
        switch uploader.phase {
        case .idle:
            Text(privacy == .private ? "It'll be uploaded as private." : "Until Google has audited your Cloud project, YouTube keeps videos uploaded this way private; you'll get a link to publish it in YouTube Studio.")
                .foregroundStyle(SheetStyle.label).fixedSize(horizontal: false, vertical: true)
        case .uploading(let f):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: f)
                Text("Uploading… \(Int(f * 100))%").foregroundStyle(SheetStyle.label)
            }
        case .captions:
            HStack { ProgressView().controlSize(.small); Text("Adding captions…").foregroundStyle(SheetStyle.label) }
        case .checking:
            HStack { ProgressView().controlSize(.small); Text("Checking with YouTube…").foregroundStyle(SheetStyle.label) }
        case .failed(let message):
            Text(message).foregroundStyle(Color(hex: 0xFF7A6B)).fixedSize(horizontal: false, vertical: true)
        case .done(let r):
            VStack(alignment: .leading, spacing: 8) {
                if r.lockedPrivate {
                    Text("Uploaded, and kept private by YouTube: your Google Cloud project hasn't been audited yet. Publish it in YouTube Studio (Visibility › Public).")
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Uploaded as \(r.privacy).")
                }
                if !r.captionsAdded.isEmpty { Text("Captions added: \(r.captionsAdded.joined(separator: ", ")).").foregroundStyle(SheetStyle.label) }
                ForEach(r.captionProblems, id: \.self) { Text($0).foregroundStyle(Color(hex: 0xF2B33D)) }
                HStack(spacing: 14) {
                    Link(r.lockedPrivate ? "Publish in YouTube Studio" : "Open in YouTube Studio", destination: r.studioURL)
                    Link("Watch", destination: r.watchURL)
                }
            }
        }
    }

    // MARK: Actions

    private func setUp() {
        model.pause()
        clientID = auth.clientID
        clientSecret = auth.clientSecret
        uploader.reset()
        if file == nil, let found = Self.lastExport(model) { take(found) }
    }

    /// The video this project last exported, if it's still there.
    static func lastExport(_ model: EditorModel) -> URL? {
        if let item = model.exports.items.last(where: { $0.status == .done && $0.settings.format == .mp4 }),
           FileManager.default.fileExists(atPath: item.url.path) { return item.url }
        guard let dir = model.project.exportDir, let name = model.project.exportName else { return nil }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".mp4")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func take(_ url: URL) {
        file = url
        captions = Self.captionFiles(beside: url, fallbackLanguage: details.language).map { ($0, true) }
    }

    /// Caption files named for the video ("Keema.srt", "Keema.mr.srt", "Keema.en.vtt").
    static func captionFiles(beside video: URL, fallbackLanguage: String?) -> [YouTubeUploader.Caption] {
        let base = video.deletingPathExtension().lastPathComponent
        let dir = video.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().compactMap { name in
            let url = dir.appendingPathComponent(name)
            guard ["srt", "vtt"].contains(url.pathExtension.lowercased()), name.hasPrefix(base + ".") else { return nil }
            let middle = String(url.deletingPathExtension().lastPathComponent.dropFirst(base.count + 1))
            // Only a language code between the name and the extension, not another video's name ("Keema.v2").
            guard middle.isEmpty || (middle.count <= 8 && !middle.contains(".") && Locale.LanguageCode(String(middle.split(separator: "-").first ?? "")).isISOLanguage) else { return nil }
            let language = middle.isEmpty ? (fallbackLanguage ?? "en") : middle
            return YouTubeUploader.Caption(url: url, language: language, name: "")
        }
    }

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        if let dir = model.project.exportDir { panel.directoryURL = URL(fileURLWithPath: dir) }
        if panel.runModal() == .OK, let url = panel.url { take(url) }
    }

    private func signIn() {
        failure = nil
        auth.clientID = clientID
        auth.clientSecret = clientSecret
        Task { @MainActor in
            do { try await auth.signIn() } catch { failure = error.localizedDescription }
        }
    }

    private func upload() {
        guard let file else { return }
        failure = nil
        model.commitLive()
        uploader.start(file: file, details: details, duration: model.project.duration, privacy: privacy,
                       captions: captions.filter { $0.on }.map { $0.caption })
    }
}
