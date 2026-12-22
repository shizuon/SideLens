import CoreMediaIO
import Foundation

final class CameraProvider: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private let camera: CameraDevice

    init(queue: DispatchQueue) throws {
        camera = try CameraDevice(queue: queue)
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: queue)
        try provider.addDevice(camera.device)
    }

    func connect(to client: CMIOExtensionClient) throws {}

    func disconnect(from client: CMIOExtensionClient) {
        camera.disconnect(client)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties keys: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let properties = CMIOExtensionProviderProperties(dictionary: [:])
        if keys.contains(.providerManufacturer) { properties.manufacturer = "SideLens" }
        return properties
    }

    func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}
}

let provider = try CameraProvider(queue: DispatchQueue(label: "local.sidelens.camera.frames", qos: .userInteractive))
CMIOExtensionProvider.startService(provider: provider.provider)
CFRunLoopRun()
