import AVFAudio
import AudioToolbox
import CoreAudio
import Combine
import os

/// Controls the single sound source shared by all views of a flight.
@MainActor
final class FlightAudio: ObservableObject {
    private let engine: AVAudioEngine
    private let cabin = CabinSound()
    private var source: AVAudioSourceNode?
    private var previousPhase: FlightPhase?
    private var shutdown: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var wantsPlayback = false
    private var startFailed = false
    private var configurationChange: AnyCancellable?
    private var routeListener: OutputPropertyListener?
    private var deviceListeners: [OutputPropertyListener] = []
    private var observedDevice: AudioDeviceID?
    @Published private(set) var outputNotice: String?

    init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        configurationChange = NotificationCenter.default
            .publisher(for: .AVAudioEngineConfigurationChange, object: engine)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.outputConfigurationChanged() }
        if !engine.isInManualRenderingMode {
            routeListener = OutputPropertyListener(object: AudioObjectID(kAudioObjectSystemObject),
                selector: kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal
            ) { [weak self] in self?.outputConfigurationChanged() }
            refreshOutputNotice()
        }
    }

    func update(phase: FlightPhase, speedKmh: Double, altitudeMeters: Double, progress: Double, volume: Double) {
        let starting = (previousPhase == .ticket || previousPhase == .planning) && phase == .flying
        previousPhase = phase
        wantsPlayback = phase == .flying && volume.isFinite && volume > 0
        guard wantsPlayback else {
            silence()
            return
        }
        shutdown?.cancel()
        shutdown = nil
        cabin.update(speedKmh: speedKmh, altitudeMeters: altitudeMeters, progress: progress,
                     volume: min(1, volume), chime: starting)
        if engine.isRunning {
            // The default-device notification can arrive before the output unit adopts its new route.
            if !engine.isInManualRenderingMode, currentOutputDevice() != observedDevice { refreshOutputNotice() }
        } else {
            startIfNeeded()
        }
    }

    private func outputConfigurationChanged() {
        retry?.cancel()
        retry = nil
        startIfNeeded()
        refreshOutputNotice()
    }

    private func startIfNeeded() {
        guard wantsPlayback, !engine.isRunning, retry == nil else { return }
        if !engine.isInManualRenderingMode, currentOutputDevice() == kAudioObjectUnknown {
            refreshOutputNotice()
            return
        }
        if source == nil {
            let format = AVAudioFormat(standardFormatWithSampleRate: CabinSound.sampleRate, channels: 2)!
            let node = AVAudioSourceNode(format: format) { [cabin] isSilence, _, frameCount, bufferList in
                let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
                guard buffers.count == 2,
                      let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                      let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                    return kAudio_ParamError
                }
                cabin.render(left: left, right: right, count: Int(frameCount))
                isSilence.pointee = false
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            source = node
        }
        do {
            try engine.start()
            startFailed = false
        } catch {
            if !startFailed {
                Logger(subsystem: "studio.lockedinflight.mac", category: "Audio")
                    .error("Audioausgabe konnte nicht starten: \(error.localizedDescription, privacy: .public)")
            }
            startFailed = true
            // A route can take time to become available, even with no further flight timer updates.
            retry = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { return }
                self.retry = nil
                self.startIfNeeded()
            }
        }
        refreshOutputNotice()
    }

    func stop() {
        previousPhase = nil
        wantsPlayback = false
        silence()
    }

    private func silence() {
        retry?.cancel()
        retry = nil
        if startFailed {
            startFailed = false
            refreshOutputNotice()
        }
        cabin.silence()
        guard engine.isRunning, shutdown == nil else { return }
        shutdown = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            engine.stop()
            shutdown = nil
            refreshOutputNotice()
        }
    }

    private func refreshOutputNotice() {
        guard !engine.isInManualRenderingMode else { return }
        let device = currentOutputDevice()
        if device != observedDevice {
            observedDevice = device
            deviceListeners.removeAll()
            if let device, device != kAudioObjectUnknown {
                deviceListeners = [kAudioDevicePropertyMute, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   kAudioDevicePropertyVolumeScalar].compactMap { selector in
                    OutputPropertyListener(object: device, selector: selector, scope: kAudioDevicePropertyScopeOutput
                    ) { [weak self] in self?.refreshOutputNotice() }
                }
            }
        }

        let notice: String?
        if device == kAudioObjectUnknown {
            notice = "Kein Audioausgabegerät verfügbar."
        } else if startFailed {
            notice = "Audioausgabe unterbrochen. Erneuter Verbindungsversuch läuft."
        } else if let device {
            let scope = kAudioDevicePropertyScopeOutput
            let mute: UInt32? = Self.property(device, kAudioDevicePropertyMute, scope: scope)
            let level: Float32? = Self.property(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope)
                ?? Self.property(device, kAudioDevicePropertyVolumeScalar, scope: scope)
            if mute == 1 {
                notice = "Die Mac-Ausgabe ist stummgeschaltet."
            } else if level == 0 {
                notice = "Die Mac-Lautstärke steht auf 0 %."
            } else {
                notice = nil
            }
        } else {
            notice = nil
        }
        if outputNotice != notice { outputNotice = notice }
    }

    private func currentOutputDevice() -> AudioDeviceID? {
        if engine.isRunning, let outputUnit = engine.outputNode.audioUnit {
            var device = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout.size(ofValue: device))
            if AudioUnitGetProperty(outputUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                    0, &device, &size) == noErr {
                return device
            }
        }
        return Self.property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice,
                             scope: kAudioObjectPropertyScopeGlobal)
    }

    private static func property<T: Numeric>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                              scope: AudioObjectPropertyScope) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? value : nil
    }
}

/// Owns the exact property address and block required to unregister a HAL listener.
private final class OutputPropertyListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(object: AudioObjectID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope,
          changed: @escaping @MainActor () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { changed() } }
        guard AudioObjectHasProperty(object, &address),
              AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return nil }
        self.object = object
        self.address = address
        self.block = block
    }

    deinit { AudioObjectRemovePropertyListenerBlock(object, &address, .main, block) }
}

/// One hardware render thread owns all oscillator and filter state. The main thread
/// publishes one small target per model update; the render callback never waits.
final class CabinSound {
    static let sampleRate = 44_100.0

    private struct Mix {
        var gain: Float = 0
        var thrust: Float = 0.42
        var air: Float = 0.2
        var wheels: Float = 0
        var chime: UInt = 0
    }

    /// Band-pass resonances of filtered engine and ventilation noise heard in a cabin.
    private struct Band {
        let feed: Float
        let a1: Float
        let a2: Float
        var delay1: Float = 0
        var delay2: Float = 0

        init(hz: Double, q: Double) {
            let angle = 2 * Double.pi * hz / CabinSound.sampleRate
            let alpha = sin(angle) / (2 * q)
            feed = Float(alpha / (1 + alpha))
            a1 = Float(-2 * cos(angle) / (1 + alpha))
            a2 = Float((1 - alpha) / (1 + alpha))
        }

        mutating func sample(_ input: Float) -> Float {
            let output = feed * input + delay1
            delay1 = delay2 - a1 * output
            delay2 = -feed * input - a2 * output
            return output
        }
    }

    private struct Channel {
        var seed: UInt32
        var body = Band(hz: 145, q: 1.05)
        var duct = Band(hz: 274, q: 1.05)
        var wheels = Band(hz: 55, q: 0.8)
        var airflow = Band(hz: 480, q: 0.72)
        var lining: Float = 0
        var cabinLow1: Float = 0
        var cabinLow2: Float = 0

        mutating func noise() -> Float {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            return Float(Int32(bitPattern: seed)) * (1 / 2_147_483_648)
        }

        mutating func sample(noise: Float, rotor: Float, thrust: Float, air: Float, roll: Float) -> Float {
            // The cabin lining attenuates the upper frequencies of the fan and airflow.
            lining += 0.094 * (noise - lining)
            let engine = body.sample(lining) * (0.57 + 1.05 * thrust)
            let vents = duct.sample(lining) * (0.36 + 0.36 * air)
            let wind = airflow.sample(lining) * (0.045 + 0.13 * air)
            let runway = wheels.sample(noise) * roll * 0.83
            let interior = engine + vents + wind + runway + rotor * (0.018 + 0.041 * thrust)
            cabinLow1 += 0.0754 * (interior - cabinLow1)
            cabinLow2 += 0.0754 * (cabinLow1 - cabinLow2)
            return 0.79 * cabinLow2
        }
    }

    private let targets = OSAllocatedUnfairLock(initialState: Mix())
    private var requested = Mix()
    private var mix = Mix()
    private var leftChannel = Channel(seed: 0x916adf15)
    private var rightChannel = Channel(seed: 0x86ab134f)
    private var leftPhase = 0.0
    private var rightPhase = 0.15
    private var breathingPhase = 0.0
    private var chimeFrame = 32_000
    private let table: [Float] = (0...2048).map { Float(sin(Double($0) * 2 * .pi / 2048)) }

    private static func ramp(_ low: Double, _ high: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }

    func update(speedKmh speed: Double, altitudeMeters height: Double, progress: Double, volume: Double, chime: Bool) {
        let departure = 1 - Self.ramp(0.035, 0.25, progress)
        let approach = Self.ramp(0.66, 0.98, progress)
        let rolling = (1 - Self.ramp(1, 55, height)) * Self.ramp(3, 160, speed)
        let thrust = 0.32 + 0.25 * Self.ramp(0, 660, speed)
            + departure * (0.12 + 0.43 * Self.ramp(0, 135, speed)) - approach * 0.13
            + rolling * approach * 0.22
        let air = 0.18 + 0.58 * Self.ramp(40, 760, speed) + 0.24 * Self.ramp(0, 6800, height)
        targets.withLock {
            $0.thrust = Float(thrust)
            $0.air = Float(air)
            $0.wheels = Float(rolling)
            $0.gain = Float(volume)
            if chime { $0.chime &+= 1 }
        }
    }

    func silence() {
        targets.withLock { $0.gain = 0 }
    }

    private func wave(_ phase: Double) -> Float {
        let position = phase * 2048
        let index = Int(position)
        let base = index & 2047
        return table[base] + Float(position - Double(index)) * (table[base + 1] - table[base])
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, count: Int) {
        if let latest = targets.withLockIfAvailable({ $0 }) { requested = latest }
        if mix.chime != requested.chime {
            mix.chime = requested.chime
            if requested.gain > 0 { chimeFrame = 0 }
        }
        for frame in 0..<count {
            // Envelopes have a 35 ms gain time constant and a half-second engine spool.
            mix.gain += (requested.gain - mix.gain) * 0.000648
            mix.thrust += (requested.thrust - mix.thrust) * 0.0000454
            mix.air += (requested.air - mix.air) * 0.0000454
            mix.wheels += (requested.wheels - mix.wheels) * 0.00017
            let breath = wave(breathingPhase)
            let frequency = 41 + 32 * Double(mix.thrust)
            leftPhase += frequency / Self.sampleRate
            rightPhase += frequency * (1.006 + 0.002 * Double(breath)) / Self.sampleRate
            breathingPhase += 0.117 / Self.sampleRate
            if leftPhase >= 1 { leftPhase -= 1 }
            if rightPhase >= 1 { rightPhase -= 1 }
            if breathingPhase >= 1 { breathingPhase -= 1 }
            // Weak engine orders sit inside the broadband noise. Two close fan speeds
            // naturally produce the slow fluctuation of a twin-engine cabin.
            let fanL = wave(leftPhase * 2) + 0.19 * wave(leftPhase * 4) + 0.09 * wave(leftPhase)
            let fanR = wave(rightPhase * 2) + 0.19 * wave(rightPhase * 4) + 0.09 * wave(rightPhase)
            let l = leftChannel.noise(), r = rightChannel.noise()
            let cabinL = leftChannel.sample(noise: l + 0.145 * r, rotor: fanL + 0.17 * fanR,
                                            thrust: mix.thrust, air: mix.air, roll: mix.wheels)
            let cabinR = rightChannel.sample(noise: r + 0.145 * l, rotor: fanR + 0.17 * fanL,
                                             thrust: mix.thrust, air: mix.air, roll: mix.wheels)
            var signal: Float = 0
            if chimeFrame < 28_000 {
                let t = Double(chimeFrame) / Self.sampleRate
                // A felt strike on a quiet two-partial cabin bell.
                let envelope = Float((1 - exp(-140 * t)) * exp(-9 * t))
                signal = 0.17 * envelope * (wave(454 * t) + 0.12 * wave(909 * t))
                chimeFrame += 1
            }
            left[frame] = mix.gain * (cabinL + signal)
            right[frame] = mix.gain * (cabinR + signal)
        }
    }
}
