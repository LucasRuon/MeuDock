import Foundation
import Testing
@testable import MeuDock

@Suite struct UpdateCheckTests {
    @Test func readsTheVersionFromTheReleaseAddress() {
        let base = "https://github.com/LucasRuon/MeuDock/releases/"
        #expect(UpdateCheck.version(from: URL(string: base + "tag/v0.2.10")!) == "0.2.10")
        #expect(UpdateCheck.version(from: URL(string: base + "latest")!) == nil)
        #expect(UpdateCheck.version(from: URL(string: base + "tag/nightly")!) == nil)
    }

    @Test func onlyAHigherVersionIsNewer() {
        #expect(UpdateCheck.isNewer("0.1.10", than: "0.1.9"))
        #expect(!UpdateCheck.isNewer("0.1.4", than: "0.1.4"))
        #expect(!UpdateCheck.isNewer("0.1.3", than: "0.1.4"))
    }
}
