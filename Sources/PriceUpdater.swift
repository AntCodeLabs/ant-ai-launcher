import Foundation

/// Fetches pricing.json from the app's GitHub repository, at most once a day, so new prices don't need a new
/// version of the app. It sends nothing but a plain GET for that public file.
final class PriceUpdater {
    static let shared = PriceUpdater()

    private static let remote = URL(string: "https://raw.githubusercontent.com/\(Brand.repository)/main/pricing.json")!
    private static var savedURL: URL {
        ConfigStore.shared.fileURL.deletingLastPathComponent().appendingPathComponent("pricing.json")
    }
    private let lastCheckKey = "PriceCheckLastAt"
    private var isChecking = false

    /// The copy built into the app.
    private static func builtIn() -> PriceList? {
        Bundle.main.url(forResource: "pricing", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }.flatMap(PriceList.init(data:))
    }

    /// The last fetched prices, or the built-in ones if those are newer (after updating the app) or nothing was fetched.
    static func savedList() -> PriceList? {
        newest(fetched: (try? Data(contentsOf: savedURL)).flatMap(PriceList.init(data:)), builtIn: builtIn())
    }

    static func newest(fetched: PriceList?, builtIn: PriceList?) -> PriceList? {
        guard let fetched else { return builtIn }
        guard let builtIn else { return fetched }
        return fetched.updated >= builtIn.updated ? fetched : builtIn
    }

    /// Call on the main thread.
    func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard !isChecking, Date().timeIntervalSince1970 - last > 86_400 else { return }
        isChecking = true
        var req = URLRequest(url: Self.remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("Clauncher", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, response, _ in
            DispatchQueue.main.async { self.finish(data, response) }
        }.resume()
    }

    private func finish(_ data: Data?, _ response: URLResponse?) {
        isChecking = false
        guard let http = response as? HTTPURLResponse else { return }   // offline: try again next time the menu opens
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        guard http.statusCode == 200, let data, let fetched = PriceList(data: data) else { return }
        try? data.write(to: Self.savedURL, options: .atomic)
        if let best = Self.newest(fetched: fetched, builtIn: Self.builtIn()),
           best.fingerprint != Pricing.current?.fingerprint {
            UsageStore.shared.use(best)
        }
    }
}
