import AVFAudio
import Foundation

/// Exercises the app's graph in Core Audio's offline mode. No sound goes to a speaker.
@main
struct FlightAudioCheck {
    @MainActor
    private final class Session {
        let engine = AVAudioEngine()
        let audio: FlightAudio
        let buffer: AVAudioPCMBuffer

        init() throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: CabinSound.sampleRate, channels: 2)!
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            audio = FlightAudio(engine: engine)
            buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        }

        func set(_ phase: FlightPhase, volume: Double = 1, speed: Double = 720,
                 altitude: Double = 7400, progress: Double = 0.45) {
            audio.update(phase: phase, speedKmh: speed, altitudeMeters: altitude,
                         progress: progress, volume: volume)
        }

        func render(_ count: Int) throws -> (left: [Float], right: [Float]) {
            var left: [Float] = [], right: [Float] = []
            left.reserveCapacity(count)
            right.reserveCapacity(count)
            while left.count < count {
                let size = AVAudioFrameCount(min(Int(buffer.frameCapacity), count - left.count))
                precondition(engine.isRunning)
                let status = try engine.renderOffline(size, to: buffer)
                precondition(status == .success && buffer.frameLength == size)
                let channels = buffer.floatChannelData!
                left.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: Int(size)))
                right.append(contentsOf: UnsafeBufferPointer(start: channels[1], count: Int(size)))
            }
            return (left, right)
        }
    }

    private static func rms(_ samples: [Float]) -> Float {
        sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
    }

    private static func bellLevel(_ samples: [Float]) -> Double {
        var real = 0.0, imaginary = 0.0
        for (frame, sample) in samples.prefix(12_000).enumerated() {
            let angle = Double(frame) * 2 * .pi * 454 / CabinSound.sampleRate
            real += Double(sample) * cos(angle)
            imaginary += Double(sample) * sin(angle)
        }
        return hypot(real, imaginary) / Double(min(samples.count, 12_000))
    }

    @MainActor static func main() async throws {
        let boarded = try Session()
        let restored = try Session()
        let silentBoarding = try Session()
        let directBoarding = try Session()
        directBoarding.set(.planning)
        directBoarding.set(.flying)
        for session in [boarded, silentBoarding] {
            session.set(.planning)
            session.set(.ticket)
            precondition(!session.engine.isRunning)
        }
        silentBoarding.set(.flying, volume: 0)
        precondition(!silentBoarding.engine.isRunning)
        for session in [boarded, restored, silentBoarding] { session.set(.flying) }

        let start = try boarded.render(44_100)
        let direct = try directBoarding.render(44_100)
        precondition(rms(zip(direct.left, start.left).map(-)) < 0.00001,
                     "Skipping the ticket check still boards exactly once.")
        directBoarding.audio.stop()
        let cruise = try restored.render(44_100)
        let unmuted = try silentBoarding.render(44_100)
        let bell = zip(start.left, cruise.left).map(-)
        precondition(rms(Array(bell.prefix(12_000))) > 0.009, "New boarding must sound its cabin chime.")
        precondition(rms(Array(bell.suffix(8_000))) < 0.00001, "The chime must decay.")
        precondition(rms(zip(cruise.left, unmuted.left).map(-)) < 0.00001,
                     "Restoring or unmuting an existing flight must not play a start chime.")
        precondition((0.025...0.22).contains(rms(cruise.left)))
        precondition(rms(zip(cruise.left, cruise.right).map(-)) > 0.03, "Cabin channels must differ.")
        precondition(cruise.left.allSatisfy { $0.isFinite && abs($0) < 0.95 })

        for session in [boarded, restored] { session.set(.paused) }
        _ = try boarded.render(16_000)
        let tail = try restored.render(16_000)
        precondition(rms(Array(tail.left.suffix(1000))) < 0.00002, "Pausing must fade to silence.")
        for session in [boarded, restored] { session.set(.flying) }
        let resume = try boarded.render(12_000)
        let continued = try restored.render(12_000)
        precondition(rms(zip(resume.left, continued.left).map(-)) < 0.00001)
        precondition(bellLevel(resume.left) < 0.35 * bellLevel(start.left), "Resume must not ring the bell.")
        boarded.set(.flying, volume: 0.5)
        let quieter = try boarded.render(20_000)
        let louder = try restored.render(20_000)
        let ratio = rms(Array(quieter.left.suffix(2000))) / rms(Array(louder.left.suffix(2000)))
        precondition(abs(ratio - 0.5) < 0.002)

        restored.set(.flying, speed: 190, altitude: 0, progress: 0.005)
        let takeoff = try restored.render(120_000)
        restored.set(.flying, speed: 245, altitude: 600, progress: 0.95)
        let approach = try restored.render(120_000)
        let phaseRatio = rms(Array(takeoff.left.suffix(22_050))) / rms(Array(approach.left.suffix(22_050)))
        precondition(phaseRatio > 1.45, "Engines on the takeoff roll should sound stronger than on approach.")

        boarded.set(.arrived)
        restored.set(.flying, volume: 0)
        silentBoarding.audio.stop()
        try await Task.sleep(for: .milliseconds(450))
        precondition(!boarded.engine.isRunning && !restored.engine.isRunning && !silentBoarding.engine.isRunning)
        boarded.set(.planning)
        boarded.set(.ticket)
        boarded.set(.flying, speed: 180, altitude: 0, progress: 0.001)
        precondition(boarded.engine.isRunning)
        let roll = try boarded.render(44_100)
        precondition(rms(roll.left) > 0.035)
        // A headset can change the hardware format while the timer is suspended. From this
        // point the app receives only the engine's configuration notification, no flight tick.
        boarded.engine.stop()
        let headset = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        try boarded.engine.enableManualRenderingMode(.offline, format: headset, maximumFrameCount: 512)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: boarded.engine)
        try await Task.sleep(for: .milliseconds(60))
        precondition(boarded.engine.isRunning, "An active flight must recover after an output change.")
        let mono = AVAudioPCMBuffer(pcmFormat: headset, frameCapacity: 512)!
        var switchedOutput: [Float] = []
        for _ in 0..<48 {
            let status = try boarded.engine.renderOffline(512, to: mono)
            precondition(status == .success && mono.frameLength == 512)
            switchedOutput += UnsafeBufferPointer(start: mono.floatChannelData![0], count: Int(mono.frameLength))
        }
        precondition(rms(switchedOutput) > 0.02, "The new mono 48 kHz output must carry the cabin sound.")
        boarded.set(.paused)
        boarded.engine.stop()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: boarded.engine)
        try await Task.sleep(for: .milliseconds(60))
        precondition(!boarded.engine.isRunning, "An output change must respect pause.")
        boarded.set(.flying, volume: 0)
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: boarded.engine)
        try await Task.sleep(for: .milliseconds(60))
        precondition(!boarded.engine.isRunning, "An output change must respect mute.")
        boarded.audio.stop()
        print("Offline stereo, cabin levels, boarding, pause, mute, next departure and 48 kHz mono route recovery passed.")
    }
}
