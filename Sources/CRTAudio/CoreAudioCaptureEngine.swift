import AVFoundation
import CoreAudio
import CRTCore
import Foundation
import os

/// Selectable audio source for `crt`.
public enum AudioInputSourceKind: Equatable, Sendable {
    /// macOS 14.2+ driverless CoreAudio Process Tap targeting Rekordbox (or system mix fallback).
    case rekordboxProcessTap
    /// Standard CoreAudio / AVAudioEngine hardware input (CDJ mixer booth/rec-out or BlackHole).
    case hardwareInput(deviceName: String?)
}

/// What the engine is actually capturing right now.
public enum CaptureTarget: String, Sendable {
    case none
    /// Rekordbox's own audio (process tap on its processes).
    case rekordbox
    /// Every app's audio: the process-tap fallback while Rekordbox isn't producing audio.
    case systemMix
    /// A hardware input (line-in / interface).
    case lineIn
}

/// Real-time audio capture engine bridging either a macOS 14.2+ CoreAudio Process Tap
/// (driverless Rekordbox capture) or a hardware line-in into `AudioAnalyzerDSP` and lock-free TripleBuffers.
public final class CoreAudioCaptureEngine: @unchecked Sendable {
    public let analysisBuffer = TripleBuffer<AudioAnalysisSnapshot>(initialValue: .zero)
    public let textureBuffer = TripleBuffer<AudioTexturePayload>(initialValue: .empty)
    /// Onset-strength history for the audio-detected beat clock.
    public let onsetHistory = OnsetHistory()
    /// Kick / snare / bass per frame, for the clock's downbeat detection.
    public let beatFeatures = BeatFeatureHistory()

    private let dsp = AudioAnalyzerDSP()
    private var activeSource: AudioInputSourceKind = .rekordboxProcessTap

    // CoreAudio Process Tap state
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var mixScratch: [Float] = Array(repeating: 0, count: 4096)
    /// Gets each captured buffer while a recording runs.
    private let recordingSink = OSAllocatedUnfairLock<AudioRecordingSink?>(initialState: nil)

    /// Starts (or with nil, stops) handing the captured audio to a recorder.
    public func setRecordingSink(_ sink: AudioRecordingSink?) {
        recordingSink.withLock { $0 = sink }
    }

    // Hardware Line-In fallback (CDJ mixer / audio interface / BlackHole)
    private var avEngine: AVAudioEngine?

    public private(set) var isRunning: Bool = false
    public private(set) var captureTarget: CaptureTarget = .none {
        didSet { if captureTarget != oldValue { onCaptureTargetChange?(captureTarget) } }
    }
    /// Called whenever `captureTarget` changes. The engine is driven from the main thread
    /// (and its process-list listener runs on the main queue), so this is called on main.
    public var onCaptureTargetChange: ((CaptureTarget) -> Void)?
    private var processListListener: AudioObjectPropertyListenerBlock?
    public private(set) var statusMessage: String = "Idle"

    public init() {
        dsp.onsetHistory = onsetHistory
        dsp.beatFeatures = beatFeatures
        installProcessListListener()
    }

    deinit {
        if let listener = processListListener {
            var address = Self.processListAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        stop()
    }

    public func start(source: AudioInputSourceKind = .rekordboxProcessTap) {
        stop()
        activeSource = source
        // Frames are timed by their position before the newest one, so a gap would skew them.
        onsetHistory.reset()
        beatFeatures.reset()

        switch source {
        case .rekordboxProcessTap:
            if #available(macOS 14.2, *) {
                do {
                    try startProcessTap()
                    isRunning = true
                } catch {
                    statusMessage = "Process Tap unavailable (\(error.localizedDescription)); falling back to hardware input"
                    startHardwareInput()
                }
            } else {
                statusMessage = "macOS 14.2+ required for Process Tap; using hardware input"
                startHardwareInput()
            }
        case .hardwareInput:
            startHardwareInput()
        }
    }

    public func stop() {
        if let proc = ioProcID, aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateDeviceID, proc)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
            ioProcID = nil
        }
        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if #available(macOS 14.2, *), tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        if let engine = avEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            avEngine = nil
        }
        isRunning = false
        captureTarget = .none
    }

    // MARK: - Following Rekordbox (re-tap when it starts or quits)

    private static var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    /// CoreAudio announces when apps start or stop using audio. If Rekordbox appears while we're
    /// on the system-mix fallback, re-tap it directly; if it disappears while tapped, fall back
    /// to the system mix (same as at startup), instead of capturing silence.
    private func installProcessListListener() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.processListChanged()
        }
        var address = Self.processListAddress
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr {
            processListListener = listener
        }
    }

    private func processListChanged() {
        guard #available(macOS 14.2, *), activeSource == .rekordboxProcessTap, isRunning else { return }
        let rekordboxPresent = !findAudioProcessObjects(matchingBundleSubstring: "rekordbox").isEmpty
        switch captureTarget {
        case .systemMix where rekordboxPresent, .rekordbox where !rekordboxPresent:
            start(source: .rekordboxProcessTap)
        default:
            break
        }
    }

    // MARK: - macOS 14.2+ CoreAudio Process Tap (Zero Virtual Drivers)

    @available(macOS 14.2, *)
    private func startProcessTap() throws {
        // Attempt to target Rekordbox specifically; otherwise tap global stereo mix
        let rekordboxObjects = findAudioProcessObjects(matchingBundleSubstring: "rekordbox")
        let tapDescription: CATapDescription
        if !rekordboxObjects.isEmpty {
            tapDescription = CATapDescription(stereoMixdownOfProcesses: rekordboxObjects)
            statusMessage = "Tapped Rekordbox directly (CoreAudio Process Tap)"
        } else {
            tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            statusMessage = "Tapped System Audio (switches to Rekordbox when it starts)"
        }
        let target: CaptureTarget = rekordboxObjects.isEmpty ? .systemMix : .rekordbox

        tapDescription.name = "CRT_Rekordbox_Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .unmuted

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr else {
            throw NSError(domain: "CRTAudio", code: Int(tapStatus), userInfo: [
                NSLocalizedDescriptionKey: "AudioHardwareCreateProcessTap failed (\(tapStatus))"
            ])
        }
        self.tapID = createdTapID

        // Wrap the tap in a private CoreAudio Aggregate Device so we can attach an IOProc
        let aggregateUID = "local.dj.crt.tap.\(UUID().uuidString)"
        let aggregateDict: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "CRT Audio Tap Device",
            kAudioAggregateDeviceUIDKey as String: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapDescription.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var aggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDict as CFDictionary, &aggID)
        guard aggStatus == noErr else {
            AudioHardwareDestroyProcessTap(createdTapID)
            self.tapID = AudioObjectID(kAudioObjectUnknown)
            throw NSError(domain: "CRTAudio", code: Int(aggStatus), userInfo: [
                NSLocalizedDescriptionKey: "AudioHardwareCreateAggregateDevice failed (\(aggStatus))"
            ])
        }
        self.aggregateDeviceID = aggID

        // Read actual nominal sample rate of the aggregate tap device
        let sampleRate = queryNominalSampleRate(deviceID: aggID) ?? 48_000.0

        var procID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { [weak self] _, inInputData, inInputTime, _, _ in
            guard let self = self else { return }
            self.handleCoreAudioBufferList(
                inInputData,
                sampleRate: sampleRate,
                timestamp: inInputTime.pointee.mSampleTime / sampleRate
            )
        }
        guard ioStatus == noErr, let validProc = procID else {
            stop()
            throw NSError(domain: "CRTAudio", code: Int(ioStatus), userInfo: [
                NSLocalizedDescriptionKey: "AudioDeviceCreateIOProcIDWithBlock failed (\(ioStatus))"
            ])
        }
        self.ioProcID = validProc

        let startStatus = AudioDeviceStart(aggID, validProc)
        guard startStatus == noErr else {
            stop()
            throw NSError(domain: "CRTAudio", code: Int(startStatus), userInfo: [
                NSLocalizedDescriptionKey: "AudioDeviceStart failed (\(startStatus))"
            ])
        }
        captureTarget = target
    }

    private func handleCoreAudioBufferList(
        _ bufferListPtr: UnsafePointer<AudioBufferList>,
        sampleRate: Double,
        timestamp: Double
    ) {
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPtr))
        guard let firstBuf = bufferList.first, let rawData = firstBuf.mData else { return }

        let channels = max(1, Int(firstBuf.mNumberChannels))
        let floatCount = Int(firstBuf.mDataByteSize) / MemoryLayout<Float>.size
        let frameCount = min(floatCount / channels, mixScratch.count)
        guard frameCount > 0 else { return }

        if let sink = recordingSink.withLock({ $0 }) {
            let asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
            sink.appendAudio(bufferListPtr, frames: frameCount, format: asbd)
        }

        let samples = rawData.assumingMemoryBound(to: Float.self)
        if channels == 1 {
            if dsp.process(samples: samples, count: frameCount, sampleRate: sampleRate, timestamp: timestamp) {
                analysisBuffer.publish(dsp.latestSnapshot)
                textureBuffer.publish(dsp.latestTexturePayload)
            }
        } else {
            // Mix down interleaved stereo -> mono into pre-allocated scratch buffer
            let invCh = 1.0 / Float(channels)
            for f in 0..<frameCount {
                var sum: Float = 0
                for c in 0..<channels {
                    sum += samples[f * channels + c]
                }
                mixScratch[f] = sum * invCh
            }
            mixScratch.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                if dsp.process(samples: base, count: frameCount, sampleRate: sampleRate, timestamp: timestamp) {
                    analysisBuffer.publish(dsp.latestSnapshot)
                    textureBuffer.publish(dsp.latestTexturePayload)
                }
            }
        }
    }

    // MARK: - Hardware Input (CDJ Mixer Rec Out / Line-In / BlackHole)

    /// Frames in the last block the line-in tap delivered (0 before the first). The tap asks
    /// for 256 but AVAudioEngine decides; this is what it actually gives, for diagnostics.
    public var lineInBlockSize: Int { lineInBlockFrames.withLock { $0 } }
    private let lineInBlockFrames = OSAllocatedUnfairLock(initialState: 0)

    private func startHardwareInput() {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            statusMessage = "No hardware audio input available"
            return
        }

        input.installTap(onBus: 0, bufferSize: 256, format: format) { [weak self] buffer, time in
            guard let self = self, let chData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            self.lineInBlockFrames.withLock { $0 = frameCount }
            if let sink = self.recordingSink.withLock({ $0 }) {
                sink.appendAudio(buffer.audioBufferList, frames: frameCount, format: format.streamDescription.pointee)
            }
            let timestamp = Double(time.sampleTime) / format.sampleRate
            if self.dsp.process(samples: chData[0], count: frameCount, sampleRate: format.sampleRate, timestamp: timestamp) {
                self.analysisBuffer.publish(self.dsp.latestSnapshot)
                self.textureBuffer.publish(self.dsp.latestTexturePayload)
            }
        }

        do {
            try engine.start()
            self.avEngine = engine
            self.isRunning = true
            self.captureTarget = .lineIn
            self.statusMessage = "Hardware Audio Input (\(Int(format.sampleRate)) Hz)"
        } catch {
            self.statusMessage = "Audio Input failed: \(error.localizedDescription)"
        }
    }

    // MARK: - CoreAudio HAL Discovery Helpers

    private func queryNominalSampleRate(deviceID: AudioObjectID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 48_000.0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return status == noErr ? rate : nil
    }

    @available(macOS 14.2, *)
    private func findAudioProcessObjects(matchingBundleSubstring substring: String) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processIDs = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &processIDs) == noErr else {
            return []
        }

        var matched: [AudioObjectID] = []
        for objID in processIDs {
            var bundleAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfBundle: Unmanaged<CFString>?
            var propSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(objID, &bundleAddr, 0, nil, &propSize, &cfBundle) == noErr,
               let bundleID = cfBundle?.takeRetainedValue() as String?,
               bundleID.localizedCaseInsensitiveContains(substring) {
                matched.append(objID)
            }
        }
        return matched
    }
}
