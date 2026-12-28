# Pokècollection

App iOS per tenere traccia del valore della tua collezione di carte Pokémon. Nativa (SwiftUI, SwiftData, iOS 17+), senza account e senza server: i dati della collezione restano sul tuo iPhone.

- **App** (`App/`): collezione, scanner, set, Pokédex, sigillati, vendite e investimenti.
- **CardPriceKit** (`Packages/CardPriceKit/`): libreria Swift con cataloghi, lettura delle carte e calcolo dei prezzi. Si prova anche dal Mac, da terminale.

## Funzioni

- **Collezione:** valore totale con grafico, investito e guadagno, movimenti della settimana, wishlist e avvisi di prezzo
- **Scanner:** legge nome e numero della carta con la fotocamera o da una foto
- **Set e Pokédex:** percentuale di completamento e carte mancanti
- **Sigillati e investimenti:** box, ETB, buste e spese
- **Profili:** collezioni separate, anche di tipo vendita con lo storico del venduto
- **Backup:** esporta e importa tutti i profili in un solo file, più export CSV

## Installare l'app senza App Store

L'IPA è **non firmato**: lo firma l'app che lo installa.

**URL della sorgente:** `https://raw.githubusercontent.com/nardiiiii/Pokecollection/main/pokecollection.json`

**IPA diretto:** https://github.com/nardiiiii/Pokecollection/releases/latest/download/Pokecollection.ipa

### SideInstaller

1. Su iPhone apri SideInstaller e vai in **Tools → Sources**.
2. Aggiungi l'URL della sorgente.
3. Apri la sorgente **Pokècollection** e installa l'app.
4. Per aggiornare, torna nella sorgente e installa la nuova versione.

### Prezzi CardTrader (consigliato)

Senza token l'app usa solo i prezzi Cardmarket. Per aggiungere CardTrader, genera un token gratuito su cardtrader.com (**Impostazioni → API**) e incollalo nelle impostazioni dell'app. Il token resta nel Portachiavi dell'iPhone.

## Come si calcola il valore

| Fonte | Prezzo usato | Lingua |
|---|---|---|
| CardTrader | 25° percentile degli annunci, o mediana se sono pochi | Quella della carta |
| Cardmarket (via [TCGdex](https://tcgdex.dev)) | Tendenza | Tutte insieme: per le carte non inglesi è solo un ripiego |

Le due fonti hanno lo stesso peso. I prezzi lontani oltre il 60% dalla mediana vengono scartati e gli importi sono convertiti con i cambi BCE.

## Sviluppo rapido

Servono Xcode e [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen                          # crea il progetto Xcode
open Pokècollection.xcodeproj     # scegli il tuo Team in Signing & Capabilities
```

Per provare i prezzi dal Mac:

```sh
cd Packages/CardPriceKit
swift run pricecheck charizard                     # cerca una carta
swift run pricecheck --id swsh3-20 --variant holo  # stima il valore
```

## Limiti noti

- Con un Apple ID gratuito la firma dura 7 giorni, poi va rinnovata.
- Il file di backup non è protetto da password e non include il token CardTrader.
- I prezzi sono stime e per alcune carte, soprattutto vecchie o promo, possono mancare.

## Pubblicare una nuova versione

```sh
tools/pubblica.sh prepara "Novità della versione"   # compila l'IPA e controlla che non ci siano dati personali
tools/pubblica.sh pubblica                          # crea la release e aggiorna la sorgente
```

## Note

Progetto personale, non affiliato a The Pokémon Company, Cardmarket o CardTrader. Nomi, loghi e immagini Pokémon appartengono ai rispettivi proprietari.
