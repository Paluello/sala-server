# Sala-server

Sala-server è il compagno facoltativo dell'app **Sala**, un client di Jellyfin per guardare i propri film.
Quando l'app è collegata a Sala-server compaiono le richieste: cerchi un film, il server trova chi lo
condivide, lo riceve, lo sistema nella cartella dei film come vuole Jellyfin e aggiorna la libreria.

> Stato: versione 1.1, con la pagina web su `http://IP-del-NAS:8585`. Accesso con Jellyfin, preferenze del primo avvio, catalogo TMDB,
> controllo "ce l'ho già", fonti Torznab, scelta della copia spiegata, download con il motore BitTorrent
> incorporato (libtorrent), sistemazione nella cartella dei film e aggiornamento di Jellyfin. VPN facoltativa
> con pausa dei download se cade. Il progetto completo è in [docs/progetto](docs/progetto).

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

Poi apri `http://IP-del-NAS:8585` ed entra con un account amministratore di Jellyfin. Il primo avvio chiede tre
cose: le lingue dell'audio in ordine (e se va bene anche la lingua originale del film), la chiave TMDB e la prima
fonte. Se scegli la tua lingua e accetti l'originale, Sala preferisce le copie che le hanno tutte e due. Dopo puoi cercare un film, chiederlo e seguirlo in "I miei film". L'API è documentata su `/docs`.

## VPN (facoltativa)

[docker-compose.vpn.yml](docker-compose.vpn.yml) mette Sala-server nella rete di un container VPN. Con
`SALA_VPN_REQUIRED=true` Sala-server chiede ogni pochi secondi alla VPN se è collegata e, se non lo è, mette in
pausa download e condivisioni finché non torna. Il firewall del container VPN blocca comunque tutto il traffico
fuori dal tunnel. `/api/v1/health` dice `"vpn": "ok"`, `"down"` o `"off"`.

## Da fuori casa

Sala-server fa anche da ponte: da fuori l'app raggiunge lui e Jellyfin attraverso [iroh](https://iroh.computer),
senza VPN, senza dominio e senza aprire porte sul router. Serve l'app Sala dalla versione 0.8.

- **Abbinare un dispositivo:** da casa apri `http://IP-del-NAS:8585/pair` (o Impostazioni › Da fuori casa) e
  inquadra il QR. Vale 10 minuti e per un solo dispositivo. Jellyfin chiede comunque il suo accesso.
- **Collegamento diretto:** quando le due reti lo permettono i dati vanno dal NAS all'iPad senza passare da
  nessuno. La velocità è quella di caricamento della linea di casa.
- **Attraverso un relay:** se il collegamento diretto non riesce, i dati passano, sempre cifrati, dai relay
  gratuiti di iroh. Sono pensati per prove e uso personale, hanno un limite di velocità non dichiarato e nessuna
  garanzia: la libreria si sfoglia, un film alla qualità originale può non farcela. L'app può misurare la
  velocità prima di partire e chiedere a Jellyfin una qualità più leggera.
- **Per avere più spesso il collegamento diretto** pubblica la porta UDP 8586 del container, come nel compose, e se
  vuoi inoltrala sul router. `SALA_BRIDGE_RELAY` indica un relay tuo al posto di quelli di iroh.
- L'identità sta in `data/bridge.json`: se la cancelli, i dispositivi vanno abbinati di nuovo.
  `SALA_BRIDGE_ENABLED=false` spegne tutto. Con la VPN per i download anche il ponte passa dalla VPN, quindi il
  collegamento diretto riesce più di rado.

## API (v1)

| Metodo | Percorso | Cosa fa |
| --- | --- | --- |
| GET | `/api/v1/health` | Stato del server, aperto a tutti |
| POST | `/api/v1/auth/login` | Accesso con nome e password di Jellyfin |
| POST | `/api/v1/auth/jellyfin` | Accesso con la sessione Jellyfin che l'app ha già |
| GET | `/api/v1/bridge` | Quello che serve all'app per arrivare da fuori casa, e come è collegato ora ogni dispositivo |
| GET/PUT | `/api/v1/settings/preferences` | Lingue, risoluzione massima, limiti di GB |
| GET/PUT | `/api/v1/settings/tmdb` | Chiave TMDB (mai rimandata indietro) |
| GET/POST/PUT/DELETE | `/api/v1/sources` | Fonti Torznab/RSS |
| GET | `/api/v1/catalog/search?q=&kind=` | Cerca nel catalogo: `movie` (di base), `tv` o `all` |
| GET | `/api/v1/catalog/trending?kind=` | Film (di base) o serie (`tv`) di tendenza della settimana |
| GET | `/api/v1/series/{tmdbId}` | Scheda della serie: stagioni, con quanti episodi Jellyfin ha già |
| GET | `/api/v1/series/{tmdbId}/seasons/{n}` | Episodi di una stagione: in Jellyfin, in arrivo, mancanti, non ancora usciti |
| GET | `/api/v1/movies/{tmdbId}` | Scheda del film, con `inLibrary` se Jellyfin ce l'ha già |
| GET | `/api/v1/movies/{tmdbId}/copies` | Anteprima delle copie, la migliore prima, con i motivi |
| POST | `/api/v1/requests` | Chiedi un film (`{"tmdbId": 603}`, `"replace": true` per una copia migliore) o una serie (`{"tmdbId": 95396, "kind": "tv"}`, con `"season"` ed `"episodes"` facoltativi) |
| GET | `/api/v1/requests`, `/api/v1/requests/{id}` | I miei film: da scegliere, in arrivo, pronti; con le copie |
| POST | `/api/v1/requests/{id}/pick` | Scegli un'altra copia (`{"copyId": 12}`) |
| POST | `/api/v1/requests/{id}/cancel`, `/retry` | Annulla o riprova |
| GET | `/api/v1/events` | Aggiornamenti in tempo reale (Server-Sent Events) |

## Come lavora

1. Cerca in tutte le fonti, dà un punteggio a ogni copia e sceglie da solo solo se una va bene davvero;
   altrimenti la richiesta passa a "Ti serve una scelta".
2. Riceve il film nella cartella nascosta `.sala-download`. Se la copia contiene programmi o archivi invece di
   un film, o resta ferma per ore, passa alla copia successiva.
3. Collega il file nella cartella dei film come `Titolo (Anno) [tmdbid-N]/Titolo (Anno) [tmdbid-N].mkv`, con i
   sottotitoli accanto, e aggiorna solo le librerie film di Jellyfin.
4. Continua a condividere finché arriva al rapporto o alle ore scelte (1.0 e 72 ore di partenza), poi toglie il
   download: il film nella libreria resta.
5. Una copia migliore di un film che c'era già prende il suo posto; la vecchia va in `.sala-cestino` per 30 giorni.

### Serie

Con la cartella delle serie montata su `/series` (la stessa di Jellyfin) si chiedono anche le serie, una
stagione alla volta: Sala chiede solo gli episodi già usciti che Jellyfin non ha. Cerca prima la stagione
intera, poi gli episodi singoli, riceve solo i file che servono e li collega come
`Titolo (Anno) [tmdbid-N]/Season 02/Titolo S02E05.mkv` (o nella cartella della serie che Jellyfin ha già). Se
una copia non porta tutti gli episodi passa alla successiva; quelli che nessuno condivide restano "mancanti" e
si possono cercare di nuovo più tardi. Gli anime con la numerazione continua (episodio 1050) per ora vanno
scelti a mano.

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
