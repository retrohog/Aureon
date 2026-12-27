import CoreAudio
import Foundation
import IOKit.hid

// The USB half: finds the HID interface that belongs to an audio output and carries the reports.

private let saveQueue = DispatchQueue(label: "aureon.dac-eq")

extension DACEQ {
    /// nil unless exactly one attached HID device of a known model has the output's vendor and product ids.
    static func connected(for device: OutputDevice) -> ConnectedDAC? {
        var uid: Unmanaged<CFString>?
        var address = addr(kAudioDevicePropertyModelUID), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &uid) == noErr,
              let text = uid?.takeRetainedValue() as String?, let ids = usbIDs(modelUID: text) else { return nil }
        return pick(hidDevices(vendor: ids.vendor, product: ids.product).map(productName), vendor: ids.vendor, product: ids.product, id: text)
    }

    static func save(_ fit: Fit, to dac: ConnectedDAC) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            saveQueue.async {
                done.resume(with: Result {
                    let found = hidDevices(vendor: dac.vendor, product: dac.product)
                    guard found.count == 1, productName(found[0]) == dac.model.name else { throw DACError.noAnswer(dac.model.name) }
                    let link = try HIDLink(found[0], name: dac.model.name)
                    defer { link.close() }
                    try DACWire.save(fit, model: dac.model, on: link)
                })
            }
        }
    }

    private static func productName(_ d: IOHIDDevice) -> String? { IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String }

    /// Only interfaces with a vendor-defined usage page.
    private static func hidDevices(vendor: Int, product: Int) -> [IOHIDDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: vendor, kIOHIDProductIDKey: product] as CFDictionary)
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        return devices.filter { d in
            let pairs = IOHIDDeviceGetProperty(d, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
            return pairs.contains { ($0[kIOHIDDeviceUsagePageKey] as? Int ?? 0) >= 0xFF00 }
        }
    }
}

/// One open device, used from the save queue only; input reports arrive on that thread's run loop.
private final class HIDLink: DACTransport {
    private let device: IOHIDDevice
    private let name: String
    private let inputSize: Int
    private let buffer: UnsafeMutablePointer<UInt8>
    private var inputs: [(id: UInt8, data: [UInt8])] = []

    init(_ device: IOHIDDevice, name: String) throws {
        self.device = device
        self.name = name
        let opened = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard opened == kIOReturnSuccess else { throw opened == kIOReturnNotPermitted ? DACError.notAllowed(name) : DACError.cannotOpen(name) }
        inputSize = max(64, IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? Int ?? 64)
        buffer = .allocate(capacity: inputSize)
        IOHIDDeviceRegisterInputReportCallback(device, buffer, inputSize, { context, result, _, _, reportID, report, length in
            guard let context, result == kIOReturnSuccess else { return }
            let link = Unmanaged<HIDLink>.fromOpaque(context).takeUnretainedValue()
            link.inputs.append((UInt8(truncatingIfNeeded: reportID), Array(UnsafeBufferPointer(start: report, count: length))))
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
    }

    func close() {
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        buffer.deallocate()
    }

    func send(_ data: [UInt8], reportID: UInt8, feature: Bool) throws {
        CFRunLoopRunInMode(.defaultMode, 0, false)
        inputs.removeAll()      // answers to earlier reports must not count for this one
        // A numbered report carries its id as the first byte and is padded to the interface's report length.
        var report = (reportID == 0 ? [] : [reportID]) + data
        let key = feature ? kIOHIDMaxFeatureReportSizeKey : kIOHIDMaxOutputReportSizeKey
        let size = IOHIDDeviceGetProperty(device, key as CFString) as? Int ?? 0
        if report.count < size { report += [UInt8](repeating: 0, count: size - report.count) }
        let type = feature ? kIOHIDReportTypeFeature : kIOHIDReportTypeOutput
        guard IOHIDDeviceSetReport(device, type, CFIndex(reportID), report, report.count) == kIOReturnSuccess else { throw DACError.noAnswer(name) }
    }

    func receive(reportID: UInt8, feature: Bool, matching: [Int: UInt8]) throws -> [UInt8]? {
        func answer(_ raw: [UInt8]) -> [UInt8]? {
            let data = reportID != 0 && raw.first == reportID ? Array(raw.dropFirst()) : raw
            return matching.allSatisfy { $0.key < data.count && data[$0.key] == $0.value } ? data : nil
        }
        if feature {
            var report = [UInt8](repeating: 0, count: max(64, IOHIDDeviceGetProperty(device, kIOHIDMaxFeatureReportSizeKey as CFString) as? Int ?? 64))
            var length = CFIndex(report.count)
            if IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(reportID), &report, &length) == kIOReturnSuccess,
               let data = answer(Array(report.prefix(length))) { return data }
        }
        let deadline = Date().addingTimeInterval(1)
        repeat {
            while !inputs.isEmpty {
                let input = inputs.removeFirst()
                if input.id == reportID, let data = answer(input.data) { return data }
            }
            CFRunLoopRunInMode(.defaultMode, 0.01, true)
        } while Date() < deadline
        return nil
    }

    func wait(ms: Int) {
        let deadline = Date().addingTimeInterval(Double(ms) / 1000)
        while Date() < deadline { CFRunLoopRunInMode(.defaultMode, 0.005, false); usleep(1000) }
    }
}
