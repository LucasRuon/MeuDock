import CoreAudio
import XCTest
@testable import MeuDock

/// Per-app equalizer (F12.2): filter response measured on sine waves, presets, settings and the tap loop.
final class AppEqualizerTests: XCTestCase {
    private let rates = [44_100.0, 48_000.0]

    func testFlatLeavesSignalUntouched() {
        for rate in rates {
            var settings = EQSettings()
            settings.enabled = true
            let samples = sine(440, rate: rate, amplitude: 0.5)
            XCTAssertEqual(filtered(samples, settings, rate: rate), samples)
        }
    }

    func testMiddleBandsReachTheirGainAtCenter() {
        for rate in rates {
            for band in 1..<(EQBand.count - 1) {
                var settings = EQSettings()
                settings.setBand(band, 6)
                let frequency = EQBand.frequencies[band]
                let input = sine(frequency, rate: rate, amplitude: 0.1)
                let output = filtered(input, settings, rate: rate)
                XCTAssertEqual(level(output) - level(input), 6, accuracy: 0.5, "\(frequency) Hz at \(rate)")
            }
        }
    }

    func testDisabledBypasses() {
        var settings = EQSettings()
        settings.setBand(5, 12)
        settings.enabled = false
        let samples = sine(1_000, rate: 48_000, amplitude: 0.5)
        XCTAssertEqual(filtered(samples, settings, rate: 48_000), samples)
    }

    /// Through the tap loop, at 100% volume: the limiter holds the boost, and NaN at the input doesn't stick
    /// in the filter.
    func testTapNeverPassesFullScaleNorProducesNaN() {
        for rate in rates {
            for preset in EQPreset.all {
                var settings = EQSettings()
                settings.apply(preset)
                var loud = EQSettings()
                loud.enabled = true
                loud.gains = [Float](repeating: 12, count: EQBand.count)
                for equalizer in [settings, loud] {
                    var samples = sine(1_000, rate: rate, amplitude: 1, frames: 9_000) // more than one chunk
                    samples[100] = .nan
                    samples[101] = .infinity
                    let output = rendered(samples, equalizer, rate: rate)
                    XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(preset.id) at \(rate)")
                    XCTAssertGreaterThan(output.suffix(200).map(abs).max() ?? 0, 0.01)
                }
            }
        }
    }

    func testChunksDoNotChangeTheResult() {
        var settings = EQSettings()
        settings.setBand(5, 6)
        let samples = sine(1_000, rate: 48_000, amplitude: 0.2, frames: TapGain.chunk * 2 + 77)
        XCTAssertEqual(rendered(samples, settings, rate: 48_000), filtered(samples, settings, rate: 48_000))
    }

    func testPresets() {
        XCTAssertEqual(EQPreset.all.count, 20)
        XCTAssertEqual(Set(EQPreset.all.map(\.id)).count, 20)
        for preset in EQPreset.all {
            XCTAssertEqual(preset.gains.count, EQBand.count)
            XCTAssertTrue(preset.gains.allSatisfy { EQBand.snapped($0) == $0 })
        }
    }

    func testSettings() throws {
        var settings = EQSettings()
        XCTAssertFalse(settings.active)
        settings.setBand(3, 0) // same value: no enable, same preset
        XCTAssertEqual(settings, EQSettings())
        settings.setBand(3, 40)
        XCTAssertEqual(settings.gains[3], 12)
        XCTAssertTrue(settings.active)
        XCTAssertNil(settings.preset)
        XCTAssertEqual(try JSONDecoder().decode(EQSettings.self, from: JSONEncoder().encode(settings)), settings)
        settings.flatten()
        XCTAssertFalse(settings.active)
        XCTAssertTrue(settings.enabled)
        settings.gains = [99, .nan]
        XCTAssertEqual(settings.sanitized.gains, [12, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    func testWhatNeedsTap() {
        var settings = EQSettings()
        settings.enabled = true
        XCTAssertFalse(AppGain.needsTap(gain: 1, equalizer: settings)) // enabled and flat
        settings.setBand(0, 3)
        XCTAssertTrue(AppGain.needsTap(gain: 1, equalizer: settings))
        settings.enabled = false
        XCTAssertFalse(AppGain.needsTap(gain: 1, equalizer: settings))
        XCTAssertTrue(AppGain.needsTap(gain: 0.5, equalizer: settings))
    }

    // MARK: Support

    /// Interleaved stereo sine wave.
    private func sine(_ frequency: Double, rate: Double, amplitude: Float, frames: Int? = nil) -> [Float] {
        (0..<(frames ?? Int(rate))).flatMap { frame -> [Float] in
            let value = amplitude * Float(sin(2 * Double.pi * frequency * Double(frame) / rate))
            return [value, value]
        }
    }

    /// Level in dB of the second half, after the filter settles.
    private func level(_ samples: [Float]) -> Double {
        let tail = samples.suffix(samples.count / 2)
        return 10 * log10(tail.reduce(0) { $0 + Double($1 * $1) } / Double(tail.count))
    }

    private func filtered(_ samples: [Float], _ settings: EQSettings, rate: Double) -> [Float] {
        let processor = EQProcessor()
        processor.update(settings, sampleRate: rate)
        processor.sync()
        var output = samples
        output.withUnsafeMutableBufferPointer { processor.process($0.baseAddress!, frames: $0.count / 2) }
        return output
    }

    private func rendered(_ samples: [Float], _ settings: EQSettings, rate: Double) -> [Float] {
        var input = samples
        var output = [Float](repeating: 0, count: samples.count)
        let gain = TapGain(1)
        gain.equalizer.update(settings, sampleRate: rate)
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(inBytes.count), mData: inBytes.baseAddress))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress))
                if #available(macOS 14.2, *) { AppTapEngine.render(&inList, &outList, gain) }
            }
        }
        return output
    }
}
