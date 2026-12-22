# Il ponte iroh e l'app Sala (0.8)

Il server fa la sua parte dalla 1.4.0 (`src/sala_server/bridge.py`), l'app dalla 0.8.0: `BridgeTunnel.swift` (trasporto),
`HomeLink.swift` (scelta della strada), `ConnectionViews.swift` (Impostazioni e QR) e `Bridge.swift` in SalaKit (regole
provate su Linux). `apple/ProvaPonte` prova il trasporto dell'app contro il ponte vero, su un Mac di GitHub.

## Protocollo `sala/bridge/1`

- `EndpointTicket` e token arrivano da `GET /api/v1/bridge` (a casa, con la sessione) o dal QR di `/pair`:
  `sala://pair?t=<ticket>&c=<codice>&n=<nome>`.
- Ogni connessione TCP locale è uno stream bidirezionale. Primo messaggio: 4 byte di lunghezza (big endian) e un
  JSON `{"token": "...", "target": "..."}`. Il server risponde allo stesso modo `{"ok": true}` oppure
  `{"ok": false, "message": "..."}`; dopo passano i byte così come sono.
- `target`: `jellyfin`, `server`, `pair` (il codice al posto del token; la risposta porta `token`), `speed` (con
  `"bytes": N`, al massimo 16 MB: il server li manda e chiude).
- Quando il player lascia una connessione l'app deve chiamare `recv.stop`: così il NAS smette subito di leggere.

## Misure (22 dicembre 2026)

Ponte vero, VLC 3 (lo stesso motore di VLCKit) con `network-caching=3000` come nell'app, file da 90 secondi, rete
simulata con ritardo, banda e perdita di pacchetti. Nessun relay pubblico e nessun iPad vero in queste prove.

| Rete simulata (andata e ritorno) | Film | Partenza | Riproduzione | Salti |
| --- | --- | --- | --- | --- |
| nessuna, senza ponte | 10 Mbps | 0,4 s | – | 0,5 s |
| 60 Mbps, 50 ms | 25 Mbps | 2,3 s | regolare | 1,9 e 3,4 s |
| 50 Mbps, 40 ms, 0,1% persi | 10 Mbps | 1,7 s | regolare | 4,3 e 4,1 s |
| 6 Mbps, 60 ms, 0,5% persi | 10 Mbps | 12,5 s | si ferma (3,8 s di film in 8 s) | 11,6 e 18,3 s |
| 6 Mbps, 60 ms, 0,5% persi | 3 Mbps | 3,5 s | regolare | 3,8 e 6,0 s |
| 40 Mbps, 100 ms, 0,5% persi | 25 Mbps | non parte | – | – |

L'ultima riga conta: con molta distanza e pacchetti persi passavano solo 1,7 Mbps su 40. Quindi l'app non può
fidarsi del tipo di collegamento e deve misurare la velocità.

## Cosa fa l'app

1. **Trasporto:** due porte locali su 127.0.0.1 (Jellyfin e Sala-server), come `BridgeTunnel` di Jade. Libreria
   `IrohLib` 1.2.0, la stessa versione del server. VLC apre l'indirizzo locale e i salti restano richieste `Range`.
2. **Strada:** prima l'indirizzo di casa; se non risponde, il ponte. In Impostazioni si vede "diretto" o "tramite
   relay" con i millisecondi.
3. **Qualità automatica fuori casa:** prima del film `speed` con 4 MB, fermandosi dopo 4 secondi (1 MB è poco: dice
   20 Mbps su una linea da 50). Se la velocità è almeno 1,5 volte quella media del file (dimensione diviso durata)
   parte l'originale; altrimenti la qualità più alta tra 20, 8 e 3 Mbps che ci sta con lo stesso margine. Sotto i 4,5
   Mbps si parte a 3 con un avviso e si propone di scaricare il film.
4. **Attraverso un relay** da sola non supera gli 8 Mbps (l'originale solo se il file sta sotto), e il player lo dice.
   Chi vuole può forzarlo dal player.
5. **Primo avvio:** "Ho Jellyfin" (indirizzo) o "Ho Sala-server" (QR), con il login di Jellyfin attraverso il ponte.
6. **Scaricare da fuori:** attraverso il ponte solo con l'app aperta, come in Jade: una sessione in background di iOS
   non può usare una porta locale dell'app.

Da verificare su dispositivi veri: quante volte il collegamento è diretto dalle reti usate di solito, quanto regge un
relay pubblico, e se il NAS converte abbastanza in fretta un film 4K. Se i relay pubblici non bastano, il passo
dopo è un relay proprio (`SALA_BRIDGE_RELAY`).
