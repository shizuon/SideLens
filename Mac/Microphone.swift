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
    }
    private let ring = OSAllocatedUnfairLock(initialState: Ring())

    func append(_ pcm: Data, gain: Float) {
        pcm.withUnsafeBytes { raw in
            let input = raw.bindMemory(to: Int16.self)
            ring.withLockUnchecked { r in
                var position = (r.head + r.count) % r.data.count
                for value in input {
                    r.data[position] = min(1, max(-1, Float(value) * gain / 32768))
                    position = (position + 1) % r.data.count
                }
                if r.count + input.count >= r.data.count {
                    r.head = position
                    r.count = r.data.count
                } else { r.count += input.count }
            }
        }
    }

    func render(_ output: UnsafeMutablePointer<Float>, frames: Int) {
        output.update(repeating: 0, count: frames * 2)
        _ = ring.withLockIfAvailableUnchecked { r in
            if !r.primed { r.primed = r.count >= 960 }
            guard r.primed else { return }
            let samples = min(r.count, frames)
            for index in 0..<samples {
                let value = r.data[r.head]
                output[index * 2] = value
                output[index * 2 + 1] = value
                r.head = (r.head + 1) % r.data.count
            }
            r.count -= samples
            if samples < frames { r.primed = false }
        }
    }
}

final class MicrophoneOutput {
    static let name = "SideLens Mic 2ch"
    static let uid = "SideLensMic2ch_UID"
    let samples = SoundBuffer()
    private let unit: AudioUnit

    static func device() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device: AudioDeviceID = 0
        var size = UInt32(MemoryLayout.size(ofValue: device))
        var value = uid as CFString
        let result = withUnsafePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), pointer, &size, &device)
        }
        return result == noErr && device != kAudioObjectUnknown ? device : nil
    }

    init() throws {
        guard var device = Self.device() else { throw Feedback("请先安装 SideLens Mic 并重新载入音频设备") }
        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        var audioUnit: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &desc),
              AudioComponentInstanceNew(component, &audioUnit) == noErr, let audioUnit else {
            throw Feedback("无法启动系统音频输出")
        }
        unit = audioUnit
        do {
            // Bind the HAL unit to the dedicated loopback device before starting it.
            // Never play microphone samples through a default speaker or change defaults.
            try Self.set(audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, &device)
            var format = AudioStreamBasicDescription(mSampleRate: Sound.rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
            try Self.set(audioUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, &format)
            var callback = AURenderCallbackStruct(inputProc: { ref, _, _, _, frameCount, ioData in
                guard let output = ioData?.pointee.mBuffers.mData else { return kAudio_ParamError }
                let samples = Unmanaged<SoundBuffer>.fromOpaque(ref).takeUnretainedValue()
                samples.render(output.assumingMemoryBound(to: Float.self), frames: Int(frameCount))
                return noErr
            }, inputProcRefCon: Unmanaged.passUnretained(samples).toOpaque())
            try Self.set(audioUnit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, &callback)
            let initialization = AudioUnitInitialize(audioUnit)
            guard initialization == noErr else { throw Feedback("麦克风初始化失败 · \(initialization)") }
            let start = AudioOutputUnitStart(audioUnit)
            guard start == noErr else { throw Feedback("无法输出到虚拟麦克风 · \(start)") }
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
        if status != noErr { throw Feedback("无法配置虚拟麦克风 · \(status)") }
    }

    deinit {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }
}
