import CoreImage
import Vision
import Charts
import CardPriceKit
import PhotosUI
import SwiftData
import SwiftUI

// MARK: - Riga

struct SealedRow: View {
    var item: SealedItem
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            SealedThumb(item: item).frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).lineLimit(1)
                Text(item.name == item.kind.displayName ? (item.setName.isEmpty ? item.kind.displayName : item.setName) : item.kind.displayName)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 4) {
                    Chip(text: "\(AppSettings.languageFlag(item.language)) \(item.language.uppercased())")
                    if item.quantity > 1 { Chip(text: "×\(item.quantity)") }
                    if !item.autoPrice { Chip(text: "manuale", color: .orange) }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                if item.currentValue != nil {
                    Text(settings.money(item.totalValue, item.currency)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    if let profit = item.profit, !settings.hideValues {
                        Text((profit >= 0 ? "+" : "") + profit.money(item.currency))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(profit >= 0 ? Theme.gain : Theme.loss)
                    }
                } else if item.lastError != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Foto del prodotto se presente, altrimenti icona del tipo su gradiente.
struct SealedThumb: View {
    var item: SealedItem
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let data = item.photo, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let url = item.imageURL.flatMap(URL.init(string:)) {
                CutoutImage(url: url, padding: 6) { placeholder }
                    // Stesso grigio dei riquadri dei set (si adatta anche alla modalità scura).
                    .background(Color(.secondarySystemGroupedBackground))
            } else {
                placeholder
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        Theme.heroGradient.overlay(Image(systemName: item.kind.icon).font(.title3).foregroundStyle(.white))
    }
}

// MARK: - Sezione nella Collezione

struct SealedSection: View {
    var items: [SealedItem]
    /// true = una riga per espansione; false = tutti i prodotti uno sotto l'altro.
    var grouped: Bool = true
    var onAdd: () -> Void
    @Environment(CatalogStore.self) private var catalog
    @Environment(AppSettings.self) private var settings

    private var groups: [(id: String, name: String, items: [SealedItem])] {
        Dictionary(grouping: items) { $0.setID ?? "_" }
            .map { (id: $0.key, name: $0.value.first?.setName ?? "", items: $0.value) }
            .sorted { $0.items.reduce(0) { $0 + $1.totalValue } > $1.items.reduce(0) { $0 + $1.totalValue } }
    }

    var body: some View {
        if items.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("Nessun prodotto sigillato", systemImage: "shippingbox")
                } description: {
                    Text("Aggiungi ETB, box, buste, UPC o tin per tenere traccia del loro valore insieme alle carte.")
                } actions: {
                    Button("Aggiungi un sigillato", action: onAdd).buttonStyle(.borderedProminent)
                }
            }
        }
        if !grouped && !items.isEmpty {
            Section {
                ForEach(items.sorted { $0.totalValue > $1.totalValue }) { item in
                    NavigationLink(value: item) { SealedRow(item: item) }
                }
            }
        } else if !groups.isEmpty {
            // Come per le carte: una riga per espansione, dentro ci sono i prodotti.
            Section {
                ForEach(groups, id: \.id) { group in
                    NavigationLink(value: SealedSetRoute(setID: group.id, name: group.name)) {
                        HStack(spacing: 12) {
                            SetLogo(url: catalog.set(id: group.id).flatMap { $0.logoURL ?? $0.symbolURL }, setID: group.id == "_" ? "?" : group.id)
                                .frame(width: 64, height: 36)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name.isEmpty ? "Senza espansione" : group.name).font(.headline).lineLimit(1)
                                HStack(spacing: 6) {
                                    let count = group.items.reduce(0) { $0 + $1.quantity }
                                    Text("\(count) prodott\(count == 1 ? "o" : "i")").font(.caption).foregroundStyle(.secondary)
                                    Text(Set(group.items.map(\.language)).sorted().map(AppSettings.languageFlag).joined(separator: " "))
                                        .font(.caption)
                                }
                            }
                            Spacer()
                            Text(settings.money(group.items.reduce(0) { $0 + $1.totalValue }))
                                .font(.subheadline.weight(.semibold)).monospacedDigit()
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}

// MARK: - Dettaglio

struct SealedDetailView: View {
    @Bindable var item: SealedItem
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(PriceRefresher.self) private var refresher
    @Environment(ProfileStore.self) private var profiles
    @State private var showEditor = false
    @State private var showAddCopy = false
    @State private var showSell = false
    @State private var showMove = false
    @State private var showAlertEditor = false
    @State private var showImage = false
    @State private var confirmDelete = false
    @State private var isRefreshing = false

    var body: some View {
        List {
            Section {
                header.frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }

            if item.lastError != nil {
                Section {
                    Label("Prezzo non aggiornato: riprova più tardi con il tasto in alto a destra.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }

            Section("Andamento") {
                PriceHistorySection(points: item.sortedHistory.map { ($0.date, $0.value) }, purchasePrice: item.purchasePrice,
                                    currency: item.currency, change30: item.change(overDays: 30))
            }

            Section {
                CopySummaryCard(quantity: $item.quantity,
                                totalValue: item.currentValue == nil ? nil : item.totalValue,
                                totalCost: item.totalCost, currency: item.currency, notes: item.notes,
                                onEdit: { showEditor = true }, onAddCopy: { showAddCopy = true },
                                onQuantityChange: { try? context.save() },
                                onSell: profiles.isScalper && !item.isWishlist ? { showSell = true } : nil,
                                onMove: profiles.profiles.count > 1 ? { showMove = true } : nil)
                    .listRowInsets(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
            } header: {
                Text(item.isWishlist ? "Wishlist" : "Il tuo prodotto")
            } footer: {
                Text("Aggiunto il \(item.addedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(.app)))")
            }

            PriceAlertSection(card: item) { showAlertEditor = true }

            Section {
                if item.isWishlist {
                    Button { item.isWishlist = false; try? context.save() } label: {
                        Label("Sposta nella collezione", systemImage: "tray.and.arrow.down")
                    }
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Elimina prodotto", systemImage: "trash")
                }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if item.autoPrice {
                Button {
                    Task {
                        isRefreshing = true
                        await refresher.refreshSealed(item, context: context, settings: settings)
                        isRefreshing = false
                    }
                } label: {
                    if isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(isRefreshing)
            }
        }
        .confirmationDialog("Eliminare \(item.name) dalla collezione?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Elimina", role: .destructive) { delete() }
        }
        .sheet(isPresented: $showEditor) { NavigationStack { SealedEditor(item: item) } }
        .sheet(isPresented: $showAddCopy) { NavigationStack { SealedEditor(template: item) } }
        .sheet(isPresented: $showMove) {
            MoveToProfileSheet(name: item.name, available: item.quantity, unitCost: item.purchasePrice,
                               marketValue: item.currentValue) { profileID, quantity, cost in
                if quantity < item.quantity {
                    profiles.move(item, to: profileID, quantity: quantity, unitCost: cost, from: context)
                } else {
                    let moving = item
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        profiles.move(moving, to: profileID, quantity: quantity, unitCost: cost, from: context)
                    }
                }
            }
        }
        .sheet(isPresented: $showSell) {
            SellSheet(sealed: item) { fullySold in
                if fullySold { delete() }
            }
        }
        // Il foglio sta sulla lista intera: se fosse dentro una sezione si chiuderebbe da solo ai ridisegni.
        .sheet(isPresented: $showAlertEditor) { PriceAlertEditor(card: item) }
        .fullScreenCover(isPresented: $showImage) {
            ZStack {
                Color.black.ignoresSafeArea()
                SealedThumb(item: item, cornerRadius: 18).aspectRatio(1, contentMode: .fit).padding()
            }
            .onTapGesture { showImage = false }
        }
    }

    // MARK: - Intestazione (come la scheda di una carta)

    private var header: some View {
        VStack(spacing: 16) {
            SealedThumb(item: item, cornerRadius: 18)
                .frame(width: 230, height: 230)
                .shadow(color: .black.opacity(0.2), radius: 14, y: 8)
                .onTapGesture { showImage = true }

            VStack(spacing: 4) {
                Text(item.name).font(.title2.bold()).multilineTextAlignment(.center)
                if !item.setName.isEmpty {
                    Text(item.setName).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack(spacing: 6) {
                    if item.name.localizedCaseInsensitiveCompare(item.kind.displayName) != .orderedSame {
                        Chip(text: item.kind.displayName, color: Theme.accent)
                    }
                    Chip(text: "\(AppSettings.languageFlag(item.language)) \(AppSettings.languageName(item.language))")
                    if !item.autoPrice { Chip(text: "Valore a mano", color: .teal) }
                    if item.isWishlist { Chip(text: "Wishlist", color: .pink) }
                }
            }

            valueBlock
            marketLinks
        }
    }

    private var valueBlock: some View {
        VStack(spacing: 6) {
            if let value = item.currentValue {
                Text(settings.money(value, item.currency))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                if let change = item.change(overDays: 7) {
                    HStack(spacing: 8) {
                        ChangeBadge(change: change)
                        Text("7 giorni").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let updated = item.lastUpdated {
                    Text("Aggiornato \(updated.formatted(.relative(presentation: .named).locale(.app)))")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            } else {
                Text("Nessun valore").font(.title3).foregroundStyle(.secondary)
            }
        }
    }

    /// Link per comprare lo stesso prodotto, già filtrati sulla lingua.
    private var marketLinks: some View {
        let search = [item.setNameEN ?? item.setName, item.name].filter { !$0.isEmpty }.joined(separator: " ")
        let cardmarket = PriceService.cardmarketURL(productID: nil, name: search, language: item.language)
        let cardtrader = item.cardTraderBlueprintID.flatMap {
            PriceService.cardTraderURL(blueprintID: $0, language: item.language, condition: nil)
        }
        return HStack(spacing: 10) {
            if let cardmarket {
                Link(destination: cardmarket) { MarketButton(title: "Cardmarket", color: MarketButton.cardmarketColor) }
            }
            if let cardtrader {
                Link(destination: cardtrader) { MarketButton(title: "CardTrader", color: MarketButton.cardTraderColor) }
            }
        }
        .buttonStyle(.plain)
    }

    private func delete() {
        let toDelete = item
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            context.delete(toDelete)
            try? context.save()
        }
    }
}

// MARK: - Aggiungi / modifica

struct SealedEditor: View {
    var item: SealedItem?
    var presetSetID: String?
    /// Prodotto scelto dalla ricerca in "Aggiungi": foto, nome e prezzo automatico già impostati.
    var presetProduct: CardTraderCatalog.Hit? = nil
    /// "Altra copia": nuovo prodotto uguale a questo (stesso tipo, espansione, lingua e prezzo automatico).
    var template: SealedItem? = nil
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Environment(PriceRefresher.self) private var refresher

    @State private var kind: SealedKind = .etb
    @State private var setID: String?
    @State private var name = ""
    @State private var nameEdited = false
    @State private var language = "it"
    @State private var quantity = 1
    @State private var purchaseText = ""
    @State private var autoPrice = true
    @State private var valueText = ""
    @State private var notes = ""
    @State private var isWishlist = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photoData: Data?
    @State private var blueprintID: Int?
    /// I valori iniziali si caricano una volta sola: tornando da "Espansione" o "Prodotto CardTrader"
    /// la schermata riappare e non deve cancellare le scelte appena fatte.
    @State private var didLoad = false
    @State private var productImageURL: String?
    @State private var productName: String?

    private var selectedSet: SetSummary? { setID.flatMap { catalog.set(id: $0) } }
    /// Espansione fuori dal catalogo principale (es. cinese da CardTrader): nome mostrato e salvato.
    @State private var customSetName: String?
    private var setDisplayName: String? { selectedSet?.name ?? customSetName }
    private func parse(_ text: String) -> Double? { Double(text.replacingOccurrences(of: ",", with: ".")) }

    var body: some View {
        Form {
            Section("Prodotto") {
                Picker("Tipo", selection: $kind) {
                    ForEach(SealedKind.allCases) { Label($0.displayName, systemImage: $0.icon).tag($0) }
                }
                NavigationLink {
                    SetPickerView(selection: $setID)
                } label: {
                    HStack {
                        Text("Espansione")
                        Spacer()
                        Text(setDisplayName ?? "Scegli…").foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if settings.hasCardTrader, let setID {
                    NavigationLink {
                        CardTraderProductPicker(setID: setID) { product in
                            blueprintID = product.id
                            productImageURL = product.image_url
                            productName = product.name
                            kind = SealedKind.guess(from: product.name)
                            if !nameEdited { name = Self.shortName(product.name, setName: selectedSet?.name) }
                            autoPrice = true
                        }
                    } label: {
                        HStack(spacing: 10) {
                            if let url = productImageURL.flatMap(URL.init(string:)) {
                                CutoutImage(url: url) { Color.clear }
                                    .frame(width: 36, height: 36)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Prodotto esatto")
                                Text(productName ?? "Scegli per il prezzo automatico e la foto")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                TextField("Nome", text: $name, onEditingChanged: { if $0 { nameEdited = true } })
            }

            Section {
                Picker("Lingua", selection: $language) {
                    ForEach(AppSettings.cardLanguages, id: \.code) { Text("\($0.flag) \($0.name)").tag($0.code) }
                }
                Stepper("Quantità: \(quantity)", value: $quantity, in: 1...999)
                amountField("Prezzo pagato (cad.)", text: $purchaseText)
                Toggle("Solo wishlist (non lo possiedo)", isOn: $isWishlist)
            }

            Section {
                Toggle("Valore automatico", isOn: $autoPrice)
                if !autoPrice {
                    amountField("Valore attuale (cad.)", text: $valueText)
                }
            } header: {
                Text("Valore")
            } footer: {
                Text(autoPrice
                     ? (blueprintID != nil
                        ? "Il valore si aggiorna da solo con i prezzi di mercato di questo prodotto nella lingua scelta."
                        : "Scegli il prodotto esatto qui sopra per il valore automatico, oppure inserisci il valore a mano.")
                     : "Aggiorna tu il valore quando vuoi.")
            }

            Section("Foto") {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    HStack {
                        if let photoData, let image = UIImage(data: photoData) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        Text(photoData == nil ? "Aggiungi una foto" : "Cambia foto")
                    }
                }
                if photoData != nil {
                    Button("Rimuovi foto", role: .destructive) { photoData = nil; photoItem = nil }
                }
            }

            Section("Note") {
                TextField("Facoltative", text: $notes, axis: .vertical)
            }
        }
        .navigationTitle(item == nil ? "Nuovo sigillato" : "Modifica")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Salva") { Task { await save() } }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onChange(of: kind) { updateDefaultName() }
        .onChange(of: setID) { _, new in
            if new.flatMap({ catalog.set(id: $0) }) != nil { customSetName = nil }
            updateDefaultName()
        }
        .onChange(of: photoItem) {
            Task { photoData = try? await photoItem?.loadTransferable(type: Data.self).flatMap(Self.downscale) }
        }
        .task {
            await catalog.loadSeries(language: settings.catalogLanguage)
            guard !didLoad else { return }
            didLoad = true
            if item == nil, let template {
                kind = template.kind; setID = template.setID; name = template.name; nameEdited = true
                if template.setID.flatMap({ catalog.set(id: $0) }) == nil, !template.setName.isEmpty { customSetName = template.setName }
                language = template.language; autoPrice = template.autoPrice
                valueText = template.autoPrice ? "" : template.currentValue.map { String(format: "%.2f", $0) } ?? ""
                photoData = template.photo
                blueprintID = template.cardTraderBlueprintID; productImageURL = template.imageURL
            } else if let item {
                kind = item.kind; setID = item.setID; name = item.name; nameEdited = true
                if item.setID.flatMap({ catalog.set(id: $0) }) == nil, !item.setName.isEmpty { customSetName = item.setName }
                language = item.language; quantity = item.quantity
                purchaseText = item.purchasePrice.map { String(format: "%.2f", $0) } ?? ""
                autoPrice = item.autoPrice
                valueText = item.currentValue.map { String(format: "%.2f", $0) } ?? ""
                notes = item.notes; isWishlist = item.isWishlist; photoData = item.photo
                blueprintID = item.cardTraderBlueprintID; productImageURL = item.imageURL
            } else {
                language = settings.defaultCardLanguage
                setID = presetSetID
                autoPrice = settings.hasCardTrader
                if let product = presetProduct {
                    blueprintID = product.entry.id
                    productImageURL = product.entry.image
                    productName = product.entry.name
                    kind = SealedKind.guess(from: product.entry.name)
                    if setID == nil {
                        if let matched = await catalog.setID(forEnglishName: product.expansionName) {
                            setID = matched
                        } else {
                            // Espansione che il catalogo principale non ha: si usa quella di CardTrader.
                            setID = product.expansionCode?.lowercased() ?? product.expansionName
                            customSetName = product.expansionName
                        }
                    }
                    // "Delta Reign Elite Trainer Box" → "Elite Trainer Box" (l'espansione è già indicata a parte).
                    name = Self.shortName(product.entry.name.replacingOccurrences(of: product.expansionName, with: ""),
                                          setName: selectedSet?.name)
                    nameEdited = true
                    autoPrice = true
                } else {
                    updateDefaultName()
                }
            }
        }
    }

    private func amountField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(settings.currency, text: text)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 120)
        }
    }

    private func updateDefaultName() {
        guard !nameEdited else { return }
        name = kind.displayName
    }

    private func save() async {
        let target = item ?? SealedItem(name: name, kind: kind, setID: setID, setName: setDisplayName ?? "", language: language)
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.kind = kind
        target.setID = setID
        target.setName = setDisplayName ?? ""
        target.language = language
        target.quantity = quantity
        target.purchasePrice = parse(purchaseText)
        target.autoPrice = autoPrice
        if !autoPrice {
            target.currentValue = parse(valueText)
            target.currency = settings.currency
            target.lastUpdated = .now
            target.lastError = nil
        }
        target.notes = notes
        target.isWishlist = isWishlist
        target.photo = photoData
        target.cardTraderBlueprintID = blueprintID
        target.imageURL = productImageURL
        if let setID { target.setNameEN = await catalog.englishSetName(for: setID) }
        if item == nil { context.insert(target) }
        if !autoPrice, let value = target.currentValue { refresher.recordManualSealedValue(value, for: target, context: context) }
        try? context.save()
        dismiss()
        if autoPrice { await refresher.refreshSealed(target, context: context, settings: settings) }
    }

    /// "30th Celebration: Sylveon ex Box" → "Sylveon ex Box"; "Phantasmal Flames Elite Trainer Box" → "Elite Trainer Box".
    static func shortName(_ name: String, setName: String?) -> String {
        var result = name
        if let colon = result.firstIndex(of: ":") { result = String(result[result.index(after: colon)...]) }
        result = result.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? name : result
    }

    /// Riduce la foto a ~1000 px per non appesantire il database.
    nonisolated static func downscale(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let maxSide: CGFloat = 1000
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return resized.jpegData(compressionQuality: 0.8)
    }
}

/// Scelta dell'espansione, raggruppata per serie, con ricerca.
struct SetPickerView: View {
    @Binding var selection: String?
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List {
            Button("Nessuna espansione") { selection = nil; dismiss() }
            ForEach(catalog.series) { group in
                let sets = group.sets.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                if !sets.isEmpty {
                    Section(group.name) {
                        ForEach(sets) { set in
                            Button { selection = set.id; dismiss() } label: {
                                HStack(spacing: 12) {
                                    SetLogo(url: set.logoURL ?? set.symbolURL, setID: set.id).frame(width: 56, height: 28)
                                    Text(set.name).foregroundStyle(.primary)
                                    Spacer()
                                    if selection == set.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Cerca espansione")
        .navigationTitle("Espansione")
        .overlay { if catalog.series.isEmpty { ProgressView() } }
    }
}

/// Prodotti sigillati del set nel catalogo CardTrader, con foto.
struct CardTraderProductPicker: View {
    let setID: String
    var onSelect: (CardTraderClient.Blueprint) -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    @State private var products: [CardTraderClient.Blueprint] = []
    @State private var isLoading = true
    @State private var error: String?
    @State private var search = ""

    /// Accessori che non sono prodotti da collezione.
    static let accessories = ["sleeves", "dice", "coin", "divider", "ultra pro", "empty", "deck box", "playmat",
                              "toploader", "portfolio", "card case"]

    private var visible: [CardTraderClient.Blueprint] {
        products.filter { p in
            let n = p.name.lowercased()
            return !Self.accessories.contains { n.contains($0) }
                && (search.isEmpty || p.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        List {
            if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if !isLoading && visible.isEmpty && error == nil {
                ContentUnavailableView("Nessun prodotto", systemImage: "shippingbox",
                                       description: Text("Nessun prodotto sigillato trovato per questa espansione."))
            }
            ForEach(visible) { product in
                Button {
                    onSelect(product)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        CutoutImage(url: product.imageURL) { RoundedRectangle(cornerRadius: 8).fill(.quaternary) }
                            .frame(width: 56, height: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(product.name).foregroundStyle(.primary).lineLimit(2)
                            Text(SealedKind.guess(from: product.name).displayName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Cerca prodotto")
        .navigationTitle("Scegli il prodotto")
        .overlay { if isLoading { ProgressView() } }
        .task {
            defer { isLoading = false }
            guard let english = await catalog.englishSetName(for: setID) else {
                error = "Espansione non trovata"
                return
            }
            guard let client = settings.cardTraderClient else { return }
            do {
                products = try await client.sealedProducts(setNameEN: ClassicCollections.subset(forSubsetID: setID)?.parentNames["en"] ?? english,
                                                           setCode: setID)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: - Foto dei prodotti senza sfondo

/// Foto del prodotto ad alta risoluzione con lo sfondo bianco tolto (come "stacca soggetto" delle Foto di iPhone).
struct CutoutImage<Placeholder: View>: View {
    var url: URL?
    var padding: CGFloat = 0
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(padding)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { return }
            image = await SealedImageStore.shared.image(for: url)
        }
    }
}

/// Scarica la foto grande, toglie lo sfondo con Vision e la salva come PNG trasparente (una volta sola).
actor SealedImageStore {
    static let shared = SealedImageStore()
    private var memory: [URL: UIImage] = [:]
    private var running: [URL: Task<UIImage?, Never>] = [:]

    private var folder: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "sealed-cutouts-v2")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func image(for url: URL) async -> UIImage? {
        if let cached = memory[url] { return cached }
        if let task = running[url] { return await task.value }
        let file = folder.appending(path: Self.fileName(for: url))
        if let data = try? Data(contentsOf: file), let saved = UIImage(data: data) {
            memory[url] = saved
            return saved
        }
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            // CardTrader: "preview_" è la miniatura da 180 px; senza prefisso c'è l'originale ad alta risoluzione.
            let large = URL(string: url.absoluteString.replacingOccurrences(of: "/preview_", with: "/")) ?? url
            var data = try? await URLSession.shared.data(from: large).0
            if data.flatMap(UIImage.init(data:)) == nil { data = try? await URLSession.shared.data(from: url).0 }
            guard let data, let original = UIImage(data: data) else { return nil }
            let result = Self.removeBackground(original) ?? original
            if let png = result.pngData() { try? png.write(to: file) }
            return result
        }
        running[url] = task
        let result = await task.value
        running[url] = nil
        if let result { memory[url] = result }
        return result
    }

    static func fileName(for url: URL) -> String {
        let safe = url.absoluteString.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return String(safe.suffix(120)) + ".png"
    }

    /// Toglie lo sfondo della foto del prodotto.
    /// 1. Foto su fondo bianco (la maggior parte): si toglie solo il bianco collegato ai bordi, così le parti
    ///    bianche DENTRO la confezione restano intatte (niente buchi).
    /// 2. Altrimenti "stacca soggetto" di Vision, ma solo se il risultato è sensato (non un pezzetto della foto).
    /// 3. Se nessuno dei due va bene, la foto originale intera.
    nonisolated static func removeBackground(_ image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        if let cut = removeWhiteBorderBackground(cgImage) { return cut }
        if let cut = visionCutout(cgImage) { return cut }
        return nil
    }

    /// Riempimento dai bordi dei pixel quasi bianchi (come la bacchetta magica dei programmi di grafica).
    nonisolated static func removeWhiteBorderBackground(_ cgImage: CGImage) -> UIImage? {
        let w = cgImage.width, h = cgImage.height
        guard w > 10, h > 10 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        func isWhite(_ i: Int) -> Bool {
            pixels[i * 4 + 3] < 20 || (pixels[i * 4] > 232 && pixels[i * 4 + 1] > 232 && pixels[i * 4 + 2] > 232)
        }
        // Il bordo dev'essere quasi tutto bianco, altrimenti non è una foto su fondo bianco.
        var border: [Int] = []
        for x in 0..<w { border.append(x); border.append((h - 1) * w + x) }
        for y in 0..<h { border.append(y * w); border.append(y * w + w - 1) }
        let whiteBorder = border.filter(isWhite).count
        guard Double(whiteBorder) / Double(border.count) > 0.85 else { return nil }
        // Riempimento a partire dai bordi.
        var background = [Bool](repeating: false, count: w * h)
        var stack = border.filter(isWhite)
        for i in stack { background[i] = true }
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                let n = ny * w + nx
                if !background[n] && isWhite(n) { background[n] = true; stack.append(n) }
            }
        }
        var minX = w, minY = h, maxX = 0, maxY = 0, kept = 0
        for i in 0..<(w * h) {
            if background[i] {
                pixels[i * 4] = 0; pixels[i * 4 + 1] = 0; pixels[i * 4 + 2] = 0; pixels[i * 4 + 3] = 0
            } else {
                kept += 1
                let x = i % w, y = i / w
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        // Il prodotto deve occupare una parte ragionevole della foto.
        guard kept > w * h / 20, maxX > minX, maxY > minY,
              let full = ctx.makeImage(),
              let cropped = full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return nil }
        return UIImage(cgImage: cropped)
    }

    nonisolated static func visionCutout(_ cgImage: CGImage) -> UIImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage)
        guard (try? handler.perform([request])) != nil, let result = request.results?.first,
              let buffer = try? result.generateMaskedImage(ofInstances: result.allInstances, from: handler,
                                                            croppedToInstancesExtent: true) else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        // Se Vision ha preso solo un pezzetto della foto (es. un Pokémon sulla scatola), meglio la foto intera.
        let area = ci.extent.width * ci.extent.height
        guard area > CGFloat(cgImage.width * cgImage.height) * 0.3,
              let cut = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cut)
    }
}

// MARK: - Sigillati di un'espansione

/// Destinazione: i sigillati posseduti di una espansione ("_" = senza espansione).
struct SealedSetRoute: Hashable {
    var setID: String
    var name: String
}

/// Pagina di un'espansione con i tuoi sigillati: in alto posseduti, valore e data di uscita.
struct SealedSetDetailView: View {
    let route: SealedSetRoute
    @Environment(AppSettings.self) private var settings
    @Environment(CatalogStore.self) private var catalog
    @Query private var allSealed: [SealedItem]
    @State private var releaseDate: String?
    @State private var showEditor = false
    /// Ordine dei prodotti (si riparte sempre da "Nome ↑").
    @State private var order: CollectionOrder = .numberAscending

    private var items: [SealedItem] {
        allSealed.filter { !$0.isWishlist && ($0.setID ?? "_") == route.setID }
            .sorted { SealedItem.inOrder($0, $1, order) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if route.setID != "_" {
                    SetLogo(url: catalog.set(id: route.setID).flatMap { $0.logoURL ?? $0.symbolURL }, setID: route.setID, large: true)
                        .frame(height: 70)
                }
                HStack(spacing: 8) {
                    StatTile(title: "Posseduti", value: "\(items.reduce(0) { $0 + $1.quantity })")
                    StatTile(title: "Valore", value: settings.money(items.reduce(0) { $0 + $1.totalValue }))
                    StatTile(title: "Uscita", value: releaseDate.map(Self.formatDate) ?? "—")
                }
                HStack {
                    Spacer()
                    OrderMenu(order: $order, numberTitle: "Nome")
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            VStack(alignment: .leading, spacing: 8) {
                                SealedThumb(item: item, cornerRadius: 12)
                                    .frame(maxWidth: .infinity)
                                    .aspectRatio(1, contentMode: .fit)
                                Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                HStack(spacing: 4) {
                                    Text(settings.money(item.currentValue ?? 0)).font(.caption.weight(.bold)).monospacedDigit()
                                    if item.quantity > 1 { Text("×\(item.quantity)").font(.caption2).foregroundStyle(.secondary) }
                                    Spacer(minLength: 0)
                                    Text(AppSettings.languageFlag(item.language)).font(.caption2)
                                }
                            }
                            .padding(10)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(route.name.isEmpty ? "Senza espansione" : route.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { showEditor = true } label: { Image(systemName: "plus") }
                .accessibilityLabel("Aggiungi sigillato")
        }
        .sheet(isPresented: $showEditor) {
            NavigationStack { SealedEditor(presetSetID: route.setID == "_" ? nil : route.setID) }
        }
        .task {
            guard route.setID != "_", releaseDate == nil else { return }
            releaseDate = (try? await TCGdexClient().set(id: route.setID, language: settings.catalogLanguage))?.releaseDate
        }
    }

    /// "2026-11-06" → "6 nov 2026".
    static func formatDate(_ iso: String) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: iso) else { return iso }
        return date.formatted(.dateTime.day().month(.abbreviated).year().locale(.app))
    }
}


extension SealedItem {
    /// Ordine dei sigillati: "Numero" = nome (A–Z o Z–A), "Prezzo" = valore di un pezzo.
    static func inOrder(_ a: SealedItem, _ b: SealedItem, _ order: CollectionOrder) -> Bool {
        if order.isNumber {
            let result = a.name.localizedCompare(b.name)
            return order.ascending ? result == .orderedAscending : result == .orderedDescending
        }
        return order.areInOrder(numberA: a.name, priceA: a.currentValue, numberB: b.name, priceB: b.currentValue)
    }
}
