import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// File › YouTube Details…: the video's title, description, tags and chapters, written by Claude or Apple
/// Intelligence from what's said and shown, then checked and changed by the person. Saved in the project, for upload.
/// The channel's own ways (the end of every title, the foot of every description) are set once, under Channel.
struct DetailsSheet: View {
    @ObservedObject var model: EditorModel
    @State private var details = VideoDetails()
    @State private var tagsText = ""
    @State private var style = ChannelStyle.saved
    @State private var hashtagsText = ""
    @State private var channelTagsText = ""
    @State private var showChannel = false
    @State private var writing = false
    @State private var failure: String?
    @State private var copied = false

    private var duration: Double { model.project.duration }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("YouTube Details")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SheetStyle.text)
                Spacer()
                writeButton
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    field("Title", note: "\(details.title.count)/\(VideoDetails.maxTitle)") {
                        TextField("What the video's called", text: $details.title)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .sheetField()
                    }
                    field("Description", note: "Where it says \(VideoDetails.chaptersToken), the chapters go") {
                        TextEditor(text: $details.description)
                            .font(.system(size: 12))
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(height: 190)
                            .sheetField()
                    }
                    field("Tags", note: "Separated by commas") {
                        TextField("chicken keema, indian recipe, …", text: $tagsText)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .sheetField()
                    }
                    chaptersField
                    channelField
                }
                .font(.system(size: 12))
                .foregroundStyle(SheetStyle.text)
            }

            let problems = current.problems(duration: duration)
            if let failure {
                Text(failure).font(.system(size: 11.5)).foregroundStyle(Color(hex: 0xFF7A6B))
            } else if !problems.isEmpty {
                Text(problems.joined(separator: " ")).font(.system(size: 11.5)).foregroundStyle(Color(hex: 0xF2B33D))
            }

            HStack(spacing: 8) {
                Menu("Save Captions") {
                    ForEach(CaptionFile.Format.allCases, id: \.self) { f in
                        Button("\(f.label) (.\(f.fileExtension))…") { saveCaptions(f) }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                PillButton(title: copied ? "Copied" : "Copy Description", prominent: false, large: true) { copy() }
                Spacer()
                PillButton(title: "Cancel", prominent: false, large: true, shortcut: .cancelAction) { model.showDetails = false }
                PillButton(title: "Save", prominent: true, large: true, shortcut: .defaultAction) { save() }
            }
        }
        .padding(22)
        .frame(width: 620, height: 640)
        .background(SheetStyle.background)
        .preferredColorScheme(Theme.scheme)
        .onAppear(perform: setUp)
    }

    // MARK: Parts

    private var writeButton: some View {
        let who = DetailsWriter.writer
        return HStack(spacing: 8) {
            if writing { ProgressView().controlSize(.small) }
            PillButton(title: writing ? "Writing…" : who.map { "Write with \($0.rawValue)" } ?? "Write…", prominent: false, large: true) { write() }
                .disabled(writing || who == nil || model.project.clips.isEmpty)
                .help(who == nil ? "Install Claude Code (Settings › Magic) or turn on Apple Intelligence." : "Writes the title, description, tags and chapters from what's said and shown.")
        }
    }

    private var chaptersField: some View {
        field("Chapters", note: "At least 3, each 10 seconds or longer, the first at 0:00") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(details.chapters.indices, id: \.self) { i in
                    HStack(spacing: 6) {
                        TextField("0:00", text: Binding(
                            get: { i < details.chapters.count ? VideoDetails.clock(details.chapters[i].time) : "" },
                            set: { if i < details.chapters.count, let t = VideoDetails.seconds($0) { details.chapters[i].time = t } }))
                            .textFieldStyle(.plain)
                            .frame(width: 56)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .sheetField()
                        TextField("Step", text: Binding(
                            get: { i < details.chapters.count ? details.chapters[i].title : "" },
                            set: { if i < details.chapters.count { details.chapters[i].title = $0 } }))
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .sheetField()
                        Button { if i < details.chapters.count { details.chapters.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.plain)
                            .foregroundStyle(SheetStyle.label)
                    }
                }
                HStack(spacing: 12) {
                    Button("Add Chapter") {
                        let last = details.chapters.map(\.time).max() ?? -VideoDetails.minChapterSeconds
                        details.chapters.append(.init(time: min(max(0, duration - 1), last + VideoDetails.minChapterSeconds), title: ""))
                    }
                    if model.project.markerList.contains(where: { !$0.name.isEmpty }) {
                        Button("Use Markers") {
                            details.chapters = model.project.markerList.filter { !$0.name.isEmpty }.map { .init(time: $0.time, title: $0.name) }
                        }
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
            }
        }
    }

    private var channelField: some View {
        DisclosureGroup(isExpanded: $showChannel) {
            VStack(alignment: .leading, spacing: 10) {
                field("End of every title", note: "After \" | \"") {
                    TextField("Simple Indian Home-Style Recipe | My Kitchen", text: $style.titleSuffix)
                        .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).sheetField()
                }
                field("Foot of every description", note: nil) {
                    TextEditor(text: $style.footer)
                        .scrollContentBackground(.hidden).padding(6).frame(height: 60).sheetField()
                }
                field("Hashtags on every video", note: "Separated by commas, without #") {
                    TextField("IndianFood, HomeCooking", text: $hashtagsText)
                        .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).sheetField()
                }
                field("Tags on every video", note: "Separated by commas") {
                    TextField("indian recipes, home cooking", text: $channelTagsText)
                        .textFieldStyle(.plain).padding(.horizontal, 10).frame(height: 28).sheetField()
                }
                field("A description you wrote before", note: "For the voice and layout to follow") {
                    TextEditor(text: $style.example)
                        .scrollContentBackground(.hidden).padding(6).frame(height: 90).sheetField()
                }
            }
            .padding(.top, 8)
        } label: {
            Text("Channel").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(SheetStyle.label)
        }
    }

    private func field<C: View>(_ title: String, note: String?, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(SheetStyle.label)
                Spacer()
                if let note { Text(note).font(.system(size: 10.5)).foregroundStyle(SheetStyle.label.opacity(0.8)) }
            }
            content()
        }
    }

    // MARK: Actions

    private static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The details as they stand in the sheet.
    private var current: VideoDetails {
        var d = details
        d.tags = Self.list(tagsText)
        return d
    }

    private func setUp() {
        model.pause()
        details = model.project.youtube ?? VideoDetails()
        if details.title.isEmpty { details.title = style.title(model.title) }
        tagsText = details.tags.joined(separator: ", ")
        hashtagsText = style.hashtags.joined(separator: ", ")
        channelTagsText = style.tags.joined(separator: ", ")
    }

    private func saveStyle() {
        style.hashtags = Self.list(hashtagsText)
        style.tags = Self.list(channelTagsText)
        ChannelStyle.saved = style
    }

    private func write() {
        saveStyle()
        failure = nil
        writing = true
        model.commitLive()
        let p = model.project
        let media = model.media
        Task { @MainActor in
            defer { writing = false }
            do {
                let written = try await DetailsWriter.write(p, transcript: { media.transcript($0.id) }, style: style)
                details = written
                tagsText = written.tags.joined(separator: ", ")
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func save() {
        saveStyle()
        let d = current
        model.mutate { $0.youtube = d }
        model.showDetails = false
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(current.fullDescription(duration: duration), forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }

    private func saveCaptions(_ format: CaptionFile.Format) {
        model.commitLive()
        let p = model.project
        let blocks = CaptionFile.blocks(p) { model.media.transcript($0.id) }
        guard !blocks.isEmpty else {
            failure = model.captionsWaiting ? "What's said is still being heard; try again in a moment." : "Nothing said on the timeline has been heard yet."
            return
        }
        let language = CaptionFile.language(p) { model.media.transcript($0.id) }
        let panel = NSSavePanel()
        let suggested = CaptionFile.url(beside: URL(fileURLWithPath: "/" + (p.exportName ?? model.title) + ".mp4"), language: language, format: format)
        panel.nameFieldStringValue = suggested.lastPathComponent
        if let dir = p.exportDir { panel.directoryURL = URL(fileURLWithPath: dir) }
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CaptionFile.text(CaptionFile.cues(blocks), format: format).write(to: url, atomically: true, encoding: .utf8)
            failure = nil
        } catch {
            failure = "Couldn't save the captions: \(error.localizedDescription)"
        }
    }
}
