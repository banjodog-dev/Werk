import Foundation
import AVFoundation

/// Sounds the rest-done chime through an audio session instead of the notification channel.
///
/// Notification sounds obey the ring/silent switch: with the phone silenced the "Rest complete"
/// notification lands mute — AirPods or not — and `.timeSensitive` only breaks through Focus, not
/// through silent. A `.playback` audio session ignores the switch and routes to connected
/// headphones, and with the `audio` background mode an actively-playing session keeps the app
/// running while the screen is locked. So for the duration of a rest we loop an inaudible
/// keep-alive player (mixed with the user's music, which keeps playing) and schedule the chime on
/// the audio device clock, so it sounds at the exact end of the rest — locked and silenced or not.
///
/// The scheduled local notification stays in place as the lock-screen banner and as the audible
/// fallback for the cases the session can't cover: the app killed mid-rest, the session torn down
/// while suspended, a phone call interrupting it, or activation failing outright.
///
/// Both sounds are synthesised in memory (`AVAudioPlayer(data:)`) — no bundled audio assets.
@MainActor
enum RestChime {
    private static var keepAlive: AVAudioPlayer?
    private static var chime: AVAudioPlayer?
    private static var teardown: Task<Void, Never>?

    /// Activate the session and arm the chime for `endDate`. Called when a rest starts, and again
    /// on foreground resync — where it also revives the session if iOS tore it down while the app
    /// was suspended (re-activation and a re-issued `play` on already-playing players are no-ops).
    static func begin(endDate: Date) {
        teardown?.cancel(); teardown = nil
        do {
            // .mixWithOthers: never pause the user's music or podcast — the chime plays over it.
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            return   // no session — the scheduled notification remains the (visual) alert
        }
        if keepAlive == nil, let player = try? AVAudioPlayer(data: silence) {
            player.numberOfLoops = -1
            keepAlive = player
        }
        if chime == nil { chime = try? AVAudioPlayer(data: chimeSound) }
        keepAlive?.play()
        schedule(endDate: endDate)
    }

    /// Re-arm the chime for a moved end (±15s adjustments). No-op if `begin` never succeeded.
    static func schedule(endDate: Date) {
        guard let chime else { return }
        chime.stop()
        chime.currentTime = 0
        let delay = endDate.timeIntervalSinceNow
        guard delay > 0 else { return }
        // Scheduling on the audio device clock is what makes the chime land on time: it fires
        // inside the audio engine at the precise instant, independent of run-loop timers.
        chime.play(atTime: chime.deviceCurrentTime + delay)
    }

    /// The rest hit zero. Normally the device-clock schedule is already sounding; the re-trigger
    /// covers a mid-rest route change (connecting/removing AirPods pauses players and drops the
    /// schedule). Afterwards, release the session once the chime has rung out.
    static func finish() {
        guard let chime else { return }
        try? AVAudioSession.sharedInstance().setActive(true)   // no-op if already active
        if !chime.isPlaying {
            chime.currentTime = 0
            chime.play()
        }
        endSession(after: chime.duration + 0.5)
    }

    /// Rest skipped or abandoned — silence everything and give the session back immediately.
    static func cancel() {
        chime?.stop()
        endSession(after: 0)
    }

    private static func endSession(after delay: TimeInterval) {
        teardown?.cancel()
        teardown = Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }   // a new rest reclaimed the session
            keepAlive?.stop()
            chime?.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Synthesised sounds

    /// One second of 16-bit silence, looped so the session (and therefore the backgrounded app)
    /// counts as actively playing for the whole rest.
    private static let silence: Data = wav(samples: [Float](repeating: 0, count: 44_100))

    /// Bright two-note ascending chime (A5 → E6) with a soft decay and a quiet octave overtone —
    /// cuts through gym noise and music without being harsh.
    private static let chimeSound: Data = {
        let rate = 44_100.0
        var samples = [Float](repeating: 0, count: Int(1.4 * rate))
        for (start, frequency) in [(0.0, 880.0), (0.24, 1318.51)] {
            let first = Int(start * rate)
            for i in first..<samples.count {
                let t = Double(i - first) / rate
                let envelope = exp(-4.0 * t)
                let tone = sin(2 * .pi * frequency * t) + 0.3 * sin(4 * .pi * frequency * t)
                samples[i] += Float(0.4 * envelope * tone)
            }
        }
        return wav(samples: samples)
    }()

    /// Minimal WAV container (16-bit mono 44.1 kHz linear PCM) so `AVAudioPlayer(data:)` can play
    /// samples synthesised in memory.
    private static func wav(samples: [Float]) -> Data {
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = Int16(max(-1, min(1, sample)) * 32767)
            withUnsafeBytes(of: clamped.littleEndian) { pcm.append(contentsOf: $0) }
        }
        var data = Data("RIFF".utf8)
        append(&data, UInt32(36 + pcm.count))
        data.append(Data("WAVEfmt ".utf8))
        append(&data, UInt32(16))          // PCM format chunk size
        append(&data, UInt16(1))           // linear PCM
        append(&data, UInt16(1))           // mono
        append(&data, UInt32(44_100))      // sample rate
        append(&data, UInt32(44_100 * 2))  // byte rate
        append(&data, UInt16(2))           // block align
        append(&data, UInt16(16))          // bits per sample
        data.append(Data("data".utf8))
        append(&data, UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    private static func append<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}
