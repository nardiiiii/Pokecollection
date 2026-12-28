import Foundation

/// Client per l'API ufficiale di CardTrader (https://www.cardtrader.com/docs/api).
/// Serve un token personale: CardTrader → Impostazioni → API → "Genera token".
///
/// Flusso: espansione (set) → blueprint (la carta) → prodotti in vendita sul marketplace.
/// Espansioni e blueprint vengono tenuti in cache per tutta la sessione.
public actor CardTraderClient {
    private let session: URLSession
    private let base = URL(string: "https://api.cardtrader.com/api/v2")!
    public var token: String

    private var pokemonGameID: Int?
    private var expansions: [Expansion]?
    private var blueprintsByExpansion: [Int: [Blueprint]] = [:]

    public init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    public struct Expansion: Decodable, Sendable {
        public var id: Int
        public var game_id: Int?
        public var code: String?
        public var name: String
    }

    public struct Blueprint: Decodable, Sendable, Identifiable, Hashable {
        public var id: Int
        public var name: String
        public var category_id: Int?
        public var image_url: String?
        public var expansion_id: Int?
        public var fixed_properties: [String: JSONValue]?
        public var card_market_ids: [Int]?
        public var tcg_player_id: Int?

        public var imageURL: URL? { image_url.flatMap(URL.init(string:)) }
        /// Le carte singole hanno un numero di collezione; i sigillati no.
        public var isSingleCard: Bool { fixed_properties?["collector_number"] != nil }
    }

    public struct Product: Decodable, Sendable {
        public var id: Int?
        public var quantity: Int?
        public var price_cents: Int?
        public var price_currency: String?
        public var price: Price?
        public var properties_hash: [String: JSONValue]?
        public var graded: Bool?
        /// Testo libero del venditore: per le gradate contiene ente e voto (es. "[PSA 10.0]").
        public var description: String?

        public struct Price: Decodable, Sendable {
            public var cents: Int?
            public var currency: String?
        }

        var amount: Double? { (price?.cents ?? price_cents).map { Double($0) / 100 } }
        var currency: String { price?.currency ?? price_currency ?? "EUR" }
    }

    struct Game: Decodable { var id: Int; var name: String?; var display_name: String? }

    // MARK: - Ricerca della carta

    /// Trova il blueprint CardTrader che corrisponde alla carta TCGdex.
    /// Priorità: id Cardmarket / TCGplayer (match esatto) → numero di collezione nel set.
    /// Espansioni CardTrader che corrispondono al set TCGdex (nome inglese esatto, poi contenuto).
    func candidateExpansions(setNameEN: String, setCode: String) async throws -> [Expansion] {
        let gameID = try await pokemonGame()
        let all = try await allExpansions().filter { $0.game_id == nil || $0.game_id == gameID }
        let target = Self.normalize(setNameEN)
        let exact = all.filter { Self.normalize($0.name) == target || $0.code?.lowercased() == setCode.lowercased() }
        let partial = all.filter { Self.normalize($0.name).contains(target) && Self.normalize($0.name) != target }
            .sorted { $0.name.count < $1.name.count }
        return Array((exact + partial).prefix(3))
    }

    /// Trova il blueprint CardTrader che corrisponde alla carta TCGdex.
    /// Priorità: id Cardmarket / TCGplayer (match esatto) → numero di collezione nel set.
    public func blueprint(setNameEN: String, setCode: String, localId: String,
                          cardmarketID: Int?, tcgplayerID: Int?) async throws -> Blueprint? {
        for expansion in try await candidateExpansions(setNameEN: setNameEN, setCode: setCode) {
            let blueprints = try await blueprints(expansionID: expansion.id)
            if let cm = cardmarketID, let match = blueprints.first(where: { $0.card_market_ids?.contains(cm) == true }) {
                return match
            }
            if let tp = tcgplayerID, let match = blueprints.first(where: { $0.tcg_player_id == tp }) {
                return match
            }
            let number = Self.trimNumber(localId)
            if let match = blueprints.first(where: { bp in
                let raw = bp.fixed_properties?["collector_number"]?.stringValue ?? bp.fixed_properties?["card_number"]?.stringValue
                return raw.map { Self.trimNumber(String($0.split(separator: "/").first ?? "")) } == number
            }) {
                return match
            }
        }
        return nil
    }

    // MARK: - Ricerca di carte che TCGdex non ha (promo e uscite recenti)

    /// Risultato di ricerca su CardTrader.
    public struct SearchHit: Sendable, Hashable {
        public var blueprint: Blueprint
        public var expansionName: String
        public var expansionCode: String?
    }

    /// Lingue/mercati da escludere dalla ricerca (versioni cinesi, coreane, indonesiane, thai...).
    static let foreignMarketWords = ["chinese", "korean", "indonesian", "thai", " jp", "japanese"]

    /// Espansioni in cui cercare: tutti i set promo + le 30 uscite più recenti.
    func searchableExpansions() async throws -> [Expansion] {
        let gameID = try await pokemonGame()
        let pokemon = try await allExpansions().filter { $0.game_id == gameID }
        let international = pokemon.filter { e in
            let n = " " + e.name.lowercased()
            return !Self.foreignMarketWords.contains { n.contains($0) }
        }
        let promos = international.filter { $0.name.lowercased().contains("promo") }
        let recent = international.sorted { $0.id > $1.id }.prefix(30)
        var seen = Set<Int>()
        return (promos + recent).filter { seen.insert($0.id).inserted }
    }

    /// Cerca carte singole per nome (e numero) nei set promo e recenti di CardTrader.
    public func searchCards(name: String, number: String?) async throws -> [SearchHit] {
        let target = Self.normalize(name)
        guard !target.isEmpty else { return [] }
        let wantedNumber = number.map(Self.trimNumber)
        var hits: [SearchHit] = []
        for expansion in try await searchableExpansions() {
            guard let blueprints = try? await blueprints(expansionID: expansion.id) else { continue }
            for bp in blueprints where bp.isSingleCard && Self.normalize(bp.name).contains(target) {
                if let wantedNumber {
                    let raw = bp.fixed_properties?["collector_number"]?.stringValue ?? ""
                    let digits = String(raw.split(separator: "/").first ?? "").filter(\.isNumber)
                    guard Self.trimNumber(digits) == wantedNumber else { continue }
                }
                hits.append(SearchHit(blueprint: bp, expansionName: expansion.name, expansionCode: expansion.code))
            }
        }
        return hits
    }

    /// Tutte le espansioni Pokémon di CardTrader (anche giapponesi, promo, cinesi...).
    public func pokemonExpansions() async throws -> [Expansion] {
        let gameID = try await pokemonGame()
        return try await allExpansions().filter { $0.game_id == gameID }
    }

    /// Scarica le carte di un'espansione senza tenerle in memoria (serve per costruire l'indice completo).
    public func downloadBlueprints(expansionID: Int) async throws -> [Blueprint] {
        if let cached = blueprintsByExpansion[expansionID] { return cached }
        var components = URLComponents(url: base.appending(path: "blueprints/export"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "expansion_id", value: String(expansionID))]
        return try await get(components.url!)
    }

    /// Blueprint già scaricato (dopo una ricerca), per id.
    public func cachedBlueprint(id: Int) -> (blueprint: Blueprint, expansion: Expansion?)? {
        for (expansionID, list) in blueprintsByExpansion {
            if let bp = list.first(where: { $0.id == id }) {
                return (bp, expansions?.first { $0.id == expansionID })
            }
        }
        return nil
    }

    /// Prodotti sigillati (ETB, box, buste, collezioni...) di un set.
    public func sealedProducts(setNameEN: String, setCode: String) async throws -> [Blueprint] {
        guard let expansion = try await candidateExpansions(setNameEN: setNameEN, setCode: setCode).first else { return [] }
        return try await blueprints(expansionID: expansion.id).filter { !$0.isSingleCard }
    }

    public func products(blueprintID: Int) async throws -> [Product] {
        var components = URLComponents(url: base.appending(path: "marketplace/products"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "blueprint_id", value: String(blueprintID))]
        // La risposta è un dizionario { "<blueprint_id>": [prodotti] }.
        let response: [String: [Product]] = try await get(components.url!)
        return response.values.flatMap { $0 }
    }

    // MARK: - Cache

    private func pokemonGame() async throws -> Int {
        if let pokemonGameID { return pokemonGameID }
        let games: [Game] = try await getList(base.appending(path: "games"))
        let id = games.first { ($0.name ?? $0.display_name ?? "").lowercased().contains("pok") }?.id ?? 5
        pokemonGameID = id
        return id
    }

    private var expansionsTask: Task<[Expansion], Error>?
    private var blueprintTasks: [Int: Task<[Blueprint], Error>] = [:]

    /// Una sola richiesta anche se più carte la chiedono insieme (aggiornamento in parallelo).
    private func allExpansions() async throws -> [Expansion] {
        if let expansions { return expansions }
        if let expansionsTask { return try await expansionsTask.value }
        let task = Task { () throws -> [Expansion] in try await self.get(self.base.appending(path: "expansions")) }
        expansionsTask = task
        do {
            let list = try await task.value
            expansions = list
            return list
        } catch {
            expansionsTask = nil   // al prossimo tentativo si riprova
            throw error
        }
    }

    private func blueprints(expansionID: Int) async throws -> [Blueprint] {
        if let cached = blueprintsByExpansion[expansionID] { return cached }
        if let running = blueprintTasks[expansionID] { return try await running.value }
        var components = URLComponents(url: base.appending(path: "blueprints/export"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "expansion_id", value: String(expansionID))]
        let url = components.url!
        let task = Task { () throws -> [Blueprint] in try await self.get(url) }
        blueprintTasks[expansionID] = task
        defer { blueprintTasks[expansionID] = nil }
        let list = try await task.value
        blueprintsByExpansion[expansionID] = list
        return list
    }

    // MARK: - HTTP

    /// Alcuni endpoint restituiscono un array, altri `{ "array": [...] }`.
    private func getList<T: Decodable>(_ url: URL) async throws -> [T] {
        let data = try await raw(url)
        if let list = try? JSONDecoder().decode([T].self, from: data) { return list }
        return try JSONDecoder().decode(WrappedArray<T>.self, from: data).array
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        let data = try await raw(url)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw PriceError.decoding(error, url) }
    }

    /// Distanza minima tra due richieste (CardTrader limita le richieste al secondo).
    private let minInterval: Duration = .milliseconds(150)
    private var nextSlot = ContinuousClock.now

    /// Richiesta con limite di frequenza e fino a 3 nuovi tentativi per errori temporanei
    /// (troppe richieste, errori del server, rete lenta).
    private func raw(_ url: URL) async throws -> Data {
        var lastError: Error = PriceError.http(0, url)
        for attempt in 0..<4 {
            // Prenota il prossimo "turno" prima di attendere: funziona anche con più richieste in parallelo.
            let now = ContinuousClock.now
            let slot = max(now, nextSlot)
            nextSlot = slot + minInterval
            if slot > now { try await Task.sleep(until: slot, clock: .continuous) }

            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 30
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { return data }
                if (200..<300).contains(http.statusCode) { return data }
                lastError = PriceError.http(http.statusCode, url)
                guard http.statusCode == 429 || http.statusCode >= 500 else { throw lastError }
            } catch let error as URLError where [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                                                 .cannotConnectToHost, .dnsLookupFailed].contains(error.code) {
                lastError = error
            }
            try await Task.sleep(for: .seconds(Double(attempt + 1)))
        }
        throw lastError
    }

    public static func normalize(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    public static func trimNumber(_ s: String) -> String {
        let trimmed = s.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed).lowercased()
    }
}

// MARK: - Calcolo del prezzo

extension CardTraderClient {
    /// Prezzo = 25° percentile degli annunci che corrispondono a variante, condizione e lingua:
    /// la fascia bassa ma tipica del mercato, saltando le offerte "civetta" più basse.
    /// Con meno di `percentileMinimum` annunci si usa la mediana di quelli disponibili.
    public static func quote(from products: [Product], variant: CardVariant, language: String?,
                             condition: CardCondition = .nearMint, blueprintID: Int) -> PriceQuote? {
        func flag(_ p: Product, _ needle: String) -> Bool? {
            guard let hash = p.properties_hash else { return nil }
            return hash.first { $0.key.lowercased().contains(needle) }?.value.boolValue
        }
        func text(_ p: Product, _ needle: String) -> String? {
            p.properties_hash?.first { $0.key.lowercased().contains(needle) }?.value.stringValue
        }

        let matching = products.filter { p in
            guard p.amount != nil, (p.quantity ?? 1) > 0 else { return false }
            let isReverse = flag(p, "reverse") ?? false
            let isFirst = flag(p, "first_edition") ?? false
            if (variant == .reverse) != isReverse { return false }
            if (variant == .firstEdition) != isFirst { return false }
            if let listed = text(p, "condition")?.lowercased(), !condition.cardTraderNames.contains(listed) { return false }
            if flag(p, "altered") == true || flag(p, "signed") == true || p.graded == true { return false }
            return true
        }

        // Lingua rigorosa: solo annunci nella lingua della carta.
        var pool = matching
        if let language {
            pool = matching.filter { p in
                guard let value = text(p, "language") else { return false }
                return CardLanguage.matches(propertyValue: value, language: language)
            }
        }

        let prices = pool.compactMap(\.amount).sorted()
        guard !prices.isEmpty else { return nil }
        let (value, metric) = Self.marketValue(prices)
        let currency = pool.first?.currency ?? "EUR"
        var quote = PriceQuote(source: .cardtrader, metric: metric, originalAmount: value, originalCurrency: currency,
                               amount: value, currency: currency, updated: Date(),
                               extras: ["Minimo": prices.first!], sampleSize: pool.count,
                               link: URL(string: "https://www.cardtrader.com/cards/\(blueprintID)"))
        if let language {
            let name = CardLanguage.italianNames[language] ?? language
            quote.languageNote = "solo annunci in \(name) \(condition.isNearMint ? "Near Mint" : condition.shortName): \(pool.count) su \(products.count)"
        }
        return quote
    }
}

extension CardTraderClient {
    /// Sotto questo numero di annunci il percentile è poco affidabile.
    public static let percentileMinimum = 8

    /// 25° percentile (interpolato) con abbastanza annunci, altrimenti mediana. `sorted` deve essere ordinato.
    public static func marketValue(_ sorted: [Double]) -> (value: Double, metric: String) {
        guard sorted.count >= percentileMinimum else {
            return ((PriceAggregator.median(sorted) * 100).rounded() / 100, "Mediana \(sorted.count) annunci")
        }
        let position = Double(sorted.count - 1) * 0.25
        let lower = Int(position.rounded(.down)), upper = min(lower + 1, sorted.count - 1)
        let value = sorted[lower] + (sorted[upper] - sorted[lower]) * (position - Double(lower))
        return ((value * 100).rounded() / 100, "25° percentile \(sorted.count) annunci")
    }
}

// MARK: - Carte gradate

extension CardTraderClient {
    /// Nomi con cui i venditori scrivono gli enti di gradazione nella descrizione.
    static let gradingAliases: [(company: String, aliases: [String])] = [
        ("PSA", ["psa"]),
        ("BGS", ["bgs", "beckett", "bvg"]),
        ("CGC", ["cgc"]),
        ("GRAAD", ["graad"]),
        ("TAG", ["tag"]),
        ("ACE", ["ace"]),
        ("GSG", ["gsg"]),
        ("AI Grading", ["aigrad", "aigrading", "ai grading", "ai grad"]),
    ]

    /// Legge ente e voto dalla descrizione: "[PSA 10.0] Gem Mint" → PSA 10, "Graad 9,5" → GRAAD 9.5.
    public static func parseGrading(_ description: String) -> Grading? {
        let text = description.lowercased()
        for (company, aliases) in gradingAliases {
            for alias in aliases {
                let pattern = "(?<![a-z])" + NSRegularExpression.escapedPattern(for: alias)
                    + #"\s*[:\-]?\s*(10|[1-9](?:[.,]5)?)(?:[.,]0)?(?![0-9])"#
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range(at: 1), in: text) else { continue }
                return Grading(company: company, grade: text[range].replacingOccurrences(of: ",", with: "."))
            }
        }
        return nil
    }

    static func normalizedGrade(_ grade: String) -> String {
        let g = grade.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        return g.hasSuffix(".0") ? String(g.dropLast(2)) : g
    }

    static func sameCompany(_ a: String, _ b: String) -> Bool {
        let na = normalize(a), nb = normalize(b)
        if na == nb { return true }
        // "Beckett" scritto per esteso nella collezione = BGS.
        let beckett: Set<String> = ["bgs", "beckett", "bvg"]
        return beckett.contains(na) && beckett.contains(nb)
    }

    /// Prezzo di una carta gradata: mediana dei 5 annunci più economici con lo stesso ente e voto,
    /// nella lingua della carta. Gli annunci gradati senza voto leggibile vengono ignorati.
    public static func gradedQuote(from products: [Product], grading: Grading, variant: CardVariant,
                                   language: String?, blueprintID: Int) -> PriceQuote? {
        let pool = gradedPool(products, grading: grading, variant: variant, language: language)
        let prices = pool.compactMap(\.amount).sorted().prefix(5)
        guard !prices.isEmpty else { return nil }
        let median = PriceAggregator.median(Array(prices))
        let currency = pool.first?.currency ?? "EUR"
        var quote = PriceQuote(source: .cardtrader, metric: "Mediana annunci \(grading.displayName)",
                               originalAmount: median, originalCurrency: currency, amount: median, currency: currency,
                               updated: Date(), extras: ["Minimo": prices.first!], sampleSize: pool.count,
                               link: URL(string: "https://www.cardtrader.com/cards/\(blueprintID)"))
        let name = language.map { " in " + (CardLanguage.italianNames[$0] ?? $0) } ?? ""
        quote.languageNote = "solo annunci \(grading.displayName)\(name): \(pool.count) su \(products.count)"
        return quote
    }

    static func gradedPool(_ products: [Product], grading: Grading, variant: CardVariant, language: String?) -> [Product] {
        let wanted = normalizedGrade(grading.grade)
        return products.filter { p in
            guard p.graded == true, p.amount != nil, (p.quantity ?? 1) > 0,
                  let parsed = p.description.flatMap(parseGrading),
                  sameCompany(parsed.company, grading.company), normalizedGrade(parsed.grade) == wanted else { return false }
            let hash = p.properties_hash ?? [:]
            let isReverse = hash.first { $0.key.contains("reverse") }?.value.boolValue ?? false
            let isFirst = hash.first { $0.key.contains("first_edition") }?.value.boolValue ?? false
            if (variant == .reverse) != isReverse || (variant == .firstEdition) != isFirst { return false }
            guard let language else { return true }
            let value = hash.first { $0.key.contains("language") }?.value.stringValue
            return value.map { CardLanguage.matches(propertyValue: $0, language: language) } ?? false
        }
    }

    /// Spiegazione quando non c'è un prezzo per la gradata (es. "3 annunci gradati, nessuno PSA 10 in italiano").
    public static func gradedFailure(_ products: [Product], grading: Grading, language: String?) -> String {
        let graded = products.filter { $0.graded == true }
        let name = language.map { " in " + (CardLanguage.italianNames[$0] ?? $0) } ?? ""
        if graded.isEmpty { return "Nessuna copia gradata in vendita su CardTrader" }
        let sameGrade = graded.filter { p in
            guard let g = p.description.flatMap(parseGrading) else { return false }
            return sameCompany(g.company, grading.company) && normalizedGrade(g.grade) == normalizedGrade(grading.grade)
        }
        if sameGrade.isEmpty {
            return "\(graded.count) annunci gradati, nessuno \(grading.displayName)"
        }
        return "\(sameGrade.count) annunci \(grading.displayName), ma nessuno\(name)"
    }
}

private struct WrappedArray<T: Decodable>: Decodable { var array: [T] }

extension CardTraderClient {
    /// Prezzo di un sigillato = mediana dei 5 annunci più economici nella lingua scelta.
    public static func sealedQuote(from products: [Product], language: String?, blueprintID: Int) -> PriceQuote? {
        let pool = products.filter { p in
            guard p.amount != nil, (p.quantity ?? 1) > 0, p.graded != true else { return false }
            guard let language else { return true }
            // Annunci senza lingua indicata: esclusi (non possiamo sapere se è la lingua giusta).
            let value = p.properties_hash?.first { $0.key.lowercased().contains("language") }?.value.stringValue
            return value.map { CardLanguage.matches(propertyValue: $0, language: language) } ?? false
        }
        let prices = pool.compactMap(\.amount).sorted().prefix(5)
        guard !prices.isEmpty else { return nil }
        let median = PriceAggregator.median(Array(prices))
        let currency = pool.first?.currency ?? "EUR"
        var quote = PriceQuote(source: .cardtrader, metric: "Mediana 5 annunci", originalAmount: median, originalCurrency: currency,
                               amount: median, currency: currency, updated: Date(), extras: ["Minimo": prices.first!],
                               sampleSize: pool.count, link: URL(string: "https://www.cardtrader.com/cards/\(blueprintID)"))
        if let language {
            quote.languageNote = "solo annunci in \(CardLanguage.italianNames[language] ?? language): \(pool.count) su \(products.count)"
        }
        return quote
    }
}

/// Valore JSON generico, per i campi "liberi" come `properties_hash`.
public enum JSONValue: Decodable, Sendable, Hashable {
    case string(String), number(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else { self = .null } // oggetti/array annidati: non ci servono
    }

    public var stringValue: String? {
        switch self {
        case let .string(s): s
        case let .number(n): n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(n)) : String(n)
        case let .bool(b): String(b)
        case .null: nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case let .bool(b): b
        case let .string(s): ["true", "yes", "1"].contains(s.lowercased())
        case let .number(n): n != 0
        case .null: nil
        }
    }
}
