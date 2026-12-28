import SwiftData
import SwiftUI

// MARK: - Vendere (profili Scalper)

/// "Segna come venduta": quante copie, a quanto, commissioni e spedizione, data. Le copie vendute
/// escono dal magazzino e finiscono tra i Venduti con il guadagno reale.
struct SellSheet: View {
    /// Carta o sigillato da vendere (uno dei due).
    var card: OwnedCard?
    var sealed: SealedItem?
    /// Chiamato dopo il salvataggio; `fullySold` = non ne resta nessuna copia (la scheda va chiusa).
    var onSold: (_ fullySold: Bool) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings

    @State private var quantity = 1
    @State private var priceText = ""
    @State private var feesText = ""
    @State private var date = Date.now
    @State private var notes = ""
    @State private var didLoad = false

    private var available: Int { card?.quantity ?? sealed?.quantity ?? 1 }
    private var unitCost: Double? { card?.purchasePrice ?? sealed?.purchasePrice }
    private var marketValue: Double? { card?.currentValue ?? sealed?.currentValue }
    private var name: String { card?.name ?? sealed?.name ?? "" }

    private func parse(_ text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        if cleaned.contains(",") { cleaned = cleaned.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        return Double(cleaned)
    }
    private var unitPrice: Double? { parse(priceText).flatMap { $0 >= 0 ? $0 : nil } }
    private var fees: Double { parse(feesText) ?? 0 }
    private var revenue: Double? { unitPrice.map { $0 * Double(quantity) } }
    private var cost: Double? { unitCost.map { $0 * Double(quantity) } }
    private var profit: Double? {
        guard let revenue, let cost else { return nil }
        return revenue - fees - cost
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if available > 1 {
                        Stepper("Copie vendute: \(quantity) di \(available)", value: $quantity, in: 1...available)
                    }
                    amountRow("Prezzo di vendita (cad.)", text: $priceText)
                    amountRow("Commissioni e spedizione", text: $feesText)
                    DatePicker("Data", selection: $date, displayedComponents: .date)
                        .environment(\.locale, .app)
                } header: {
                    Text(name)
                } footer: {
                    if let marketValue {
                        Text("Valore di mercato attuale: \(settings.money(marketValue)) a copia.")
                    }
                }

                Section("Riepilogo") {
                    LabeledContent("Incasso", value: revenue.map { settings.money($0) } ?? "—")
                    if fees > 0 { LabeledContent("Commissioni", value: "−" + settings.money(fees)) }
                    LabeledContent("Pagato", value: cost.map { settings.money($0) } ?? "non indicato")
                    LabeledContent("Guadagno") {
                        if let profit {
                            Text((profit >= 0 ? "+" : "") + settings.money(profit))
                                .fontWeight(.bold)
                                .foregroundStyle(profit >= 0 ? Theme.gain : Theme.loss)
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Note") {
                    TextField("Facoltative (es. venduta su Vinted)", text: $notes, axis: .vertical)
                }
            }
            .navigationTitle("Segna come venduta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Venduta") { save() }.disabled(unitPrice == nil)
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                quantity = 1
                priceText = marketValue.map { $0.formatted(.number.precision(.fractionLength(2)).locale(.app)) } ?? ""
            }
        }
    }

    private func amountRow(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0,00", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
            Text(settings.currency).foregroundStyle(.secondary)
        }
    }

    private func save() {
        guard let revenue else { return }
        let sale: Sale
        if let card {
            sale = Sale(itemKind: "card", name: card.name)
            sale.setName = card.setName
            sale.detail = [card.numberText, card.grading?.displayName ?? card.condition.shortName].joined(separator: " · ")
            sale.imageURL = card.imageURL?.absoluteString
            sale.language = card.cardLanguage
            sale.cardID = card.cardID
            sale.currency = card.currency
            sale.itemUUID = card.uuid
            sale.itemData = try? JSONEncoder().encode(CardBackup(card))
        } else if let sealed {
            sale = Sale(itemKind: "sealed", name: sealed.name)
            sale.setName = sealed.setName
            sale.detail = sealed.kind.displayName
            sale.imageURL = sealed.imageURL
            sale.photo = sealed.photo
            sale.language = sealed.language
            sale.currency = sealed.currency
            sale.itemUUID = sealed.uuid
            sale.itemData = try? JSONEncoder().encode(SealedBackup(sealed))
        } else { return }
        sale.quantity = quantity
        sale.salePrice = revenue
        sale.fees = fees
        sale.purchaseCost = cost
        sale.marketValue = marketValue
        sale.soldAt = date
        sale.notes = notes.trimmingCharacters(in: .whitespaces)
        context.insert(sale)

        let fullySold = quantity >= available
        if !fullySold {
            if let card { card.quantity -= quantity }
            if let sealed { sealed.quantity -= quantity }
        }
        try? context.save()
        dismiss()
        onSold(fullySold)
    }
}

// MARK: - Riepilogo vendite

struct SalesSummary {
    var revenue: Double = 0
    var fees: Double = 0
    var profit: Double = 0
    var count: Int = 0
    /// Vendite senza prezzo pagato: non entrano nel guadagno.
    var withoutCost: Int = 0

    init(_ sales: [Sale], since: Date? = nil) {
        for sale in sales where since.map({ sale.soldAt >= $0 }) ?? true {
            revenue += sale.salePrice
            fees += sale.fees
            count += sale.quantity
            if let p = sale.profit { profit += p } else { withoutCost += 1 }
        }
    }
}

/// Riquadro rosso delle vendite (Collezione › Venduti), come quello del valore.
struct SalesHeroCard: View {
    var sales: [Sale]
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let all = SalesSummary(sales)
        let month = SalesSummary(sales, since: Calendar.current.date(byAdding: .day, value: -30, to: .now))
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Guadagno dalle vendite", systemImage: "dollarsign.arrow.circlepath")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                Text((all.profit >= 0 ? "+" : "") + settings.money(all.profit))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Text("Ultimi 30 giorni: \((month.profit >= 0 ? "+" : "") + settings.money(month.profit)) su \(month.count) vendite")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
            }
            HStack(spacing: 8) {
                StatTile(title: "Vendute", value: "\(all.count)", onGradient: true)
                StatTile(title: "Incasso", value: settings.money(all.revenue), onGradient: true)
                StatTile(title: "Commissioni", value: settings.money(all.fees), onGradient: true)
            }
            if all.withoutCost > 0 {
                Text("\(all.withoutCost) vendite senza prezzo pagato non sono nel guadagno.")
                    .font(.caption2).foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(18)
        .background(HeroBackground())
    }
}

/// Riga di una vendita.
struct SaleRow: View {
    var sale: Sale
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let data = sale.photo, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else if sale.itemKind == "sealed" {
                    CutoutImage(url: sale.imageURLValue, padding: 2) { Color(.tertiarySystemFill) }
                } else {
                    CardImage(url: sale.imageURLValue, cornerRadius: 4)
                }
            }
            .frame(width: 40, height: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(sale.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text([sale.setName, sale.quantity > 1 ? "×\(sale.quantity)" : nil]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(sale.soldAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(.app)))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                Text(settings.money(sale.salePrice, sale.currency)).font(.subheadline.weight(.bold)).monospacedDigit()
                if let profit = sale.profit {
                    Text((profit >= 0 ? "+" : "") + settings.money(profit, sale.currency))
                        .font(.caption.weight(.bold)).monospacedDigit()
                        .foregroundStyle(profit >= 0 ? Theme.gain : Theme.loss)
                }
            }
            .fixedSize()
        }
    }
}

/// Modifica o elimina una vendita.
struct SaleEditor: View {
    @Bindable var sale: Sale
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings
    @State private var priceText = ""
    @State private var feesText = ""
    @State private var costText = ""
    @State private var didLoad = false
    @State private var confirmUndo = false

    private func parse(_ text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        if cleaned.contains(",") { cleaned = cleaned.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
        return Double(cleaned)
    }
    private func format(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2)).locale(.app)) }

    var body: some View {
        NavigationStack {
            Form {
                Section(sale.name) {
                    row("Incasso totale", $priceText)
                    row("Commissioni e spedizione", $feesText)
                    row("Pagato in totale", $costText)
                    DatePicker("Data", selection: $sale.soldAt, displayedComponents: .date).environment(\.locale, .app)
                    if sale.quantity > 1 { LabeledContent("Copie", value: "\(sale.quantity)") }
                }
                Section("Note") { TextField("Facoltative", text: $sale.notes, axis: .vertical) }
                Section {
                    Button(role: .destructive) { confirmUndo = true } label: {
                        Label("Elimina vendita", systemImage: "arrow.uturn.backward")
                    }
                } footer: {
                    Text(sale.itemKind == "card"
                         ? "La carta torna tra quelle che possiedi, com'era prima della vendita."
                         : "Il prodotto torna tra quelli che possiedi, com'era prima della vendita.")
                }
            }
            .navigationTitle("Vendita")
            .confirmationDialog("Eliminare questa vendita?", isPresented: $confirmUndo, titleVisibility: .visible) {
                Button(sale.quantity > 1 ? "Elimina e rimetti le \(sale.quantity) copie in magazzino" : "Elimina e rimetti in magazzino",
                       role: .destructive) {
                    sale.undo(in: context)
                    dismiss()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") {
                        sale.salePrice = parse(priceText) ?? sale.salePrice
                        sale.fees = parse(feesText) ?? 0
                        sale.purchaseCost = parse(costText)
                        try? context.save()
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                priceText = format(sale.salePrice)
                feesText = sale.fees > 0 ? format(sale.fees) : ""
                costText = sale.purchaseCost.map(format) ?? ""
            }
        }
    }

    private func row(_ title: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0,00", text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 110)
            Text(settings.currency).foregroundStyle(.secondary)
        }
    }
}

/// Riquadro della Home per i profili Scalper: guadagno dalle vendite, tocca per aprire i Venduti.
struct SalesHomeCard: View {
    var sales: [Sale]
    var onOpen: () -> Void
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let all = SalesSummary(sales)
        let month = SalesSummary(sales, since: Calendar.current.date(byAdding: .day, value: -30, to: .now))
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Vendite", systemImage: "dollarsign.arrow.circlepath").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                }
                HStack(spacing: 0) {
                    stat("Guadagno", (all.profit >= 0 ? "+" : "") + settings.money(all.profit),
                         tint: all.profit >= 0 ? Theme.gain : Theme.loss)
                    Divider().frame(height: 30)
                    stat("Incasso", settings.money(all.revenue))
                    Divider().frame(height: 30)
                    stat("30 giorni", "\(month.count) vendute")
                }
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func stat(_ title: String, _ value: String, tint: Color = .primary) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.bold)).foregroundStyle(tint)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }
}
