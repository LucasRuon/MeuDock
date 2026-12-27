import Foundation
import os

// Per-app equalizer (F12.2): 10 one-octave bands over the sound the tap delivers. The filter math,
// the preset gains and the publishing to the audio thread were adapted from Voulum's
// `Equalizer.swift` (MIT, © 2026 Luciano dii Souza; `LICENSE-voulum.txt`).

/// The ten bands. The two at the ends are shelves, to also catch what lies beyond them.
enum EQBand {
    static let frequencies: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let count = frequencies.count
    /// Limit of each band, in dB.
    static let range: ClosedRange<Float> = -12...12

    static func label(_ index: Int) -> String {
        let frequency = Int(frequencies[index])
        return frequency >= 1_000 ? "\(frequency / 1_000)k" : "\(frequency)"
    }

    /// For VoiceOver: "1 kHz" instead of "1k".
    static func spokenLabel(_ index: Int) -> String {
        let frequency = Int(frequencies[index])
        return frequency >= 1_000 ? "\(frequency / 1_000) kHz" : "\(frequency) Hz"
    }

    /// Band gain in half-dB steps, within the limit.
    static func snapped(_ gain: Float) -> Float {
        guard gain.isFinite else { return 0 }
        return (min(max(gain, range.lowerBound), range.upperBound) * 2).rounded() / 2
    }
}

/// An app's equalizer: on or off, the gain of each band and the preset they came from
/// (nil after touching a band: "Custom").
struct EQSettings: Codable, Equatable {
    var enabled = false
    var gains = [Float](repeating: 0, count: EQBand.count)
    var preset: String? = EQPreset.flat.id

    var isFlat: Bool { gains.allSatisfy { abs($0) < 0.05 } }
    /// Whether it changes the sound: that is what calls for the tap.
    var active: Bool { enabled && !isFlat }

    /// What came from disk may be out of format.
    var sanitized: EQSettings {
        var copy = self
        copy.gains = (0..<EQBand.count).map { $0 < gains.count ? EQBand.snapped(gains[$0]) : 0 }
        return copy
    }

    mutating func setBand(_ band: Int, _ gain: Float) {
        let gain = EQBand.snapped(gain)
        guard gains.indices.contains(band), gains[band] != gain else { return }
        gains[band] = gain
        enabled = true
        preset = nil
    }

    mutating func apply(_ chosen: EQPreset) {
        gains = chosen.gains
        preset = chosen.id
        enabled = true
    }

    /// "Restore": bands to zero, without turning on or off.
    mutating func flatten() {
        gains = EQPreset.flat.gains
        preset = EQPreset.flat.id
    }

    func coefficients(sampleRate: Double) -> [Biquad] {
        (0..<EQBand.count).map { Biquad.band($0, gain: $0 < gains.count ? gains[$0] : 0, sampleRate: sampleRate) }
    }
}

struct EQPreset: Identifiable {
    enum Category: CaseIterable {
        case basic, voice, music, listening

        var title: String {
            switch self {
            case .basic: return String(localized: "Basics")
            case .voice: return String(localized: "Voice")
            case .music: return String(localized: "Music")
            case .listening: return String(localized: "Listening")
            }
        }
    }

    let id: String
    let name: String
    let category: Category
    let gains: [Float]

    static let flat = EQPreset(id: "flat", name: String(localized: "Flat"), category: .basic, gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

    static let all: [EQPreset] = [
        flat,
        EQPreset(id: "bass-boost", name: String(localized: "Bass boost"), category: .basic, gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(id: "bass-cut", name: String(localized: "Less bass"), category: .basic, gains: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        EQPreset(id: "treble-boost", name: String(localized: "Treble boost"), category: .basic, gains: [0, 0, 0, 0, 0, 1, 3, 4, 5, 6]),
        EQPreset(id: "treble-cut", name: String(localized: "Less treble"), category: .basic, gains: [0, 0, 0, 0, 0, -1, -3, -4, -5, -6]),
        EQPreset(id: "voice", name: String(localized: "Clear voice"), category: .voice, gains: [-3, -2, -1, 1, 3, 4, 4, 3, 1, 0]),
        EQPreset(id: "podcast", name: String(localized: "Podcast"), category: .voice, gains: [-6, -4, -1, 1, 3, 3, 2, 1, 0, -1]),
        EQPreset(id: "calls", name: String(localized: "Video calls"), category: .voice, gains: [-8, -6, -2, 0, 2, 3, 3, 2, -1, -3]),
        EQPreset(id: "rock", name: String(localized: "Rock"), category: .music, gains: [4, 3, 2, 0, -1, -1, 1, 2, 3, 4]),
        EQPreset(id: "pop", name: String(localized: "Pop"), category: .music, gains: [-1, 0, 2, 3, 4, 3, 1, 0, 0, -1]),
        EQPreset(id: "electronic", name: String(localized: "Electronic"), category: .music, gains: [5, 4, 1, 0, -2, 1, 0, 1, 4, 5]),
        EQPreset(id: "hiphop", name: String(localized: "Hip-hop"), category: .music, gains: [5, 4, 1, 3, -1, -1, 1, -1, 2, 3]),
        EQPreset(id: "jazz", name: String(localized: "Jazz"), category: .music, gains: [3, 2, 1, 2, -1, -1, 0, 1, 2, 3]),
        EQPreset(id: "classical", name: String(localized: "Classical"), category: .music, gains: [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]),
        EQPreset(id: "acoustic", name: String(localized: "Acoustic"), category: .music, gains: [4, 3, 2, 1, 1, 1, 2, 3, 2, 1]),
        EQPreset(id: "loudness", name: String(localized: "Loudness"), category: .listening, gains: [5, 4, 1, 0, -1, 0, 1, 2, 4, 4]),
        EQPreset(id: "late-night", name: String(localized: "Late night"), category: .listening, gains: [-5, -4, -2, 0, 1, 2, 2, 1, 0, -1]),
        EQPreset(id: "small-speakers", name: String(localized: "Small speakers"), category: .listening, gains: [-4, 3, 4, 2, 0, 0, 0, 1, 2, 1]),
        EQPreset(id: "warm", name: String(localized: "Warm"), category: .listening, gains: [3, 3, 2, 1, 0, 0, -1, -2, -3, -3]),
        EQPreset(id: "bright", name: String(localized: "Bright"), category: .listening, gains: [-2, -1, 0, 0, 0, 1, 2, 3, 4, 4]),
    ]
}

/// Coefficients of a biquad already divided by a0, in transposed direct form II.
struct Biquad: Equatable {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    static let identity = Biquad()

    /// Filters from the "Audio EQ Cookbook" (RBJ): shelf on the first and last bands, bell on the middle ones.
    static func band(_ index: Int, gain: Float, sampleRate: Double) -> Biquad {
        guard abs(gain) > 0.01, sampleRate > 0 else { return .identity }
        let frequency = min(EQBand.frequencies[index], sampleRate * 0.45)
        let a = pow(10, Double(gain) / 40)
        let w = 2 * Double.pi * frequency / sampleRate
        let cosw = cos(w), sinw = sin(w)

        let b0, b1, b2, a0, a1, a2: Double
        if index == 0 || index == EQBand.count - 1 {
            let k = 2 * a.squareRoot() * (sinw / 2 * 2.0.squareRoot()) // slope S = 1
            // The high shelf is the low one mirrored: flips the sign of the cosine terms.
            let side: Double = index == 0 ? 1 : -1
            b0 = a * ((a + 1) - side * (a - 1) * cosw + k)
            b1 = side * 2 * a * ((a - 1) - side * (a + 1) * cosw)
            b2 = a * ((a + 1) - side * (a - 1) * cosw - k)
            a0 = (a + 1) + side * (a - 1) * cosw + k
            a1 = side * -2 * ((a - 1) + side * (a + 1) * cosw)
            a2 = (a + 1) + side * (a - 1) * cosw - k
        } else {
            let alpha = sinw / (2 * 1.41) // about one octave wide
            b0 = 1 + alpha * a
            b1 = -2 * cosw
            b2 = 1 - alpha * a
            a0 = 1 + alpha / a
            a1 = -2 * cosw
            a2 = 1 - alpha / a
        }
        return Biquad(b0: Float(b0 / a0), b1: Float(b1 / a0), b2: Float(b2 / a0), a1: Float(a1 / a0), a2: Float(a2 / a0))
    }
}

/// Applies the ten bands to interleaved stereo, on the audio thread. All memory is allocated beforehand.
/// The coefficients are published under a lock the audio thread only tries to take: if it is
/// busy, the frame uses the previous ones and the new ones come in on the next.
final class EQProcessor {
    static let channels = 2

    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private let pending = UnsafeMutablePointer<Biquad>.allocate(capacity: EQBand.count)
    private let current = UnsafeMutablePointer<Biquad>.allocate(capacity: EQBand.count)
    /// z1 and z2 of each band on each channel.
    private let state = UnsafeMutablePointer<Float>.allocate(capacity: EQBand.count * EQProcessor.channels * 2)
    private var pendingActive = false
    private var dirty = false
    /// Only the audio thread touches it: whether the last frame was filtered.
    private(set) var isActive = false

    init() {
        lock.initialize(to: os_unfair_lock())
        pending.initialize(repeating: .identity, count: EQBand.count)
        current.initialize(repeating: .identity, count: EQBand.count)
        state.initialize(repeating: 0, count: EQBand.count * Self.channels * 2)
    }

    deinit {
        lock.deallocate(); pending.deallocate(); current.deallocate(); state.deallocate()
    }

    /// Off the audio thread.
    func update(_ settings: EQSettings, sampleRate: Double) {
        let coefficients = settings.coefficients(sampleRate: sampleRate)
        os_unfair_lock_lock(lock)
        for band in 0..<EQBand.count { pending[band] = coefficients[band] }
        pendingActive = settings.active && sampleRate > 0
        dirty = true
        os_unfair_lock_unlock(lock)
    }

    /// Audio thread, at the start of each frame: takes what was published, without waiting.
    func sync() {
        guard os_unfair_lock_trylock(lock) else { return }
        if dirty {
            current.update(from: pending, count: EQBand.count)
            // Coming back from off, the old state would cause a click.
            if pendingActive && !isActive { state.update(repeating: 0, count: EQBand.count * Self.channels * 2) }
            isActive = pendingActive
            dirty = false
        }
        os_unfair_lock_unlock(lock)
    }

    /// Audio thread: filters `frames` interleaved stereo frames in place.
    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int) {
        guard isActive else { return }
        for band in 0..<EQBand.count {
            let c = current[band]
            for channel in 0..<Self.channels {
                let memory = state + (band * Self.channels + channel) * 2
                var z1 = memory[0], z2 = memory[1]
                var index = channel
                for _ in 0..<frames {
                    let x = samples[index]
                    let y = c.b0 * x + z1
                    z1 = c.b1 * x - c.a1 * y + z2
                    z2 = c.b2 * x - c.a2 * y
                    samples[index] = y
                    index += Self.channels
                }
                // Zeroes what got tiny (burns CPU on silence) and what stopped being a number.
                memory[0] = z1.isFinite && abs(z1) >= 1e-15 ? z1 : 0
                memory[1] = z2.isFinite && abs(z2) >= 1e-15 ? z2 : 0
            }
        }
    }
}
