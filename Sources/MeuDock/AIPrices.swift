import Foundation

// API prices per million tokens, for the history's estimated cost (F10.10.2). Read on 23/12/2026 from the
// official pages: https://platform.claude.com/docs/en/about-claude/pricing and
// https://developers.openai.com/api/docs/pricing A model that isn't here has its tokens counted, but is
// left out of the cost (and the panel says so).

struct AITokenUse: Equatable {
    /// Input that neither came from the cache nor was written to it.
    var input = 0
    var cacheRead = 0
    var write5m = 0
    var write1h = 0
    var output = 0

    var prompt: Int { input + cacheRead + write5m + write1h }
    var total: Int { prompt + output }
}

enum AIPrices {
    static let checked = "23/12/2026"

    private struct Price {
        var input: Double
        var write5m: Double
        var write1h: Double
        var read: Double
        var output: Double
        /// Multiplier for fast mode (Claude) or the priority/fast tier (OpenAI).
        var fast = 1.0
        /// Above this input size, the whole request changes tier.
        var longAbove: Int?
        var longInput = 1.0
        var longOutput = 1.0
    }

    private static func claude(_ input: Double, _ read: Double, _ output: Double, fast: Double = 1) -> Price {
        // In all models, writing to the cache costs 1.25× (5 min) or 2× (1 h) the input.
        Price(input: input, write5m: input * 1.25, write1h: input * 2, read: read, output: output, fast: fast)
    }

    private static func openAI(_ input: Double, _ read: Double, _ output: Double, write: Double? = nil,
                               fast: Double = 2, long: Bool = true) -> Price {
        Price(input: input, write5m: write ?? input, write1h: write ?? input, read: read, output: output, fast: fast,
              longAbove: long ? 272_000 : nil, longInput: 2, longOutput: 1.5)
    }

    private static let claudePrices: [String: Price] = [
        "claude-fable-5-2": claude(8, 0.20, 40, fast: 2),
        "claude-mythos-5-2": claude(8, 0.20, 40, fast: 2),
        "claude-fable-5-1": claude(10, 0.25, 50),
        "claude-mythos-5-1": claude(10, 0.25, 50),
        "claude-fable-5": claude(10, 1, 50),
        "claude-mythos-5": claude(10, 1, 50),
        "claude-opus-5-6": claude(4, 0.20, 20, fast: 2),
        "claude-opus-5-5": claude(4, 0.20, 20, fast: 2),
        "claude-opus-5": claude(5, 0.50, 25, fast: 2),
        "claude-opus-4-8": claude(5, 0.50, 25),
        "claude-opus-4-7": claude(5, 0.50, 25),
        "claude-opus-4-6": claude(5, 0.50, 25),
        "claude-opus-4-5": claude(5, 0.50, 25),
        "claude-opus-4-1": claude(15, 1.50, 75),
        "claude-opus-4": claude(15, 1.50, 75),
        "claude-sonnet-5-6": claude(2, 0.10, 10),
        "claude-sonnet-5-5": claude(2, 0.10, 10),
        "claude-sonnet-5": claude(2, 0.20, 10),
        "claude-sonnet-4-6": claude(3, 0.30, 15),
        "claude-sonnet-4-5": claude(3, 0.30, 15),
        "claude-sonnet-4": claude(3, 0.30, 15),
        "claude-haiku-5-5": {
            var price = claude(0.10, 0.01, 0.50)
            price.longAbove = 100_000
            price.longInput = 5
            price.longOutput = 5
            return price
        }(),
        "claude-haiku-4-5": claude(1, 0.10, 5),
    ]

    private static let openAIPrices: [String: Price] = [
        "gpt-6.3-astra": openAI(8, 0.40, 40, write: 10),
        "gpt-6.2-astra": openAI(8, 0.40, 40, write: 10),
        "gpt-6.2-sol": openAI(2, 0.10, 10, write: 2.50),
        "gpt-6.1-sol": openAI(2, 0.10, 10, write: 2.50),
        "gpt-6.1-terra": openAI(1, 0.05, 5, write: 1.25),
        "gpt-6-astra": openAI(10, 1, 50, write: 12.50),
        "gpt-6-sol": openAI(2, 0.20, 10, write: 2.50),
        "gpt-6-luna": openAI(0.10, 0.01, 0.50, write: 0.125),
        "gpt-5.6-sol": openAI(5, 0.50, 30, write: 6.25),
        "gpt-5.6-terra": openAI(2, 0.20, 12, write: 2.50),
        "gpt-5.6-luna": openAI(0.20, 0.02, 1.20, write: 0.25),
        "gpt-5.5": openAI(5, 0.50, 30, fast: 2.5),
        "gpt-5.5-pro": openAI(30, 30, 180, fast: 1),
        "gpt-5.4": openAI(2.50, 0.25, 15),
        "gpt-5.4-pro": openAI(30, 30, 180, fast: 1),
        "gpt-5.4-mini": openAI(0.75, 0.075, 4.50, long: false),
        "gpt-5.4-nano": openAI(0.20, 0.02, 1.25, fast: 1, long: false),
        "gpt-5.3-codex": openAI(1.75, 0.175, 14, long: false),
        "gpt-5.2": openAI(1.75, 0.175, 14, long: false),
        "gpt-5.2-pro": openAI(21, 21, 168, fast: 1, long: false),
        "gpt-5.1": openAI(1.25, 0.125, 10, long: false),
    ]

    /// Cost in dollars of a request, or nil if the model has no price in the table. `usRegion` is Claude's
    /// `inference_geo: us` (10% more).
    static func cost(model: String, use: AITokenUse, fast: Bool, usRegion: Bool) -> Double? {
        // Dated ids ("claude-haiku-4-5-20251001") take the model's price.
        let name = model.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
        guard let price = claudePrices[name] ?? openAIPrices[name] else { return nil }
        let long = price.longAbove.map { use.prompt > $0 } ?? false
        var inputSide = Double(use.input) * price.input
        inputSide += Double(use.cacheRead) * price.read
        inputSide += Double(use.write5m) * price.write5m
        inputSide += Double(use.write1h) * price.write1h
        var total = inputSide * (long ? price.longInput : 1) + Double(use.output) * price.output * (long ? price.longOutput : 1)
        if fast { total *= price.fast }
        if usRegion { total *= 1.1 }
        return total / 1_000_000
    }
}
