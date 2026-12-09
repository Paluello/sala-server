/* Sala-server: settings page and a simple film search, until the apps exist. Plain JS, no build step. */
"use strict";

const API = "/api/v1";
const $app = document.getElementById("app");
const state = { token: localStorage.getItem("sala.token"), user: null, health: null, prefs: null, requests: [], events: null };

const LANGUAGES = [
  ["it", "Italiano"], ["en", "Inglese"], ["fr", "Francese"], ["de", "Tedesco"], ["es", "Spagnolo"], ["pt", "Portoghese"],
  ["ja", "Giapponese"], ["ko", "Coreano"], ["zh", "Cinese"], ["ru", "Russo"], ["nl", "Olandese"], ["pl", "Polacco"], ["sv", "Svedese"],
];
const LANGUAGE_NAME = Object.fromEntries(LANGUAGES);
const CATALOG_LANGUAGES = [["it-IT", "Italiano"], ["en-US", "English"], ["fr-FR", "Français"], ["de-DE", "Deutsch"], ["es-ES", "Español"]];

// ---------- helpers ----------

function esc(value) {
  return String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

async function api(path, { method = "GET", body } = {}) {
  const headers = { Accept: "application/json" };
  if (state.token) headers.Authorization = `Bearer ${state.token}`;
  if (body !== undefined) headers["Content-Type"] = "application/json";
  const response = await fetch(API + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  if (response.status === 204) return null;
  const data = await response.json().catch(() => ({}));
  if (response.status === 401 && path !== "/auth/login") {
    signOut();
    throw new Error("Accedi di nuovo");
  }
  if (!response.ok) {
    const error = new Error(data?.error?.message || `Errore ${response.status}`);
    error.code = data?.error?.code;
    throw error;
  }
  return data;
}

function gb(bytes) {
  if (!bytes) return "";
  const value = bytes / 1024 ** 3;
  return value >= 10 ? `${value.toFixed(0)} GB` : `${value.toFixed(1)} GB`;
}

function speed(bytes) {
  if (!bytes) return "";
  return bytes > 1024 ** 2 ? `${(bytes / 1024 ** 2).toFixed(1)} MB/s` : `${Math.round(bytes / 1024)} KB/s`;
}

function people(n) {
  return `${n} ${n === 1 ? "persona" : "persone"}`;
}

const ICONS = {
  search: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>',
  films: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><rect x="3" y="4" width="18" height="16" rx="2"/><path d="M7 4v16M17 4v16M3 9h4M3 15h4M17 9h4M17 15h4"/></svg>',
  settings: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"/></svg>',
  up: '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m6 15 6-6 6 6"/></svg>',
  down: '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>',
  remove: '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg>',
};

function poster(url, title) {
  return url ? `<img src="${esc(url)}" alt="" loading="lazy">` : `<span>${esc(title)}</span>`;
}

// ---------- session ----------

function signOut() {
  state.token = null;
  state.user = null;
  localStorage.removeItem("sala.token");
  if (state.events) state.events.close();
  state.events = null;
  render();
}

function connectEvents() {
  if (state.events || !state.token) return;
  const source = new EventSource(`${API}/events?token=${encodeURIComponent(state.token)}`);
  source.addEventListener("request", (event) => {
    const data = JSON.parse(event.data);
    const index = state.requests.findIndex((r) => r.id === data.id);
    if (index >= 0) state.requests[index] = { ...state.requests[index], ...data };
    else state.requests.unshift(data);
    refreshLive();
  });
  state.events = source;
}

// ---------- screens ----------

function loginScreen(message = "") {
  $app.innerHTML = `
    <main class="center"><form class="card panel" id="login">
      <h1>Sala-server</h1>
      <p class="muted">Entra con il tuo account Jellyfin.</p>
      <div class="field"><label for="u">Nome utente</label><input id="u" type="text" autocomplete="username" required autofocus></div>
      <div class="field"><label for="p">Password</label><input id="p" type="password" autocomplete="current-password"></div>
      <p class="error" id="login-error" role="alert">${esc(message)}</p>
      <button class="primary" type="submit" style="width:100%">Entra</button>
    </form></main>`;
  document.getElementById("login").addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = event.submitter;
    button.disabled = true;
    try {
      const data = await api("/auth/login", {
        method: "POST",
        body: { username: document.getElementById("u").value, password: document.getElementById("p").value },
      });
      state.token = data.token;
      state.user = data.user;
      localStorage.setItem("sala.token", data.token);
      render();
    } catch (error) {
      document.getElementById("login-error").textContent = error.message;
      button.disabled = false;
    }
  });
}

function shell(active, content) {
  const counts = {
    choose: state.requests.filter((r) => r.group === "choose").length,
    coming: state.requests.filter((r) => r.group === "coming").length,
  };
  const coming = state.requests.find((r) => r.group === "coming" && r.state === "downloading");
  const link = (href, key, icon, text, count) =>
    `<a class="nav" href="${href}" ${active === key ? 'aria-current="page"' : ""}>${ICONS[icon]}<span>${text}</span>${count ? `<span class="count">${count}</span>` : ""}</a>`;
  return `
    <div class="shell">
      <nav class="side" aria-label="Sezioni">
        <div class="brand">Sala</div>
        ${link("#/cerca", "search", "search", "Cerca")}
        ${link("#/miei", "mine", "films", "I miei film", counts.choose + counts.coming)}
        ${state.user?.isAdmin ? link("#/impostazioni", "settings", "settings", "Impostazioni") : ""}
        <div class="side-foot">
          <div id="side-coming">${coming ? comingBox(coming) : ""}</div>
          <div class="small muted">${esc(state.user?.name)} · <button class="plain small" id="signout" type="button">Esci</button></div>
        </div>
      </nav>
      <main class="main" id="main">${content}</main>
    </div>`;
}

function comingBox(r) {
  return `<div class="coming"><div class="name">${esc(r.title)}</div><div class="muted">${esc(r.message || "In arrivo")}</div><div class="bar"><i style="width:${Math.round(r.progress * 100)}%"></i></div></div>`;
}

function bindShell() {
  document.getElementById("signout")?.addEventListener("click", signOut);
}

// --- search

async function searchScreen(query = "") {
  $app.innerHTML = shell("search", `
    <h1>Cerca un film</h1>
    <p class="muted">Dal catalogo di TMDB. Se ce l'hai già, Sala te lo dice.</p>
    <form class="search" id="search" role="search">
      <label for="q" class="sr" hidden>Titolo</label>
      <input id="q" type="search" placeholder="Titolo del film" value="${esc(query)}" autofocus>
      <button class="primary" type="submit">Cerca</button>
    </form>
    <div id="results"></div>`);
  bindShell();
  document.getElementById("search").addEventListener("submit", (event) => {
    event.preventDefault();
    const q = document.getElementById("q").value.trim();
    if (q) location.hash = `#/cerca/${encodeURIComponent(q)}`;
  });
  if (!query) return;
  const box = document.getElementById("results");
  box.innerHTML = '<p class="muted">Cerco…</p>';
  try {
    const data = await api(`/catalog/search?q=${encodeURIComponent(query)}`);
    if (!data.results.length) {
      box.innerHTML = '<p class="empty">Nessun film con questo titolo.</p>';
      return;
    }
    box.innerHTML = `<div class="grid">${data.results
      .map(
        (m) => `<a class="tile" href="#/film/${m.tmdbId}"><div class="poster">${poster(m.posterUrl, m.title)}</div>
          <div class="t">${esc(m.title)}</div><div class="y">${esc(m.year || "")}</div></a>`,
      )
      .join("")}</div>`;
  } catch (error) {
    box.innerHTML = `<p class="notice bad">${esc(error.message)}</p>`;
  }
}

// --- film page

async function filmScreen(tmdbId) {
  $app.innerHTML = shell("search", '<p class="muted">Carico…</p>');
  bindShell();
  const main = document.getElementById("main");
  let movie;
  try {
    movie = await api(`/movies/${tmdbId}`);
  } catch (error) {
    main.innerHTML = `<p class="notice bad">${esc(error.message)}</p>`;
    return;
  }
  const existing = state.requests.find((r) => r.tmdbId === movie.tmdbId && !["failed", "cancelled"].includes(r.state));
  const inLibrary = movie.inLibrary;
  const meta = [movie.year, movie.runtimeMinutes ? `${movie.runtimeMinutes} min` : "", (movie.genres || []).slice(0, 3).join(", ")].filter(Boolean).join(" · ");
  let action;
  if (existing) action = `<a class="button primary" href="#/miei">Già chiesto: ${esc(existing.message || "vedi I miei film")}</a>`;
  else if (inLibrary)
    action = `<span class="chip good">Ce l'hai già in Jellyfin${inLibrary.width ? ` (${inLibrary.width >= 3800 ? "4K" : inLibrary.width >= 1900 ? "1080p" : inLibrary.width + "px"})` : ""}</span>
      <button id="ask" data-replace="1" type="button">Cerca una copia migliore</button>`;
  else action = '<button class="primary" id="ask" type="button">Cerca chi lo condivide</button>';
  main.innerHTML = `
    <div class="film">
      <div class="poster">${poster(movie.posterUrl, movie.title)}</div>
      <div>
        <h1>${esc(movie.title)}</h1>
        ${movie.originalTitle && movie.originalTitle !== movie.title ? `<p class="muted">${esc(movie.originalTitle)}</p>` : ""}
        <p class="meta">${esc(meta)}</p>
        <p>${esc(movie.overview || "Nessuna trama nel catalogo.")}</p>
        <div class="actions">${action}</div>
        <p class="error" id="ask-error" role="alert"></p>
        <div id="preview"></div>
      </div>
    </div>`;
  document.getElementById("ask")?.addEventListener("click", async (event) => {
    const button = event.currentTarget;
    button.disabled = true;
    try {
      const data = await api("/requests", { method: "POST", body: { tmdbId: movie.tmdbId, replace: button.dataset.replace === "1" } });
      upsertRequest(data.request);
      location.hash = "#/miei";
    } catch (error) {
      document.getElementById("ask-error").textContent = error.message;
      button.disabled = false;
    }
  });
}

function upsertRequest(request) {
  const index = state.requests.findIndex((r) => r.id === request.id);
  if (index >= 0) state.requests[index] = request;
  else state.requests.unshift(request);
}

// --- my films

const GROUPS = [
  ["choose", "Da scegliere"],
  ["coming", "In arrivo"],
  ["ready", "Pronti"],
  ["failed", "Non riusciti"],
];

function requestItem(r) {
  const showBar = r.state === "downloading" && r.progress > 0;
  const details = [r.message, r.state === "downloading" && r.downloadRate ? speed(r.downloadRate) : "", r.sizeBytes ? gb(r.sizeBytes) : ""]
    .filter(Boolean)
    .join(" · ");
  let buttons = "";
  if (r.group === "choose") buttons = `<button type="button" data-pick="${r.id}">Scegli una copia</button>`;
  if (r.group === "coming") buttons = `<button class="plain" type="button" data-copies="${r.id}">Copie</button><button class="danger" type="button" data-cancel="${r.id}">Annulla</button>`;
  if (r.group === "choose") buttons += `<button class="danger" type="button" data-cancel="${r.id}">Annulla</button>`;
  if (r.group === "failed") buttons = `<button type="button" data-retry="${r.id}">Riprova</button>`;
  if (r.group === "ready" && r.sharing) buttons = '<span class="chip">Lo stai condividendo</span>';
  return `<div class="item" id="req-${r.id}">
    <div class="mini">${r.posterUrl ? `<img src="${esc(r.posterUrl)}" alt="">` : ""}</div>
    <div class="body"><div class="name">${esc(r.title)} ${r.year ? `<span class="muted">(${esc(r.year)})</span>` : ""}</div>
      <div class="sub">${esc(details || (r.group === "ready" ? "In Jellyfin" : ""))}</div>
      ${showBar ? `<div class="bar" role="progressbar" aria-valuenow="${Math.round(r.progress * 100)}" aria-valuemin="0" aria-valuemax="100"><i style="width:${(r.progress * 100).toFixed(1)}%"></i></div>` : ""}
    </div>
    <div class="row">${buttons}</div>
  </div>`;
}

function mineContent() {
  if (!state.requests.length) return '<h1>I miei film</h1><p class="empty">Non hai ancora chiesto nessun film. <a href="#/cerca">Cerca un film</a>.</p>';
  return `<h1>I miei film</h1>${GROUPS.map(([key, title]) => {
    const items = state.requests.filter((r) => r.group === key);
    return items.length ? `<h2 class="group-title">${title}</h2><div class="list">${items.map(requestItem).join("")}</div>` : "";
  }).join("")}<dialog id="copies-dialog"></dialog>`;
}

async function mineScreen() {
  $app.innerHTML = shell("mine", mineContent());
  bindShell();
  bindMine();
  await loadRequests();
  if (currentRoute().name === "mine") {
    document.getElementById("main").innerHTML = mineContent();
    bindMine();
  }
}

function bindMine() {
  const main = document.getElementById("main");
  main.onclick = async (event) => {
    const target = event.target.closest("button");
    if (!target) return;
    const { pick, copies, cancel, retry } = target.dataset;
    try {
      if (pick || copies) await openCopies(Number(pick || copies));
      if (cancel) upsertRequest(await api(`/requests/${cancel}/cancel`, { method: "POST" }));
      if (retry) upsertRequest(await api(`/requests/${retry}/retry`, { method: "POST" }));
      if (cancel || retry) refreshLive(true);
    } catch (error) {
      alertBox(error.message);
    }
  };
}

function alertBox(message) {
  const main = document.getElementById("main");
  main.insertAdjacentHTML("afterbegin", `<p class="notice bad" role="alert">${esc(message)}</p>`);
}

function copyItem(c) {
  const chips = [
    c.chosen ? '<span class="chip good">Scelta da Sala</span>' : "",
    ...(c.reasons || []).map((t) => `<span class="chip">${esc(t)}</span>`),
    ...(c.problems || []).map((t) => `<span class="chip bad">${esc(t)}</span>`),
    c.failure ? `<span class="chip bad">${esc(c.failure)}</span>` : "",
  ].join("");
  const canPick = c.status !== "failed" && !c.chosen;
  return `<div class="item"><div class="body">
      <div class="name">${esc(c.resolution ? (c.resolution >= 2160 ? "4K" : c.resolution + "p") : "Copia")} · ${esc(gb(c.sizeBytes))} · condivisa da ${esc(people(c.seeders))}</div>
      <div class="sub">${esc(c.title)}${c.sourceName ? ` · ${esc(c.sourceName)}` : ""}</div>
      <div class="chips">${chips}</div></div>
      ${canPick ? `<button type="button" data-choose="${c.id}">Scegli</button>` : ""}</div>`;
}

async function openCopies(requestId) {
  const dialog = document.getElementById("copies-dialog");
  const request = await api(`/requests/${requestId}`);
  dialog.innerHTML = `
    <div class="row"><h2 class="grow">Scegli una copia</h2><button class="plain" type="button" data-close aria-label="Chiudi">${ICONS.remove}</button></div>
    <p class="muted">${esc(request.title)}: la prima è quella che Sala sceglierebbe. Ogni copia dice perché.</p>
    <div class="list">${request.copies.length ? request.copies.map(copyItem).join("") : '<p class="empty">Nessuna copia trovata.</p>'}</div>`;
  dialog.onclick = async (event) => {
    const button = event.target.closest("button");
    if (!button) return;
    if (button.dataset.close !== undefined) return dialog.close();
    if (button.dataset.choose) {
      button.disabled = true;
      try {
        upsertRequest(await api(`/requests/${requestId}/pick`, { method: "POST", body: { copyId: Number(button.dataset.choose) } }));
        dialog.close();
        refreshLive(true);
      } catch (error) {
        button.disabled = false;
        dialog.insertAdjacentHTML("beforeend", `<p class="error" role="alert">${esc(error.message)}</p>`);
      }
    }
  };
  dialog.showModal();
}

async function loadRequests() {
  try {
    state.requests = (await api("/requests")).requests;
  } catch {
    /* shown on the next action */
  }
}

let liveTimer = null;
function refreshLive(force = false) {
  // Coalesce bursts of events into one redraw.
  if (liveTimer && !force) return;
  liveTimer = setTimeout(() => {
    liveTimer = null;
    const side = document.getElementById("side-coming");
    const coming = state.requests.find((r) => r.group === "coming" && r.state === "downloading");
    if (side) side.innerHTML = coming ? comingBox(coming) : "";
    if (currentRoute().name === "mine" && !document.getElementById("copies-dialog")?.open) {
      document.getElementById("main").innerHTML = mineContent();
      bindMine();
    }
  }, force ? 0 : 400);
}

// --- settings and first start

function languagePicker(id, selected, hint) {
  const options = LANGUAGES.filter(([code]) => !selected.includes(code))
    .map(([code, name]) => `<option value="${code}">${name}</option>`)
    .join("");
  return `<div data-langs="${id}">
    <div class="langs">${selected
      .map(
        (code, i) => `<div class="lang"><span class="n">${i + 1}</span><span class="l">${esc(LANGUAGE_NAME[code] || code)}</span>
        <button type="button" data-move="-1" data-code="${code}" aria-label="Sposta su ${esc(LANGUAGE_NAME[code] || code)}" ${i === 0 ? "disabled" : ""}>${ICONS.up}</button>
        <button type="button" data-move="1" data-code="${code}" aria-label="Sposta giù ${esc(LANGUAGE_NAME[code] || code)}" ${i === selected.length - 1 ? "disabled" : ""}>${ICONS.down}</button>
        <button type="button" data-drop="${code}" aria-label="Togli ${esc(LANGUAGE_NAME[code] || code)}">${ICONS.remove}</button></div>`,
      )
      .join("") || `<p class="muted small">${esc(hint)}</p>`}</div>
    <div class="row"><select aria-label="Aggiungi una lingua" class="grow"><option value="">Aggiungi una lingua…</option>${options}</select></div>
  </div>`;
}

function bindLanguagePickers(root, prefs, rerender) {
  root.querySelectorAll("[data-langs]").forEach((box) => {
    const key = box.dataset.langs;
    box.querySelector("select").addEventListener("change", (event) => {
      if (event.target.value) prefs[key] = [...prefs[key], event.target.value];
      rerender();
    });
    box.querySelectorAll("button[data-move]").forEach((button) =>
      button.addEventListener("click", () => {
        const list = prefs[key];
        const i = list.indexOf(button.dataset.code);
        const j = i + Number(button.dataset.move);
        [list[i], list[j]] = [list[j], list[i]];
        rerender();
      }),
    );
    box.querySelectorAll("button[data-drop]").forEach((button) =>
      button.addEventListener("click", () => {
        prefs[key] = prefs[key].filter((c) => c !== button.dataset.drop);
        rerender();
      }),
    );
  });
}

function prefsForm(prefs) {
  return `
    <h3>Lingua dell'audio, in ordine di preferenza</h3>
    <p class="muted small">Sala sceglie da solo solo copie con una di queste lingue.</p>
    ${languagePicker("audioLanguages", prefs.audioLanguages, "Nessuna lingua scelta.")}
    <label class="check"><input type="checkbox" id="accept-original" ${prefs.acceptOriginalLanguage ? "checked" : ""}> Va bene anche la lingua originale del film</label>
    <div id="original-box" ${prefs.acceptOriginalLanguage ? "" : "hidden"}>
      <p class="muted small">Solo se l'originale è una di queste (vuoto = qualsiasi):</p>
      ${languagePicker("originalLanguages", prefs.originalLanguages, "Qualsiasi lingua originale.")}
    </div>
    <h3 style="margin-top:20px">Sottotitoli</h3>
    ${languagePicker("subtitleLanguages", prefs.subtitleLanguages, "Nessuna preferenza.")}`;
}

function limitsForm(prefs) {
  const num = (id, label, value, step = "1") =>
    `<div class="field grow"><label for="${id}">${label}</label><input id="${id}" type="number" min="0" step="${step}" value="${esc(value)}"></div>`;
  return `
    <div class="row">
      <div class="field grow"><label for="max-res">Risoluzione massima</label><select id="max-res">
        ${[2160, 1080, 720, 480].map((r) => `<option value="${r}" ${prefs.maxResolution === r ? "selected" : ""}>${r === 2160 ? "4K" : r + "p"}</option>`).join("")}
      </select></div>
      <div class="field grow"><label for="catalog-lang">Lingua del catalogo</label><select id="catalog-lang">
        ${CATALOG_LANGUAGES.map(([code, name]) => `<option value="${code}" ${prefs.catalogLanguage === code ? "selected" : ""}>${name}</option>`).join("")}
      </select></div>
    </div>
    <p class="muted small">Limiti di peso: tengono il 4K guardabile in streaming e il NAS libero.</p>
    <div class="row">${num("gb-2160", "4K, al massimo GB", prefs.maxGb2160, "0.5")}${num("gb-1080", "1080p, GB", prefs.maxGb1080, "0.5")}${num("gb-720", "720p, GB", prefs.maxGb720, "0.5")}</div>
    <div class="row">${num("min-seed", "Persone che condividono, almeno", prefs.minSeeders)}${num("max-active", "Film in arrivo insieme", prefs.maxActiveDownloads)}</div>
    <div class="row">${num("dl", "Velocità in entrata KB/s (0 = senza limite)", prefs.downloadKbps)}${num("ul", "Velocità in uscita KB/s", prefs.uploadKbps)}</div>
    <div class="row">${num("ratio", "Condividi fino al rapporto", prefs.seedRatio, "0.1")}${num("hours", "o per ore", prefs.seedHours)}</div>
    <div class="field"><label for="avoid">Parole da evitare nei nomi, separate da virgole</label><input id="avoid" type="text" value="${esc((prefs.avoidWords || []).join(", "))}"></div>`;
}

function readPrefs(root, prefs) {
  const value = (id) => root.querySelector(`#${id}`)?.value;
  const number = (id, fallback) => {
    const v = parseFloat(value(id));
    return Number.isFinite(v) ? v : fallback;
  };
  const out = { ...prefs, acceptOriginalLanguage: root.querySelector("#accept-original")?.checked ?? prefs.acceptOriginalLanguage };
  if (root.querySelector("#max-res")) {
    Object.assign(out, {
      maxResolution: Number(value("max-res")),
      catalogLanguage: value("catalog-lang"),
      maxGb2160: number("gb-2160", prefs.maxGb2160),
      maxGb1080: number("gb-1080", prefs.maxGb1080),
      maxGb720: number("gb-720", prefs.maxGb720),
      minSeeders: Math.round(number("min-seed", prefs.minSeeders)),
      maxActiveDownloads: Math.max(1, Math.round(number("max-active", prefs.maxActiveDownloads))),
      downloadKbps: Math.round(number("dl", prefs.downloadKbps)),
      uploadKbps: Math.round(number("ul", prefs.uploadKbps)),
      seedRatio: number("ratio", prefs.seedRatio),
      seedHours: number("hours", prefs.seedHours),
      avoidWords: value("avoid").split(",").map((w) => w.trim()).filter(Boolean),
    });
  }
  return out;
}

function bindOriginalToggle(root) {
  root.querySelector("#accept-original")?.addEventListener("change", (event) => {
    root.querySelector("#original-box").hidden = !event.target.checked;
  });
}

async function welcomeScreen(step = 1) {
  if (!state.prefs) state.prefs = await api("/settings/preferences");
  const prefs = state.prefs;
  if (!prefs.audioLanguages.length && step === 1 && !prefs._touched) {
    const browser = (navigator.language || "it").slice(0, 2);
    prefs.audioLanguages = LANGUAGE_NAME[browser] ? [browser] : [];
    prefs.originalLanguages = prefs.originalLanguages.length ? prefs.originalLanguages : ["en"];
    prefs._touched = true;
  }
  const steps = `<div class="steps" aria-label="Passo ${step} di 3">${[1, 2, 3].map((i) => `<span class="${i <= step ? "on" : ""}"></span>`).join("")}</div>`;
  let body = "";
  if (step === 1)
    body = `<h1>Benvenuto in Sala</h1><p class="muted">Prima di tutto: in che lingua vuoi vedere i film?</p>
      <form id="w">${prefsForm(prefs)}<p class="error" id="w-error" role="alert"></p><div class="actions"><button class="primary" type="submit">Avanti</button></div></form>`;
  if (step === 2)
    body = `<h1>Il catalogo dei film</h1>
      <p class="muted">Sala usa TMDB per titoli, trame e locandine. La chiave è gratuita: crea un account su themoviedb.org, poi Impostazioni › API, e copia la "chiave API" o il "token di lettura".</p>
      <form id="w"><div class="field"><label for="tmdb">Chiave TMDB</label><input id="tmdb" type="password" autocomplete="off" required></div>
      <p class="error" id="w-error" role="alert"></p><div class="actions"><button class="primary" type="submit">Avanti</button><button class="plain" type="button" id="skip">Dopo</button></div></form>`;
  if (step === 3)
    body = `<h1>Dove cercare</h1>
      <p class="muted">Aggiungi l'indirizzo Torznab di una fonte che usi già (per esempio dal tuo Jackett). Sala non ha fonti preimpostate.</p>
      <form id="w">${sourceFields()}<p class="error" id="w-error" role="alert"></p><div class="actions"><button class="primary" type="submit">Fatto</button><button class="plain" type="button" id="skip">Dopo</button></div></form>`;
  $app.innerHTML = `<main class="center"><div class="card panel" style="max-width:560px">${steps}${body}</div></main>`;
  const form = document.getElementById("w");
  const error = document.getElementById("w-error");
  if (step === 1) {
    bindLanguagePickers(form, prefs, () => {
      Object.assign(prefs, readPrefs(form, prefs));
      welcomeScreen(1);
    });
    bindOriginalToggle(form);
  }
  document.getElementById("skip")?.addEventListener("click", () => (step === 2 ? welcomeScreen(3) : finishWelcome()));
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    try {
      if (step === 1) {
        const { _touched, ...body } = readPrefs(form, prefs);
        state.prefs = await api("/settings/preferences", { method: "PUT", body });
        return welcomeScreen(2);
      }
      if (step === 2) {
        await api("/settings/tmdb", { method: "PUT", body: { apiKey: document.getElementById("tmdb").value.trim() } });
        return welcomeScreen(3);
      }
      await api("/sources", { method: "POST", body: readSource(form) });
      finishWelcome();
    } catch (e) {
      error.textContent = e.message;
    }
  });
}

function finishWelcome() {
  state.health = null;
  location.hash = "#/cerca";
  render();
}

function sourceFields(source = {}) {
  return `
    <div class="field"><label for="s-name">Nome</label><input id="s-name" type="text" required value="${esc(source.name || "")}" placeholder="Per esempio: Jackett di casa"></div>
    <div class="field"><label for="s-url">Indirizzo Torznab</label><input id="s-url" type="url" required value="${esc(source.url || "")}" placeholder="http://192.168.1.10:9117/api/v2.0/indexers/all/results/torznab/"></div>
    <div class="field"><label for="s-key">Chiave${source.hasApiKey ? " (lascia vuoto per tenere quella salvata)" : ""}</label><input id="s-key" type="password" autocomplete="off"></div>`;
}

function readSource(root) {
  return { name: root.querySelector("#s-name").value.trim(), url: root.querySelector("#s-url").value.trim(), apiKey: root.querySelector("#s-key").value.trim() };
}

async function settingsScreen() {
  $app.innerHTML = shell("settings", '<p class="muted">Carico…</p>');
  bindShell();
  const main = document.getElementById("main");
  let prefs, tmdb, sources, health;
  try {
    [prefs, tmdb, sources, health] = await Promise.all([api("/settings/preferences"), api("/settings/tmdb"), api("/sources"), api("/health")]);
  } catch (error) {
    main.innerHTML = `<p class="notice bad">${esc(error.message)}</p>`;
    return;
  }
  const draw = () => {
    main.innerHTML = `
      <h1>Impostazioni</h1>
      <p class="muted">Sala-server ${esc(health.version)} · Jellyfin ${health.jellyfin === "ok" ? "raggiungibile" : '<span class="error">non raggiungibile</span>'}${health.vpn === "off" ? "" : health.vpn === "ok" ? " · VPN collegata" : ' · <span class="error">VPN spenta, download in pausa</span>'}</p>
      <form class="panel" id="prefs"><h2>Lingue</h2>${prefsForm(prefs)}</form>
      <form class="panel" id="limits"><h2>Copie e download</h2>${limitsForm(prefs)}</form>
      <div class="row" style="margin-bottom:24px"><button class="primary" id="save-prefs" type="button">Salva</button><span id="prefs-msg" class="muted" role="status"></span></div>
      <section class="panel"><h2>Fonti</h2>
        ${sources.length ? `<table class="table"><thead><tr><th>Nome</th><th>Indirizzo</th><th></th></tr></thead><tbody>${sources
          .map(
            (s) => `<tr><td>${esc(s.name)}${s.enabled ? "" : ' <span class="chip">spenta</span>'}</td><td class="small muted" style="overflow-wrap:anywhere">${esc(s.url)}</td>
            <td><div class="row" style="justify-content:flex-end"><button type="button" data-test="${s.id}">Prova</button><button class="danger" type="button" data-del="${s.id}" aria-label="Togli ${esc(s.name)}">Togli</button></div><div class="small" id="test-${s.id}" role="status"></div></td></tr>`,
          )
          .join("")}</tbody></table>` : '<p class="muted">Nessuna fonte. Sala non ne ha di preimpostate: aggiungi la tua.</p>'}
        <form id="add-source" style="margin-top:16px"><h3>Aggiungi una fonte</h3>${sourceFields()}<p class="error" id="src-error" role="alert"></p><button type="submit">Aggiungi</button></form>
      </section>
      <form class="panel" id="tmdb-form"><h2>Catalogo TMDB</h2>
        <p class="muted">${tmdb.configured ? "La chiave è salvata." : "Manca la chiave: senza, la ricerca non funziona."}</p>
        <div class="row"><input id="tmdb" class="grow" type="password" autocomplete="off" placeholder="Nuova chiave TMDB" aria-label="Nuova chiave TMDB"><button type="submit">Salva la chiave</button></div>
        <p class="small" id="tmdb-msg" role="status"></p>
        <p class="small muted">Dati del catalogo forniti da TMDB. Questo prodotto usa l'API di TMDB ma non è approvato né certificato da TMDB.</p>
      </form>`;
    const prefsForm_ = document.getElementById("prefs");
    bindLanguagePickers(prefsForm_, prefs, () => {
      Object.assign(prefs, readPrefs(prefsForm_, prefs), readPrefs(document.getElementById("limits"), prefs));
      draw();
    });
    bindOriginalToggle(prefsForm_);
    document.getElementById("save-prefs").addEventListener("click", async () => {
      const msg = document.getElementById("prefs-msg");
      try {
        const body = { ...readPrefs(prefsForm_, prefs), ...readPrefs(document.getElementById("limits"), prefs) };
        body.acceptOriginalLanguage = prefsForm_.querySelector("#accept-original").checked;
        prefs = await api("/settings/preferences", { method: "PUT", body });
        msg.textContent = "Salvato.";
        msg.className = "muted";
      } catch (error) {
        msg.textContent = error.message;
        msg.className = "error";
      }
    });
    document.getElementById("add-source").addEventListener("submit", async (event) => {
      event.preventDefault();
      try {
        sources.push(await api("/sources", { method: "POST", body: readSource(event.target) }));
        draw();
      } catch (error) {
        document.getElementById("src-error").textContent = error.message;
      }
    });
    main.querySelectorAll("[data-test]").forEach((button) =>
      button.addEventListener("click", async () => {
        const out = document.getElementById(`test-${button.dataset.test}`);
        out.textContent = "Provo…";
        const result = await api(`/sources/${button.dataset.test}/test`, { method: "POST" }).catch((e) => ({ ok: false, message: e.message }));
        out.textContent = result.message;
        out.className = `small ${result.ok ? "" : "error"}`;
      }),
    );
    main.querySelectorAll("[data-del]").forEach((button) =>
      button.addEventListener("click", async () => {
        await api(`/sources/${button.dataset.del}`, { method: "DELETE" });
        sources = sources.filter((s) => String(s.id) !== button.dataset.del);
        draw();
      }),
    );
    document.getElementById("tmdb-form").addEventListener("submit", async (event) => {
      event.preventDefault();
      const msg = document.getElementById("tmdb-msg");
      try {
        tmdb = await api("/settings/tmdb", { method: "PUT", body: { apiKey: document.getElementById("tmdb").value.trim() } });
        msg.textContent = "Chiave salvata.";
        msg.className = "small";
      } catch (error) {
        msg.textContent = error.message;
        msg.className = "small error";
      }
    });
  };
  draw();
}

// ---------- router ----------

function currentRoute() {
  const parts = location.hash.replace(/^#\/?/, "").split("/");
  const [head, arg] = [parts[0], parts.slice(1).join("/")];
  if (head === "film" && arg) return { name: "film", arg };
  if (head === "miei") return { name: "mine" };
  if (head === "impostazioni") return { name: "settings" };
  return { name: "search", arg: arg ? decodeURIComponent(arg) : "" };
}

async function render() {
  if (!state.token) return loginScreen();
  try {
    if (!state.user) state.user = await api("/auth/me");
    if (!state.health) state.health = await api("/health");
  } catch (error) {
    if (state.token) $app.innerHTML = `<main class="center"><p class="notice bad">${esc(error.message)}</p></main>`;
    return;
  }
  connectEvents();
  if (state.health.setupNeeded) {
    if (state.user.isAdmin) return welcomeScreen(1);
    $app.innerHTML = '<main class="center"><div class="card panel"><h1>Quasi pronto</h1><p class="muted">Chi amministra Jellyfin deve ancora scegliere le lingue di Sala-server.</p></div></main>';
    return;
  }
  if (!state.requests.length) await loadRequests();
  const route = currentRoute();
  if (route.name === "film") return filmScreen(Number(route.arg));
  if (route.name === "mine") return mineScreen();
  if (route.name === "settings" && state.user.isAdmin) return settingsScreen();
  return searchScreen(route.arg);
}

window.addEventListener("hashchange", render);
render();
