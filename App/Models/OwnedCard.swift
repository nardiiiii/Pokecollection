import CardPriceKit
import Foundation
import SwiftData

/// Una carta della tua collezione (o della wishlist).
@Model
final class OwnedCard {
    var uuid: UUID = UUID()
    /// Id TCGdex, es. "swsh3-20".
    var cardID: String = ""
    var name: String = ""
    var setID: String = ""
    var setName: String = ""
    var localId: String = ""
    var setTotal: Int?
    var rarity: String?
    var imageBase: String?
    /// Immagine alternativa (TCGplayer) quando TCGdex non ha la foto della carta.
    var fallbackImageURL: String?

    var variantRaw: String = CardVariant.normal.rawValue
    var quantity: Int = 1
    /// Lingua fisica della carta ("it", "en", "ja", ...).
    var cardLanguage: String = "it"
    var gradeCompany: String?
    var gradeValue: String?
    /// Condizione (CardCondition.rawValue); le carte salvate prima valgono Near Mint.
    var conditionRaw: String?
    /// Prezzo pagato per UNA copia, nella valuta dell'app.
    var purchasePrice: Double?
    var notes: String = ""
    var isWishlist: Bool = false
    /// Numeri di Pokédex dei Pokémon sulla carta (per il Progetto Pokédex).
    var dexIDs: [Int]?
    /// Prodotto CardTrader di questa carta (trovato al primo aggiornamento, poi riusato).
    var cardTraderBlueprintID: Int?
    /// Avvisi di prezzo (valore di UNA copia).
    var alertAbove: Double?
    var alertBelow: Double?
    var alertTriggeredAt: Date?
    var addedAt: Date = Date()

    /// Valore stimato di UNA copia.
    var currentValue: Double?
    var currency: String = "EUR"
    var lastUpdated: Date?
    var lastError: String?
    /// `PriceEstimate` serializzato: dettaglio per fonte dell'ultimo aggiornamento.
    var estimateData: Data?

    @Relationship(deleteRule: .cascade, inverse: \CardPriceSnapshot.card)
    var history: [CardPriceSnapshot]? = []

    init(cardID: String, name: String, setID: String, setName: String, localId: String,
         setTotal: Int?, rarity: String?, imageBase: String?) {
        self.cardID = cardID
        self.name = name
        self.setID = setID
        self.setName = setName
        self.localId = localId
        self.setTotal = setTotal
        self.rarity = rarity
        self.imageBase = imageBase
    }

    var variant: CardVariant {
        get { CardVariant(rawValue: variantRaw) ?? .normal }
        set { variantRaw = newValue.rawValue }
    }

    var grading: Grading? {
        get {
            guard let gradeCompany, let gradeValue, !gradeCompany.isEmpty, !gradeValue.isEmpty else { return nil }
            return Grading(company: gradeCompany, grade: gradeValue)
        }
        set {
            gradeCompany = newValue?.company
            gradeValue = newValue?.grade
        }
    }

    var estimate: PriceEstimate? {
        get { estimateData.flatMap { try? JSONDecoder().decode(PriceEstimate.self, from: $0) } }
        set { estimateData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    var thumbnailURL: URL? {
        imageBase.flatMap { URL(string: $0 + "/low.png") } ?? fallbackImageURL.flatMap(URL.init(string:))
    }
    var imageURL: URL? {
        imageBase.flatMap { URL(string: $0 + "/high.png") } ?? fallbackImageURL.flatMap(URL.init(string:))
    }

    var numberText: String {
        if let setTotal, setTotal > 0 { "\(localId)/\(setTotal)" } else { localId }
    }

    var totalValue: Double { (currentValue ?? 0) * Double(quantity) }
    var totalCost: Double? { purchasePrice.map { $0 * Double(quantity) } }

    /// Guadagno/perdita rispetto al prezzo pagato.
    var profit: Double? {
        guard let cost = totalCost, currentValue != nil else { return nil }
        return totalValue - cost
    }

    var sortedHistory: [CardPriceSnapshot] {
        (history ?? []).sorted { $0.date < $1.date }
    }

    /// Variazione % del valore rispetto a `days` giorni fa (usa lo snapshot più vicino).
    func change(overDays days: Int) -> Double? {
        guard let current = currentValue, current > 0 else { return nil }
        let target = Calendar.current.date(byAdding: .day, value: -days, to: .now)!
        guard let past = sortedHistory.last(where: { $0.date <= target }) ?? sortedHistory.first,
              past.value > 0, Calendar.current.startOfDay(for: past.date) < Calendar.current.startOfDay(for: .now)
        else { return nil }
        return (current - past.value) / past.value
    }

    /// Le ristampe Classic Collection vanno nel set principale con il numero stampato
    /// (es. Gengar 30th-c-018 → set "30th", numero 94/102).
    func applyClassicCollectionInfo(language: String) {
        guard let info = ClassicCollections.physicalInfo(forCardID: cardID, language: language) else { return }
        setID = info.setID
        setName = info.setName
        localId = info.number
        setTotal = info.total
    }

    /// Copia identica (senza storico) da inserire nell'archivio di un altro profilo.
    func duplicate() -> OwnedCard {
        let c = OwnedCard(cardID: cardID, name: name, setID: setID, setName: setName, localId: localId,
                          setTotal: setTotal, rarity: rarity, imageBase: imageBase)
        c.uuid = uuid; c.fallbackImageURL = fallbackImageURL; c.variantRaw = variantRaw; c.quantity = quantity
        c.cardLanguage = cardLanguage; c.gradeCompany = gradeCompany; c.gradeValue = gradeValue; c.conditionRaw = conditionRaw
        c.purchasePrice = purchasePrice; c.notes = notes; c.isWishlist = isWishlist; c.dexIDs = dexIDs
        c.cardTraderBlueprintID = cardTraderBlueprintID; c.alertAbove = alertAbove; c.alertBelow = alertBelow
        c.alertTriggeredAt = alertTriggeredAt; c.addedAt = addedAt; c.currentValue = currentValue; c.currency = currency
        c.lastUpdated = lastUpdated; c.lastError = lastError; c.estimateData = estimateData
        return c
    }

    var condition: CardCondition {
        get { conditionRaw.flatMap(CardCondition.init(rawValue:)) ?? .nearMint }
        set { conditionRaw = newValue.rawValue }
    }

    var priceRequest: PriceRequest {
        PriceRequest(cardID: cardID, variant: variant, grading: grading, cardLanguage: cardLanguage,
                     cardTraderBlueprintID: cardTraderBlueprintID, previousQuotes: estimate?.quotes ?? [],
                     condition: condition)
    }
}

/// Valore di una carta in un certo giorno (uno per giorno).
@Model
final class CardPriceSnapshot {
    var date: Date = Date()
    var value: Double = 0
    var card: OwnedCard?

    init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

/// Valore totale della collezione in un certo giorno, per il grafico principale.
@Model
final class PortfolioSnapshot {
    var date: Date = Date()
    var totalValue: Double = 0
    var totalCost: Double = 0
    var cardCount: Int = 0
    /// Valore delle sole carte e dei soli sigillati (nil nei giorni salvati prima della suddivisione).
    var cardsValue: Double?
    var sealedValue: Double?

    init(date: Date, totalValue: Double, totalCost: Double, cardCount: Int,
         cardsValue: Double? = nil, sealedValue: Double? = nil) {
        self.date = date
        self.totalValue = totalValue
        self.totalCost = totalCost
        self.cardCount = cardCount
        self.cardsValue = cardsValue
        self.sealedValue = sealedValue
    }

    /// Valore per il grafico della parte scelta. I giorni vecchi senza suddivisione valgono come "carte".
    func value(for scope: InvestmentScope) -> Double? {
        switch scope {
        case .all: totalValue
        case .cards: cardsValue ?? totalValue
        case .sealed: sealedValue
        }
    }
}

/// Parte della collezione: tutto (Home), solo carte o solo sigillati (schede della Collezione).
enum InvestmentScope: String, CaseIterable, Identifiable {
    case all, cards, sealed
    var id: String { rawValue }
}

/// A cosa si riferisce una spesa extra.
enum ExpenseCategory: String, CaseIterable, Identifiable {
    case cards, sealed
    var id: String { rawValue }
    var displayName: String { self == .cards ? "Carte" : "Sigillati" }
    var icon: String { self == .cards ? "rectangle.portrait.on.rectangle.portrait" : "shippingbox" }
}

/// Spesa non legata a una singola carta: box, lotto, buste, ETB...
/// Conta nell'investito totale, così il guadagno è reale anche se non sai quanto è costata ogni carta.
@Model
final class Expense {
    var uuid: UUID = UUID()
    var title: String = ""
    var amount: Double = 0
    var date: Date = Date()
    var kindRaw: String = ExpenseKind.box.rawValue
    var note: String = ""
    /// Carte o sigillati (le spese salvate prima valgono come carte).
    var categoryRaw: String = ExpenseCategory.cards.rawValue

    var category: ExpenseCategory {
        get { ExpenseCategory(rawValue: categoryRaw) ?? .cards }
        set { categoryRaw = newValue.rawValue }
    }

    init(title: String, amount: Double, date: Date, kind: ExpenseKind) {
        self.title = title
        self.amount = amount
        self.date = date
        self.kindRaw = kind.rawValue
    }

    var kind: ExpenseKind {
        get { ExpenseKind(rawValue: kindRaw) ?? .other }
        set { kindRaw = newValue.rawValue }
    }
}

enum ExpenseKind: String, CaseIterable, Identifiable {
    case box, etb, packs, lot, single, other
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .box: "Box di buste"
        case .etb: "Elite Trainer Box"
        case .packs: "Buste sfuse"
        case .lot: "Lotto di carte"
        case .single: "Carte (senza dettaglio)"
        case .other: "Altro"
        }
    }

    var icon: String {
        switch self {
        case .box: "shippingbox.fill"
        case .etb: "gift.fill"
        case .packs: "rectangle.portrait.on.rectangle.portrait.fill"
        case .lot: "square.stack.3d.down.right.fill"
        case .single: "rectangle.portrait.fill"
        case .other: "eurosign.circle.fill"
        }
    }
}

/// Riepilogo investimento: valore di carte e sigillati − (prezzi pagati + spese extra).
struct InvestmentSummary {
    var value: Double
    var cardCosts: Double
    var expenses: Double
    var cardsWithPrice: Int

    var invested: Double { cardCosts + expenses }
    var profit: Double { value - invested }
    var profitPercent: Double? { invested > 0 ? profit / invested : nil }

    /// `scope`: tutto, solo carte (con le spese "carte") o solo sigillati (con le spese "sigillati").
    init(cards: [OwnedCard], expenses: [Expense], sealed: [SealedItem] = [], includeExpenses: Bool = true,
         scope: InvestmentScope = .all) {
        let owned = scope == .sealed ? [] : cards.filter { !$0.isWishlist }
        let ownedSealed = scope == .cards ? [] : sealed.filter { !$0.isWishlist }
        let scopedExpenses = expenses.filter { expense in
            switch scope {
            case .all: true
            case .cards: expense.category == .cards
            case .sealed: expense.category == .sealed
            }
        }
        value = owned.reduce(0) { $0 + $1.totalValue } + ownedSealed.reduce(0) { $0 + $1.totalValue }
        cardCosts = owned.reduce(0) { $0 + ($1.totalCost ?? 0) } + ownedSealed.reduce(0) { $0 + ($1.totalCost ?? 0) }
        cardsWithPrice = owned.filter { $0.purchasePrice != nil }.count + ownedSealed.filter { $0.purchasePrice != nil }.count
        self.expenses = includeExpenses ? scopedExpenses.reduce(0) { $0 + $1.amount } : 0
    }
}

// MARK: - Prodotti sigillati

/// Prodotto sigillato: ETB, box, buste, UPC, tin...
@Model
final class SealedItem {
    var uuid: UUID = UUID()
    var name: String = ""
    var kindRaw: String = SealedKind.etb.rawValue
    var setID: String?
    var setName: String = ""
    /// Nome inglese del set, usato per cercare i prezzi.
    var setNameEN: String?
    var language: String = "it"
    var quantity: Int = 1
    var purchasePrice: Double?
    /// Valore di UN pezzo.
    var currentValue: Double?
    var currency: String = "EUR"
    /// true = aggiornato in automatico; false = valore inserito a mano.
    var autoPrice: Bool = true
    var lastUpdated: Date?
    var lastError: String?
    var notes: String = ""
    var addedAt: Date = Date()
    @Attribute(.externalStorage) var photo: Data?
    var isWishlist: Bool = false
    /// Prodotto preciso nel catalogo CardTrader (per il prezzo automatico) e sua immagine.
    var cardTraderBlueprintID: Int?
    var imageURL: String?
    /// Dettaglio per fonte dell'ultimo aggiornamento automatico (`PriceEstimate` serializzato).
    var estimateData: Data?
    /// Avvisi di prezzo (valore di UN pezzo), come per le carte.
    var alertAbove: Double?
    var alertBelow: Double?
    var alertTriggeredAt: Date?

    var estimate: PriceEstimate? {
        get { estimateData.flatMap { try? JSONDecoder().decode(PriceEstimate.self, from: $0) } }
        set { estimateData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    @Relationship(deleteRule: .cascade, inverse: \SealedPriceSnapshot.item)
    var history: [SealedPriceSnapshot]? = []

    init(name: String, kind: SealedKind, setID: String?, setName: String, language: String) {
        self.name = name
        self.kindRaw = kind.rawValue
        self.setID = setID
        self.setName = setName
        self.language = language
    }

    var kind: SealedKind {
        get { SealedKind(rawValue: kindRaw) ?? .other }
        set { kindRaw = newValue.rawValue }
    }

    var totalValue: Double { (currentValue ?? 0) * Double(quantity) }
    var totalCost: Double? { purchasePrice.map { $0 * Double(quantity) } }
    var profit: Double? {
        guard let cost = totalCost, currentValue != nil else { return nil }
        return totalValue - cost
    }

    var sortedHistory: [SealedPriceSnapshot] { (history ?? []).sorted { $0.date < $1.date } }

    /// Copia identica (senza storico) da inserire nell'archivio di un altro profilo.
    func duplicate() -> SealedItem {
        let c = SealedItem(name: name, kind: kind, setID: setID, setName: setName, language: language)
        c.uuid = uuid; c.setNameEN = setNameEN; c.quantity = quantity; c.purchasePrice = purchasePrice
        c.currentValue = currentValue; c.currency = currency; c.autoPrice = autoPrice; c.lastUpdated = lastUpdated
        c.lastError = lastError; c.notes = notes; c.addedAt = addedAt; c.photo = photo; c.isWishlist = isWishlist
        c.cardTraderBlueprintID = cardTraderBlueprintID; c.imageURL = imageURL; c.estimateData = estimateData
        c.alertAbove = alertAbove; c.alertBelow = alertBelow; c.alertTriggeredAt = alertTriggeredAt
        return c
    }

    /// Variazione % rispetto a `days` giorni fa (come per le carte).
    func change(overDays days: Int) -> Double? {
        guard let current = currentValue, current > 0 else { return nil }
        let target = Calendar.current.date(byAdding: .day, value: -days, to: .now)!
        let history = sortedHistory
        guard let past = history.last(where: { $0.date <= target }) ?? history.first,
              past.value > 0, Calendar.current.startOfDay(for: past.date) < Calendar.current.startOfDay(for: .now)
        else { return nil }
        return (current - past.value) / past.value
    }
}

/// Ciò che può avere un avviso di prezzo: una carta o un sigillato.
protocol PriceAlertTarget: AnyObject, Observable {
    var uuid: UUID { get }
    var name: String { get }
    var currentValue: Double? { get }
    var currency: String { get }
    var alertAbove: Double? { get set }
    var alertBelow: Double? { get set }
    var alertTriggeredAt: Date? { get set }
}

extension OwnedCard: PriceAlertTarget {}
extension SealedItem: PriceAlertTarget {}

@Model
final class SealedPriceSnapshot {
    var date: Date = Date()
    var value: Double = 0
    var item: SealedItem?

    init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

enum SealedKind: String, CaseIterable, Identifiable {
    case pack, sleevedPack, blister, bundle, boosterBox, etb, pcEtb, upc, spc, collection, tin, miniTin, deck, other
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pack: "Busta"
        case .sleevedPack: "Busta in blister"
        case .blister: "Blister (3 buste)"
        case .bundle: "Bundle (6 buste)"
        case .boosterBox: "Box di buste (36)"
        case .etb: "Elite Trainer Box"
        case .pcEtb: "ETB Pokémon Center"
        case .upc: "Ultra Premium Collection"
        case .spc: "Super Premium Collection"
        case .collection: "Collezione speciale"
        case .tin: "Tin"
        case .miniTin: "Mini tin"
        case .deck: "Mazzo"
        case .other: "Altro"
        }
    }

    /// Parole chiave per la ricerca del prodotto (in inglese).
    var searchKeywords: String {
        switch self {
        case .pack: "booster pack"
        case .sleevedPack: "sleeved booster"
        case .blister: "3 pack blister"
        case .bundle: "booster bundle"
        case .boosterBox: "booster box"
        case .etb: "elite trainer box"
        case .pcEtb: "pokemon center elite trainer box"
        case .upc: "ultra premium collection"
        case .spc: "super premium collection"
        case .collection: "collection box"
        case .tin: "tin"
        case .miniTin: "mini tin"
        case .deck: "deck"
        case .other: ""
        }
    }

    /// Indovina il tipo dal nome di un prodotto CardTrader (in inglese).
    static func guess(from name: String) -> SealedKind {
        let n = name.lowercased()
        if n.contains("pokémon center elite trainer") || n.contains("pokemon center elite trainer") { return .pcEtb }
        if n.contains("elite trainer box") { return .etb }
        if n.contains("ultra-premium") || n.contains("ultra premium") { return .upc }
        if n.contains("super-premium") || n.contains("super premium") { return .spc }
        if n.contains("booster box") || n.contains("display") { return .boosterBox }
        if n.contains("booster bundle") { return .bundle }
        if n.contains("sleeved booster") { return .sleevedPack }
        if n.contains("blister") { return .blister }
        if n.contains("mini tin") { return .miniTin }
        if n.contains("tin") { return .tin }
        if n.contains("deck") { return .deck }
        if n.contains("collection") || n.hasSuffix(" box") { return .collection }
        if n.contains("booster") || n.contains("pack") { return .pack }
        return .other
    }

    var icon: String {
        switch self {
        case .pack, .sleevedPack: "rectangle.portrait.fill"
        case .blister: "rectangle.portrait.on.rectangle.portrait.fill"
        case .bundle: "square.stack.fill"
        case .boosterBox: "shippingbox.fill"
        case .etb, .pcEtb: "gift.fill"
        case .upc, .spc: "crown.fill"
        case .collection: "star.square.fill"
        case .tin, .miniTin: "cylinder.fill"
        case .deck: "rectangle.stack.fill"
        case .other: "cube.box.fill"
        }
    }
}


// MARK: - Vendite (profili Scalper)

/// Una vendita: la carta o il sigillato esce dal magazzino e resta qui con prezzo, costi e guadagno.
@Model
final class Sale {
    var uuid: UUID = UUID()
    /// "card" o "sealed".
    var itemKind: String = "card"
    var name: String = ""
    var setName: String = ""
    var detail: String = ""
    var imageURL: String?
    @Attribute(.externalStorage) var photo: Data?
    var language: String = "it"
    var quantity: Int = 1
    /// Incasso totale (tutte le copie vendute).
    var salePrice: Double = 0
    /// Commissioni e spedizione a tuo carico.
    var fees: Double = 0
    /// Quanto avevi pagato in totale queste copie (nil se non lo sapevi).
    var purchaseCost: Double?
    /// Valore di mercato di una copia al momento della vendita.
    var marketValue: Double?
    var currency: String = "EUR"
    var soldAt: Date = Date()
    var notes: String = ""
    /// Id della carta nel catalogo (per riaprirla o rimetterla in magazzino).
    var cardID: String?
    /// Carta o sigillato com'era prima della vendita: se la vendita si elimina torna in magazzino così.
    var itemUUID: UUID?
    @Attribute(.externalStorage) var itemData: Data?

    init(itemKind: String, name: String) {
        self.itemKind = itemKind
        self.name = name
    }

    /// Guadagno reale: incasso − commissioni − prezzo pagato.
    var profit: Double? { purchaseCost.map { salePrice - fees - $0 } }
    var net: Double { salePrice - fees }
    var imageURLValue: URL? { imageURL.flatMap(URL.init(string:)) }
}

/// Copia completa di una carta (con storico prezzi), salvata nella vendita per poterla rimettere in magazzino.
struct CardBackup: Codable {
    var uuid: UUID, cardID: String, name: String, setID: String, setName: String, localId: String
    var setTotal: Int?, rarity: String?, imageBase: String?, fallbackImageURL: String?
    var variantRaw: String, cardLanguage: String, gradeCompany: String?, gradeValue: String?, conditionRaw: String?
    var purchasePrice: Double?, notes: String, dexIDs: [Int]?, cardTraderBlueprintID: Int?
    var alertAbove: Double?, alertBelow: Double?, addedAt: Date, currentValue: Double?, currency: String
    var lastUpdated: Date?, estimateData: Data?
    var history: [HistoryPoint]

    struct HistoryPoint: Codable { var date: Date; var value: Double }

    init(_ c: OwnedCard) {
        uuid = c.uuid; cardID = c.cardID; name = c.name; setID = c.setID; setName = c.setName; localId = c.localId
        setTotal = c.setTotal; rarity = c.rarity; imageBase = c.imageBase; fallbackImageURL = c.fallbackImageURL
        variantRaw = c.variantRaw; cardLanguage = c.cardLanguage; gradeCompany = c.gradeCompany; gradeValue = c.gradeValue
        conditionRaw = c.conditionRaw; purchasePrice = c.purchasePrice; notes = c.notes; dexIDs = c.dexIDs
        cardTraderBlueprintID = c.cardTraderBlueprintID; alertAbove = c.alertAbove; alertBelow = c.alertBelow
        addedAt = c.addedAt; currentValue = c.currentValue; currency = c.currency; lastUpdated = c.lastUpdated
        estimateData = c.estimateData
        history = (c.history ?? []).map { HistoryPoint(date: $0.date, value: $0.value) }
    }

    /// Ricrea la carta nell'archivio con `quantity` copie.
    @discardableResult
    func restore(quantity: Int, into context: ModelContext) -> OwnedCard {
        let c = OwnedCard(cardID: cardID, name: name, setID: setID, setName: setName, localId: localId,
                          setTotal: setTotal, rarity: rarity, imageBase: imageBase)
        c.uuid = uuid; c.fallbackImageURL = fallbackImageURL; c.variantRaw = variantRaw; c.quantity = quantity
        c.cardLanguage = cardLanguage; c.gradeCompany = gradeCompany; c.gradeValue = gradeValue; c.conditionRaw = conditionRaw
        c.purchasePrice = purchasePrice; c.notes = notes; c.dexIDs = dexIDs; c.cardTraderBlueprintID = cardTraderBlueprintID
        c.alertAbove = alertAbove; c.alertBelow = alertBelow; c.addedAt = addedAt; c.currentValue = currentValue
        c.currency = currency; c.lastUpdated = lastUpdated; c.estimateData = estimateData
        context.insert(c)
        for point in history {
            let snapshot = CardPriceSnapshot(date: point.date, value: point.value)
            context.insert(snapshot)
            snapshot.card = c
        }
        return c
    }
}

/// Copia completa di un sigillato (con storico prezzi), salvata nella vendita.
struct SealedBackup: Codable {
    var uuid: UUID, name: String, kindRaw: String, setID: String?, setName: String, setNameEN: String?, language: String
    var purchasePrice: Double?, currentValue: Double?, currency: String, autoPrice: Bool, lastUpdated: Date?
    var notes: String, addedAt: Date, photo: Data?, cardTraderBlueprintID: Int?, imageURL: String?, estimateData: Data?
    var alertAbove: Double?, alertBelow: Double?
    var history: [CardBackup.HistoryPoint]

    init(_ i: SealedItem) {
        uuid = i.uuid; name = i.name; kindRaw = i.kindRaw; setID = i.setID; setName = i.setName; setNameEN = i.setNameEN
        language = i.language; purchasePrice = i.purchasePrice; currentValue = i.currentValue; currency = i.currency
        autoPrice = i.autoPrice; lastUpdated = i.lastUpdated; notes = i.notes; addedAt = i.addedAt; photo = i.photo
        cardTraderBlueprintID = i.cardTraderBlueprintID; imageURL = i.imageURL; estimateData = i.estimateData
        alertAbove = i.alertAbove; alertBelow = i.alertBelow
        history = (i.history ?? []).map { CardBackup.HistoryPoint(date: $0.date, value: $0.value) }
    }

    @discardableResult
    func restore(quantity: Int, into context: ModelContext) -> SealedItem {
        let i = SealedItem(name: name, kind: SealedKind(rawValue: kindRaw) ?? .other, setID: setID, setName: setName, language: language)
        i.uuid = uuid; i.kindRaw = kindRaw; i.setNameEN = setNameEN; i.quantity = quantity; i.purchasePrice = purchasePrice
        i.currentValue = currentValue; i.currency = currency; i.autoPrice = autoPrice; i.lastUpdated = lastUpdated
        i.notes = notes; i.addedAt = addedAt; i.photo = photo; i.cardTraderBlueprintID = cardTraderBlueprintID
        i.imageURL = imageURL; i.estimateData = estimateData; i.alertAbove = alertAbove; i.alertBelow = alertBelow
        context.insert(i)
        for point in history {
            let snapshot = SealedPriceSnapshot(date: point.date, value: point.value)
            context.insert(snapshot)
            snapshot.item = i
        }
        return i
    }
}

extension Sale {
    /// Elimina la vendita e rimette in magazzino le copie vendute: si sommano alla stessa carta se è ancora lì,
    /// altrimenti la carta (o il sigillato) viene ricreata com'era, con il suo storico prezzi.
    func undo(in context: ModelContext) {
        if let itemUUID {
            let id = itemUUID
            if itemKind == "card",
               let existing = try? context.fetch(FetchDescriptor<OwnedCard>(predicate: #Predicate { $0.uuid == id })).first {
                existing.quantity += quantity
            } else if itemKind == "sealed",
                      let existing = try? context.fetch(FetchDescriptor<SealedItem>(predicate: #Predicate { $0.uuid == id })).first {
                existing.quantity += quantity
            } else if let itemData {
                if itemKind == "card", let backup = try? JSONDecoder().decode(CardBackup.self, from: itemData) {
                    backup.restore(quantity: quantity, into: context)
                } else if let backup = try? JSONDecoder().decode(SealedBackup.self, from: itemData) {
                    backup.restore(quantity: quantity, into: context)
                }
            }
        } else if itemKind == "card", let cardID {
            // Vendita registrata prima di questa funzione: si ricrea la carta con i dati rimasti.
            let c = OwnedCard(cardID: cardID, name: name, setID: "", setName: setName, localId: "",
                              setTotal: nil, rarity: nil, imageBase: nil)
            c.quantity = quantity
            c.fallbackImageURL = imageURL
            c.cardLanguage = language
            c.purchasePrice = purchaseCost.map { $0 / Double(max(quantity, 1)) }
            c.currentValue = marketValue
            c.currency = currency
            context.insert(c)
        } else if itemKind == "sealed" {
            let i = SealedItem(name: name, kind: .other, setID: nil, setName: setName, language: language)
            i.quantity = quantity
            i.imageURL = imageURL
            i.photo = photo
            i.purchasePrice = purchaseCost.map { $0 / Double(max(quantity, 1)) }
            i.currentValue = marketValue
            i.currency = currency
            context.insert(i)
        }
        context.delete(self)
        try? context.save()
    }
}