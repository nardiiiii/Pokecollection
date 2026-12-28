import Foundation

/// Client per https://tcgdex.dev — API gratuita, senza chiave, che include
/// i prezzi di Cardmarket (EUR) e TCGplayer (USD) aggiornati ogni giorno.
public struct TCGdexClient: Sendable {
    public var session: URLSession
    public var baseURL = URL(string: "https://api.tcgdex.net/v2")!

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // Il catalogo italiano (e delle altre lingue) di TCGdex è incompleto: ~16.000 carte contro
    // ~24.000 in inglese, molti set senza logo e carte senza immagine. Per questo usiamo SEMPRE
    // l'inglese come base completa e sovrapponiamo nomi/immagini localizzati quando esistono.

    /// Ricerca per nome in inglese + lingua scelta, risultati uniti per id.
    /// `limit` nil = tutti i risultati.
    public func search(name: String, language: CatalogLanguage, limit: Int? = 100) async throws -> [CardSummary] {
        async let english = rawSearch(name: name, language: .en, limit: limit)
        let localized = language == .en ? [] : ((try? await rawSearch(name: name, language: language, limit: limit)) ?? [])
        let base = (try? await english) ?? []
        if base.isEmpty && localized.isEmpty {
            _ = try await english // propaga l'eventuale errore di rete
        }
        return Self.merge(base: base, localized: localized).filter { !Self.isDigitalOnly(id: $0.id) }
    }

    private func rawSearch(name: String, language: CatalogLanguage, limit: Int?) async throws -> [CardSummary] {
        var components = URLComponents(url: baseURL.appending(path: "\(language.rawValue)/cards"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        if let limit { components.queryItems!.append(URLQueryItem(name: "pagination:itemsPerPage", value: String(limit))) }
        let raw: [RawSummary] = try await get(components.url!)
        return raw.map { CardSummary(id: $0.id, localId: $0.localId, name: $0.name, imageBase: $0.image) }
    }

    /// Unisce due liste di carte: ordine e completezza dalla base, nome e immagine dalla versione
    /// localizzata se disponibili; in coda le carte presenti solo nella lista localizzata.
    static func merge(base: [CardSummary], localized: [CardSummary]) -> [CardSummary] {
        let byID = Dictionary(localized.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result = base.map { card -> CardSummary in
            guard let loc = byID[card.id] else { return card }
            return CardSummary(id: card.id, localId: card.localId, name: loc.name, imageBase: loc.imageBase ?? card.imageBase)
        }
        let baseIDs = Set(base.map(\.id))
        result += localized.filter { !baseIDs.contains($0.id) }
        return result
    }

    /// Dettaglio carta nella lingua scelta; se manca (o manca l'immagine) usa l'inglese.
    public func card(id: String, language: CatalogLanguage) async throws -> TCGdexCard {
        let englishURL = baseURL.appending(path: "en/cards/\(id)")
        if language == .en {
            do { return try await get(englishURL) } catch PriceError.http(404, _) { return try await japaneseCard(id: id) }
        }
        do {
            var card: TCGdexCard = try await get(baseURL.appending(path: "\(language.rawValue)/cards/\(id)"))
            if card.image == nil || card.set.logo == nil || card.pricing == nil,
               let english: TCGdexCard = try? await get(englishURL) {
                card.image = card.image ?? english.image
                card.set.logo = card.set.logo ?? english.set.logo
                card.pricing = card.pricing ?? english.pricing
            }
            return card
        } catch PriceError.http(404, _) {
            do {
                return try await get(englishURL)
            } catch PriceError.http(404, _) {
                return try await japaneseCard(id: id)
            }
        }
    }

    /// Set del catalogo giapponese o cinese tradizionale (es. "S12a", "SV9"), per i set fuori dal catalogo principale.
    public func asianSet(id: String) async throws -> (details: SetDetails, origin: String) {
        // "SM1+" → "SM1%2B" (il "+" non codificato diventa uno spazio).
        let encoded = id.replacingOccurrences(of: "+", with: "%2B")
        let url = { (language: String) in URL(string: self.baseURL.absoluteString + "/\(language)/sets/" + encoded)! }
        do {
            return (try await get(url("ja")), "ja")
        } catch PriceError.http(404, _) {
            return (try await get(url("zh-tw")), "zh-tw")
        }
    }

    /// Carta del catalogo giapponese (id come "S12a-212"); se manca, del catalogo cinese tradizionale.
    public func japaneseCard(id: String) async throws -> TCGdexCard {
        do {
            var card: TCGdexCard = try await get(baseURL.appending(path: "ja/cards/\(id)"))
            card.catalogLanguage = "ja"
            return card
        } catch PriceError.http(404, _) {
            var card: TCGdexCard = try await get(baseURL.appending(path: "zh-tw/cards/\(id)"))
            card.catalogLanguage = "zh-tw"
            return card
        }
    }

    /// Carte giapponesi di un Pokémon (per numero di Pokédex): i nomi giapponesi non si possono cercare in italiano.
    public func japaneseCards(dexID: Int) async throws -> [CardSummary] {
        let raw: [RawSummary] = try await get(baseURL.appending(path: "ja/cards").appending(queryItems: [
            URLQueryItem(name: "dexId", value: "eq:\(dexID)"),   // "eq:" = esatto (senza, 6 trova anche 16, 60...)
        ]))
        return raw.map { CardSummary(id: $0.id, localId: $0.localId, name: $0.name, imageBase: $0.image, origin: "ja") }
    }

    /// Tutti i set (base inglese, nomi/loghi localizzati), dal più recente al più vecchio.
    public func sets(language: CatalogLanguage) async throws -> [SetSummary] {
        async let englishList: [SetSummary] = get(baseURL.appending(path: "en/sets"))
        var localized: [SetSummary] = []
        if language != .en {
            localized = (try? await get(baseURL.appending(path: "\(language.rawValue)/sets"))) ?? []
        }
        let english = try await englishList
        let byID = Dictionary(localized.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let merged = english.map { set -> SetSummary in
            guard let loc = byID[set.id] else { return set }
            var copy = set
            copy.name = loc.name.trimmingCharacters(in: .whitespaces)
            copy.logo = loc.logo ?? set.logo
            copy.symbol = loc.symbol ?? set.symbol
            return copy
        }
        var result = merged.filter { !Self.isDigitalOnly(id: $0.id) && ClassicCollections.subset(forSubsetID: $0.id) == nil }
        for subset in ClassicCollections.all {
            guard let parent = result.firstIndex(where: { $0.id == subset.parentID }) else { continue }
            let extra = merged.first { $0.id == subset.subsetID }?.cardCount?.total ?? subset.printedNumbers.count
            let currentTotal = result[parent].cardCount?.total ?? 0
            result[parent].cardCount?.total = currentTotal + extra
        }
        return result.reversed()
    }

    /// Serie (Megaevoluzione, Scarlatto e Violetto...) con i loro set, dalla più recente.
    public func seriesWithSets(language: CatalogLanguage) async throws -> [SeriesGroup] {
        struct SerieSummary: Decodable { var id: String; var name: String; var logo: String? }
        struct SerieDetail: Decodable {
            var id: String; var name: String; var logo: String?; var releaseDate: String?
            var sets: [Ref]
            struct Ref: Decodable { var id: String }
        }
        async let allSets = sets(language: language)
        async let englishSeries: [SerieSummary] = get(baseURL.appending(path: "en/series"))
        let localizedSeries: [SerieSummary] = language == .en ? [] :
            ((try? await get(baseURL.appending(path: "\(language.rawValue)/series"))) ?? [])
        let localizedNames = Dictionary(localizedSeries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        let summaries = try await englishSeries.filter { $0.id != "tcgp" }
        let details: [SerieDetail] = await withTaskGroup(of: SerieDetail?.self) { group in
            for serie in summaries {
                group.addTask { try? await self.get(self.baseURL.appending(path: "en/series/\(serie.id)")) }
            }
            var result: [SerieDetail] = []
            for await detail in group { if let detail { result.append(detail) } }
            return result
        }
        let setsByID = Dictionary(try await allSets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var assigned = Set<String>()
        var groups: [SeriesGroup] = details.compactMap { detail in
            let sets = detail.sets.compactMap { setsByID[$0.id] }.reversed()
            guard !sets.isEmpty else { return nil }
            sets.forEach { assigned.insert($0.id) }
            let localized = localizedNames[detail.id]
            return SeriesGroup(id: detail.id, name: localized?.name ?? detail.name,
                               logo: localized?.logo ?? detail.logo, releaseDate: detail.releaseDate ?? "",
                               sets: Array(sets))
        }
        groups.sort { $0.releaseDate > $1.releaseDate }
        let orphans = try await allSets.filter { !assigned.contains($0.id) }
        if !orphans.isEmpty {
            groups.append(SeriesGroup(id: "other", name: language == .it ? "Altro" : "Other", logo: nil,
                                      releaseDate: "", sets: orphans))
        }
        return groups
    }

    /// Carte di un set: lista completa inglese + nomi/immagini localizzati
    /// + eventuali ristampe Classic Collection che fisicamente fanno parte del set.
    public func set(id: String, language: CatalogLanguage) async throws -> SetDetails {
        var details = try await mergedSet(id: id, language: language)
        if let subset = ClassicCollections.subset(forParentID: id),
           let classic = try? await mergedSet(id: subset.subsetID, language: language) {
            let existing = Set(details.cards.map(\.id))
            details.cards += classic.cards.filter { !existing.contains($0.id) }
            if details.cardCount != nil { details.cardCount!.total = (details.cardCount!.total ?? 0) + classic.cards.count }
        }
        return details
    }

    private func mergedSet(id: String, language: CatalogLanguage) async throws -> SetDetails {
        async let englishSet: SetDetails = get(baseURL.appending(path: "en/sets/\(id)"))
        guard language != .en else { return try await englishSet }
        let localized: SetDetails? = try? await get(baseURL.appending(path: "\(language.rawValue)/sets/\(id)"))
        var english: SetDetails
        do {
            english = try await englishSet
        } catch {
            if let localized { return localized }
            throw error
        }
        guard let localized else { return english }
        let byID = Dictionary(localized.cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        english.cards = english.cards.map { card in
            guard let loc = byID[card.id] else { return card }
            return .init(id: card.id, localId: card.localId, name: loc.name, image: loc.image ?? card.image)
        }
        let englishIDs = Set(english.cards.map(\.id))
        english.cards += localized.cards.filter { !englishIDs.contains($0.id) }
        english.name = localized.name.trimmingCharacters(in: .whitespaces)
        english.logo = localized.logo ?? english.logo
        english.serie = localized.serie ?? english.serie
        return english
    }

    /// Ricerca "intelligente": "charizard 4" o "charizard 020/189" filtra anche per numero.
    public func smartSearch(_ text: String, language: CatalogLanguage) async throws -> [CardSummary] {
        let (name, number) = Self.parseQuery(text)
        guard !name.isEmpty else { return [] }
        let results = try await search(name: name, language: language, limit: number == nil ? 100 : nil)
        guard let number else { return results }
        let target = CardTraderClient.trimNumber(number)
        return results.filter { card in
            let printed = ClassicCollections.printedNumber(forCardID: card.id).map { String($0.split(separator: "/")[0]) }
            return CardTraderClient.trimNumber(printed ?? card.localId) == target
        }
    }

    /// I set di Pokémon TCG Pocket (A1, A2a, P-A...) sono solo digitali: non hanno prezzi reali.
    public static func isDigitalOnly(id: String) -> Bool {
        id.range(of: #"^(A\d|P-A)"#, options: .regularExpression) != nil
    }

    /// Separa nome e numero di collezione: "Pikachu 025/165" → ("Pikachu", "025").
    public static func parseQuery(_ text: String) -> (name: String, number: String?) {
        var words = text.split(separator: " ").map(String.init)
        guard let last = words.last else { return ("", nil) }
        let numberPart = String(last.split(separator: "/").first ?? "")
        let looksLikeNumber = numberPart.contains(where: \.isNumber) && numberPart.count <= 6
            && (last.contains("/") || numberPart.allSatisfy(\.isNumber))
        if words.count > 1, looksLikeNumber {
            words.removeLast()
            return (words.joined(separator: " "), numberPart)
        }
        return (text.trimmingCharacters(in: .whitespaces), nil)
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw PriceError.http(http.statusCode, url)
        }
        do {
            return try JSONDecoder.tcgdex.decode(T.self, from: data)
        } catch {
            throw PriceError.decoding(error, url)
        }
    }

    private struct RawSummary: Decodable {
        var id: String
        var localId: String
        var name: String
        var image: String?
    }
}

public enum PriceError: LocalizedError {
    case http(Int, URL)
    case decoding(Error, URL)
    case noPrices

    public var errorDescription: String? {
        switch self {
        case let .http(code, url): "Errore HTTP \(code) da \(url.host() ?? "server")"
        case let .decoding(error, _): "Risposta non valida: \(error.localizedDescription)"
        case .noPrices: "Nessun prezzo disponibile per questa carta/variante"
        }
    }
}

// MARK: - Set

public struct SeriesGroup: Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var logo: String?
    public var releaseDate: String
    public var sets: [SetSummary]

    public var logoURL: URL? { logo.flatMap { URL(string: $0 + ".png") } }

    public init(id: String, name: String, logo: String?, releaseDate: String, sets: [SetSummary]) {
        self.id = id
        self.name = name
        self.logo = logo
        self.releaseDate = releaseDate
        self.sets = sets
    }
}

public struct SetSummary: Decodable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var logo: String?
    public var symbol: String?
    public var cardCount: TCGdexCard.SetInfo.CardCount?

    public var logoURL: URL? { logo.flatMap { URL(string: $0 + ".png") } }
    public var symbolURL: URL? { symbol.flatMap { URL(string: $0 + ".png") } }

    /// Set che non è nel catalogo principale (es. solo CardTrader): basta id e nome.
    public init(id: String, name: String, logo: String? = nil, symbol: String? = nil,
                cardCount: TCGdexCard.SetInfo.CardCount? = nil) {
        self.id = id
        self.name = name
        self.logo = logo
        self.symbol = symbol
        self.cardCount = cardCount
    }
}

public struct SetDetails: Decodable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var logo: String?
    public var releaseDate: String?
    public var serie: Serie?
    public var cardCount: TCGdexCard.SetInfo.CardCount?
    public var cards: [RawCard]

    public struct Serie: Decodable, Sendable { public var id: String; public var name: String }
    public struct RawCard: Decodable, Sendable {
        public var id: String
        public var localId: String
        public var name: String
        public var image: String?
    }

    public var logoURL: URL? { logo.flatMap { URL(string: $0 + ".png") } }
    public var summaries: [CardSummary] {
        cards.map { CardSummary(id: $0.id, localId: $0.localId, name: $0.name, imageBase: $0.image) }
    }
}

// MARK: - Modello della carta

public struct TCGdexCard: Decodable, Sendable {
    public var id: String
    public var localId: String
    public var name: String
    public var image: String?
    public var rarity: String?
    public var set: SetInfo
    public var variants: Variants?
    public var pricing: Pricing?
    /// Numeri di Pokédex dei Pokémon raffigurati (vuoto per Allenatori/Energie).
    public var dexId: [Int]?
    /// Immagine da un'altra fonte (carte solo CardTrader).
    public var externalImage: String?
    /// "ja" se la carta arriva dal catalogo giapponese (set e prodotti diversi da quelli internazionali).
    public var catalogLanguage: String?

    enum CodingKeys: String, CodingKey {
        case id, localId, name, image, rarity, set, variants, pricing, dexId
    }

    /// Carta costruita da un'altra fonte (es. CardTrader) quando TCGdex non la conosce.
    public init(id: String, localId: String, name: String, setID: String, setName: String,
                rarity: String? = nil, externalImage: String? = nil) {
        self.id = id
        self.localId = localId
        self.name = name
        self.rarity = rarity
        self.set = SetInfo(id: setID, name: setName)
        self.externalImage = externalImage
    }

    public struct SetInfo: Decodable, Sendable {
        public var id: String
        public var name: String
        public var logo: String?
        public var cardCount: CardCount?

        public init(id: String, name: String, logo: String? = nil, cardCount: CardCount? = nil) {
            self.id = id
            self.name = name
            self.logo = logo
            self.cardCount = cardCount
        }

        public struct CardCount: Decodable, Sendable, Hashable {
            public var official: Int?
            public var total: Int?

            public init(official: Int?, total: Int?) {
                self.official = official
                self.total = total
            }
        }
    }

    public struct Variants: Decodable, Sendable {
        public var normal: Bool?
        public var holo: Bool?
        public var reverse: Bool?
        public var firstEdition: Bool?
    }

    public struct Pricing: Decodable, Sendable {
        public var cardmarket: Cardmarket?
        public var tcgplayer: TCGplayer?
    }

    /// Prezzi Cardmarket. I campi con suffisso `-holo` si riferiscono alla versione reverse holo.
    public struct Cardmarket: Decodable, Sendable {
        public var idProduct: Int?
        public var updated: Date?
        public var unit: String?
        public var avg, low, trend, avg1, avg7, avg30: Double?
        public var avgHolo, lowHolo, trendHolo, avg1Holo, avg7Holo, avg30Holo: Double?

        enum CodingKeys: String, CodingKey {
            case idProduct, updated, unit, avg, low, trend, avg1, avg7, avg30
            case avgHolo = "avg-holo", lowHolo = "low-holo", trendHolo = "trend-holo"
            case avg1Holo = "avg1-holo", avg7Holo = "avg7-holo", avg30Holo = "avg30-holo"
        }
    }

    /// Prezzi TCGplayer, una voce per variante ("normal", "holofoil", "reverse-holofoil", ...).
    public struct TCGplayer: Decodable, Sendable {
        public var updated: Date?
        public var unit: String?
        public var variants: [String: Entry]

        public struct Entry: Decodable, Sendable {
            public var productId: Int?
            public var lowPrice, midPrice, highPrice, marketPrice, directLowPrice: Double?
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            var variants: [String: Entry] = [:]
            var updated: Date?
            var unit: String?
            for key in container.allKeys {
                switch key.stringValue {
                case "updated": updated = try? container.decode(Date.self, forKey: key)
                case "unit": unit = try? container.decode(String.self, forKey: key)
                default:
                    if let entry = try? container.decode(Entry.self, forKey: key) {
                        variants[key.stringValue] = entry
                    }
                }
            }
            self.variants = variants
            self.updated = updated
            self.unit = unit
        }
    }

    public var imageBase: String? { image }
    public var thumbnailURL: URL? {
        image.flatMap { URL(string: $0 + "/low.png") } ?? tcgplayerImageURL(large: false) ?? externalImage.flatMap(URL.init(string:))
    }
    public var imageURL: URL? {
        image.flatMap { URL(string: $0 + "/high.png") } ?? tcgplayerImageURL(large: true) ?? externalImage.flatMap(URL.init(string:))
    }

    /// Alcune carte (es. le ristampe delle Classic Collection) su TCGdex non hanno immagine:
    /// in quel caso usiamo la foto del prodotto TCGplayer.
    public func tcgplayerImageURL(large: Bool) -> URL? {
        guard let productID = pricing?.tcgplayer?.variants.values.compactMap(\.productId).first else { return nil }
        return URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(productID)_\(large ? "in_1000x1000" : "200w").jpg")
    }

    /// Varianti disponibili secondo il catalogo (in ordine sensato).
    public var availableVariants: [CardVariant] {
        guard let v = variants else { return CardVariant.allCases }
        var result: [CardVariant] = []
        if v.normal == true { result.append(.normal) }
        if v.holo == true { result.append(.holo) }
        if v.reverse == true { result.append(.reverse) }
        if v.firstEdition == true { result.append(.firstEdition) }
        return result.isEmpty ? CardVariant.allCases : result
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension JSONDecoder {
    static let tcgdex: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = withFraction.date(from: string) ?? ISO8601DateFormatter().date(from: string) {
                return date
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Data non valida: \(string)"))
        }
        return decoder
    }()
}
