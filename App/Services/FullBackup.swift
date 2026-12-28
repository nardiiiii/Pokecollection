import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Backup completo in un solo file: tutti i profili con carte, sigillati, foto, spese, vendite e storico,
/// più le impostazioni. Il token CardTrader resta fuori: è una chiave personale e va reinserita.
struct FullBackup: Codable {
    static let formatName = "pokecollection-backup"
    static let currentVersion = 1

    var format = FullBackup.formatName
    var version = FullBackup.currentVersion
    var createdAt = Date.now
    var settings: Settings
    var currentProfile: String
    var profiles: [ProfileData]

    struct Settings: Codable {
        var currency: String, catalogLanguage: String, defaultCardLanguage: String
        var autoRefreshHours: Int, hideValues: Bool
    }

    struct ProfileData: Codable {
        var profile: ProfileStore.Profile
        var lastFullRefresh: Date?
        var cards: [Card]
        var sealed: [Sealed]
        var expenses: [ExpenseData]
        var sales: [SaleData]
        var portfolio: [PortfolioPoint]
    }

    // `CardBackup` e `SealedBackup` nascono per le vendite: qui si aggiunge quello che lì non serve.
    struct Card: Codable {
        var card: CardBackup
        var quantity: Int, isWishlist: Bool, alertTriggeredAt: Date?, lastError: String?
    }

    struct Sealed: Codable {
        var item: SealedBackup
        var quantity: Int, isWishlist: Bool, alertTriggeredAt: Date?, lastError: String?
    }

    struct ExpenseData: Codable {
        var uuid: UUID, title: String, amount: Double, date: Date, kindRaw: String, note: String, categoryRaw: String
    }

    struct SaleData: Codable {
        var uuid: UUID, itemKind: String, name: String, setName: String, detail: String, imageURL: String?, photo: Data?
        var language: String, quantity: Int, salePrice: Double, fees: Double, purchaseCost: Double?, marketValue: Double?
        var currency: String, soldAt: Date, notes: String, cardID: String?, itemUUID: UUID?, itemData: Data?
    }

    struct PortfolioPoint: Codable {
        var date: Date, totalValue: Double, totalCost: Double, cardCount: Int, cardsValue: Double?, sealedValue: Double?
    }

    enum BackupError: LocalizedError {
        case notABackup, tooNew, damaged, storeUnavailable, mismatch
        var errorDescription: String? {
            switch self {
            case .notABackup: "Questo file non è un backup di Pokècollection."
            case .tooNew: "Il backup viene da una versione più nuova dell'app: aggiorna l'app e riprova."
            case .damaged: "Il backup è danneggiato."
            case .storeUnavailable: "Non riesco ad aprire i dati di un profilo."
            case .mismatch: "I dati importati non corrispondono al backup."
            }
        }
    }

    /// Riassunto da mostrare prima e dopo l'importazione, per confrontarlo con l'altra app.
    var summary: String {
        profiles.map { data in
            let cards = data.cards.filter { !$0.isWishlist }
            let sealed = data.sealed.filter { !$0.isWishlist }
            let value = cards.reduce(0) { $0 + ($1.card.currentValue ?? 0) * Double($1.quantity) }
                + sealed.reduce(0) { $0 + ($1.item.currentValue ?? 0) * Double($1.quantity) }
            var parts = ["\(cards.reduce(0) { $0 + $1.quantity }) carte", "\(sealed.reduce(0) { $0 + $1.quantity }) sigillati"]
            if !data.sales.isEmpty { parts.append("\(data.sales.count) vendite") }
            parts.append(settings.hideValues ? "••••" : value.money(settings.currency))
            return "\(data.profile.emoji) \(data.profile.name): " + parts.joined(separator: ", ")
        }.joined(separator: "\n")
    }

    // MARK: - Lettura e scrittura

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    static func decode(_ data: Data) throws -> FullBackup {
        struct Header: Decodable { var format: String; var version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.format == formatName
        else { throw BackupError.notABackup }
        guard header.version <= currentVersion else { throw BackupError.tooNew }
        guard let backup = try? JSONDecoder().decode(FullBackup.self, from: data) else { throw BackupError.damaged }
        // Gli id diventano nomi di file: solo lettere e numeri, senza doppioni, e il principale deve esserci.
        let ids = backup.profiles.map(\.profile.id)
        guard ids.contains(ProfileStore.mainID), Set(ids).count == ids.count,
              ids.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } })
        else { throw BackupError.damaged }
        return backup
    }

    @MainActor
    static func make() throws -> FullBackup {
        let store = ProfileStore.shared, settings = AppSettings.shared
        return FullBackup(
            settings: Settings(currency: settings.currency, catalogLanguage: settings.catalogLanguage.rawValue,
                               defaultCardLanguage: settings.defaultCardLanguage, autoRefreshHours: settings.autoRefreshHours,
                               hideValues: settings.hideValues),
            currentProfile: store.currentID,
            profiles: try store.profiles.map { profile in
                let container = try store.persistentContainer(for: profile.id)
                // Le modifiche appena fatte a schermo potrebbero non essere ancora sul disco.
                try container.mainContext.save()
                return try ProfileData(profile: profile, lastFullRefresh: settings.lastRefresh(profileID: profile.id),
                                       context: ModelContext(container))
            })
    }

    /// Sostituisce tutti i dati dell'app con quelli del backup. Se qualcosa va storto rimette quelli di prima.
    /// Va chiamata da `ProfileStore.restore`, che prima chiude le schermate che usano i dati.
    @MainActor
    func apply() throws {
        let previous = try Self.make()
        do {
            try write()
        } catch {
            try previous.write()
            throw error
        }
    }

    @MainActor
    private func write() throws {
        let store = ProfileStore.shared
        for data in profiles { try data.replaceContents(of: store.persistentContainer(for: data.profile.id)) }
        store.replaceProfiles(profiles.map(\.profile), current: currentProfile)
        AppSettings.shared.restore(settings, refreshDates: Dictionary(uniqueKeysWithValues: profiles.map { ($0.profile.id, $0.lastFullRefresh) }),
                                   currentProfile: store.currentID)
    }
}

extension FullBackup.ProfileData {
    init(profile: ProfileStore.Profile, lastFullRefresh: Date?, context: ModelContext) throws {
        self.profile = profile
        self.lastFullRefresh = lastFullRefresh
        cards = try context.fetch(FetchDescriptor<OwnedCard>()).map {
            .init(card: CardBackup($0), quantity: $0.quantity, isWishlist: $0.isWishlist,
                  alertTriggeredAt: $0.alertTriggeredAt, lastError: $0.lastError)
        }
        sealed = try context.fetch(FetchDescriptor<SealedItem>()).map {
            .init(item: SealedBackup($0), quantity: $0.quantity, isWishlist: $0.isWishlist,
                  alertTriggeredAt: $0.alertTriggeredAt, lastError: $0.lastError)
        }
        expenses = try context.fetch(FetchDescriptor<Expense>()).map {
            .init(uuid: $0.uuid, title: $0.title, amount: $0.amount, date: $0.date, kindRaw: $0.kindRaw,
                  note: $0.note, categoryRaw: $0.categoryRaw)
        }
        sales = try context.fetch(FetchDescriptor<Sale>()).map {
            .init(uuid: $0.uuid, itemKind: $0.itemKind, name: $0.name, setName: $0.setName, detail: $0.detail,
                  imageURL: $0.imageURL, photo: $0.photo, language: $0.language, quantity: $0.quantity,
                  salePrice: $0.salePrice, fees: $0.fees, purchaseCost: $0.purchaseCost, marketValue: $0.marketValue,
                  currency: $0.currency, soldAt: $0.soldAt, notes: $0.notes, cardID: $0.cardID,
                  itemUUID: $0.itemUUID, itemData: $0.itemData)
        }
        portfolio = try context.fetch(FetchDescriptor<PortfolioSnapshot>()).map {
            .init(date: $0.date, totalValue: $0.totalValue, totalCost: $0.totalCost, cardCount: $0.cardCount,
                  cardsValue: $0.cardsValue, sealedValue: $0.sealedValue)
        }
    }

    /// Un solo salvataggio: o entra tutto il profilo, o resta com'era.
    func replaceContents(of container: ModelContainer) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        for old in try context.fetch(FetchDescriptor<OwnedCard>()) { context.delete(old) }
        for old in try context.fetch(FetchDescriptor<SealedItem>()) { context.delete(old) }
        for old in try context.fetch(FetchDescriptor<Expense>()) { context.delete(old) }
        for old in try context.fetch(FetchDescriptor<Sale>()) { context.delete(old) }
        for old in try context.fetch(FetchDescriptor<PortfolioSnapshot>()) { context.delete(old) }

        for entry in cards {
            let c = entry.card.restore(quantity: entry.quantity, into: context)
            c.isWishlist = entry.isWishlist; c.alertTriggeredAt = entry.alertTriggeredAt; c.lastError = entry.lastError
        }
        for entry in sealed {
            let i = entry.item.restore(quantity: entry.quantity, into: context)
            i.isWishlist = entry.isWishlist; i.alertTriggeredAt = entry.alertTriggeredAt; i.lastError = entry.lastError
        }
        for e in expenses {
            let expense = Expense(title: e.title, amount: e.amount, date: e.date, kind: .other)
            expense.uuid = e.uuid; expense.kindRaw = e.kindRaw; expense.note = e.note; expense.categoryRaw = e.categoryRaw
            context.insert(expense)
        }
        for s in sales {
            let sale = Sale(itemKind: s.itemKind, name: s.name)
            sale.uuid = s.uuid; sale.setName = s.setName; sale.detail = s.detail; sale.imageURL = s.imageURL
            sale.photo = s.photo; sale.language = s.language; sale.quantity = s.quantity; sale.salePrice = s.salePrice
            sale.fees = s.fees; sale.purchaseCost = s.purchaseCost; sale.marketValue = s.marketValue
            sale.currency = s.currency; sale.soldAt = s.soldAt; sale.notes = s.notes; sale.cardID = s.cardID
            sale.itemUUID = s.itemUUID; sale.itemData = s.itemData
            context.insert(sale)
        }
        for p in portfolio {
            context.insert(PortfolioSnapshot(date: p.date, totalValue: p.totalValue, totalCost: p.totalCost,
                                             cardCount: p.cardCount, cardsValue: p.cardsValue, sealedValue: p.sealedValue))
        }
        try context.save()

        let check = ModelContext(container)
        guard try check.fetchCount(FetchDescriptor<OwnedCard>()) == cards.count,
              try check.fetchCount(FetchDescriptor<SealedItem>()) == sealed.count,
              try check.fetchCount(FetchDescriptor<Expense>()) == expenses.count,
              try check.fetchCount(FetchDescriptor<Sale>()) == sales.count,
              try check.fetchCount(FetchDescriptor<PortfolioSnapshot>()) == portfolio.count,
              try check.fetchCount(FetchDescriptor<CardPriceSnapshot>()) == cards.reduce(0, { $0 + $1.card.history.count }),
              try check.fetchCount(FetchDescriptor<SealedPriceSnapshot>()) == sealed.reduce(0, { $0 + $1.item.history.count })
        else { throw FullBackup.BackupError.mismatch }
    }
}

/// Il file salvato da "Esporta backup".
struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Righe "Esporta backup" e "Importa backup" delle Impostazioni.
struct BackupSection: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(PriceRefresher.self) private var refresher
    @State private var document: BackupDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var pending: FullBackup?
    @State private var message: String?

    var body: some View {
        Section {
            Button { export() } label: { Label("Esporta backup", systemImage: "arrow.up.doc") }
                .fileExporter(isPresented: $isExporting, document: document, contentType: .json,
                              defaultFilename: "Pokecollection-backup-\(Date.now.formatted(.iso8601.year().month().day()))") { result in
                    document = nil
                    switch result {
                    case .success: message = "Backup salvato."
                    case .failure(let error): message = error.localizedDescription
                    }
                }
                .alert("Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                    Button("OK") {}
                } message: { Text(message ?? "") }
            Button { isImporting = true } label: { Label("Importa backup", systemImage: "arrow.down.doc") }
                .fileImporter(isPresented: $isImporting, allowedContentTypes: [.json]) { load($0) }
                .alert("Sostituire tutti i dati?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                       presenting: pending) { backup in
                    Button("Sostituisci", role: .destructive) { profiles.restore(backup) }
                    Button("Annulla", role: .cancel) {}
                } message: { backup in
                    Text("Backup del \(backup.createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(.app))):\n\(backup.summary)\n\nI dati presenti ora in questa app verranno sostituiti.")
                }
        } header: {
            Text("Backup")
        } footer: {
            Text("Un solo file con tutti i profili: carte, sigillati, foto, spese, vendite e storico prezzi. Il token CardTrader non è incluso. Il file non è protetto da password: conservalo in un posto tuo.")
        }
        .disabled(refresher.isRefreshing)
    }

    private func export() {
        do {
            document = BackupDocument(data: try FullBackup.make().encoded())
            isExporting = true
        } catch { message = "Backup non riuscito: \(error.localizedDescription)" }
    }

    private func load(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            pending = try FullBackup.decode(Data(contentsOf: url))
        } catch { message = error.localizedDescription }
    }
}
