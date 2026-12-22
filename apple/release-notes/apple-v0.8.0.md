**Novità**
- I tuoi film anche fuori casa, senza Tailscale: Sala si collega da sola al NAS con iroh, un collegamento cifrato che non apre porte. Serve Sala-server 1.4.
- Se Sala-server è già collegato non devi fare niente: apri Sala una volta a casa e da lì in poi funziona anche fuori. A casa continua ad andare dritta a Jellyfin.
- Qualità automatica fuori casa: prima del film Sala misura la velocità e parte dalla qualità che regge. Nel player la cambi quando vuoi.
- Se la rete non permette il collegamento diretto si passa da un relay pubblico di iroh: in quel caso la qualità automatica si ferma a 8 Mbps.
- Primo accesso da qualunque rete: "Non sei a casa?" legge il codice QR della pagina di Sala-server (indirizzo del NAS con :8585/pair).
- Impostazioni › Connessione mostra come sei collegato, diretto o tramite relay, e con quanti millisecondi.
- Download anche da fuori casa, con Sala aperta: se la chiudi si mettono in pausa e riprendono quando torni.
- Mentre carica, sotto la rotella compaiono quanto ha già caricato, la velocità e circa quanto manca. Se il server non manda ancora niente lo dice ("Aspetto il server…").
- Nelle serie i comandi del player hanno i pulsanti episodio precedente e successivo, ai lati di indietro 10 s e avanti 30 s.
- Quando passi a un altro episodio il player mostra quale sta aprendo.

**Bug sistemati**
- Scegliere un altro episodio dal pannello Episodi (o da "Episodio successivo") mentre ne guardavi uno bloccava il player: schermo nero e nessun tocco. Ora il nuovo episodio parte al suo posto.
- Se la rete cambia mentre usi l'app, le liste si ricaricano da sole invece di restare con un errore.
- Sala controlla che a rispondere sia il tuo Jellyfin, non un altro con lo stesso indirizzo su un'altra rete.
