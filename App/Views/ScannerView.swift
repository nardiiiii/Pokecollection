import CardPriceKit
import PhotosUI
import SwiftUI
import VisionKit

/// Scanner: inquadra la carta, scatta (anche da solo quando legge il numero), riconosce nome, numero,
/// sigla del set e lingua con Vision e cerca la carta nel catalogo. Mostra le carte trovate da confermare.
struct ScannerView: View {
    /// Ricerca testuale (se l'utente corregge a mano nome/numero).
    var onDetected: (String) -> Void
    /// Carta scelta tra i risultati + lingua letta sulla carta.
    var onSelect: (CardSummary, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppSettings.self) private var settings

    private enum Phase: Equatable { case camera, analyzing, results }

    @State private var phase = Phase.camera
    @State private var captured: UIImage?
    @State private var scan = ScannedCard()
    @State private var matches: [CardMatcher.Match] = []
    @State private var manualName = ""
    @State private var manualNumber = ""
    @State private var captureRequest = 0
    @State private var photoItem: PhotosPickerItem?
    @State private var liveHint = "Inquadra tutta la carta dentro la cornice"

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .camera: cameraView
                case .analyzing: analyzingView
                case .results: resultsView
                }
            }
            .navigationTitle("Scansiona carta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("Da foto", systemImage: "photo.on.rectangle")
                    }
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        await analyze(image)
                    }
                    photoItem = nil
                }
            }
        }
    }

    // MARK: - Fotocamera

    @ViewBuilder
    private var cameraView: some View {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            ZStack {
                LiveCardCamera(captureRequest: captureRequest,
                               onNumberSeen: { liveHint = "Numero letto: tieni ferma la carta…" },
                               onCapture: { image, hints in Task { await analyze(image, liveHints: hints) } })
                    .ignoresSafeArea()
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, dash: [12, 8]))
                    .aspectRatio(63.0 / 88.0, contentMode: .fit)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 90)
                    .allowsHitTesting(false)
                VStack {
                    Text(liveHint)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 12)
                    Spacer()
                    Button { captureRequest += 1 } label: {
                        ZStack {
                            Circle().fill(.white).frame(width: 72, height: 72)
                            Circle().strokeBorder(.black.opacity(0.2), lineWidth: 3).frame(width: 62, height: 62)
                        }
                    }
                    .accessibilityLabel("Scatta")
                    Text("Scatta o aspetta: quando legge il numero scatta da solo")
                        .font(.caption).foregroundStyle(.white)
                        .padding(.top, 6).padding(.bottom, 24)
                        .shadow(radius: 3)
                }
            }
        } else {
            ContentUnavailableView {
                Label("Fotocamera non disponibile", systemImage: "camera.fill")
            } description: {
                Text("Consenti l'accesso alla fotocamera in Impostazioni › Pokècollection, oppure usa \"Da foto\" in alto.")
            }
        }
    }

    private var analyzingView: some View {
        VStack(spacing: 20) {
            if let captured {
                Image(uiImage: captured).resizable().scaledToFit().frame(maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            ProgressView("Riconosco la carta…")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Risultati

    private var resultsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                readSummary
                if let best = matches.first {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(best.confidence >= 0.75 ? "Carta trovata" : "Forse è questa").font(.headline)
                        Button { onSelect(best.card, scan.language) } label: { bestRow(best) }
                            .buttonStyle(.plain)
                    }
                    let others = Array(matches.dropFirst().prefix(12))
                    if !others.isEmpty {
                        Text("Altre possibilità").font(.headline)
                        CardGrid(cards: others.map(\.card), ownedIDs: []) { card in onSelect(card, scan.language) }
                    }
                } else {
                    ContentUnavailableView("Nessuna carta riconosciuta", systemImage: "questionmark.square.dashed",
                                           description: Text("Riprova con più luce e la carta dritta, oppure scrivi nome e numero qui sotto."))
                }
                manualSearch
                Button {
                    matches = []
                    liveHint = "Inquadra tutta la carta dentro la cornice"
                    phase = .camera
                } label: {
                    Label("Scansiona di nuovo", systemImage: "camera.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding()
        }
    }

    private var readSummary: some View {
        HStack(spacing: 12) {
            if let captured {
                Image(uiImage: captured).resizable().scaledToFill().frame(width: 54, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Letto sulla carta").font(.caption).foregroundStyle(.secondary)
                Text(scan.name ?? "nome non letto").font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    if let number = scan.number { Text("N° \(number)\(scan.total.map { "/\($0)" } ?? "")") }
                    if let code = scan.setCode { Text(code) }
                    if let language = scan.language {
                        Text("\(AppSettings.languageFlag(language)) \(AppSettings.languageName(language))")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func bestRow(_ match: CardMatcher.Match) -> some View {
        HStack(spacing: 14) {
            CardImage(url: match.card.thumbnailURL, cornerRadius: 8).frame(width: 96)
            VStack(alignment: .leading, spacing: 6) {
                Text(match.card.name).font(.title3.bold())
                if let set = match.setName { Text(set).font(.subheadline).foregroundStyle(.secondary) }
                Text("N° \(match.card.localId)").font(.subheadline).foregroundStyle(.secondary)
                Label("Aggiungi questa carta", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private var manualSearch: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Correggi e cerca").font(.headline)
            HStack {
                TextField("Nome", text: $manualName)
                TextField("Numero", text: $manualNumber).frame(width: 90).keyboardType(.numbersAndPunctuation)
            }
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            Button {
                onDetected([manualName, manualNumber].filter { !$0.isEmpty }.joined(separator: " "))
            } label: {
                Label("Cerca", systemImage: "magnifyingglass").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(manualName.isEmpty && manualNumber.isEmpty)
        }
    }

    // MARK: - Analisi

    private func analyze(_ image: UIImage, liveHints: [String] = []) async {
        guard phase != .analyzing else { return }
        captured = image
        phase = .analyzing
        guard let cgImage = image.uprightCGImage() else { phase = .results; return }
        scan = await Task.detached(priority: .userInitiated) { await CardTextReader.read(cgImage, liveHints: liveHints) }.value
        manualName = scan.name ?? ""
        manualNumber = scan.number ?? ""
        var found = scan.isEmpty ? [] : await CardMatcher(catalogLanguage: settings.catalogLanguage).matches(for: scan)
        // Promo e carte non ancora nel catalogo principale: cerca nel catalogo completo di CardTrader.
        if scan.number != nil, (found.first?.confidence ?? 0) < 0.8, let ctCatalog = settings.cardTraderCatalog {
            // Per le carte cinesi il nome viene tradotto in inglese e si cerca solo nei set cinesi.
            let extra = await ctCatalog.scanMatches(for: scan)
            found += extra.map { hit, score in
                CardMatcher.Match(card: CardSummary(id: "ct-\(hit.entry.id)", localId: hit.entry.number, name: hit.entry.name,
                                                    imageBase: nil, externalImage: hit.entry.image, origin: "cardtrader",
                                                    setLabel: hit.expansionName),
                                  confidence: score, setName: hit.expansionName)
            }
            found.sort { $0.confidence > $1.confidence }
        }
        matches = found
        ScanLog.save(image: image, scan: scan, liveHints: liveHints, matches: found)
        phase = .results
        UINotificationFeedbackGenerator().notificationOccurred(matches.first.map { $0.confidence >= 0.75 } == true ? .success : .warning)
    }
}

extension UIImage {
    /// CGImage già ruotata come la vede l'utente (le foto dell'iPhone sono salvate "di lato" con un'etichetta).
    func uprightCGImage() -> CGImage? {
        if imageOrientation == .up, let cgImage { return cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let maxSide: CGFloat = 3000
        let factor = min(1, maxSide / max(size.width * scale, size.height * scale))
        let target = CGSize(width: size.width * scale * factor, height: size.height * scale * factor)
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }.cgImage
    }
}

/// Anteprima della fotocamera (VisionKit): scatta quando chiesto oppure da sola
/// quando vede per qualche istante un numero di collezione tipo "020/189".
private struct LiveCardCamera: UIViewControllerRepresentable {
    var captureRequest: Int
    var onNumberSeen: () -> Void
    var onCapture: (UIImage, [String]) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false
        )
        scanner.delegate = context.coordinator
        context.coordinator.scanner = scanner
        DispatchQueue.main.async { try? scanner.startScanning() }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.parent = self
        if captureRequest != context.coordinator.lastCaptureRequest {
            context.coordinator.lastCaptureRequest = captureRequest
            context.coordinator.capture()
        }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: LiveCardCamera
        weak var scanner: DataScannerViewController?
        var lastCaptureRequest = 0
        private var numberSince: Date?
        private var capturing = false
        /// Numeri e sigle letti dal vivo negli ultimi istanti: aiutano a correggere la foto.
        private var hints: [String] = []

        init(parent: LiveCardCamera) {
            self.parent = parent
            self.lastCaptureRequest = parent.captureRequest
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            check(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            check(allItems)
        }

        /// Numero visibile per almeno 0,8 secondi (carta ferma) → scatto automatico.
        private func check(_ items: [RecognizedItem]) {
            var seesNumber = false
            for item in items {
                guard case let .text(text) = item else { continue }
                let t = text.transcript
                if CardTextReader.collectorNumber(in: t) != nil || CardTextReader.looksLikeSetCode(t) {
                    hints.append(t)
                    seesNumber = seesNumber || CardTextReader.collectorNumber(in: t) != nil || CardTextReader.looksLikeSetCode(t)
                }
            }
            if hints.count > 40 { hints.removeFirst(hints.count - 40) }
            guard seesNumber else { numberSince = nil; return }
            if numberSince == nil {
                numberSince = Date()
                parent.onNumberSeen()
            } else if let since = numberSince, Date().timeIntervalSince(since) > 0.8 {
                capture()
            }
        }

        func capture() {
            guard !capturing, let scanner else { return }
            capturing = true
            Task {
                defer { capturing = false; numberSince = nil }
                if let photo = try? await scanner.capturePhoto() {
                    scanner.stopScanning()
                    parent.onCapture(photo, hints)
                    hints = []
                }
            }
        }
    }
}

/// Ultime scansioni salvate nell'app (foto + testo letto), per capire e correggere gli errori di lettura.
enum ScanLog {
    static var folder: URL { URL.documentsDirectory.appending(path: "scansioni") }

    static func save(image: UIImage, scan: ScannedCard, liveHints: [String], matches: [CardMatcher.Match]) {
        let folder = folder
        Task.detached(priority: .background) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-")
            try? image.jpegData(compressionQuality: 0.85)?.write(to: folder.appending(path: "\(stamp).jpg"))
            let text = """
            nome: \(scan.name ?? "-") (altri: \(scan.alternativeNames.joined(separator: ", ")))
            numero: \(scan.number ?? "-")/\(scan.total ?? "-") altri: \(scan.alternativeNumbers.map { "\($0.number)/\($0.total ?? "")" })
            sigla: \(scan.setCode ?? "-") lingua: \(scan.language ?? "-")
            dal vivo: \(liveHints.suffix(10).joined(separator: " | "))
            risultati: \(matches.prefix(5).map { "\($0.card.id) \($0.card.name) \(String(format: "%.2f", $0.confidence))" }.joined(separator: "; "))
            """
            try? text.write(to: folder.appending(path: "\(stamp).txt"), atomically: true, encoding: .utf8)
            // Teniamo solo le ultime 20 scansioni.
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            let stamps = Set(files.map { $0.deletingPathExtension().lastPathComponent }).sorted()
            for old in stamps.dropLast(20) {
                try? FileManager.default.removeItem(at: folder.appending(path: "\(old).jpg"))
                try? FileManager.default.removeItem(at: folder.appending(path: "\(old).txt"))
            }
        }
    }
}
