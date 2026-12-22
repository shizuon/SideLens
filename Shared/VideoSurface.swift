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
            try decoder.decode(data) { [weak self, weak decoder] result in
                DispatchQueue.main.async {
                    guard let self, self.decoder === decoder else { return }
                    switch result {
                    case .success(let pixel):
                        self.present(pixel)
                    case .failure(let error): self.onError(error.localizedDescription)
                    }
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

private final class PixelRenderer {
    private let context: CIContext
    private let commands: MTLCommandQueue
    let gpu = MTLCreateSystemDefaultDevice()!
    private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    init() {
        commands = gpu.makeCommandQueue()!
        context = CIContext(mtlCommandQueue: commands, options: [.cacheIntermediates: false])
    }

    func draw(_ image: CVPixelBuffer?, to drawable: CAMetalDrawable, fill: Bool, onPresented: (() -> Void)? = nil) {
        guard let command = commands.makeCommandBuffer() else { return }
        let bounds = CGRect(x: 0, y: 0, width: drawable.texture.width, height: drawable.texture.height)
        var canvas = CIImage(color: .black).cropped(to: bounds)
        if let image {
            let source = CIImage(cvPixelBuffer: image)
            let sx = bounds.width / source.extent.width
            let sy = bounds.height / source.extent.height
            // Absorb HiDPI alignment. Only the local camera can crop to fill.
            let aligned = abs(bounds.width - source.extent.width) <= 3 &&
                          abs(bounds.height - source.extent.height) <= 3
            let ratio = fill ? max(sx, sy) : min(sx, sy)
            let x = aligned ? sx : ratio
            let y = aligned ? sy : ratio
            let dx = (bounds.width - source.extent.width * x) / 2
            let dy = (bounds.height - source.extent.height * y) / 2
            let transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: x, y: y)
            canvas = source.transformed(by: transform).composited(over: canvas)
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
    }

    required init?(coder: NSCoder) { fatalError("PixelView requires a Metal device") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        panel.panelRate = window?.windowScene?.screen.maximumFramesPerSecond ?? 0
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: (bounds.width * contentScaleFactor).rounded(),
                          height: (bounds.height * contentScaleFactor).rounded())
        guard size.width > 0, size.height > 0 else { return }
        metal.drawableSize = size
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
