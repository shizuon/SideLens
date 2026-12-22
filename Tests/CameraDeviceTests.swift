import AVFoundation
import CoreMediaIO
import XCTest
@testable import SideLens

final class CameraDeviceTests: XCTestCase {
    func testOnlyWritableCameraStreamsAreListed() {
        let outputs = CameraSink.devices()
        XCTAssertEqual(Set(outputs.map(\.id)).count, outputs.count)
        for output in outputs {
            var key = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIOStreamPropertyDirection),
                mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
            var value: UInt32 = 1, used: UInt32 = 0
            XCTAssertEqual(CMIOObjectGetPropertyData(output.stream, &key, 0, nil, 4, &used, &value), noErr)
            XCTAssertEqual(value, 0)
        }
        if let camera = outputs.first(where: { $0.id == SideLensCamera.uid }) {
            XCTAssertEqual(outputs.first?.id, camera.id)
            XCTAssertEqual(camera.name, SideLensCamera.name)
            XCTAssertEqual(camera.width, SideLensCamera.width)
            XCTAssertEqual(camera.height, SideLensCamera.height)
            XCTAssertNotEqual(camera.stream, outputs.first { $0.id == CameraSink.obsUID }?.stream)
        }
    }

    func testPortraitPhoneFitsLandscapeCameraWithoutCrop() throws {
        let type = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let target = CameraSink.Device(id: SideLensCamera.uid, name: SideLensCamera.name, device: 0, stream: 0,
            width: 1920, height: 1080, pixelType: type, duration: CMTime(value: 1, timescale: 60))
        let converter = try CameraConversion(target)
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 720, 1280, type, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels), noErr)
        let phone = try XCTUnwrap(pixels)
        CVPixelBufferLockBaseAddress(phone, [])
        for plane in 0...1 {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(phone, plane)
            let base = CVPixelBufferGetBaseAddressOfPlane(phone, plane)!
            for y in 0..<CVPixelBufferGetHeightOfPlane(phone, plane) {
                memset(base.advanced(by: y * stride), plane == 1 ? 128 : (y < 640 ? 65 : 200), stride)
            }
        }
        CVPixelBufferUnlockBaseAddress(phone, [])
        let frame = try XCTUnwrap(converter.convert(phone))
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let luma = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        func pixel(_ x: Int, _ y: Int) -> UInt8 { luma.load(fromByteOffset: y * stride + x, as: UInt8.self) }
        XCTAssertLessThan(pixel(50, 540), 22)
        XCTAssertLessThan(pixel(1870, 540), 22)
        XCTAssertEqual(pixel(960, 30), 65, accuracy: 3)
        XCTAssertEqual(pixel(960, 1050), 200, accuracy: 3)
    }
}
