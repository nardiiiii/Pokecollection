import SwiftData
import SwiftUI

/// Quanto hai speso e quanto stai guadagnando: prezzi per carta + spese extra (box, lotti...).
struct InvestmentsView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppSettings.self) private var settings
    @Query private var cards: [OwnedCard]
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query private var sealedItems: [SealedItem]

    @State private var editing: Expense?
    @State private var showNew = false
    /// Parte mostrata: tutto, solo carte o solo sigillati.
    @State private var scope: InvestmentScope

    init(initialScope: InvestmentScope = .all) {
        _scope = State(initialValue: initialScope)
    }

    private var summary: InvestmentSummary {
        InvestmentSummary(cards: cards, expenses: expenses, sealed: sealedItems, scope: scope)
    }
    private var visibleExpenses: [Expense] {
        switch scope {
        case .all: expenses
        case .cards: expenses.filter { $0.category == .cards }
        case .sealed: expenses.filter { $0.category == .sealed }
        }
    }
    private var pricedCards: [OwnedCard] {
        guard scope != .sealed else { return [] }
        return cards.filter { !$0.isWishlist && $0.purchasePrice != nil }.sorted { ($0.totalCost ?? 0) > ($1.totalCost ?? 0) }
    }
    private var pricedSealed: [SealedItem] {
        guard scope != .cards else { return [] }
        return sealedItems.filter { !$0.isWishlist && $0.purchasePrice != nil }
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    PillPicker(selection: $scope, options: [(.all, "Tutto"), (.cards, "Carte"), (.sealed, "Sigillati")])
                    summaryCard
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section {
                Button { showNew = true } label: {
                    Label("Aggiungi una spesa", systemImage: "plus.circle.fill").font(.body.weight(.semibold))
                }
                ForEach(visibleExpenses) { expense in
                    Button { editing = expense } label: { ExpenseRow(expense: expense) }
                        .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    let list = visibleExpenses
                    for index in offsets { context.delete(list[index]) }
                    try? context.save()
                }
            } header: {
                HStack {
                    Text("Spese extra")
                    Spacer()
                    Text(settings.money(summary.expenses)).monospacedDigit()
                }
            } footer: {
                Text("Box, ETB, buste o lotti di cui non conosci il prezzo dei singoli pezzi. Ogni spesa conta per le carte o per i sigillati: lo scegli quando la modifichi.")
            }

            Section {
                if pricedCards.isEmpty && pricedSealed.isEmpty {
                    Text("Nessuna carta con prezzo pagato. Puoi indicarlo nella scheda della carta → Modifica.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(pricedSealed) { item in
                    HStack {
                        SealedThumb(item: item, cornerRadius: 5).frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).font(.subheadline).lineLimit(1)
                            Text(item.quantity > 1 ? "\(item.quantity) × \(settings.money(item.purchasePrice ?? 0))" : item.kind.displayName)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(settings.money(item.totalCost ?? 0)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                }
                ForEach(pricedCards) { card in
                    HStack {
                        CardImage(url: card.thumbnailURL, cornerRadius: 3).frame(width: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(card.name).font(.subheadline).lineLimit(1)
                            Text(card.quantity > 1 ? "\(card.quantity) × \(settings.money(card.purchasePrice ?? 0))" : card.setName)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(settings.money(card.totalCost ?? 0)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                }
            } header: {
                HStack {
                    Text("Prezzi pagati · \(summary.cardsWithPrice)")
                    Spacer()
                    Text(settings.money(summary.cardCosts)).monospacedDigit()
                }
            }
        }
        .navigationTitle("Investimenti")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showNew) { NavigationStack { ExpenseEditor(expense: nil, defaultCategory: scope == .sealed ? .sealed : .cards) } }
        .sheet(item: $editing) { expense in NavigationStack { ExpenseEditor(expense: expense) } }
    }

    private var summaryCard: some View {
        let s = summary
        let positive = s.profit >= 0
        return VStack(alignment: .leading, spacing: 14) {
            Text(positive ? "Guadagno" : "Perdita").font(.subheadline).foregroundStyle(.white.opacity(0.8))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text((positive ? "+" : "") + settings.money(s.profit))
                    .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                if let percent = s.profitPercent, !settings.hideValues {
                    Text(percent.percent)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.white.opacity(0.18), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            HStack(spacing: 8) {
                StatTile(title: "Valore", value: settings.money(s.value), onGradient: true)
                StatTile(title: "Investito", value: settings.money(s.invested), onGradient: true)
            }
            Text(scope == .all ? "Valore di carte e sigillati − (prezzi pagati + spese extra)"
                 : scope == .cards ? "Valore delle carte − (prezzi pagati + spese extra delle carte)"
                 : "Valore dei sigillati − (prezzi pagati + spese extra dei sigillati)")
                .font(.caption2).foregroundStyle(.white.opacity(0.75))
        }
        .padding(18)
        .background(HeroBackground())
    }
}

struct ExpenseRow: View {
    var expense: Expense
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: expense.kind.icon)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(expense.title.isEmpty ? expense.kind.displayName : expense.title).font(.subheadline.weight(.semibold))
                Text("\(expense.category.displayName) · \(expense.kind.displayName) · \(expense.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(.app)))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(settings.money(expense.amount)).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .contentShape(Rectangle())
    }
}

/// Crea o modifica una spesa extra.
struct ExpenseEditor: View {
    var expense: Expense?
    /// Per una spesa nuova: carte o sigillati, secondo la parte da cui la aggiungi.
    var defaultCategory: ExpenseCategory = .cards
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings

    @State private var kind: ExpenseKind = .box
    @State private var title = ""
    @State private var amountText = ""
    @State private var date = Date.now
    @State private var note = ""
    @State private var category: ExpenseCategory = .cards
    @State private var didLoad = false

    private var amount: Double? { Double(amountText.replacingOccurrences(of: ",", with: ".")) }

    var body: some View {
        Form {
            Section {
                Picker("Riferita a", selection: $category) {
                    ForEach(ExpenseCategory.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Riferita a")
            } footer: {
                Text("Conta nell'investito delle carte o dei sigillati.")
            }
            Section {
                Picker("Tipo", selection: $kind) {
                    ForEach(ExpenseKind.allCases) { Label($0.displayName, systemImage: $0.icon).tag($0) }
                }
                TextField("Descrizione (es. Box Dominio Delta)", text: $title)
                HStack {
                    Text("Importo")
                    Spacer()
                    TextField(settings.currency, text: $amountText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 140)
                }
                DatePicker("Data", selection: $date, displayedComponents: .date)
                    .environment(\.locale, .app)
            }
            Section("Note") {
                TextField("Facoltative", text: $note, axis: .vertical)
            }
            if let expense {
                Section {
                    Button("Elimina spesa", role: .destructive) {
                        context.delete(expense)
                        try? context.save()
                        dismiss()
                    }
                }
            }
        }
        .navigationTitle(expense == nil ? "Nuova spesa" : "Modifica spesa")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Salva") { save() }.disabled(amount == nil)
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            category = defaultCategory
            guard let expense else { return }
            category = expense.category
            kind = expense.kind
            title = expense.title
            amountText = String(format: "%.2f", expense.amount)
            date = expense.date
            note = expense.note
        }
    }

    private func save() {
        guard let amount else { return }
        let target = expense ?? Expense(title: title, amount: amount, date: date, kind: kind)
        target.title = title.trimmingCharacters(in: .whitespaces)
        target.amount = amount
        target.date = date
        target.kind = kind
        target.category = category
        target.note = note
        if expense == nil { context.insert(target) }
        try? context.save()
        dismiss()
    }
}
