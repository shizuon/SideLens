import AVFoundation
import Foundation

/// An independent AVFoundation client reads the selected virtual camera. It retains
/// sample counts and three luma measurements, never images or sound.
@main final class CameraReader: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private var received = 0
    private var matched = 0

    static func main() throws {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            print("Grant the test host camera access to verify camera output.")
            exit(2)
        }
        let uid = CommandLine.arguments[1]
        let choices = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
        guard let camera = choices.devices.first(where: { $0.uniqueID == uid })
        else { print("Selected virtual camera unavailable"); exit(3) }
        let input = try AVCaptureDeviceInput(device: camera)
        let session = AVCaptureSession()
        let client = CameraReader()
        let queue = DispatchQueue(label: "SideLens.readback")
        let video = AVCaptureVideoDataOutput()
        session.addInput(input)
        guard session.canAddOutput(video) else { print("No AVFoundation camera output"); exit(4) }
        session.addOutput(video)
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        video.setSampleBufferDelegate(client, queue: queue)
        session.startRunning()
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline && queue.sync(execute: { client.matched < 20 }) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        session.stopRunning()
        queue.sync { print("AVFoundation received \(client.received), matched \(client.matched)") }
        if client.matched < 20 { exit(5) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixel = sampleBuffer.imageBuffer, CVPixelBufferGetPlaneCount(pixel) == 2 else { return }
        received += 1
        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(pixel, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixel, 0)
        let height = CVPixelBufferGetHeight(pixel)
        let width = CVPixelBufferGetWidth(pixel)
        let probes = [60, 340, 640].map { row in
            Int(base.load(fromByteOffset: (row * height / 720) * stride + width / 2, as: UInt8.self))
        }
        if received == 1 { print("Consumer size", width, height, "luma", probes) }
        if zip(probes, [45, 115, 190]).allSatisfy({ abs($0 - $1) <= 9 }) { matched += 1 }
    }
}
