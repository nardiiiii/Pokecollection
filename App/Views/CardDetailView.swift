import Charts
import CardPriceKit
import SwiftData
import SwiftUI

struct CardDetailView: View {
    @Bindable var card: OwnedCard
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @Environment(PriceRefresher.self) private var refresher
    @Environment(ProfileStore.self) private var profiles
    @Query private var allCards: [OwnedCard]

    @State private var isRefreshing = false
    @State private var showImage = false
    @State private var showEditor = false
    @State private var showAlertEditor = false
    @State private var showAddCopy = false
    @State private var showSell = false
    @State private var showMove = false
    @State private var confirmDelete = false
    /// Id del prodotto Cardmarket (dal catalogo), per il link diretto alla carta.
    @State private var cardmarketProductID: Int?

    /// Le altre copie della stessa carta (altra lingua, condizione, gradata…).
    private var otherCopies: [OwnedCard] {
        allCards.filter { $0.cardID == card.cardID && $0.uuid != card.uuid }
            .sorted { $0.totalValue > $1.totalValue }
    }

    var body: some View {
        List {
            if !Self.hidesHeaderForPreview {
                Section {
                    header.frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
            }

            if card.currentValue == nil, card.lastError != nil {
                Section {
                    Label("Prezzo non disponibile al momento: riprova più tardi con il tasto in alto a destra.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.footnote)
                }
            }

            Section("Andamento") {
                PriceHistorySection(points: card.sortedHistory.map { ($0.date, $0.value) }, purchasePrice: card.purchasePrice,
                                    currency: card.currency, change30: card.change(overDays: 30))
            }

            Section {
                copyCard
                    .listRowInsets(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
            } header: {
                Text(card.isWishlist ? "Wishlist" : "La tua copia")
            } footer: {
                Text("Aggiunta il \(card.addedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(.app)))")
            }

            if !otherCopies.isEmpty {
                Section("Altre copie di questa carta") {
                    ForEach(otherCopies) { copy in
                        NavigationLink(value: copy) { copyRow(copy) }
                    }
                }
            }

            PriceAlertSection(card: card) { showAlertEditor = true }

            Section {
                if card.isWishlist {
                    Button { card.isWishlist = false; save() } label: {
                        Label("Sposta nella collezione", systemImage: "tray.and.arrow.down")
                    }
                }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Elimina carta", systemImage: "trash")
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                Task {
                    isRefreshing = true
                    await refresher.refresh(card, context: context, settings: settings)
                    isRefreshing = false
                }
            } label: {
                if isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
            }
            .disabled(isRefreshing)
        }
        .confirmationDialog("Eliminare \(card.name) dalla collezione?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Elimina", role: .destructive) { delete() }
        }
        .sheet(isPresented: $showEditor) {
            NavigationStack { CardEditorView(card: card) }
        }
        .sheet(isPresented: $showAddCopy) {
            NavigationStack { AddCardView(cardID: card.cardID, presetLanguage: card.cardLanguage) }
        }
        .sheet(isPresented: $showMove) {
            MoveToProfileSheet(name: card.name, available: card.quantity, unitCost: card.purchasePrice,
                               marketValue: card.currentValue) { profileID, quantity, cost in
                if quantity < card.quantity {
                    profiles.move(card, to: profileID, quantity: quantity, unitCost: cost, from: context)
                } else {
                    // Tutta la carta va nell'altro profilo: prima si chiude la scheda.
                    let moving = card
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        profiles.move(moving, to: profileID, quantity: quantity, unitCost: cost, from: context)
                    }
                }
            }
        }
        .sheet(isPresented: $showSell) {
            SellSheet(card: card) { fullySold in
                // Venduta tutta: la carta esce dal magazzino (resta tra i Venduti).
                if fullySold { delete() }
            }
        }
        // Il foglio sta sulla lista intera: se fosse dentro una sezione si chiuderebbe da solo ai ridisegni.
        .sheet(isPresented: $showAlertEditor) { PriceAlertEditor(card: card) }
        .task(id: card.cardID) {
            guard !card.cardID.hasPrefix("ct-"), cardmarketProductID == nil else { return }
            cardmarketProductID = (try? await TCGdexClient().card(id: card.cardID, language: .en))?.pricing?.cardmarket?.idProduct
        }
        .fullScreenCover(isPresented: $showImage) {
            ZStack {
                Color.black.ignoresSafeArea()
                CardImage(url: card.imageURL, cornerRadius: 18).padding()
            }
            .onTapGesture { showImage = false }
        }
    }

    // MARK: - Intestazione

    private var header: some View {
        VStack(spacing: 16) {
            CardImage(url: card.imageURL, cornerRadius: 12)
                .frame(maxHeight: 320)
                .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                .onTapGesture { showImage = true }

            VStack(spacing: 4) {
                Text(card.name).font(.title2.bold()).multilineTextAlignment(.center)
                Text("\(card.setName) · \(card.numberText)\(card.rarity.map { " · \($0)" } ?? "")")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    Chip(text: card.grading?.displayName ?? card.variant.displayName,
                         color: card.grading == nil ? Theme.accent : .orange)
                    Chip(text: "\(AppSettings.languageFlag(card.cardLanguage)) \(AppSettings.languageName(card.cardLanguage))")
                    if card.grading == nil { Chip(text: card.condition.shortName, color: .teal) }
                    if card.isWishlist { Chip(text: "Wishlist", color: .pink) }
                }
            }

            valueBlock
            marketLinks
        }
    }

    /// Link per comprare la carta, già filtrati su lingua e condizione della tua copia.
    private var marketLinks: some View {
        let condition: CardCondition? = card.grading == nil ? card.condition : nil
        let blueprint = card.cardTraderBlueprintID ?? (card.cardID.hasPrefix("ct-") ? Int(card.cardID.dropFirst(3)) : nil)
        let cardmarket = PriceService.cardmarketURL(productID: cardmarketProductID, name: card.name,
                                                    language: card.cardLanguage, condition: condition)
        let cardtrader = blueprint.flatMap { PriceService.cardTraderURL(blueprintID: $0, language: card.cardLanguage, condition: condition) }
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

    private var valueBlock: some View {
        VStack(spacing: 6) {
            if let value = card.currentValue {
                Text(settings.money(value, card.currency))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                HStack(spacing: 8) {
                    ChangeBadge(change: card.change(overDays: 7))
                    Text("7 giorni").font(.caption).foregroundStyle(.secondary)
                }
                if let updated = card.lastUpdated {
                    Text("Aggiornato \(updated.formatted(.relative(presentation: .named).locale(.app)))")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            } else {
                Text("Nessun prezzo").font(.title3).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - La tua copia

    private var copyCard: some View {
        CopySummaryCard(quantity: $card.quantity,
                        totalValue: card.currentValue == nil ? nil : card.totalValue,
                        totalCost: card.totalCost, currency: card.currency, notes: card.notes,
                        onEdit: { showEditor = true }, onAddCopy: { showAddCopy = true },
                        onQuantityChange: { save() },
                        onSell: profiles.isScalper && !card.isWishlist ? { showSell = true } : nil,
                        onMove: profiles.profiles.count > 1 ? { showMove = true } : nil)
    }

    private func copyRow(_ copy: OwnedCard) -> some View {
        HStack(spacing: 10) {
            CardImage(url: copy.thumbnailURL, cornerRadius: 4).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(AppSettings.languageFlag(copy.cardLanguage)) \(copy.grading?.displayName ?? copy.condition.shortName) · \(copy.variant.displayName)")
                    .font(.subheadline.weight(.medium))
                Text(copy.quantity > 1 ? "\(copy.quantity) copie" : "1 copia").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(copy.currentValue.map { settings.money($0, copy.currency) } ?? "—")
                .font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }

    static func percent(_ value: Double) -> String {
        (value >= 0 ? "+" : "") + value.formatted(.percent.precision(.fractionLength(0...1)).locale(.app))
    }

    private func delete() {
        // Prima chiudiamo la schermata, poi eliminiamo: evita di mostrare un oggetto cancellato.
        let toDelete = card
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            context.delete(toDelete)
            try? context.save()
        }
    }

    private func save() { try? context.save() }

    /// Solo per le prove nel simulatore (-hideCardHeader): mostra subito le sezioni sotto la foto.
    private static var hidesHeaderForPreview: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-hideCardHeader")
        #else
        false
        #endif
    }
}

/// Modifica quantità, variante, grading, prezzo pagato, note.
struct CardEditorView: View {
    @Bindable var card: OwnedCard
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Environment(PriceRefresher.self) private var refresher

    @State private var isGraded = false
    @State private var condition = CardCondition.nearMint.rawValue
    @State private var company = "PSA"
    @State private var grade = "10"
    @State private var purchaseText = ""
    @State private var originalRequest: String = ""
    @State private var didLoad = false

    var body: some View {
        Form {
            CopyFields(variant: $card.variantRaw, quantity: $card.quantity, cardLanguage: $card.cardLanguage,
                       isGraded: $isGraded, condition: $condition, company: $company, grade: $grade, purchaseText: $purchaseText,
                       isWishlist: $card.isWishlist, availableVariants: CardVariant.allCases, currency: settings.currency)
            Section("Note") {
                TextField("Note", text: $card.notes, axis: .vertical)
            }
        }
        .navigationTitle("Modifica")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Fine") {
                    card.grading = isGraded ? Grading(company: company, grade: grade) : nil
                    card.conditionRaw = condition
                    card.purchasePrice = Double(purchaseText.replacingOccurrences(of: ",", with: "."))
                    try? context.save()
                    // Se è cambiato qualcosa che influisce sul prezzo, ricalcoliamo.
                    if requestKey != originalRequest {
                        Task { await refresher.refresh(card, context: context, settings: settings) }
                    }
                    dismiss()
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            isGraded = card.grading != nil
            condition = card.condition.rawValue
            company = card.gradeCompany ?? "PSA"
            grade = card.gradeValue ?? "10"
            purchaseText = card.purchasePrice.map { String(format: "%.2f", $0) } ?? ""
            originalRequest = requestKey
        }
    }

    private var requestKey: String {
        [card.variantRaw, card.cardLanguage, isGraded ? company + grade : condition].joined(separator: "|")
    }
}

/// Campi condivisi tra "aggiungi carta" e "modifica".
struct CopyFields: View {
    @Binding var variant: String
    @Binding var quantity: Int
    @Binding var cardLanguage: String
    @Binding var isGraded: Bool
    @Binding var condition: String
    @Binding var company: String
    @Binding var grade: String
    @Binding var purchaseText: String
    @Binding var isWishlist: Bool
    var availableVariants: [CardVariant]
    var currency: String

    static let grades = ["10", "9.5", "9", "8.5", "8", "7.5", "7", "6", "5", "4", "3", "2", "1"]

    @Environment(AppSettings.self) private var settings

    var body: some View {
        Section {
            Picker("Lingua della carta", selection: $cardLanguage) {
                ForEach(AppSettings.cardLanguages, id: \.code) { Text("\($0.flag) \($0.name)").tag($0.code) }
            }
            .pickerStyle(.navigationLink)
        } header: {
            Text("Lingua")
        } footer: {
            Text("Il valore si calcola solo con prezzi di carte in questa lingua.")
        }
        Section("Versione") {
            Picker("Variante", selection: $variant) {
                ForEach(availableVariants) { Text($0.displayName).tag($0.rawValue) }
            }
            Toggle("Carta gradata", isOn: $isGraded.animation())
            if !isGraded {
                Picker("Condizione", selection: $condition) {
                    ForEach(CardCondition.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
            }
            if isGraded {
                Picker("Ente", selection: $company) {
                    ForEach(Grading.companies, id: \.self) { Text($0) }
                }
                Picker("Voto", selection: $grade) {
                    ForEach(Self.grades, id: \.self) { Text($0) }
                }
            }
        }
        Section {
            Stepper("Quantità: \(quantity)", value: $quantity, in: 1...999)
            HStack {
                Text("Prezzo pagato (cad.)")
                Spacer()
                TextField(currency, text: $purchaseText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 120)
            }
            Toggle("Solo wishlist (non la possiedo)", isOn: $isWishlist)
        } footer: {
            if isGraded {
                Text("Per le carte gradate il valore si basa sugli annunci con lo stesso ente e voto.")
            } else if condition != CardCondition.nearMint.rawValue && condition != CardCondition.mint.rawValue {
                Text("Il prezzo usa gli annunci in questa condizione; se non ce ne sono, il prezzo Near Mint viene scontato in base alla condizione (es. EX −15%, PL −55%).")
            }
        }
    }
}

/// Soglie di prezzo: notifica quando il valore di una copia sale sopra o scende sotto.
struct PriceAlertSection<Target: PriceAlertTarget>: View {
    @Bindable var card: Target
    var onEdit: () -> Void
    @Environment(AppSettings.self) private var settings

    private var hasAlert: Bool { card.alertAbove != nil || card.alertBelow != nil }

    var body: some View {
        Section {
            if hasAlert {
                if let above = card.alertAbove {
                    alertRow("Se sale sopra", value: above, icon: "arrow.up.circle.fill", color: Theme.gain)
                }
                if let below = card.alertBelow {
                    alertRow("Se scende sotto", value: below, icon: "arrow.down.circle.fill", color: Theme.loss)
                }
                Button("Modifica avviso", action: onEdit)
            } else {
                Button(action: onEdit) {
                    Label("Imposta un avviso di prezzo", systemImage: "bell.badge")
                }
            }
        } header: {
            Text("Avviso di prezzo")
        } footer: {
            Text("Ricevi una notifica quando il valore supera o scende sotto la cifra scelta. Controllato a ogni aggiornamento dei prezzi.")
        }
    }

    private func alertRow(_ title: String, value: Double, icon: String, color: Color) -> some View {
        HStack {
            Label(title, systemImage: icon).foregroundStyle(color)
            Spacer()
            Text(settings.money(value)).fontWeight(.semibold).monospacedDigit()
        }
    }
}

/// Schermata per impostare l'avviso: interruttori, cifra con scorciatoie in percentuale, tasto "Fine" sulla tastiera.
struct PriceAlertEditor<Target: PriceAlertTarget>: View {
    @Bindable var card: Target
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings

    @State private var aboveOn = false
    @State private var belowOn = false
    @State private var aboveText = ""
    @State private var belowText = ""
    @FocusState private var focused: Field?
    @State private var didLoad = false

    enum Field { case above, below }

    private var current: Double? { card.currentValue }

    var body: some View {
        NavigationStack {
            Form {
                if let current {
                    Section {
                        LabeledContent("Valore attuale") {
                            Text(settings.money(current, card.currency)).fontWeight(.bold).monospacedDigit()
                        }
                    }
                }
                Section {
                    Toggle(isOn: $aboveOn.animation()) {
                        Label("Avvisami se sale sopra", systemImage: "arrow.up.circle.fill").foregroundStyle(Theme.gain)
                    }
                    if aboveOn {
                        amountField(text: $aboveText, field: .above)
                        quickButtons(percents: [10, 25, 50], text: $aboveText)
                    }
                }
                Section {
                    Toggle(isOn: $belowOn.animation()) {
                        Label("Avvisami se scende sotto", systemImage: "arrow.down.circle.fill").foregroundStyle(Theme.loss)
                    }
                    if belowOn {
                        amountField(text: $belowText, field: .below)
                        quickButtons(percents: [-10, -25, -50], text: $belowText)
                    }
                } footer: {
                    if let error = validationError {
                        Text(error).foregroundStyle(.orange)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Avviso di prezzo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") { save() }.disabled(validationError != nil)
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                aboveOn = card.alertAbove != nil
                belowOn = card.alertBelow != nil
                aboveText = card.alertAbove.map(format) ?? suggested(25)
                belowText = card.alertBelow.map(format) ?? suggested(-25)
            }
        }
    }

    private func amountField(text: Binding<String>, field: Field) -> some View {
        HStack {
            Text("Cifra")
            Spacer()
            TextField("0,00", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .focused($focused, equals: field)
                .font(.body.monospacedDigit().weight(.semibold))
                .frame(maxWidth: 140)
            Text(settings.currency).foregroundStyle(.secondary)
        }
    }

    /// Scorciatoie: +10%, +25%... rispetto al valore attuale.
    @ViewBuilder
    private func quickButtons(percents: [Int], text: Binding<String>) -> some View {
        if current != nil {
            HStack(spacing: 8) {
                ForEach(percents, id: \.self) { percent in
                    let selected = text.wrappedValue == suggested(percent)
                    Button {
                        text.wrappedValue = suggested(percent)
                        focused = nil
                    } label: {
                        Text("\(percent > 0 ? "+" : "")\(percent)%")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(selected ? .white : Theme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(selected ? AnyShapeStyle(Theme.heroGradient) : AnyShapeStyle(Theme.accentSoft),
                                        in: Capsule())
                    }
                    // "borderless": in una riga di lista ogni pulsante risponde solo al proprio tocco.
                    .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func suggested(_ percent: Int) -> String {
        guard let current else { return "" }
        return format(current * (1 + Double(percent) / 100))
    }

    private func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)).locale(.app))
    }

    private func parse(_ text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        // "1.234,50" (italiano) → 1234.50; "12.5" senza virgola → 12.5.
        if cleaned.contains(",") { cleaned = cleaned.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        return Double(cleaned).flatMap { $0 > 0 ? $0 : nil }
    }

    private var validationError: String? {
        if aboveOn && parse(aboveText) == nil { return "Scrivi una cifra valida per l'avviso al rialzo." }
        if belowOn && parse(belowText) == nil { return "Scrivi una cifra valida per l'avviso al ribasso." }
        if aboveOn, belowOn, let a = parse(aboveText), let b = parse(belowText), b >= a {
            return "La cifra \"sotto\" deve essere più bassa di quella \"sopra\"."
        }
        return nil
    }

    private func save() {
        let wasEmpty = card.alertAbove == nil && card.alertBelow == nil
        card.alertAbove = aboveOn ? parse(aboveText) : nil
        card.alertBelow = belowOn ? parse(belowText) : nil
        card.alertTriggeredAt = nil
        try? context.save()
        if wasEmpty && (card.alertAbove != nil || card.alertBelow != nil) {
            Task { await PriceRefresher.requestNotificationPermission() }
        }
        dismiss()
    }
}


/// Grafico dell'andamento di una carta o di un sigillato: tocca un giorno per vederne il prezzo,
/// sotto minimo, massimo e variazione a 30 giorni.
struct PriceHistorySection: View {
    var points: [(date: Date, value: Double)]
    var purchasePrice: Double?
    var currency: String
    var change30: Double?
    @Environment(AppSettings.self) private var settings
    @State private var selectedDate: Date?

    var body: some View {
        if points.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                if let point = selectedPoint {
                    HStack {
                        Text(point.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(.app)))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(settings.money(point.value, currency)).fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.footnote)
                }
                chart
                let values = points.map(\.value)
                HStack(spacing: 8) {
                    StatTile(title: "Minimo", value: settings.money(values.min() ?? 0, currency))
                    StatTile(title: "Massimo", value: settings.money(values.max() ?? 0, currency))
                    StatTile(title: "30 giorni", value: change30.map(CardDetailView.percent) ?? "—",
                             tint: (change30 ?? 0) >= 0 ? Theme.gain : Theme.loss)
                }
            }
            .padding(.vertical, 6)
        } else {
            Label("Il grafico si riempie da solo con gli aggiornamenti dei prezzi dei prossimi giorni.",
                  systemImage: "chart.xyaxis.line")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var selectedPoint: (date: Date, value: Double)? {
        guard let selectedDate else { return nil }
        return points.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
    }

    private var chart: some View {
        Chart {
            ForEach(points, id: \.date) { point in
                LineMark(x: .value("Data", point.date), y: .value("Valore", point.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Theme.accent)
                AreaMark(x: .value("Data", point.date), y: .value("Valore", point.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(.linearGradient(colors: [Theme.accent.opacity(0.3), .clear], startPoint: .top, endPoint: .bottom))
            }
            if let purchasePrice {
                RuleMark(y: .value("Pagato", purchasePrice))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("Pagato").font(.caption2).foregroundStyle(.secondary)
                    }
            }
            if let point = selectedPoint {
                RuleMark(x: .value("Selezione", point.date)).foregroundStyle(.secondary.opacity(0.5))
                PointMark(x: .value("Data", point.date), y: .value("Valore", point.value)).foregroundStyle(Theme.accent)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $selectedDate)
        .frame(height: 180)
    }
}

/// Pulsante verso un sito per comprare (Cardmarket, CardTrader).
struct MarketButton: View {
    var title: String
    var color: Color
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            Image(systemName: "arrow.up.right").font(.caption.weight(.bold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .background(color.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    static let cardmarketColor = Color(red: 0.07, green: 0.30, blue: 0.62)
    static let cardTraderColor = Color(red: 0.0, green: 0.55, blue: 0.53)
}

/// Riquadro "La tua copia": quantità con − / +, valore / pagato / guadagno, note e due azioni.
struct CopySummaryCard: View {
    @Binding var quantity: Int
    var totalValue: Double?
    var totalCost: Double?
    var currency: String
    var notes: String
    var onEdit: () -> Void
    var onAddCopy: () -> Void
    var onQuantityChange: () -> Void = {}
    /// Solo nei profili Scalper: "Segna come venduta".
    var onSell: (() -> Void)? = nil
    /// Con più profili: "Sposta" in un altro profilo.
    var onMove: (() -> Void)? = nil
    @Environment(AppSettings.self) private var settings

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("Quantità", systemImage: "square.stack").font(.subheadline.weight(.semibold))
                Spacer()
                HStack(spacing: 0) {
                    Button { change(-1) } label: { Image(systemName: "minus").frame(width: 38, height: 34) }
                        .disabled(quantity <= 1)
                    Text("\(quantity)").font(.headline.monospacedDigit()).frame(minWidth: 28)
                    Button { change(1) } label: { Image(systemName: "plus").frame(width: 38, height: 34) }
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Theme.accent)
                .buttonStyle(.borderless)
                .background(Theme.accentSoft, in: Capsule())
            }

            HStack(spacing: 0) {
                stat("Valore", totalValue.map { settings.money($0, currency) } ?? "—")
                Divider().frame(height: 30)
                stat("Pagato", totalCost.map { settings.money($0, settings.currency) } ?? "—")
                Divider().frame(height: 30)
                if let value = totalValue, let cost = totalCost, cost > 0 {
                    let profit = value - cost
                    stat("Guadagno", (profit >= 0 ? "+" : "") + settings.money(profit, currency),
                         tint: profit >= 0 ? Theme.gain : Theme.loss)
                } else {
                    stat("Guadagno", "—")
                }
            }
            .padding(.vertical, 10)
            .background(Color(.systemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if !notes.isEmpty {
                Label(notes, systemImage: "note.text")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                action("Modifica", icon: "slider.horizontal.3", onEdit)
                action("Altra copia", icon: "plus.square.on.square", onAddCopy)
                if let onMove { action("Sposta", icon: "arrow.left.arrow.right", onMove) }
            }

            if let onSell {
                Button(action: onSell) {
                    Label("Segna come venduta", systemImage: "dollarsign.arrow.circlepath")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func change(_ delta: Int) {
        quantity = max(1, quantity + delta)
        onQuantityChange()
    }

    private func stat(_ title: String, _ value: String, tint: Color = .primary, detail: String? = nil) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.bold)).foregroundStyle(tint)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let detail {
                Text(detail).font(.caption2).foregroundStyle(tint.opacity(0.8)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func action(_ title: String, icon: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.body.weight(.semibold))
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
            }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(Theme.accent)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        // In una riga di lista ogni pulsante risponde solo al proprio tocco.
        .buttonStyle(.borderless)
    }
}
