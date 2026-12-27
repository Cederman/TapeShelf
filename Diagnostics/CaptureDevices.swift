// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import CoreMediaIO
import CoreAudio

// Some capture drivers publish a video device and an independent Core
// Audio device. Use only links declared by the driver. Names and the
// order of devices can change while a source is disconnected.
struct CaptureDevices {
    struct Endpoints {
        let source: CaptureSource
        let links: Set<CaptureSource.ID>
    }

    static func resolve(_ devices: [Endpoints]) -> [CaptureSource] {
        let microphones = devices.filter { $0.source.capabilities.contains(.audio) }
        return devices.map { entry in
            var source = entry.source
            if source.capabilities.contains(.video) {
                if source.capabilities.contains(.audio) {
                    source.associatedAudio = source.id
                } else {
                    let linked = microphones.filter { entry.links.contains($0.source.id) || $0.links.contains(source.id) }
                    source.associatedAudio = linked.count == 1 ? linked[0].source.id : nil
                }
            }
            return source
        }.sorted {
            if $0.builtIn != $1.builtIn { return !$0.builtIn }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.key < $1.id.key : order == .orderedAscending
        }
    }

    // Run on the discovery queue. None of these queries constructs a
    // capture input, starts a device or requests camera or microphone access.
    static func discover() -> [CaptureSource] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes:[.external,.microphone,.builtInWideAngleCamera,.continuityCamera,.deskViewCamera],
            mediaType:nil,position:.unspecified)
        var devices = [String:AVCaptureDevice]()
        for device in session.devices where device.isConnected {
            devices[device.uniqueID] = device
            for linked in device.linkedDevices where linked.isConnected { devices[linked.uniqueID] = linked }
        }
        let physical = videoDevices()
        // A system device is useful only if AVFoundation can open that
        // exact endpoint. Never list output-only hardware as a microphone.
        for key in Set(physical.keys).union(audioInputs()) where devices[key] == nil {
            if let device = AVCaptureDevice(uniqueID:key), device.isConnected, device.uniqueID == key {
                devices[key] = device
            }
        }
        func id(_ key: String) -> CaptureSource.ID { .init(backend:.avFoundation,key:key) }
        return resolve(devices.values.compactMap { device in
            var capabilities = Set<CaptureSource.Capability>()
            if device.hasMediaType(.video) || device.hasMediaType(.muxed) { capabilities.insert(.video) }
            if device.hasMediaType(.audio) || device.hasMediaType(.muxed) { capabilities.insert(.audio) }
            guard !capabilities.isEmpty else { return nil }
            let builtIn = device.deviceType == .builtInWideAngleCamera ||
                device.transportType == Int32(kAudioDeviceTransportTypeBuiltIn)
            let source = CaptureSource(id:id(device.uniqueID),name:device.localizedName,
                                       capabilities:capabilities,builtIn:builtIn)
            var links = Set(device.linkedDevices.map { id($0.uniqueID) })
            if let audio = physical[device.uniqueID] { links.formUnion(audio.map(id)) }
            return Endpoints(source:source,links:links)
        })
    }

    private static func videoDevices() -> [String:Set<String>] {
        func address(_ selector: Int) -> CMIOObjectPropertyAddress {
            .init(mSelector:UInt32(selector),mScope:UInt32(kCMIOObjectPropertyScopeGlobal),
                  mElement:UInt32(kCMIOObjectPropertyElementMain))
        }
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var list = address(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system,&list,0,nil,&size) == noErr,
              size > 0, size <= 65_536, size % 4 == 0 else { return [:] }
        var objects = [CMIOObjectID](repeating:0,count:Int(size)/4)
        guard CMIOObjectGetPropertyData(system,&list,0,nil,size,&used,&objects) == noErr else { return [:] }
        func uid(_ object: CMIOObjectID, _ selector: Int) -> String? {
            var key = address(selector)
            var ref: Unmanaged<CFString>?
            var length: UInt32 = 0
            guard CMIOObjectHasProperty(object,&key),
                  CMIOObjectGetPropertyData(object,&key,0,nil,UInt32(MemoryLayout.size(ofValue:ref)),&length,&ref) == noErr
            else { return nil }
            return ref?.takeRetainedValue() as String?
        }
        var result = [String:Set<String>]()
        for object in objects.prefix(Int(used)/4) {
            guard let video = uid(object,kCMIODevicePropertyDeviceUID) else { continue }
            let linked = [kCMIODevicePropertyLinkedCoreAudioDeviceUID,kCMIODevicePropertyLinkedAndSyncedCoreAudioDeviceUID]
            result[video,default:[]].formUnion(linked.compactMap { uid(object,$0) })
        }
        return result
    }

    private static func audioInputs() -> [String] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDevices,mScope:kAudioObjectPropertyScopeGlobal,
                                              mElement:kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system,&list,0,nil,&size) == noErr,
              size > 0, size <= 65_536, size % 4 == 0 else { return [] }
        var objects = [AudioObjectID](repeating:0,count:Int(size)/4)
        guard AudioObjectGetPropertyData(system,&list,0,nil,&size,&objects) == noErr else { return [] }
        return objects.prefix(Int(size)/4).compactMap { device in
            var inputs = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreams,mScope:kAudioDevicePropertyScopeInput,
                                                    mElement:kAudioObjectPropertyElementMain)
            var key = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyDeviceUID,mScope:kAudioObjectPropertyScopeGlobal,
                                                 mElement:kAudioObjectPropertyElementMain)
            var ref: Unmanaged<CFString>?
            var length = UInt32(MemoryLayout.size(ofValue:ref)), streams: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device,&inputs,0,nil,&streams) == noErr, streams > 0,
                  AudioObjectGetPropertyData(device,&key,0,nil,&length,&ref) == noErr else { return nil }
            return ref?.takeRetainedValue() as String?
        }
    }
}
