import Foundation
#if canImport(AudioToolbox)
import AudioToolbox
#endif

/// The vocals control as a pipeline stage. Runs on the player's decode thread, like every `FrameSource`; never on the audio thread.
/// It is only built while the level is not 1, so an untouched song never passes through it.
final class VocalSource: FrameSource {
    /// The isolator is always given whole blocks of this many frames, interleaved stereo.
    static let block = 4096

    let info: StreamInfo
    private let upstream: FrameSource
    private let control: VocalControl
    private let resetIsolator: () -> Void
    private let isolate: (UnsafePointer<Float>, UnsafeMutablePointer<Float>) -> Bool
    private let mix: VocalMix
    private var raw = [Int32](repeating: 0, count: VocalSource.block * 2)
    private var input = [Float](repeating: 0, count: VocalSource.block * 2)
    private var voice = [Float](repeating: 0, count: VocalSource.block * 2)
    private var ready = [Float](repeating: 0, count: VocalSource.block * 2)
    private var have = 0, at = 0, taken = 0, given = 0
    private var ended = false, failed = false

    init(_ upstream: FrameSource, control: VocalControl, latency: Int, reset: @escaping () -> Void,
         isolate: @escaping (UnsafePointer<Float>, UnsafeMutablePointer<Float>) -> Bool) {
        self.upstream = upstream; self.control = control; resetIsolator = reset; self.isolate = isolate
        mix = VocalMix(channels: 2, rate: upstream.info.sampleRate, latency: latency, level: control.level)
        var i = upstream.info
        i.transparent = false
        info = i
    }

    /// Why this stream cannot be changed, or nil when it can.
    static func blocker(_ i: StreamInfo) -> String? {
        if i.isDoP { return "Vocals is not available for DSD" }
        if i.channels != 2 { return "Vocals works on stereo songs only" }
        if i.sampleRate != 44_100 && i.sampleRate != 48_000 { return "Vocals works at 44.1 and 48 kHz only" }
        return nil
    }

    func read(into buf: UnsafeMutablePointer<Int32>, frames: Int) -> Int {
        var done = 0
        while done < frames {
            if at == have { if advance() { continue } else { break } }
            let n = min(frames - done, have - at)
            for k in 0..<(n * 2) {
                let v = (Double(ready[at * 2 + k]) * 2_147_483_648.0).rounded()
                buf[done * 2 + k] = v >= 2_147_483_647 ? .max : (v <= -2_147_483_648 ? .min : Int32(v))
            }
            at += n; done += n
        }
        return done
    }

    func seek(to frame: Int64) {
        upstream.seek(to: frame)
        resetIsolator(); mix.reset()
        have = 0; at = 0; taken = 0; given = 0; ended = false
    }

    private func advance() -> Bool {
        let block = VocalSource.block
        var n = 0
        raw.withUnsafeMutableBufferPointer { r in
            while !ended && n < block {
                let got = upstream.read(into: r.baseAddress! + n * 2, frames: block - n)
                if got == 0 { ended = true }
                n += got
            }
        }
        taken += n
        if ended && given == taken { return false }          // otherwise silence goes in until the delayed end of the song is out
        for k in 0..<(block * 2) { input[k] = k < n * 2 ? Float(raw[k]) / 2_147_483_648.0 : 0 }
        if !failed { failed = !input.withUnsafeBufferPointer { i in voice.withUnsafeMutableBufferPointer { isolate(i.baseAddress!, $0.baseAddress!) } } }
        if failed { for k in voice.indices { voice[k] = 0 } }
        let level = failed ? 1 : control.level               // no voice and level 1 gives the song as it was
        let made = input.withUnsafeBufferPointer { i in voice.withUnsafeBufferPointer { v in ready.withUnsafeMutableBufferPointer { out in
            mix.process(original: i.baseAddress!, voice: v.baseAddress!, frames: block, level: level, into: out.baseAddress!)
        } } }
        have = min(made, taken - given); at = 0; given += have
        return true
    }
}

#if canImport(AudioToolbox)
extension VocalSource {
    /// nil when the stream does not fit or this Mac cannot set up the separation; the song then plays untouched.
    static func make(_ upstream: FrameSource, control: VocalControl) -> VocalSource? {
        guard blocker(upstream.info) == nil, let u = SoundIsolationUnit(rate: upstream.info.sampleRate) else { return nil }
        return VocalSource(upstream, control: control, latency: u.latency, reset: { u.reset() }, isolate: { u.render($0, $1) })
    }
}

/// The system's voice separation unit, pulled by hand on the decode thread.
private final class SoundIsolationUnit {
    private let unit: AudioUnit
    private(set) var latency = 0
    private var time = 0.0
    private let inL = UnsafeMutablePointer<Float>.allocate(capacity: VocalSource.block), inR = UnsafeMutablePointer<Float>.allocate(capacity: VocalSource.block)
    private let outL = UnsafeMutablePointer<Float>.allocate(capacity: VocalSource.block), outR = UnsafeMutablePointer<Float>.allocate(capacity: VocalSource.block)
    private let list = AudioBufferList.allocate(maximumBuffers: 2)

    init?(rate: Double) {
        var d = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                                          componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &d) else { return nil }
        var found: AudioUnit?
        guard AudioComponentInstanceNew(component, &found) == noErr, let instance = found else { return nil }
        unit = instance

        var format = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                                                 mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var slice = UInt32(VocalSource.block)
        var callback = AURenderCallbackStruct(inputProc: { ref, _, _, _, frames, data in
            Unmanaged<SoundIsolationUnit>.fromOpaque(ref).takeUnretainedValue().supply(data, frames)
        }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        guard AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, size) == noErr,
              AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &format, size) == noErr,
              AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &slice, 4) == noErr,
              AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr
        else { return nil }
        // raw sound types (0 = high quality voice, 1 = voice): the name of the first is missing from SDKs before macOS 15
        var best = false
        if #available(macOS 15, *) { best = AudioUnitSetParameter(unit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, 0, 0) == noErr }
        if !best { guard AudioUnitSetParameter(unit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, 1, 0) == noErr else { return nil } }
        guard AudioUnitSetParameter(unit, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, 100, 0) == noErr,
              AudioUnitInitialize(unit) == noErr else { return nil }
        var seconds: Float64 = 0, bytes = UInt32(MemoryLayout<Float64>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &seconds, &bytes) == noErr, seconds >= 0, seconds < 10 else { return nil }
        latency = Int((seconds * rate).rounded())
    }

    deinit {
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        inL.deallocate(); inR.deallocate(); outL.deallocate(); outR.deallocate()
        free(list.unsafeMutablePointer)
    }

    func reset() { AudioUnitReset(unit, kAudioUnitScope_Global, 0); time = 0 }

    private func supply(_ data: UnsafeMutablePointer<AudioBufferList>?, _ frames: UInt32) -> OSStatus {
        guard let data, Int(frames) <= VocalSource.block else { return kAudio_ParamError }
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        let bytes = Int(frames) * 4
        for c in 0..<min(2, buffers.count) {
            let source = c == 0 ? inL : inR
            if let d = buffers[c].mData { memcpy(d, source, bytes) } else { buffers[c].mData = UnsafeMutableRawPointer(source) }
            buffers[c].mDataByteSize = UInt32(bytes)
        }
        return noErr
    }

    /// One block, interleaved stereo in and out.
    func render(_ input: UnsafePointer<Float>, _ output: UnsafeMutablePointer<Float>) -> Bool {
        let n = VocalSource.block
        for f in 0..<n { inL[f] = input[f * 2]; inR[f] = input[f * 2 + 1] }
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(outL))
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(n * 4), mData: UnsafeMutableRawPointer(outR))
        var stamp = AudioTimeStamp()
        stamp.mSampleTime = time; stamp.mFlags = .sampleTimeValid
        var flags = AudioUnitRenderActionFlags()
        guard AudioUnitRender(unit, &flags, &stamp, 0, UInt32(n), list.unsafeMutablePointer) == noErr,
              let l = list[0].mData?.assumingMemoryBound(to: Float.self), let r = list[1].mData?.assumingMemoryBound(to: Float.self) else { return false }
        time += Double(n)
        for f in 0..<n { output[f * 2] = l[f]; output[f * 2 + 1] = r[f] }
        return true
    }
}
#endif
