import CoreAudio
import XCTest
@testable import MeuDock

/// Meter and shortcuts for per-app volume (F12.4).
final class AppVolumeControlsTests: XCTestCase {
    func testMeterLevelInDecibels() {
        XCTAssertEqual(AppMeter.level(peak: 0), 0)
        XCTAssertEqual(AppMeter.level(peak: .nan), 0)
        XCTAssertEqual(AppMeter.level(peak: 1), 1)
        XCTAssertEqual(AppMeter.level(peak: 0.001), 0, accuracy: 0.001) // -60 dB
        XCTAssertEqual(AppMeter.level(peak: 0.1), 2.0 / 3, accuracy: 0.001) // -20 dB
        XCTAssertEqual(AppMeter.level(peak: 4), 1)
    }

    func testMeterFallsToZeroInSilence() {
        var value = AppMeter.next(previous: 0, peak: 1)
        XCTAssertEqual(value, 1)
        value = AppMeter.next(previous: value, peak: 0)
        XCTAssertEqual(value, 1 - AppMeter.fall, accuracy: 0.001)
        for _ in 0..<10 { value = AppMeter.next(previous: value, peak: 0) }
        XCTAssertEqual(value, 0)
    }

    func testStepsOfFivePoints() {
        XCTAssertEqual(AppVolumeKeys.stepped(1, up: true), 1.05, accuracy: 0.001)
        XCTAssertEqual(AppVolumeKeys.stepped(1, up: false), 0.95, accuracy: 0.001)
        XCTAssertEqual(AppVolumeKeys.stepped(0.55, up: true), 0.6, accuracy: 0.001)
        XCTAssertEqual(AppVolumeKeys.stepped(0.973, up: true), 1, accuracy: 0.001)
        XCTAssertEqual(AppVolumeKeys.stepped(1.027, up: false), 1, accuracy: 0.001)
        XCTAssertEqual(AppVolumeKeys.stepped(4, up: true), 4)
        XCTAssertEqual(AppVolumeKeys.stepped(0, up: false), 0)
        var gain: Float = 0
        for _ in 0..<20 { gain = AppVolumeKeys.stepped(gain, up: true) }
        XCTAssertEqual(gain, 1) // twenty presses reach exactly 100%, which undoes the tap
    }

    func testTargetPrefersFrontThenLastStarted() {
        let old = Date(timeIntervalSince1970: 1), new = Date(timeIntervalSince1970: 2)
        let playing = ["a": old, "b": new]
        XCTAssertEqual(AppVolumeKeys.target(playing: playing, front: "a"), "a")
        XCTAssertEqual(AppVolumeKeys.target(playing: playing, front: "c"), "b") // the frontmost one is not playing
        XCTAssertEqual(AppVolumeKeys.target(playing: playing, front: nil), "b")
        XCTAssertEqual(AppVolumeKeys.target(playing: ["b": old, "a": old], front: nil), "a")
        XCTAssertNil(AppVolumeKeys.target(playing: [:], front: "a"))
    }

    func testShortcutsAreOffByDefaultAndSurviveReload() {
        let defaults = TestDefaults()
        XCTAssertTrue(AppVolumeShortcuts(defaults: defaults.store).shortcuts.isEmpty)
        let saved = ["up": WorkspaceShortcut.number(1)]
        defaults.store.set(try! JSONEncoder().encode(saved), forKey: "appVolumeShortcuts")
        XCTAssertEqual(AppVolumeShortcuts(defaults: defaults.store).shortcuts, saved)
    }

    func testRenderFillsMeterPeakApartFromStats() {
        let gain = TapGain(1)
        var samples: [Float] = [0.25, -0.5, 0.1, 0.1]
        var out = [Float](repeating: 0, count: 4)
        samples.withUnsafeMutableBytes { source in
            out.withUnsafeMutableBytes { target in
                var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: source.baseAddress))
                var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: target.baseAddress))
                if #available(macOS 14.2, *) { AppTapEngine.render(&input, &output, gain) }
            }
        }
        XCTAssertEqual(gain.meterPeak, 0.5)
        gain.outputPeak = 0 // `appvol-stats` zeroes its own without erasing the meter's
        XCTAssertEqual(gain.meterPeak, 0.5)
    }
}
