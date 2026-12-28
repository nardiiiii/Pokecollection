import BackgroundTasks
import CardPriceKit
import Foundation
import Observation
import SwiftData
import UserNotifications

/// Quello che serve per aggiornare i prezzi, preso dalle impostazioni (si può passare tra thread).
struct RefreshConfig: Sendable {
    var service: PriceService
    var priceSettings: PriceSettings
    var cardTrader: CardTraderClient?
    var currency: String

    @MainActor init(_ settings: AppSettings) {
        service = settings.makePriceService()
        priceSettings = settings.priceSettings
        cardTrader = settings.cardTraderClient
        currency = settings.currency
    }
}

/// Aggiorna i prezzi delle carte e salva lo storico giornaliero.
/// L'aggiornamento completo gira su un archivio separato in sottofondo: l'app resta fluida e le schermate
/// si aggiornano solo a blocchi (ogni ~25 carte), non a ogni singola carta.
@MainActor
@Observable
final class PriceRefresher {
    var isRefreshing = false
    var done = 0
    var total = 0
    var lastMessage: String?

    var progress: Double { total == 0 ? 0 : Double(done) / Double(total) }

    /// Aggiorna tutte le carte e i sigillati del profilo attivo.
    /// - `onlyStale`: salta quelli già aggiornati di recente (es. dall'aggiornamento automatico in sottofondo).
    func refreshAll(context: ModelContext, settings: AppSettings, onlyStale: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        done = 0
        total = 0
        defer { isRefreshing = false }

        let hours = max(settings.autoRefreshHours, 1)
        let cutoff = onlyStale ? Date.now.addingTimeInterval(-Double(hours) * 3600) : nil
        let worker = PriceUpdateWorker(modelContainer: context.container)
        let outcome = await worker.run(config: RefreshConfig(settings), skipUpdatedAfter: cutoff) { done, total in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.done = max(self.done, done)
                self.total = total
            }
        }
        if outcome.completed { settings.lastFullRefresh = .now }
        lastMessage = outcome.failures == 0 ? "Prezzi aggiornati" : "Aggiornate \(outcome.total - outcome.failures)/\(outcome.total)"
    }

    /// Aggiorna una singola carta (es. appena aggiunta o dalla schermata di dettaglio).
    func refresh(_ card: OwnedCard, context: ModelContext, settings: AppSettings) async {
        let result: Result<PriceWriter.Fetched, Error>
        do {
            let (tcg, estimate) = try await settings.makePriceService().estimate(card.priceRequest, settings: settings.priceSettings)
            result = .success(.init(estimate: estimate, dexIDs: tcg.dexId))
        } catch {
            result = .failure(error)
        }
        PriceWriter.apply(result, to: card, context: context)
        PriceWriter.recordPortfolioSnapshot(context: context)
        try? context.save()
    }

    /// Salva una stima già calcolata (es. nella schermata "Aggiungi").
    func store(_ estimate: PriceEstimate, dexIDs: [Int]?, for card: OwnedCard, context: ModelContext) {
        PriceWriter.apply(.success(.init(estimate: estimate, dexIDs: dexIDs)), to: card, context: context)
        PriceWriter.recordPortfolioSnapshot(context: context)
        try? context.save()
    }

    /// Valore automatico di un sigillato (filtrato per lingua).
    func refreshSealed(_ item: SealedItem, context: ModelContext, settings: AppSettings) async {
        await PriceWriter.refreshSealed(item, context: context, config: RefreshConfig(settings))
        PriceWriter.recordPortfolioSnapshot(context: context)
        try? context.save()
    }

    /// Valore inserito a mano: lo salviamo anche nello storico.
    func recordManualSealedValue(_ value: Double, for item: SealedItem, context: ModelContext) {
        PriceWriter.storeSealedSnapshot(value, for: item, context: context)
        PriceWriter.recordPortfolioSnapshot(context: context)
    }

    static func requestNotificationPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }
}

/// Aggiornamento completo su un contesto suo (fuori dal thread delle schermate).
@ModelActor
actor PriceUpdateWorker {
    struct Outcome: Sendable {
        var total = 0
        var failures = 0
        /// false se interrotto (es. il sistema ha chiuso l'aggiornamento in sottofondo): riprende la volta dopo.
        var completed = true
    }

    /// Aggiorna prima le carte con il prezzo più vecchio. `skipUpdatedAfter`: salta quelle aggiornate dopo questa data.
    func run(config: RefreshConfig, skipUpdatedAfter cutoff: Date?,
             progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> Outcome {
        let context = modelContext
        context.autosaveEnabled = false
        func isStale(_ date: Date?) -> Bool {
            guard let cutoff, let date else { return true }
            return date < cutoff
        }

        let cards = ((try? context.fetch(FetchDescriptor<OwnedCard>())) ?? [])
            .filter { isStale($0.lastUpdated) }
            .sorted { ($0.lastUpdated ?? .distantPast) < ($1.lastUpdated ?? .distantPast) }
        let sealed = config.cardTrader == nil ? [] : ((try? context.fetch(FetchDescriptor<SealedItem>())) ?? [])
            .filter { $0.autoPrice && isStale($0.lastUpdated) }
        var outcome = Outcome(total: cards.count + sealed.count)
        guard outcome.total > 0 else { return outcome }

        var done = 0
        var unsaved = 0
        func step() {
            done += 1
            unsaved += 1
            progress(done, outcome.total)
            // Salvataggi a blocchi: le schermate si aggiornano poche volte e i progressi non vanno persi.
            if unsaved >= 25 {
                PriceWriter.recordPortfolioSnapshot(context: context)
                try? context.save()
                unsaved = 0
            }
        }

        // Le richieste partono in parallelo (max 3).
        let requests = cards.map { ($0.persistentModelID, $0.priceRequest) }
        let service = config.service, priceSettings = config.priceSettings
        await withTaskGroup(of: (PersistentIdentifier, Result<PriceWriter.Fetched, Error>).self) { group in
            var next = 0
            func launch() {
                guard next < requests.count, !Task.isCancelled else { return }
                let (id, request) = requests[next]
                group.addTask { await PriceWriter.fetch(id: id, request: request, service: service, settings: priceSettings) }
                next += 1
            }
            for _ in 0..<3 { launch() }
            for await (id, result) in group {
                if Task.isCancelled { continue }     // interrotto: non segnare errori finti, riprende la prossima volta
                if let card = context.model(for: id) as? OwnedCard,
                   !PriceWriter.apply(result, to: card, context: context) { outcome.failures += 1 }
                step()
                launch()
            }
        }

        for item in sealed where !Task.isCancelled {
            await PriceWriter.refreshSealed(item, context: context, config: config)
            if item.lastError != nil { outcome.failures += 1 }
            step()
        }

        PriceWriter.recordPortfolioSnapshot(context: context)
        try? context.save()
        outcome.completed = !Task.isCancelled
        return outcome
    }
}

/// Scrittura dei prezzi su un archivio: la usano sia l'app aperta sia l'aggiornamento in sottofondo.
enum PriceWriter {
    struct Fetched: Sendable {
        var estimate: PriceEstimate
        var dexIDs: [Int]?
    }

    static func fetch(id: PersistentIdentifier, request: PriceRequest, service: PriceService,
                      settings: PriceSettings) async -> (PersistentIdentifier, Result<Fetched, Error>) {
        do {
            let (card, estimate) = try await service.estimate(request, settings: settings)
            return (id, .success(Fetched(estimate: estimate, dexIDs: card.dexId)))
        } catch { return (id, .failure(error)) }
    }

    @discardableResult
    static func apply(_ result: Result<Fetched, Error>, to card: OwnedCard, context: ModelContext) -> Bool {
        switch result {
        case let .success(fetched):
            let estimate = fetched.estimate
            if let dex = fetched.dexIDs, card.dexIDs != dex { card.dexIDs = dex }
            if let blueprint = estimate.cardTraderBlueprintID, card.cardTraderBlueprintID != blueprint {
                card.cardTraderBlueprintID = blueprint
            }
            checkAlert(card, newValue: estimate.value)
            card.currentValue = estimate.value
            card.currency = estimate.currency
            card.estimate = estimate
            card.lastUpdated = estimate.date
            if card.lastError != nil { card.lastError = nil }
            // Uno snapshot al giorno: se esiste già quello di oggi lo aggiorniamo.
            if let today = card.history?.first(where: { Calendar.current.isDateInToday($0.date) }) {
                today.value = estimate.value
                today.date = .now
            } else {
                let snapshot = CardPriceSnapshot(date: .now, value: estimate.value)
                context.insert(snapshot)
                snapshot.card = card
            }
            return true
        case let .failure(error):
            card.lastError = error.localizedDescription
            return false
        }
    }

    /// Valore automatico di un sigillato (filtrato per lingua).
    static func refreshSealed(_ item: SealedItem, context: ModelContext, config: RefreshConfig) async {
        guard item.autoPrice else { return }
        if item.cardTraderBlueprintID == nil, let client = config.cardTrader {
            await matchCardTraderProduct(item, client: client)
        }
        let setName = item.language == "en" ? (item.setNameEN ?? item.setName) : item.setName
        do {
            let estimate = try await config.service.estimateSealed(
                setName: setName, kindKeywords: item.kind.searchKeywords, language: item.language,
                cardTraderBlueprintID: item.cardTraderBlueprintID, settings: config.priceSettings)
            item.currentValue = estimate.value
            item.currency = estimate.currency
            item.lastUpdated = estimate.date
            item.lastError = nil
            item.estimate = estimate
            storeSealedSnapshot(estimate.value, for: item, context: context)
            checkAlert(item, newValue: estimate.value)
        } catch {
            item.lastError = error.localizedDescription
        }
    }

    /// Se il sigillato non è collegato a un prodotto CardTrader, cerca nel suo set il prodotto dello stesso tipo
    /// (es. ETB → "Phantasmal Flames Elite Trainer Box") e lo collega, con la foto.
    private static func matchCardTraderProduct(_ item: SealedItem, client: CardTraderClient) async {
        guard let setID = item.setID else { return }
        let setNameEN = ClassicCollections.subset(forSubsetID: setID)?.parentNames["en"] ?? item.setNameEN
        guard let setNameEN else { return }
        guard let products = try? await client.sealedProducts(setNameEN: setNameEN, setCode: setID) else { return }
        let candidates = products.filter { product in
            let name = product.name.lowercased()
            return SealedKind.guess(from: product.name) == item.kind
                && !CardTraderProductPicker.accessories.contains { name.contains($0) }
                && !name.contains("case")        // le casse da 6/10 non sono il prodotto singolo
        }
        // Preferisci i prodotti che iniziano col nome del set ("Phantasmal Flames Booster", non "Temporal Forces
        // Fun Pack"), poi il nome più corto ("X Elite Trainer Box" prima delle varianti speciali).
        let prefix = setNameEN.lowercased()
        guard let best = candidates.min(by: { a, b in
            let pa = a.name.lowercased().hasPrefix(prefix) ? 0 : 1, pb = b.name.lowercased().hasPrefix(prefix) ? 0 : 1
            return pa != pb ? pa < pb : a.name.count < b.name.count
        }) else { return }
        item.cardTraderBlueprintID = best.id
        if item.imageURL == nil { item.imageURL = best.image_url }
    }

    static func storeSealedSnapshot(_ value: Double, for item: SealedItem, context: ModelContext) {
        if let today = item.history?.first(where: { Calendar.current.isDateInToday($0.date) }) {
            today.value = value
            today.date = .now
        } else {
            let snapshot = SealedPriceSnapshot(date: .now, value: value)
            context.insert(snapshot)
            snapshot.item = item
        }
    }

    /// Avvisi di prezzo: notifica quando il valore supera/scende sotto la soglia (max una volta al giorno).
    static func checkAlert(_ card: some PriceAlertTarget, newValue: Double) {
        let crossedAbove = card.alertAbove.map { newValue >= $0 } ?? false
        let crossedBelow = card.alertBelow.map { newValue <= $0 } ?? false
        guard crossedAbove || crossedBelow else { return }
        if let last = card.alertTriggeredAt, Calendar.current.isDateInToday(last) { return }
        card.alertTriggeredAt = .now
        let content = UNMutableNotificationContent()
        content.title = card.name
        let value = newValue.money(card.currency)
        content.body = crossedAbove
            ? "È salita a \(value) (soglia \(card.alertAbove!.money(card.currency)))"
            : "È scesa a \(value) (soglia \(card.alertBelow!.money(card.currency)))"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "alert-\(card.uuid)-\(Date.now.timeIntervalSince1970)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func recordPortfolioSnapshot(context: ModelContext) {
        let owned = (try? context.fetch(FetchDescriptor<OwnedCard>(predicate: #Predicate { !$0.isWishlist }))) ?? []
        let sealed = (try? context.fetch(FetchDescriptor<SealedItem>(predicate: #Predicate { !$0.isWishlist }))) ?? []
        let cardsValue = owned.reduce(0) { $0 + $1.totalValue }
        let sealedValue = sealed.reduce(0) { $0 + $1.totalValue }
        let value = cardsValue + sealedValue
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        let cost = owned.reduce(0) { $0 + ($1.totalCost ?? 0) } + expenses.reduce(0) { $0 + $1.amount }
            + sealed.reduce(0) { $0 + ($1.totalCost ?? 0) }
        let count = owned.reduce(0) { $0 + $1.quantity }

        let start = Calendar.current.startOfDay(for: .now)
        let descriptor = FetchDescriptor<PortfolioSnapshot>(predicate: #Predicate { $0.date >= start })
        if let today = try? context.fetch(descriptor).first {
            today.totalValue = value
            today.totalCost = cost
            today.cardCount = count
            today.cardsValue = cardsValue
            today.sealedValue = sealedValue
            today.date = .now
        } else {
            context.insert(PortfolioSnapshot(date: .now, totalValue: value, totalCost: cost, cardCount: count,
                                             cardsValue: cardsValue, sealedValue: sealedValue))
        }
    }
}

/// Aggiornamento automatico dei prezzi anche ad app chiusa (iOS decide quando: di solito più volte al giorno,
/// e di notte mentre il telefono è in carica). Aggiorna tutti i profili, partendo dai prezzi più vecchi.
enum BackgroundRefresh {
    static let refreshID = "app.pokecollection.refresh"
    static let processingID = "app.pokecollection.processing"
    /// In sottofondo si aggiornano le carte con il prezzo più vecchio di così.
    static let staleAfter: TimeInterval = 6 * 3600

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: .main) { handle($0) }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingID, using: .main) { handle($0) }
    }

    /// Da chiamare quando l'app va in sottofondo.
    static func schedule() {
        let refresh = BGAppRefreshTaskRequest(identifier: refreshID)
        refresh.earliestBeginDate = .now.addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(refresh)

        let processing = BGProcessingTaskRequest(identifier: processingID)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = false
        processing.earliestBeginDate = .now.addingTimeInterval(6 * 3600)
        try? BGTaskScheduler.shared.submit(processing)
    }

    private static func handle(_ task: BGTask) {
        schedule()   // prenota già il prossimo
        let work = Task { @MainActor in await runAllProfiles() }
        task.expirationHandler = { work.cancel() }
        Task { task.setTaskCompleted(success: await work.value) }
    }

    @MainActor
    static func runAllProfiles() async -> Bool {
        let settings = AppSettings.shared
        let config = RefreshConfig(settings)
        let profiles = ProfileStore.shared
        // Prima il profilo aperto, poi gli altri.
        let ordered = profiles.profiles.sorted { a, _ in a.id == profiles.currentID }
        for profile in ordered {
            if Task.isCancelled { return false }
            let worker = PriceUpdateWorker(modelContainer: profiles.container(for: profile.id))
            let outcome = await worker.run(config: config, skipUpdatedAfter: .now.addingTimeInterval(-staleAfter))
            guard outcome.completed else { return false }
            settings.markRefreshed(profileID: profile.id)
        }
        return true
    }
}
