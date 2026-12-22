import XCTest
import AVFoundation
@testable import SideLens

final class VideoRecoveryTests: XCTestCase {
    @MainActor
    func testReceiverStallRetainsFinalDesktopChange() async throws {
        for (hevc, rate) in [(false, 10_000_000), (true, 18_000_000), (true, 8_000)] {
            try await DesktopReceiver().check(hevc: hevc, bitrate: rate)
        }
    }
}

@MainActor
private final class DesktopReceiver {
    let flow = VideoWindow()
    let surface = VideoSurface()
    var levels = [UInt8]()
    var paused = true
    var codec: Bool?

    func check(hevc: Bool, bitrate: Int) async throws {
        let fail: (String) -> Void = { XCTFail($0) }
        surface.onError = fail
        surface.onFrame = { [weak self] image in
            guard let self else { return }
            CVPixelBufferLockBaseAddress(image, .readOnly)
            levels.append(CVPixelBufferGetBaseAddressOfPlane(image, 0)!.load(as: UInt8.self))
            CVPixelBufferUnlockBaseAddress(image, .readOnly)
            if !paused { flow.acknowledge() }
        }
        let encoder = VideoEncoder(fps: 120, bitrate: bitrate, preferHEVC: hevc, frames: flow, emit: { data in
            DispatchQueue.main.async { self.surface.show(data) }
        }, failure: fail)
        let frames = DesktopFrames(encoder: encoder, fps: 120, started: { value in
            DispatchQueue.main.async { self.codec = value }
        }, failed: fail)
        defer { frames.stop() }
        // One keyframe alone exceeds the 50-byte budget in the last case.
        let capacity = bitrate == 8_000 ? 1 : 4
        for index in 0..<16 {
            let sample = try makeSample(index == 15 ? 224 : UInt8(24 + index * 5))
            frames.queue.sync { frames.enqueue(sample) }
            if index == 0 {
                for _ in 0..<100 where levels.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                if hevc && codec == false { throw XCTSkip("Hardware HEVC unavailable") }
                XCTAssertEqual(codec, hevc)
                XCTAssertEqual(levels.count, 1)
            }
            try await Task.sleep(for: .milliseconds(12))
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(levels.count, capacity)
        paused = false
        for _ in 0..<capacity { flow.acknowledge() }
        for _ in 0..<100 where (levels.last ?? 0) < 200 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Int(try XCTUnwrap(levels.last)), 224, accuracy: 6)
    }

    private func makeSample(_ level: UInt8) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &image)
        XCTAssertEqual(status, noErr)
        let buffer = try XCTUnwrap(image)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0...1 {
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
            let length = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(base, plane == 0 ? Int32(level) : 128, length)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        var format: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil,
            imageBuffer: buffer, formatDescriptionOut: &format), noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 120),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
            formatDescription: try XCTUnwrap(format), sampleTiming: &timing, sampleBufferOut: &sample), noErr)
        return try XCTUnwrap(sample)
    }
}
