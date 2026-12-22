import CoreAudio
import CoreMediaIO
import OSLog

/// Only the device lists are observed. Refreshing a menu never changes a system default.
final class DeviceMonitor {
    private var audio = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var video = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIOHardwarePropertyDevices),
        mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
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

    deinit {
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &audio, .main, audioChanged)
        CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &video, .main, videoChanged)
    }
}
