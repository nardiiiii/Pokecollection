import CardPriceKit
import SwiftData
import SwiftUI
import UIKit

@main
struct PokecollectionApp: App {
    @State private var settings = AppSettings.shared
    @State private var refresher = PriceRefresher()
    @State private var catalog = CatalogStore()
    @State private var profiles = ProfileStore.shared

    init() {
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            ProfileRoot()
                .onAppear { KeyboardDismisser.install() }
                .environment(settings)
                .environment(refresher)
                .environment(catalog)
                .environment(profiles)
        }
    }
}

/// Mostra l'archivio del profilo scelto: cambiando profilo l'app si ricarica con i suoi dati,
/// restando sulla stessa scheda.
struct ProfileRoot: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(AppSettings.self) private var settings
    @State private var tab: AppTab = .home

    var body: some View {
        @Bindable var profiles = profiles
        Group {
            if profiles.isRestoring {
                ProgressView("Importo il backup…")
            } else {
                RootView(tab: $tab)
                    .id(profiles.currentID)
                    .modelContainer(profiles.container(for: profiles.currentID))
            }
        }
        .onChange(of: profiles.currentID, initial: true) { _, id in settings.useProfile(id) }
        .alert("Backup", isPresented: Binding(get: { profiles.restoreMessage != nil }, set: { if !$0 { profiles.restoreMessage = nil } })) {
            Button("OK") {}
        } message: { Text(profiles.restoreMessage ?? "") }
        #if DEBUG
        .task { await BackupTest.runIfNeeded() }
        #endif
    }
}

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PriceRefresher.self) private var refresher
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Binding var tab: AppTab

    var body: some View {
        TabView(selection: $tab) {
            HomeView(tab: $tab)
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(AppTab.home)
            SearchView()
                .tabItem { Label("Aggiungi", systemImage: "plus.circle.fill") }
                .tag(AppTab.add)
            PortfolioView()
                .tabItem { Label("Collezione", systemImage: "square.stack.3d.up.fill") }
                .tag(AppTab.collection)
        }
        .tint(Theme.accent)
        .task {
            #if DEBUG
            if BackupTest.isActive { return }
            if DemoData.isEnabled {
                DemoData.seedIfNeeded(context: context)
                if ProcessInfo.processInfo.arguments.contains("-testProfileMove") { DemoData.testProfileMove(context: context) }
                if ProcessInfo.processInfo.arguments.contains("-seedScalper") { DemoData.seedScalper(context: context) }
                if ProcessInfo.processInfo.arguments.contains("-testUndoSale") { DemoData.testUndoSale(context: context) }
                if ProcessInfo.processInfo.arguments.contains("-testWorker") {
                    let before = Date.now
                    let main = refresher
                    Task {
                        // Mentre lavora, il thread delle schermate deve restare libero: misuriamo i ritardi.
                        var maxLag = 0.0
                        let probe = Task { @MainActor in
                            while !Task.isCancelled {
                                let t = Date.now
                                try? await Task.sleep(for: .milliseconds(20))
                                maxLag = max(maxLag, Date.now.timeIntervalSince(t) - 0.02)
                            }
                        }
                        await main.refreshAll(context: context, settings: settings)
                        probe.cancel()
                        let cards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
                        let updated = cards.filter { ($0.lastUpdated ?? .distantPast) >= before }.count
                        let text = "cards=\(cards.count) updated=\(updated) msg=\(main.lastMessage ?? "-") secs=\(Int(Date.now.timeIntervalSince(before))) maxLagMs=\(Int(maxLag * 1000))"
                        try? text.write(to: URL.documentsDirectory.appending(path: "test-worker.txt"), atomically: true, encoding: .utf8)
                    }
                }
                if let start = DemoData.startTab { tab = start }
                return
            }
            #endif
            fixClassicCollectionCards()
            await fixAsianCardImages()
            backfillSplitSnapshots()
            await recalculateIfRulesChanged()
            // Catalogo completo CardTrader: scaricato in sottofondo dopo l'aggiornamento dei prezzi.
            try? await Task.sleep(for: .seconds(15))
            await settings.cardTraderCatalog?.startBuilding()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background { BackgroundRefresh.schedule() }
            guard phase == .active else { return }
            autoRefreshIfNeeded()
        }
    }

    /// Corregge le ristampe salvate prima che venissero agganciate al set principale.
    private func fixClassicCollectionCards() {
        let cards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        var changed = false
        for card in cards where ClassicCollections.parentSetID(forCardID: card.cardID) != nil && card.setID != ClassicCollections.parentSetID(forCardID: card.cardID) {
            card.applyClassicCollectionInfo(language: settings.catalogLanguage.rawValue)
            changed = true
        }
        if changed { try? context.save() }
    }

    /// Carte giapponesi/cinesi già in collezione senza foto (o con totale "/0"): completale.
    private func fixAsianCardImages() async {
        let cards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        var changed = false
        for card in cards where card.setTotal == 0 {
            card.setTotal = nil
            changed = true
        }
        for card in cards where card.imageBase == nil && card.fallbackImageURL == nil && !card.cardID.hasPrefix("ct-") {
            let origin = card.cardLanguage.hasPrefix("zh") ? "zh-tw" : "ja"
            guard let found = await AsianCatalog.image(cardID: card.cardID, localId: card.localId, origin: origin,
                                                       cardTrader: settings.cardTraderCatalog) else { continue }
            card.imageBase = found.imageBase
            card.fallbackImageURL = found.externalImage
            changed = true
        }
        if changed { try? context.save() }
    }

    /// Giorni salvati prima della suddivisione carte/sigillati: ricostruisce il valore dei sigillati di quel giorno
    /// dallo storico prezzi di ogni prodotto, e quello delle carte come differenza dal totale.
    private func backfillSplitSnapshots() {
        let snapshots = ((try? context.fetch(FetchDescriptor<PortfolioSnapshot>())) ?? []).filter { $0.sealedValue == nil }
        guard !snapshots.isEmpty else { return }
        let sealed = ((try? context.fetch(FetchDescriptor<SealedItem>())) ?? []).filter { !$0.isWishlist }
        let histories = sealed.map { ($0, $0.sortedHistory) }
        for snapshot in snapshots {
            var sealedValue = 0.0
            for (item, history) in histories where item.addedAt <= snapshot.date {
                // Prezzo di quel giorno: l'ultimo registrato fino ad allora, altrimenti il primo noto.
                let price = history.last(where: { $0.date <= snapshot.date })?.value ?? history.first?.value ?? item.currentValue ?? 0
                sealedValue += price * Double(item.quantity)
            }
            sealedValue = min(sealedValue, snapshot.totalValue)
            snapshot.sealedValue = sealedValue
            snapshot.cardsValue = snapshot.totalValue - sealedValue
        }
        try? context.save()
    }

    /// Versione delle regole di calcolo: se cambia (es. prezzi per lingua), ricalcoliamo tutto una volta.
    private static let pricingRulesVersion = 5

    private func recalculateIfRulesChanged() async {
        let key = "pricingRulesVersion"
        guard UserDefaults.standard.integer(forKey: key) < Self.pricingRulesVersion else { return }
        UserDefaults.standard.set(Self.pricingRulesVersion, forKey: key)
        await refresher.refreshAll(context: context, settings: settings)
    }

    private func autoRefreshIfNeeded() {
        #if DEBUG
        if DemoData.isEnabled || BackupTest.isActive { return }
        #endif
        guard settings.autoRefreshHours > 0 else { return }
        let stale = settings.lastFullRefresh.map { Date.now.timeIntervalSince($0) > Double(settings.autoRefreshHours) * 3600 } ?? true
        guard stale else { return }
        // Solo le carte non già aggiornate (di solito ci ha già pensato l'aggiornamento in sottofondo).
        Task { await refresher.refreshAll(context: context, settings: settings, onlyStale: true) }
    }
}

/// In tutta l'app: un tocco fuori dalla tastiera la chiude (anche nelle finestre aperte sopra, come gli editor).
@MainActor
enum KeyboardDismisser {
    private static let delegate = Delegate()

    static func install() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows
            where !(window.gestureRecognizers ?? []).contains(where: { $0.name == "keyboardDismiss" }) {
                let tap = UITapGestureRecognizer(target: window, action: #selector(UIView.endEditing(_:)))
                tap.name = "keyboardDismiss"
                tap.cancelsTouchesInView = false   // il tocco arriva comunque a pulsanti e liste
                tap.delegate = delegate
                window.addGestureRecognizer(tap)
            }
        }
    }

    private final class Delegate: NSObject, UIGestureRecognizerDelegate {
        /// Un tocco su un altro campo di testo non deve chiudere la tastiera.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

