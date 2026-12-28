import Charts
import CardPriceKit
import SwiftData
import SwiftUI

enum AppTab: Hashable { case home, collection, add, sets, settings }

/// Home: saluto con l'anello del Pokédex, riepilogo del valore, set in corso, carte di punta, movimenti e scorciatoie.
struct HomeView: View {
    @Binding var tab: AppTab
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(PriceRefresher.self) private var refresher
    @Environment(CatalogStore.self) private var catalog

    @Query private var allCards: [OwnedCard]
    @Query(sort: \PortfolioSnapshot.date) private var snapshots: [PortfolioSnapshot]
    @Query private var expenses: [Expense]
    @Query private var sealedItems: [SealedItem]

    private var owned: [OwnedCard] { allCards.filter { !$0.isWishlist } }
    private var totalValue: Double {
        owned.reduce(0) { $0 + $1.totalValue } + sealedItems.filter { !$0.isWishlist }.reduce(0) { $0 + $1.totalValue }
    }

    private var last30: [PortfolioSnapshot] {
        let start = Calendar.current.date(byAdding: .day, value: -30, to: .now)!
        return snapshots.filter { $0.date >= start }
    }

    private var change30: Double? {
        guard let first = last30.first, first.totalValue > 0, last30.count > 1 else { return nil }
        return (totalValue - first.totalValue) / first.totalValue
    }

    /// Pagine aperte dalla Home: un solo sistema di navigazione, così "indietro" torna sempre alla pagina giusta.
    @State private var path = NavigationPath()
    @Environment(ProfileStore.self) private var profiles
    @Query private var sales: [Sale]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    greeting
                    ForEach(widgets) { widget in
                        widgetView(widget)
                    }
                    // Discreto, in fondo: si usa di rado.
                    Button { showCustomize = true } label: {
                        Label("Personalizza Home", systemImage: "slider.horizontal.3")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Theme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal)
                .padding(.bottom, 30)
            }
            .background(Color(.systemGroupedBackground))
            .refreshable { await refresher.refreshAll(context: context, settings: settings) }
            .navigationDestination(for: OwnedCard.self) { CardDetailView(card: $0) }
            .environment(\.openOwnedCard) { path.append($0) }
            .navigationDestination(for: SealedItem.self) { SealedDetailView(item: $0) }
            .navigationDestination(for: SetSummary.self) { SetDetailView(summary: $0) }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .pokedex: PokedexView()
                case .alerts: AlertsView()
                case .wishlist: WishlistView()
                case .investments: InvestmentsView()
                }
            }
            .task { await catalog.loadSeries(language: settings.catalogLanguage) }
            .task(id: moversKey) { computeMovers() }
            .sheet(isPresented: $showCustomize) { HomeCustomizeView(storage: $widgetStorage) }
        }
    }

    // MARK: - Widget personalizzabili

    @AppStorage("homeWidgets") private var widgetStorage = HomeWidget.defaultStorage
    @State private var showCustomize = false

    private var widgets: [HomeWidget] { HomeWidget.decode(widgetStorage) }

    @ViewBuilder
    private func widgetView(_ widget: HomeWidget) -> some View {
        switch widget {
        case .value:
            valueCard
            // Profili Scalper: subito sotto il valore del magazzino, il riepilogo delle vendite.
            if profiles.isScalper {
                SalesHomeCard(sales: sales) {
                    settings.openSoldRequest += 1
                    tab = .collection
                }
            }
        case .sets: if !startedSets.isEmpty { startedSetsSection }
        case .topCards: if !topCards.isEmpty { topCardsSection }
        case .movers: if !gainers.isEmpty || !losers.isEmpty { moversSection }
        case .shortcuts: shortcuts
        case .recent: if !recentCards.isEmpty { recentSection }
        case .sealed: sealedCard
        }
    }

    private var recentCards: [OwnedCard] {
        owned.sorted { $0.addedAt > $1.addedAt }.prefix(10).map { $0 }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Aggiunte di recente")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(recentCards) { card in
                        NavigationLink(value: card) {
                            HomeTile(title: card.name) {
                                CardImage(url: card.thumbnailURL, cornerRadius: 8)
                                    .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                            } detail: {
                                Text(card.addedAt.formatted(.relative(presentation: .named).locale(.app)))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }

    /// I 10 sigillati di maggior valore, con foto, come "Top carte".
    private var topSealed: [SealedItem] {
        sealedItems.filter { !$0.isWishlist }.sorted { $0.totalValue > $1.totalValue }.prefix(10).map { $0 }
    }

    @ViewBuilder
    private var sealedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Top sigillati")
            if topSealed.isEmpty {
                Text("Nessun prodotto sigillato: aggiungili da Collezione › Sigillati.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(topSealed) { item in
                            NavigationLink(value: item) {
                                HomeTile(title: item.name) {
                                    SealedThumb(item: item, cornerRadius: 10)
                                } detail: {
                                    Text(settings.money(item.currentValue ?? 0))
                                        .font(.caption.weight(.bold)).monospacedDigit()
                                    if item.quantity > 1 { Text("×\(item.quantity)").font(.caption2).foregroundStyle(.secondary) }
                                    Text(AppSettings.languageFlag(item.language)).font(.caption2)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 1)
                }
            }
        }
    }

    enum HomeRoute: Hashable { case pokedex, alerts, wishlist, investments }

    // MARK: - Saluto

    /// In alto: il profilo mostrato (tocca per cambiarlo) e l'anello del Pokédex.
    private var greeting: some View {
        HStack(alignment: .center, spacing: 12) {
            ProfileMenu(style: .header)
                .frame(maxWidth: .infinity, alignment: .leading)
            pokedexRing
        }
        .padding(.top, 8)
    }

    // MARK: - Valore

    private var valueCard: some View {
        VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    // Poké Ball aperta = prezzi visibili; toccandola si chiude e nasconde i prezzi.
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { settings.hideValues.toggle() }
                    } label: {
                        PokeBallToggle(isOpen: !settings.hideValues)
                            .frame(width: 24, height: 24)
                            .frame(width: 36, height: 36)
                            .background(.white.opacity(0.22), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(settings.hideValues ? "Mostra i prezzi" : "Nascondi i prezzi")
                    Text(profiles.isScalper ? "Il tuo magazzino" : "La tua collezione")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold))
                }
                .foregroundStyle(.white.opacity(0.85))

                // Compatto: solo valore e andamento a 30 giorni (il grafico completo è nella Collezione).
                HStack(alignment: .center, spacing: 10) {
                    Text(settings.money(totalValue))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    Spacer(minLength: 0)
                    if let change30, !settings.hideValues {
                        Text("\(change30 >= 0 ? "▲" : "▼") \(abs(change30).formatted(.percent.precision(.fractionLength(1)).locale(.app)))")
                            .font(.headline.weight(.bold)).monospacedDigit()
                    }
                }
                .foregroundStyle(.white)
            }
            .padding(18)
            .background(HeroBackground())
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            // Tocco sul riquadro → Collezione (la Poké Ball, essendo un pulsante, ha la precedenza).
            .onTapGesture { tab = .collection }
    }

    // MARK: - Set in corso

    private var startedSets: [(set: SetSummary, owned: Int, value: Double)] {
        let bySet = Dictionary(grouping: owned, by: \.setID)
        return bySet.compactMap { id, cards in
            guard !id.isEmpty else { return nil }
            let set = catalog.summary(forSetID: id, fallbackName: cards.first?.setName ?? id)
            return (set, Set(cards.map(\.cardID)).count, cards.reduce(0) { $0 + $1.totalValue })
        }
        .sorted { $0.value > $1.value }
    }

    private var startedSetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // I set fuori catalogo (cinesi, promo...) non hanno il totale: lo cerchiamo una volta.
            Color.clear.frame(height: 0)
                .task(id: startedSets.map(\.set.id)) {
                    for item in startedSets where item.set.cardCount == nil {
                        await catalog.loadExtraCount(setID: item.set.id, cardTrader: settings.cardTraderCatalog)
                    }
                }
            SectionHeader(title: "I tuoi set")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(startedSets, id: \.set.id) { item in
                        NavigationLink(value: item.set) {
                            HomeSetTile(summary: item.set, ownedCount: item.owned, value: item.value)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }

    // MARK: - Carte di punta

    private var topCards: [OwnedCard] {
        owned.filter { ($0.currentValue ?? 0) > 0 }.sorted { ($0.currentValue ?? 0) > ($1.currentValue ?? 0) }.prefix(10).map { $0 }
    }

    private var topCardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Top carte")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(topCards) { card in
                        NavigationLink(value: card) {
                            HomeTile(title: card.name) {
                                CardImage(url: card.thumbnailURL, cornerRadius: 8)
                                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                            } detail: {
                                Text(settings.money(card.currentValue ?? 0, card.currency))
                                    .font(.caption.weight(.bold)).monospacedDigit()
                                Text(AppSettings.languageFlag(card.cardLanguage)).font(.caption2)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 1)
            }
        }
    }

    // MARK: - Movimenti

    /// Carta con la sua variazione a 7 giorni, calcolata una volta sola.
    struct Mover: Identifiable {
        let card: OwnedCard
        let change: Double
        var id: PersistentIdentifier { card.persistentModelID }
    }

    /// Calcolati in sottofondo solo quando cambiano carte o prezzi: prima si ricalcolavano a ogni ridisegno
    /// leggendo tutto lo storico di ogni carta, e la Home si bloccava.
    @State private var gainers: [Mover] = []
    @State private var losers: [Mover] = []

    private var moversKey: String {
        "\(widgets.contains(.movers))|\(owned.count)|\(settings.lastFullRefresh?.timeIntervalSince1970 ?? 0)|\(owned.reduce(0) { $0 + ($1.currentValue ?? 0) })"
    }

    private func computeMovers() {
        guard widgets.contains(.movers) else { gainers = []; losers = []; return }
        let all = owned.compactMap { card in card.change(overDays: 7).map { Mover(card: card, change: $0) } }
            .filter { $0.change.isFinite && $0.change != 0 }
        gainers = Array(all.filter { $0.change > 0 }.sorted { $0.change > $1.change }.prefix(3))
        losers = Array(all.filter { $0.change < 0 }.sorted { $0.change < $1.change }.prefix(3))
    }

    private var moversSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Questa settimana")
            VStack(alignment: .leading, spacing: 0) {
                if !gainers.isEmpty { moverGroup(title: "In salita", icon: "arrow.up.right", color: Theme.gain, movers: gainers) }
                if !gainers.isEmpty && !losers.isEmpty { Divider().padding(.vertical, 10) }
                if !losers.isEmpty { moverGroup(title: "In discesa", icon: "arrow.down.right", color: Theme.loss, movers: losers) }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func moverGroup(title: String, icon: String, color: Color, movers: [Mover]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.footnote.weight(.bold)).foregroundStyle(color)
            ForEach(movers) { mover in
                NavigationLink(value: mover.card) { moverRow(mover, color: color) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func moverRow(_ mover: Mover, color: Color) -> some View {
        let card = mover.card
        return HStack(spacing: 12) {
            CardImage(url: card.thumbnailURL, cornerRadius: 4)
                .frame(width: 36)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(card.setName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(settings.money(card.currentValue ?? 0, card.currency))
                    .font(.subheadline.weight(.bold)).monospacedDigit()
                Text("\(mover.change >= 0 ? "+" : "−")\(abs(mover.change).formatted(.percent.precision(.fractionLength(1)).locale(.app)))")
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(color)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(color.opacity(0.12), in: Capsule())
            }
            // La percentuale non si taglia mai: si accorcia il nome.
            .fixedSize()
        }
        .contentShape(Rectangle())
    }

    // MARK: - Pokédex

    private var ownedSpecies: Int { Set(owned.flatMap { $0.dexIDs ?? [] }).count }

    /// Progetto Pokédex: solo l'anello con la percentuale, accanto al saluto. Toccandolo si apre il Pokédex.
    private var pokedexRing: some View {
        let progress = Double(ownedSpecies) / 1025
        return NavigationLink(value: HomeRoute.pokedex) {
            ZStack {
                Circle()
                    .fill(Color(.secondarySystemGroupedBackground))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                ProgressRing(progress: progress, lineWidth: 4.5)
                    .padding(7)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 12)
            }
            .frame(width: 58, height: 58)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Progetto Pokédex, \(ownedSpecies) specie su 1025")
    }

    // MARK: - Scorciatoie

    private var shortcuts: some View {
        let wishlistCount = allCards.filter(\.isWishlist).count
        let alertCount = allCards.filter { $0.alertAbove != nil || $0.alertBelow != nil }.count
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            NavigationLink(value: HomeRoute.wishlist) {
                ShortcutTile(icon: "heart.fill", color: .pink, title: "Wishlist", detail: "\(wishlistCount) carte")
            }
            NavigationLink(value: HomeRoute.alerts) {
                ShortcutTile(icon: "bell.badge.fill", color: .orange, title: "Avvisi prezzo", detail: "\(alertCount) attivi")
            }
            Button { tab = .add } label: {
                ShortcutTile(icon: "camera.viewfinder", color: Theme.accent, title: "Scansiona", detail: "aggiungi una carta")
            }
            NavigationLink(value: HomeRoute.investments) {
                ShortcutTile(icon: "eurosign.circle.fill", color: .teal, title: "Investimenti",
                             detail: "\(expenses.count) spese extra")
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Componenti Home

struct SectionHeader: View {
    var title: String
    var action: String?
    var onAction: (() -> Void)?

    init(title: String, action: String? = nil, onAction: (() -> Void)? = nil) {
        self.title = title
        self.action = action
        self.onAction = onAction
    }

    var body: some View {
        HStack {
            Text(title).font(.title3.bold())
            Spacer()
            if let action, let onAction {
                Button(action, action: onAction).font(.subheadline.weight(.semibold))
            }
        }
    }
}

struct CircleButton: View {
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 42, height: 42)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

struct ProgressRing: View {
    var progress: Double
    var lineWidth: CGFloat = 5
    var tint: Color = Theme.accent

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.18), lineWidth: lineWidth)
            if progress > 0 {
                // Minimo visibile: anche 1 carta su 200 deve mostrare un arco, non un puntino.
                Circle()
                    .trim(from: 0, to: max(0.03, min(1, progress)))
                    .stroke(progress >= 1 ? AnyShapeStyle(Theme.gain) : AnyShapeStyle(AngularGradient(
                        colors: [tint, Theme.accentDeep, tint], center: .center)),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}

/// Tile di un set con anello di completamento e valore posseduto.
struct SetProgressTile: View {
    var summary: SetSummary
    var ownedCount: Int
    var value: Double
    var width: CGFloat? = 150
    @Environment(AppSettings.self) private var settings

    private var total: Int { summary.cardCount?.total ?? summary.cardCount?.official ?? 0 }
    private var progress: Double { total == 0 ? 0 : Double(ownedCount) / Double(total) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SetLogo(url: summary.logoURL ?? summary.symbolURL, setID: summary.id)
                .frame(height: 44)
                .frame(maxWidth: .infinity)
            Text(summary.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            HStack(spacing: 8) {
                ProgressRing(progress: progress, lineWidth: 4).frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(ownedCount)/\(total)").font(.caption.weight(.bold)).monospacedDigit()
                    Text(ownedCount == 0 ? "da iniziare" : settings.money(value))
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .padding(12)
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Riquadro unico della Home (carte, sigillati, set, aggiunte recenti): stessa misura per tutti,
/// grande quanto la foto di una carta, con nome e una riga di dettaglio sotto.
struct HomeTile<Media: View, Detail: View>: View {
    static var mediaWidth: CGFloat { 104 }
    /// Proporzioni di una carta Pokémon (63 × 88 mm).
    static var mediaHeight: CGFloat { 104 * 88 / 63 }

    var title: String
    @ViewBuilder var media: Media
    @ViewBuilder var detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            media
                .frame(width: Self.mediaWidth, height: Self.mediaHeight)
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            HStack(spacing: 4) { detail }
                .lineLimit(1)
                .frame(height: 15)
        }
        .frame(width: Self.mediaWidth, alignment: .leading)
        .grayTile()
    }
}

/// Set iniziato nella Home: logo, anello di completamento con il conteggio, nome e valore.
struct HomeSetTile: View {
    var summary: SetSummary
    var ownedCount: Int
    var value: Double
    @Environment(AppSettings.self) private var settings

    private var total: Int { summary.cardCount?.total ?? summary.cardCount?.official ?? 0 }
    private var progress: Double { total == 0 ? 0 : Double(ownedCount) / Double(total) }

    var body: some View {
        HomeTile(title: summary.name) {
            VStack(spacing: 14) {
                SetLogo(url: summary.logoURL ?? summary.symbolURL, setID: summary.id)
                    .frame(height: 48)
                    .frame(maxWidth: .infinity)
                ZStack {
                    ProgressRing(progress: progress, lineWidth: 6)
                    VStack(spacing: 0) {
                        Text("\(ownedCount)").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("di \(total)").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .minimumScaleFactor(0.7)
                }
                .frame(width: 66, height: 66)
            }
            .frame(maxHeight: .infinity)
        } detail: {
            Text(ownedCount == 0 ? "da iniziare" : settings.money(value))
                .font(.caption.weight(.bold)).monospacedDigit()
        }
    }
}

struct ShortcutTile: View {
    var icon: String
    var color: Color
    var title: String
    var detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Wishlist e Avvisi

struct WishlistView: View {
    @Query(filter: #Predicate<OwnedCard> { $0.isWishlist }) private var cards: [OwnedCard]
    @Environment(AppSettings.self) private var settings

    var body: some View {
        List {
            if cards.isEmpty {
                ContentUnavailableView("Wishlist vuota", systemImage: "heart",
                                       description: Text("Quando aggiungi una carta attiva \"Solo wishlist\"."))
            } else {
                Section {
                    ForEach(cards) { card in NavigationLink(value: card) { CardRow(card: card) } }
                } footer: {
                    Text("Ti servono \(settings.money(cards.reduce(0) { $0 + $1.totalValue })) per completarla.")
                }
            }
        }
        .navigationTitle("Wishlist")
    }
}

struct AlertsView: View {
    @Query private var cards: [OwnedCard]
    @Environment(AppSettings.self) private var settings

    private var withAlerts: [OwnedCard] { cards.filter { $0.alertAbove != nil || $0.alertBelow != nil } }

    var body: some View {
        List {
            if withAlerts.isEmpty {
                ContentUnavailableView {
                    Label("Nessun avviso", systemImage: "bell.slash")
                } description: {
                    Text("Apri una carta e imposta una soglia in \"Avviso di prezzo\": riceverai una notifica quando il valore la supera o ci scende sotto.")
                }
            }
            ForEach(withAlerts) { card in
                NavigationLink(value: card) {
                    VStack(alignment: .leading, spacing: 4) {
                        CardRow(card: card)
                        HStack(spacing: 12) {
                            if let above = card.alertAbove { Label("≥ \(settings.money(above))", systemImage: "arrow.up").foregroundStyle(Theme.gain) }
                            if let below = card.alertBelow { Label("≤ \(settings.money(below))", systemImage: "arrow.down").foregroundStyle(Theme.loss) }
                            if let fired = card.alertTriggeredAt {
                                Text("scattato \(fired.formatted(.relative(presentation: .named).locale(.app)))").foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Avvisi prezzo")
    }
}

// MARK: - Personalizzazione Home

/// Blocchi della Home che si possono riordinare, aggiungere o togliere.
enum HomeWidget: String, CaseIterable, Identifiable {
    case value, sets, topCards, movers, recent, sealed, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .value: "Valore e grafico"
        case .sets: "I tuoi set"
        case .topCards: "Top carte"
        case .movers: "Movimenti della settimana"
        case .recent: "Aggiunte di recente"
        case .sealed: "Top sigillati"
        case .shortcuts: "Scorciatoie"
        }
    }

    var icon: String {
        switch self {
        case .value: "chart.xyaxis.line"
        case .sets: "books.vertical.fill"
        case .topCards: "star.fill"
        case .movers: "arrow.up.arrow.down"
        case .recent: "clock.fill"
        case .sealed: "shippingbox.fill"
        case .shortcuts: "square.grid.2x2.fill"
        }
    }

    static let defaultStorage = "value,sets,topCards,movers,shortcuts"

    static func decode(_ storage: String) -> [HomeWidget] {
        var seen = Set<HomeWidget>()
        return storage.split(separator: ",").compactMap { HomeWidget(rawValue: String($0)) }.filter { seen.insert($0).inserted }
    }

    static func encode(_ widgets: [HomeWidget]) -> String { widgets.map(\.rawValue).joined(separator: ",") }
}

/// Riordina (trascina ≡), togli (−) e aggiungi (+) i blocchi della Home.
struct HomeCustomizeView: View {
    @Binding var storage: String
    @Environment(\.dismiss) private var dismiss
    @State private var active: [HomeWidget] = []

    private var available: [HomeWidget] { HomeWidget.allCases.filter { !active.contains($0) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(active) { widget in
                        Label(widget.title, systemImage: widget.icon)
                    }
                    .onMove { active.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { active.remove(atOffsets: $0) }
                } header: {
                    Text("Nella Home")
                } footer: {
                    Text("Trascina ≡ per spostare su o giù, tocca − per togliere.")
                }
                if !available.isEmpty {
                    Section("Da aggiungere") {
                        ForEach(available) { widget in
                            Button {
                                withAnimation { active.append(widget) }
                            } label: {
                                HStack {
                                    Image(systemName: "plus.circle.fill").foregroundStyle(.green).font(.title3)
                                    Label(widget.title, systemImage: widget.icon).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button("Ripristina predefiniti") { active = HomeWidget.decode(HomeWidget.defaultStorage) }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Personalizza Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") {
                        storage = HomeWidget.encode(active)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            }
            .onAppear { active = HomeWidget.decode(storage) }
        }
    }
}

extension View {
    /// Riquadro grigio arrotondato, come quelli dei set.
    func grayTile() -> some View {
        padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Poké Ball disegnata: chiusa oppure con la metà superiore sollevata (aperta).
struct PokeBallToggle: View {
    var isOpen: Bool

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let line = size * 0.07
            ZStack {
                // Interno luminoso che si vede quando è aperta.
                Ellipse()
                    .fill(RadialGradient(colors: [Color(red: 1, green: 0.95, blue: 0.6), .orange.opacity(0)],
                                         center: .center, startRadius: 0, endRadius: size * 0.5))
                    .frame(width: size * 0.9, height: size * 0.35)
                    .offset(y: -size * 0.02)
                    .opacity(isOpen ? 1 : 0)
                // Metà inferiore bianca.
                HalfBall(top: false)
                    .fill(Color.white)
                    .overlay(HalfBall(top: false).stroke(Color.black, lineWidth: line))
                // Metà superiore rossa, incernierata sul lato sinistro: si solleva quando è aperta.
                HalfBall(top: true)
                    .fill(Theme.heroGradient)
                    .overlay(HalfBall(top: true).stroke(Color.black, lineWidth: line))
                    .rotationEffect(.degrees(isOpen ? -35 : 0), anchor: UnitPoint(x: 0.04, y: 0.5))
                // Bottone centrale sulla fascia.
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.black, lineWidth: line))
                    .frame(width: size * 0.3, height: size * 0.3)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Mezza sfera (sopra o sotto), con il bordo dritto al centro.
private struct HalfBall: Shape {
    var top: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        path.addArc(center: center, radius: radius, startAngle: .degrees(top ? 180 : 0),
                    endAngle: .degrees(top ? 360 : 180), clockwise: false)
        path.closeSubpath()
        return path
    }
}
