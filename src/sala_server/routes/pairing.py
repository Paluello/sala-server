"""The page that pairs an iPad or iPhone: a QR and a code to paste, valid for ten minutes and one device."""

from __future__ import annotations

import json

import segno
from fastapi import APIRouter, Request
from fastapi.responses import HTMLResponse

router = APIRouter()

PAGE = """<!doctype html>
<html lang="it">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="dark">
<meta name="theme-color" content="#000000">
<meta name="robots" content="noindex">
<title>Abbina un dispositivo · Sala</title>
<link rel="icon" href="/favicon.svg" type="image/svg+xml">
<link rel="stylesheet" href="/app.css">
<style>
.link-page {{ max-width: 860px; margin: 0 auto; padding: 28px 20px 60px; }}
.link-page .columns {{ display: flex; flex-wrap: wrap; gap: 36px; align-items: center; margin-top: 28px; }}
.link-page .qr {{ background: #fff; border-radius: 18px; padding: 16px; line-height: 0; }}
.link-page .qr svg {{ width: min(280px, 70vw); height: auto; }}
.link-page .text {{ flex: 1 1 300px; }}
</style>
</head>
<body>
<main class="link-page">
<a class="wordmark" href="/">Sala</a>
{body}
</main>
</body>
</html>
"""


@router.get("/pair", response_class=HTMLResponse, include_in_schema=False)
async def pair_page(request: Request) -> HTMLResponse:
    """Opened from a computer at home: shows a fresh code each time the page loads."""
    bridge = getattr(request.app.state, "bridge", None)
    link = bridge.pair_link(bridge.new_pair_code()) if bridge is not None else None
    if link is None:
        body = (
            '<h1 class="page-title">Abbina un dispositivo</h1><p class="notice">Il collegamento da fuori casa non è '
            "attivo: Sala-server si sta ancora avviando, oppure è spento con SALA_BRIDGE_ENABLED. "
            "Ricarica la pagina tra poco.</p>"
        )
    else:
        qr = segno.make(link, error="m").svg_inline(omitsize=True, dark="#000", light="#fff", border=0)
        # "</" would close the script element.
        safe_link = json.dumps(link).replace("</", "<\\/")
        body = f"""<div class="columns">
<div class="qr" role="img" aria-label="Codice QR per abbinare Sala">{qr}</div>
<div class="text">
<h1 class="page-title">Abbina un dispositivo</h1>
<p>Inquadra il codice con l'app Sala, dalla versione 0.8, oppure con la Fotocamera. Da quel momento l'app
raggiunge casa anche da fuori, senza VPN.</p>
<button type="button" id="copy">Copia il codice</button>
<p class="hint">Vale 10 minuti e per un solo dispositivo. Ricarica la pagina per averne uno nuovo.</p>
</div></div>
<script>
const link = {safe_link};
document.getElementById("copy").addEventListener("click", async (event) => {{
  const button = event.target;
  try {{
    await navigator.clipboard.writeText(link);
  }} catch {{
    // No clipboard API on plain http pages, which is how a NAS is usually opened.
    const field = document.createElement("textarea");
    field.value = link;
    document.body.append(field);
    field.select();
    document.execCommand("copy");
    field.remove();
  }}
  button.textContent = "Copiato";
}});
</script>"""
    return HTMLResponse(PAGE.format(body=body), headers={"Cache-Control": "no-store"})
