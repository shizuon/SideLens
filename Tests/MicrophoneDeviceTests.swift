import CoreAudio
import XCTest
@testable import SideLens

final class MicrophoneDeviceTests: XCTestCase {
    func testOnlySupportedRatesAreOfferedForEachDevice() {
        let usb = AudioValueRange(mMinimum: 44100, mMaximum: 44100)
        let studio = AudioValueRange(mMinimum: 48000, mMaximum: 48000)
        let high = AudioValueRange(mMinimum: 96000, mMaximum: 96000)
        XCTAssertEqual(MicrophoneOutput.Rates(current: 44100, ranges: [usb]).choices, [44100])
        XCTAssertEqual(MicrophoneOutput.Rates(current: 48000, ranges: [studio]).choices, [48000])
        let pair = MicrophoneOutput.Rates(current: 44100, ranges: [studio, usb, usb])
        XCTAssertEqual(pair.current, 44100)
        XCTAssertEqual(pair.choices, [44100, 48000])
        XCTAssertEqual(MicrophoneOutput.Rates(current: 96000, ranges: [studio, high]).choices, [48000, 96000])
        let range = AudioValueRange(mMinimum: 44100, mMaximum: 48000)
        XCTAssertEqual(MicrophoneOutput.Rates(current: 45000, ranges: [range]).choices, [44100, 45000, 48000])
        XCTAssertEqual(MicrophoneOutput.Rates(current: 32000, ranges: []).choices, [32000])
    }

    func testLimiterCatchesPeaksAndReleasesAcrossPackets() {
        let buffer = SoundBuffer()
        var block = [Int16](repeating: 2048, count: 960)
        func process(_ gain: Float, limiter: Bool = true) -> [Float] {
            buffer.append(block.withUnsafeBytes { Data($0) }, gain: gain, limiter: limiter)
            var rendered = [Float](repeating: 0, count: block.count)
            buffer.render(&rendered, frames: block.count, channels: 1)
            return rendered
        }
        block[958] = .max
        block[959] = .min
        let output = process(4)
        XCTAssertEqual(output[0], 0.25)
        XCTAssertEqual(output[958], Sound.ceiling, accuracy: 0.00001)
        XCTAssertEqual(output[959], -Sound.ceiling, accuracy: 0.00001)
        block[958] = 2048
        block[959] = 2048
        let release = process(4)
        XCTAssertLessThan(release[0], release[959])
        XCTAssertLessThan(release[959], 0.25)
        for _ in 0..<15 { _ = process(4) }
        XCTAssertEqual(process(4)[0], 0.25, accuracy: 0.001)
        XCTAssertEqual(process(15, limiter: false)[0], 0.9375)
        XCTAssertEqual(process(15)[0], Sound.ceiling, accuracy: 0.00001)
        XCTAssertEqual(process(0, limiter: false), [Float](repeating: 0, count: block.count))
    }

    func testUSBInputDoesNotOpenAsVirtualOutput() {
        XCTAssertThrowsError(try MicrophoneOutput(uid: MicrophoneOutput.usbRouteID))
        let phones = allDevices().filter { device in
            transport(of: device) == kAudioDeviceTransportTypeUSB &&
                uid(of: device)?.hasPrefix("AppleUSBAudioEngine:Apple Inc.:iPhone") == true &&
                channels(of: device, input: true) > 0 && channels(of: device, input: false) == 0
        }
        XCTAssertEqual(MicrophoneOutput.hasUSBPhoneInput(), !phones.isEmpty)
        XCTAssertTrue(Set(phones).isDisjoint(with: MicrophoneOutput.devices().map(\.objectID)))
    }

    func testMonoAndMultichannelAtDeviceRate() {
        let samples = SoundBuffer()
        let pattern = (0..<960).map { Int16($0 * 16) }
        samples.append(pattern.withUnsafeBytes { Data($0) }, gain: 1)
        var mono = [Float](repeating: -1, count: 4)
        samples.render(&mono, frames: 4, channels: 1, sampleRate: 96_000)
        XCTAssertEqual(mono, [0, 8, 16, 24].map { Float($0) / 32768 })
        var quad = [Float](repeating: -1, count: 8)
        samples.render(&quad, frames: 2, channels: 4, sampleRate: 24_000)
        XCTAssertEqual(quad, [32, 32, 0, 0, 64, 64, 0, 0].map { Float($0) / 32768 })
    }

    func testEnumeratedDevicesAreVirtualLoopbacks() {
        let devices = MicrophoneOutput.devices()
        XCTAssertEqual(Set(devices.map(\.id)).count, devices.count)
        for device in devices {
            XCTAssertFalse(device.id.isEmpty)
            XCTAssertFalse(device.name.isEmpty)
            XCTAssertEqual(device.id, uid(of: device.objectID))
            XCTAssertEqual(transport(of: device.objectID), kAudioDeviceTransportTypeVirtual)
            XCTAssertGreaterThanOrEqual(channels(of: device.objectID, input: true), 1)
            XCTAssertGreaterThanOrEqual(channels(of: device.objectID, input: false), 1)
        }
        if let sideLens = devices.first(where: { $0.id == MicrophoneOutput.uid }) {
            XCTAssertEqual(sideLens.name, MicrophoneOutput.name)
            XCTAssertEqual(devices.first?.id, MicrophoneOutput.uid)
        }
    }

    func testHardwareAndAggregateDevicesAreExcluded() {
        let listed = Set(MicrophoneOutput.devices().map(\.objectID))
        for objectID in allDevices() {
            let kind = transport(of: objectID)
            if kind != kAudioDeviceTransportTypeVirtual {
                XCTAssertFalse(listed.contains(objectID), "non-virtual device listed")
            }
            if channels(of: objectID, input: true) == 0 || channels(of: objectID, input: false) == 0 {
                XCTAssertFalse(listed.contains(objectID), "device without loopback output listed")
            }
        }
    }

    func testUnknownAndHardwareUIDsFailWithoutUsingDefaults() {
        XCTAssertThrowsError(try MicrophoneOutput(uid: "SideLens-missing-loopback-uid"))
        if let hardware = allDevices().first(where: {
            transport(of: $0) != kAudioDeviceTransportTypeVirtual && channels(of: $0, input: false) >= 2
        }), let hardwareUID = uid(of: hardware) {
            XCTAssertThrowsError(try MicrophoneOutput(uid: hardwareUID))
        }
    }

    private func allDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / 4)
        var used = size
        let status = devices.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &used, $0.baseAddress!)
        }
        return status == noErr ? devices : []
    }

    private func uid(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private func transport(of device: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0.baseAddress!)
        }
        return value
    }

    private func channels(of device: AudioDeviceID, input: Bool) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        var used = size
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &used, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
