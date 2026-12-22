import CoreMediaIO
import Foundation

final class CameraStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private unowned let camera: CameraDevice
    private let sink: Bool
    let formats: [CMIOExtensionStreamFormat]

    init(camera: CameraDevice, format: CMIOExtensionStreamFormat, sink: Bool) {
        self.camera = camera
        self.sink = sink
        formats = [format]
        super.init()
        let id = sink ? "145D62AA-7951-451D-8E2C-62B3625A1B2E" : "86920F07-3486-4440-8643-2E9F53624DDE"
        stream = CMIOExtensionStream(localizedName: sink ? "SideLens Input" : SideLensCamera.name,
            streamID: UUID(uuidString: id)!, direction: sink ? .sink : .source, clockType: .hostTime, source: self)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        var keys: Set<CMIOExtensionProperty> = [.streamActiveFormatIndex, .streamFrameDuration]
        if sink { keys.formUnion([.streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup]) }
        return keys
    }

    func streamProperties(forProperties keys: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let values = CMIOExtensionStreamProperties(dictionary: [:])
        if keys.contains(.streamActiveFormatIndex) { values.activeFormatIndex = 0 }
        if keys.contains(.streamFrameDuration) { values.frameDuration = CameraDevice.duration }
        if sink {
            if keys.contains(.streamSinkBufferQueueSize) { values.sinkBufferQueueSize = 2 }
            if keys.contains(.streamSinkBuffersRequiredForStartup) { values.sinkBuffersRequiredForStartup = 1 }
        }
        return values
    }

    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {
        if let index = properties.activeFormatIndex, index != 0 { throw CameraError.unsupportedFormat }
        if let duration = properties.frameDuration, duration != CameraDevice.duration { throw CameraError.unsupportedFormat }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        !sink || camera.reserve(client)
    }

    func startStream() throws {
        if sink { try camera.startInput() } else { camera.addReader() }
    }

    func stopStream() throws {
        if sink { camera.stopInput() } else { camera.removeReader() }
    }
}
