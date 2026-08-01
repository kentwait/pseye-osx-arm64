//
//  main.swift — PSEye camera extension entry point.
//  Registers the provider with CoreMediaIO and runs the run loop.
//  Modeled on OBS's mac-camera-extension (GPLv2, Sebastian Beckmann).
//
import CoreMediaIO
import Foundation
import os.log

let PSEyeDeviceUUID = Bundle.main.object(forInfoDictionaryKey: "PSEyeDeviceUUID") as? String
let PSEyeSourceUUID = Bundle.main.object(forInfoDictionaryKey: "PSEyeSourceUUID") as? String

guard let PSEyeDeviceUUID = PSEyeDeviceUUID, let PSEyeSourceUUID = PSEyeSourceUUID else {
    os_log("Unable to retrieve Camera Extension UUIDs from Info.plist", log: log, type: .fault)
    fatalError("Unable to retrieve Camera Extension UUIDs from Info.plist.")
}

guard let deviceUUID = UUID(uuidString: PSEyeDeviceUUID), let sourceUUID = UUID(uuidString: PSEyeSourceUUID) else {
    os_log("Unable to parse Camera Extension UUIDs", log: log, type: .fault)
    fatalError("Unable to parse Camera Extension UUIDs")
}

os_log("PSEye extension starting, device=%@ source=%@", log: log, type: .info,
       PSEyeDeviceUUID, PSEyeSourceUUID)

let providerSource = PSEyeProviderSource(
    clientQueue: nil, deviceUUID: deviceUUID, sourceUUID: sourceUUID)

os_log("Starting CMIOExtension service...", log: log, type: .info)
CMIOExtensionProvider.startService(provider: providerSource.provider)
os_log("CMIOExtension service started", log: log, type: .info)

// Keep the process alive; the extension is managed by the system.
dispatchMain()
