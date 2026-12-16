# CaptureMaster

*[Leggi in italiano](README.it.md)*

Control [Capture One](https://www.captureone.com) on your Mac from an iPad: tethering, culling, adjustments and exports without sitting at the computer.

Created by **Alessio Gernone**, photographer.

> CaptureMaster is an independent project. It is not affiliated with, endorsed by or supported by Capture One. "Capture One" and "Lightroom" are trademarks of their respective owners.

![Wheels mode: large photo, tools on the left and a dial on the right](docs/images/wheels.jpg)

*The screenshots show the real interface with demo data. CC0 photos: [credits](docs/images/CREDITS.md).*

## How it works

| Part | Folder | What it does |
|---|---|---|
| Bridge (Swift, menu bar app) | `bridge/` | Talks to Capture One through Apple Events and serves HTTP (8787) and WebSocket (8788) |
| iPad app (SwiftUI + WKWebView) | `ios/` | Native features, direct camera tethering (USB or PTP/IP), offline sessions |
| Web interfaces (HTML/JS) | `web/` | Three layouts: Console, Cursori (sliders), Wheels |

## Features

- Live adjustments, styles and presets, layers and masks, crop and geometry
- Live preview with zoom, before/after and histogram
- Filmstrip, star ratings, color tags, copy/paste adjustments
- Tethered capture, camera settings, capture naming and counter
- Export with Capture One recipes on the Mac, or JPEG copies on the iPad
- Offline sessions on the iPad, synced back to the Mac later

The interface is currently **in Italian**. An English translation is planned.

## Which mode to use

| Mode | When | Do you need the Mac? |
|---|---|---|
| **Console** | You are in front of the computer screen | Yes |
| **Cursori** (sliders) and **Wheels** | You want to edit while looking at the iPad | Yes, even from a distance |
| **iPad tethering and local sessions** | You shoot away from the computer, or without one | Only at the end, to sync |

### Console: the iPad instead of the mouse

Designed for working next to the Mac: you look at the photo on the computer screen and use the iPad as a real control surface. It also has a live preview, but that is not its main purpose.

![Console: full-screen sliders, filmstrip on the left and tool tabs at the bottom](docs/images/console.jpg)

### Cursori and Wheels: like a mobile editing app

The photo fills most of the iPad and you work as you would in a tablet editing app. Capture One on the Mac still does all the processing. Both offer the same features with a different approach:

- **Cursori** is inspired by Lightroom for iPad.
- **Wheels** is inspired by Capture One for iPad (the screenshot at the top of this page).

![Cursori mode: large photo and slider panel on the right](docs/images/cursori.jpg)

### iPad tethering and local sessions: no computer

The camera connects to the iPad and the shots stay there, in a local session. There are two ways to use it:

- **Step away from the set for a while.** If you need to reach a spot where a laptop is awkward, continue the Mac session by shooting to the iPad. When you are back, you sync the files.
- **Work without a laptop at all.** Shoot everything into a local session, adding star ratings and color tags. Back in the studio, connect the iPad and sync it all with Capture One.

Local sessions are for shooting and culling. Adjustments come after syncing, because the processing engine is Capture One on the Mac.

## Requirements

- A Mac with macOS 14 or later, Capture One and the Swift compiler (Xcode)
- An iPad with iPadOS 17 or later and Xcode 16 or later to install the app. The layout is tuned for the iPad mini (A17 Pro)

## Capture One language and tools

### Does Capture One have to be in Italian?

**No.** CaptureMaster controls Capture One through its scripting commands, which do not change with the interface language. It does not look for menus or buttons by their Italian names. It is designed to work in any language, but so far it has **only been tested with Capture One in Italian**.

What is in Italian is CaptureMaster's own interface (app, pages and bridge menu), whatever language Capture One uses. An English translation is planned. Until then, see the [glossary](#italian-interface-glossary).

One known difference: if you keep the Viewer in a separate window, the bridge recognizes it by its title only in Italian and English. In other languages the preview may capture the main window instead.

### Do the tools have to be visible in Capture One?

**Almost never.** For example, if the Curve tool is not in any of your tool tabs, you can still use it from the iPad: the value is written straight to the photo. The same goes for all adjustments, styles, layers, masks, star ratings, color tags and exports.

The exceptions:

| Feature | What Capture One needs |
|---|---|
| **Filtering by stars or color tag on the Mac too** | The **Filters** tool in any tool tab, with the tools column visible. If that tab is not open, the bridge opens it for a moment and then goes back to the previous one. |
| **Live preview and zoom** | The bridge records the Capture One window (see [Preview and zoom](#preview-and-zoom)): it must be open on screen, not minimized, with the viewer visible. Zooming may bring it to the front. |
| **Undo, Redo and crop border** | No tool, but they use keyboard shortcuts: Capture One comes to the front and the Accessibility permission is required. |
| **Adding points to the curve** | No tool, but **restart Capture One once** after the first installation. The bridge adds a few helper styles ("C1 Console - Curva…") that Capture One only loads at startup: do not delete them. |

## Installation

**Bridge (Mac)**

```sh
./tools/build-app.sh   # builds "CaptureMaster Bridge.app", installs and opens it
# or, to run it from the terminal:
./run.sh
```

When macOS asks, allow the bridge to control Capture One and grant the other permissions it requests (such as Screen Recording and Accessibility).

**iPad app**

1. Create `ios/Signing.local.xcconfig` containing `DEVELOPMENT_TEAM = YOUR_TEAM_ID`.
2. Open `ios/C1Console.xcodeproj` in Xcode.
3. Change the bundle identifier to one of your own (please do not commit that change).
4. Run the app on your iPad.

## How to use it

Capture One does all the processing on the Mac. The bridge sends the current photo, its settings and the previews to the iPad, and applies in Capture One whatever you do on the iPad.

1. On the Mac, open Capture One and CaptureMaster Bridge (it lives in the menu bar).
2. On the iPad, open CaptureMaster and tap your Mac. Without a shared Wi-Fi network, use **Collegamento diretto** (direct link, with Wi-Fi and Bluetooth on for both). From outside, type the Mac's Tailscale address and tap **Collega** (connect).
3. Enter the PIN shown in the bridge menu.
4. If nothing is open in Capture One, use **Libreria** (library) to open a session or catalog.

**Layouts.** *Console* is the tablet layout with panels and tools. The handheld layout has a large preview and comes in two looks, *Cursori* (sliders) and *Wheels*, which you pick in its settings under **Aspetto handheld**.

**Tethering.** Open the **Tether** tab, set up the camera and tap **SCATTA** (shoot). You can also connect the camera straight to the iPad (**Camera su iPad**).

**Culling and export.** Use **Review** for the grid, filters, stars and color tags. Use **Esporta** to run Capture One recipes on the Mac or to save JPEG copies on the iPad. A long press on the photo also saves a copy.

**Working without the Mac.** On the connection screen, tap **Nuova sessione offline** (new offline session), or **Prosegui una sessione del Mac** (continue a Mac session) while the Mac is still reachable. When you are back, tap **Sincronizza** (sync).

### Italian interface glossary

| In the app | Meaning |
|---|---|
| Base | Exposure and basic adjustments |
| Colore | Color |
| Effetti | Effects |
| Rifiniture | Finishing / detail |
| Stili e preset | Styles and presets |
| Livelli e maschere | Layers and masks |
| Ritaglio e geometria | Crop and geometry |
| Esporta | Export |
| Ricette | Export recipes |
| Libreria | Library |
| Seleziona | Select |
| Copia / Applica | Copy / Apply |
| Annulla | Cancel / Undo |
| Chiudi | Close |
| Salva su File | Save to Files |

## How it works in detail

### The idea

CaptureMaster does not process photos itself: the engine stays **Capture One on the Mac**. The iPad is a remote control with a screen.

```
 iPad (CaptureMaster app)                Mac
 ┌──────────────────────┐   Wi-Fi / cable /  ┌────────────────────────┐   Apple Events   ┌─────────────┐
 │ web interface        │◄── direct link / ─►│ CaptureMaster Bridge   │◄────────────────►│ Capture One │
 │ (Console, Cursori,   │    Tailscale       │ HTTP 8787 · WS 8788    │  ScreenCaptureKit│             │
 │  Wheels) + native    │                    │ (menu bar)             │◄─────────────────│  (window)   │
 │ features (Photos,    │                    └────────────────────────┘                  └─────────────┘
 │ tethering)           │
 └──────────────────────┘
```

1. The iPad opens a WebSocket connection to the bridge and receives the **state**: current photo, adjustment values, filmstrip, stars and color tags, connected camera.
2. When you move a slider or a wheel, the iPad sends a **command** (for example "exposure = +0.4"). The bridge turns it into an Apple Event and Capture One applies it.
3. The bridge captures the Capture One window and sends the **live preview** to the iPad: you see the real result, rendered by Capture One from the RAW file.

### The bridge (Mac)

A Swift app with no external dependencies. It runs in the menu bar and shows its status, addresses and PIN. Each file in `bridge/` handles one area:

| File | Job |
|---|---|
| `main.swift` | HTTP and WebSocket servers, Bonjour advertising, periodic reading of Capture One's state, command dispatch |
| `auth.swift` | Access PIN and cookies for authorized devices |
| `media.swift` | Filmstrip thumbnails and live preview of the Capture One window (ScreenCaptureKit) |
| `zoom.swift` | Real zoom in the Capture One viewer, centered on the point you touch |
| `coloredit.swift` | Color Editor, shooting data, copying and applying selected adjustments |
| `extras.swift` | Styles in folders, style on a layer, curves, tethering settings |
| `masks.swift` | AI masks (subject, background, people), fill/clear, invert, feather, refine, luminosity range |
| `browse.swift` | Browsing the collections of catalogs and sessions |
| `library.swift` | Library: catalogs and sessions found on the Mac and on external drives |
| `export.swift` | Export with Capture One recipes, and JPEG copies for the iPad |
| `tether.swift` | Shots coming from the iPad, adding them to the session, and syncing offline sessions |
| `instant.swift` | Instant preview of a new shot (the JPEG embedded in the RAW) while Capture One imports it |
| `usb.swift` | Cable connection to the iPad through macOS's USB channel |
| `menubar.swift` | Menu bar icon and menu, log in `~/Library/Logs/CaptureMaster Bridge.log` |

The bridge also serves the pages in `web/`, which are bundled into the app when you use `tools/build-app.sh`.

### Connecting

The iPad app finds Macs on its own and tries several routes:

- **Same Wi-Fi network.** The bridge advertises itself with Bonjour (`_c1console._tcp`) and shows up in the list.
- **Direct link.** Without a shared network, the Mac and the iPad talk over Apple's device-to-device Wi-Fi, the same one AirDrop uses.
- **Cable.** With the iPad connected over USB, the bridge opens the connection through macOS's USB channel (the same one Finder and Xcode use).
- **From outside.** Through a VPN such as Tailscale, you type the Mac's address by hand.

The first time, you enter the 6-digit PIN shown in the bridge menu. After that the device is remembered with a cookie.

### Preview and zoom

The preview is the Capture One window, captured with ScreenCaptureKit and sent as JPEG over the WebSocket, only when it changes. This is why macOS asks for the **Screen Recording** permission. When no variant is selected in Capture One, the bridge sends no images and the iPad shows "Seleziona una variante da mostrare" (select a variant to show).

Zoom does not enlarge the preview's pixels: the bridge asks Capture One to really zoom into the point you touched, so the detail you see is the RAW's actual detail. Before/after uses Capture One's own feature.

### The three interfaces

The three pages do the same things with different layouts:

- **Console** (`index.html`): tablet layout, with tool tabs at the bottom, panels and customizable pages.
- **Cursori** (`handheld.html`, "sliders"): large preview with a slider panel at the side.
- **Wheels** (`handheld-nuova.html`): large preview and dials, in the style of Capture One for iPad.

The more complex parts are shared modules, so they are identical everywhere:

| Module | What it does |
|---|---|
| `review.js` | Grid of all photos, filters by stars, tags and format, stars and tags on one or more photos, full-screen view |
| `exportpanel.js` | The whole Export panel: recipes, export on the Mac, JPEG copies on the iPad |
| `expbrowser.js` | Picking the photos to export, with filters and S/M/L thumbnails |
| `library.js` | Library to open sessions and catalogs, or create a new session |
| `copysel.js` | Saving copies to Photos or Files, and the long-press menu on the photo |

### Adjustments, styles, layers

Adjustments (white balance, exposure, HDR, levels, curves, Color Balance, Color Editor, black and white, detail, effects) reach Capture One as values, on the current photo and the selected layer. While you drag, the iPad shows the value immediately; the bridge applies it and the preview updates.

Styles are browsed by folder, with favorites and recents. Press and hold a style to try it, then choose to apply or cancel. Layers can be turned on and off and selected from the iPad, and AI masks can be created without touching the Mac. **Copia** and **Applica** (copy/apply) copy selected adjustments from one photo to others.

### Culling (Review)

Review shows every photo in the open session or collection. You filter by stars, color tag and format, and set stars and tags on one photo or on a group picked with **Seleziona** (select). Thumbnails come in three sizes (S, M, L).

![Review: photo grid with filters, star ratings and color tags](docs/images/review.jpg)

### Export

The **Esporta** (export) panel offers two routes:

- **Recipes on the Mac.** Pick one or more Capture One recipes and tap **Esporta**: files go wherever the recipe says, exactly as if you exported on the Mac.
- **JPEG copy on the iPad.** Pick a size (2048, 3000, 4096 px or original) and tap **Crea** (create): the bridge uses its own recipe ("C1 Console iPad", sRGB JPEG), waits for Capture One to finish and sends the copies to the iPad. Then tap **Salva in Foto** (save to Photos) or **Salva in File** (save to Files).

What gets exported is the photos picked in the grid on the right; if you pick none, the photo on screen. The buttons say how many photos will go ("Esporta 3 foto", "Crea 3 copie").

Shortcut: **press and hold the photo** and pick Salva S (2048 px), Salva M (3000 px), Salva L (original) or Salva su File (save to Files). The copy is saved as soon as it is ready.

### Tethering

- **Camera connected to the Mac.** The Tether tab shows and changes ISO, shutter speed, aperture, exposure compensation and white balance; sets capture name and counter, orientation and the adjustments to apply; **SCATTA** shoots.
- **Camera connected to the iPad** (USB, or Wi-Fi PTP/IP, for example with a Nikon Z8). Each shot is downloaded to the iPad and sent to the Mac. The bridge saves it in the capture folder, named after Capture One's naming format. While Capture One imports the RAW, it shows the embedded JPEG right away.

### Working without the Mac

The app can create **local sessions** on the iPad: the camera shoots to the iPad, photos stay there with stars and picks, and you can make a contact sheet (PDF or JPEG pages) to send right away.

- **Nuova sessione offline** (new offline session): starts from scratch.
- **Prosegui una sessione del Mac** (continue a Mac session): reads the name, naming format and counter of a Mac session, even a **closed** one (from its database), so shot names carry on in order. Shots still queued for the Mac move into the local session.

Back home, **Sincronizza** (sync) sends the files to the Mac. The bridge reopens the right session and, for each file:

1. checks whether an **identical** file is already there (same size and same content): if so, it does not copy it again;
2. otherwise works out the name from Capture One's format and counter, skipping names already used anywhere in the session (Selects folders included);
3. never overwrites an existing file.

It then applies stars and tags and checks that everything arrived.

### Library

When nothing is open in Capture One, the three interfaces open the **Libreria** (library) automatically: recent or all catalogs and sessions, with search, and a button to create a new session. If Capture One is closed, you can launch it from the iPad.

### Folder layout

```
bridge/        Mac bridge (Swift)
ios/           iPad app (Xcode, SwiftUI)
web/           the three interfaces and the shared modules
tools/         build-app.sh (builds and installs the bridge app), icons
run.sh         builds and runs the bridge from the terminal
```

## Security

- The PIN is **on by default**: every device must enter the 6 digits shown in the bridge menu on the Mac, even over a cable.
- You can turn it off from the bridge menu, under **Chiedi il PIN** (ask for the PIN). Without it, anyone who can reach the Mac over the network can control Capture One and see the photos.
- Traffic is **not encrypted** (plain HTTP and WebSocket). Use it only on networks you trust or through a VPN such as Tailscale. Never expose ports 8787/8788 to the internet.
- After 5 different wrong PINs, an address is blocked for 5 minutes. After 50 failures in 15 minutes from any address, devices that have never signed in are blocked too.
- Creating the file `~/Library/Application Support/C1Console/lan-senza-pin` disables the PIN on the local network. Not recommended.

Test new changes on a **copy of a session**, never on a client's job: the bridge writes into Capture One sessions.

## Contributing

1. Fork the repository and create a branch.
2. Make one focused change and test it with Capture One.
3. Keep the three web interfaces equivalent when you add a feature.
4. Open a pull request describing what you changed and how you tested it.

Pull requests are reviewed before being merged. Never include photos, session files, PINs or signing identifiers.

Contributions are accepted under the project license.

## Limitations

- **Not a ready-to-download app.** You build the bridge and the iPad app with Apple's developer tools. With a free Apple account, the iPad app expires after 7 days and must be reinstalled.
- **Capture One.** Tested with 16.8. Filters and the preview rely on internal parts of the program, so they may stop working with other versions or after an update.
- **Camera connected to the iPad.** Built for Nikon and tested only with the Z8. Tethering from the Mac goes through Capture One instead.
- **Screens.** The layout is tuned for the iPad mini. An iPhone version is not planned.
- **Language.** CaptureMaster's interface is in Italian only. Capture One can be in another language, but has only been tested in Italian.
- **Intel Macs.** The bridge compiles but has never been tested.

## What's still missing

CaptureMaster is a work in progress. These are the open points, with no promised dates. If you want to help, the most useful ones are those that need different gear from mine.

**Compatibility**

- [ ] **Other cameras connected to the iPad.** Only the Nikon Z8 has been tested so far. Other Nikon models need testing, and Canon, Sony, Fujifilm and other brands need verified support.
- [ ] **Other Capture One versions.** Only 16.8 has been tested. Earlier and later versions need testing, and so does Capture One in other languages.
- [ ] **Other iPads.** The layout needs checking on 11-inch and 13-inch screens.
- [ ] **Intel Macs.** The bridge compiles but needs testing.

**Language**

- [ ] **English translation** of the app, the pages and the bridge menu, with a language setting.

**Installation**

- [ ] **Ready-to-install builds**, with no need for Xcode or the Terminal.

**Features and security**

- [ ] **Culling existing photos without the Mac:** take the previews of a session on the iPad, add star ratings and color tags, and sync them when you are back.
- [ ] **Encrypted connection** between the iPad and the Mac.
- [ ] **Field testing** of syncing with very large sessions and of remote connections through Tailscale.

Have you tried CaptureMaster with another camera or another Capture One version? Open an [issue](https://github.com/alessiogernone-art/CaptureMaster/issues) and tell us how it went, even if everything worked.

## License

[Apache License 2.0](LICENSE). Copyright 2026 Alessio Gernone. Redistributions must keep the [NOTICE](NOTICE) file.
