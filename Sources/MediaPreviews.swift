import AVKit
import ImageIO
import SwiftUI

private enum MediaPreviewState {
    case loading, ready(CGImage?), unavailable
}

struct ImageClipPreview: View {
    let source: ClipboardContents.ImageSource
    @State private var state: MediaPreviewState = .loading

    private var name: String {
        if case let .file(url) = source { return url.lastPathComponent }
        return "Copied image"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch state {
            case .loading:
                ProgressView().controlSize(.small).accessibilityLabel("Loading image preview")
            case let .ready(image?):
                Image(image, scale: 1, label: Text(verbatim: name))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: min(CGFloat(image.width), 460), maxHeight: 240, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            case .unavailable, .ready(nil):
                Label("Image preview unavailable", systemImage: "photo")
                    .foregroundStyle(.secondary)
            }
            if case .file = source {
                Text(verbatim: name).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            let thumbnail = await Task.detached(priority: .userInitiated) {
                Self.thumbnail(from: source)
            }.value
            guard !Task.isCancelled else { return }
            state = thumbnail.map { .ready($0) } ?? .unavailable
        }
    }

    nonisolated static func thumbnail(from source: ClipboardContents.ImageSource) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let imageSource: CGImageSource?
        switch source {
        case let .data(data): imageSource = CGImageSourceCreateWithData(data as CFData, options)
        case let .file(url): imageSource = CGImageSourceCreateWithURL(url as CFURL, options)
        }
        guard let imageSource else { return nil }
        let thumbnailOptions = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnailOptions)
    }
}

struct VideoClipPreview: View {
    let url: URL
    @State private var state: MediaPreviewState = .loading
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let player {
                VideoPlayer(player: player)
                    .frame(height: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(Text(verbatim: url.lastPathComponent))
            } else {
                switch state {
                case .loading:
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Loading video preview")
                        .allowsHitTesting(false)
                case .unavailable:
                    Label("Video preview unavailable", systemImage: "film")
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
                case let .ready(poster):
                    if let poster {
                        Image(decorative: poster, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 460, maxHeight: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .allowsHitTesting(false)
                            .overlay { playButton(overPoster: true) }
                    } else {
                        playButton(overPoster: false)
                    }
                }
            }
            Text(verbatim: url.lastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
        .task { await loadPreview() }
        .onDisappear(perform: stopPlayback)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if notification.object is SlotOverviewWindow { stopPlayback() }
        }
    }

    private func playButton(overPoster: Bool) -> some View {
        Button {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        } label: {
            if overPoster {
                Image(systemName: "play.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .padding(13)
                    .background(.black.opacity(0.72), in: Circle())
                    .contentShape(Circle())
            } else {
                Label("Play video", systemImage: "play.fill")
            }
        }
        .buttonStyle(.plain)
        .help("Play video")
        .accessibilityLabel(Text("Play \(url.lastPathComponent)"))
    }

    private func loadPreview() async {
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) == true
        let poster = playable ? await Self.poster(for: asset) : nil
        guard !Task.isCancelled else { return }
        state = playable ? .ready(poster) : .unavailable
    }

    static func poster(for asset: AVAsset) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 540)
        return try? await generator.image(at: .zero).image
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
    }
}
