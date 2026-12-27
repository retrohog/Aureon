import Foundation
import CoreAudio
import AudioToolbox

// MARK: - CoreAudio device helpers

func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func getValue<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, default def: T) -> T? {
    var a = a, v = def, sz = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &sz, &v) == noErr ? v : nil
}

func getArray<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, of: T.Type) -> [T] {
    var a = a, sz: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &sz) == noErr, sz > 0 else { return [] }
    let n = Int(sz) / MemoryLayout<T>.stride
    let p = UnsafeMutablePointer<T>.allocate(capacity: n)
    defer { p.deallocate() }
    guard AudioObjectGetPropertyData(obj, &a, 0, nil, &sz, p) == noErr else { return [] }
    return Array(UnsafeBufferPointer(start: p, count: n))
}

func setValue<T>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ v: T) -> OSStatus {
    var a = a, v = v
    return AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
}

final class OutputDevice {
    let id: AudioDeviceID
    let name: String
    private(set) var originalRate: Double
    private var hogged = false
    private var ioBufferOriginal = 0

    init?(id: AudioDeviceID? = nil) {
        guard let dev = id ?? getValue(AudioObjectID(kAudioObjectSystemObject), addr(kAudioHardwarePropertyDefaultOutputDevice), default: AudioDeviceID(0)),
              dev != 0 else { return nil }
        self.id = dev
        var nm: Unmanaged<CFString>? = nil
        var a = addr(kAudioObjectPropertyName), sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &nm)
        name = (nm?.takeRetainedValue() as String?) ?? "device \(dev)"
        originalRate = getValue(dev, addr(kAudioDevicePropertyNominalSampleRate), default: Float64(0)) ?? 0
    }

    /// The persistent identifier of the device (stays the same across restarts and re-plugging).
    var uid: String {
        var u: Unmanaged<CFString>? = nil
        var a = addr(kAudioDevicePropertyDeviceUID), sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &u) == noErr else { return "" }
        return (u?.takeRetainedValue() as String?) ?? ""
    }

    /// How late this output plays what it is given, in seconds: the device's own latency, its safety offset, its first stream's latency and one buffer, at the
    /// device's rate. A built-in speaker is a few milliseconds, a USB DAC a few more, a Bluetooth speaker a hundred or two. nil when the rate is unknown.
    var outputLatencySeconds: Double? {
        let rate = currentRate
        guard rate > 0 else { return nil }
        let scope = kAudioObjectPropertyScopeOutput
        let device = getValue(id, addr(kAudioDevicePropertyLatency, scope), default: UInt32(0)) ?? 0
        let safety = getValue(id, addr(kAudioDevicePropertySafetyOffset, scope), default: UInt32(0)) ?? 0
        let buffer = getValue(id, addr(kAudioDevicePropertyBufferFrameSize), default: UInt32(0)) ?? 0
        var stream: UInt32 = 0
        if let s = outputStreams.first { stream = getValue(s, addr(kAudioStreamPropertyLatency), default: UInt32(0)) ?? 0 }
        return Double(device) / rate + Double(safety) / rate + Double(buffer) / rate + Double(stream) / rate
    }

    /// The rate the device's clock is measured to run at, a hair off the nominal one; nil when the device does not say.
    var actualRate: Double? {
        guard let r = getValue(id, addr(kAudioDevicePropertyActualSampleRate), default: Float64(0)), r > 0 else { return nil }
        return r
    }

    /// Whether this is something that is plugged in (USB, Thunderbolt, FireWire) and not a part of the Mac, a display or a wireless speaker.
    var isPluggedIn: Bool {
        let t = getValue(id, addr(kAudioDevicePropertyTransportType), default: UInt32(0)) ?? 0
        return [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire].contains(t)
    }

    /// The Mac's own speakers or headphone jack.
    var isBuiltIn: Bool { getValue(id, addr(kAudioDevicePropertyTransportType), default: UInt32(0)) == kAudioDeviceTransportTypeBuiltIn }

    /// The integer bit depths its stream offers, for example [16, 24, 32].
    var integerDepths: [Int] {
        guard let stream = outputStreams.first else { return [] }
        let formats = getArray(stream, addr(kAudioStreamPropertyAvailablePhysicalFormats), of: AudioStreamRangedDescription.self).map(\.mFormat)
        let ints = formats.filter { $0.mFormatID == kAudioFormatLinearPCM && $0.mFormatFlags & kAudioFormatFlagIsFloat == 0 }
        return Set(ints.map { Int($0.mBitsPerChannel) }).sorted()
    }

    var currentRate: Double { getValue(id, addr(kAudioDevicePropertyNominalSampleRate), default: Float64(0)) ?? 0 }

    /// Discrete rates the device can run its clock at.
    var supportedRates: [Double] {
        let ranges = getArray(id, addr(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self)
        var out = Set<Double>()
        for r in ranges { out.insert(r.mMinimum); out.insert(r.mMaximum) }
        return out.sorted()
    }

    func canRun(at rate: Double) -> Bool {
        getArray(id, addr(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self)
            .contains { $0.mMinimum - 0.5 <= rate && rate <= $0.mMaximum + 0.5 }
    }

    var outputStreams: [AudioStreamID] {
        getArray(id, addr(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), of: AudioStreamID.self)
    }

    /// Switch the device clock to `rate` and wait until the hardware reports it.
    func setRate(_ rate: Double) -> Bool {
        if abs(currentRate - rate) < 0.5 { return true }
        guard setValue(id, addr(kAudioDevicePropertyNominalSampleRate), Float64(rate)) == noErr else { return false }
        for _ in 0..<40 {
            if abs(currentRate - rate) < 0.5 { usleep(250_000); return true }  // let the DAC PLL settle
            usleep(50_000)
        }
        return false
    }

    func takeHog() -> Bool {
        let pid = getValue(id, addr(kAudioDevicePropertyHogMode), default: pid_t(-1)) ?? -1
        if pid != -1 && pid != getpid() { print("device is already hogged by pid \(pid)"); return false }
        // the system ignores the value and flips the ownership: asking again for a device that is already ours would give it away
        if pid == getpid() { hogged = true; return true }
        guard setValue(id, addr(kAudioDevicePropertyHogMode), getpid()) == noErr else { return false }
        hogged = true
        return true
    }

    /// Ask the stream to use an integer physical format of >= `bits` at `rate` ("Integer Mode").
    /// Returns a description of what was chosen, or nil if nothing better than the default exists.
    func negotiateIntegerFormat(rate: Double, bits: Int, channels: Int) -> String? {
        guard let stream = outputStreams.first else { return nil }
        let list = getArray(stream, addr(kAudioStreamPropertyAvailablePhysicalFormats), of: AudioStreamRangedDescription.self)
        let candidates = list.filter {
            let f = $0.mFormat
            return f.mFormatID == kAudioFormatLinearPCM
                && $0.mSampleRateRange.mMinimum - 0.5 <= rate && rate <= $0.mSampleRateRange.mMaximum + 0.5
                && Int(f.mChannelsPerFrame) >= channels
        }
        // Prefer integer formats that hold the whole source, smallest sufficient bit depth first.
        let ints = candidates.filter { $0.mFormat.mFormatFlags & kAudioFormatFlagIsFloat == 0 && Int($0.mFormat.mBitsPerChannel) >= bits }
            .sorted { $0.mFormat.mBitsPerChannel < $1.mFormat.mBitsPerChannel }
        guard var pick = ints.first?.mFormat else { return nil }
        pick.mSampleRate = rate
        guard setValue(stream, addr(kAudioStreamPropertyPhysicalFormat), pick) == noErr else { return nil }
        return "\(pick.mBitsPerChannel)-bit integer, \(pick.mChannelsPerFrame) ch"
    }

    /// The format the IOProc actually receives.
    func virtualFormat() -> AudioStreamBasicDescription? {
        guard let s = outputStreams.first else { return nil }
        return getValue(s, addr(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription())
    }

    /// Try to make the IOProc receive packed Int32 (no float conversion in the signal path).
    func requestInt32Virtual(rate: Double, channels: Int) -> Bool {
        guard let s = outputStreams.first, var f = virtualFormat() else { return false }
        f.mSampleRate = rate
        f.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        f.mBitsPerChannel = 32
        f.mBytesPerFrame = 4 * f.mChannelsPerFrame
        f.mBytesPerPacket = f.mBytesPerFrame
        return setValue(s, addr(kAudioStreamPropertyVirtualFormat), f) == noErr
    }

    // MARK: hardware (DAC) volume — scales in the device, never in our sample path

    private var volumeElements: [UInt32] {
        // Prefer the master element; fall back to channels 1 and 2.
        for els: [UInt32] in [[0], [1, 2]] {
            let ok = els.allSatisfy { e in
                var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: e)
                var settable: DarwinBoolean = false
                return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &settable) == noErr && settable.boolValue
            }
            if ok { return els }
        }
        return []
    }

    /// The device volume as it is right now, or nil when the device will not say. A volume is never made up: an invented "100 %" looks exactly
    /// like a loud setting and invites a click that really does make it loud.
    func readVolume() -> Float? {
        let els = volumeElements
        guard !els.isEmpty else { return nil }
        var values: [Float] = []
        for e in els {
            let a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: e)
            guard let v: Float32 = getValue(id, a, default: Float32(0)), v.isFinite else { return nil }
            values.append(v)
        }
        return values.max()
    }

    var hasHardwareVolume: Bool { readVolume() != nil }

    /// Sets the device volume (0…1) on every element. Returns false when the device refused any of them.
    @discardableResult
    func writeVolume(_ newValue: Float) -> Bool {
        let v = Float32(max(0, min(1, newValue.isFinite ? newValue : 0)))
        var ok = true
        for e in volumeElements {
            let a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: e)
            ok = (setValue(id, a, v) == noErr) && ok
        }
        return ok
    }

    private func muteAddress() -> AudioObjectPropertyAddress? {
        for e: UInt32 in [0, 1] {
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeOutput, mElement: e)
            var settable: DarwinBoolean = false
            if AudioObjectHasProperty(id, &a), AudioObjectIsPropertySettable(id, &a, &settable) == noErr, settable.boolValue { return a }
        }
        return nil
    }

    /// nil when the device has no mute of its own.
    var isMuted: Bool? { muteAddress().flatMap { getValue(id, $0, default: UInt32(0)) }.map { $0 != 0 } }
    func setMuted(_ on: Bool) { if let a = muteAddress() { _ = setValue(id, a, UInt32(on ? 1 : 0)) } }

    // MARK: IO buffer size

    var ioBufferFrames: Int { Int(getValue(id, addr(kAudioDevicePropertyBufferFrameSize), default: UInt32(0)) ?? 0) }

    /// Asks for an IO buffer of about `frames` (clamped to what the device allows). At megahertz sample rates the default 512 frames means thousands of callbacks a second.
    @discardableResult
    func setIOBufferFrames(_ frames: Int) -> Bool {
        let ranges = getArray(id, addr(kAudioDevicePropertyBufferFrameSizeRange), of: AudioValueRange.self)
        guard let r = ranges.first else { return false }
        if ioBufferOriginal == 0 { ioBufferOriginal = ioBufferFrames }
        let want = UInt32(max(r.mMinimum, min(r.mMaximum, Double(frames))))
        return setValue(id, addr(kAudioDevicePropertyBufferFrameSize), want) == noErr
    }

    func restore() {
        if ioBufferOriginal > 0 { _ = setValue(id, addr(kAudioDevicePropertyBufferFrameSize), UInt32(ioBufferOriginal)); ioBufferOriginal = 0 }
        if hogged {
            if (getValue(id, addr(kAudioDevicePropertyHogMode), default: pid_t(-1)) ?? -1) == getpid() { _ = setValue(id, addr(kAudioDevicePropertyHogMode), pid_t(-1)) }
            hogged = false
        }
        // the clock is only being put back, so there is no DAC to wait for: a slow or unplugged output must not hold up the next one
        if originalRate > 0, abs(currentRate - originalRate) >= 0.5, setValue(id, addr(kAudioDevicePropertyNominalSampleRate), Float64(originalRate)) == noErr {
            for _ in 0..<10 where abs(currentRate - originalRate) >= 0.5 { usleep(50_000) }
        }
    }
}



struct OutputDeviceInfo: Identifiable, Hashable { let id: AudioDeviceID; let name: String; let rates: [Double]; var uid = ""; var channels = 2; var isPluggedIn = false }

func listOutputDevices() -> [OutputDeviceInfo] {
    getArray(AudioObjectID(kAudioObjectSystemObject), addr(kAudioHardwarePropertyDevices), of: AudioDeviceID.self)
        .compactMap { id in
            guard let d = OutputDevice(id: id), !d.outputStreams.isEmpty else { return nil }
            return OutputDeviceInfo(id: id, name: d.name, rates: d.supportedRates, uid: d.uid, channels: d.outputChannelCount, isPluggedIn: d.isPluggedIn)
        }
}

/// Tells when a device's volume or mute changes, whoever changed it: the volume keys, Control Center, another app or Aureon itself.
final class VolumeWatch {
    private let id: AudioObjectID
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private var watched: [AudioObjectPropertyAddress] = []

    init(_ device: OutputDevice, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        id = device.id; self.queue = queue; block = { _, _ in changed() }
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            for element: UInt32 in [0, 1, 2] {
                var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: element)
                if AudioObjectHasProperty(id, &a), AudioObjectAddPropertyListenerBlock(id, &a, queue, block) == noErr { watched.append(a) }
            }
        }
    }
    deinit { for var a in watched { AudioObjectRemovePropertyListenerBlock(id, &a, queue, block) } }
}
