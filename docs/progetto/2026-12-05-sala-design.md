# Sala: progetto (aggiornato 9 dic 2026, da approvare)

## Cos'è e perché
Sala è una famiglia di tre pezzi per i **film**, con lo stesso schema di Jade:

- **App Sala** (Mac e iPad, poi Android TV): un client di Jellyfin per sfogliare e guardare la propria libreria di film. Funziona da sola, come Swiftfin o Infuse.
- **Sala-server** (facoltativo): un container Docker accanto a Jellyfin. Quando l'app è collegata a Sala-server compaiono le richieste: cerchi un film, il server trova chi lo condivide, lo riceve via BitTorrent, lo rinomina come vuole Jellyfin e aggiorna la libreria.
- Una pagina web minima del server, solo per configurarlo.

Perché: oggi su un NAS di casa ci sono troppi pezzi che si sovrappongono (qBittorrent, un'interfaccia fatta in fretta con il suo backend, qui, Jackett, resti di arr-stack e bobarr) e il 4K va lento nel player UGREEN mentre su Prime va bene. Mattia vuole cancellare quei pezzi e avere una cosa sola, scritta da noi, ispirata a Jade (scelta del 5 dic, schema server + app proposto da Mattia il 5 dic).

Progetto separato da Jade: nome, repo e marketing diversi. Open source.

## Obiettivi
- Dal titolo al film in Jellyfin senza toccare nient'altro.
- Guardare i film senza far lavorare il NAS: le app leggono i file così come sono (riproduzione diretta), anche MKV, HEVC, HDR, audio DTS/TrueHD e sottotitoli grafici, per quanto il dispositivo lo permette.
- Scelta automatica della copia migliore, spiegata in parole, con la possibilità di sceglierne un'altra.
- Alla fine si spengono e cancellano qBittorrent, qui, l'interfaccia attuale e Jackett.

## Fuori (non-obiettivi)
- Serie TV (forse un giorno, non ora).
- iPhone e Apple TV (non nelle prime versioni; l'app Apple è SwiftUI, quindi iPhone viene quasi gratis più avanti).
- Controllo automatico delle uscite future ("Desiderati"): forse dopo.
- Sottotitoli scaricati automaticamente, conversione dei file sul server.

## Cosa la renderebbe un fallimento anche se "funziona"
- Diventa complicata da configurare come gli strumenti che sostituisce.
- Il repo nomina o preimposta siti di torrent.
- I film 4K vanno a scatti come nel player UGREEN.
- Riempie il NAS o scarica doppioni di film già presenti.

## Vincoli
- Il server gira su un NAS con poca memoria libera (7.5 GB totali): obiettivo sotto i 300 MB a riposo. Il processore non regge la conversione del 4K in tempo reale: niente transcodifica come strada principale.
- Dispositivi di Mattia: Mac, iPad, Android TV (non Apple TV per ora).
- Neutralità (come Jade-Server, "opzione B"): nessun sito o indexer preimpostato o nominato nel codice, nella documentazione o negli esempi; le fonti le aggiunge chi installa; README con "Uso responsabile". L'app da sola non contiene niente di BitTorrent: le richieste esistono solo se l'utente collega un Sala-server (come Jade con Jade-Server), così l'app può andare sull'App Store.
- Testi in italiano (inglese quando diventa pubblico).

## Strade considerate
1. **Server + app separate, come Jade (scelta di Mattia, 5 dic).** App = client Jellyfin; server facoltativo per le richieste.
2. Un solo server con interfaccia web per tutto (la prima idea del 5 dic). Più semplice, ma lascia la visione al player UGREEN/Jellyfin che oggi va lento, e mescola il client lecito con la parte torrent.
3. Server + interfaccia sopra qBittorrent/Jackett. Scartata: non toglie nessun pezzo.

Dentro il server resta la scelta del 5 dic: **tutto in un container** con il motore torrent incorporato (libtorrent), niente qBittorrent.

## Sala-server (scelte prese)
- **Base tecnica:** come Jade-Server: Python, FastAPI, SQLite con migrazioni, eventi in tempo reale (SSE), immagine Docker su ghcr.io, CI su GitHub. AGPL-3.0.
- **Accesso:** login con l'account Jellyfin. Chi ha un account Jellyfin può chiedere film; l'amministratore di Jellyfin cambia le impostazioni.
- **Catalogo:** TMDB (chiave gratuita per ogni installazione, attribuzione nella pagina Informazioni). Titolo, anno, trama in italiano, lingua originale, ID TMDB/IMDb.
- **Già in libreria:** prima di cercare chiede a Jellyfin (per ID, poi titolo+anno). Se c'è lo dice; si può chiedere comunque (per esempio una qualità migliore).
- **Fonti:** fase 1 indirizzi Torznab/RSS inseriti dall'utente (funziona con il Jackett già presente); fase 2 definizioni di siti caricate da una cartella dell'utente nel formato aperto YAML di Jackett/Prowlarr (Cardigann). Il repo contiene il lettore, non le definizioni.
- **Punteggio delle copie:** lingua dell'audio, sottotitoli, risoluzione, sorgente, dimensione rispetto a un limite, quante persone la condividono, parole da evitare (CAM, TS). **Adatta allo streaming:** per il 4K preferire WEB-DL (15-25 GB) ai remux (50-80 GB), con limite di GB scelto dall'utente. Se nessuna copia supera la soglia: "Ti serve una scelta".
- **Lingue (Mattia, 9 dic):** si scelgono al primo avvio, non sono fisse: elenco di lingue dell'audio preferite in ordine, più l'opzione "va bene anche la lingua originale del film" (per Mattia: italiano, poi originale se è inglese). Stessa cosa per i sottotitoli.
- **Download:** libtorrent nel container, coda, limiti di velocità, regole di condivisione dopo il download (rapporto o tempo).
- **Sistemazione:** hardlink del file video in `Film/Titolo (Anno) [tmdbid-123]/Titolo (Anno) [tmdbid-123].mkv` (niente spazio doppio, la condivisione continua), poi aggiornamento della libreria Jellyfin. Scarta campioni, eseguibili, archivi sospetti; un torrent con solo .exe o archivi è una copia cattiva e si passa alla successiva.
- **Copia migliore di un film già presente (scelta di Claude):** quando la nuova arriva prende il posto della vecchia; la vecchia va nel cestino del server per 30 giorni (come Jade-Server) e smette di essere condivisa.
- **Dove si usa (scelta di Claude):** in casa e da fuori con Tailscale, come Jellyfin oggi; niente esposizione su internet. Il 4K diretto da fuori casa non è un obiettivo.
- **VPN facoltativa** dalla prima versione, con blocco dei download se cade (compose di esempio con un container VPN accanto). Mattia (5 dic): il rischio è lo stesso di qBittorrent, la accende lui se vuole.
- **Pagina web del server:** solo configurazione (Jellyfin, chiave TMDB, fonti, cartelle, preferenze copie, VPN) e stato. Le richieste si fanno dalle app.
- **API per le app:** catalogo e ricerca, scheda film con la copia scelta, richieste, "I miei film" (da scegliere, in arrivo, pronti), elenco copie con motivi, avanzamento via SSE, salute del server. Documentata con OpenAPI, versionata.

## App Sala per Mac e iPad (scelte prese)
- SwiftUI multipiattaforma (un solo progetto per Mac e iPad), come Jade. Stile come Jade: nero, font di sistema, riquadri #1C1C1E, azzurro #6CB4FF, pulsanti tinti. Bozze: https://claude.ai/artifact/3UaCFtsGjxpyi9hehZm5Fm.
- **Senza server:** login Jellyfin, libreria film (recenti, generi, tutti), scheda film, riproduzione, continua a guardare, ricerca nella libreria.
- **Con Sala-server:** in più Scopri (catalogo TMDB), "Cerca chi lo condivide", I miei film, Scegli una copia; in fondo alla barra laterale il film in arrivo.
- **Riproduzione diretta:** il file va dal NAS all'app senza conversione. Player: VLCKit (lo usa Swiftfin) o il player di sistema quando il formato lo permette; la scelta finale dopo una prova con file veri (fase 0). Conversione di Jellyfin solo come ripiego.
- Testi: si parla di persone che condividono, mai di torrent o "nostri server" ("Cerca chi lo condivide", "Lo ricevi da 38 persone", "Condivisa da 412 persone").
- Distribuzione: come Jade (IPA/AltStore), App Store più avanti.

## App Sala per Android TV
- Kotlin, Compose per TV, pensata per il telecomando (fuoco grande, file orizzontali). Stessa struttura dell'app Apple, niente funzioni in più.
- Riproduzione diretta con Media3 (il player di Google) più l'estensione ffmpeg per gli audio che la TV non legge; scelta finale dopo la prova con file veri.
- Distribuzione: APK, Play Store più avanti.

## Simili già esistenti
- Swiftfin, Infuse, Streamyfin, Findroid: client Jellyfin. Sala si distingue con le richieste del server e la scelta della copia spiegata.
- Reiverr (AGPL): tutto in uno con torrent incorporato, pensato per TV, con un suo lettore.
- Jellyseerr/Overseerr: solo richieste, servono Radarr e un client torrent.

## Repository
- `sala-server` (esiste): server, pagina web di configurazione, documenti.
- `sala-apple` (da creare): app Mac e iPad.
- `sala-android` (da creare): app Android TV.

## Fasi
0. **Prove (pochi giorni):** riproduzione diretta di 3-4 file veri del NAS (un 4K HDR HEVC, un MKV con DTS, uno con sottotitoli PGS) su Mac, iPad e Android TV con i player candidati, misurando se scatta. Decide i player. In parallelo: fondamenta di sala-server (login Jellyfin, database, Docker, CI).
1. **Sala-server 1.0:** catalogo, controllo libreria, fonti Torznab/RSS, punteggio, download, sistemazione, Jellyfin, API, pagina di configurazione, VPN facoltativa. La pagina del server ha anche una ricerca semplice per chiedere film finché l'app non c'è (scelta di Claude).
2. **App Mac/iPad 1.0:** libreria e riproduzione diretta senza server; richieste con server. Da qui si spengono qBittorrent e l'interfaccia attuale (Jackett resta).
3. **Via Jackett:** lettore delle definizioni da cartella, con importazione automatica dei siti già configurati in Jackett (si legge la sua cartella), poi Jackett si cancella.
4. **App Android TV 1.0.**
5. Rifinitura: cronologia, pulizia download vecchi, spazio libero, iPhone.

## Lasciato a chi costruisce
- Struttura interna dei moduli, formato del punteggio e soglie di partenza.
- Quanto del formato Cardigann supportare e cosa dichiarare non supportato.
- Dettagli dell'API (nomi, paginazione), purché documentata e versionata.
