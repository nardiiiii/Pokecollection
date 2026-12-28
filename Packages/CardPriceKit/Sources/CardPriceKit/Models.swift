import Foundation

/// La versione fisica della carta che possiedi. Il prezzo cambia molto tra le varianti.
public enum CardVariant: String, Codable, CaseIterable, Sendable, Identifiable {
    case normal
    case holo
    case reverse
    case firstEdition

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .normal: "Normale"
        case .holo: "Holo"
        case .reverse: "Reverse Holo"
        case .firstEdition: "Prima Edizione"
        }
    }
}

/// Lingua del catalogo TCGdex (nomi, immagini). I prezzi sono gli stessi.
public enum CatalogLanguage: String, Codable, CaseIterable, Sendable, Identifiable {
    case it, en, fr, de, es, pt, ja

    public var id: String { rawValue }
}

/// Le fonti di prezzo conosciute. Aggiungine una nuova qui e in `PriceService`.
public enum PriceSourceID: String, Codable, CaseIterable, Sendable, Identifiable {
    case cardmarket
    case cardtrader
    case ebaySold
    case ebayListings

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cardmarket: "Cardmarket"
        case .cardtrader: "CardTrader"
        case .ebaySold: "eBay venduti"
        case .ebayListings: "eBay annunci"
        }
    }

    /// Peso di default nella media. Gli annunci attivi eBay contano meno delle vendite reali.
    public var defaultWeight: Double {
        switch self {
        case .cardmarket, .cardtrader, .ebaySold: 1
        case .ebayListings: 0.5
        }
    }

    /// Fonti utilizzabili per carte gradate (PSA/BGS/CGC...).
    public var supportsGraded: Bool { self != .cardmarket }
}

/// Condizione di una carta non gradata (scala Cardmarket/CardTrader).
public enum CardCondition: String, Codable, CaseIterable, Identifiable, Sendable {
    case mint, nearMint, excellent, good, lightPlayed, played, poor

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .mint: "Mint (MT)"
        case .nearMint: "Near Mint (NM)"
        case .excellent: "Excellent (EX)"
        case .good: "Good (GD)"
        case .lightPlayed: "Light Played (LP)"
        case .played: "Played (PL)"
        case .poor: "Poor (PO)"
        }
    }

    public var shortName: String {
        switch self {
        case .mint: "MT"
        case .nearMint: "NM"
        case .excellent: "EX"
        case .good: "GD"
        case .lightPlayed: "LP"
        case .played: "PL"
        case .poor: "PO"
        }
    }

    /// Condizioni CardTrader equivalenti (CardTrader usa una scala più corta).
    public var cardTraderNames: [String] {
        switch self {
        case .mint, .nearMint: ["mint", "near mint"]
        case .excellent: ["slightly played"]
        case .good, .lightPlayed: ["moderately played"]
        case .played: ["played", "heavily played"]
        case .poor: ["poor", "damaged"]
        }
    }

    /// Quanto vale rispetto a una Near Mint quando mancano annunci in questa condizione
    /// (sconti tipici del mercato europeo).
    public var valueFactor: Double {
        switch self {
        case .mint, .nearMint: 1
        case .excellent: 0.85
        case .good: 0.7
        case .lightPlayed: 0.6
        case .played: 0.45
        case .poor: 0.3
        }
    }

    public var isNearMint: Bool { self == .mint || self == .nearMint }

    /// Valore del filtro "condizione minima" di Cardmarket.
    public var cardmarketID: Int {
        switch self {
        case .mint: 1
        case .nearMint: 2
        case .excellent: 3
        case .good: 4
        case .lightPlayed: 5
        case .played: 6
        case .poor: 7
        }
    }

    /// Codici lingua usati da CardTrader (giapponese "jp", coreano "kr", cinese "zh-CN"/"zh-TW").
    public static func cardTraderLanguageCode(_ language: String) -> String {
        switch language {
        case "ja": "jp"
        case "ko": "kr"
        case "zh-cn", "zh": "zh-CN"
        case "zh-tw": "zh-TW"
        default: language
        }
    }
}

/// Carta gradata: es. PSA 10, BGS 9.5, CGC 9.
public struct Grading: Codable, Hashable, Sendable {
    public var company: String
    public var grade: String

    public init(company: String, grade: String) {
        self.company = company
        self.grade = grade
    }

    public static let companies = ["PSA", "BGS", "CGC", "GRAAD", "TAG", "ACE", "GSG", "AI Grading"]
    public var displayName: String { "\(company) \(grade)" }
}

/// Un singolo prezzo letto da una fonte, già convertito nella valuta scelta.
public struct PriceQuote: Codable, Hashable, Sendable, Identifiable {
    public var source: PriceSourceID
    /// Che metrica è stata usata, es. "Trend", "Media 30gg", "Market".
    public var metric: String
    public var originalAmount: Double
    public var originalCurrency: String
    public var amount: Double
    public var currency: String
    public var updated: Date?
    /// Dettagli extra per la schermata di dettaglio (min, media 7gg, ...).
    public var extras: [String: Double]
    /// Quante vendite/annunci sono stati usati (eBay, CardTrader).
    public var sampleSize: Int?
    /// Link per verificare il prezzo sul sito.
    public var link: URL?
    /// Nota sulla lingua, es. "media di tutte le lingue".
    public var languageNote: String?

    public var id: String { source.rawValue + metric }

    public init(source: PriceSourceID, metric: String, originalAmount: Double, originalCurrency: String,
                amount: Double, currency: String, updated: Date?, extras: [String: Double] = [:], sampleSize: Int? = nil, link: URL? = nil) {
        self.source = source
        self.metric = metric
        self.originalAmount = originalAmount
        self.originalCurrency = originalCurrency
        self.amount = amount
        self.currency = currency
        self.updated = updated
        self.extras = extras
        self.sampleSize = sampleSize
        self.link = link
    }
}

/// Risultato finale: valore medio di una copia + le quotazioni che lo compongono.
public struct PriceEstimate: Codable, Hashable, Sendable {
    public var value: Double
    public var currency: String
    public var quotes: [PriceQuote]
    /// Fonti scartate perché troppo lontane dalle altre.
    public var discarded: [PriceQuote]
    public var date: Date
    /// Fonti che non hanno risposto (errore, credenziali mancanti...). Chiave = rawValue della fonte.
    public var failures: [String: String]
    /// Lingua della carta valutata.
    public var cardLanguage: String?
    /// true = nessuna fonte specifica per la lingua: valore preso da Cardmarket (tutte le lingue).
    public var languageFallback: Bool?
    /// Prodotto CardTrader trovato per questa carta: salvandolo, i prossimi aggiornamenti saltano la ricerca.
    public var cardTraderBlueprintID: Int?

    public init(value: Double, currency: String, quotes: [PriceQuote], discarded: [PriceQuote], date: Date,
                failures: [String: String] = [:], cardLanguage: String? = nil, languageFallback: Bool? = nil) {
        self.cardLanguage = cardLanguage
        self.languageFallback = languageFallback
        self.value = value
        self.currency = currency
        self.quotes = quotes
        self.discarded = discarded
        self.date = date
        self.failures = failures
    }
}

/// Risultato di ricerca leggero.
public struct CardSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var localId: String
    public var name: String
    public var imageBase: String?
    /// Immagine completa da un'altra fonte (es. CardTrader) quando TCGdex non ha la carta.
    public var externalImage: String?
    /// Da quale catalogo arriva: nil = internazionale, "ja" = giapponese, "cardtrader" = solo CardTrader.
    public var origin: String?
    /// Nome del set da mostrare quando non è un set TCGdex (carte solo CardTrader).
    public var setLabel: String?

    public init(id: String, localId: String, name: String, imageBase: String?,
                externalImage: String? = nil, origin: String? = nil, setLabel: String? = nil) {
        self.id = id
        self.localId = localId
        self.name = name
        self.imageBase = imageBase
        self.externalImage = externalImage
        self.origin = origin
        self.setLabel = setLabel
    }

    public var thumbnailURL: URL? {
        imageBase.flatMap { URL(string: $0 + "/low.png") } ?? externalImage.flatMap(URL.init(string:))
    }
    public var imageURL: URL? {
        imageBase.flatMap { URL(string: $0 + "/high.png") } ?? externalImage.flatMap(URL.init(string:))
    }
}
