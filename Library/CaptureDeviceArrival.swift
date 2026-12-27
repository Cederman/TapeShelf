// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import IOKit

// A matching notification shortens the normal reopen delay. It never opens
// an interface, changes the retry policy, or takes ownership of a device.
// Registration and callbacks share the main queue with the preview owner.
final class CaptureDeviceArrival {
    private let port: IONotificationPortRef
    private var iterator: io_iterator_t = 0
    private let notify: () -> Void

    static func match(_ model: CaptureHardware = .evc) -> NSMutableDictionary? {
        guard let device = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary? else { return nil }
        device["idVendor"] = NSNumber(value:model.vendorID)
        device["idProduct"] = NSNumber(value:model.productID)
        return device
    }

    // Enumerate without claiming an interface. libevc can only open by model.
    static func elgatoCount() -> Int? {
        var matches: io_iterator_t = 0
        guard let query = match(),
              IOServiceGetMatchingServices(kIOMainPortDefault,query,&matches) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(matches) }
        var count = 0
        while true {
            let item = IOIteratorNext(matches)
            guard item != 0 else { return count }
            count += 1
            IOObjectRelease(item)
        }
    }

    init?(onArrival: @escaping () -> Void) {
        guard let query = Self.match(), let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        notify = onArrival
        IONotificationPortSetDispatchQueue(port,.main)
        let result = IOServiceAddMatchingNotification(port,kIOFirstMatchNotification,query,{
            context,source in
            guard let context else { return }
            let owner = Unmanaged<CaptureDeviceArrival>.fromOpaque(context).takeUnretainedValue()
            if owner.drain(source) { owner.notify() }
        },Unmanaged.passUnretained(self).toOpaque(),&iterator)
        guard result == KERN_SUCCESS else { return nil }
        // Drain the initial set to arm the notification. The app already
        // does one initial connect, including any device present at launch.
        _ = drain(iterator)
    }

    private func drain(_ source: io_iterator_t) -> Bool {
        var found = false
        while true {
            let item = IOIteratorNext(source)
            if item == 0 { return found }
            found = true
            IOObjectRelease(item)
        }
    }

    deinit {
        if iterator != 0 { IOObjectRelease(iterator) }
        IONotificationPortDestroy(port)
    }
}
