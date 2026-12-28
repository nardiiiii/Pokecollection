import Charts
import CardPriceKit
import SwiftData
import SwiftUI

enum ChartRange: String, CaseIterable, Identifiable {
    case week = "1S", month = "1M", quarter = "3M", year = "1A", all = "Tutto"
    var id: String { rawValue }

    var days: Int? {
        switch self {
        case .week: 7
        case .month: 30
        case .quarter: 90
        case .year: 365
        case .all: nil
        }
    }
}

enum CardSort: String, CaseIterable, Identifiable {
    case value = "Valore", change = "Variazione", profit = "Guadagno", name = "Nome", recent = "Aggiunte di recente", set = "Set"
    var id: String { rawValue }
}

enum CollectionMode: String, CaseIterable, Identifiable {
    case cards = "Carte", sets = "Per set"
    var id: String { rawValue }
}

/// Pagina "Investimenti" (spese e guadagni).
struct InvestmentsRoute: Hashable {
    /// Parte da mostrare per prima (carte o sigillati); .all = tutto.
    var scope: InvestmentScope = .all
}

enum CollectionSection: Hashable { case cards, sealed, expansions, sold, wishlist }

enum CardKindFilter: String, CaseIterable, Identifiable {
    case all = "Tutte", raw = "Non gradate", graded = "Gradate", foil = "Holo e reverse"
    var id: String { rawValue }
}

struct PortfolioView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(PriceRefresher.self) private var refresher
    @Environment(CatalogStore.self) private var catalog

    @Query private var allCards: [OwnedCard]
    @Query(sort: \PortfolioSnapshot.date) private var snapshots: [PortfolioSnapshot]
    @Query private var expenses: [Expense]
    @Query(sort: \Sale.soldAt, order: .reverse) private var sales: [Sale]
    @Environment(ProfileStore.self) private var profiles
    @State private var editingSale: Sale?
    /// Pagine aperte: tutte con lo stesso sistema, così "indietro" torna sempre alla pagina giusta.
    @State private var path = NavigationPath()
    /// Lingua dei set mostrati in Espansioni (si apre sempre su Italiano).
    @State private var setLanguage: CatalogStore.SetLanguage = .it

    @State private var section: CollectionSection = .cards
    @State private var showSealedEditor = false
    @State private var showSettings = false
    /// Espansioni: false = tutti i set, true = solo quelli iniziati.
    @State private var onlyStartedSets = false

    /// Ricerca + menu con tutte le opzioni della schermata (vista, filtri, aggiornamento).
    private var searchRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(section == .expansions ? "Cerca un set" : section == .sold ? "Cerca tra i venduti" : "Cerca nella collezione", text: $searchText)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Theme.surface, in: Capsule())

            optionsMenu
        }
    }

    private var optionsActive: Bool { section == .expansions ? onlyStartedSets : filtersActive }

    private var optionsMenu: some View {
        Menu {
            if section == .expansions {
                Picker("Mostra", selection: $onlyStartedSets) {
                    Text("Tutti i set").tag(false)
                    Text("Solo iniziati").tag(true)
                }
            } else {
                Button {
                    withAnimation { mode = mode == .cards ? .sets : .cards }
                } label: {
                    Label(mode == .cards ? "Raggruppa per set" : (showSealed ? "Mostra tutti i prodotti" : "Mostra tutte le carte"),
                          systemImage: mode == .cards ? "rectangle.stack" : "list.bullet")
                }
                Picker("Lingua", selection: $languageFilter) {
                    Text("Tutte le lingue").tag(String?.none)
                    ForEach(languagesInCollection, id: \.self) { code in
                        Text("\(AppSettings.languageFlag(code)) \(AppSettings.languageName(code))").tag(String?.some(code))
                    }
                }
                Picker("Tipo", selection: $kindFilter) {
                    ForEach(CardKindFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                if filtersActive {
                    Button("Rimuovi filtri", role: .destructive) { languageFilter = nil; kindFilter = .all }
                }
            }
            Divider()
            Button {
                Task { await refresher.refreshAll(context: context, settings: settings) }
            } label: {
                Label("Aggiorna i prezzi", systemImage: "arrow.clockwise")
            }
            .disabled(refresher.isRefreshing)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.body.weight(.semibold))
                .foregroundStyle(optionsActive ? .white : Theme.accent)
                .frame(width: 44, height: 44)
                .background(optionsActive ? AnyShapeStyle(Theme.heroGradient) : AnyShapeStyle(Theme.surface), in: Circle())
        }
        .accessibilityLabel("Opzioni e filtri")
    }

    /// Titolo come quello della Home, con l'ingranaggio delle Impostazioni accanto (scorrono insieme alla pagina).
    private var pageTitle: some View {
        HStack(alignment: .center) {
            Text("Collezione")
                .font(.largeTitle.bold())
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Theme.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Impostazioni")
        }
        .frame(height: 41)
        .padding(.top, 3)
    }

    private var sectionPicker: some View {
        // Profili Scalper: al posto delle Espansioni ci sono i Venduti.
        PillPicker(selection: $section, options: [(.cards, "Carte"), (.sealed, "Sigillati"),
                                                  profiles.isScalper ? (.sold, "Venduti") : (.expansions, "Espansioni")])
    }
    @Query private var sealedItems: [SealedItem]
    private var showWishlist: Bool { section == .wishlist }
    private var showSealed: Bool { section == .sealed }
    private var ownedSealed: [SealedItem] {
        sealedItems.filter { !$0.isWishlist && (searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText)) }
    }
    /// Il grafico mostra sempre gli ultimi 30 giorni.
    private let range: ChartRange = .month
    @State private var sort: CardSort = .value
    @State private var searchText = ""
    @State private var selectedDate: Date?
    /// Di default i set compatti; dall'alto si passa alle singole carte.
    @State private var mode: CollectionMode = .sets
    @State private var languageFilter: String?
    @State private var kindFilter: CardKindFilter = .all

    private var filtersActive: Bool { languageFilter != nil || kindFilter != .all }

    private func passesFilters(_ card: OwnedCard) -> Bool {
        if let languageFilter, card.cardLanguage != languageFilter { return false }
        switch kindFilter {
        case .all: return true
        case .raw: return card.grading == nil
        case .graded: return card.grading != nil
        case .foil: return card.variant != .normal
        }
    }

    private var owned: [OwnedCard] { allCards.filter { !$0.isWishlist && passesFilters($0) } }
    private var visibleCards: [OwnedCard] {
        let base = allCards.filter { $0.isWishlist == showWishlist && passesFilters($0) }
        let filtered = searchText.isEmpty ? base : base.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) || $0.setName.localizedCaseInsensitiveContains(searchText)
        }
        return filtered.sorted(by: sortComparator)
    }

    /// Il riquadro in alto mostra solo la parte della scheda aperta: Carte o Sigillati.
    private var scope: InvestmentScope { showSealed ? .sealed : .cards }

    /// Valore della scheda aperta (con filtri attivi solo le carte filtrate).
    private var totalValue: Double {
        scope == .sealed ? sealedItems.filter { !$0.isWishlist }.reduce(0) { $0 + $1.totalValue }
                         : owned.reduce(0) { $0 + $1.totalValue }
    }
    /// Con filtri attivi le spese extra (box, lotti) non sono attribuibili: si usano solo i prezzi per carta.
    private var investment: InvestmentSummary {
        InvestmentSummary(cards: owned, expenses: expenses, sealed: sealedItems,
                          includeExpenses: !(filtersActive && scope == .cards), scope: scope)
    }

    /// Punti del grafico per la scheda aperta (i giorni senza valore dei sigillati si saltano).
    /// L'ultimo punto è sempre il valore di adesso.
    private var chartPoints: [(date: Date, value: Double)] {
        var points = rangeSnapshots.compactMap { snapshot in snapshot.value(for: scope).map { (date: snapshot.date, value: $0) } }
        if let last = points.last, Calendar.current.isDateInToday(last.date) { points.removeLast() }
        if !points.isEmpty { points.append((date: .now, value: totalValue)) }
        return points
    }
    private var cardCount: Int { owned.reduce(0) { $0 + $1.quantity } }

    private var rangeSnapshots: [PortfolioSnapshot] {
        guard let days = range.days else { return snapshots }
        let start = Calendar.current.date(byAdding: .day, value: -days, to: .now)!
        return snapshots.filter { $0.date >= start }
    }

    private var rangeChange: (amount: Double, percent: Double)? {
        let points = chartPoints
        guard let first = points.first, first.value > 0, points.count > 1 else { return nil }
        let diff = totalValue - first.value
        return (diff, diff / first.value)
    }

    /// Quattro riquadri con bandiera e nome: quello scelto è rosso.
    private var languagePicker: some View {
        HStack(spacing: 10) {
            ForEach(CatalogStore.SetLanguage.allCases) { language in
                let selected = setLanguage == language
                Button {
                    withAnimation(.snappy(duration: 0.25)) { setLanguage = language }
                } label: {
                    VStack(spacing: 6) {
                        Text(language.flag).font(.system(size: 30))
                        Text(language.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .foregroundStyle(selected ? .white : .primary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.heroGradient)
                        } else {
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(.secondarySystemGroupedBackground))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                // In una riga di lista ogni pulsante risponde solo al proprio tocco.
                .buttonStyle(.borderless)
                .tint(.primary)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        pageTitle
                        sectionPicker
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                if !showWishlist {
                    Section {
                        // Espansioni: al posto del grafico, la scelta della lingua dei set.
                        Group {
                            if section == .expansions { languagePicker }
                            else if section == .sold { SalesHeroCard(sales: sales) }
                            else { header }
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                    Section {
                        searchRow
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }

                if section == .sold {
                    soldSection
                } else if section == .expansions {
                    // Stessa lista di Carte e Sigillati: cambiando scheda titolo, selettore e grafico restano fermi.
                    Section {
                        SetsView(search: searchText, onlyStarted: onlyStartedSets, embedded: true,
                                 onOpenSeries: { path.append($0) }, onOpenSet: { path.append($0) }, language: setLanguage)
                    }
                    .task(id: setLanguage) {
                        await catalog.loadSeries(for: setLanguage, cardTrader: settings.cardTraderCatalog)
                    }
                } else if showSealed {
                    SealedSection(items: ownedSealed, grouped: mode == .sets) { showSealedEditor = true }
                } else if mode == .sets && !showWishlist {
                    setGroupsSection
                } else {
                Section {
                    if visibleCards.isEmpty {
                        emptyState
                    }
                    ForEach(visibleCards) { card in
                        NavigationLink(value: card) { CardRow(card: card) }
                    }
                    .onDelete(perform: delete)
                    if showWishlist {
                        ForEach(sealedItems.filter(\.isWishlist)) { item in
                            NavigationLink(value: item) { SealedRow(item: item) }
                        }
                    }
                } header: {
                    HStack {
                        Text(showWishlist ? "Wishlist" : "\(visibleCards.count) carte")
                        Spacer()
                        Menu {
                            Picker("Ordina", selection: $sort) {
                                ForEach(CardSort.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label(sort.rawValue, systemImage: "arrow.up.arrow.down").font(.caption)
                        }
                    }
                }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            // Stesso margine in alto delle Espansioni: titolo e selettore non si spostano cambiando scheda.
            .contentMargins(.top, 5, for: .scrollContent)
            // Il titolo è nel contenuto: scorre via con la pagina, senza titolo piccolo nella barra.
            .navigationTitle("Collezione")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(item: $editingSale) { SaleEditor(sale: $0) }
            .onChange(of: profiles.isScalper, initial: true) { _, scalper in
                // Cambiando tipo di profilo la terza scheda cambia (Espansioni ↔ Venduti).
                if scalper && section == .expansions { section = .sold }
                if !scalper && section == .sold { section = .expansions }
            }
            .onChange(of: settings.openSoldRequest) { _, request in
                guard request > 0 else { return }
                path = NavigationPath()
                section = .sold
            }
            .navigationDestination(for: OwnedCard.self) { CardDetailView(card: $0) }
            .environment(\.openOwnedCard) { path.append($0) }
            .navigationDestination(for: SealedItem.self) { SealedDetailView(item: $0) }
            .navigationDestination(for: SealedSetRoute.self) { SealedSetDetailView(route: $0) }
            .sheet(isPresented: $showSealedEditor) { NavigationStack { SealedEditor() } }
            .navigationDestination(for: SetSummary.self) { SetDetailView(summary: $0) }
            .navigationDestination(for: SeriesRoute.self) { SeriesSetsView(route: $0) }
            .navigationDestination(for: InvestmentsRoute.self) { InvestmentsView(initialScope: $0.scope) }
            #if DEBUG
            .onAppear {
                if DemoData.opensInvestments { path.append(InvestmentsRoute()) }
                if ProcessInfo.processInfo.arguments.contains("-showSealed") { section = .sealed }
                if ProcessInfo.processInfo.arguments.contains("-showExpansions") { section = .expansions }
                if ProcessInfo.processInfo.arguments.contains("-showSold") { section = .sold }
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "-setLanguage"), args.indices.contains(i + 1),
                   let language = CatalogStore.SetLanguage(rawValue: args[i + 1]) { setLanguage = language }
                if ProcessInfo.processInfo.arguments.contains("-openSealed"), let item = sealedItems.first(where: { !$0.isWishlist }) {
                    path.append(item)
                }
                if let i = args.firstIndex(of: "-openSet"), args.indices.contains(i + 1) {
                    path.append(SetSummary(id: args[i + 1], name: args[i + 1]))
                }
                if ProcessInfo.processInfo.arguments.contains("-openCard") {
                    if let card = allCards.max(by: { ($0.history?.count ?? 0) < ($1.history?.count ?? 0) }) { path.append(card) }
                }
            }
            #endif
            .refreshable { await refresher.refreshAll(context: context, settings: settings) }
            .task { await catalog.loadSeries(language: settings.catalogLanguage) }
            // Nessuna barra in alto: titolo e ingranaggio sono nella pagina (come nella Home).
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) {
                if refresher.isRefreshing {
                    HStack(spacing: 10) {
                        ProgressView(value: refresher.progress)
                        Text("\(refresher.done)/\(refresher.total)").font(.caption).monospacedDigit()
                    }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding()
                }
            }
        }
    }

    // MARK: - Header con valore e grafico

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    // Poké Ball come nella Home: aperta = prezzi visibili, chiusa = nascosti.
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
                    Text(scope == .sealed ? "Valore sigillati" : (filtersActive ? "Valore carte (filtrato)" : "Valore carte"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                    Spacer()
                }
                Text(settings.money(displayedValue))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .monospacedDigit()
                if let selectedDate {
                    Text(selectedDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(.app)))
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                } else if let change = rangeChange {
                    HStack(spacing: 6) {
                        Image(systemName: change.amount >= 0 ? "arrow.up.right" : "arrow.down.right")
                        Text(settings.hideValues ? change.percent.percent : "\(change.amount.money(settings.currency)) (\(change.percent.percent))")
                        Spacer()
                        Text("30g")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.white.opacity(0.15), in: Capsule())
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                } else {
                    Text(settings.lastFullRefresh.map { "Aggiornato \($0.formatted(.relative(presentation: .named).locale(.app)))" }
                         ?? "Tira giù per aggiornare i prezzi")
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                }
            }

            if chartPoints.count > 1 {
                chart.frame(height: 110)
            }

            Button { path.append(InvestmentsRoute(scope: scope)) } label: {
                let inv = investment
                HStack(spacing: 8) {
                    StatTile(title: showSealed ? "Sigillati" : "Carte",
                             value: showSealed ? "\(sealedItems.filter { !$0.isWishlist }.reduce(0) { $0 + $1.quantity })" : "\(cardCount)",
                             onGradient: true)
                    StatTile(title: "Investito", value: inv.invested > 0 ? settings.money(inv.invested) : "Aggiungi",
                             onGradient: true)
                    StatTile(title: inv.profit >= 0 ? "Guadagno" : "Perdita",
                             value: inv.invested > 0 ? (inv.profit >= 0 ? "+" : "") + settings.money(inv.profit) : "—",
                             tint: inv.invested == 0 ? .primary
                                : (inv.profit >= 0 ? Color(red: 0.55, green: 1, blue: 0.75) : Color(red: 1, green: 0.72, blue: 0.74)),
                             onGradient: true)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .background(HeroBackground())
    }

    private var displayedValue: Double {
        guard let selectedDate,
              let nearest = chartPoints.min(by: { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) })
        else { return totalValue }
        return nearest.value
    }

    private var chart: some View {
        Chart(chartPoints, id: \.date) { point in
            AreaMark(x: .value("Data", point.date), y: .value("Valore", point.value))
                .foregroundStyle(.linearGradient(colors: [.white.opacity(0.22), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Data", point.date), y: .value("Valore", point.value))
                .foregroundStyle(.white)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .interpolationMethod(.monotone)
            if let selectedDate {
                RuleMark(x: .value("Selezione", selectedDate)).foregroundStyle(.white.opacity(0.5))
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $selectedDate)
    }

    // MARK: - Raggruppata per set

    private var languagesInCollection: [String] {
        let codes = Set(allCards.map(\.cardLanguage))
        return AppSettings.cardLanguages.map(\.code).filter { codes.contains($0) }
    }

    private var setGroups: [(id: String, name: String, cards: [OwnedCard])] {
        Dictionary(grouping: owned.filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText)
            || $0.setName.localizedCaseInsensitiveContains(searchText) }, by: \.setID)
            .map { (id: $0.key, name: $0.value.first?.setName ?? $0.key, cards: $0.value) }
            .sorted { $0.cards.reduce(0) { $0 + $1.totalValue } > $1.cards.reduce(0) { $0 + $1.totalValue } }
    }

    private var setGroupsSection: some View {
        Section {
            if setGroups.isEmpty { emptyState }
            ForEach(setGroups, id: \.id) { group in
                let row = SetGroupRow(setID: group.id, name: group.name, cards: group.cards,
                                      logo: catalog.set(id: group.id).flatMap { $0.logoURL ?? $0.symbolURL })
                // Anche i set fuori dal catalogo principale (cinesi, giapponesi, solo CardTrader) si aprono.
                NavigationLink(value: catalog.set(id: group.id) ?? SetSummary(id: group.id, name: group.name)) { row }
            }
        }
    }

    // MARK: - Varie

    /// Venduti (profili Scalper): una riga per vendita, la più recente in alto.
    private var soldSection: some View {
        let visible = searchText.isEmpty ? sales : sales.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) || $0.setName.localizedCaseInsensitiveContains(searchText)
        }
        return Section {
            if visible.isEmpty {
                ContentUnavailableView("Nessuna vendita", systemImage: "dollarsign.arrow.circlepath",
                                       description: Text("Apri una carta o un sigillato e tocca \"Segna come venduta\": la trovi qui con il guadagno."))
            }
            ForEach(visible) { sale in
                Button { editingSale = sale } label: { SaleRow(sale: sale) }
                    .buttonStyle(.plain)
            }
            .onDelete { offsets in
                // Eliminare una vendita rimette la carta (o il sigillato) in magazzino.
                for index in offsets { visible[index].undo(in: context) }
            }
        } header: {
            if !visible.isEmpty { Text("\(visible.count) vendite") }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(showWishlist ? "Wishlist vuota" : "Nessuna carta", systemImage: showWishlist ? "heart" : "rectangle.stack.badge.plus")
        } description: {
            Text("Vai su \"Aggiungi\" per cercare una carta o scansionarla con la fotocamera.")
        }
    }


    private func delete(at offsets: IndexSet) {
        let cards = visibleCards
        for index in offsets { context.delete(cards[index]) }
        try? context.save()
    }

    private func sortComparator(_ a: OwnedCard, _ b: OwnedCard) -> Bool {
        switch sort {
        case .value: a.totalValue > b.totalValue
        case .change: (a.change(overDays: 7) ?? -.infinity) > (b.change(overDays: 7) ?? -.infinity)
        case .profit: (a.profit ?? -.infinity) > (b.profit ?? -.infinity)
        case .name: a.name.localizedCompare(b.name) == .orderedAscending
        case .recent: a.addedAt > b.addedAt
        case .set: (a.setName, Int(a.localId) ?? 0) < (b.setName, Int(b.localId) ?? 0)
        }
    }
}
