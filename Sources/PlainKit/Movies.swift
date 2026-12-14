#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import AVKit

/// One movie file an embed names: where it is and what is shown of it. Its first frame is made off
/// the main queue, bounded in size: nothing of the movie is read while the text is laid out, and it
/// is never held in memory whole. See Diagrams.swift.
package final class Movie {
    /// A file stays the same movie while these do: one written in its place is another.
    struct Version: Equatable {
        var file: UInt64 = 0, bytes: Int64 = 0, seconds = 0, nanoseconds = 0
        /// What a host that streams the file says of its version: see `EmbedFile.stream`.
        var tag = ""

        init?(_ url: URL) {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return nil }
            (file, bytes, seconds, nanoseconds) = (UInt64(st.st_ino), Int64(st.st_size), st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec)
        }

        init(tag: String) { self.tag = tag }
    }

    /// What is shown of a movie at rest.
    package struct Shown {
        /// Its first frame, turned the way it plays. Nil when none could be made of a movie that plays.
        package var poster: EmbedImage?
        /// Its size turned the way it plays, a pixel a point.
        package var size: CGSize
        /// How long it plays, in seconds.
        package var duration: TimeInterval

        package var length: String { Movie.length(duration) }
    }

    /// "0:42", "1:02:03".
    package static func length(_ duration: TimeInterval) -> String {
        let all = Int(duration.rounded())
        let (hours, minutes, seconds) = (all / 3600, all / 60 % 60, all % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    let url: URL
    let version: Version?
    /// Only this file: a movie that points at other files or at the web plays none of them.
    let asset: AVURLAsset
    /// Nil until its first frame is made. A movie written in the place of another shows that one's until then.
    package private(set) var shown: Shown?
    package private(set) var isLoading = true

    /// The longer side of a poster, in pixels.
    private static let posterPixels: CGFloat = 1600

    init(url: URL, version: Version?, shown: Shown?) {
        self.url = url
        self.version = version
        self.shown = shown
        asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    }

    /// A movie the host gives as an asset it loads itself: see `EmbedFile.stream`.
    init(asset: AVURLAsset, version: Version, shown: Shown?) {
        url = asset.url
        self.version = version
        self.shown = shown
        self.asset = asset
    }

    /// Makes the poster off the main queue, then says on the main queue that it is there, or why
    /// there is none.
    func load(then done: @escaping (Diagrams.Failure?) -> Void) {
        let asset = asset
        Task.detached(priority: .userInitiated) {
            let read = await Self.read(asset)
            await MainActor.run {
                self.isLoading = false
                switch read {
                case .shown(let shown):
                    self.shown = shown
                    done(nil)
                case .failed(let failure):
                    done(failure)
                }
            }
        }
    }

    private enum Read { case shown(Shown), failed(Diagrams.Failure) }

    private static func read(_ asset: AVURLAsset) async -> Read {
        let broken = Diagrams.Failure(why: .unreadable, reason: "Can't be read as a video.")
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform, decodable) = try? await track.load(.naturalSize, .preferredTransform, .isDecodable),
              let (duration, playable) = try? await asset.load(.duration, .isPlayable) else { return .failed(broken) }
        // A phone recording is stored on its side, with the turn that stands it up.
        let size = CGRect(origin: .zero, size: natural).applying(transform).standardized.size
        guard size.width >= 1, size.height >= 1 else { return .failed(broken) }
        guard decodable, playable else {
            return .failed(Diagrams.Failure(why: .unreadable, reason: "Can't be played: this \(Diagrams.device) has no player for its format."))
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: posterPixels, height: posterPixels)
        let frame = try? await generator.image(at: .zero).image
        let seconds = duration.seconds
        return .shown(Shown(poster: frame.map { EmbedImage.embed($0, size: size) }, size: size,
                              duration: seconds.isFinite ? max(0, seconds) : 0))
    }

    // MARK: Drawing

    /// The corners of a poster, and of the player in its place.
    static let radius: CGFloat = 6

    /// The Play disc in the middle of a poster: 64 pt, smaller on a small movie.
    static func disc(in rect: NSRect) -> NSRect {
        let side = min(64, (min(rect.width, rect.height) * 0.6).rounded())
        return NSRect(x: (rect.midX - side / 2).rounded(), y: (rect.midY - side / 2).rounded(), width: side, height: side)
    }

    /// The poster in its rectangle, in a flipped view. At rest, one Play disc in its middle and how
    /// long the movie is at its bottom right; neither once it plays.
    static func draw(_ shown: Shown, in rect: NSRect, disc: NSRect?) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        if let poster = shown.poster {
            poster.drawEmbed(in: rect)
        } else {
            NSColor(white: 0.14, alpha: 1).setFill()
            rect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let disc else { return }

        // The length: white on a dark translucent pill, where it does not reach the disc.
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                                                         .foregroundColor: NSColor.white]
        let words = (shown.length as NSString).size(withAttributes: attributes)
        let pill = NSRect(x: rect.maxX - 10 - ceil(words.width) - 12, y: rect.maxY - 10 - 20, width: ceil(words.width) + 12, height: 20)
        if pill.minX >= rect.minX + 10, pill.minY >= rect.minY + 10, !pill.intersects(disc.insetBy(dx: -6, dy: -6)) {
            NSColor.black.withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
            (shown.length as NSString).draw(at: NSPoint(x: pill.minX + 6, y: (pill.midY - words.height / 2).rounded()), withAttributes: attributes)
        }

        // The disc: near white whatever the page, a soft shadow under it, a dark triangle.
        NSGraphicsContext.saveGraphicsState()
        Diagrams.shadow(NSColor.black.withAlphaComponent(0.28), down: 2, blur: 12)
        NSColor(white: 1, alpha: 0.96).setFill()
        NSBezierPath(ovalIn: disc).fill()
        NSGraphicsContext.restoreGraphicsState()
        // A triangle looks centred a little right of the middle.
        let width = disc.width * 0.25, height = disc.width * 0.3
        let left = disc.midX - width / 2 + disc.width * 0.035
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: left, y: disc.midY - height / 2))
        triangle.line(to: NSPoint(x: left + width, y: disc.midY))
        triangle.line(to: NSPoint(x: left, y: disc.midY + height / 2))
        triangle.close()
        triangle.lineJoinStyle = .round
        triangle.lineWidth = 2
        NSColor(white: 0.1, alpha: 1).set()
        triangle.fill()
        triangle.stroke()
    }
}

#if os(macOS)
/// The movie of a view that plays: the Mac's own player and its controls, over the poster.
package final class MoviePlayback {
    let movie: Movie
    /// The embed it plays: the nth one that names this file.
    package let destination: String
    let ordinal: Int
    package let view: AVPlayerView
    package let player: AVPlayer
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var ready: NSKeyValueObservation?
    private var rate: NSKeyValueObservation?
    /// The one that plays in the app: another clip that starts, or goes on from its own controls, pauses it.
    private static weak var playing: MoviePlayback?

    init(movie: Movie, destination: String, ordinal: Int, frame: NSRect) {
        self.movie = movie
        self.destination = destination
        self.ordinal = ordinal
        player = AVPlayer(playerItem: AVPlayerItem(asset: movie.asset))
        view = AVPlayerView(frame: frame)
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.wantsLayer = true
        view.layer?.cornerRadius = Movie.radius
        view.layer?.masksToBounds = true
        view.player = player
    }

    /// Starts in the text view. The player shows once it has a frame, so the poster never blinks to
    /// black; `ended` is called when the movie has played to its end, or its window closes.
    func start(in text: NSView, ended: @escaping () -> Void) {
        view.alphaValue = 0
        text.addSubview(view)
        ready = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { view, _ in
            if view.isReadyForDisplay { view.alphaValue = 1 }
        }
        // A movie whose frames never come still gets its player and its controls.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.view.alphaValue = 1 }
        func watch(_ name: Notification.Name, _ object: Any?, _ then: @escaping () -> Void) {
            observers.append((.default, NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in then() }))
        }
        watch(AVPlayerItem.didPlayToEndTimeNotification, player.currentItem, ended)
        // Scrolled out of view, it pauses, and stays paused when it comes back.
        if let clip = text.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            watch(NSView.boundsDidChangeNotification, clip) { [weak self, weak text] in
                guard let self, let text, !self.view.frame.intersects(text.visibleRect) else { return }
                self.player.pause()
            }
        }
        // So does one whose tab is no longer in front: each tab is a window.
        if let window = text.window {
            watch(NSWindow.willCloseNotification, window, ended)
            watch(NSWindow.didChangeOcclusionStateNotification, window) { [weak self, weak window] in
                if window?.occlusionState.contains(.visible) != true { self?.player.pause() }
            }
        }
        // Started here, or going on again from its own controls: the clip that played until then pauses.
        rate = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
            let playsNow = { [weak self] in
                guard let self, self.player.rate > 0 else { return }
                if let other = Self.playing, other !== self { other.player.pause() }
                Self.playing = self
            }
            if Thread.isMainThread { playsNow() } else { DispatchQueue.main.async(execute: playsNow) }
        }
        player.play()
    }

    func stop() {
        rate = nil
        player.pause()
        ready = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        view.removeFromSuperview()
        view.player = nil
    }

    deinit { stop() }
}

extension Diagrams {
    /// Play was clicked on a poster: the Mac's own player takes exactly its rectangle. The text and
    /// the caret stay as they are. The movie that played in this view until then gives its place back.
    package func play(_ shape: DiagramShape) {
        guard let view, let movie = movie(shape.destination), let place = place(of: shape),
              let ordinal = occurrence(of: shape) else { return }
        stopPlayback()
        let playback = MoviePlayback(movie: movie, destination: shape.destination, ordinal: ordinal, frame: place.rect)
        self.playback = playback
        playback.start(in: view) { [weak self, weak playback] in
            if let playback, self?.playback === playback { self?.stopPlayback() }
        }
        view.setNeedsDisplay(place.rect)
    }

    /// The player goes, and the poster with its Play is back: at the end of the movie, when its tab
    /// closes, when its embed or its file goes.
    package func stopPlayback() {
        guard let playback else { return }
        self.playback = nil
        let frame = playback.view.frame
        playback.stop()
        view?.setNeedsDisplay(frame)
    }

    /// Which of the embeds that name its file this one is, counted from 0.
    func occurrence(of shape: DiagramShape) -> Int? {
        let same = view?.content?.diagrams.filter { $0.destination == shape.destination } ?? []
        return same.firstIndex { $0.range.location == shape.range.location }
    }

    func plays(_ shape: DiagramShape) -> Bool {
        guard let playback, playback.destination == shape.destination else { return false }
        return occurrence(of: shape) == playback.ordinal
    }

    /// The player follows its poster when the text above it changes, and goes when its embed is no
    /// longer in the text or its file is no longer the movie it plays.
    func placePlayback() {
        guard let playback, let view else { return }
        let same = view.content?.diagrams.filter { $0.destination == playback.destination } ?? []
        guard playback.ordinal < same.count, movie(playback.destination) === playback.movie else { return stopPlayback() }
        if let rect = place(of: same[playback.ordinal])?.rect, rect != playback.view.frame { playback.view.frame = rect }
    }
}

#endif
