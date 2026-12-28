import Foundation

/// Client per le API ufficiali di eBay.
///
/// - **Venduti** (Marketplace Insights API): le vendite concluse degli ultimi 90 giorni.
///   È un'API ad accesso limitato: va richiesta a eBay dal portale sviluppatori.
/// - **Annunci attivi** (Browse API): disponibile a tutti con un account sviluppatore gratuito.
///
/// Se i venduti non sono abilitati (403) il client passa automaticamente agli annunci attivi.
/// Credenziali: https://developer.ebay.com → Application Keys → Production → App ID + Cert ID.
public actor EbayClient {
    private let session: URLSession
    public var clientID: String
    public var clientSecret: String
    /// Es. EBAY_IT, EBAY_DE, EBAY_US, EBAY_GB.
    public var marketplace: String

    private var tokens: [String: (value: String, expires: Date)] = [:]
    private var insightsUnavailable = false
    var insightsUnavailableForSealed = false

    static let browseScope = "https://api.ebay.com/oauth/api_scope"
    static let insightsScope = "https://api.ebay.com/oauth/api_scope/buy.marketplace.insights"
    /// Categoria "Carte collezionabili singole" (CCG Individual Cards).
    static let ccgCategory = "183454"

    public init(clientID: String, clientSecret: String, marketplace: String = "EBAY_IT", session: URLSession = .shared) {
        // Spazi o "a capo" copiati per sbaglio insieme alle chiavi le rendono non valide.
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.marketplace = marketplace
        self.session = session
    }

    public struct Listing: Sendable {
        public var title: String
        public var price: Double
        public var currency: String
        public var date: Date?
    }

    /// Prova i venduti; se l'API non è abilitata usa gli annunci attivi.
    public func quote(query: String, mustContainNumber number: String?, grading: Grading?,
                      language: String? = nil) async throws -> PriceQuote? {
        if !insightsUnavailable {
            do {
                let sold = try await soldItems(query: query)
                return Self.quote(from: sold, source: .ebaySold, query: query, number: number,
                                  grading: grading, marketplace: marketplace, language: language)
            } catch let error where Self.meansNoInsightsAccess(error) {
                // Venduti non abilitati per queste chiavi (eBay li concede su richiesta): annunci attivi.
                insightsUnavailable = true
            }
        }
        let active = try await activeListings(query: query)
        return Self.quote(from: active, source: .ebayListings, query: query, number: number,
                          grading: grading, marketplace: marketplace, language: language)
    }

    public var soldDataAvailable: Bool { !insightsUnavailable }

    // MARK: - Endpoint

    func soldItems(query: String, categoryID: String = EbayClient.ccgCategory) async throws -> [Listing] {
        struct Response: Decodable {
            var itemSales: [Sale]?
            struct Sale: Decodable {
                var title: String?
                var lastSoldPrice: Amount?
                var lastSoldDate: String?
            }
        }
        let url = searchURL(path: "buy/marketplace_insights/v1_beta/item_sales/search", query: query, fixedPrice: false,
                            categoryID: categoryID)
        let response: Response = try await get(url, scope: Self.insightsScope)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (response.itemSales ?? []).compactMap { sale in
            guard let title = sale.title, let price = sale.lastSoldPrice?.double else { return nil }
            return Listing(title: title, price: price, currency: sale.lastSoldPrice?.currency ?? "EUR",
                           date: sale.lastSoldDate.flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) })
        }
    }

    func activeListings(query: String, categoryID: String = EbayClient.ccgCategory) async throws -> [Listing] {
        struct Response: Decodable {
            var itemSummaries: [Item]?
            struct Item: Decodable { var title: String?; var price: Amount? }
        }
        let url = searchURL(path: "buy/browse/v1/item_summary/search", query: query, fixedPrice: true,
                            categoryID: categoryID)
        let response: Response = try await get(url, scope: Self.browseScope)
        return (response.itemSummaries ?? []).compactMap { item in
            guard let title = item.title, let price = item.price?.double else { return nil }
            return Listing(title: title, price: price, currency: item.price?.currency ?? "EUR", date: nil)
        }
    }

    struct Amount: Decodable {
        var value: String?
        var currency: String?
        var double: Double? { value.flatMap(Double.init) }
    }

    private func searchURL(path: String, query: String, fixedPrice: Bool, categoryID: String) -> URL {
        var components = URLComponents(string: "https://api.ebay.com/" + path)!
        var items = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "category_ids", value: categoryID),
            URLQueryItem(name: "limit", value: "100"),
        ]
        if fixedPrice { items.append(URLQueryItem(name: "filter", value: "buyingOptions:{FIXED_PRICE}")) }
        components.queryItems = items
        return components.url!
    }

    // MARK: - HTTP + OAuth (client credentials)

    private func get<T: Decodable>(_ url: URL, scope: String) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(try await token(scope: scope))", forHTTPHeaderField: "Authorization")
        request.setValue(marketplace, forHTTPHeaderField: "X-EBAY-C-MARKETPLACE-ID")
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PriceError.http(http.statusCode, url)
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw PriceError.decoding(error, url) }
    }

    private func token(scope: String) async throws -> String {
        if let cached = tokens[scope], cached.expires > Date().addingTimeInterval(60) { return cached.value }
        let url = URL(string: "https://api.ebay.com/identity/v1/oauth2/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let basic = Data("\(clientID):\(clientSecret)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encodedScope = scope.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? scope
        request.httpBody = Data("grant_type=client_credentials&scope=\(encodedScope)".utf8)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            struct OAuthError: Decodable { var error: String?; var error_description: String? }
            let body = try? JSONDecoder().decode(OAuthError.self, from: data)
            throw EbayError.oauth(status: http.statusCode, code: body?.error ?? "", description: body?.error_description ?? "",
                                  scope: scope)
        }
        struct Token: Decodable { var access_token: String; var expires_in: Int }
        let token = try JSONDecoder().decode(Token.self, from: data)
        tokens[scope] = (token.access_token, Date().addingTimeInterval(TimeInterval(token.expires_in)))
        return token.access_token
    }
}

// MARK: - Errori e verifica delle chiavi

public enum EbayError: LocalizedError, Sendable {
    /// Errore nel rilascio del token: `code` è il codice eBay (es. "invalid_client", "invalid_scope").
    case oauth(status: Int, code: String, description: String, scope: String)

    public var errorDescription: String? {
        switch self {
        case let .oauth(status, code, description, _):
            switch code {
            case "invalid_client":
                return "eBay rifiuta le chiavi (invalid_client): controlla di aver copiato App ID e Cert ID della colonna "
                    + "Production (non Sandbox) e che il keyset Production sia attivo su developer.ebay.com."
            case "invalid_scope":
                return "Le chiavi sono giuste ma non hanno questo permesso eBay (invalid_scope)."
            default:
                return "eBay: \(code.isEmpty ? "errore \(status)" : code)\(description.isEmpty ? "" : " – \(description)")"
            }
        }
    }
}

extension EbayClient {
    /// I venduti (Marketplace Insights) non sono abilitati: token negato per quel permesso o accesso 401/403.
    static func meansNoInsightsAccess(_ error: Error) -> Bool {
        switch error {
        case let EbayError.oauth(_, code, _, scope): return scope == insightsScope && code != "invalid_client"
        case let PriceError.http(code, _): return code == 401 || code == 403
        default: return false
        }
    }

    public enum KeyCheck: Sendable {
        case ok(soldAvailable: Bool)
        case sandboxKeys
        case failed(String)
    }

    /// Prova le chiavi: token base, annunci attivi e (se abilitati) venduti.
    public func check() async -> KeyCheck {
        if clientID.contains("-SBX-") { return .sandboxKeys }
        do {
            _ = try await token(scope: Self.browseScope)
            _ = try await activeListings(query: "pikachu")
        } catch {
            return .failed(error.localizedDescription)
        }
        do {
            _ = try await soldItems(query: "pikachu")
            return .ok(soldAvailable: true)
        } catch {
            return .ok(soldAvailable: false)
        }
    }
}

// MARK: - Filtro dei risultati e calcolo del prezzo

extension EbayClient {
    /// Parole che indicano che l'annuncio NON è la singola carta raw che cerchiamo.
    static let junkWords = ["lotto", "lot", "bundle", "proxy", "custom", "replica", "fake", "orica",
                            "booster", "box", "display", "sleeve", "binder", "playmat", "jumbo", "oversize",
                            "digital", "code card", "codice"]
    // Niente "tag"/"ace": esistono carte "TAG TEAM" e "ACE SPEC" non gradate.
    static let gradingWords = ["psa", "bgs", "cgc", "beckett", "graded", "gradata", "gsg"]

    /// Prezzo = mediana dei risultati filtrati, dopo aver tolto il 10% più alto e più basso.
    static func quote(from listings: [Listing], source: PriceSourceID, query: String, number: String?,
                      grading: Grading?, marketplace: String, language: String? = nil) -> PriceQuote? {
        let filtered = listings.filter { listing in
            if let language, !CardLanguage.title(listing.title, matches: language) { return false }
            let title = " " + listing.title.lowercased() + " "
            if junkWords.contains(where: { title.contains(" \($0) ") || title.contains(" \($0)s ") }) { return false }
            if let number, !titleContains(number: number, in: title) { return false }
            if let grading {
                let company = grading.company.lowercased()
                let grade = grading.grade.replacingOccurrences(of: ",", with: ".")
                // "PSA 10", "PSA10", "PSA GEM MINT 10"
                guard title.contains(company) else { return false }
                let gradePattern = "(^|[^0-9.])\(NSRegularExpression.escapedPattern(for: grade))([^0-9.]|$)"
                return title.range(of: gradePattern, options: .regularExpression) != nil
            } else {
                return !gradingWords.contains { title.contains($0) }
            }
        }
        guard !filtered.isEmpty else { return nil }
        // Usiamo la valuta più frequente ed escludiamo le altre (es. annunci in USD su eBay.it).
        let currency = Dictionary(grouping: filtered, by: \.currency).max { $0.value.count < $1.value.count }!.key
        let prices = filtered.filter { $0.currency == currency }.map(\.price).sorted()
        let trim = prices.count >= 10 ? prices.count / 10 : 0
        let core = Array(prices[trim..<(prices.count - trim)])
        let median = PriceAggregator.median(core)

        let domain: String = switch marketplace {
        case "EBAY_US": "ebay.com"
        case "EBAY_GB": "ebay.co.uk"
        case "EBAY_DE": "ebay.de"
        case "EBAY_FR": "ebay.fr"
        case "EBAY_ES": "ebay.es"
        default: "ebay.it"
        }
        var link = URLComponents(string: "https://www.\(domain)/sch/i.html")!
        link.queryItems = [URLQueryItem(name: "_nkw", value: query)]
        if source == .ebaySold {
            link.queryItems! += [URLQueryItem(name: "LH_Sold", value: "1"), URLQueryItem(name: "LH_Complete", value: "1")]
        }

        return PriceQuote(source: source, metric: source == .ebaySold ? "Mediana venduti 90gg" : "Mediana annunci",
                          originalAmount: median, originalCurrency: currency, amount: median, currency: currency,
                          updated: filtered.compactMap(\.date).max() ?? Date(),
                          extras: ["Minimo": prices.first!, "Massimo": prices.last!],
                          sampleSize: prices.count, link: link.url)
    }

    /// Il numero della carta deve comparire nel titolo: "20/189", "020/189", "#20", "SWSH020"...
    static func titleContains(number: String, in title: String) -> Bool {
        let trimmed = CardTraderClient.trimNumber(number)
        let escaped = NSRegularExpression.escapedPattern(for: trimmed)
        let pattern = "(^|[^0-9a-z])[a-z]*0*\(escaped)([^0-9]|$)"
        return title.range(of: pattern, options: .regularExpression) != nil
    }
}

// MARK: - Prodotti sigillati

extension EbayClient {
    /// Annunci da scartare per i sigillati: scatole vuote, prodotti aperti, solo accessori, falsi.
    static let sealedJunkWords = ["empty", "vuoto", "vuota", "opened", "aperto", "aperta", "open", "only", "solo",
                                  "no cards", "no packs", "senza", "damaged", "danneggiato", "proxy", "custom",
                                  "replica", "fake", "lotto", "lot", "sleeves", "bustine protettive", "dice", "dadi"]

    /// Prezzo di un prodotto sigillato (stesse API delle carte: venduti, poi annunci attivi).
    public func sealedQuote(query: String, mustContain words: [String], language: String?) async throws -> PriceQuote? {
        if !insightsUnavailableForSealed {
            do {
                let sold = try await soldItems(query: query, categoryID: Self.sealedCategory)
                return Self.sealedQuote(from: sold, source: .ebaySold, query: query, mustContain: words,
                                        language: language, marketplace: marketplace)
            } catch let error where Self.meansNoInsightsAccess(error) {
                insightsUnavailableForSealed = true
            }
        }
        let active = try await activeListings(query: query, categoryID: Self.sealedCategory)
        return Self.sealedQuote(from: active, source: .ebayListings, query: query, mustContain: words,
                                language: language, marketplace: marketplace)
    }

    /// Categoria eBay "Giochi di carte collezionabili" (comprende i sigillati; i filtri sul titolo fanno il resto).
    static let sealedCategory = "2536"

    static func sealedQuote(from listings: [Listing], source: PriceSourceID, query: String, mustContain words: [String],
                            language: String?, marketplace: String) -> PriceQuote? {
        let filtered = listings.filter { listing in
            let title = " " + listing.title.lowercased() + " "
            if sealedJunkWords.contains(where: { title.contains(" \($0) ") }) { return false }
            if let language, !CardLanguage.title(listing.title, matches: language) { return false }
            return words.allSatisfy { title.contains($0.lowercased()) }
        }
        guard !filtered.isEmpty else { return nil }
        let currency = Dictionary(grouping: filtered, by: \.currency).max { $0.value.count < $1.value.count }!.key
        let prices = filtered.filter { $0.currency == currency }.map(\.price).sorted()
        let trim = prices.count >= 10 ? prices.count / 10 : 0
        let median = PriceAggregator.median(Array(prices[trim..<(prices.count - trim)]))
        var link = URLComponents(string: "https://www.ebay.it/sch/i.html")!
        link.queryItems = [URLQueryItem(name: "_nkw", value: query)]
        return PriceQuote(source: source, metric: source == .ebaySold ? "Mediana venduti 90gg" : "Mediana annunci",
                          originalAmount: median, originalCurrency: currency, amount: median, currency: currency,
                          updated: Date(), extras: ["Minimo": prices.first!, "Massimo": prices.last!],
                          sampleSize: prices.count, link: link.url)
    }
}
