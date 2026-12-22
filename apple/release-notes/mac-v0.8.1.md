Sala per Mac alla pari con quella per iPhone e iPad. Richiede macOS 26 o successivo e un Mac con chip Apple: da questa versione i Mac Intel non sono più supportati, perché iroh non ha una versione per loro.

## Novità

- I tuoi film anche fuori casa, senza Tailscale: Sala si collega da sola al NAS con iroh, un collegamento cifrato che non apre porte. Serve Sala-server 1.4.
- Se Sala-server è già collegato non devi fare niente: apri Sala una volta a casa e da lì in poi funziona anche fuori.
- Primo accesso da qualunque rete: "Non sei a casa?" accetta il codice della pagina di Sala-server (indirizzo del NAS con :8585/pair).
- Qualità automatica fuori casa: prima del film Sala misura la velocità e parte dalla qualità che regge.
- Impostazioni › Connessione mostra come sei collegato, diretto o tramite relay.
- Mentre carica, sotto la rotella compaiono quanto ha già caricato, la velocità e circa quanto manca.
- Nelle serie i comandi del player hanno i pulsanti episodio precedente e successivo.

## Bug sistemati

- Scegliere un altro episodio mentre ne guardavi uno bloccava il player: ora il nuovo episodio parte al suo posto.
- I film scaricati in qualità Alta, Media o Bassa con i sottotitoli correvano da soli fino alla fine, senza farsi vedere. Quelli già scaricati vanno bene così.
- Riprendendo un film in quelle qualità il contatore dei minuti ripartiva da zero, e a Jellyfin arrivava la posizione sbagliata.
- Sempre in quelle qualità, un salto lontano poteva chiudere il film.
- Se la rete cambia mentre usi l'app, le liste si ricaricano da sole invece di restare con un errore.

## Come si installa

1. Scarica Sala-Mac.zip, aprilo e trascina Sala nella cartella Applicazioni, al posto di quella vecchia.
2. Apri Sala. Il Mac dice che non può verificarla, perché non è firmata con un account Apple a pagamento: chiudi il messaggio.
3. Vai in Impostazioni di Sistema, Privacy e sicurezza, scorri fino a Sicurezza e premi "Apri comunque".
4. Quando il Mac chiede l'accesso alla rete locale, consentilo: serve per trovare Jellyfin.
