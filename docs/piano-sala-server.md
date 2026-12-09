# Sala-server: piano di costruzione (9 dic 2026)

Segue il [progetto](progetto/2026-12-05-sala-design.md). Ogni passo è una PR con i suoi test.

## Passo 1: fondamenta e scelta della copia (0.1.0, fatto)
- Python 3.13, FastAPI, SQLite con migrazioni Alembic, come Jade-Server. Docker, CI, immagine su ghcr.io da main.
- Accesso con l'account Jellyfin (password o sessione dell'app); chi amministra Jellyfin amministra Sala-server.
- Preferenze del primo avvio: lingue dell'audio in ordine, "va bene anche la lingua originale" (con l'elenco
  delle lingue originali accettate), sottotitoli, lingua del catalogo, risoluzione massima, limiti di GB per
  risoluzione, minimo di persone che condividono, parole da evitare. Finché non si salvano, `setupNeeded`.
- Catalogo TMDB con la chiave di chi installa (v3 o token v4), controllata prima di salvarla e mai rimandata.
- "Ce l'ho già": Jellyfin cercato per ID TMDB/IMDb, poi titolo e anno.
- Fonti Torznab/RSS aggiunte da chi installa, con prova. Ricerca per IMDb e poi per titolo e anno, tutte le fonti
  insieme, errori per fonte senza fermare le altre. XML letto con defusedxml.
- Lettura dei nomi delle copie (risoluzione, sorgente, codec, HDR/Dolby Vision, lingue audio e sottotitoli; le
  parole del titolo non contano come tag) e punteggio con motivi in italiano. Copia senza lingua dichiarata =
  lingua originale del film. Copie da cinema, oltre il limite di GB o senza nessuno che le condivide non vengono
  mai scelte da sole: se non ne resta nessuna, "Ti serve una scelta".
- Nomi per Jellyfin `Titolo (Anno) [tmdbid-N]`, scelta del file del film (niente campioni, extra, programmi,
  archivi), hardlink nella cartella dei film con ripiego sulla copia.
- I download stanno in `.sala-download` dentro la cartella dei film montata una sola volta: Linux rifiuta gli
  hardlink tra due montaggi diversi anche sullo stesso disco. Il file `.ignore` tiene Jellyfin lontano.

## Passo 2: richieste e download (0.2.0, fatto)
- Tabelle richieste e copie; stati: in coda, cerco, ti serve una scelta, in arrivo, sistemo, aggiorno Jellyfin,
  pronto, non riuscito, annullato. Una richiesta viva per film.
- Motore libtorrent 2.x incorporato (ruota pronta per Python 3.13 su x86_64), dietro un'interfaccia con un
  finto per i test. Coda, limiti di velocità, condivisione dopo il download (rapporto o ore).
- Worker: richiesta > ricerca > scelta automatica o attesa > download > controllo file (copia cattiva = si passa
  alla successiva) > hardlink > aggiornamento della sola libreria film > pronto.
- Copia migliore di un film già presente: la vecchia nel cestino del server per 30 giorni.
- Eventi in tempo reale (SSE) per le app.
- Dopo un riavvio i download e le condivisioni ripartono da soli (libtorrent ricontrolla i pezzi già presenti).

## Passo 3: pagina web (0.3.0, fatto) e 1.0
- Pagina di configurazione (primo avvio con le lingue, Jellyfin, TMDB, fonti, limiti, VPN) e ricerca semplice
  per chiedere film finché l'app non c'è. Stile come le app: nero, font di sistema, azzurro.
- Pagina in `web/`, file semplici senza build, servita dal server; eventi con `?token=` perché EventSource non manda intestazioni.
- Per la 1.0 resta la VPN facoltativa: compose d'esempio con un container VPN e blocco dei download se cade.
- Pagina Informazioni con l'attribuzione TMDB.

## Fase 0 in parallelo: prova dei player
Serve l'elenco dei formati dei film veri del NAS: vedi [prova-player.md](prova-player.md).
