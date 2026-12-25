# Novità di Sala-server

## 1.5.0

Novità
- Film in due lingue. Sala preferisce le copie che hanno insieme la tua lingua e quella originale del film, così puoi cambiare audio mentre guardi. Prima una copia solo in inglese poteva passare davanti a una con italiano e inglese. Vale anche per le serie.
- Se per un film nessuna copia dice di avere tutte e due le lingue, Sala ti chiede quale prendere invece di sceglierne una con una lingua sola. Le due scelte si spengono da Impostazioni › Lingue.
- Un film viene cercato anche con il titolo nella lingua del catalogo ("Il cavaliere oscuro"), non solo con quello originale.
- Quando un film è arrivato, Sala legge le lingue audio dentro il file: se ne manca una che volevi, lo scrive accanto al film.
- A un film che hai già si può aggiungere un'altra lingua, dalla sua scheda nell'app Sala (0.8.3) o nella pagina web. Sala riceve una copia in quella lingua, controlla che il montaggio sia lo stesso e ne aggiunge l'audio al tuo file, anche se le due copie partono in momenti diversi o vanno a 24 e 25 fotogrammi. Se non combaciano, il film resta com'è. Il file di prima resta nel cestino di Sala per 30 giorni.
- API: `language` in `POST /api/v1/requests`; `bothLanguages` e `fileAudio` nelle copie; `preferBothLanguages` e `askWithoutBoth` nelle preferenze.

## 1.4.2

Sistemato
- Da fuori casa i film passavano dal ponte al massimo a una sessantina di Mbps, molto meno su un NAS, occupando un intero processore. Ora il limite è la linea di casa.

## 1.4.1

Sistemato
- Durante una ricerca nelle fonti il server teneva occupato il suo database: se la ricerca durava più di 5 secondi, le altre richieste potevano fallire con "database is locked". Lo stesso succedeva chiedendo una serie intera.
- Se il server si spegneva durante una ricerca, la richiesta restava ferma su "Cerco chi lo condivide". Ora la ricerca riparte.
- L'ultimo accesso di una persona si salva al massimo ogni 5 minuti, non a ogni richiesta.

## 1.4.0

Novità
- Da fuori casa senza VPN: Sala-server fa da ponte verso sé stesso e verso Jellyfin con iroh, senza aprire porte sul router. Lo userà l'app Sala dalla versione 0.8.
- Pagina `/pair` con un QR per abbinare iPad e iPhone (10 minuti, un solo dispositivo), anche da Impostazioni › Da fuori casa.
- Prova di velocità attraverso il ponte, perché l'app scelga la qualità del film prima di farlo partire.
- Ha identità e porta sue (UDP 8586): convive con il ponte di Jade-Server sullo stesso NAS. Impostazioni `SALA_BRIDGE_ENABLED`, `SALA_BRIDGE_PORT` e `SALA_BRIDGE_RELAY`.
- API: `GET /api/v1/bridge`; `GET /api/v1/health` dice lo stato del ponte.

## 1.3.0

Novità
- Serie TV. Cerca trova film e serie insieme; la scheda della serie mostra le stagioni con quanti episodi hai già in Jellyfin, e aprendo una stagione ogni episodio (in Jellyfin, in arrivo, manca, non ancora uscito).
- Si chiede una stagione ("Scarica quelli che mancano"), tutto quello che manca della serie, oppure un solo episodio. Sala chiede solo gli episodi già usciti che Jellyfin non ha.
- Sala cerca prima la stagione intera, poi gli episodi singoli; preferisce la copia che porta tutti gli episodi che mancano. Da una stagione intera, o da un pacchetto con più stagioni, riceve solo i file degli episodi che servono.
- Ogni episodio va nella cartella della serie come vuole Jellyfin (`Titolo (Anno) [tmdbid-N]/Season 02/Titolo S02E05.mkv`), con i sottotitoli accanto. Se la serie è già in Jellyfin usa la sua cartella e la cartella della stagione che c'è già (anche "Stagione 2").
- Se una copia non porta tutti gli episodi, Sala passa da sola alla copia successiva per quelli che mancano. Se nessuno li condivide, la richiesta finisce con gli episodi arrivati e dice quali mancano; "Cerca quelli che mancano" riprova.
- Peso massimo per episodio nelle Impostazioni (2, 4 e 10 GB per 720p, 1080p e 4K); una stagione intera conta il peso diviso per gli episodi.
- Nuova cartella `/series` (`SALA_SERIES_DIR`) e `SALA_JELLYFIN_SERIES_PATH`; le serie compaiono solo se la cartella c'è. Dopo ogni stagione Sala aggiorna solo le librerie serie di Jellyfin.
- API: `GET /api/v1/catalog/search?kind=all|tv`, `GET /api/v1/catalog/trending?kind=tv`, `GET /api/v1/series/{tmdbId}`, `GET /api/v1/series/{tmdbId}/seasons/{n}`, `POST /api/v1/requests` con `{"kind": "tv", "season": 2, "episodes": [5]}`. Senza `kind` tutto funziona come prima.
- "I miei film" diventa "I miei titoli".

Sistemato
- I nomi delle copie con "S02E05" o "Stagione 2" prima delle lingue ora vengono letti bene (prima "ITA" dopo "S02E05" poteva sfuggire).

## 1.2.0 (20 dicembre 2026)

Novità
- "I miei film" mostra anche i film che hai già in Jellyfin, con le locandine e una ricerca tra i tuoi film.
- Nei risultati di ricerca e tra i film di tendenza, quelli che hai già hanno il segno "Ce l'hai".
- Nuovi `GET /api/v1/library` (i film in Jellyfin) e `GET /api/v1/library/{id}/poster` (la locandina passa da Sala-server, così si vede anche da fuori casa), per le app.

Questa versione sostituisce l'elenco della 1.1.1 con una sola lettura della libreria, usata da ricerca, tendenze, scheda del film e "I miei film".

Sistemato
- Il controllo "ce l'ho già" cercava in Jellyfin solo per titolo: un film che Jellyfin chiama con un altro nome (per esempio in inglese) non veniva riconosciuto. Ora Sala legge tutta la libreria e confronta prima gli ID di TMDB e IMDb.

## 1.1.1 (20 dicembre 2026)

Novità
- La ricerca segna i film che hai già in Jellyfin (`inLibrary` su ogni risultato di `GET /api/v1/catalog/search`): Sala-server legge l'elenco dei film una volta ogni 5 minuti e lo rilegge subito dopo ogni film aggiunto. Era già impossibile chiedere un doppione (il server risponde «Questo film è già in Jellyfin»), ora lo si vede prima.
- Serve all'app Sala per iPad, che da questa versione cerca e aggiunge film.

## 1.1.0 (20 dicembre 2026)

Novità
- Pagina web rifatta da capo, pensata prima per il telefono: barra in basso con Cerca, I miei film e Impostazioni; barra laterale dal computer.
- La pagina Cerca non è più vuota: in cima i film in arrivo con l'immagine del film, l'avanzamento e il tempo che manca, sotto i film di tendenza della settimana (da TMDB).
- Scheda del film con l'immagine grande, un solo pulsante ("Scarica il film") e lo stato della richiesta se l'hai già chiesto.
- La scelta della copia si apre in un pannello dal basso: qualità e peso in grande, poi chi la condivide e il perché in una lista (cosa va bene, cosa no).
- Impostazioni divise in Lingue, Qualità e spazio, Fonti e Catalogo; le regole meno usate sono chiuse in "Altre regole"; il pulsante Salva compare solo quando cambi qualcosa.
- Nuovo `GET /api/v1/catalog/trending` (film di tendenza della settimana) e campo `backdropUrl` sulle richieste, per le app.

Sistemato
- Sul telefono il menu andava a capo e "Impostazioni" finiva su una seconda riga.
- La tabella delle fonti non stava nello schermo del telefono.
- Testo ripetuto nella spiegazione delle lingue ("da solo solo").
