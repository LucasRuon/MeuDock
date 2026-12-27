import CoreAudio
import XCTest
@testable import MeuDock

/// Per-app volume (F12.1): slider, limiter and the audio loop with its own memory, without any device.
final class AppVolumeTests: XCTestCase {
    func testSliderHalvesAndStopAtNormal() {
        XCTAssertEqual(AppGain.gain(position: 0), 0)
        XCTAssertEqual(AppGain.gain(position: 0.25), 0.5)
        XCTAssertEqual(AppGain.gain(position: 0.5), 1)
        XCTAssertEqual(AppGain.gain(position: 0.75), 2.5)
        XCTAssertEqual(AppGain.gain(position: 1), 4)
        XCTAssertEqual(AppGain.gain(position: 0.49), 1) // the stop
        XCTAssertEqual(AppGain.gain(position: 0.51), 1)
        for gain: Float in [0, 0.3, 1, 1.5, 4] {
            XCTAssertEqual(AppGain.gain(position: AppGain.position(gain: gain)), gain, accuracy: 0.001)
        }
    }

    func testClampAndNormalBand() {
        XCTAssertEqual(AppGain.clamped(9), 4)
        XCTAssertEqual(AppGain.clamped(-1), 0)
        XCTAssertEqual(AppGain.clamped(.nan), 1)
        XCTAssertTrue(AppGain.isNormal(0.996))
        XCTAssertTrue(AppGain.isNormal(1.004))
        XCTAssertFalse(AppGain.isNormal(0.99))
        XCTAssertFalse(AppGain.isNormal(1.01))
    }

    func testLimiterNeverPassesFullScale() {
        XCTAssertEqual(AppGain.limit(0.5), 0.5)
        XCTAssertEqual(AppGain.limit(-0.89), -0.89)
        var previous: Float = 0
        for step in 0...800 {
            let sample = Float(step) / 100
            let limited = AppGain.limit(sample)
            XCTAssertLessThanOrEqual(limited, 1)
            XCTAssertGreaterThanOrEqual(limited, previous) // no kink at the knee
            XCTAssertEqual(AppGain.limit(-sample), -limited)
            previous = limited
        }
    }

    func testRenderBelowNormalIsPlainGain() {
        let source: [Float] = [1, -1, 0.95, -0.95, 0.2, -0.2]
        XCTAssertEqual(render(source, gain: 1), source)
        XCTAssertEqual(render(source, gain: 0.4), source.map { $0 * 0.4 })
    }

    func testRenderAtMaximumStaysWithinFullScale() {
        let source: [Float] = [1, -1, 0.5, -0.5, 0.1, -0.1]
        let output = render(source, gain: 4)
        XCTAssertTrue(output.allSatisfy { abs($0) <= 1 })
        XCTAssertEqual(output[4], 0.4, accuracy: 0.0001) // below the knee, full ×4
    }

    // MARK: Per-app output (F12.3)

    private func route(chosen: String?, connected: Set<String> = ["headphones", "display"], current: String? = nil,
                       remembered: String? = nil, system: String? = "mac", airPlay: Set<String> = []) -> String? {
        AppRoute.device(chosen: chosen, connected: connected, current: current, remembered: remembered,
                        system: system, airPlay: airPlay)
    }

    func testChosenDeviceWinsOverEverything() {
        XCTAssertEqual(route(chosen: "headphones", current: "display", remembered: "display"), "headphones")
        // Switching the system output doesn't touch an app with a chosen device.
        XCTAssertEqual(route(chosen: "headphones", system: "display"), "headphones")
        XCTAssertEqual(route(chosen: "headphones", system: "airplay", airPlay: ["airplay"]), "headphones")
    }

    func testMissingDeviceFallsBackToSystemAndReturns() {
        XCTAssertEqual(route(chosen: "headphones", connected: ["display"], current: "display", remembered: "display"), "mac")
        XCTAssertEqual(route(chosen: "headphones", connected: ["headphones", "display"]), "headphones")
        XCTAssertNil(route(chosen: "headphones", connected: [], system: "airplay", airPlay: ["airplay"]))
    }

    func testWithoutChoiceFollowsTheApp() {
        XCTAssertEqual(route(chosen: nil, current: "display", remembered: "headphones"), "display")
        XCTAssertEqual(route(chosen: nil, remembered: "headphones"), "headphones")
        XCTAssertEqual(route(chosen: nil), "mac")
        XCTAssertNil(route(chosen: nil, system: nil))
        XCTAssertNil(route(chosen: nil, current: "airplay", airPlay: ["airplay"]))
    }

    func testAirPlayAndAggregatesAreNotOffered() {
        XCTAssertFalse(AppRoute.canChoose(transport: kAudioDeviceTransportTypeAirPlay))
        XCTAssertFalse(AppRoute.canChoose(transport: kAudioDeviceTransportTypeAggregate))
        XCTAssertFalse(AppRoute.canChoose(transport: kAudioDeviceTransportTypeAutoAggregate))
        XCTAssertTrue(AppRoute.canChoose(transport: kAudioDeviceTransportTypeBuiltIn))
        XCTAssertTrue(AppRoute.canChoose(transport: kAudioDeviceTransportTypeUSB))
    }

    func testRouteAloneNeedsTap() {
        XCTAssertTrue(AppGain.needsTap(gain: 1, equalizer: EQSettings(), routed: true))
        XCTAssertFalse(AppGain.needsTap(gain: 1, equalizer: EQSettings()))
    }

    /// Passes an interleaved stereo frame through the tap loop, with the gain already stable.
    private func render(_ samples: [Float], gain value: Float) -> [Float] {
        var input = samples
        var output = [Float](repeating: 0, count: samples.count)
        let gain = TapGain(value)
        input.withUnsafeMutableBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(inBytes.count), mData: inBytes.baseAddress))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress))
                if #available(macOS 14.2, *) { AppTapEngine.render(&inList, &outList, gain) }
            }
        }
        XCTAssertLessThanOrEqual(gain.outputPeak, max(1, value))
        return output
    }
}
