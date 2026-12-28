import CardPriceKit
import Foundation
import Observation
import Security

/// Impostazioni dell'app. Le chiavi API vanno nel Portachiavi, il resto in UserDefaults.
@Observable
final class AppSettings {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    var currency: String { didSet { defaults.set(currency, forKey: "currency") } }
    var catalogLanguage: CatalogLanguage { didSet { defaults.set(catalogLanguage.rawValue, forKey: "catalogLanguage") } }
    var defaultCardLanguage: String { didSet { defaults.set(defaultCardLanguage, forKey: "defaultCardLanguage") } }
    /// Aggiorna da solo all'apertura se l'ultimo aggiornamento è più vecchio di N ore (0 = mai).
    var autoRefreshHours: Int { didSet { defaults.set(autoRefreshHours, forKey: "autoRefreshHours") } }
    /// Dalla Home "Vendite": apri Collezione › Venduti (cresce a ogni richiesta).
    var openSoldRequest = 0
    /// Ultimo aggiornamento completo dei prezzi del profilo attivo (ogni profilo ha il suo).
    var lastFullRefresh: Date? { didSet { defaults.set(lastFullRefresh, forKey: refreshKey) } }
    @ObservationIgnored private var profileID = ProfileStore.mainID
    private var refreshKey: String { Self.refreshKey(for: profileID) }
    private static func refreshKey(for id: String) -> String { id == ProfileStore.mainID ? "lastFullRefresh" : "lastFullRefresh-\(id)" }

    /// Segna un profilo come appena aggiornato (anche se non è quello aperto, es. dall'aggiornamento in sottofondo).
    func markRefreshed(profileID id: String) {
        if id == profileID { lastFullRefresh = .now } else { defaults.set(Date.now, forKey: Self.refreshKey(for: id)) }
    }

    /// Cambio di profilo: le impostazioni restano, cambia solo la data dell'ultimo aggiornamento.
    func useProfile(_ id: String) {
        guard id != profileID else { return }
        profileID = id
        lastFullRefresh = defaults.object(forKey: refreshKey) as? Date
    }
    func lastRefresh(profileID id: String) -> Date? { defaults.object(forKey: Self.refreshKey(for: id)) as? Date }

    /// Impostazioni di un backup; `currentProfile` è il profilo aperto dopo l'importazione.
    func restore(_ backup: FullBackup.Settings, refreshDates: [String: Date?], currentProfile: String) {
        currency = backup.currency
        catalogLanguage = CatalogLanguage(rawValue: backup.catalogLanguage) ?? catalogLanguage
        defaultCardLanguage = backup.defaultCardLanguage
        autoRefreshHours = backup.autoRefreshHours
        hideValues = backup.hideValues
        for (id, date) in refreshDates { defaults.set(date, forKey: Self.refreshKey(for: id)) }
        profileID = currentProfile
        lastFullRefresh = lastRefresh(profileID: currentProfile)
    }

    /// Nasconde gli importi (icona occhio), utile se mostri l'app ad altri.
    var hideValues: Bool { didSet { defaults.set(hideValues, forKey: "hideValues") } }


    var cardTraderToken: String { didSet { Keychain.set(cardTraderToken, for: "cardTraderToken") } }

    private init() {
        currency = defaults.string(forKey: "currency") ?? "EUR"
        catalogLanguage = CatalogLanguage(rawValue: defaults.string(forKey: "catalogLanguage") ?? "") ?? .it
        defaultCardLanguage = defaults.string(forKey: "defaultCardLanguage") ?? "it"
        autoRefreshHours = defaults.object(forKey: "autoRefreshHours") as? Int ?? 12
        lastFullRefresh = defaults.object(forKey: "lastFullRefresh") as? Date
        hideValues = defaults.bool(forKey: "hideValues")

        cardTraderToken = Keychain.get("cardTraderToken") ?? ""
    }

    /// Importo formattato, oppure "•••" se gli importi sono nascosti.
    func money(_ value: Double, _ currency: String? = nil) -> String {
        hideValues ? "••••" : value.money(currency ?? self.currency)
    }

    var hasCardTrader: Bool { !cardTraderToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: - Regole di prezzo (fisse)
    //
    // Decise insieme confrontando i prezzi reali (nov 2026) e non modificabili dall'app:
    // - CardTrader (25° percentile degli annunci nella lingua della carta) e Cardmarket, con lo stesso peso;
    // - Cardmarket "tendenza"; per le carte non inglesi solo come ripiego se CardTrader non ha annunci;
    // - un prezzo lontano oltre ±60% dalla mediana delle fonti si scarta (protezione da annunci sbagliati).
    static let priceSources: Set<PriceSourceID> = [.cardtrader, .cardmarket]
    static let priceWeights: [PriceSourceID: Double] = [.cardtrader: 1, .cardmarket: 1]
    static let outlierTolerance = 0.6

    func isConfigured(_ source: PriceSourceID) -> Bool {
        switch source {
        case .cardmarket: true
        case .cardtrader: hasCardTrader
        case .ebaySold, .ebayListings: false
        }
    }

    var priceSettings: PriceSettings {
        var s = PriceSettings(currency: currency, language: catalogLanguage, cardmarketMetric: .trend,
                              aggregator: PriceAggregator(weights: Self.priceWeights, outlierTolerance: Self.outlierTolerance),
                              enabledSources: Self.priceSources)
        s.allowMixedLanguageFallback = true
        return s
    }

    /// Un solo client CardTrader per tutta l'app: mantiene in memoria set e cataloghi già scaricati.
    @ObservationIgnored private var sharedCardTrader: (token: String, client: CardTraderClient)?

    var cardTraderClient: CardTraderClient? {
        let token = cardTraderToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        if let shared = sharedCardTrader, shared.token == token { return shared.client }
        let client = CardTraderClient(token: token)
        sharedCardTrader = (token, client)
        sharedCatalog = nil
        return client
    }

    @ObservationIgnored private var sharedCatalog: CardTraderCatalog?

    /// Catalogo completo di CardTrader salvato sul telefono (per trovare promo, giapponesi e carte nuove).
    var cardTraderCatalog: CardTraderCatalog? {
        guard let client = cardTraderClient else { return nil }
        if let sharedCatalog { return sharedCatalog }
        let folder = URL.applicationSupportDirectory
        let catalog = CardTraderCatalog(client: client, fileURL: folder.appending(path: "cardtrader-catalog.json"))
        sharedCatalog = catalog
        return catalog
    }

    /// Crea il servizio prezzi con le credenziali attuali.
    func makePriceService() -> PriceService {
        PriceService(cardTrader: cardTraderClient, ebay: nil)
    }

    static let currencies = ["EUR", "USD", "GBP", "CHF", "JPY"]
    static let cardLanguages: [(code: String, name: String, flag: String)] = [
        ("it", "Italiano", "🇮🇹"), ("en", "Inglese", "🇬🇧"), ("ja", "Giapponese", "🇯🇵"), ("fr", "Francese", "🇫🇷"),
        ("de", "Tedesco", "🇩🇪"), ("es", "Spagnolo", "🇪🇸"), ("pt", "Portoghese", "🇵🇹"), ("ko", "Coreano", "🇰🇷"),
        ("zh-cn", "Cinese semplificato", "🇨🇳"), ("zh-tw", "Cinese tradizionale", "🇹🇼"), ("zh", "Cinese (qualsiasi)", "🀄️"),
    ]
    static func languageName(_ code: String) -> String { cardLanguages.first { $0.code == code }?.name ?? code.uppercased() }
    static func languageFlag(_ code: String) -> String { cardLanguages.first { $0.code == code }?.flag ?? "🏳️" }
}

/// Mini wrapper per il Portachiavi.
enum Keychain {
    static func set(_ value: String, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}


/// Ordine delle carte dentro un set: per numero o per prezzo, crescente (↑) o decrescente (↓).
enum CollectionOrder: String, CaseIterable, Identifiable {
    case numberAscending, numberDescending, priceAscending, priceDescending
    var id: String { rawValue }
    var isNumber: Bool { self == .numberAscending || self == .numberDescending }
    var ascending: Bool { self == .numberAscending || self == .priceAscending }
    var title: String { isNumber ? "Numero" : "Prezzo" }
    var icon: String { ascending ? "arrow.up" : "arrow.down" }

    /// Numero di collezione confrontabile: "025" → 25, "TG05" → dopo i numeri normali.
    static func numberKey(_ localId: String) -> (Int, Int, String) {
        let number = String(localId.split(separator: "/").first ?? "")   // "94/102" → "94"
        let letters = number.filter(\.isLetter)
        var digits = Int(number.filter(\.isNumber)) ?? Int.max
        // Carte con sola lettera dopo le segrete (es. i Mew R, G, B del 30° Anniversario): in ordine R, G, B.
        if digits == Int.max, let index = ["R", "G", "B"].firstIndex(of: letters.uppercased()) { digits = index }
        return (letters.isEmpty ? 0 : 1, digits, letters)
    }

    /// Confronto tra due elementi con numero e prezzo (prezzo sconosciuto sempre in fondo).
    func areInOrder(numberA: String, priceA: Double?, numberB: String, priceB: Double?) -> Bool {
        if isNumber {
            let a = Self.numberKey(numberA), b = Self.numberKey(numberB)
            return ascending ? a < b : a > b
        }
        switch (priceA, priceB) {
        case let (a?, b?): return ascending ? a < b : a > b
        case (_?, nil): return true
        case (nil, _?): return false
        default: return Self.numberKey(numberA) < Self.numberKey(numberB)
        }
    }
}
