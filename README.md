# Pokècollection — valore della collezione Pokémon TCG

App iOS personale (SwiftUI + SwiftData, iOS 17+) che tiene traccia del valore delle tue carte
facendo una **media pesata** dei prezzi di più siti.

## Fonti di prezzo

Ogni carta viene valutata **solo con prezzi di carte nella sua lingua** (scelta quando la aggiungi).

| Fonte | Lingua | Serve una chiave? | Peso default |
|---|---|---|---|
| CardTrader | ✅ solo annunci nella lingua della carta (Near Mint, mediana dei 5 più economici); anche sigillati | Token gratuito | 1 |
| eBay venduti | ✅ titoli filtrati per lingua ("ITA", "ENG", "JAP"…) | Chiavi sviluppatore + abilitazione Marketplace Insights | 1 |
| eBay annunci | ✅ come sopra, annunci "Compralo Subito" | Chiavi sviluppatore | 0,5 |
| Cardmarket (via [TCGdex](https://tcgdex.dev)) | ⚠️ media di tutte le lingue: per le carte non inglesi solo come **ripiego**, segnalato in arancione | No | 1 |

**Come si calcola la media:** ogni fonte dà un prezzo, tutto viene convertito nella tua valuta (tassi BCE).
Con 3 o più fonti, quelle che si discostano più del ±60% dalla mediana vengono scartate. Il valore finale è la media pesata delle fonti rimaste.
Pesi, soglia e fonti si cambiano in Impostazioni.

**Carte gradate (PSA/BGS/CGC…):** si valutano solo con eBay, cercando ente e voto esatti nel titolo.

**Prima Edizione:** Cardmarket non la distingue dalla Unlimited, quindi per quella variante viene escluso.

## Funzioni

- **Collezione:** valore totale, grafico (1S/1M/3M/1A/Tutto, trascinabile), investito/guadagno, top movimenti a 7 giorni, ordinamento e ricerca
- **Wishlist** separata dalla collezione
- **Scheda carta:** immagine grande, storico prezzi con linea del prezzo pagato, dettaglio per fonte con link al sito
- **Aggiungi:** ricerca per nome e numero ("Pikachu 25", "Charizard 020/189") e **scanner con la fotocamera** (legge nome e numero dalla carta)
- **Set:** percentuale di completamento per set e griglia "raccoglitore" con le carte mancanti sbiadite
- Variante (normale/holo/reverse/1ª ed.), lingua della carta, quantità, prezzo pagato, note
- Aggiornamento automatico all'apertura (ogni 6/12/24 ore), export CSV
- Chiavi API salvate nel Portachiavi

## Installazione sul tuo iPhone

1. Installa **Xcode** dall'App Store, aprilo una volta e poi esegui:
   ```sh
   sudo xcode-select -s /Applications/Xcode.app
   brew install xcodegen
   ```
2. Genera il progetto e aprilo:
   ```sh
   cd "Pokècollection"
   xcodegen
   open Pokècollection.xcodeproj
   ```
3. In Xcode: target **Pokècollection** → *Signing & Capabilities* → scegli il tuo **Team** (va bene un Apple ID gratuito).
4. Collega l'iPhone, selezionalo in alto e premi ▶︎. Sull'iPhone attiva *Impostazioni → Privacy e sicurezza → Modalità sviluppatore*
   e autorizza il certificato in *Generali → VPN e gestione dispositivi*.

> Con un Apple ID gratuito l'app scade dopo **7 giorni**: basta ripremere ▶︎ da Xcode (i dati restano).
> Con l'Apple Developer Program (99 €/anno) dura un anno e puoi usare TestFlight.

## Configurare CardTrader ed eBay (opzionale)

- **CardTrader:** su cardtrader.com vai su Impostazioni → API, genera il token e incollalo in Impostazioni → CardTrader.
- **eBay:** registrati su [developer.ebay.com](https://developer.ebay.com) e crea le chiavi **Production** (App ID e Cert ID).
  Incollale in Impostazioni → eBay. Per i **venduti** devi chiedere a eBay l'accesso alla *Marketplace Insights API*:
  finché non arriva, l'app usa automaticamente gli annunci attivi.
- In Impostazioni, **"Prova le fonti con una carta"** mostra quali fonti rispondono.

## Provare i prezzi dal Mac (senza Xcode)

```sh
cd Packages/CardPriceKit
swift run pricecheck charizard                     # cerca
swift run pricecheck --id swsh3-20 --variant holo  # stima
CARDTRADER_TOKEN=... EBAY_CLIENT_ID=... EBAY_CLIENT_SECRET=... \
  swift run pricecheck --id swsh7-215 --variant holo --grade "PSA 10"
```

I test (`Tests/CardPriceKitTests`) girano in Xcode: apri `Packages/CardPriceKit/Package.swift` e premi ⌘U.

## Struttura

```
App/                      app iOS (SwiftUI)
  Models/OwnedCard.swift    modelli SwiftData: carta, storico, snapshot del portafoglio
  Services/                 impostazioni (+Portachiavi), aggiornamento prezzi
  Views/                    Collezione, Scheda carta, Aggiungi/Scanner, Set, Impostazioni
Packages/CardPriceKit/    logica prezzi, testabile anche da Mac
  TCGdexClient              catalogo + prezzi Cardmarket
  CardTraderClient          API CardTrader
  EbayClient                eBay venduti/annunci + filtri sui titoli
  PriceAggregator           media pesata + esclusione dei valori anomali
  PriceService              interroga tutte le fonti in parallelo
project.yml               configurazione XcodeGen
```

## Backup e trasferimento

Impostazioni → Backup: "Esporta backup" salva in un file tutti i profili (carte, sigillati, foto, spese, vendite, storico); "Importa backup" sostituisce i dati dell'app con quelli del file. Il token CardTrader non è incluso.

## Pubblicare un aggiornamento per SideInstaller

```
tools/pubblica.sh prepara "Novità della versione"   # solo sul Mac: compila e controlla che non ci siano dati personali
tools/pubblica.sh pubblica                          # mette online app e sorgente
```
