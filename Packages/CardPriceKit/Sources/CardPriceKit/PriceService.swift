import Foundation

/// Quale valore di Cardmarket usare come "prezzo" della carta.
public enum CardmarketMetric: String, Codable, CaseIterable, Sendable, Identifiable {
    case trend, avg30, avg7

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .trend: "Trend"
        case .avg30: "Media 30 giorni"
        case .avg7: "Media 7 giorni"
        }
    }
}

public struct PriceSettings: Sendable {
    public var currency: String
    public var language: CatalogLanguage
    public var cardmarketMetric: CardmarketMetric
    public var aggregator: PriceAggregator
    /// Fonti attive (quelle senza credenziali vengono saltate automaticamente).
    public var enabledSources: Set<PriceSourceID>
    /// Se nessuna fonte ha prezzi nella lingua della carta, usa Cardmarket (media di tutte le lingue).
    public var allowMixedLanguageFallback: Bool = true

    public init(currency: String = "EUR", language: CatalogLanguage = .it,
                cardmarketMetric: CardmarketMetric = .trend, aggregator: PriceAggregator = .init(),
                enabledSources: Set<PriceSourceID> = Set(PriceSourceID.allCases)) {
        self.currency = currency
        self.language = language
        self.cardmarketMetric = cardmarketMetric
        self.aggregator = aggregator
        self.enabledSources = enabledSources
    }
}

/// Cosa vogliamo valutare: una carta precisa, in una variante, eventualmente gradata.
public struct PriceRequest: Sendable {
    public var cardID: String
    public var variant: CardVariant
    public var grading: Grading?
    /// Lingua fisica della carta (es. "it", "en"). Usata per filtrare gli annunci CardTrader.
    public var cardLanguage: String?
    /// Prodotto CardTrader già noto (dall'aggiornamento precedente).
    public var cardTraderBlueprintID: Int?
    /// Quotazioni dell'aggiornamento precedente: se una fonte ora non risponde per un problema temporaneo,
    /// si riusa il suo ultimo prezzo (se recente) invece di far saltare il valore.
    public var previousQuotes: [PriceQuote]
    /// Condizione della copia (ignorata per le gradate).
    public var condition: CardCondition

    public init(cardID: String, variant: CardVariant, grading: Grading? = nil, cardLanguage: String? = nil,
                cardTraderBlueprintID: Int? = nil, previousQuotes: [PriceQuote] = [], condition: CardCondition = .nearMint) {
        self.condition = condition
        self.cardID = cardID
        self.variant = variant
        self.grading = grading
        self.cardLanguage = cardLanguage
        self.cardTraderBlueprintID = cardTraderBlueprintID
        self.previousQuotes = previousQuotes
    }

    /// Per quanto tempo un prezzo precedente può sostituire una fonte che non risponde.
    public static let carryOverMaxAge: TimeInterval = 7 * 24 * 3600
}

/// Punto d'ingresso unico: interroga tutte le fonti in parallelo e calcola la media.
/// Una fonte che fallisce non blocca le altre: finisce in `PriceEstimate.failures`.
public struct PriceService: Sendable {
    public var client: TCGdexClient
    public var converter: CurrencyConverter
    public var cardTrader: CardTraderClient?
    public var ebay: EbayClient?

    public init(client: TCGdexClient = .init(), converter: CurrencyConverter = .init(),
                cardTrader: CardTraderClient? = nil, ebay: EbayClient? = nil) {
        self.client = client
        self.converter = converter
        self.cardTrader = cardTrader
        self.ebay = ebay
    }

    public func estimate(_ request: PriceRequest, settings: PriceSettings) async throws -> (card: TCGdexCard, estimate: PriceEstimate) {
        // Carta presente solo su CardTrader (TCGdex non l'ha ancora): id "ct-<blueprint>".
        if request.cardID.hasPrefix("ct-"), let blueprintID = Int(request.cardID.dropFirst(3)) {
            return try await estimateCardTraderOnly(request, blueprintID: blueprintID, settings: settings)
        }
        let card = try await client.card(id: request.cardID, language: settings.language)
        // eBay e CardTrader lavorano con i nomi inglesi.
        let english = settings.language == .en ? card : (try? await client.card(id: request.cardID, language: .en)) ?? card
        let enabled = settings.enabledSources
        let graded = request.grading != nil

        let language = (request.cardLanguage ?? "en").lowercased()
        var quotes: [PriceQuote] = []
        var failures: [String: String] = [:]
        /// Quotazioni "tutte le lingue": usate solo se mancano fonti specifiche per la lingua.
        var fallbackQuotes: [PriceQuote] = []

        if !graded {
            for quote in Self.rawQuotes(from: card, variant: request.variant, cardmarketMetric: settings.cardmarketMetric,
                                        language: language)
            where enabled.contains(quote.source) {
                // Le carte del catalogo giapponese sono prodotti giapponesi anche su Cardmarket:
                // il loro prezzo è già solo della versione giapponese.
                let support: LanguageSupport = card.catalogLanguage == "ja" && language == "ja"
                    ? .exact : quote.source.languageSupport(for: language)
                let quote = Self.scaled(quote, to: request.condition)
                switch support {
                case .exact: quotes.append(quote)
                case .mixed:
                    var q = quote
                    q.languageNote = quote.source.languageNote(for: language)
                    fallbackQuotes.append(q)
                case .none:
                    failures[quote.source.rawValue] = quote.source.languageNote(for: language).capitalizedFirst
                }
            }
        }

        async let traderResult = cardTraderQuote(card: card, english: english, request: request, language: language,
                                                 enabled: enabled.contains(.cardtrader))
        async let ebayResult = ebayQuote(english: english, request: request, language: language,
                                         enabled: enabled.contains(.ebaySold) || enabled.contains(.ebayListings))
        var foundBlueprintID: Int?
        for result in [await traderResult, await ebayResult] {
            switch result {
            case let .success(found?):
                quotes.append(found.quote)
                if found.quote.source == .cardtrader { foundBlueprintID = found.blueprintID }
            case .success(nil): break
            case let .failure(error):
                // Problema temporaneo (rete, troppe richieste): riusa l'ultimo prezzo valido di quella fonte.
                if error.transient,
                   let previous = request.previousQuotes.first(where: { Self.sameSource($0.source, error.source) }),
                   let updated = previous.updated, Date().timeIntervalSince(updated) < PriceRequest.carryOverMaxAge {
                    var carried = previous
                    carried.amount = previous.originalAmount
                    carried.currency = previous.originalCurrency
                    carried.languageNote = "ultimo prezzo valido (\(Self.relative(updated))): la fonte ora non risponde"
                    quotes.append(carried)
                } else {
                    failures[error.source.rawValue] = error.message
                }
            }
        }
        quotes = quotes.filter { enabled.contains($0.source) }

        var usedFallback = false
        if quotes.isEmpty, !fallbackQuotes.isEmpty, settings.allowMixedLanguageFallback {
            quotes = fallbackQuotes
            usedFallback = true
        } else {
            for q in fallbackQuotes {
                failures[q.source.rawValue] = settings.allowMixedLanguageFallback
                    ? "Escluso: \(q.source.languageNote(for: language))"
                    : "Escluso: non separa i prezzi per lingua"
            }
        }

        var converted: [PriceQuote] = []
        for var quote in quotes {
            do {
                let amount = try await converter.convert(quote.originalAmount, from: quote.originalCurrency, to: settings.currency)
                quote.amount = (amount * 100).rounded() / 100
                quote.currency = settings.currency
                for (key, value) in quote.extras {
                    quote.extras[key] = try await converter.convert(value, from: quote.originalCurrency, to: settings.currency)
                }
                converted.append(quote)
            } catch {
                failures[quote.source.rawValue] = "Conversione valuta non riuscita"
            }
        }
        guard var estimate = settings.aggregator.aggregate(converted, currency: settings.currency, failures: failures) else {
            throw PriceError.noPrices
        }
        estimate.cardLanguage = language
        estimate.languageFallback = usedFallback
        estimate.cardTraderBlueprintID = foundBlueprintID ?? request.cardTraderBlueprintID
        return (card, estimate)
    }

    /// Valore di un prodotto sigillato: CardTrader (prodotto preciso, annunci nella lingua scelta) + eBay.
    /// `setName`: nome del set nella lingua del prodotto (es. "Fiamme Spettrali" per un prodotto italiano).
    public func estimateSealed(setName: String, kindKeywords: String, language: String,
                               cardTraderBlueprintID: Int? = nil, settings: PriceSettings) async throws -> PriceEstimate {
        var quotes: [PriceQuote] = []
        var failures: [String: String] = [:]

        if let blueprintID = cardTraderBlueprintID, let cardTrader, settings.enabledSources.contains(.cardtrader) {
            do {
                let products = try await cardTrader.products(blueprintID: blueprintID)
                if let quote = CardTraderClient.sealedQuote(from: products, language: language, blueprintID: blueprintID) {
                    quotes.append(quote)
                } else {
                    let name = CardLanguage.italianNames[language] ?? language
                    failures[PriceSourceID.cardtrader.rawValue] = products.isEmpty
                        ? "Nessun annuncio in vendita per questo prodotto"
                        : "0 annunci in \(name) su \(products.count) (ci sono solo in altre lingue)"
                }
            } catch {
                failures[PriceSourceID.cardtrader.rawValue] = error.localizedDescription
            }
        }

        if let ebay, settings.enabledSources.contains(.ebaySold) || settings.enabledSources.contains(.ebayListings) {
            var query = "pokemon \(setName) \(kindKeywords)"
            if language != "en", let keyword = CardLanguage.titleKeywords[language]?.first { query += " \(keyword)" }
            let mustContain = (setName + " " + kindKeywords).split(separator: " ").map(String.init).filter { $0.count >= 4 }
            do {
                if let quote = try await ebay.sealedQuote(query: query, mustContain: mustContain, language: language) {
                    quotes.append(quote)
                }
            } catch {
                failures[PriceSourceID.ebaySold.rawValue] = Self.friendlyEbayError(error)
            }
        } else if cardTraderBlueprintID == nil {
            failures[PriceSourceID.cardtrader.rawValue] = "Nessun prodotto CardTrader collegato (Modifica → Prodotto esatto)"
        }

        guard !quotes.isEmpty else {
            if failures.isEmpty { throw SealedPriceError.noSource }
            let detail = failures.sorted { $0.key < $1.key }
                .map { "\(PriceSourceID(rawValue: $0.key)?.displayName ?? $0.key): \($0.value)" }
                .joined(separator: " · ")
            throw SealedPriceError.allFailed(detail)
        }
        var converted: [PriceQuote] = []
        for var quote in quotes {
            quote.amount = (try await converter.convert(quote.originalAmount, from: quote.originalCurrency, to: settings.currency) * 100).rounded() / 100
            quote.currency = settings.currency
            converted.append(quote)
        }
        guard var estimate = settings.aggregator.aggregate(converted, currency: settings.currency, failures: failures) else {
            throw SealedPriceError.noListings
        }
        estimate.cardLanguage = language
        estimate.languageFallback = false
        return estimate
    }

    /// Errori eBay comprensibili (es. account sviluppatore non ancora attivo).
    static func friendlyEbayError(_ error: Error) -> String {
        if let ebay = error as? EbayError { return ebay.localizedDescription }
        if case let PriceError.http(code, _) = error, code == 401 || code == 403 {
            return "eBay ha negato l'accesso (errore \(code)): prova le chiavi da Impostazioni › eBay"
        }
        return error.localizedDescription
    }

    public enum SealedPriceError: LocalizedError {
        case noSource, noListings, allFailed(String)
        public var errorDescription: String? {
            switch self {
            case let .allFailed(detail): detail
            case .noSource: "Scegli il prodotto CardTrader (Modifica) o configura eBay per il prezzo automatico"
            case .noListings: "Nessun annuncio trovato in questa lingua"
            }
        }
    }

    /// Prezzo di una carta che esiste solo nel catalogo CardTrader: solo CardTrader (stessa logica per lingua).
    private func estimateCardTraderOnly(_ request: PriceRequest, blueprintID: Int,
                                        settings: PriceSettings) async throws -> (card: TCGdexCard, estimate: PriceEstimate) {
        let language = (request.cardLanguage ?? "en").lowercased()
        let card = TCGdexCard(id: request.cardID, localId: "", name: "", setID: "", setName: "")
        guard let cardTrader, settings.enabledSources.contains(.cardtrader) else {
            throw PriceError.noPrices
        }
        var request = request
        request.cardTraderBlueprintID = blueprintID
        let result = await cardTraderQuote(card: card, english: card, request: request, language: language, enabled: true)
        var failures: [String: String] = [:]
        var quotes: [PriceQuote] = []
        switch result {
        case let .success(found?): quotes = [found.quote]
        case .success(nil): break
        case let .failure(error):
            if error.transient, let previous = request.previousQuotes.first(where: { $0.source == .cardtrader }),
               let updated = previous.updated, Date().timeIntervalSince(updated) < PriceRequest.carryOverMaxAge {
                var carried = previous
                carried.amount = previous.originalAmount
                carried.currency = previous.originalCurrency
                carried.languageNote = "ultimo prezzo valido (\(Self.relative(updated))): la fonte ora non risponde"
                quotes = [carried]
            } else {
                failures[error.source.rawValue] = error.message
            }
        }
        var converted: [PriceQuote] = []
        for var quote in quotes {
            quote.amount = (try await converter.convert(quote.originalAmount, from: quote.originalCurrency, to: settings.currency) * 100).rounded() / 100
            quote.currency = settings.currency
            converted.append(quote)
        }
        guard var estimate = settings.aggregator.aggregate(converted, currency: settings.currency, failures: failures) else {
            throw PriceError.noPrices
        }
        estimate.cardLanguage = language
        estimate.languageFallback = false
        estimate.cardTraderBlueprintID = blueprintID
        return (card, estimate)
    }

    struct SourceFailure: Error {
        var source: PriceSourceID
        var message: String
        /// true = errore di rete/server (riprovabile); false = la carta non c'è o non ha annunci.
        var transient = true
    }

    struct FoundQuote {
        var quote: PriceQuote
        var blueprintID: Int?
    }

    /// eBay venduti e annunci contano come la stessa fonte per il riuso del prezzo precedente.
    static func sameSource(_ a: PriceSourceID, _ b: PriceSourceID) -> Bool {
        let ebay: Set<PriceSourceID> = [.ebaySold, .ebayListings]
        return a == b || (ebay.contains(a) && ebay.contains(b))
    }

    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(Locale(identifier: "it_IT")))
    }

    private func cardTraderQuote(card: TCGdexCard, english: TCGdexCard, request: PriceRequest, language: String,
                                 enabled: Bool) async -> Result<FoundQuote?, SourceFailure> {
        guard enabled, let cardTrader else { return .success(nil) }
        do {
            // Prodotto già noto: si chiedono direttamente gli annunci (1 richiesta invece di 3).
            if let known = request.cardTraderBlueprintID {
                let products = try await cardTrader.products(blueprintID: known)
                return Self.cardTraderPrice(products, request: request, language: language, blueprintID: known)
            }
            // Le ristampe Classic Collection su CardTrader stanno nel set principale (es. "30th Celebration").
            let classic = ClassicCollections.subset(forSubsetID: card.set.id)
            let setName = classic?.parentNames["en"] ?? english.set.name
            let setCode = classic?.parentID ?? card.set.id
            guard let blueprint = try await cardTrader.blueprint(
                setNameEN: setName, setCode: setCode, localId: card.localId,
                cardmarketID: card.pricing?.cardmarket?.idProduct,
                tcgplayerID: card.pricing?.tcgplayer?.variants.values.compactMap(\.productId).first
            ) else {
                return .failure(.init(source: .cardtrader, message: "Carta non trovata su CardTrader", transient: false))
            }
            let products = try await cardTrader.products(blueprintID: blueprint.id)
            return Self.cardTraderPrice(products, request: request, language: language, blueprintID: blueprint.id)
        } catch {
            return .failure(.init(source: .cardtrader, message: error.localizedDescription))
        }
    }

    /// Carta normale → annunci non gradati; carta gradata → annunci con lo stesso ente e voto.
    static func cardTraderPrice(_ products: [CardTraderClient.Product], request: PriceRequest, language: String,
                                blueprintID: Int) -> Result<FoundQuote?, SourceFailure> {
        if let grading = request.grading {
            guard let quote = CardTraderClient.gradedQuote(from: products, grading: grading, variant: request.variant,
                                                           language: language, blueprintID: blueprintID) else {
                return .failure(.init(source: .cardtrader,
                                      message: CardTraderClient.gradedFailure(products, grading: grading, language: language),
                                      transient: false))
            }
            return .success(FoundQuote(quote: quote, blueprintID: blueprintID))
        }
        let condition = request.condition
        if let quote = CardTraderClient.quote(from: products, variant: request.variant, language: language,
                                              condition: condition, blueprintID: blueprintID) {
            return .success(FoundQuote(quote: quote, blueprintID: blueprintID))
        }
        // Nessun annuncio in questa condizione: prezzo Near Mint con lo sconto tipico.
        if !condition.isNearMint,
           let nearMint = CardTraderClient.quote(from: products, variant: request.variant, language: language,
                                                 condition: .nearMint, blueprintID: blueprintID) {
            return .success(FoundQuote(quote: Self.scaled(nearMint, to: condition), blueprintID: blueprintID))
        }
        return .failure(.init(source: .cardtrader, message: "Nessun annuncio in vendita in questa lingua/variante",
                              transient: false))
    }

    /// Prezzo di una Near Mint riportato a un'altra condizione (es. EX = 85%).
    static func scaled(_ quote: PriceQuote, to condition: CardCondition) -> PriceQuote {
        guard !condition.isNearMint else { return quote }
        var q = quote
        let factor = condition.valueFactor
        q.originalAmount = (quote.originalAmount * factor * 100).rounded() / 100
        q.amount = (quote.amount * factor * 100).rounded() / 100
        q.extras = quote.extras.mapValues { $0 * factor }
        let note = "stima \(condition.shortName): prezzo NM −\(Int(((1 - factor) * 100).rounded()))%"
        q.languageNote = [quote.languageNote, note].compactMap { $0 }.joined(separator: " · ")
        return q
    }

    private func ebayQuote(english: TCGdexCard, request: PriceRequest, language: String,
                           enabled: Bool) async -> Result<FoundQuote?, SourceFailure> {
        guard enabled, let ebay else { return .success(nil) }
        var query = Self.ebayQuery(for: english, variant: request.variant, grading: request.grading)
        // Per le carte non inglesi aggiungiamo la lingua alla ricerca (es. "ita").
        if language != "en", let keyword = CardLanguage.titleKeywords[language]?.first { query += " \(keyword)" }
        do {
            let number = english.printedNumber.map { String($0.split(separator: "/")[0]) } ?? english.localId
            return .success(try await ebay.quote(query: query, mustContainNumber: number, grading: request.grading,
                                                 language: language)
                .map { FoundQuote(quote: request.grading == nil ? Self.scaled($0, to: request.condition) : $0) })
        } catch {
            return .failure(.init(source: .ebaySold, message: Self.friendlyEbayError(error)))
        }
    }

    /// Es. "Charizard VMAX 020/189", "Pikachu 025/165 reverse", "Umbreon VMAX 215/203 PSA 10".
    public static func ebayQuery(for card: TCGdexCard, variant: CardVariant, grading: Grading?) -> String {
        var parts = [card.name]
        if let printed = card.printedNumber {
            // Ristampa Classic Collection: numero originale + "30th" per non confonderla con l'originale.
            parts.append(printed)
            parts.append(card.set.id.hasPrefix("30th") ? "30th" : "classic collection")
        } else if let total = card.set.cardCount?.official, Int(card.localId) != nil {
            let width = max(3, String(total).count)
            let number = String(repeating: "0", count: max(0, width - card.localId.count)) + card.localId
            parts.append("\(number)/\(total)")
        } else {
            parts.append(card.localId)
        }
        switch variant {
        case .reverse: parts.append("reverse")
        case .firstEdition: parts.append("1st edition")
        default: break
        }
        if let grading { parts.append(grading.displayName) }
        return parts.joined(separator: " ")
    }

    /// Estrae la quotazione Cardmarket (in valuta originale) per la variante richiesta.
    public static func rawQuotes(from card: TCGdexCard, variant: CardVariant, cardmarketMetric: CardmarketMetric,
                                 language: String? = nil) -> [PriceQuote] {
        var quotes: [PriceQuote] = []
        // Cardmarket non distingue la Prima Edizione nei dati aggregati: il prezzo sarebbe quello Unlimited.
        if variant != .firstEdition, let cm = card.pricing?.cardmarket,
           var quote = cardmarketQuote(cm, variant: variant, metric: cardmarketMetric) {
            quote.link = cardmarketURL(productID: cm.idProduct, name: card.name, language: language)
            quotes.append(quote)
        }
        return quotes
    }

    /// Id lingua dei filtri di Cardmarket (es. `&language=5` = italiano).
    static let cardmarketLanguageIDs: [String: Int] = [
        "en": 1, "fr": 2, "de": 3, "es": 4, "it": 5, "zh": 6, "zh-cn": 6, "zh-tw": 6, "ja": 7, "pt": 8, "ko": 10,
    ]

    /// Pagina del prodotto su Cardmarket già filtrata sulla lingua della carta; ricerca per nome se manca l'id.
    public static func cardmarketURL(productID: Int?, name: String, language: String?,
                                     condition: CardCondition? = nil) -> URL? {
        var components: URLComponents
        if let productID {
            components = URLComponents(string: "https://www.cardmarket.com/it/Pokemon/Products")!
            components.queryItems = [URLQueryItem(name: "idProduct", value: String(productID))]
        } else {
            components = URLComponents(string: "https://www.cardmarket.com/it/Pokemon/Products/Search")!
            components.queryItems = [URLQueryItem(name: "searchString", value: name)]
        }
        if let language, let id = cardmarketLanguageIDs[language] {
            components.queryItems!.append(URLQueryItem(name: "language", value: String(id)))
        }
        // Condizione minima (1 = Mint … 7 = Poor).
        if let condition { components.queryItems!.append(URLQueryItem(name: "minCondition", value: String(condition.cardmarketID))) }
        return components.url
    }

    /// Pagina della carta su CardTrader (sito in italiano) con lingua e condizione della copia.
    public static func cardTraderURL(blueprintID: Int, language: String?, condition: CardCondition?) -> URL? {
        var components = URLComponents(string: "https://www.cardtrader.com/it/cards/\(blueprintID)")!
        var items: [URLQueryItem] = []
        if let language { items.append(URLQueryItem(name: "language", value: CardCondition.cardTraderLanguageCode(language))) }
        if let condition, let name = condition.cardTraderNames.first {
            items.append(URLQueryItem(name: "condition", value: name.capitalized))
        }
        components.queryItems = items.isEmpty ? nil : items
        return components.url
    }

    static func cardmarketQuote(_ cm: TCGdexCard.Cardmarket, variant: CardVariant, metric: CardmarketMetric) -> PriceQuote? {
        // Su Cardmarket i campi "-holo" di TCGdex corrispondono alla versione reverse holo.
        let reverse = variant == .reverse
        let trend = positive(reverse ? cm.trendHolo : cm.trend)
        let avg30 = positive(reverse ? cm.avg30Holo : cm.avg30)
        let avg7 = positive(reverse ? cm.avg7Holo : cm.avg7)
        let avg = positive(reverse ? cm.avgHolo : cm.avg)
        let low = positive(reverse ? cm.lowHolo : cm.low)

        let candidates: [(String, Double?)] = switch metric {
        case .trend: [("Trend", trend), ("Media 30gg", avg30), ("Media", avg)]
        case .avg30: [("Media 30gg", avg30), ("Trend", trend), ("Media", avg)]
        case .avg7: [("Media 7gg", avg7), ("Trend", trend), ("Media 30gg", avg30)]
        }
        guard let (label, value) = candidates.first(where: { $0.1 != nil }).map({ ($0.0, $0.1!) }) else { return nil }

        var extras: [String: Double] = [:]
        extras["Minimo"] = low
        extras["Trend"] = trend
        extras["Media 7gg"] = avg7
        extras["Media 30gg"] = avg30
        return PriceQuote(source: .cardmarket, metric: label, originalAmount: value,
                          originalCurrency: cm.unit ?? "EUR", amount: value, currency: cm.unit ?? "EUR",
                          updated: cm.updated, extras: extras)
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value > 0 else { return nil }
        return value
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
