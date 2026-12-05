# Sala: progetto (bozza 5 dic 2026, da approvare)

## Cos'è e perché
Sala è un server in un solo container Docker, con interfaccia web, che fa tutto il giro per i **film**: cerchi un film, Sala trova la copia migliore via torrent, la scarica, la rinomina come vuole Jellyfin e aggiorna la libreria.

Perché: oggi su un NAS di casa servono troppi pezzi che si sovrappongono (qBittorrent, un'interfaccia fatta in fretta con il suo backend, qui, Jackett, resti di arr-stack e bobarr). Mattia vuole cancellarli e avere una cosa sola, semplice, scritta da noi, ispirata a Jade-Server (stessa impostazione: Python, login con Jellyfin, punteggio delle copie, coda, sistemazione dei file).

Progetto separato da Jade: nome, repo e marketing diversi. Open source. Repository: `sala-server` (motore e API); l'interfaccia web parla col server solo tramite API e per ora vive nello stesso repo in una cartella `web/`, separata dal codice del server (scelta del 5 dic: tutto in sala-server per ora). L'immagine Docker contiene server e interfaccia già pronta.

## Obiettivi
- Un container, una pagina web da usare bene dal telefono.
- Dal titolo al film in Jellyfin senza toccare nient'altro.
- Scelta automatica della copia migliore, con la possibilità di sceglierne un'altra a mano.
- Alla fine si possono spegnere e cancellare qBittorrent, qui, l'interfaccia attuale e Jackett.

## Fuori (non-obiettivi)
- Serie TV (forse un giorno, non ora).
- App iPhone/Android, App Store.
- Controllo automatico delle uscite future ("Desiderati"): forse dopo.
- Sottotitoli automatici, conversione dei file, streaming: lo fa Jellyfin.

## Cosa la renderebbe un fallimento anche se "funziona"
- Diventa complicata da configurare come gli strumenti che sostituisce.
- Il repo nomina o preimposta siti di torrent.
- Scarica senza che Mattia sappia che il suo IP è esposto.
- Riempie il NAS o scarica doppioni di film già presenti.

## Vincoli
- Deve girare su un NAS di casa con poca memoria libera: Sala deve stare leggera (obiettivo indicativo sotto i 300 MB a riposo).
- Porta predefinita libera dai servizi più comuni (non 8080, 8096, 5030).
- Neutralità (come Jade-Server, "opzione B"): nessun sito o indexer preimpostato o nominato nel codice, nella documentazione o negli esempi; le fonti le aggiunge chi installa; README con sezione "Uso responsabile".
- Testi dell'interfaccia in italiano (inglese dopo, se il progetto diventa pubblico per davvero).

## Strade considerate
1. **Tutto in un container (scelta di Mattia, 5 dic).** Server Python con motore torrent incorporato (libtorrent, la stessa libreria di qBittorrent). Un pezzo solo da installare e aggiornare.
2. Sala più qBittorrent in un secondo container. Download più collaudato, ma restano due pezzi e qBittorrent da configurare. Scartata perché va contro il motivo del progetto.
3. Solo un'interfaccia sopra qBittorrent e Jackett (quello che c'è adesso, rifatto meglio). Scartata: non toglie nessun pezzo.

## Come funziona (scelte prese)
- **Base tecnica:** come Jade-Server: Python, FastAPI, SQLite con migrazioni, eventi in tempo reale (SSE) per l'avanzamento, immagine Docker su ghcr.io, CI su GitHub. Licenza AGPL-3.0 come Jade-Server.
- **Accesso:** login con l'account Jellyfin (come Jade-Server). Chi può chiedere film = chi ha un account Jellyfin; l'amministratore di Jellyfin vede tutto e cambia le impostazioni.
- **Catalogo film:** ricerca per titolo con locandina, anno, trama in italiano. Ogni film ha un ID univoco (TMDB/IMDb) che serve anche per i nomi dei file e per capire se è già in libreria.
- **Già in libreria:** prima di cercare, Sala chiede a Jellyfin se il film c'è già (per ID, poi per titolo+anno). Se c'è, lo dice e chiede conferma per scaricarlo comunque (stessa logica di Jade-Server dopo i doppioni del 2 dic).
- **Fonti di ricerca:**
  - Fase 1: indirizzi Torznab o RSS inseriti dall'utente. Funziona subito con il Jackett già presente.
  - Fase 2: definizioni di siti caricate da una cartella dell'utente, nello stesso formato aperto YAML usato da Jackett/Prowlarr (Cardigann). Il repo contiene il lettore delle definizioni, non le definizioni. Così Jackett si può cancellare.
- **Punteggio delle copie:** risoluzione, sorgente (BluRay/WEB/…), lingua dell'audio, dimensione rispetto a un limite, numero di fonti attive, parole da evitare (es. CAM, TS). Le preferenze si impostano in una pagina. La copia migliore parte da sola; se nessuna supera la soglia, il film va in "Da scegliere" con l'elenco delle copie.
- **Lingua (Mattia, 5 dic):** prima scelta audio italiano; se il film è originale in inglese va bene anche solo inglese; per film in altre lingue serve l'italiano. La lingua originale viene dal catalogo.
- **Download:** libtorrent dentro il container, con una coda (quanti film insieme), limiti di velocità, e regole di condivisione dopo il download (fino a un rapporto o un tempo, poi stop). Avanzamento in tempo reale nella pagina.
- **Sistemazione:** il file video principale viene collegato (hardlink, quindi niente spazio doppio e la condivisione continua) in `Film/Titolo (Anno) [tmdbid-123]/Titolo (Anno) [tmdbid-123].mkv`, poi Sala chiede a Jellyfin di aggiornare la libreria. Campioni, file .exe, archivi sospetti vengono scartati. Se il torrent contiene solo .exe o archivi, la copia è segnata come cattiva e si passa alla successiva.
- **IP e VPN (opzione disponibile dalla fase 1; Mattia 5 dic: rischio uguale a qBittorrent che già usava, la accende lui se vuole):** Tailscale non nasconde l'IP verso gli altri utenti torrent, quindi serve una VPN con porta aperta solo per Sala (e volendo slskd). Facoltativa ma presentata subito, nella pagina iniziale e nel README: Sala segnala se sta scaricando con l'IP di casa. Modo previsto: un compose di esempio con un container VPN accanto (tipo gluetun) e Sala che esce solo da lì, più il controllo che la VPN sia su prima di avviare un download ("kill switch": se la VPN cade, i download si fermano).
- **Primo avvio:** configurazione minima da file .env (indirizzo Jellyfin, cartelle), il resto dalla pagina Impostazioni.

## Interfaccia (bozze: https://claude.ai/artifact/3UaCFtsGjxpyi9hehZm5Fm)
- Pensata per iPad e computer (non telefono prima), pulita come l'app Jade: sfondo nero, font di sistema (SF su Apple, Inter altrove), riquadri grigi arrotondati #1C1C1E, titoli grandi in grassetto. Colore d'azione azzurro #6CB4FF (diverso dal giallo di Jade), pulsanti "tinti" come in Jade.
- Barra laterale: Sala, ricerca, Scopri, I miei film, Impostazioni; in fondo il film in arrivo con l'avanzamento (come il mini player di Jade).
- Scopri: grande riquadro del film più cercato con "Aggiungi a Jellyfin", poi file di locandine (da TMDB).
- Scheda film: sfondo sfumato, locandina, titolo, "Aggiungi a Jellyfin" e "Cambia copia", trama e la copia che scarica (qualità, audio, sottotitoli, peso, tempo).
- I miei film: Ti serve una scelta, In arrivo, Pronti in Jellyfin (elenco come le tracce di Jade).
- Scegli una copia: finestra con le copie, cosa va e cosa no, nome tecnico piccolo, "Usa questa".
- Si parla di film e di persone che li condividono (com'è davvero BitTorrent), mai di torrent, siti o "nostri server": "Cerca chi lo condivide", "Lo ricevi da 38 persone", "Condivisa da 412 persone", "Mentre la ricevi, Sala la condivide a sua volta". Le parole tecniche restano nelle Impostazioni (scelta di Mattia, 5 dic).

## Simili già esistenti
- Reiverr (AGPL): tutto in uno con torrent incorporato, ma pensato per la TV e con un suo lettore. Sala invece è per il telefono e lascia la visione a Jellyfin.
- Jellyseerr/Overseerr: solo richieste, servono Radarr e un client torrent a parte.

## Fasi
0. Fondamenta: repo `sala`, server vuoto con login Jellyfin, database, Docker, CI.
1. Primo film arrivato: catalogo, controllo libreria, fonti Torznab/RSS, punteggio, download, sistemazione, aggiornamento Jellyfin, interfaccia web delle bozze, VPN facoltativa con blocco se cade. Da qui Sala sostituisce qBittorrent e l'interfaccia attuale (Jackett resta acceso).
2. Via Jackett: lettore delle definizioni da cartella.
3. (La VPN è passata in fase 1.)
4. Rifinitura: interfaccia più curata, cronologia, pulizia download vecchi, statistiche spazio.

## Lasciato a chi costruisce
- Libreria esatta per il catalogo (TMDB con chiave gratuita dell'utente, oppure la ricerca film di Jellyfin che usa già TMDB senza chiave) e struttura interna dei moduli.
- Formato preciso del punteggio e soglie di partenza.
- Quanto del formato Cardigann supportare (login con cookie, selettori, paginazione) e cosa dichiarare non supportato.
