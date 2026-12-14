#if canImport(UIKit)
import UIKit
import AVKit
import ImageIO

/// One embed of the phone's text: the picture, drawing, poster or block the Mac draws in its text
/// view, here in a view of its own over the room its line leaves, so a finger has something to
/// tap and to hold. A tap opens a picture or drawing full screen, plays a movie in the system
/// player, or does what a block offers; a hold opens the menu. See Diagrams.swift.
final class PhoneEmbedView: UIControl {
    private(set) var place: Diagrams.Place
    private weak var editor: PlainPhoneEditor?
    private var drawn = ""

    init(_ place: Diagrams.Place, editor: PlainPhoneEditor) {
        self.place = place
        self.editor = editor
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        isContextMenuInteractionEnabled = true
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.editor?.embedTapped(self.place)
        }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("Use init(_:editor:)") }

    /// What it shows and where, in the text view. The caption under a picture is drawn here too.
    func show(_ place: Diagrams.Place, generation: Int) {
        self.place = place
        let area = place.caption.isEmpty ? place.rect : place.rect.union(place.caption)
        if frame != area { frame = area }
        // Its file, or the words under it: either one changed is drawn again.
        let now = "\(generation) \(place.shape.caption ?? "")"
        if drawn != now {
            drawn = now
            setNeedsDisplay()
        }
        let name = Diagrams.name(place.shape.destination)
        let kind = Diagrams.kind(of: place.shape.destination) ?? .picture
        if place.isBlock {
            accessibilityIdentifier = "embed-block"
            accessibilityLabel = [name, place.reason, place.open].compactMap { $0 }.joined(separator: ". ")
            accessibilityTraits = place.open == nil ? .staticText : .button
        } else {
            accessibilityIdentifier = "embed-\(kind == .drawing ? "drawing" : kind == .movie ? "movie" : "picture")"
            let what = kind == .drawing ? "Drawing" : kind == .movie ? "Video" : "Picture"
            accessibilityLabel = [what, place.shape.caption ?? name, place.movie?.length].compactMap { $0 }.joined(separator: ", ")
            accessibilityTraits = kind == .movie ? [.button, .startsMediaSession] : [.image, .button]
        }
    }

    /// Only what is drawn of the file answers a finger, not the caption under it.
    func holds(_ point: CGPoint) -> Bool {
        place.rect.offsetBy(dx: -frame.minX, dy: -frame.minY).contains(point)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { holds(point) }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.75 : 1 }
    }

    override func draw(_ rect: CGRect) {
        guard let editor, let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: -frame.minX, y: -frame.minY)
        editor.diagrams.draw(place, context: context, dark: traitCollection.userInterfaceStyle == .dark)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = editor?.embedMenu(place) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}

/// A picture or drawing, full screen: two fingers or a double tap zoom it, Close comes back.
/// Plain's own, small: the system's viewer opens with its Close button hidden.
private final class EmbedViewer: UIViewController, UIScrollViewDelegate {
    private let image: UIImage
    private let scroll = UIScrollView()
    private let picture = UIImageView()
    private var laidOut = CGSize.zero

    init(image: UIImage, name: String) {
        self.image = image
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        picture.accessibilityLabel = name
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "embed-viewer"
        scroll.delegate = self
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        picture.image = image
        picture.isAccessibilityElement = true
        picture.accessibilityTraits = .image
        scroll.addSubview(picture)
        view.addSubview(scroll)
        let twice = UITapGestureRecognizer(target: self, action: #selector(zoomed(_:)))
        twice.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(twice)

        var look = UIButton.Configuration.gray()
        look.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        look.cornerStyle = .capsule
        look.baseForegroundColor = .label
        let close = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        close.accessibilityLabel = "Close"
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard laidOut != view.bounds.size, image.size.width > 0, image.size.height > 0 else { return }
        laidOut = view.bounds.size
        // Whole on the screen at first, and up to twice its own pixels, four times at least.
        scroll.zoomScale = 1
        let fit = min(laidOut.width / image.size.width, laidOut.height / image.size.height)
        picture.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * fit, height: image.size.height * fit))
        scroll.contentSize = picture.frame.size
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = max(4, 2 * image.scale / (fit * traitCollection.displayScale))
        centre()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    private func centre() {
        let across = max(0, (scroll.bounds.width - scroll.contentSize.width) / 2), down = max(0, (scroll.bounds.height - scroll.contentSize.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: down, left: across, bottom: down, right: across)
    }

    @objc private func zoomed(_ tap: UITapGestureRecognizer) {
        guard scroll.zoomScale < 1.01 else { return scroll.setZoomScale(1, animated: true) }
        let to = min(scroll.maximumZoomScale, 2.5), at = tap.location(in: picture)
        let size = CGSize(width: scroll.bounds.width / to, height: scroll.bounds.height / to)
        scroll.zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    override func accessibilityPerformEscape() -> Bool { dismiss(animated: true); return true }
}

extension PlainPhoneEditor {
    /// What an embed looks like now, for the host and its tests: where it is in the view, and what
    /// it says when it is a block.
    public struct Embed {
        public var destination: String
        public var frame: CGRect
        public var isBlock: Bool
        public var reason: String?
        public var action: String?
        public var caption: String?
        /// A movie at rest: how long it is, "0:42".
        public var length: String?
    }

    /// The embeds whose lines are laid out, all of them when `everywhere`, else those near the screen.
    public func embeds(everywhere: Bool = true) -> [Embed] {
        if everywhere { editorLayout.ensureLayout(for: textContainer);updateTableSize() }
        let area = everywhere ? CGRect(x: 0, y: -100, width: max(bounds.width, 1), height: max(contentSize.height, bounds.height) + 100_000) : nearScreen
        return diagrams.rects(in: area).map {
            Embed(destination: $0.shape.destination, frame: $0.rect, isBlock: $0.isBlock, reason: $0.reason, action: $0.isBlock ? $0.open : nil,
                  caption: $0.shape.caption, length: $0.movie?.length)
        }
    }

    private var nearScreen: CGRect {
        CGRect(x: 0, y: contentOffset.y - bounds.height / 2, width: max(bounds.width, 1), height: bounds.height * 2)
    }

    /// One view for each embed near the screen, where its line leaves it room. Called at each
    /// layout of the text view, so they follow the text as it scrolls and changes.
    func layoutEmbedViews() {
        guard !content.diagrams.isEmpty, diagrams.lookup != nil, bounds.height > 0 else {
            embedViews.forEach { $0.removeFromSuperview() }
            embedViews = []
            return
        }
        let area = nearScreen
        editorLayout.ensureLayout(forBoundingRect: area.offsetBy(dx: -textContainerInset.left, dy: -textContainerInset.top), in: textContainer)
        var free = embedViews
        embedViews = []
        for place in diagrams.rects(in: area) {
            let at = free.firstIndex { $0.place.shape.destination == place.shape.destination && $0.place.shape.range.location == place.shape.range.location }
                ?? free.firstIndex { $0.place.shape.destination == place.shape.destination }
            let view = at.map { free.remove(at: $0) } ?? PhoneEmbedView(place, editor: self)
            if view.superview == nil { addSubview(view) }
            view.show(place, generation: diagrams.generation)
            embedViews.append(view)
        }
        free.forEach { $0.removeFromSuperview() }
    }

    private var host: UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller }
            responder = next
        }
        return nil
    }

    /// A tap on an embed.
    func embedTapped(_ place: Diagrams.Place) {
        if place.isBlock {
            if place.open != nil { onEmbedAction?(place.shape.destination) } else { editSource(of: place.shape) }
        } else if place.movie != nil {
            play(place.shape)
        } else {
            view(place)
        }
    }

    /// The touch menu of an embed: what a tap does, and Edit Source, which puts the caret in its
    /// line so the Markdown shows.
    func embedMenu(_ place: Diagrams.Place) -> UIMenu {
        var actions: [UIAction] = []
        if place.isBlock {
            if let action = place.open {
                actions.append(UIAction(title: action, image: UIImage(systemName: "folder")) { [weak self] _ in self?.onEmbedAction?(place.shape.destination) })
            }
        } else if place.movie != nil {
            actions.append(UIAction(title: "Play", image: UIImage(systemName: "play")) { [weak self] _ in self?.play(place.shape) })
        } else {
            actions.append(UIAction(title: "View", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak self] _ in self?.view(place) })
        }
        let source = UIImage(systemName: "chevron.left.forwardslash.chevron.right")
        if isEditable {
            actions.append(UIAction(title: "Edit Source", image: source) { [weak self] _ in self?.editSource(of: place.shape) })
        } else {
            actions.append(UIAction(title: "Edit Source", subtitle: readOnlyReason, image: source, attributes: .disabled) { _ in })
        }
        return UIMenu(children: actions)
    }

    /// The caret goes to the end of the path, where a wrong one is fixed: its line shows as typed.
    public func editSource(ofEmbedAt location: Int) {
        if let shape = content.diagrams.first(where: { NSLocationInRange(location, $0.range) }) { editSource(of: shape) }
    }

    func editSource(of shape: DiagramShape) {
        guard isEditable else { return }
        let now = content.diagrams.first { $0.range.location == shape.range.location } ?? shape
        let end = now.path.map { NSMaxRange($0) } ?? max(0, now.range.length - 1)
        _ = becomeFirstResponder()
        selectedRange = NSRange(location: min(now.range.location + end, textStorage.length), length: 0)
        updateReveal(immediate: true)
        scrollRangeToVisible(selectedRange)
    }

    /// A picture or drawing, full screen, to zoom. A drawing is shown as a picture of itself, on the
    /// page's colour; a picture is read again, with more of its pixels than the text column needs.
    func view(_ place: Diagrams.Place) {
        guard let host, host.presentedViewController == nil else { return }
        let destination = place.shape.destination
        let most = 4096
        var image: UIImage?
        if let drawing = place.drawing {
            image = drawing.image(dark: traitCollection.userInterfaceStyle == .dark, scale: 3, maxSide: CGFloat(most)).map { UIImage(cgImage: $0, scale: 3, orientation: .up) }
        } else if case .data(let data)? = diagrams.lookup?(destination), let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: most]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0, scale: 1, orientation: .up) }
        }
        // What is in the note already, for a kind that is not read that way, such as a PDF.
        if image == nil { image = place.picture }
        guard let image else { return }
        host.present(EmbedViewer(image: image, name: place.shape.caption ?? Diagrams.name(destination)), animated: true)
    }

    /// A movie, in the system player, full screen. Closing it comes back to the text as it was.
    func play(_ shape: DiagramShape) {
        guard let host, let movie = diagrams.movie(shape.destination) else { return }
        // A movie is heard with the ring switch off, as in any player.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let player = AVPlayerViewController()
        player.player = AVPlayer(playerItem: AVPlayerItem(asset: movie.asset))
        host.present(player, animated: true) { player.player?.play() }
    }
}
#endif
