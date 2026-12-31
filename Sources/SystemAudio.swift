import Foundation
import CoreAudio
import os

/// Local system output only. Control start/stop from one queue. Audio is
/// delivered on a separate serial queue, never on Core Audio's I/O thread.
@available(macOS 14.2, *)
final class SystemAudio {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioDeviceIOProcID?
    private var running = false
    private var wake: DispatchSourceUserDataAdd?
    private var rateListener: AudioObjectPropertyListenerBlock?
    private let worker = DispatchQueue(label: "whale.piano.audio", qos: .userInitiated)

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw Failure("\(action)失败（\(status)）。请检查「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中的系统音频权限，然后重新打开应用。")
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func ownProcess() -> [AudioObjectID] {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: object))
        var property = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let result = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property,
                                                UInt32(MemoryLayout.size(ofValue: pid)), &pid, &size, &object)
        return result == noErr && object != kAudioObjectUnknown ? [object] : []
    }

    private static func sampleRate(of device: AudioObjectID) -> Double? {
        var property = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Double = 0
        var size = UInt32(MemoryLayout.size(ofValue: rate))
        let result = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &rate)
        return result == noErr && rate.isFinite && rate > 0 ? rate : nil
    }

    // Allocate on the worker, never in the I/O callback. Backpressure drops
    // stale audio instead of accumulating seconds of delay.
    private struct Batch {
        let capacity: Int
        var rate: Double
        var samples: [Float] = []
        init(rate: Double) {
            self.rate = rate
            capacity = max(8192, Int(rate / 8))
            samples.reserveCapacity(capacity)
        }

        mutating func append(_ input: AudioBuffer) {
            guard let data = input.mData, input.mNumberChannels > 0 else { return }
            let channels = Int(input.mNumberChannels)
            let frames = Int(input.mDataByteSize) / MemoryLayout<Float>.stride / channels
            let count = min(frames, capacity)
            if samples.count + count > capacity { samples.removeAll(keepingCapacity: true) }
            let source = data.assumingMemoryBound(to: Float.self) + (frames - count) * channels
            if channels == 1 {
                samples.append(contentsOf: UnsafeBufferPointer(start: source, count: count))
            } else {
                for i in 0..<count {
                    var sum: Float = 0
                    for j in 0..<channels { sum += source[i * channels + j] }
                    samples.append(sum / Float(channels))
                }
            }
        }
    }

    func start(handler: @escaping ([Float], Double) -> Void) throws {
        stop()
        do {
            let excluded = Self.ownProcess()
            let description = CATapDescription(monoGlobalTapButExcludeProcesses: excluded)
            description.name = "鲸鱼娘 · 系统声音"
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = .unmuted
            if #available(macOS 26.0, *), excluded.isEmpty, let bundle = Bundle.main.bundleIdentifier {
                description.bundleIDs = [bundle]
            }
            try Self.check(AudioHardwareCreateProcessTap(description, &tap), "连接系统音频")

            var format = AudioStreamBasicDescription()
            var property = Self.address(kAudioTapPropertyFormat)
            var size = UInt32(MemoryLayout.size(ofValue: format))
            try Self.check(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &format), "读取声音格式")
            guard format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBitsPerChannel == 32 else {
                throw Failure("当前输出格式无法分析。请切换到内置扬声器或耳机后重试。")
            }

            // The sole input is this tap. Do not attach a physical input or
            // make the aggregate a candidate for system default output.
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "鲸鱼娘 · 旋律分析",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ] as [String: Any]]
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "创建音频通道")
            let rate = Self.sampleRate(of: device) ?? format.mSampleRate
            guard rate > 0, rate.isFinite else { throw Failure("无法读取系统采样率，请重新开始。") }

            let batch = OSAllocatedUnfairLock(initialState: Batch(rate: rate))
            let capacity = batch.withLock { $0.capacity }
            let source = DispatchSource.makeUserDataAddSource(queue: worker)
            source.setEventHandler {
                var samples: [Float] = []
                samples.reserveCapacity(capacity)
                let current = batch.withLockUnchecked { state in
                    swap(&state.samples, &samples)
                    return state.rate
                }
                if !samples.isEmpty { handler(samples, current) }
            }
            source.activate()
            wake = source

            let id = device
            let listener: AudioObjectPropertyListenerBlock = { _, _ in
                guard let newRate = Self.sampleRate(of: id) else { return }
                batch.withLock { state in
                    if state.rate != newRate {
                        state.samples.removeAll(keepingCapacity: true)
                        state.rate = newRate
                    }
                }
            }
            var rateProperty = Self.address(kAudioDevicePropertyNominalSampleRate)
            if AudioObjectAddPropertyListenerBlock(id, &rateProperty, worker, listener) == noErr {
                rateListener = listener
            }

            let result = AudioDeviceCreateIOProcIDWithBlock(&io, id, nil) { _, input, _, _, _ in
                guard input.pointee.mNumberBuffers > 0 else { return }
                let copied = batch.withLockIfAvailableUnchecked { state -> Bool in
                    state.append(input.pointee.mBuffers)
                    return !state.samples.isEmpty
                }
                if copied == true { source.add(data: 1) }
            }
            try Self.check(result, "连接音频处理")
            guard let io else { throw Failure("无法初始化音频处理，请重新开始。") }
            try Self.check(AudioDeviceStart(id, io), "启动系统音频")
            running = true
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let io {
            if running { AudioDeviceStop(device, io) }
            AudioDeviceDestroyIOProcID(device, io)
            self.io = nil
        }
        running = false
        wake?.cancel()
        wake = nil
        if let listener = rateListener {
            var property = Self.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(device, &property, worker, listener)
            rateListener = nil
        }
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }
}
