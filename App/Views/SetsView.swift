import CardPriceKit
import SwiftData
import SwiftUI

/// Set raggruppati per serie (sezioni apribili), con anello di completamento e valore posseduto.
/// Mostrata nella Collezione come terza scheda "Espansioni".
struct SetsView: View {
    /// Testo cercato (dalla barra di ricerca della Collezione).
    var search: String = ""
    /// Solo i set iniziati (filtro nella barra in alto della Collezione).
    var onlyStarted: Bool = false
    /// Contenuto in cima (il selettore Carte / Sigillati / Espansioni).
    var header: AnyView = AnyView(EmptyView())
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Query(filter: #Predicate<OwnedCard> { !$0.isWishlist }) private var owned: [OwnedCard]

    @State private var collapsed: Set<String> = []
    /// Dentro la lista della Collezione (come Carte e Sigillati): solo le righe, senza pagina propria.
    var embedded = false
    /// Apertura di una serie o di un set quando `embedded` (la navigazione è nella Collezione).
    var onOpenSeries: (SeriesRoute) -> Void = { _ in }
    var onOpenSet: (SetSummary) -> Void = { _ in }
    /// Elenco dei set di una lingua (Italiano, Inglese, Giapponese, Cinese); nil = catalogo principale.
    var language: CatalogStore.SetLanguage? = nil

    private var languageSeries: [SeriesGroup] { language.map(catalog.series(for:)) ?? catalog.series }

    /// Set della collezione che non stanno nel catalogo principale: mostrati in una sezione a parte.
    private func extraSets(bySet: [String: [OwnedCard]]) -> [SetSummary] {
        let known = Set(languageSeries.flatMap(\.sets).map(\.id))
        return bySet.compactMap { id, cards -> SetSummary? in
            guard !id.isEmpty, !known.contains(id) else { return nil }
            let name = cards.first?.setName ?? id
            guard search.isEmpty || name.localizedCaseInsensitiveContains(search) else { return nil }
            let count = catalog.extraCardCounts[id]
            return SetSummary(id: id, name: name, cardCount: count.map { .init(official: $0, total: $0) })
        }
        .sorted { $0.name < $1.name }
    }

    private func loadExtraCounts(_ sets: [SetSummary]) async {
        for set in sets { await catalog.loadExtraCount(setID: set.id, cardTrader: settings.cardTraderCatalog) }
    }

    private var ownedBySet: [String: [OwnedCard]] {
        let cards = language.map { language in owned.filter { language.matches($0.cardLanguage) } } ?? owned
        return Dictionary(grouping: cards, by: \.setID)
    }

    private func visibleSets(_ group: SeriesGroup, bySet: [String: [OwnedCard]]) -> [SetSummary] {
        group.sets.filter { set in
            (!onlyStarted || bySet[set.id] != nil)
                && (search.isEmpty || set.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        if embedded { rows } else { page }
    }

    /// Righe della lista della Collezione: copertine delle serie (o set trovati con la ricerca).
    @ViewBuilder
    private var rows: some View {
        let bySet = ownedBySet
        if languageSeries.isEmpty {
            Group {
                if let error = language.flatMap({ catalog.seriesErrors[$0] }) ?? (language == nil ? catalog.seriesError : nil) {
                    Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .modifier(TileRow())
        }
        let extras = extraSets(bySet: bySet)
        if !search.isEmpty {
            let found = languageSeries.flatMap { visibleSets($0, bySet: bySet) } + extras
            let pairs = stride(from: 0, to: found.count, by: 2).map { Array(found[$0..<min($0 + 2, found.count)]) }
            ForEach(pairs, id: \.first!.id) { pair in
                HStack(spacing: 12) {
                    ForEach(pair) { set in
                        let cards = bySet[set.id] ?? []
                        Button { onOpenSet(set) } label: {
                            SetProgressTile(summary: set, ownedCount: Set(cards.map(\.cardID)).count,
                                            value: cards.reduce(0) { $0 + $1.totalValue }, width: nil)
                        }
                        .buttonStyle(.borderless)
                        .tint(.primary)
                    }
                    if pair.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                }
                .modifier(TileRow())
            }
        } else {
            if !extras.isEmpty {
                Button { onOpenSeries(SeriesRoute(id: SeriesRoute.extraID, name: "Altri set", onlyStarted: onlyStarted, language: language?.rawValue)) } label: {
                    SeriesTile(name: "Altri set", subtitle: "Promo e set fuori elenco",
                               logo: nil, started: extras.count, total: extras.count,
                               value: extras.reduce(0) { $0 + (bySet[$1.id] ?? []).reduce(0) { $0 + $1.totalValue } })
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .modifier(TileRow())
                .task(id: extras.map(\.id)) { await loadExtraCounts(extras) }
            }
            ForEach(languageSeries) { group in
                let started = group.sets.filter { bySet[$0.id] != nil }
                if !onlyStarted || !started.isEmpty {
                    Button { onOpenSeries(SeriesRoute(id: group.id, name: group.name, onlyStarted: onlyStarted, language: language?.rawValue)) } label: {
                        SeriesTile(name: group.name, subtitle: nil, logo: Self.seriesLogo(group), fallbackEmoji: language?.flag,
                                   started: started.count, total: group.sets.count,
                                   value: started.reduce(0) { $0 + (bySet[$1.id] ?? []).reduce(0) { $0 + $1.totalValue } })
                    }
                    .buttonStyle(.borderless)
                    .tint(.primary)
                    .modifier(TileRow())
                }
            }
        }
    }

    private var page: some View {
        let bySet = ownedBySet
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14, pinnedViews: []) {
                header

                if catalog.series.isEmpty {
                    if let error = catalog.seriesError {
                        Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                    }
                }

                let extras = extraSets(bySet: bySet)
                if !search.isEmpty {
                    // Ricerca: i set trovati di tutte le serie, direttamente.
                    let found = catalog.series.flatMap { visibleSets($0, bySet: bySet) } + extras
                    setGrid(found, bySet: bySet)
                } else {
                    // Una "copertina" per ogni serie (Megaevoluzione, Scarlatto e Violetto...): dentro le sue espansioni.
                    if !extras.isEmpty {
                        NavigationLink(value: SeriesRoute(id: SeriesRoute.extraID, name: "Altri set", onlyStarted: onlyStarted)) {
                            SeriesTile(name: "Altri set", subtitle: "Cinesi, giapponesi e promo",
                                       logo: nil, started: extras.count, total: extras.count,
                                       value: extras.reduce(0) { $0 + (bySet[$1.id] ?? []).reduce(0) { $0 + $1.totalValue } })
                        }
                        .buttonStyle(.plain)
                        .task(id: extras.map(\.id)) { await loadExtraCounts(extras) }
                    }
                    ForEach(catalog.series) { group in
                        let started = group.sets.filter { bySet[$0.id] != nil }
                        if !onlyStarted || !started.isEmpty {
                            NavigationLink(value: SeriesRoute(id: group.id, name: group.name, onlyStarted: onlyStarted)) {
                                SeriesTile(name: group.name, subtitle: nil, logo: Self.seriesLogo(group),
                                           started: started.count, total: group.sets.count,
                                           value: started.reduce(0) { $0 + (bySet[$1.id] ?? []).reduce(0) { $0 + $1.totalValue } })
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            // Margine in alto ridotto: il selettore resta nella stessa posizione che ha in Carte e Sigillati.
            .padding(.horizontal)
            .padding(.top, 5)
            .padding(.bottom)
        }
        .background(Color(.systemGroupedBackground))
        .task(id: settings.catalogLanguage) { await catalog.loadSeries(language: settings.catalogLanguage) }
        .refreshable { await catalog.loadSeries(language: settings.catalogLanguage, force: true) }
    }

    /// Logo ufficiale della serie: quello del set che porta il suo nome (es. "Scarlatto e Violetto"), altrimenti il primo.
    static func seriesLogo(_ group: SeriesGroup) -> URL? {
        let normalized = group.name.lowercased()
        return group.sets.first { $0.name.lowercased() == normalized }?.logoURL
            ?? group.logoURL
            ?? group.sets.last { $0.logoURL != nil }?.logoURL
    }

    private func setGrid(_ sets: [SetSummary], bySet: [String: [OwnedCard]]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(sets) { set in
                let cards = bySet[set.id] ?? []
                NavigationLink(value: set) {
                    SetProgressTile(summary: set, ownedCount: Set(cards.map(\.cardID)).count,
                                    value: cards.reduce(0) { $0 + $1.totalValue }, width: nil)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Set cinesi, giapponesi o presenti solo su CardTrader che hai in collezione.
    private func extraSection(_ sets: [SetSummary], bySet: [String: [OwnedCard]]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Altri set (cinesi, giapponesi, promo)").font(.title3.bold())
                Text("\(sets.count)")
                    .font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.accentSoft, in: Capsule())
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(sets) { set in
                    let cards = bySet[set.id] ?? []
                    NavigationLink(value: set) {
                        SetProgressTile(summary: set, ownedCount: Set(cards.map(\.cardID)).count,
                                        value: cards.reduce(0) { $0 + $1.totalValue }, width: nil)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func seriesSection(_ group: SeriesGroup, sets: [SetSummary], bySet: [String: [OwnedCard]]) -> some View {
        let isOpen = !collapsed.contains(group.id) || !search.isEmpty
        let started = group.sets.filter { bySet[$0.id] != nil }.count
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.snappy) {
                    if collapsed.contains(group.id) { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(group.name).font(.title3.bold())
                    if started > 0 {
                        Text("\(started)/\(group.sets.count)")
                            .font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Theme.accentSoft, in: Capsule())
                    } else {
                        Text("\(group.sets.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isOpen {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(sets) { set in
                        let cards = bySet[set.id] ?? []
                        NavigationLink(value: set) {
                            SetProgressTile(summary: set, ownedCount: Set(cards.map(\.cardID)).count,
                                            value: cards.reduce(0) { $0 + $1.totalValue }, width: nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Tutte le carte di un set: quelle possedute a colori, quelle mancanti sbiadite.
struct SetDetailView: View {
    let summary: SetSummary
    @Environment(AppSettings.self) private var settings
    @Query private var allCards: [OwnedCard]

    @State private var details: SetDetails?
    /// Set fuori dal catalogo principale (giapponese, cinese, solo CardTrader): carte già pronte.
    @State private var externalCards: [CardSummary]?
    /// Carte che il catalogo principale non ha per questo set (es. promo nuove): da CardTrader.
    @State private var extraCards: [CardSummary] = []

    /// Carte del set + quelle mancanti nel catalogo + quelle che possiedi ma che nessun catalogo elenca.
    /// Foto CardTrader per le carte che nel catalogo principale non hanno l'anteprima (id carta → immagine).
    @State private var imageOverrides: [String: String] = [:]

    private func allSummaries(_ details: SetDetails) -> [CardSummary] {
        var cards = (details.summaries + extraCards).map { card -> CardSummary in
            guard let image = imageOverrides[card.id] else { return card }
            var fixed = card
            fixed.imageBase = nil
            fixed.externalImage = image
            return fixed
        }
        let ids = Set(cards.map(\.id))
        let ownedHere = allCards.filter { !$0.isWishlist && $0.setID == summary.id && !ids.contains($0.cardID) }
        var seen = Set<String>()
        cards += ownedHere.filter { seen.insert($0.cardID).inserted }.map { card in
            CardSummary(id: card.cardID, localId: card.localId, name: card.name, imageBase: card.imageBase,
                        externalImage: card.fallbackImageURL, origin: card.cardID.hasPrefix("ct-") ? "cardtrader" : nil)
        }
        return cards.sorted { a, b in
            let na = Int(a.localId.filter(\.isNumber)) ?? Int.max, nb = Int(b.localId.filter(\.isNumber)) ?? Int.max
            return na == nb ? a.localId < b.localId : na < nb
        }
    }
    @State private var error: String?
    /// Di default solo le carte possedute; "Tutte" e "Mancanti" si scelgono a mano.
    @State private var filter = Filter.owned
    @State private var selected: CardSummary?
    /// Ordine delle carte del set (si riparte sempre da "Numero ↑").
    @State private var order: CollectionOrder = .numberAscending
    /// Carta posseduta aperta: stessa scheda della Home (prezzo, grafico, link…).
    @State private var openedCard: OwnedCard?
    @Environment(\.openOwnedCard) private var openOwnedCard

    /// Carta posseduta → la sua scheda; carta mancante → schermata per aggiungerla.
    private func open(_ card: CardSummary) {
        let copies = allCards.filter { !$0.isWishlist && $0.cardID == card.id && $0.setID == summary.id }
        if let best = copies.max(by: { $0.totalValue < $1.totalValue }) {
            if let openOwnedCard { openOwnedCard(best) } else { openedCard = best }
        } else {
            selected = card
        }
    }


    enum Filter: String, CaseIterable, Identifiable {
        case all = "Tutte", owned = "Possedute", missing = "Mancanti"
        var id: String { rawValue }
    }

    private var ownedIDs: Set<String> {
        Set(allCards.filter { !$0.isWishlist && $0.setID == summary.id }.map(\.cardID))
    }

    private var setValue: Double {
        allCards.filter { !$0.isWishlist && $0.setID == summary.id }.reduce(0) { $0 + $1.totalValue }
    }

    var body: some View {
        ScrollView {
            if let details {
                VStack(spacing: 16) {
                    SetLogo(url: details.logoURL, setID: details.id, large: true)
                        .frame(height: 70)
                    HStack(spacing: 8) {
                        StatTile(title: "Possedute", value: "\(ownedIDs.count)/\(max(details.cardCount?.official ?? 0, allSummaries(details).count))")
                        StatTile(title: "Valore", value: settings.money(setValue))
                        StatTile(title: "Uscita", value: details.releaseDate ?? "—")
                    }
                    HStack(spacing: 8) {
                        PillPicker(selection: $filter, options: Filter.allCases.map { ($0, $0.rawValue) })
                        OrderMenu(order: $order)
                    }

                    CardGrid(cards: filtered(allSummaries(details)), ownedIDs: ownedIDs, dimMissing: true) { open($0) }
                }
                .padding()
            } else if let externalCards {
                VStack(spacing: 16) {
                    HStack(spacing: 8) {
                        StatTile(title: "Possedute", value: "\(ownedIDs.count)/\(externalCards.count)")
                        StatTile(title: "Valore", value: settings.money(setValue))
                    }
                    HStack(spacing: 8) {
                        PillPicker(selection: $filter, options: Filter.allCases.map { ($0, $0.rawValue) })
                        OrderMenu(order: $order)
                    }
                    CardGrid(cards: filtered(externalCards), ownedIDs: ownedIDs, dimMissing: true) { open($0) }
                }
                .padding()
            } else if let error {
                ContentUnavailableView("Errore", systemImage: "wifi.exclamationmark", description: Text(error))
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(summary.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $selected) { card in
            NavigationStack { AddCardView(cardID: card.id, presetLanguage: presetLanguage(for: card)) }
        }
        .navigationDestination(item: $openedCard) { CardDetailView(card: $0) }
    }

    private func filtered(_ cards: [CardSummary]) -> [CardSummary] {
        let visible = switch filter {
        case .all: cards
        case .owned: cards.filter { ownedIDs.contains($0.id) }
        case .missing: cards.filter { !ownedIDs.contains($0.id) }
        }
        // Ordine scelto nella Collezione: numero o prezzo (le carte mancanti non hanno prezzo: vanno in fondo).
        var prices: [String: Double] = [:]
        if !order.isNumber {
            for card in allCards where !card.isWishlist && card.setID == summary.id {
                if let value = card.currentValue { prices[card.cardID] = max(prices[card.cardID] ?? 0, value) }
            }
        }
        return visible.sorted { a, b in
            if order.isNumber {
                // Ordine ufficiale: il set principale (001, 002… comprese ex e rare, poi Mew R, G, B), le ristampe
                // della Classic Collection nel loro ordine (CC1–CC30) e infine le energie base senza numero.
                let ga = Self.orderGroup(a), gb = Self.orderGroup(b)
                if ga.group != gb.group { return order.ascending ? ga.group < gb.group : ga.group > gb.group }
                if ga.group != 0, ga.index != gb.index { return order.ascending ? ga.index < gb.index : ga.index > gb.index }
            }
            return order.areInOrder(numberA: a.displayNumber, priceA: prices[a.id], numberB: b.displayNumber, priceB: prices[b.id])
        }
    }

    private func load() async {
        guard details == nil, externalCards == nil else { return }
        // L'errore si mostra solo se il set non si trova in nessun catalogo: i set giapponesi, cinesi e promo
        // non sono in quello internazionale, e prima la pagina mostrava "Errore" per un attimo.
        var firstError: String?
        do {
            let loaded = try await TCGdexClient().set(id: summary.id, language: settings.catalogLanguage)
            details = loaded
            // Stessa sigla su CardTrader (es. "mep"): aggiungi le carte che il catalogo principale non ha ancora.
            let ctCode = Self.cardTraderCodes[summary.id] ?? summary.id
            if let ctCatalog = settings.cardTraderCatalog, let expansion = await ctCatalog.expansion(code: ctCode) {
                let numbers = Set(loaded.cards.map { CardTraderClient.trimNumber($0.localId) })
                let hasClassic = ClassicCollections.subset(forParentID: summary.id) != nil
                imageOverrides = Self.missingImages(in: loaded, cardTrader: expansion.cards)
                extraCards = expansion.cards.compactMap { hit -> CardSummary? in
                    let number = hit.entry.number.trimmingCharacters(in: .whitespaces)
                    // Energie base del set (senza numero, es. quelle olografiche del 30° Anniversario).
                    if number.isEmpty {
                        guard let energy = Self.energyName(hit.entry.name, language: settings.catalogLanguage.rawValue) else { return nil }
                        return CardSummary(id: "ct-\(hit.entry.id)", localId: "", name: energy, imageBase: nil,
                                           externalImage: hit.entry.image, origin: "cardtrader", setLabel: hit.expansionName)
                    }
                    // Ristampe Classic Collection ("BS 4", "TM 94"): ci sono già, con il loro ordine ufficiale.
                    if hasClassic && number.contains(" ") { return nil }
                    let digits = String(number.split(separator: "/").first ?? "").filter(\.isNumber)
                    guard !digits.isEmpty, !numbers.contains(CardTraderClient.trimNumber(digits)) else { return nil }
                    return CardSummary(id: "ct-\(hit.entry.id)", localId: hit.entry.number, name: hit.entry.name, imageBase: nil,
                                       externalImage: hit.entry.image, origin: "cardtrader", setLabel: hit.expansionName)
                }
            }
            return
        } catch {
            firstError = error.localizedDescription
        }
        // Set giapponese o cinese tradizionale.
        // Il catalogo TCGdex di questi set è spesso senza foto o vuoto: completato con CardTrader.
        if let (asian, origin) = try? await TCGdexClient().asianSet(id: summary.id) {
            let base = asian.cards.map {
                CardSummary(id: $0.id, localId: $0.localId, name: $0.name, imageBase: $0.image, origin: origin)
            }
            externalCards = await AsianCatalog.completeSet(base, setID: asian.id, origin: origin,
                                                           cardTrader: settings.cardTraderCatalog)
            return
        }
        // Set presente solo su CardTrader (es. cinese semplificato "CSV7: Blade Awakening").
        if let ctCatalog = settings.cardTraderCatalog, let expansion = await ctCatalog.expansion(code: summary.id) {
            externalCards = expansion.cards.map { hit in
                CardSummary(id: "ct-\(hit.entry.id)", localId: hit.entry.number, name: hit.entry.name, imageBase: nil,
                            externalImage: hit.entry.image, origin: "cardtrader", setLabel: hit.expansionName)
            }
            return
        }
        error = firstError ?? "Set non trovato."
    }

    /// Carte del catalogo principale senza anteprima, abbinate alla stessa carta su CardTrader:
    /// - ristampe Classic Collection (nessuna foto su TCGdex): stesso numero stampato ("94/102" ↔ "TM 94") e nome;
    /// - carte con sola lettera (Mew R, G, B): la miniatura TCGdex non esiste, si usa quella CardTrader.
    static func missingImages(in details: SetDetails, cardTrader: [CardTraderCatalog.Hit]) -> [String: String] {
        let normalize: (String) -> String = { $0.lowercased().folding(options: .diacriticInsensitive, locale: nil).filter { $0.isLetter } }
        var result: [String: String] = [:]
        for card in details.cards {
            let classic = ClassicCollections.printedNumber(forCardID: card.id)
            let letterOnly = !card.localId.isEmpty && card.localId.allSatisfy(\.isLetter)
            guard card.image == nil || classic != nil || letterOnly else { continue }
            let match: CardTraderCatalog.Hit?
            if let classic {
                let digits = String(classic.split(separator: "/").first ?? "")
                let name = normalize(card.name)
                let candidates = cardTrader.filter { hit in
                    let number = hit.entry.number
                    return number.contains(" ") && String(number.split(separator: " ").last ?? "") == digits
                }
                // Un solo candidato con quel numero: è lui. Più di uno (es. tre carte "106"): decide il nome.
                match = candidates.count == 1 ? candidates[0] : candidates.first { hit in
                    let other = normalize(hit.entry.name)
                    return !other.isEmpty && (name.contains(other.prefix(6)) || other.contains(name.prefix(6)))
                }
            } else if letterOnly {
                match = cardTrader.first { $0.entry.number.trimmingCharacters(in: .whitespaces).uppercased() == card.localId.uppercased() }
            } else {
                match = cardTrader.first { CardTraderCatalog.numberKey($0.entry.number) == CardTraderCatalog.numberKey(card.localId) }
            }
            if let image = match?.entry.image { result[card.id] = image }
        }
        return result
    }

    /// Gruppo nell'ordine per numero: 0 set principale, 1 Classic Collection, 2 energie base.
    static func orderGroup(_ card: CardSummary) -> (group: Int, index: Int) {
        if let classic = ClassicCollections.classicIndex(forCardID: card.id) { return (1, classic) }
        if let energy = energyIndex(card) { return (2, energy) }
        return (0, 0)
    }

    /// Sigla CardTrader dei set internazionali che lì ne hanno una diversa.
    static let cardTraderCodes: [String: String] = ["30th": "30c"]

    /// Ordine ufficiale dei tipi di Energia base.
    static let energyTypes = ["Grass", "Fire", "Water", "Lightning", "Psychic", "Fighting", "Darkness", "Metal"]
    private static let italianEnergy = ["Grass": "Erba", "Fire": "Fuoco", "Water": "Acqua", "Lightning": "Lampo",
                                        "Psychic": "Psico", "Fighting": "Lotta", "Darkness": "Oscurità", "Metal": "Metallo"]

    /// "Basic Grass Energy" → "Energia Erba base" (in italiano), nil se non è un'energia base.
    static func energyName(_ name: String, language: String) -> String? {
        guard name.localizedCaseInsensitiveContains("energy"),
              let type = energyTypes.first(where: { name.localizedCaseInsensitiveContains($0) }) else { return nil }
        return language == "it" ? "Energia \(italianEnergy[type] ?? type) base" : "Basic \(type) Energy"
    }

    /// Posizione di un'energia base (Erba, Fuoco, Acqua…), nil se non è un'energia.
    static func energyIndex(_ card: CardSummary) -> Int? {
        guard card.localId.isEmpty else { return nil }
        return energyTypes.firstIndex { type in
            card.name.localizedCaseInsensitiveContains(type) || card.name.contains(italianEnergy[type] ?? type)
        } ?? energyTypes.count
    }

    /// Lingua proposta aggiungendo una carta: quella delle carte di questo set già in collezione.
    private func presetLanguage(for card: CardSummary) -> String? {
        let languages = allCards.filter { $0.setID == summary.id }.map(\.cardLanguage)
        if let common = Dictionary(languages.map { ($0, 1) }, uniquingKeysWith: +).max(by: { $0.value < $1.value })?.key,
           externalCards != nil {
            return common
        }
        return card.origin == "ja" ? "ja" : nil
    }
}

/// Logo del set. Se TCGdex non ce l'ha, cerca un'immagine alternativa (logo da archivio pubblico
/// o foto della busta su CardTrader); altrimenti mostra un'etichetta con la sigla del set (es. "30TH").
struct SetLogo: View {
    var url: URL?
    var setID: String
    var large = false

    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @State private var fallback: URL?

    var body: some View {
        if let bundled = SetArtwork.bundledLogo(for: setID) {
            Image(uiImage: bundled).resizable().scaledToFit()
        } else if let shown = url ?? fallback {
            AsyncImage(url: shown) { phase in
                switch phase {
                case let .success(image): image.resizable().scaledToFit()
                case .failure: badge
                default: ProgressView().controlSize(.small)
                }
            }
        } else {
            badge.task(id: setID) {
                guard url == nil else { return }
                fallback = await SetArtwork.shared.artwork(for: setID, catalog: catalog, settings: settings)
            }
        }
    }

    private var badge: some View {
        Text(setID.uppercased())
            .font(large ? .title2.weight(.heavy) : .caption.weight(.heavy))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 18 : 6)
            .padding(.vertical, large ? 10 : 4)
            .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: large ? 12 : 6, style: .continuous))
    }
}

/// Immagini sostitutive per i set senza logo su TCGdex, salvate sul telefono una volta trovate.
@MainActor
final class SetArtwork {
    static let shared = SetArtwork()

    private let defaultsKey = "setArtwork.v2"
    private var found: [String: String]
    private var missing: Set<String> = []
    private var running: [String: Task<URL?, Never>] = [:]

    private init() {
        found = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    /// Loghi originali (italiani) inclusi nell'app per i set che su TCGdex non hanno immagine.
    static func bundledLogo(for setID: String) -> UIImage? {
        let id = parentForLogo[setID] ?? setID
        // I punti nel nome file confondono iOS ("sm3.5"): nei file sono trattini bassi.
        return UIImage(named: "setlogo_\(id.replacingOccurrences(of: ".", with: "_"))")
    }

    /// Sotto-collezioni senza logo proprio: usano quello del set principale.
    static let parentForLogo: [String: String] = [
        "30th-c": "30th", "sma": "sma", "swsh4.5sv": "swsh4.5", "cel25cc": "cel25", "swsh9tg": "swsh9",
        "swsh10tg": "swsh10", "swsh11tg": "swsh11", "swsh12tg": "swsh12", "rc": "bw11", "sve": "sv01", "mee": "me01",
    ]

    func artwork(for setID: String, catalog: CatalogStore, settings: AppSettings) async -> URL? {
        if let cached = found[setID] { return URL(string: cached) }
        if missing.contains(setID) { return nil }
        if let task = running[setID] { return await task.value }
        let parent = Self.parentForLogo[setID]
        let parentLogo = parent.flatMap { catalog.set(id: $0)?.logoURL }
        let isEnglishCatalogSet = catalog.set(id: setID) != nil
        let task = Task { () -> URL? in
            // 1. Logo del set principale (es. Galleria Allenatori → Astri Lucenti).
            if let parentLogo { return parentLogo }
            // 2. Logo originale dall'archivio pubblico pokemontcg.io (set internazionali più vecchi).
            if isEnglishCatalogSet {
                for candidate in Self.pokemonTCGIDs(for: setID) {
                    let url = URL(string: "https://images.pokemontcg.io/\(candidate)/logo.png")!
                    if await Self.exists(url) { return url }
                }
            }
            return nil
        }
        running[setID] = task
        let result = await task.value
        running[setID] = nil
        if let result {
            found[setID] = result.absoluteString
            UserDefaults.standard.set(found, forKey: defaultsKey)
        } else {
            missing.insert(setID)
        }
        return result
    }

    /// "sv05" → "sv5", "sm3.5" → "sm35", "swsh12.5gg" → "swsh12pt5gg".
    nonisolated static func pokemonTCGIDs(for setID: String) -> [String] {
        let id = setID.lowercased()
        let noZeros = id.replacingOccurrences(of: #"(?<=[a-z])0+(?=\d)"#, with: "", options: .regularExpression)
        var result = [noZeros]
        if noZeros.contains(".") {
            result.append(noZeros.replacingOccurrences(of: ".", with: "pt"))
            result.append(noZeros.replacingOccurrences(of: ".", with: ""))
        }
        if noZeros != id { result.append(id) }
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    nonisolated static func exists(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

}

// MARK: - Serie

/// Destinazione: le espansioni di una serie ("_extra" = set fuori catalogo).
/// Apre la scheda di una carta posseduta nella pila di navigazione della scheda (Home o Collezione).
private struct OpenOwnedCardKey: EnvironmentKey {
    static let defaultValue: ((OwnedCard) -> Void)? = nil
}

extension EnvironmentValues {
    var openOwnedCard: ((OwnedCard) -> Void)? {
        get { self[OpenOwnedCardKey.self] }
        set { self[OpenOwnedCardKey.self] = newValue }
    }
}

/// Riga della lista senza sfondo né separatori: la copertina disegna il proprio riquadro.
private struct TileRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct SeriesRoute: Hashable {
    static let extraID = "_extra"
    var id: String
    var name: String
    var onlyStarted: Bool
    /// Lingua dell'elenco (CatalogStore.SetLanguage); nil = catalogo principale.
    var language: String? = nil
}

/// Copertina di una serie: logo ufficiale grande, set iniziati e valore posseduto.
struct SeriesTile: View {
    var name: String
    var subtitle: String?
    var logo: URL?
    /// Senza logo: bandiera della lingua al posto del globo.
    var fallbackEmoji: String? = nil
    var started: Int
    var total: Int
    var value: Double
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let logo {
                    AsyncImage(url: logo) { phase in
                        if case let .success(image) = phase {
                            image.resizable().scaledToFit()
                        } else {
                            ProgressView()
                        }
                    }
                } else if let fallbackEmoji {
                    Text(fallbackEmoji).font(.system(size: 54))
                } else {
                    Image(systemName: "globe.asia.australia.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.heroGradient)
                }
            }
            .frame(height: 86)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline)
                    Text(subtitle ?? "\(started)/\(total) set iniziati")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if started > 0 {
                    Text(settings.money(value)).font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Le espansioni di una serie, con anello di completamento e valore.
struct SeriesSetsView: View {
    let route: SeriesRoute
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Query(filter: #Predicate<OwnedCard> { !$0.isWishlist }) private var owned: [OwnedCard]
    private var language: CatalogStore.SetLanguage? { route.language.flatMap(CatalogStore.SetLanguage.init(rawValue:)) }
    private var languageSeries: [SeriesGroup] { language.map(catalog.series(for:)) ?? catalog.series }
    private var bySet: [String: [OwnedCard]] {
        let cards = language.map { language in owned.filter { language.matches($0.cardLanguage) } } ?? owned
        return Dictionary(grouping: cards, by: \.setID)
    }

    private var sets: [SetSummary] {
        let bySet = bySet
        if route.id == SeriesRoute.extraID {
            let known = Set(languageSeries.flatMap(\.sets).map(\.id))
            return bySet.compactMap { id, cards -> SetSummary? in
                guard !id.isEmpty, !known.contains(id) else { return nil }
                return SetSummary(id: id, name: cards.first?.setName ?? id,
                                  cardCount: catalog.extraCardCounts[id].map { .init(official: $0, total: $0) })
            }
            .sorted { $0.name < $1.name }
        }
        let all = languageSeries.first { $0.id == route.id }?.sets ?? []
        return route.onlyStarted ? all.filter { bySet[$0.id] != nil } : all
    }

    var body: some View {
        let bySet = bySet
        ScrollView {
            VStack(spacing: 16) {
                if let group = languageSeries.first(where: { $0.id == route.id }), let logo = SetsView.seriesLogo(group) {
                    AsyncImage(url: logo) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                        .frame(height: 80)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(sets) { set in
                        let cards = bySet[set.id] ?? []
                        NavigationLink(value: set) {
                            SetProgressTile(summary: set, ownedCount: Set(cards.map(\.cardID)).count,
                                            value: cards.reduce(0) { $0 + $1.totalValue }, width: nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(route.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard route.id == SeriesRoute.extraID else { return }
            for set in sets { await catalog.loadExtraCount(setID: set.id, cardTrader: settings.cardTraderCatalog) }
        }
    }
}
