import Foundation

/// One version of pricing.json: Claude API list prices in USD per million tokens. The columns are those of
/// https://platform.claude.com/docs/en/about-claude/pricing
struct PriceList: Decodable {
    struct Base: Decodable { let input: Double, output: Double }
    struct LongPrompt: Decodable { let overTokens: Int, input: Double, output: Double }

    struct Model: Decodable {
        let id: String             // model id, or the start of one (dated ids match too)
        let name: String
        let input: Double
        let cacheWrite5m: Double
        let cacheWrite1h: Double
        let cacheRead: Double
        let output: Double
        let fast: Base?            // fast mode, where offered; cache prices scale with input
        let longPrompt: LongPrompt?   // higher prices when the whole prompt is over this many tokens
        let usMultiplier: Double?  // `inference_geo: "us"`
    }

    /// Raised only if the format changes so that older apps can't read it; they then keep the prices they have.
    static let supportedSchema = 1

    let schema: Int
    let updated: String            // "yyyy-MM-dd"
    let webSearchPerThousand: Double
    private(set) var models: [Model]   // longest id first, so the most specific match wins
    /// Identifies the file's contents, so usage totals worked out with other prices aren't reused.
    private(set) var fingerprint = ""

    private enum CodingKeys: String, CodingKey { case schema, updated, webSearchPerThousand, models }

    /// nil unless the file is complete and every price is plausible.
    init?(data: Data) {
        guard let list = try? JSONDecoder().decode(PriceList.self, from: data), list.isValid else { return nil }
        self = list
        models.sort { $0.id.count > $1.id.count }
        // FNV-1a: the same on every launch, unlike Hasher.
        fingerprint = String(data.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 16)
    }

    private var isValid: Bool {
        func ok(_ prices: Double...) -> Bool { prices.allSatisfy { $0 > 0 && $0 < 10_000 } }
        return schema == Self.supportedSchema
            && updated.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil
            && ok(webSearchPerThousand)
            && !models.isEmpty && Set(models.map(\.id)).count == models.count
            && models.allSatisfy { m in
                m.id.hasPrefix("claude-") && !m.name.isEmpty
                    && ok(m.input, m.cacheWrite5m, m.cacheWrite1h, m.cacheRead, m.output, m.usMultiplier ?? 1)
                    && (m.fast.map { ok($0.input, $0.output) } ?? true)
                    && (m.longPrompt.map { ok($0.input, $0.output) && $0.overTokens > 0 } ?? true)
            }
    }
}

/// Shows what usage would cost at pay-as-you-go API rates; a Claude subscription is not billed this way.
/// The prices come from pricing.json: the copy built into the app, or a newer one from GitHub (see PriceUpdater).
enum Pricing {
    static let source = URL(string: "https://platform.claude.com/docs/en/about-claude/pricing")!

    private static let lock = NSLock()
    private static var list = PriceUpdater.savedList()

    /// The prices in use. Read on the main thread and on UsageStore's queue.
    static var current: PriceList? {
        lock.lock(); defer { lock.unlock() }
        return list
    }

    static func use(_ new: PriceList) {
        lock.lock(); defer { lock.unlock() }
        list = new
    }

    /// When the prices last changed, e.g. "22 Dec 2026".
    static var asOf: String {
        guard let updated = current?.updated, let date = UsageStore.dayFormatter.date(from: updated) else { return "unknown" }
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    /// The table row for a model id. A newer point release that isn't listed yet (say claude-opus-5-9) gets no
    /// row, rather than the name and price of the older model its id starts with (claude-opus-5).
    private static func row(_ model: String) -> PriceList.Model? {
        guard let match = current?.models.first(where: { model.hasPrefix($0.id) }) else { return nil }
        let rest = model.dropFirst(match.id.count)
        return rest.range(of: "^(-0)?($|[^0-9-]|-[^0-9]|-[0-9]{8})", options: .regularExpression) == nil ? nil : match
    }

    /// Short display name for a model id ("claude-opus-5-5" → "Opus 5.5"); unknown ids are shown as-is.
    static func displayName(_ model: String) -> String {
        row(model)?.name ?? model
    }

    struct Usage {
        var input = 0, cacheWrite5m = 0, cacheWrite1h = 0, cacheRead = 0, output = 0, webSearches = 0
        var fast = false
        var usOnly = false
    }

    /// Cost of one reply split by what it paid for (USD).
    struct Cost {
        var input = 0.0, cacheWrite = 0.0, cacheRead = 0.0, output = 0.0, webSearch = 0.0
        var total: Double { input + cacheWrite + cacheRead + output + webSearch }
    }

    /// USD cost of one reply at API list prices; nil when the model isn't in the table.
    static func cost(model: String, _ u: Usage) -> Cost? {
        guard let r = row(model) else { return nil }
        var inRate = r.input, outRate = r.output
        if u.fast, let f = r.fast { inRate = f.input; outRate = f.output }
        if let lp = r.longPrompt, u.input + u.cacheRead + u.cacheWrite5m + u.cacheWrite1h > lp.overTokens {
            inRate = lp.input; outRate = lp.output
        }
        let geo = u.usOnly ? r.usMultiplier ?? 1 : 1
        let cacheScale = inRate / r.input   // cache prices are multiples of the input price
        var c = Cost()
        c.input = Double(u.input) * inRate / 1_000_000 * geo
        c.cacheWrite = (Double(u.cacheWrite5m) * r.cacheWrite5m + Double(u.cacheWrite1h) * r.cacheWrite1h) * cacheScale / 1_000_000 * geo
        c.cacheRead = Double(u.cacheRead) * r.cacheRead * cacheScale / 1_000_000 * geo
        c.output = Double(u.output) * outRate / 1_000_000 * geo
        c.webSearch = Double(u.webSearches) * (current?.webSearchPerThousand ?? 0) / 1000
        return c
    }

    static func usd(_ v: Double) -> String {
        switch v {
        case 0: return "$0"
        case ..<0.01: return "<$0.01"
        case ..<100: return String(format: "$%.2f", v)
        case ..<10_000: return String(format: "$%.0f", v)
        default:
            let f = NumberFormatter(); f.numberStyle = .currency; f.currencyCode = "USD"; f.maximumFractionDigits = 0
            return f.string(from: NSNumber(value: v)) ?? String(format: "$%.0f", v)
        }
    }
}
