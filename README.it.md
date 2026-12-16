# CaptureMaster

*[Read in English](README.md)*

Controlla [Capture One](https://www.captureone.com) sul Mac da un iPad: tethering, selezione, regolazioni ed esportazioni senza stare davanti al computer.

Creato da **Alessio Gernone**, fotografo.

> CaptureMaster è un progetto indipendente. Non è affiliato, approvato o supportato da Capture One. "Capture One" e "Lightroom" sono marchi dei rispettivi proprietari.

![Modalità Wheels: foto grande, strumenti a sinistra e ghiera a destra](docs/images/wheels.jpg)

*Le schermate mostrano l'interfaccia vera con dati dimostrativi. Foto CC0: [crediti](docs/images/CREDITS.md).*

## Com'è fatto

| Parte | Cartella | Cosa fa |
|---|---|---|
| Bridge (Swift, barra dei menu) | `bridge/` | Parla con Capture One tramite Apple Events e offre HTTP (8787) e WebSocket (8788) |
| App iPad (SwiftUI + WKWebView) | `ios/` | Funzioni native, tether diretto della fotocamera (USB o PTP/IP), sessioni offline |
| Interfacce web (HTML/JS) | `web/` | Tre layout: Console, Cursori, Wheels |

## Funzioni

- Regolazioni dal vivo, stili e preset, livelli e maschere, ritaglio e geometria
- Anteprima dal vivo con zoom, prima/dopo e istogramma
- Pellicola, stelle, etichette colore, copia/incolla delle regolazioni
- Scatto in tether, impostazioni della fotocamera, nome e contatore delle catture
- Esportazione con le ricette di Capture One sul Mac, o copie JPEG sull'iPad
- Sessioni offline sull'iPad, sincronizzate poi con il Mac

## Quale modalità usare

| Modalità | Quando | Serve il Mac? |
|---|---|---|
| **Console** | Sei davanti allo schermo del computer | Sì |
| **Cursori** e **Wheels** | Vuoi sviluppare guardando l'iPad | Sì, anche a distanza |
| **Tether su iPad e sessioni locali** | Scatti lontano dal computer, o senza | Solo alla fine, per sincronizzare |

### Console: l'iPad al posto del mouse

È pensata per lavorare accanto al Mac: guardi la foto sullo schermo del computer e usi l'iPad come una vera console di controllo. C'è anche l'anteprima dal vivo, ma non è il suo scopo principale.

![Console: cursori a tutto schermo, pellicola a sinistra e schede degli strumenti in basso](docs/images/console.jpg)

### Cursori e Wheels: come un'app di sviluppo mobile

Qui la foto sta in grande sull'iPad e lavori come in un'app di sviluppo per tablet. Lo sviluppo lo fa sempre Capture One sul Mac. Le funzioni sono le stesse, cambia l'impostazione:

- **Cursori** si ispira a Lightroom per iPad.
- **Wheels** si ispira a Capture One per iPad (la schermata in cima alla pagina).

![Modalità Cursori: foto grande e pannello dei cursori a destra](docs/images/cursori.jpg)

### Tether su iPad e sessioni locali: senza computer

La fotocamera si collega all'iPad e gli scatti restano lì, in una sessione locale. Ci sono due modi di usarla:

- **Staccarsi dal set per un po'.** Se devi raggiungere un punto scomodo per il portatile, prosegui la sessione del Mac scattando sull'iPad. Quando torni, sincronizzi i file.
- **Lavorare del tutto senza portatile.** Scatti ogni cosa in una sessione locale e assegni stelle ed etichette colore. In studio colleghi l'iPad e sincronizzi tutto con Capture One.

Nelle sessioni locali si scatta e si seleziona. Le regolazioni si fanno dopo la sincronizzazione, perché il motore di sviluppo è Capture One sul Mac.

## Requisiti

- Mac con macOS 14 o successivo, Capture One e il compilatore Swift (Xcode)
- iPad con iPadOS 17 o successivo e Xcode 16 o successivo per installare l'app. Il layout è tarato sull'iPad mini (A17 Pro)

## Lingua e strumenti di Capture One

### Serve Capture One in italiano?

**No.** CaptureMaster comanda Capture One con i suoi comandi di scripting, che non cambiano con la lingua dell'interfaccia. Non va cercando menu o pulsanti in base al nome italiano. È progettato per funzionare in qualsiasi lingua, ma finora è stato **provato solo con Capture One in italiano**.

In italiano è invece l'interfaccia di CaptureMaster (app, pagine e menu del bridge), qualunque sia la lingua di Capture One. Una traduzione inglese è prevista. Nel [README inglese](README.md) c'è un piccolo glossario.

Unica differenza nota: se tieni il Visualizzatore in una finestra separata, il bridge la riconosce dal titolo solo in italiano e in inglese. Nelle altre lingue l'anteprima potrebbe riprendere la finestra principale.

### Gli strumenti devono essere visibili in Capture One?

**Quasi mai.** Se per esempio non hai lo strumento Curva tra le tue schede, dall'iPad puoi usarla lo stesso: il valore viene scritto direttamente sulla foto. Vale per tutte le regolazioni, gli stili, i livelli, le maschere, stelle ed etichette, e l'esportazione.

Le eccezioni:

| Funzione | Cosa serve in Capture One |
|---|---|
| **Filtro per stelle o etichetta applicato anche sul Mac** | Lo strumento **Filtri** in una scheda qualsiasi, con la colonna degli strumenti visibile. Se la scheda non è aperta, il bridge la apre un attimo e poi torna a quella di prima. |
| **Anteprima dal vivo e zoom** | Il bridge riprende la finestra di Capture One (vedi [Anteprima e zoom](#anteprima-e-zoom)): deve essere aperta sullo schermo, non ridotta a icona, con il visualizzatore visibile. Lo zoom può portarla in primo piano. |
| **Annulla, Ripeti e bordo del ritaglio** | Nessuno strumento, ma usano le scorciatoie da tastiera: Capture One viene portato in primo piano e serve il permesso Accessibilità. |
| **Aggiungere punti alla curva** | Nessuno strumento, ma dopo la prima installazione **riavvia Capture One una volta**. Il bridge aggiunge alcuni stili di servizio («C1 Console - Curva…») che Capture One carica solo all'avvio: non cancellarli. |

## Installazione

**Bridge (Mac)**

```sh
./tools/build-app.sh   # costruisce "CaptureMaster Bridge.app", la installa e la apre
# oppure, per avviarlo dal terminale:
./run.sh
```

Quando macOS lo chiede, consenti al bridge di controllare Capture One e concedi gli altri permessi richiesti (come Registrazione schermo e Accessibilità).

**App iPad**

1. Crea `ios/Signing.local.xcconfig` con la riga `DEVELOPMENT_TEAM = IL_TUO_TEAM_ID`.
2. Apri `ios/C1Console.xcodeproj` in Xcode.
3. Cambia il bundle identifier con uno tuo (senza includere la modifica nei commit).
4. Avvia l'app sull'iPad.

## Come si usa

Lo sviluppo lo fa Capture One sul Mac. Il bridge manda all'iPad la foto corrente, le regolazioni e le anteprime, e applica in Capture One quello che fai sull'iPad.

1. Sul Mac apri Capture One e CaptureMaster Bridge (sta nella barra dei menu).
2. Sull'iPad apri CaptureMaster e tocca il tuo Mac. Senza una rete Wi-Fi comune usa **Collegamento diretto** (Wi-Fi e Bluetooth accesi su entrambi). Da fuori scrivi l'indirizzo Tailscale del Mac e tocca **Collega**.
3. Inserisci il PIN mostrato nel menu del bridge.
4. Se in Capture One non c'è niente di aperto, usa **Libreria** per aprire una sessione o un catalogo.

**Layout.** *Console* è il layout tablet con pannelli e strumenti. Il layout handheld ha l'anteprima grande in due aspetti, *Cursori* e *Wheels*, che scegli nelle sue impostazioni alla voce **Aspetto handheld**.

**Tether.** Apri la scheda **Tether**, imposta la fotocamera e tocca **SCATTA**. Puoi anche collegare la fotocamera direttamente all'iPad (**Camera su iPad**).

**Selezione ed esportazione.** In **Review** trovi griglia, filtri, stelle ed etichette colore. Con **Esporta** lanci le ricette di Capture One sul Mac o salvi copie JPEG sull'iPad. Anche una pressione lunga sulla foto salva una copia.

**Senza il Mac.** Nella schermata di collegamento tocca **Nuova sessione offline**, oppure **Prosegui una sessione del Mac** finché il Mac è raggiungibile. Al ritorno tocca **Sincronizza**.

## Funzionamento in dettaglio

### Il principio

CaptureMaster non sviluppa le foto da sé: il motore resta **Capture One sul Mac**. L'iPad è un telecomando con lo schermo.

```
 iPad (app CaptureMaster)                Mac
 ┌──────────────────────┐   Wi-Fi / cavo /   ┌────────────────────────┐   Apple Events   ┌─────────────┐
 │ interfaccia web      │◄── collegamento ──►│ CaptureMaster Bridge   │◄────────────────►│ Capture One │
 │ (Console, Cursori,   │    diretto /       │ HTTP 8787 · WS 8788    │  ScreenCaptureKit│             │
 │  Wheels) + funzioni  │    Tailscale       │ (barra dei menu)       │◄─────────────────│  (finestra) │
 │ native (Foto, tether)│                    └────────────────────────┘                  └─────────────┘
 └──────────────────────┘
```

1. L'iPad apre una connessione WebSocket con il bridge e riceve lo **stato**: foto corrente, valori delle regolazioni, pellicola, stelle ed etichette, fotocamera collegata.
2. Muovendo un cursore o una ghiera, l'iPad invia un **comando** (per esempio «esposizione = +0,4»). Il bridge lo traduce in un Apple Event e Capture One lo applica.
3. Il bridge riprende la finestra di Capture One e manda all'iPad **l'anteprima dal vivo**: vedi il risultato vero, calcolato da Capture One sul RAW.

### Il bridge (Mac)

Un'app Swift senza dipendenze esterne, che gira nella barra dei menu e mostra stato, indirizzi e PIN. Ogni file in `bridge/` si occupa di una parte:

| File | Compito |
|---|---|
| `main.swift` | Server HTTP e WebSocket, annuncio Bonjour, lettura periodica dello stato di Capture One, smistamento dei comandi |
| `auth.swift` | PIN di accesso e cookie dei dispositivi autorizzati |
| `media.swift` | Miniature della pellicola e anteprima dal vivo della finestra di Capture One (ScreenCaptureKit) |
| `zoom.swift` | Zoom vero nel visualizzatore di Capture One, centrato sul punto toccato |
| `coloredit.swift` | Color Editor, dati di scatto, copia e applicazione di regolazioni scelte |
| `extras.swift` | Stili a cartelle, stile su livello, curve, impostazioni del tether |
| `masks.swift` | Maschere AI (soggetto, sfondo, persone), piena/vuota, inverti, sfuma, rifinisci, intervallo di luminosità |
| `browse.swift` | Navigazione tra le collezioni di cataloghi e sessioni |
| `library.swift` | Libreria: cataloghi e sessioni presenti sul Mac e sui dischi esterni |
| `export.swift` | Esportazione con le ricette di Capture One e copie JPEG per l'iPad |
| `tether.swift` | Scatti arrivati dall'iPad, inserimento nella sessione e sincronizzazione delle sessioni offline |
| `instant.swift` | Anteprima immediata dello scatto (il JPEG incorporato nel RAW) mentre Capture One importa |
| `usb.swift` | Collegamento via cavo con l'iPad tramite il canale USB di macOS |
| `menubar.swift` | Icona e menu nella barra, registro in `~/Library/Logs/CaptureMaster Bridge.log` |

Il bridge serve anche le pagine di `web/` (incluse nell'app quando si usa `tools/build-app.sh`).

### Il collegamento

L'app per iPad trova i Mac da sola e prova più strade:

- **Stessa rete Wi-Fi.** Il bridge si annuncia con Bonjour (`_c1console._tcp`) e compare nell'elenco.
- **Collegamento diretto.** Senza una rete comune, Mac e iPad si parlano sul Wi-Fi tra dispositivi Apple, lo stesso di AirDrop.
- **Cavo.** Con l'iPad collegato via USB, il bridge apre la connessione attraverso il canale USB di macOS (lo stesso usato da Finder e Xcode).
- **Da fuori.** Con una VPN come Tailscale si scrive l'indirizzo del Mac a mano.

Al primo collegamento serve il PIN di 6 cifre mostrato nel menu del bridge. Il dispositivo poi viene ricordato con un cookie.

### Anteprima e zoom

L'anteprima è la finestra di Capture One ripresa con ScreenCaptureKit e inviata come JPEG sul WebSocket, solo quando cambia. Per questo macOS chiede il permesso di **Registrazione schermo**. Se in Capture One non c'è una variante selezionata, il bridge non invia immagini e l'iPad mostra «Seleziona una variante da mostrare».

Lo zoom non ingrandisce i pixel dell'anteprima: il bridge chiede a Capture One di ingrandire davvero il punto toccato, così il dettaglio è quello reale del RAW. Il prima/dopo usa la funzione di Capture One.

### Le tre interfacce

Le tre pagine fanno le stesse cose con impaginazioni diverse:

- **Console** (`index.html`): layout tablet, con schede degli strumenti in basso, pannelli e pagine personalizzabili.
- **Cursori** (`handheld.html`): anteprima grande e un pannello di cursori a lato.
- **Wheels** (`handheld-nuova.html`): anteprima grande e ghiere, nello stile di Capture One per iPad.

Le parti più complesse sono moduli condivisi, quindi uguali ovunque:

| Modulo | Cosa fa |
|---|---|
| `review.js` | Griglia di tutte le foto, filtri per stelle, etichette e formato, stelle ed etichette su una o più foto, foto a tutto schermo |
| `exportpanel.js` | Pannello Esporta completo: ricette, esportazione sul Mac, copia JPEG sull'iPad |
| `expbrowser.js` | Scelta delle foto da esportare, con filtri e miniature S/M/L |
| `library.js` | Libreria per aprire sessioni e cataloghi, o crearne una nuova |
| `copysel.js` | Salvataggio delle copie in Foto o in File, e menu della pressione lunga sulla foto |

### Regolazioni, stili, livelli

Le regolazioni (bilanciamento del bianco, esposizione, HDR, livelli, curve, Color Balance, Color Editor, bianco e nero, dettaglio, effetti) arrivano a Capture One come valori, sulla foto corrente e sul livello selezionato. Mentre trascini, l'iPad mostra subito il valore; il bridge lo applica e l'anteprima si aggiorna.

Gli stili si sfogliano per cartelle, con preferiti e recenti. Tenendo premuto uno stile lo provi; poi scegli se applicarlo o annullare. I livelli si accendono, si spengono e si scelgono dall'iPad, e le maschere AI si creano senza toccare il Mac. Copia e Applica copiano le regolazioni scelte da una foto alle altre.

### Selezione (Review)

Review mostra tutte le foto della sessione o della collezione aperta. Si filtra per stelle, etichetta colore e formato; si assegnano stelle ed etichette a una foto o a un gruppo scelto con **Seleziona**. Le miniature si mostrano in tre dimensioni (S, M, L).

![Review: griglia delle foto con filtri, stelle ed etichette colore](docs/images/review.jpg)

### Esportazione

Il pannello **Esporta** ha due strade:

- **Ricette sul Mac.** Scegli una o più ricette di Capture One e tocca **Esporta**: i file finiscono dove la ricetta dice, come se esportassi dal Mac.
- **Copia JPEG sull'iPad.** Scegli la misura (2048, 3000, 4096 px o originale) e tocca **Crea**: il bridge usa una sua ricetta («C1 Console iPad», JPEG sRGB), aspetta che Capture One finisca e manda le copie all'iPad. Poi **Salva in Foto** o **Salva in File**.

Si esportano le foto scelte nella griglia a destra; se non ne scegli nessuna, la foto mostrata. I pulsanti dicono quante foto partiranno («Esporta 3 foto», «Crea 3 copie»).

Scorciatoia: **tieni premuto sulla foto** e scegli Salva S (2048 px), Salva M (3000 px), Salva L (originale) o Salva su File. La copia si salva da sola appena è pronta.

### Tether

- **Fotocamera collegata al Mac.** La scheda Tether mostra e cambia ISO, tempo, diaframma, compensazione e bilanciamento; imposta nome e contatore delle catture, orientamento e regolazioni da applicare; **SCATTA** scatta.
- **Fotocamera collegata all'iPad** (USB, o Wi-Fi PTP/IP per esempio con la Nikon Z8). Ogni scatto viene scaricato sull'iPad e mandato al Mac. Il bridge lo salva nella cartella delle catture con il nome secondo il formato di Capture One. Mentre Capture One importa il RAW, mostra subito il JPEG incorporato.

### Lavorare senza il Mac

L'app può creare **sessioni locali** sull'iPad: la fotocamera scatta sull'iPad, le foto restano lì con stelle e scelte, e si può preparare un contact sheet (PDF o pagine JPEG) da mandare subito.

- **Nuova sessione offline**: parte da zero.
- **Prosegui una sessione del Mac**: legge nome, formato dei nomi e contatore di una sessione del Mac, anche **chiusa** (dal suo database), così i nomi degli scatti proseguono in ordine. Gli scatti ancora in coda verso il Mac passano nella sessione locale.

Al rientro, **Sincronizza** manda i file al Mac. Il bridge riapre la sessione giusta e, per ogni file:

1. controlla se un file **identico** c'è già (stessa misura e stesso contenuto): in quel caso non lo copia di nuovo;
2. altrimenti calcola il nome con il formato e il contatore di Capture One, saltando i nomi già usati in tutta la sessione (cartelle Selects comprese);
3. non sovrascrive mai un file esistente.

Poi applica stelle ed etichette e verifica che tutto sia arrivato.

### Libreria

Se in Capture One non c'è nulla di aperto, le tre interfacce aprono da sole la **Libreria**: cataloghi e sessioni recenti o tutti, con ricerca, e un pulsante per creare una nuova sessione. Se Capture One è chiuso, si può avviare dall'iPad.

### Struttura delle cartelle

```
bridge/        bridge per Mac (Swift)
ios/           app per iPad (Xcode, SwiftUI)
web/           le tre interfacce e i moduli condivisi
tools/         build-app.sh (crea e installa l'app del bridge), icone
run.sh         compila e avvia il bridge dal terminale
```

## Sicurezza

- Il PIN è **attivo di serie**: ogni dispositivo deve inserire le 6 cifre mostrate nel menu del bridge sul Mac, anche via cavo.
- Puoi spegnerlo dal menu del bridge, alla voce **Chiedi il PIN**. Senza PIN, chiunque raggiunga il Mac in rete può comandare Capture One e vedere le foto.
- Il traffico **non è cifrato** (HTTP e WebSocket semplici). Usalo solo su reti fidate o tramite una VPN come Tailscale. Non esporre mai le porte 8787/8788 su internet.
- Dopo 5 PIN diversi sbagliati l'indirizzo resta bloccato per 5 minuti. Dopo 50 errori in 15 minuti, da qualsiasi indirizzo, si fermano anche i dispositivi mai entrati prima.
- Il file `~/Library/Application Support/C1Console/lan-senza-pin` toglie il PIN in rete locale. Sconsigliato.

Prova le modifiche su una **copia di una sessione**, mai su un lavoro di un cliente: il bridge scrive nelle sessioni di Capture One.

## Contribuire

1. Fai un fork del repository e crea un ramo.
2. Fai una modifica mirata e provala con Capture One.
3. Quando aggiungi una funzione, mantieni equivalenti le tre interfacce web.
4. Apri una pull request spiegando cosa hai cambiato e come l'hai provato.

Le pull request vengono controllate prima di essere unite. Non includere mai foto, file di sessione, PIN o identificativi di firma.

I contributi sono accettati con la licenza del progetto.

## Limiti

- **Non è un'app pronta da scaricare.** Bridge e app iPad vanno compilati con gli strumenti di sviluppo Apple. Con un account Apple gratuito l'app sull'iPad scade dopo 7 giorni e va reinstallata.
- **Capture One.** Provato con la 16.8. Filtri e anteprima usano elementi interni del programma: con altre versioni, o dopo un aggiornamento, possono smettere di funzionare.
- **Fotocamera collegata all'iPad.** Pensata per Nikon e provata solo con la Z8. Il tether dal Mac passa invece da Capture One.
- **Schermi.** Il layout è tarato sull'iPad mini. La versione iPhone non è prevista.
- **Lingua.** L'interfaccia di CaptureMaster è solo in italiano. Capture One può essere in un'altra lingua, ma è stato provato solo in italiano.
- **Mac Intel.** Il bridge si compila, ma non è mai stato provato.

## Cosa manca ancora

CaptureMaster è in sviluppo. Questi sono i punti aperti, senza date promesse. Se vuoi aiutare, i più utili sono quelli che richiedono attrezzatura diversa dalla mia.

**Compatibilità**

- [ ] **Altre fotocamere collegate all'iPad.** Oggi è provata solo la Nikon Z8. Mancano prove con altre Nikon e il supporto verificato per Canon, Sony, Fujifilm e altre marche.
- [ ] **Altre versioni di Capture One.** Provato solo con la 16.8. Servono prove con versioni precedenti e successive, e con Capture One in altre lingue.
- [ ] **Altri iPad.** Il layout va controllato sugli schermi da 11 e 13 pollici.
- [ ] **Mac Intel.** Il bridge si compila, ma va provato.

**Lingua**

- [ ] **Traduzione inglese** dell'app, delle pagine e del menu del bridge, con la scelta della lingua nelle impostazioni.

**Installazione**

- [ ] **Versioni pronte da installare**, senza passare da Xcode e dal Terminale.

**Funzioni e sicurezza**

- [ ] **Selezione senza Mac di foto già scattate:** portare sull'iPad le anteprime di una sessione, assegnare stelle ed etichette e sincronizzarle al rientro.
- [ ] **Collegamento cifrato** tra iPad e Mac.
- [ ] **Prove sul campo** della sincronizzazione con sessioni molto grandi e della connessione da fuori con Tailscale.

Hai provato CaptureMaster con un'altra fotocamera o un'altra versione di Capture One? Apri una [segnalazione](https://github.com/alessiogernone-art/CaptureMaster/issues) e racconta com'è andata, anche se ha funzionato tutto.

## Licenza

[Apache License 2.0](LICENSE). Copyright 2026 Alessio Gernone. Chi ridistribuisce deve mantenere il file [NOTICE](NOTICE).
