import CardPriceKit
import SwiftData
import SwiftUI

/// Cerca una carta per nome (anche "Pikachu 025/165") o scansionala.
struct SearchView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Query private var owned: [OwnedCard]

    @State private var query = ""
    @State private var results: [CardSummary] = []
    @State private var japanese: [CardSummary] = []
    @State private var fromCardTrader: [CardSummary] = []
    @State private var isSearching = false
    @State private var isSearchingCardTrader = false
    @State private var searchedCardTrader = false
    @State private var error: String?
    @State private var showScanner = false
    @State private var selected: CardSummary?
    /// Lingua letta dallo scanner sulla carta scelta.
    @State private var scannedLanguage: String?
    /// Il numero cercato non corrisponde a nessuna carta: mostriamo tutte quelle con quel nome.
    @State private var numberNotFound: String?
    /// Avanzamento del download del catalogo completo CardTrader (nil = già completo o non disponibile).
    @State private var catalogProgress: CardTraderCatalog.Progress?

    private var nothingFound: Bool { results.isEmpty && japanese.isEmpty && fromCardTrader.isEmpty }

    enum AddKind: Hashable { case cards, sealed }
    @State private var addKind: AddKind = .cards
    @State private var sealedResults: [CardTraderCatalog.Hit] = []
    @State private var selectedSealed: CardTraderCatalog.Hit?

    var body: some View {
        NavigationStack {
            ScrollView {
                PillPicker(selection: $addKind, options: [(.cards, "Carte"), (.sealed, "Sigillati")])
                    .padding(.horizontal)
                    .padding(.top, 8)
                if addKind == .sealed {
                    sealedContent
                } else if nothingFound && !isSearchingCardTrader {
                    placeholder.padding(.top, 60)
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        if numberNotFound != nil {
                            // Il numero non c'è nel catalogo principale: prima le carte che corrispondono davvero.
                            resultSection("Carte giapponesi 🇯🇵", icon: nil, cards: japanese)
                            resultSection("Promo e altre versioni", icon: "sparkles", cards: fromCardTrader)
                            cardTraderFooter
                            if let numberNotFound, !results.isEmpty {
                                Label("Nel catalogo principale non c'è nessuna carta con numero \(numberNotFound): qui sotto trovi tutte quelle con questo nome.",
                                      systemImage: "info.circle")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            resultSection("Tutte le carte con questo nome", icon: "globe.europe.africa.fill", cards: results)
                        } else {
                            resultSection("Carte internazionali", icon: "globe.europe.africa.fill", cards: results)
                            resultSection("Carte giapponesi 🇯🇵", icon: nil, cards: japanese)
                            resultSection("Promo e altre versioni", icon: "sparkles", cards: fromCardTrader)
                            cardTraderFooter
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle(addKind == .sealed ? "Aggiungi sigillato" : "Aggiungi carta")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: addKind == .sealed ? "Es. ETB Dominio Delta, busta 151" : "Nome, es. Charizard 4/102")
            .autocorrectionDisabled()
            .task(id: "\(addKind)|\(query)") {
                if addKind == .sealed { await searchSealed() } else { await search() }
            }
            .sheet(item: $selectedSealed) { product in
                NavigationStack { SealedEditor(presetProduct: product) }
            }
            .task { await catalog.loadSpecies() }
            .task { await watchCatalogDownload() }
            .sheet(isPresented: $showScanner) {
                ScannerView(onDetected: { detected in
                    showScanner = false
                    query = detected
                }, onSelect: { card, language in
                    showScanner = false
                    scannedLanguage = language
                    // Apri la carta dopo la chiusura dello scanner.
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        selected = card
                    }
                })
            }
            .sheet(item: $selected) { card in
                NavigationStack { AddCardView(cardID: card.id, presetLanguage: scannedLanguage ?? (card.origin == "ja" ? "ja" : nil)) }
            }
        }
    }

    @ViewBuilder
    private func resultSection(_ title: String, icon: String?, cards: [CardSummary]) -> some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    if let icon { Image(systemName: icon).foregroundStyle(Theme.accent) }
                    Text(title).font(.headline)
                    Text("\(cards.count)").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                }
                CardGrid(cards: cards, ownedIDs: Set(owned.map(\.cardID))) { scannedLanguage = nil; selected = $0 }
            }
        }
    }

    /// Ricerca su CardTrader: automatica se col numero non si trova nulla, altrimenti su richiesta.
    @ViewBuilder
    private var cardTraderFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isSearchingCardTrader {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Cerco tra promo e altre versioni…").font(.footnote).foregroundStyle(.secondary)
                }
            } else if settings.hasCardTrader && !searchedCardTrader && query.count >= 2 {
                Button {
                    Task { await searchCardTrader() }
                } label: {
                    Label("Non la trovi? Cerca tra promo e altre versioni", systemImage: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                }
            } else if searchedCardTrader && fromCardTrader.isEmpty {
                Text("Nessun'altra versione trovata.").font(.footnote).foregroundStyle(.secondary)
            }
            if let catalogProgress, !catalogProgress.isComplete, catalogProgress.total > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: catalogProgress.fraction)
                    Text("Sto preparando il catalogo completo (\(Int(catalogProgress.fraction * 100))%): per ora la ricerca copre solo una parte dei set. Serve solo la prima volta, tieni l'app aperta.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Sigillati

    @ViewBuilder
    private var sealedContent: some View {
        if query.trimmingCharacters(in: .whitespaces).count < 2 {
            ContentUnavailableView("Cerca un prodotto sigillato", systemImage: "shippingbox",
                                   description: Text("Scrivi il tipo di prodotto e l'espansione, ad esempio \"ETB Dominio Delta\", \"busta 151\" o \"booster box Evoluzioni Prismatiche\"."))
                .padding(.top, 40)
        } else if sealedResults.isEmpty {
            VStack(spacing: 12) {
                ContentUnavailableView.search(text: query)
                cardTraderFooter.padding(.horizontal)
            }
            .padding(.top, 20)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(sealedResults) { product in
                    Button { selectedSealed = product } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            CutoutImage(url: product.entry.image.flatMap(URL.init(string:)), padding: 6) {
                                RoundedRectangle(cornerRadius: 12).fill(.quaternary)
                            }
                            .frame(height: 130)
                            .frame(maxWidth: .infinity)
                            Text(product.entry.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(product.expansionName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }

    private func searchSealed() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { sealedResults = []; return }
        try? await Task.sleep(for: .milliseconds(300))   // attesa mentre si scrive
        guard !Task.isCancelled, let ctCatalog = settings.cardTraderCatalog else { return }
        let words = await catalog.sealedSearchWords(for: text)
        let found = await ctCatalog.searchSealed(words: words)
        guard !Task.isCancelled else { return }
        sealedResults = found
    }

    @ViewBuilder
    private var placeholder: some View {
        if isSearching {
            ProgressView()
        } else if let error {
            ContentUnavailableView("Errore", systemImage: "wifi.exclamationmark", description: Text(error))
        } else if query.count >= 2 {
            VStack(spacing: 16) {
                ContentUnavailableView.search(text: query)
                cardTraderFooter.padding(.horizontal)
            }
        } else {
            Button { showScanner = true } label: {
                Label("Scansiona carta", systemImage: "camera.viewfinder")
                    .font(.title3.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 18))
            .tint(Theme.accent)
            .padding(.horizontal, 32)
        }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else {
            results = []; japanese = []; fromCardTrader = []; numberNotFound = nil; searchedCardTrader = false
            return
        }
        try? await Task.sleep(for: .milliseconds(350)) // debounce
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        fromCardTrader = []
        searchedCardTrader = false
        let (name, number) = TCGdexClient.parseQuery(text)
        do {
            let client = TCGdexClient()
            async let japaneseResults = japaneseCards(name: name, number: number)
            var found = try await client.smartSearch(text, language: settings.catalogLanguage)
            numberNotFound = nil
            if found.isEmpty, let number {
                found = try await client.search(name: name, language: settings.catalogLanguage, limit: nil)
                if !found.isEmpty { numberNotFound = number }
            }
            let ja = await japaneseResults
            guard !Task.isCancelled else { return }
            results = found
            japanese = ja
            error = nil
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            self.error = error.localizedDescription
        }
        // Nessuna carta corrispondente (col numero indicato o proprio nessun risultato): cerca subito su CardTrader.
        let noExactMatch = number != nil ? (numberNotFound != nil || results.isEmpty) && japanese.isEmpty
                                         : results.isEmpty && japanese.isEmpty
        // Senza numero la ricerca automatica si fa solo col catalogo già scaricato (istantanea).
        let canAutoSearch = number != nil ? true : await (settings.cardTraderCatalog?.hasData ?? false)
        if noExactMatch, canAutoSearch, settings.hasCardTrader, !Task.isCancelled {
            await searchCardTrader()
        }
    }

    /// Carte giapponesi: il nome italiano/inglese diventa numero di Pokédex (es. Charizard → 6).
    /// Al catalogo TCGdex (spesso senza foto e con set vuoti) si aggiungono foto e carte di CardTrader.
    private func japaneseCards(name: String, number: String?) async -> [CardSummary] {
        guard let match = speciesMatch(for: name) else { return [] }
        var cards = (try? await TCGdexClient().japaneseCards(dexID: match.id)) ?? []
        if let number {
            let target = CardTraderClient.trimNumber(number)
            cards = cards.filter { CardTraderClient.trimNumber($0.localId) == target }
        }
        // Nomi CardTrader in inglese: "Charizard ex" (anche se scritto in italiano, il nome del Pokémon è quello inglese).
        let english = ([match.englishName] + match.rest).joined(separator: " ")
        let ctCatalog = settings.cardTraderCatalog
        cards = await AsianCatalog.fillImages(cards, cardTrader: ctCatalog)
        // Con un suffisso (ex, V, GX…) teniamo solo le carte TCGdex che lo hanno, come per CardTrader.
        if !match.rest.isEmpty {
            let suffix = CardTraderClient.normalize(match.rest.joined())
            let filtered = cards.filter { CardTraderClient.normalize($0.name).contains(suffix) }
            if !filtered.isEmpty { cards = filtered }
        }
        cards += await AsianCatalog.missingJapanese(englishName: english, number: number, alreadyShown: cards,
                                                    cardTrader: ctCatalog)
        return cards
    }

    /// Pokémon cercato: numero di Pokédex, nome inglese e parole che seguono il nome (es. "ex", "VMAX").
    private func speciesMatch(for name: String) -> (id: Int, englishName: String, rest: [String])? {
        let normalize: (String) -> String = { $0.lowercased().filter(\.isLetter) }
        let words = name.split(separator: " ").map(String.init)
        // "Charizard VMAX" → prova "charizardvmax", poi "charizard"; "Mr. Mime" → "mrmime".
        for length in stride(from: min(3, words.count), through: 1, by: -1) {
            let candidate = normalize(words.prefix(length).joined())
            if let species = catalog.species.first(where: { normalize($0.name) == candidate }) {
                return (species.id, species.displayName, Array(words.dropFirst(length)))
            }
        }
        return nil
    }

    private func searchCardTrader() async {
        guard let client = settings.cardTraderClient else { return }
        let (name, number) = TCGdexClient.parseQuery(query.trimmingCharacters(in: .whitespaces))
        isSearchingCardTrader = true
        defer { isSearchingCardTrader = false; searchedCardTrader = true }
        // Catalogo completo salvato sul telefono: ricerca istantanea in tutti i set.
        if let ctCatalog = settings.cardTraderCatalog, await ctCatalog.hasData {
            let hits = await ctCatalog.search(name: name, number: number)
            let progress = await ctCatalog.currentProgress()
            // Catalogo ancora parziale e nessun risultato: prova anche la ricerca diretta nei set promo/recenti.
            if !hits.isEmpty || progress.isComplete || progress.total == 0 {
                fromCardTrader = hits.map { hit in
                    CardSummary(id: "ct-\(hit.entry.id)", localId: hit.entry.number, name: hit.entry.name, imageBase: nil,
                                externalImage: hit.entry.image, origin: "cardtrader", setLabel: hit.expansionName)
                }
                return
            }
        }
        let hits = (try? await client.searchCards(name: name, number: number)) ?? []
        guard !Task.isCancelled else { return }
        fromCardTrader = hits.map { hit in
            CardSummary(id: "ct-\(hit.blueprint.id)",
                        localId: hit.blueprint.fixed_properties?["collector_number"]?.stringValue ?? "",
                        name: hit.blueprint.name, imageBase: nil, externalImage: hit.blueprint.image_url,
                        origin: "cardtrader", setLabel: hit.expansionName)
        }
    }

    /// Aggiorna la barra di avanzamento del catalogo CardTrader mentre si scarica.
    private func watchCatalogDownload() async {
        guard let ctCatalog = settings.cardTraderCatalog else { return }
        while !Task.isCancelled {
            let progress = await ctCatalog.currentProgress()
            catalogProgress = progress
            if progress.isComplete { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

/// Griglia di carte stile "binder": le carte possedute hanno il segno di spunta,
/// con `dimMissing` quelle mancanti sono sbiadite.
struct CardGrid: View {
    var cards: [CardSummary]
    var ownedIDs: Set<String>
    var dimMissing = false
    var onSelect: (CardSummary) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 14) {
            ForEach(cards) { card in
                let isOwned = ownedIDs.contains(card.id)
                Button { onSelect(card) } label: {
                    VStack(spacing: 4) {
                        GridCardImage(card: card)
                            .opacity(dimMissing && !isOwned ? 0.35 : 1)
                            .saturation(dimMissing && !isOwned ? 0 : 1)
                            .overlay(alignment: .topLeading) {
                                if card.origin == "ja" {
                                    Text("🇯🇵").font(.caption).padding(3)
                                } else if card.origin == "zh-tw" {
                                    Text("🇹🇼").font(.caption).padding(3)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if isOwned {
                                    Image(systemName: "checkmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Theme.gain)
                                        .font(.title3)
                                        .padding(4)
                                }
                            }
                        Text(card.name).font(.caption.weight(.medium)).lineLimit(1)
                        // Le energie base non hanno numero: solo il set.
                        Text(card.displayNumber.isEmpty ? (card.setLabel ?? "") :
                                card.setLabel.map { "\($0) · #\(card.displayNumber)" } ?? "#\(card.displayNumber)")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Dettaglio di una carta del catalogo + scelta di variante/quantità + stima in tempo reale.
struct AddCardView: View {
    let cardID: String
    /// Lingua da proporre (es. "ja" per le carte del catalogo giapponese).
    var presetLanguage: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Environment(PriceRefresher.self) private var refresher

    @State private var card: TCGdexCard?
    @State private var loadError: String?
    @State private var variant = CardVariant.normal.rawValue
    @State private var quantity = 1
    @State private var cardLanguage = "it"
    @State private var isGraded = false
    @State private var condition = CardCondition.nearMint.rawValue
    @State private var company = "PSA"
    @State private var grade = "10"
    @State private var purchaseText = ""
    @State private var isWishlist = false

    @State private var estimate: PriceEstimate?
    @State private var dexIDs: [Int]?
    @State private var estimateError: String?
    @State private var isEstimating = false

    var body: some View {
        Form {
            if let card {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        CardImage(url: card.imageURL, cornerRadius: 8).frame(width: 120)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.name).font(.title3.bold())
                            let physical = ClassicCollections.physicalInfo(forCardID: card.id, language: settings.catalogLanguage.rawValue)
                            Text(physical?.setName ?? card.set.name).font(.subheadline)
                            Text("#\(physical.map { "\($0.number)/\($0.total ?? 0)" } ?? "\(card.localId)\(card.set.cardCount?.official.flatMap { $0 > 0 ? "/\($0)" : nil } ?? "")")")
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let rarity = card.rarity { Chip(text: rarity, color: Theme.accent) }
                            Spacer(minLength: 8)
                            estimateView
                        }
                    }
                }
                CopyFields(variant: $variant, quantity: $quantity, cardLanguage: $cardLanguage, isGraded: $isGraded,
                           condition: $condition, company: $company, grade: $grade, purchaseText: $purchaseText, isWishlist: $isWishlist,
                           availableVariants: card.availableVariants, currency: settings.currency)
            } else if let loadError {
                ContentUnavailableView("Impossibile caricare la carta", systemImage: "exclamationmark.triangle",
                                       description: Text(loadError))
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Aggiungi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isWishlist ? "Aggiungi a wishlist" : "Aggiungi") { add() }.disabled(card == nil)
            }
        }
        .task { await load() }
        .task(id: "\(variant)|\(isGraded)|\(company)|\(grade)|\(cardLanguage)|\(condition)") { await updateEstimate() }
    }

    @ViewBuilder
    private var estimateView: some View {
        if isEstimating {
            HStack(spacing: 6) { ProgressView(); Text("Calcolo valore…").font(.caption) }
        } else if let estimate {
            VStack(alignment: .leading, spacing: 2) {
                Text(estimate.value.money(estimate.currency)).font(.title2.bold()).monospacedDigit()
                if estimate.languageFallback == true {
                    Text("stima su tutte le lingue").font(.caption).foregroundStyle(.orange)
                } else {
                                        Text("carte in \(AppSettings.languageName(cardLanguage).lowercased())")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if let estimateError {
            Text(estimateError).font(.caption).foregroundStyle(.orange)
        }
    }

    private func load() async {
        // Tornando dalla scelta della lingua la schermata riappare: non ricaricare né azzerare le scelte.
        guard card == nil else { return }
        cardLanguage = presetLanguage ?? settings.defaultCardLanguage
        // Carta presente solo su CardTrader: la costruiamo dal catalogo CardTrader già scaricato con la ricerca.
        if cardID.hasPrefix("ct-"), let blueprintID = Int(cardID.dropFirst(3)) {
            if let hit = await settings.cardTraderCatalog?.entry(id: blueprintID) {
                let number = String(hit.entry.number.split(separator: "/").first ?? "")
                // Set giapponese/cinese anche su TCGdex (es. "sv2a" = "SV2a"): stessa sigla e nome delle altre carte del set.
                if let code = hit.expansionCode, let asian = await AsianSetIndex.shared.set(code: code) {
                    var built = TCGdexCard(id: cardID, localId: number.isEmpty ? hit.entry.number : number, name: hit.entry.name,
                                           setID: asian.id, setName: asian.name,
                                           rarity: hit.entry.rarity, externalImage: hit.entry.image)
                    built.set.cardCount = asian.official.map { .init(official: $0, total: nil) }
                    built.catalogLanguage = asian.language
                    card = built
                    if presetLanguage == nil { cardLanguage = asian.language }
                } else if let code = hit.expansionCode?.lowercased(),
                          let setID = SetDetailView.cardTraderCodes.first(where: { $0.value == code })?.key {
                    // Stesso set del catalogo principale con sigla diversa (es. "30c" = 30° Anniversario).
                    let set = catalog.set(id: setID)
                    var built = TCGdexCard(id: cardID, localId: hit.entry.number,
                                           name: SetDetailView.energyName(hit.entry.name, language: settings.catalogLanguage.rawValue) ?? hit.entry.name,
                                           setID: setID, setName: set?.name ?? hit.expansionName,
                                           rarity: hit.entry.rarity, externalImage: hit.entry.image)
                    built.set.cardCount = set?.cardCount
                    card = built
                } else {
                    card = TCGdexCard(id: cardID, localId: hit.entry.number, name: hit.entry.name,
                                      setID: hit.expansionCode?.lowercased() ?? "cardtrader", setName: hit.expansionName,
                                      rarity: hit.entry.rarity, externalImage: hit.entry.image)
                }
                variant = CardVariant.holo.rawValue
                return
            }
            guard let client = settings.cardTraderClient,
                  let (blueprint, expansion) = await client.cachedBlueprint(id: blueprintID) else {
                loadError = "Carta non disponibile: ripeti la ricerca."
                return
            }
            card = TCGdexCard(id: cardID,
                              localId: blueprint.fixed_properties?["collector_number"]?.stringValue ?? "",
                              name: blueprint.name,
                              setID: expansion?.code?.lowercased() ?? "cardtrader",
                              setName: expansion?.name ?? "Promo",
                              rarity: blueprint.fixed_properties?["pokemon_rarity"]?.stringValue,
                              externalImage: blueprint.image_url)
            variant = CardVariant.holo.rawValue
            return
        }
        do {
            var loaded = try await TCGdexClient().card(id: cardID, language: settings.catalogLanguage)
            // Carta giapponese/cinese senza foto nel catalogo: cercala su CardTrader o nell'archivio TCGdex.
            if loaded.image == nil, let origin = loaded.catalogLanguage,
               let found = await AsianCatalog.image(cardID: loaded.id, localId: loaded.localId, origin: origin,
                                                    cardTrader: settings.cardTraderCatalog) {
                loaded.image = found.imageBase
                loaded.externalImage = found.externalImage
            }
            card = loaded
            if loaded.catalogLanguage == "ja", presetLanguage == nil { cardLanguage = "ja" }
            if let first = loaded.availableVariants.first { variant = first.rawValue }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private var request: PriceRequest {
        PriceRequest(cardID: cardID, variant: CardVariant(rawValue: variant) ?? .normal,
                     grading: isGraded ? Grading(company: company, grade: grade) : nil, cardLanguage: cardLanguage,
                     condition: CardCondition(rawValue: condition) ?? .nearMint)
    }

    private func updateEstimate() async {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        isEstimating = true
        defer { isEstimating = false }
        do {
            let (tcg, result) = try await settings.makePriceService().estimate(request, settings: settings.priceSettings)
            estimate = result
            dexIDs = tcg.dexId
            estimateError = nil
        } catch {
            if Task.isCancelled { return }
            estimate = nil
            estimateError = error.localizedDescription
        }
    }

    private func add() {
        guard let card else { return }
        let owned = OwnedCard(cardID: card.id, name: card.name, setID: card.set.id, setName: card.set.name,
                              localId: card.localId, setTotal: card.set.cardCount?.official.flatMap { $0 > 0 ? $0 : nil },
                              rarity: card.rarity, imageBase: card.image)
        owned.variantRaw = variant
        owned.quantity = quantity
        owned.cardLanguage = cardLanguage
        owned.grading = isGraded ? Grading(company: company, grade: grade) : nil
        owned.conditionRaw = isGraded ? nil : condition
        owned.purchasePrice = Double(purchaseText.replacingOccurrences(of: ",", with: "."))
        owned.isWishlist = isWishlist
        owned.dexIDs = card.dexId
        if card.image == nil {
            owned.fallbackImageURL = card.tcgplayerImageURL(large: true)?.absoluteString ?? card.externalImage
        }
        if cardID.hasPrefix("ct-") { owned.cardTraderBlueprintID = Int(cardID.dropFirst(3)) }
        owned.applyClassicCollectionInfo(language: settings.catalogLanguage.rawValue)
        context.insert(owned)

        if let estimate {
            refresher.store(estimate, dexIDs: dexIDs ?? card.dexId, for: owned, context: context)
        } else {
            try? context.save()
            Task { await refresher.refresh(owned, context: context, settings: settings) }
        }
        dismiss()
    }
}

/// Miniatura nella griglia. Se il catalogo non ha l'immagine, carica il dettaglio della carta
/// e usa la foto del prodotto TCGplayer come immagine di ripiego (con cache).
struct GridCardImage: View {
    var card: CardSummary
    @State private var resolved: URL?

    var body: some View {
        CardImage(url: card.thumbnailURL ?? resolved)
            .task(id: card.id) {
                guard card.thumbnailURL == nil else { return }
                resolved = await FallbackImageCache.shared.thumbnail(for: card.id)
            }
    }
}

actor FallbackImageCache {
    static let shared = FallbackImageCache()
    private var cache: [String: URL?] = [:]

    func thumbnail(for cardID: String) async -> URL? {
        if let cached = cache[cardID] { return cached }
        let url = try? await TCGdexClient().card(id: cardID, language: .en).tcgplayerImageURL(large: false)
        cache[cardID] = url
        return url
    }
}
