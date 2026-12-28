import CardPriceKit
import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Query private var cards: [OwnedCard]

    @State private var testResult: String?
    @State private var isTesting = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("Generale") {
                    Picker("Valuta", selection: $settings.currency) {
                        ForEach(AppSettings.currencies, id: \.self) { Text($0) }
                    }
                    Picker("Lingua catalogo", selection: $settings.catalogLanguage) {
                        Text("Italiano").tag(CatalogLanguage.it)
                        Text("Inglese").tag(CatalogLanguage.en)
                        Text("Francese").tag(CatalogLanguage.fr)
                        Text("Tedesco").tag(CatalogLanguage.de)
                        Text("Spagnolo").tag(CatalogLanguage.es)
                    }
                    Picker("Lingua predefinita carte", selection: $settings.defaultCardLanguage) {
                        ForEach(AppSettings.cardLanguages, id: \.code) { Text("\($0.flag) \($0.name)").tag($0.code) }
                    }
                    Picker("Aggiornamento automatico", selection: $settings.autoRefreshHours) {
                        Text("Mai").tag(0)
                        Text("Ogni 6 ore").tag(6)
                        Text("Ogni 12 ore").tag(12)
                        Text("Ogni giorno").tag(24)
                    }
                }

                Section {
                    SecureField("Token API", text: $settings.cardTraderToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Link("Dove trovo il token?", destination: URL(string: "https://www.cardtrader.com/it/docs/api")!)
                } header: {
                    Text("CardTrader")
                } footer: {
                    Text("Su cardtrader.com: Impostazioni → API → genera il token. Gratuito.")
                }

                Section {
                    Button {
                        Task { await testSources() }
                    } label: {
                        HStack {
                            Text("Prova le fonti con una carta")
                            if isTesting { Spacer(); ProgressView() }
                        }
                    }
                    if let testResult {
                        Text(testResult).font(.caption.monospaced())
                    }
                }

                BackupSection()

                Section("Dati") {
                    ShareLink(item: CSVExport.file(for: cards), preview: SharePreview("Collezione.csv")) {
                        Label("Esporta collezione (CSV)", systemImage: "square.and.arrow.up")
                    }
                    LabeledContent("Carte salvate", value: "\(cards.count)")
                    if let last = settings.lastFullRefresh {
                        LabeledContent("Ultimo aggiornamento", value: last.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(.app)))
                    }
                }

                Section {
                    Text("Dati carte e prezzi Cardmarket da TCGdex. Cambi valuta BCE da Frankfurter. App per uso personale, non affiliata a The Pokémon Company, Cardmarket o CardTrader.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Impostazioni")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                    }
                    .accessibilityLabel("Chiudi")
                }
            }
        }
    }

    /// Prova tutte le fonti su una carta nota (Charizard VMAX, Fiamme Oscure) nella tua lingua predefinita.
    private func testSources() async {
        isTesting = true
        defer { isTesting = false }
        do {
            let request = PriceRequest(cardID: "swsh3-20", variant: .holo, cardLanguage: settings.defaultCardLanguage)
            let (card, estimate) = try await settings.makePriceService().estimate(request, settings: settings.priceSettings)
            var lines = ["\(card.name) (\(AppSettings.languageName(settings.defaultCardLanguage))) → \(estimate.value.money(estimate.currency))"]
            lines += estimate.quotes.map { "✓ \($0.source.displayName): \($0.amount.money($0.currency))\($0.languageNote.map { " · " + $0 } ?? "")" }
            lines += estimate.discarded.map { "~ \($0.source.displayName): scartato" }
            lines += estimate.failures.map { "✗ \(PriceSourceID(rawValue: $0.key)?.displayName ?? $0.key): \($0.value)" }
            for source in AppSettings.priceSources.sorted(by: { $0.rawValue < $1.rawValue }) where !settings.isConfigured(source) {
                lines.append("– \(source.displayName): non configurato")
            }
            testResult = lines.joined(separator: "\n")
        } catch {
            testResult = "Errore: \(error.localizedDescription)"
        }
    }

}

enum CSVExport {
    static func file(for cards: [OwnedCard]) -> URL {
        var rows = ["nome;set;numero;variante;gradata;lingua;quantita;valore_cad;valore_tot;pagato_cad;valuta;wishlist;id"]
        for c in cards.sorted(by: { $0.setName < $1.setName }) {
            let fields: [String] = [
                c.name, c.setName, c.numberText, c.variant.displayName, c.grading?.displayName ?? "", c.cardLanguage,
                "\(c.quantity)", c.currentValue.map { String(format: "%.2f", $0) } ?? "",
                String(format: "%.2f", c.totalValue), c.purchasePrice.map { String(format: "%.2f", $0) } ?? "",
                c.currency, c.isWishlist ? "si" : "no", c.cardID,
            ]
            rows.append(fields.map { $0.replacingOccurrences(of: ";", with: ",") }.joined(separator: ";"))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "Collezione.csv")
        try? rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
