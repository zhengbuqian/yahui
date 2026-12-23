#if os(iOS)
import UIKit

/// The touch viewer of a conversation's pictures (`ZeroKitChatController.mediaEntries`), full screen over the chat:
/// a paging scroll view of the pictures in the conversation's order, each in a zooming scroll view (pinch around the
/// fingers, a double tap in and back, a pan while zoomed). Dragged down at its fitted size the picture follows the
/// finger and the backdrop fades: let go far or fast enough it leaves, else it springs back. A tap shows or hides the
/// buttons: Close, and Share (the system's share sheet, which also saves to Photos).
final class ZeroKitTouchMediaViewer: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
    UIGestureRecognizerDelegate {
    /// Presents the viewer at `index` over what the window of `view` shows.
    static func present(_ entries: [ZeroKitMediaEntry], at index: Int, chat: ZeroKitChatController, from view: UIView) {
        guard !entries.isEmpty, let top = ZeroKitTouchShare.presenter(for: view) else { return }
        top.present(ZeroKitTouchMediaViewer(entries, at: index, chat: chat), animated: true)
    }

    private let entries: [ZeroKitMediaEntry]
    private(set) var index: Int
    private weak var chat: ZeroKitChatController?
    private let backdrop = UIView()
    private let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal,
                                             options: [.interPageSpacing: 20])
    private let closeButton = UIButton(configuration: .glass())
    private let shareButton = UIButton(configuration: .glass())
    private let dismissPan = UIPanGestureRecognizer()
    private let singleTap = UITapGestureRecognizer()
    private var chromeHidden = false
    #if DEBUG
    private let probe = ZeroKitTouchReadingProbe()
    #endif

    init(_ entries: [ZeroKitMediaEntry], at index: Int, chat: ZeroKitChatController) {
        self.entries = entries
        self.index = max(0, min(entries.count - 1, index))
        self.chat = chat
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        modalPresentationCapturesStatusBarAppearance = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var page: ZeroKitTouchMediaPage? { pager.viewControllers?.first as? ZeroKitTouchMediaPage }

    override var prefersStatusBarHidden: Bool { chromeHidden }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "media.viewer"
        backdrop.backgroundColor = .systemBackground
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pager.view.backgroundColor = .clear
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.dataSource = entries.count > 1 ? self : nil
        pager.delegate = self
        pager.setViewControllers([makePage(index)], direction: .forward, animated: false)
        // Sideways paging waits for the drag down to be ruled out (it is, at the first sideways move).
        for case let scroll as UIScrollView in pager.view.subviews { scroll.panGestureRecognizer.require(toFail: dismissPan) }

        dismissPan.maximumNumberOfTouches = 1
        dismissPan.delegate = self
        dismissPan.addTarget(self, action: #selector(dragged(_:)))
        view.addGestureRecognizer(dismissPan)
        singleTap.addTarget(self, action: #selector(tapped))
        view.addGestureRecognizer(singleTap)

        place(closeButton, symbol: "xmark", label: "Close", id: "media.close", action: #selector(close))
        place(shareButton, symbol: "square.and.arrow.up", label: "Share", id: "media.share", action: #selector(share))
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            closeButton.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            shareButton.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            shareButton.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
        ])
        #if DEBUG
        probe.accessibilityIdentifier = "media.viewer.state"
        probe.read = { [weak self] in self?.reading ?? "none" }
        view.addSubview(probe)
        #endif
        pageChanged()
    }

    private func place(_ button: UIButton, symbol: String, label: String, id: String, action: Selector) {
        button.configuration?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        button.configuration?.cornerStyle = .capsule
        button.accessibilityLabel = label
        button.accessibilityIdentifier = id
        button.addTarget(self, action: action, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 44), button.heightAnchor.constraint(equalToConstant: 44)])
    }

    private func makePage(_ i: Int) -> ZeroKitTouchMediaPage {
        let page = ZeroKitTouchMediaPage(entries[i], index: i, chat: chat)
        page.onImage = { [weak self, weak page] in
            if let self, page === self.page { self.pageChanged() }
        }
        page.loadViewIfNeeded()
        // A single tap is one once the page's double tap is ruled out; the page's own pan waits for the drag down.
        singleTap.require(toFail: page.doubleTap)
        page.scrollView.panGestureRecognizer.require(toFail: dismissPan)
        return page
    }

    /// The shown page changed or its picture arrived: Share is offered for a picture shown.
    private func pageChanged() {
        index = page?.index ?? index
        shareButton.isEnabled = page?.image != nil
    }

    // MARK: Paging

    func pageViewController(_ pvc: UIPageViewController, viewControllerBefore vc: UIViewController) -> UIViewController? {
        guard let p = vc as? ZeroKitTouchMediaPage, p.index > 0 else { return nil }
        return makePage(p.index - 1)
    }

    func pageViewController(_ pvc: UIPageViewController, viewControllerAfter vc: UIViewController) -> UIViewController? {
        guard let p = vc as? ZeroKitTouchMediaPage, p.index + 1 < entries.count else { return nil }
        return makePage(p.index + 1)
    }

    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        if completed { pageChanged() }
    }

    // MARK: Buttons

    @objc private func close() { dismiss(animated: true) }

    @objc private func share() {
        guard let image = page?.shareImage else { return }
        present(ZeroKitTouchShare.sheet(image, from: shareButton, rect: shareButton.bounds), animated: true)
    }

    @objc private func tapped() { setChrome(hidden: !chromeHidden) }

    private func setChrome(hidden: Bool) {
        guard chromeHidden != hidden else { return }
        chromeHidden = hidden
        UIView.animate(withDuration: 0.2) {
            self.closeButton.alpha = hidden ? 0 : 1
            self.shareButton.alpha = hidden ? 0 : 1
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }

    // MARK: Drag down to dismiss

    /// Only a drag that starts downwards, on a picture at its fitted size (zoomed, the drag pans it).
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === dismissPan else { return true }
        guard page?.isAtFit ?? true else { return false }
        let v = dismissPan.velocity(in: view)
        return v.y > 0 && v.y > abs(v.x)
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let moving = page?.view else { return }
        switch g.state {
        case .began:
            // From where the finger is now: the picture does not jump by the distance the drag took to begin.
            g.setTranslation(.zero, in: view)
            setChrome(hidden: true)
        case .changed:
            let t = g.translation(in: view)
            let progress = min(1, max(0, t.y / (view.bounds.height * 0.6)))
            let scale = 1 - 0.25 * progress
            moving.transform = CGAffineTransform(translationX: t.x, y: t.y).scaledBy(x: scale, y: scale)
            backdrop.alpha = 1 - progress
        case .ended, .cancelled, .failed:
            let t = g.translation(in: view)
            let v = g.velocity(in: view)
            if g.state == .ended && ((t.y > 110 && v.y > -150) || v.y > 900) {
                let distance = max(1, view.bounds.height - t.y)
                let scale = moving.transform.a
                UIView.animate(withDuration: min(0.3, max(0.12, Double(distance / max(v.y, 1)))), delay: 0, options: [.curveEaseOut]) {
                    moving.transform = CGAffineTransform(translationX: t.x + v.x * 0.1, y: self.view.bounds.height).scaledBy(x: scale, y: scale)
                    self.backdrop.alpha = 0
                    self.closeButton.alpha = 0
                    self.shareButton.alpha = 0
                } completion: { _ in
                    self.dismiss(animated: false)
                }
            } else {
                UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) {
                    moving.transform = .identity
                    self.backdrop.alpha = 1
                }
                setChrome(hidden: false)
            }
        default:
            break
        }
    }

    #if DEBUG
    /// The UI tests' reading: the page shown, how many, its zoom over its fitted size, what it shows, the backdrop.
    private var reading: String {
        let p = page
        return "index=\(index) count=\(entries.count) zoom=\(String(format: "%.2f", p?.zoom ?? 0)) shows=\(p?.shows ?? "none") "
            + "backdrop=\(String(format: "%.2f", backdrop.alpha)) chrome=\(chromeHidden ? 0 : 1)"
    }
    #endif
}

/// One picture of the viewer: loaded, in a zooming scroll view; still loading, a spinner; failed, why, and Retry.
final class ZeroKitTouchMediaPage: UIViewController, UIScrollViewDelegate {
    let entry: ZeroKitMediaEntry
    let index: Int
    private weak var chat: ZeroKitChatController?
    let scrollView = UIScrollView()
    let doubleTap = UITapGestureRecognizer()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let failure = UILabel()
    private let retry = UIButton(configuration: .glass())
    private var laidOutFor: CGSize = .zero
    /// The picture shown (nil: loading or failed), and what it shows (the UI tests' reading).
    private(set) var image: UIImage?
    private(set) var shows = "loading"
    /// The picture arrived (or failed).
    var onImage: (() -> Void)?
    /// What Share gives: the image's own data where the system reads it (full size), else the picture drawn.
    private var asset: ZeroKitRasterAsset?

    init(_ entry: ZeroKitMediaEntry, index: Int, chat: ZeroKitChatController?) {
        self.entry = entry
        self.index = index
        self.chat = chat
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var shareImage: UIImage? {
        guard let image else { return nil }
        return asset?.rawData.flatMap { UIImage(data: $0) } ?? image
    }

    var isAtFit: Bool { image == nil || scrollView.zoomScale <= scrollView.minimumZoomScale + 0.001 }
    var zoom: CGFloat { image == nil ? 1 : scrollView.zoomScale / max(scrollView.minimumZoomScale, 0.0001) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.isAccessibilityElement = false
        scrollView.accessibilityIdentifier = "media.page"
        imageView.isAccessibilityElement = true
        imageView.accessibilityIdentifier = "media.image"
        imageView.accessibilityTraits = .image
        imageView.accessibilityLabel = entry.title.isEmpty ? "Image" : entry.title
        scrollView.addSubview(imageView)
        view.addSubview(scrollView)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(doubleTapped(_:)))
        scrollView.addGestureRecognizer(doubleTap)

        spinner.hidesWhenStopped = true
        failure.font = .preferredFont(forTextStyle: .body)
        failure.textColor = .secondaryLabel
        failure.textAlignment = .center
        failure.numberOfLines = 0
        retry.configuration?.title = "Retry"
        retry.accessibilityIdentifier = "media.retry"
        retry.addTarget(self, action: #selector(retried), for: .primaryActionTriggered)
        let status = UIStackView(arrangedSubviews: [spinner, failure, retry])
        status.axis = .vertical
        status.alignment = .center
        status.spacing = 14
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            retry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            retry.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
        ])
        load()
    }

    private func load() {
        switch entry.kind {
        case .image(let source):
            show(chat?.imageState(source) { [weak self] in self?.load() })
        case .mermaid(_, let preview, _):
            if let preview { show(.ready(preview)) } else { show(.failed("Diagram not drawn yet")) }
        }
    }

    @objc private func retried() {
        guard case .image(let source) = entry.kind else { return }
        show(chat?.retryImage(source) { [weak self] in self?.load() })
    }

    private func show(_ state: ZeroKitImageStore.State?) {
        switch state {
        case .ready(let asset)?:
            self.asset = asset
            let cg = asset.cgImage
            let shown = UIImage(cgImage: cg, scale: CGFloat(cg.width) / max(1, asset.pointSize.width), orientation: .up)
            image = shown
            imageView.image = shown
            imageView.frame = CGRect(origin: .zero, size: shown.size)
            scrollView.contentSize = shown.size
            laidOutFor = .zero
            view.setNeedsLayout()
            spinner.stopAnimating()
            failure.isHidden = true
            retry.isHidden = true
            shows = "image"
        case .failed(let reason)?:
            image = nil
            spinner.stopAnimating()
            failure.text = reason
            failure.isHidden = false
            var retries = false
            if case .image = entry.kind { retries = true }
            retry.isHidden = !retries
            shows = "failed"
        case .loading?, nil:
            image = nil
            spinner.startAnimating()
            failure.isHidden = true
            retry.isHidden = true
            shows = "loading"
        }
        onImage?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let image, scrollView.bounds.size != laidOutFor, scrollView.bounds.width > 0 else { return }
        let wasAtFit = laidOutFor == .zero || isAtFit
        laidOutFor = scrollView.bounds.size
        let fit = min(laidOutFor.width / image.size.width, laidOutFor.height / image.size.height)
        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = max(fit * 4, 3)
        if wasAtFit { scrollView.zoomScale = fit }
        center()
    }

    /// The picture in the middle where it is smaller than the view.
    private func center() {
        let b = scrollView.bounds.size, c = scrollView.contentSize
        let dx = max(0, (b.width - c.width) / 2), dy = max(0, (b.height - c.height) / 2)
        let inset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        if scrollView.contentInset != inset { scrollView.contentInset = inset }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { image == nil ? nil : imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    /// In around the tap to two and a half times the fitted size; zoomed, back to it.
    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard image != nil else { return }
        if !isAtFit {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            return
        }
        let scale = min(scrollView.maximumZoomScale, scrollView.minimumZoomScale * 2.5)
        let p = g.location(in: imageView)
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        scrollView.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

/// The system's share sheet for an image (Save Image to Photos is one of its actions).
enum ZeroKitTouchShare {
    static func sheet(_ image: UIImage, from view: UIView, rect: CGRect) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = rect
        return sheet
    }

    /// The view controller to present over in `view`'s window: the top one presented.
    static func presenter(for view: UIView) -> UIViewController? {
        guard var top = view.window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

#if DEBUG
/// A reading for the UI tests, read when asked: an accessibility element of two points, not drawn, not touchable.
final class ZeroKitTouchReadingProbe: UIView {
    var read: (() -> String)?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "reading"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var accessibilityValue: String? {
        get { read?() }
        set {}
    }
}
#endif
#endif
