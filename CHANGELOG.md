# Novità di Sala-server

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
