import CoreAudio
import CoreMediaIO
import OSLog

/// Observe the device lists and the selected microphone clock. Refreshing a menu never changes a system default.
final class DeviceMonitor {
    private var audio = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var video = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIOHardwarePropertyDevices),
        mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
    private var rate = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var rates = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var device: AudioDeviceID?
    private let audioChanged: AudioObjectPropertyListenerBlock
    private let videoChanged: CMIOObjectPropertyListenerBlock

    init(refresh: @escaping () -> Void) {
        audioChanged = { _, _ in refresh() }
        videoChanged = { _, _ in refresh() }
        let audioStatus = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &audio, .main, audioChanged)
        let videoStatus = CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &video, .main, videoChanged)
        if audioStatus != noErr || videoStatus != noErr {
            Logger(subsystem: "local.sidelens.mac", category: "devices")
                .error("Device notifications unavailable: audio \(audioStatus), video \(videoStatus)")
        }
    }

    func observeRate(_ next: AudioDeviceID?) {
        guard next != device else { return }
        if let device {
            let rateStatus = AudioObjectRemovePropertyListenerBlock(device, &rate, .main, audioChanged)
            let ratesStatus = AudioObjectRemovePropertyListenerBlock(device, &rates, .main, audioChanged)
            if rateStatus != noErr || ratesStatus != noErr {
                Logger(subsystem: "local.sidelens.mac", category: "devices")
                    .error("Sample rate notifications could not be removed: rate \(rateStatus), rates \(ratesStatus)")
            }
        }
        device = next
        if let next {
            let rateStatus = AudioObjectAddPropertyListenerBlock(next, &rate, .main, audioChanged)
            let ratesStatus = AudioObjectAddPropertyListenerBlock(next, &rates, .main, audioChanged)
            if rateStatus != noErr || ratesStatus != noErr {
                Logger(subsystem: "local.sidelens.mac", category: "devices")
                    .error("Sample rate notifications unavailable: rate \(rateStatus), rates \(ratesStatus)")
            }
        }
    }

    deinit {
        observeRate(nil)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &audio, .main, audioChanged)
        CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &video, .main, videoChanged)
    }
}
