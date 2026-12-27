import XCTest
import AVFoundation
@testable import SideLens

final class VideoRecoveryTests: XCTestCase {
    @MainActor
    func testRotationDiscardsFramesFromPreviousDisplay() async throws {
        let receiver = DesktopReceiver()
        let landscape = try await receiver.keyframe(width: 640, height: 360)
        let portrait = try await receiver.keyframe(width: 360, height: 640)
        let rotated = expectation(description: "Portrait frame")
        receiver.surface.onError = { XCTFail($0) }
        receiver.surface.onFrame = { image in
            XCTAssertEqual(CVPixelBufferGetWidth(image), 360)
            XCTAssertEqual(CVPixelBufferGetHeight(image), 640)
            rotated.fulfill()
        }
        // Submit all three before any pending presentation can run on the main queue.
        receiver.surface.show(landscape)
        receiver.surface.flush()
        receiver.surface.show(landscape)
        receiver.surface.show(portrait)
        await fulfillment(of: [rotated], timeout: 3)
    }

    @MainActor
    func testReceiverStallRetainsFinalDesktopChange() async throws {
        for (hevc, rate) in [(false, 10_000_000), (true, 50_000_000), (true, 8_000)] {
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
        let frames = DesktopFrames(encoder: encoder, fps: 120, started: { value, _ in
            DispatchQueue.main.async { self.codec = value }
        }, failed: fail)
        defer { frames.stop() }
        // One keyframe alone exceeds the 50-byte budget in the last case.
        let capacity = bitrate == 8_000 ? 1 : 4
        for index in 0..<16 {
            let sample = try Self.makeSample(index == 15 ? 224 : UInt8(24 + index * 5))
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

    func keyframe(width: Int, height: Int) async throws -> Data {
        let sample = try Self.makeSample(128, width: width, height: height)
        let image = try XCTUnwrap(sample.imageBuffer)
        var packet: Data?
        let encoded = XCTestExpectation(description: "Keyframe")
        let encoder = VideoEncoder(fps: 60, bitrate: 4_000_000, frames: VideoWindow(), emit: { bytes in
            DispatchQueue.main.async {
                packet = bytes
                encoded.fulfill()
            }
        }, failure: { XCTFail($0) })
        XCTAssertTrue(encoder.encode(image, time: sample.presentationTimeStamp))
        defer { encoder.invalidate() }
        let result = await XCTWaiter.fulfillment(of: [encoded], timeout: 3)
        XCTAssertEqual(result, .completed)
        return try XCTUnwrap(packet)
    }

    static func makeSample(_ level: UInt8, width: Int = 640, height: Int = 360,
                           pixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, pixelFormat,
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
