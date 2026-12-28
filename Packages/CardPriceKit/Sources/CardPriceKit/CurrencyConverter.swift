import Foundation

/// Converte valute usando i tassi BCE di https://frankfurter.dev (gratuito, senza chiave).
/// I tassi vengono tenuti in cache per 12 ore.
public actor CurrencyConverter {
    private let session: URLSession
    private var cache: [String: (rate: Double, fetched: Date)] = [:]
    private let maxAge: TimeInterval = 12 * 3600

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func convert(_ amount: Double, from: String, to: String) async throws -> Double {
        try await amount * rate(from: from, to: to)
    }

    public func rate(from: String, to: String) async throws -> Double {
        let from = from.uppercased(), to = to.uppercased()
        if from == to { return 1 }
        let key = "\(from)->\(to)"
        if let cached = cache[key], Date().timeIntervalSince(cached.fetched) < maxAge {
            return cached.rate
        }
        var components = URLComponents(string: "https://api.frankfurter.app/latest")!
        components.queryItems = [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)]
        let (data, response) = try await session.data(from: components.url!)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PriceError.http(http.statusCode, components.url!)
        }
        struct Response: Decodable { var rates: [String: Double] }
        guard let rate = try JSONDecoder().decode(Response.self, from: data).rates[to] else {
            throw PriceError.noPrices
        }
        cache[key] = (rate, Date())
        return rate
    }
}
