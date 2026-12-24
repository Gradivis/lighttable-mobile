import SwiftUI
import UIKit

/// The photo in a UIScrollView: native pinch and pan that never fight the SwiftUI buttons laid over it, a double tap between
/// fit and 1:1, and an optional sharp tile (a region render) drawn over the proxy at its place in the photo.
struct ZoomableImage: UIViewRepresentable {
    var image: CGImage?
    /// The sharp window and the part of the photo (0...1 units) it covers.
    var tile: (image: CGImage, rect: CGRect)?
    var photoLongEdge: Int
    var proxyEdge: Int
    var onViewport: (Viewport) -> Void
    /// A single tap, at 0...1 of the picture's width and height; nil leaves single taps alone.
    var onTap: ((CGPoint) -> Void)?
    /// HEAL-M: circles drawn on the picture (boxes in 0...1 units), zooming with it.
    var marks: [CGRect] = []
    /// The picked mark, drawn apart; a one-finger drag that starts on it goes to `onDrag` (start, now, ended) instead of panning.
    var selectedMark: CGRect?
    var onDrag: ((CGPoint, CGPoint, Bool) -> Void)?

    func makeUIView(context: Context) -> ZoomScrollView { ZoomScrollView() }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.photoLongEdge = photoLongEdge
        view.proxyEdge = proxyEdge
        view.report = onViewport
        view.onTap = onTap
        view.marks = marks
        view.selectedMark = selectedMark
        view.onDrag = onDrag
        view.show(image: image, tile: tile)
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    var report: (Viewport) -> Void = { _ in }
    var photoLongEdge = 0
    var proxyEdge = 2048
    var onTap: ((CGPoint) -> Void)? { didSet { singleTap.isEnabled = onTap != nil } }
    var marks: [CGRect] = [] { didSet { if marks != oldValue { placeMarks() } } }
    var selectedMark: CGRect? { didSet { if selectedMark != oldValue { placeMarks() } } }
    var onDrag: ((CGPoint, CGPoint, Bool) -> Void)?

    private let container = UIView()
    private let imageView = UIImageView()
    private let tileView = UIImageView()
    private let singleTap = UITapGestureRecognizer()
    private let markLayer = CAShapeLayer()
    private let selectedLayer = CAShapeLayer()
    private let spotPan = UIPanGestureRecognizer()
    private var dragFrom: CGPoint?
    private var shownImage: CGImage?
    private var shownTile: CGImage?
    private var tileRect: CGRect?
    private var laidOut: (bounds: CGSize, aspect: CGFloat)?
    private var settle: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        bouncesZoom = true
        backgroundColor = .clear
        imageView.contentMode = .scaleToFill
        tileView.contentMode = .scaleToFill
        tileView.isHidden = true
        container.addSubview(imageView)
        container.addSubview(tileView)
        markLayer.fillColor = nil
        markLayer.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
        markLayer.lineWidth = 1.5
        markLayer.shadowOpacity = 0.6
        markLayer.shadowRadius = 1
        markLayer.shadowOffset = .zero
        container.layer.addSublayer(markLayer)
        selectedLayer.fillColor = UIColor.white.withAlphaComponent(0.15).cgColor
        selectedLayer.strokeColor = UIColor.systemYellow.cgColor
        selectedLayer.lineWidth = 2.5
        container.layer.addSublayer(selectedLayer)
        addSubview(container)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        singleTap.addTarget(self, action: #selector(tapped(_:)))
        singleTap.require(toFail: doubleTap)
        singleTap.isEnabled = false
        addGestureRecognizer(singleTap)
        spotPan.maximumNumberOfTouches = 1
        spotPan.addTarget(self, action: #selector(spotPanned(_:)))
        addGestureRecognizer(spotPan)
        panGestureRecognizer.require(toFail: spotPan)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(image: CGImage?, tile: (image: CGImage, rect: CGRect)?) {
        if image !== shownImage {
            shownImage = image
            imageView.image = image.map { UIImage(cgImage: $0) }
            setNeedsLayout()
        }
        if tile?.image !== shownTile {
            shownTile = tile?.image
            tileView.image = tile.map { UIImage(cgImage: $0.image) }
        }
        tileView.isHidden = tile == nil
        tileRect = tile?.rect
        placeTile()
    }

    private func placeMarks() {
        let size = container.bounds.size
        let path = CGMutablePath()
        for mark in marks {
            path.addEllipse(in: scaled(mark, size))
        }
        markLayer.frame = container.bounds
        markLayer.path = path
        selectedLayer.frame = container.bounds
        selectedLayer.path = selectedMark.map { CGPath(ellipseIn: scaled($0, size), transform: nil) }
    }

    private func scaled(_ mark: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: mark.minX * size.width, y: mark.minY * size.height, width: mark.width * size.width, height: mark.height * size.height)
    }

    private func placeTile() {
        guard let rect = tileRect else { return }
        let size = container.bounds.size
        tileView.frame = CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let aspect = shownImage.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) } ?? 1
        if laidOut?.bounds != bounds.size || laidOut?.aspect != aspect {
            laidOut = (bounds.size, aspect)
            zoomScale = 1
            let fit = Self.fitSize(aspect: aspect, in: bounds.size)
            container.frame = CGRect(origin: .zero, size: fit)
            imageView.frame = container.bounds
            placeTile()
            placeMarks()
            contentSize = fit
            updateLimits()
            emit(moving: false)
        }
        centre()
    }

    static func fitSize(aspect: CGFloat, in box: CGSize) -> CGSize {
        guard box.width > 0, box.height > 0, aspect > 0 else { return .zero }
        return aspect > box.width / box.height ? CGSize(width: box.width, height: box.width / aspect)
                                               : CGSize(width: box.height * aspect, height: box.height)
    }

    private var fitLongPixels: CGFloat { max(container.bounds.width, container.bounds.height) * traitCollection.displayScale }

    private func updateLimits() {
        maximumZoomScale = max(ZoomMath.oneToOneZoom(photoLongEdge: photoLongEdge, fitLongPixels: fitLongPixels) * 1.5, 3)
    }

    /// Keeps a picture smaller than the view in the middle of it.
    private func centre() {
        let size = CGSize(width: container.frame.width, height: container.frame.height)
        contentInset = UIEdgeInsets(top: max((bounds.height - size.height) / 2, 0), left: max((bounds.width - size.width) / 2, 0), bottom: 0, right: 0)
    }

    // MARK: Delegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        emit(moving: true)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { emit(moving: true) }

    // MARK: Gestures

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let size = container.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let at = gesture.location(in: container)
        onTap?(CGPoint(x: at.x / size.width, y: at.y / size.height))
    }

    private func unitPoint(_ gesture: UIGestureRecognizer) -> CGPoint? {
        let size = container.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let at = gesture.location(in: container)
        return CGPoint(x: at.x / size.width, y: at.y / size.height)
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === spotPan else { return super.gestureRecognizerShouldBegin(gesture) }
        guard onDrag != nil, let mark = selectedMark, let at = unitPoint(gesture) else { return false }
        // The same finger reach as a tap's hit (HealMapping.hit), so a tiny spot can still be grabbed.
        let (rx, ry) = (max(mark.width / 2, 0.02), max(mark.height / 2, 0.02))
        let (dx, dy) = ((at.x - mark.midX) / rx, (at.y - mark.midY) / ry)
        return dx * dx + dy * dy <= 1
    }

    @objc private func spotPanned(_ gesture: UIPanGestureRecognizer) {
        guard let at = unitPoint(gesture) else { return }
        switch gesture.state {
        case .began:
            dragFrom = at
        case .changed:
            if let from = dragFrom { onDrag?(from, at, false) }
        default:
            if let from = dragFrom { onDrag?(from, at, true) }
            dragFrom = nil
        }
    }

    /// Fit to 1:1 around the tap, and back.
    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
            return
        }
        updateLimits()
        let target = min(ZoomMath.oneToOneZoom(photoLongEdge: photoLongEdge, fitLongPixels: fitLongPixels), maximumZoomScale)
        let at = gesture.location(in: container)
        let size = CGSize(width: bounds.width / target, height: bounds.height / target)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    // MARK: Reporting

    /// Every move is a draft; 0.15 s after the last one the view has settled and asks for full quality.
    private func emit(moving: Bool) {
        settle?.cancel()
        let visible = ZoomMath.visibleRect(offset: contentOffset, zoom: zoomScale, bounds: bounds.size, fitContent: container.bounds.size)
        let past = photoLongEdge > proxyEdge && ZoomMath.pastProxy(zoom: zoomScale, fitLongPixels: fitLongPixels, proxyEdge: proxyEdge)
        let send = { [weak self] (moving: Bool) in
            DispatchQueue.main.async { self?.report(Viewport(visible: visible, pastProxy: past, moving: moving)) }
        }
        send(moving)
        guard moving else { return }
        let work = DispatchWorkItem { send(false) }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { settle?.cancel() }
    }
}
