import AudioToolbox
import CoreAudio
import Foundation
import os

/// Mono signed 16-bit PCM at 48 kHz. Retain at most 100 ms and prime with 20 ms.
final class SoundBuffer {
    private struct Ring {
        var data = [Float](repeating: 0, count: 4800)
        var head = 0
        var count = 0
        var primed = false
        var fraction = 0.0
        var attenuation: Float = 1

        // Catch each peak immediately, then ease back to unity over subsequent buffers.
        static let release: Float = 1 - exp(-1 / (0.05 * Float(Sound.rate)))
        mutating func limit(_ sample: Float) -> Float {
            if abs(sample) * attenuation > Sound.ceiling {
                attenuation = Sound.ceiling / abs(sample)
            }
            let output = sample * attenuation
            attenuation += (1 - attenuation) * Self.release
            return output
        }
    }
    private let ring = OSAllocatedUnfairLock(initialState: Ring())

    @discardableResult
    func append(_ pcm: Data, gain: Float, limiter: Bool = true) -> Double {
        var peak: Float = 0
        pcm.withUnsafeBytes { raw in
            let input = raw.bindMemory(to: Int16.self)
            ring.withLockUnchecked { r in
                if !limiter || gain == 0 { r.attenuation = 1 }
                var position = (r.head + r.count) % r.data.count
                for value in input {
                    let amplified = Float(value) * gain / 32768
                    let sample = limiter ? r.limit(amplified) : amplified
                    r.data[position] = sample
                    peak = max(peak, abs(sample))
                    position = (position + 1) % r.data.count
                }
                if r.count + input.count >= r.data.count {
                    r.head = position
                    r.fraction = 0
                    r.count = r.data.count
                } else { r.count += input.count }
            }
        }
        return min(1, Double(sqrt(peak)))
    }

    func render(_ output: UnsafeMutablePointer<Float>, frames: Int, channels: Int = 2, sampleRate: Double = Sound.rate) {
        output.update(repeating: 0, count: frames * channels)
        let step = Sound.rate / sampleRate
        _ = ring.withLockIfAvailableUnchecked { r in
            if !r.primed { r.primed = r.count >= 960 }
            guard r.primed else { return }
            for index in 0..<frames {
                guard r.count > 0 else {
                    r.primed = false
                    r.fraction = 0
                    break
                }
                var value = r.data[r.head]
                if r.fraction > 0 && r.count > 1 {
                    let next = r.data[(r.head + 1) % r.data.count]
                    value += (next - value) * Float(r.fraction)
                }
                output[index * channels] = value
                if channels > 1 { output[index * channels + 1] = value }
                r.fraction += step
                let consumed = min(r.count, Int(r.fraction))
                r.head = (r.head + consumed) % r.data.count
                r.count -= consumed
                r.fraction -= Double(consumed)
            }
        }
    }
}

final class MicrophoneOutput {
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let objectID: AudioDeviceID
    }

    static let name = "SideLens Mic 2ch"
    static let uid = "SideLensMic2ch_UID"
    static let usbRouteID = "local.sidelens.iphone.usb"
    let destination: Device
    let samples = SoundBuffer()
    private let unit: AudioUnit
    private let renderer: OutputRenderer

    static func devices() -> [Device] {
        allDevices().compactMap(candidate)
            .sorted { lhs, rhs in
                if lhs.id == uid || rhs.id == uid { return rhs.id != uid }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    // Audio MIDI Setup exposes the iPhone as an input-only Apple USB device.
    // Audio reaches that input on the phone. Never open it as a Mac output.
    static func hasUSBPhoneInput() -> Bool { !usbPhoneInputs().isEmpty }

    static func usbPhoneInputs() -> [AudioDeviceID] {
        allDevices().filter { id in
            var transport: UInt32 = 0, alive: UInt32 = 0
            return read(id, kAudioDevicePropertyTransportType, &transport)
                && transport == kAudioDeviceTransportTypeUSB
                && read(id, kAudioDevicePropertyDeviceIsAlive, &alive) && alive != 0
                && string(id, kAudioObjectPropertyManufacturer)?.contains("Apple") == true
                && string(id, kAudioDevicePropertyModelUID)?.contains("iPhone") == true
                && channels(id, input: true) > 0 && channels(id, input: false) == 0
        }
    }

    static func sampleRate(_ device: AudioDeviceID) -> Int? {
        var value: Float64 = 0
        guard read(device, kAudioDevicePropertyNominalSampleRate, &value), value > 0 else { return nil }
        return Int(value.rounded())
    }

    struct Rates: Equatable {
        let current: Int
        let choices: [Int]

        init(current: Int, ranges: [AudioValueRange]) {
            self.current = current
            var values: Set<Int> = [current]
            for range in ranges {
                if range.mMinimum == range.mMaximum {
                    values.insert(Int(range.mMinimum.rounded()))
                } else {
                    // Continuous ranges have no discrete menu. Offer the standard clocks in that range.
                    let clocks = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000,
                                  88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000]
                    for hz in clocks where (range.mMinimum...range.mMaximum).contains(Double(hz)) {
                        values.insert(hz)
                    }
                }
            }
            choices = values.sorted()
        }
    }

    static func rates(_ device: AudioDeviceID) -> Rates? {
        guard let current = sampleRate(device) else { return nil }
        var nominal = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var writable: DarwinBoolean = false
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var bytes: UInt32 = 0
        guard AudioObjectIsPropertySettable(device, &nominal, &writable) == noErr, writable.boolValue,
              AudioObjectGetPropertyDataSize(device, &address, 0, nil, &bytes) == noErr, bytes > 0 else {
            return Rates(current: current, ranges: [])
        }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(bytes) / MemoryLayout<AudioValueRange>.stride)
        let status = ranges.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(device, &address, 0, nil, &bytes, $0.baseAddress!)
        }
        if status != noErr { return Rates(current: current, ranges: []) }
        return Rates(current: current, ranges: Array(ranges.prefix(Int(bytes) / MemoryLayout<AudioValueRange>.stride)))
    }

    @MainActor
    static func selectRate(_ rate: Int, on device: AudioDeviceID) async throws {
        if sampleRate(device) == rate { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard rates(device)?.choices.contains(rate) == true else {
            throw Feedback(String(localized: "设备不支持这个采样率"))
        }
        var running: UInt32 = 0
        guard read(device, kAudioDevicePropertyDeviceIsRunningSomewhere, &running), running == 0 else {
            throw Feedback(String(localized: "设备正被使用，请停止收音后再切换采样率"))
        }
        var value = Double(rate)
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
        guard status == noErr else { throw Feedback(String(localized: "采样率切换失败 (\(status))")) }
        for _ in 0..<30 {
            if sampleRate(device) == rate { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Feedback(String(localized: "设备没有切换到所选采样率"))
    }

    init(uid: String) throws {
        guard let selected = Self.devices().first(where: { $0.id == uid }) else {
            throw Feedback(String(localized: "所选虚拟麦克风未连接，请刷新设备"))
        }
        destination = selected
        var device = selected.objectID
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        var audioUnit: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &desc),
              AudioComponentInstanceNew(component, &audioUnit) == noErr, let audioUnit else {
            throw Feedback(String(localized: "无法启动系统音频输出"))
        }
        unit = audioUnit
        do {
            // Bind the HAL unit to the chosen loopback device before starting it.
            // Never play microphone samples through a default speaker or change defaults.
            try Self.set(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, &device)
            var bound: AudioDeviceID = 0
            try Self.get(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, &bound)
            guard bound == device else { throw Feedback(String(localized: "无法绑定到指定的音频设备")) }
            var hardware = AudioStreamBasicDescription()
            try Self.get(audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, &hardware)
            let channels = hardware.mChannelsPerFrame
            guard channels > 0, hardware.mSampleRate > 0 else { throw Feedback(String(localized: "虚拟麦克风格式不可用")) }
            renderer = OutputRenderer(samples: samples, channels: Int(channels), rate: hardware.mSampleRate)
            var format = AudioStreamBasicDescription(mSampleRate: hardware.mSampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
                mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
            try Self.set(audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, &format)
            var callback = AURenderCallbackStruct(inputProc: { ref, _, _, _, frameCount, ioData in
                let renderer = Unmanaged<OutputRenderer>.fromOpaque(ref).takeUnretainedValue()
                return renderer.render(ioData, frames: Int(frameCount))
            }, inputProcRefCon: Unmanaged.passUnretained(renderer).toOpaque())
            try Self.set(audioUnit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, &callback)
            let initialization = AudioUnitInitialize(audioUnit)
            guard initialization == noErr else { throw Feedback(String(localized: "麦克风初始化失败 (\(initialization))")) }
            let start = AudioOutputUnitStart(audioUnit)
            guard start == noErr else { throw Feedback(String(localized: "无法输出到虚拟麦克风 (\(start))")) }
        } catch {
            AudioComponentInstanceDispose(audioUnit)
            throw error
        }
    }

    private static func set<T>(_ unit: AudioUnit, _ property: AudioUnitPropertyID,
                               _ scope: AudioUnitScope, _ value: inout T) throws {
        let status = withUnsafeBytes(of: &value) {
            AudioUnitSetProperty(unit, property, scope, 0, $0.baseAddress, UInt32($0.count))
        }
        if status != noErr { throw Feedback(String(localized: "无法配置虚拟麦克风 (\(status))")) }
    }

    private static func get<T>(_ unit: AudioUnit, _ property: AudioUnitPropertyID,
                               _ scope: AudioUnitScope, _ value: inout T) throws {
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioUnitGetProperty(unit, property, scope, 0, $0.baseAddress!, &size)
        }
        if status != noErr { throw Feedback(String(localized: "无法配置虚拟麦克风 (\(status))")) }
    }

    private static func candidate(_ objectID: AudioDeviceID) -> Device? {
        var alive: UInt32 = 0, hidden: UInt32 = 0, transport: UInt32 = 0
        guard read(objectID, kAudioDevicePropertyTransportType, &transport), transport == kAudioDeviceTransportTypeVirtual,
              read(objectID, kAudioDevicePropertyDeviceIsAlive, &alive), alive != 0,
              read(objectID, kAudioDevicePropertyIsHidden, &hidden), hidden == 0,
              channels(objectID, input: true) > 0, channels(objectID, input: false) > 0,
              let id = string(objectID, kAudioDevicePropertyDeviceUID), !id.isEmpty,
              let name = string(objectID, kAudioObjectPropertyName), !name.isEmpty else { return nil }
        return Device(id: id, name: name, objectID: objectID)
    }

    private static func allDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size >= 4 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        var used = size
        let status = devices.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &used, $0.baseAddress!)
        }
        return status == noErr ? Array(devices.prefix(Int(used) / MemoryLayout<AudioDeviceID>.size)) : []
    }

    private static func channels(_ device: AudioDeviceID, input: Bool) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        var used = size
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &used, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) == noErr
        }
    }

    deinit {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}

/// Immutable client layout for the interleaved float buffer requested from the HAL.
private final class OutputRenderer {
    let samples: SoundBuffer
    let channels: Int
    let rate: Double

    init(samples: SoundBuffer, channels: Int, rate: Double) {
        self.samples = samples
        self.channels = channels
        self.rate = rate
    }

    func render(_ ioData: UnsafeMutablePointer<AudioBufferList>?, frames: Int) -> OSStatus {
        guard let buffer = ioData?.pointee.mBuffers, let data = buffer.mData,
              Int(buffer.mDataByteSize) >= frames * channels * MemoryLayout<Float>.size else { return kAudio_ParamError }
        samples.render(data.assumingMemoryBound(to: Float.self), frames: frames, channels: channels, sampleRate: rate)
        return noErr
    }
}
