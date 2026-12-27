import SwiftUI
import MetalKit
import CoreImage

/// Preview and virtual camera share the same decoded IOSurface.
@MainActor
final class VideoSurface {
    private var decoder = VideoDecoder()
    private weak var view: PixelView?
    private(set) var image: CVPixelBuffer?
    var onFrame: (CVPixelBuffer) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    #if os(iOS)
    var onPresented: (() -> Void)?
    var pictureSource: UIView? { view }
    var inline = true {
        didSet { if inline && !oldValue { view?.present(image) } }
    }
    #endif

    func attach(_ view: PixelView) {
        self.view = view
        #if os(iOS)
        view.onPresented = onPresented
        #endif
        view.present(image)
    }

    func present(_ pixel: CVPixelBuffer) {
        image = pixel
        #if os(iOS)
        if inline { view?.present(pixel) }
        #else
        view?.present(pixel)
        #endif
        onFrame(pixel)
    }

    func show(_ data: Data) {
        do {
            try decoder.decode(data) { [weak self] result in
                switch result {
                case .success(let pixel): self?.present(pixel)
                case .failure(let error): self?.onError(error.localizedDescription)
                }
            }
        } catch { onError(error.localizedDescription) }
    }

    func flush() {
        decoder = VideoDecoder()
        image = nil
        view?.present(nil)
    }
}

enum PixelPlacement {
    struct Layout: Equatable {
        let transform: CGAffineTransform
        let exact: Bool
    }

    static func fit(source: CGSize, in bounds: CGSize, fill: Bool) -> Layout {
        guard source.width > 0, source.height > 0, bounds.width > 0, bounds.height > 0 else {
            return Layout(transform: .identity, exact: false)
        }
        // Keep 1:1 pixel alignment when the source matches or is slightly smaller
        // due to HiDPI even-point rounding (e.g. 2796x1288 inside 2796x1290).
        if !fill,
           source.width <= bounds.width, source.height <= bounds.height,
           bounds.width - source.width <= 3, bounds.height - source.height <= 3 {
            let dx = ((bounds.width - source.width) / 2).rounded(.down)
            let dy = ((bounds.height - source.height) / 2).rounded(.down)
            return Layout(transform: CGAffineTransform(translationX: dx, y: dy), exact: true)
        }
        let sx = bounds.width / source.width
        let sy = bounds.height / source.height
        let ratio = fill ? max(sx, sy) : min(sx, sy)
        let dx = ((bounds.width - source.width * ratio) / 2).rounded(.toNearestOrAwayFromZero)
        let dy = ((bounds.height - source.height * ratio) / 2).rounded(.toNearestOrAwayFromZero)
        return Layout(transform: CGAffineTransform(translationX: dx, y: dy).scaledBy(x: ratio, y: ratio), exact: false)
    }
}

private final class PixelRenderer {
    private let context: CIContext
    private let commands: MTLCommandQueue
    let gpu = MTLCreateSystemDefaultDevice()!
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    init() {
        commands = gpu.makeCommandQueue()!
        context = CIContext(mtlCommandQueue: commands, options: [
            .cacheIntermediates: false,
            .highQualityDownsample: true
        ])
    }

    func draw(_ image: CVPixelBuffer?, to drawable: CAMetalDrawable, fill: Bool, onPresented: (() -> Void)? = nil) {
        guard let command = commands.makeCommandBuffer() else { return }
        let bounds = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        if let image {
            let source = CIImage(cvPixelBuffer: image)
            let placement = PixelPlacement.fit(source: source.extent.size, in: bounds.size, fill: fill)
            let rendered = (placement.exact ? source.samplingNearest() : source).transformed(by: placement.transform)
            canvas = rendered.composited(over: canvas)
            #if !targetEnvironment(simulator)
            if let onPresented {
                drawable.addPresentedHandler { result in
                    if result.presentedTime > 0 { onPresented() }
                }
            }
            #endif
        }
        context.render(canvas, to: drawable.texture, commandBuffer: command, bounds: bounds, colorSpace: rgb)
        command.present(drawable)
        command.commit()
    }
}

#if os(macOS)
final class PixelView: MTKView {
    private var image: CVPixelBuffer?
    private let renderer = PixelRenderer()

    init() {
        super.init(frame: .zero, device: renderer.gpu)
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
    }

    required init(coder: NSCoder) { fatalError("PixelView requires a Metal device") }

    func present(_ pixel: CVPixelBuffer?) {
        image = pixel
        needsDisplay = true
    }

    override func draw(_ rect: CGRect) {
        if let drawable = currentDrawable { renderer.draw(image, to: drawable, fill: false) }
    }
}

struct VideoPreview: NSViewRepresentable {
    let surface: VideoSurface
    func makeNSView(context: Context) -> PixelView {
        let view = PixelView()
        surface.attach(view)
        return view
    }
    func updateNSView(_ view: PixelView, context: Context) {}
}
#else
// Waiting for the next drawable must never hold up TCP receipts or the
// microphone. At most one current and one replacement frame await the GPU.
private final class VideoPresenter {
    let renderer = PixelRenderer()
    private let queue = DispatchQueue(label: "SideLens.present", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: (image: CVPixelBuffer?, fill: Bool, report: (() -> Void)?)?

    func submit(_ image: CVPixelBuffer?, to layer: CAMetalLayer, fill: Bool, report: (() -> Void)?) {
        lock.lock()
        let alreadyQueued = pending != nil
        pending = (image, fill, report)
        lock.unlock()
        guard !alreadyQueued else { return }
        queue.async { [weak self, weak layer] in
            guard let self, let layer else { return }
            self.lock.lock()
            let latest = self.pending
            self.pending = nil
            self.lock.unlock()
            guard let latest, let drawable = layer.nextDrawable() else { return }
            self.renderer.draw(latest.image, to: drawable, fill: latest.fill, onPresented: latest.report)
        }
    }
}

final class PixelView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let presenter = VideoPresenter()
    private let panel = PanelRateHold.forVideoView()
    private var current: CVPixelBuffer?
    var onPresented: (() -> Void)?
    var fill = false { didSet { if fill != oldValue { render() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        metal.device = presenter.renderer.gpu
        metal.pixelFormat = .bgra8Unorm
        metal.framebufferOnly = false
        metal.maximumDrawableCount = 3
        metal.presentsWithTransaction = false
        metal.isOpaque = true
        updateScale()
        registerForTraitChanges([UITraitDisplayScale.self]) { (self: Self, _) in
            self.updateScale()
            self.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("PixelView requires a Metal device") }

    // A UIView backed by CAMetalLayer without draw(_:) defaults to 1x scale on iOS.
    private func updateScale() {
        let scale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        guard scale > 0 else { return }
        if contentScaleFactor != scale { contentScaleFactor = scale }
        if metal.contentsScale != scale { metal.contentsScale = scale }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateScale()
        panel.panelRate = window?.windowScene?.screen.maximumFramesPerSecond ?? 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateScale()
        let size = CGSize(width: (bounds.width * contentScaleFactor).rounded(),
                          height: (bounds.height * contentScaleFactor).rounded())
        guard size.width > 0, size.height > 0 else { return }
        if metal.drawableSize != size { metal.drawableSize = size }
        render()
    }

    func present(_ pixel: CVPixelBuffer?) {
        current = pixel
        if pixel != nil { panel.noteFrame() }
        render(report: onPresented)
    }

    private func render(report: (() -> Void)? = nil) {
        guard let window, window.windowScene?.activationState != .background, !bounds.isEmpty else { return }
        presenter.submit(current, to: metal, fill: fill, report: report)
    }
}

struct VideoPreview: UIViewRepresentable {
    let surface: VideoSurface
    var fill = false
    func makeUIView(context: Context) -> PixelView {
        let view = PixelView(frame: .zero)
        view.fill = fill
        surface.attach(view)
        return view
    }
    func updateUIView(_ view: PixelView, context: Context) { view.fill = fill }
}
#endif
