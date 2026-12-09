# Sala-server

Sala-server è il compagno facoltativo dell'app **Sala**, un client di Jellyfin per guardare i propri film.
Quando l'app è collegata a Sala-server compaiono le richieste: cerchi un film, il server trova chi lo
condivide, lo riceve, lo sistema nella cartella dei film come vuole Jellyfin e aggiorna la libreria.

> Stato: fondamenta (versione 0.1). Accesso con Jellyfin, preferenze del primo avvio, catalogo TMDB,
> controllo "ce l'ho già", fonti Torznab e scelta della copia spiegata. Il download e la sistemazione
> arrivano nella prossima versione. Il progetto completo è in [docs/progetto](docs/progetto).

## Cosa serve

- Jellyfin (Sala-server entra con gli stessi account: chi amministra Jellyfin amministra Sala-server).
- Una chiave gratuita di TMDB, per il catalogo dei film.
- Almeno una fonte Torznab o RSS aggiunta da te (per esempio un Jackett che hai già). **Sala-server non
  contiene, non preimposta e non consiglia nessun sito.**
- La cartella dei film di Jellyfin e quella dei download sullo **stesso volume**, così il film finito è un
  collegamento (hardlink) e non occupa spazio due volte.

## Avvio

```sh
cp docker-compose.yml /percorso/sala-server/
# cambia le cartelle e SALA_JELLYFIN_API_KEY (Jellyfin › Pannello di controllo › Chiavi API)
docker compose up -d
```

Poi, da amministratore Jellyfin:

1. `PUT /api/v1/settings/preferences` con le lingue dell'audio in ordine (per esempio `["it"]`) e se va bene
   anche la lingua originale del film. Finché non lo fai, `/api/v1/health` risponde `"setupNeeded": true`.
2. `PUT /api/v1/settings/tmdb` con la tua chiave TMDB.
3. `POST /api/v1/sources` con nome, indirizzo Torznab e chiave.

La pagina web di configurazione arriva con la versione 1.0. Intanto l'API è documentata su `/docs`.

## API (v1)

| Metodo | Percorso | Cosa fa |
| --- | --- | --- |
| GET | `/api/v1/health` | Stato del server, aperto a tutti |
| POST | `/api/v1/auth/login` | Accesso con nome e password di Jellyfin |
| POST | `/api/v1/auth/jellyfin` | Accesso con la sessione Jellyfin che l'app ha già |
| GET/PUT | `/api/v1/settings/preferences` | Lingue, risoluzione massima, limiti di GB |
| GET/PUT | `/api/v1/settings/tmdb` | Chiave TMDB (mai rimandata indietro) |
| GET/POST/PUT/DELETE | `/api/v1/sources` | Fonti Torznab/RSS |
| GET | `/api/v1/catalog/search?q=` | Cerca nel catalogo |
| GET | `/api/v1/movies/{tmdbId}` | Scheda del film, con `inLibrary` se Jellyfin ce l'ha già |
| GET | `/api/v1/movies/{tmdbId}/copies` | Copie trovate, la migliore prima, con i motivi |

## Uso responsabile

Sala-server è uno strumento neutro, come un client BitTorrent: non ospita né indicizza contenuti e non
contiene indirizzi di siti. Le fonti le aggiunge chi lo installa, che è responsabile di cosa scarica e
condivide e di rispettare le leggi del proprio paese e i diritti d'autore. Usalo per opere di pubblico
dominio, con licenze libere o che hai il diritto di copiare.

## Sviluppo

```sh
uv sync
uv run pytest -q
uv run ruff check . && uv run ruff format --check .
```

Dati del catalogo forniti da TMDB. Questo prodotto usa l'API di TMDB ma non è approvato né certificato da TMDB.

Licenza AGPL-3.0.
