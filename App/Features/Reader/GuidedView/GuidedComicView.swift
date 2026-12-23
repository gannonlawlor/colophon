import SwiftUI
import UIKit

/// Shows Guided View's current stop: the page image under a moving camera, with everything
/// around the panel dimmed.
struct GuidedComicView: UIViewRepresentable {
    enum Action { case forward, backward, controls }

    let frame: GuidedViewModel.Frame
    let pageCount: Int
    let rightToLeft: Bool
    let background: UIColor
    let onAction: (Action) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> GuidedComicUIView {
        let view = GuidedComicUIView()
        view.accessibilityIdentifier = "reader.guided"
        return view
    }

    func updateUIView(_ view: GuidedComicUIView, context: Context) {
        view.onAction = onAction
        view.rightToLeft = rightToLeft
        view.reduceMotion = reduceMotion
        view.pageColor = background
        view.pageCount = pageCount
        view.show(frame)
    }
}

final class GuidedComicUIView: UIView {
    var onAction: (GuidedComicView.Action) -> Void = { _ in }
    var rightToLeft = false
    var reduceMotion = false
    var pageCount = 0
    var pageColor: UIColor = .black {
        didSet {
            backgroundColor = pageColor
            surround.fillColor = pageColor.cgColor
        }
    }

    private(set) var shown: GuidedViewModel.Frame?
    private(set) var camera = GuidedCamera()
    /// The reader pinched or dragged away from the panel; the next tap returns to it.
    private(set) var isLookingAround = false

    private var page = UIImageView()
    /// Covers the page except for the panel; a child of the page's layer, in its coordinates.
    private let surround = CAShapeLayer()
    private var pinchStart = GuidedCamera()
    private var laidOutSize = CGSize.zero
    private var laidOutInsets = UIEdgeInsets.zero

    static let moveDuration: TimeInterval = 0.42
    /// Not quite opaque: a panel's box may miss a balloon that sticks out of it.
    private static let surroundOpacity: Float = 0.86

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        surround.fillRule = .evenOdd
        surround.opacity = 0
        addSubview(page)
        configure(page)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 2
        pan.delegate = self
        addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        isAccessibilityElement = true
        accessibilityTraits = [.image, .adjustable]
        accessibilityLabel = "Comic Page"
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Show or Hide Controls") { [weak self] _ in self?.onAction(.controls); return true },
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure(_ view: UIImageView) {
        view.contentMode = .scaleToFill
        view.layer.minificationFilter = .trilinear
        view.layer.addSublayer(surround)
    }

    // MARK: Showing a stop

    func show(_ frame: GuidedViewModel.Frame) {
        guard frame != shown else { return }
        let old = shown
        shown = frame
        isLookingAround = false
        if old?.page != frame.page || old?.image !== frame.image {
            turnPage(to: frame, from: old)
        } else if reduceMotion {
            // The camera's glide is the motion to avoid: fade between the two views instead.
            UIView.transition(with: self, duration: 0.25, options: .transitionCrossDissolve) { self.applyCamera(animated: false) }
        } else {
            applyCamera(animated: true)
        }
        describe()
    }

    private func turnPage(to frame: GuidedViewModel.Frame, from old: GuidedViewModel.Frame?) {
        let leaving = page
        // The surround moves on to the new page; the old one leaves with a copy.
        if old != nil {
            let copy = CAShapeLayer()
            copy.path = surround.path; copy.fillColor = surround.fillColor
            copy.fillRule = surround.fillRule; copy.opacity = surround.opacity
            leaving.layer.addSublayer(copy)
        }
        surround.removeFromSuperlayer()
        surround.removeAllAnimations()
        page = UIImageView(image: frame.image.map { UIImage(cgImage: $0) })
        configure(page)
        addSubview(page)
        applyCamera(animated: false)
        guard let old, window != nil else { leaving.removeFromSuperview(); return }
        let forward = frame.page > old.page
        let shift: CGFloat = reduceMotion ? 0 : (forward != rightToLeft ? 48 : -48)
        let arriving = page
        let home = arriving.center
        arriving.alpha = 0
        arriving.center.x = home.x + shift
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            arriving.alpha = 1
            arriving.center = home
            leaving.alpha = 0
            leaving.center.x -= shift
        } completion: { _ in
            leaving.removeFromSuperview()
        }
    }

    // MARK: Camera

    private var viewport: CGRect { bounds.inset(by: safeAreaInsets) }

    private var imageSize: CGSize {
        guard let image = shown?.image else { return .zero }
        return CGSize(width: image.width, height: image.height)
    }

    private var fitted: CGSize { GuidedCamera.fittedSize(image: imageSize, viewport: viewport.size) }

    private var framing: GuidedCamera {
        guard let shown else { return GuidedCamera() }
        return .framing(shown.step, image: imageSize, viewport: viewport.size, displayScale: traitCollection.displayScale)
    }

    private var maximumScale: CGFloat { max(5, framing.scale * 2.5) }

    /// Points the camera at the current stop.
    private func applyCamera(animated: Bool) {
        camera = framing
        let hole: CGRect = if case .panel(let panel)? = shown?.step {
            panel.insetBy(dx: -GuidedCamera.margin / 4, dy: -GuidedCamera.margin / 4)
        } else {
            CGRect(x: -0.5, y: -0.5, width: 2, height: 2)
        }
        if animated {
            UIView.animate(withDuration: Self.moveDuration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) {
                self.placePage()
            }
        } else {
            placePage()
        }
        moveSurround(to: hole, opacity: Self.surroundOpacity, animated: animated)
    }

    private func placePage() {
        let size = fitted
        page.bounds = CGRect(origin: .zero, size: size)
        page.transform = CGAffineTransform(scaleX: camera.scale, y: camera.scale)
        page.center = CGPoint(
            x: viewport.midX + (0.5 - camera.center.x) * size.width * camera.scale,
            y: viewport.midY + (0.5 - camera.center.y) * size.height * camera.scale
        )
    }

    private func moveSurround(to hole: CGRect, opacity: Float, animated: Bool) {
        let size = fitted
        let path = CGMutablePath()
        // Far beyond the page: the camera may show the background around it.
        path.addRect(CGRect(x: -4 * size.width, y: -4 * size.height, width: 9 * size.width, height: 9 * size.height))
        path.addRect(CGRect(x: hole.minX * size.width, y: hole.minY * size.height, width: hole.width * size.width, height: hole.height * size.height))
        let current = surround.presentation() ?? surround
        let oldPath = current.path, oldOpacity = current.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surround.path = path
        surround.opacity = opacity
        CATransaction.commit()
        surround.removeAllAnimations()
        guard animated else { return }
        for (key, from) in [("path", oldPath as Any?), ("opacity", oldOpacity as Any?)] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.duration = Self.moveDuration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            surround.add(animation, forKey: key)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize || safeAreaInsets != laidOutInsets else { return }
        laidOutSize = bounds.size
        laidOutInsets = safeAreaInsets
        isLookingAround = false
        applyCamera(animated: false)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    // MARK: Touch

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        if isLookingAround { return lookBack() }
        let x = tap.location(in: self).x / max(1, bounds.width)
        // The same zones as in the page view: the outer 30% turn, the middle shows the controls.
        if x < 0.3 { onAction(rightToLeft ? .forward : .backward) }
        else if x > 0.7 { onAction(rightToLeft ? .backward : .forward) }
        else { onAction(.controls) }
    }

    /// Returns to the panel after looking around.
    private func lookBack() {
        isLookingAround = false
        applyCamera(animated: !reduceMotion)
    }

    private func lookAround() {
        guard !isLookingAround else { return }
        isLookingAround = true
        // The rest of the page is what the reader wants to see now.
        surround.removeAllAnimations()
        surround.opacity = 0
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: self)
        if isLookingAround {
            let size = fitted
            guard size.width > 0, pan.state == .changed else { return }
            camera.center.x -= move.x / (size.width * camera.scale)
            camera.center.y -= move.y / (size.height * camera.scale)
            camera = camera.clamped(maximumScale: maximumScale)
            placePage()
            pan.setTranslation(.zero, in: self)
        } else if pan.state == .ended, pan.numberOfTouches <= 1 {
            let reach = move.x + 0.15 * pan.velocity(in: self).x
            guard abs(reach) > 60, abs(move.x) > abs(move.y) else { return }
            onAction((reach < 0) != rightToLeft ? .forward : .backward)
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            lookAround()
            pinchStart = camera
        case .changed:
            let at = pinch.location(in: self)
            let anchor = CGPoint(x: at.x - viewport.midX, y: at.y - viewport.midY)
            camera = camera.zoomed(by: pinchStart.scale * pinch.scale / camera.scale, around: anchor, fitted: fitted, maximumScale: maximumScale)
            placePage()
        default:
            break
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder() }
    }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(title: "Next Panel", action: #selector(keyPressed), input: rightToLeft ? UIKeyCommand.inputLeftArrow : UIKeyCommand.inputRightArrow, propertyList: "f"),
            UIKeyCommand(title: "Next Panel", action: #selector(keyPressed), input: " ", propertyList: "f"),
            UIKeyCommand(title: "Previous Panel", action: #selector(keyPressed), input: rightToLeft ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow, propertyList: "b"),
            UIKeyCommand(title: "Previous Panel", action: #selector(keyPressed), input: " ", modifierFlags: .shift, propertyList: "b"),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func keyPressed(_ command: UIKeyCommand) {
        onAction(command.propertyList as? String == "b" ? .backward : .forward)
    }

    // MARK: Accessibility

    private func describe() {
        guard let shown else { return }
        let page = "Page \(shown.page + 1) of \(pageCount)"
        accessibilityValue = [shown.image == nil ? "This page can’t be shown" : nil, shown.panelCaption, page].compactMap(\.self).joined(separator: ", ")
    }

    override func accessibilityIncrement() { onAction(.forward) }
    override func accessibilityDecrement() { onAction(.backward) }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .left: onAction(rightToLeft ? .backward : .forward)
        case .right: onAction(rightToLeft ? .forward : .backward)
        case .next: onAction(.forward)
        case .previous: onAction(.backward)
        default: return false
        }
        return true
    }
}

extension GuidedComicUIView: UIGestureRecognizerDelegate {
    /// Pinching and dragging go together while looking around.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other.view === self
    }
}
