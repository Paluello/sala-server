/* Sala-server web page: find a film or a series, follow it until it is in Jellyfin, set up the server. Plain JS, no build step. */
"use strict";

const API = "/api/v1";
const $app = document.getElementById("app");
const state = {
  token: localStorage.getItem("sala.token"),
  user: null,
  health: null,
  prefs: null,
  requests: [],
  requestsLoaded: false,
  trending: null,
  trendingTv: null,
  events: null,
  library: null, // films already in Jellyfin, loaded on "I miei film"
  libraryError: "",
  libraryFilter: "",
  libraryShown: 60,
};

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
  let response;
  try {
    response = await fetch(API + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  } catch {
    throw new Error("Sala-server non risponde. Controlla che il container sia acceso.");
  }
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
  return `${value >= 10 ? value.toFixed(0) : value.toFixed(1).replace(".", ",")} GB`;
}

function speed(bytes) {
  if (!bytes) return "";
  return bytes > 1024 ** 2 ? `${(bytes / 1024 ** 2).toFixed(1).replace(".", ",")} MB/s` : `${Math.round(bytes / 1024)} KB/s`;
}

function timeLeft(r) {
  if (!r.downloadRate || !r.sizeBytes || r.progress >= 1) return "";
  const seconds = (r.sizeBytes * (1 - r.progress)) / r.downloadRate;
  if (seconds < 90) return "manca un minuto";
  const minutes = Math.round(seconds / 60);
  if (minutes < 60) return `mancano ${minutes} min`;
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return `mancano ${hours} h${rest ? ` ${rest} min` : ""}`;
}

function runtime(minutes) {
  if (!minutes) return "";
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return h ? `${h} h${m ? ` ${m} min` : ""}` : `${m} min`;
}

function quality(width) {
  if (!width) return "";
  if (width >= 3800) return "4K";
  if (width >= 1900) return "1080p";
  if (width >= 1200) return "720p";
  return `${width} pixel di larghezza`;
}

function people(n) {
  return `${n} ${n === 1 ? "persona" : "persone"}`;
}

function percent(r) {
  return `${Math.floor((r.progress || 0) * 100)}%`;
}

let toastTimer = null;
function toast(message, bad = false) {
  const box = document.getElementById("toast");
  box.textContent = message;
  box.className = `toast show${bad ? " bad" : ""}`;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (box.className = "toast"), 3200);
}

const ICON = (paths, size = 24) =>
  `<svg viewBox="0 0 24 24" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths}</svg>`;
const ICONS = {
  search: ICON('<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>'),
  films: ICON('<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M7 4v16M17 4v16M3 9h4M3 15h4M17 9h4M17 15h4"/>'),
  settings: ICON('<path d="M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12M20 18h0"/><circle cx="16" cy="6" r="2"/><circle cx="10" cy="12" r="2"/><circle cx="18" cy="18" r="2"/>'),
  back: ICON('<path d="m15 5-7 7 7 7"/>'),
  close: ICON('<path d="M6 6l12 12M18 6 6 18"/>'),
  up: ICON('<path d="m6 15 6-6 6 6"/>', 18),
  down: ICON('<path d="m6 9 6 6 6-6"/>', 18),
  tick: ICON('<path d="m5 12.5 4.5 4.5L19 7.5"/>', 14),
  check: ICON('<circle cx="12" cy="12" r="9"/><path d="m8 12.5 2.8 2.8L16 10"/>'),
};

function posterImage(url, title) {
  return url ? `<img src="${esc(url)}" alt="" loading="lazy" decoding="async">` : `<span class="no-img">${esc(title)}</span>`;
}

// ---------- session and live updates ----------

function signOut() {
  state.token = null;
  state.user = null;
  state.requests = [];
  state.requestsLoaded = false;
  state.trending = null;
  state.library = null;
  state.libraryFilter = "";
  localStorage.removeItem("sala.token");
  if (state.events) state.events.close();
  state.events = null;
  render();
}

function connectEvents() {
  if (state.events || !state.token) return;
  const source = new EventSource(`${API}/events?token=${encodeURIComponent(state.token)}`);
  source.addEventListener("request", (event) => {
    upsertRequest(JSON.parse(event.data));
    refreshLive();
  });
  state.events = source;
}

function upsertRequest(request) {
  const index = state.requests.findIndex((r) => r.id === request.id);
  if (index >= 0) state.requests[index] = { ...state.requests[index], ...request };
  else state.requests.unshift(request);
}

async function loadRequests() {
  try {
    state.requests = (await api("/requests")).requests;
    state.requestsLoaded = true;
    refreshLive();
  } catch {
    /* the page says so where it matters */
  }
}

const byGroup = (group) => state.requests.filter((r) => r.group === group);
const isSeason = (r) => r.kind === "season";
const requestLink = (r) => (isSeason(r) ? `#/serie/${r.tmdbId}` : `#/film/${r.tmdbId}`);
const requestTitle = (r) => (isSeason(r) ? `${r.title} · ${r.label}` : r.title);
function seasonProgress(r) {
  const parts = [`${r.episodesReady} di ${r.episodeCount} episodi pronti`];
  if (r.episodesMissing) parts.push(`${r.episodesMissing} non trovati`);
  return parts.join(", ");
}
const activeCount = () => byGroup("choose").length + byGroup("coming").length;

let liveTimer = null;
function refreshLive() {
  // Many events arrive together while a film downloads: one redraw every half second is enough.
  if (liveTimer) return;
  liveTimer = setTimeout(() => {
    liveTimer = null;
    if (document.querySelector("dialog[open]")) return;
    const route = currentRoute();
    document.querySelectorAll("[data-live]").forEach((box) => {
      if (box.dataset.live === "home" && route.name === "home") box.innerHTML = homeLive();
      if (box.dataset.live === "mine" && route.name === "mine") box.innerHTML = mineList();
      if (box.dataset.live === "film" && route.name === "film") box.innerHTML = filmLive(Number(route.arg));
      if (box.dataset.live === "series" && route.name === "series") box.innerHTML = seriesLive(Number(route.arg));
      if (box.dataset.live === "rail") box.innerHTML = railNow();
    });
    const count = activeCount();
    document.querySelectorAll("[data-count]").forEach((el) => {
      el.textContent = count || "";
      el.hidden = !count;
    });
  }, 500);
}

// ---------- shell ----------

function shell(active, content, { film = false } = {}) {
  const count = activeCount();
  const links = [
    ["#/", "home", "search", "Cerca"],
    ["#/miei", "mine", "films", "I miei titoli"],
    ...(state.user?.isAdmin ? [["#/impostazioni", "settings", "settings", "Impostazioni"]] : []),
  ];
  const current = (key) => (active === key ? 'aria-current="page"' : "");
  const badge = (key, cls) => (key === "mine" ? `<span class="${cls}" data-count ${count ? "" : "hidden"}>${count || ""}</span>` : "");
  return `
    <div class="shell${film ? " on-film" : ""}">
      <nav class="rail" aria-label="Sezioni">
        <a class="wordmark" href="#/">Sala</a>
        ${links.map(([href, key, icon, text]) => `<a class="rail-link" href="${href}" ${current(key)}>${ICONS[icon]}<span>${text}</span>${badge(key, "count")}</a>`).join("")}
        <div class="rail-foot">
          <div data-live="rail">${railNow()}</div>
          <div class="who">${esc(state.user?.name)} <button class="quiet small" type="button" data-signout>Esci</button></div>
        </div>
      </nav>
      <header class="top">
        <a class="wordmark" href="#/">Sala</a>
        <div class="who">${esc(state.user?.name)} <button class="quiet small" type="button" data-signout>Esci</button></div>
      </header>
      <main class="main" id="main">${content}</main>
      <nav class="tabs" aria-label="Sezioni">
        ${links.map(([href, key, icon, text]) => `<a class="tab" href="${href}" ${current(key)}>${ICONS[icon]}<span>${text}</span>${badge(key, "badge")}</a>`).join("")}
      </nav>
    </div>`;
}

function railNow() {
  const r = byGroup("coming").find((x) => x.state === "downloading") || byGroup("choose")[0];
  if (!r) return "";
  const choose = r.group === "choose";
  return `<a class="rail-now" href="#/miei">
    <span class="tiny faint">${choose ? "Aspetta una tua scelta" : "In arrivo"}</span>
    <span class="t">${esc(r.title)}</span>
    ${choose ? "" : `<span class="meter" role="progressbar" aria-label="${esc(r.title)}" aria-valuenow="${Math.round(r.progress * 100)}" aria-valuemin="0" aria-valuemax="100"><i style="width:${(r.progress * 100).toFixed(1)}%"></i></span><span class="tiny faint">${percent(r)}${timeLeft(r) ? `, ${timeLeft(r)}` : ""}</span>`}
  </a>`;
}

function bindShell() {
  document.querySelectorAll("[data-signout]").forEach((b) => b.addEventListener("click", signOut));
}

// ---------- login ----------

function loginScreen(message = "") {
  $app.innerHTML = `
    <main class="door">
      <h1 class="wordmark">Sala</h1>
      <p class="lead">Cerchi un film, Sala trova la copia migliore e la mette nella tua libreria Jellyfin. Entra con il tuo account Jellyfin.</p>
      <form id="login" novalidate>
        <div class="field"><label for="u">Nome utente</label><input id="u" type="text" autocomplete="username" autocapitalize="none" spellcheck="false" required></div>
        <div class="field"><label for="p">Password</label><input id="p" type="password" autocomplete="current-password"></div>
        <p class="error" id="login-error" role="alert">${esc(message)}</p>
        <button class="primary wide" type="submit">Entra</button>
      </form>
    </main>`;
  document.getElementById("u").focus();
  document.getElementById("login").addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = event.submitter;
    const error = document.getElementById("login-error");
    if (!document.getElementById("u").value.trim()) {
      error.textContent = "Scrivi il nome utente di Jellyfin.";
      return;
    }
    button.disabled = true;
    button.textContent = "Entro…";
    try {
      const data = await api("/auth/login", {
        method: "POST",
        body: { username: document.getElementById("u").value.trim(), password: document.getElementById("p").value },
      });
      state.token = data.token;
      state.user = data.user;
      localStorage.setItem("sala.token", data.token);
      render();
    } catch (e) {
      error.textContent = e.message;
      button.disabled = false;
      button.textContent = "Entra";
    }
  });
}

// ---------- home: search, what is arriving, what is popular ----------

function screenCard(r) {
  const choose = r.group === "choose";
  const downloading = r.state === "downloading" && r.progress > 0;
  const bits = choose
    ? ["Nessuna copia va bene da sola: scegli tu"]
    : [r.message || "In arrivo", downloading ? speed(r.downloadRate) : "", downloading ? timeLeft(r) : ""];
  if (isSeason(r) && !choose && r.episodesReady) bits.splice(1, 0, seasonProgress(r));
  return `<a class="screen${choose ? " choose" : ""}${r.backdropUrl ? "" : " no-art"}" href="${choose ? `#/miei/scegli/${r.id}` : requestLink(r)}">
    ${r.backdropUrl ? `<img src="${esc(r.backdropUrl)}" alt="" loading="lazy">` : ""}
    ${downloading ? `<span class="pct">${percent(r)}</span>` : ""}
    <span class="body"><span class="title display">${esc(requestTitle(r))}</span>
      <span class="state">${bits.filter(Boolean).map((b) => `<span>${esc(b)}</span>`).join("")}</span></span>
    ${choose ? "" : `<span class="line" role="progressbar" aria-label="Avanzamento di ${esc(r.title)}" aria-valuenow="${Math.round(r.progress * 100)}" aria-valuemin="0" aria-valuemax="100"><i style="width:${(r.progress * 100).toFixed(1)}%"></i></span>`}
  </a>`;
}

function homeLive() {
  const live = [...byGroup("choose"), ...byGroup("coming")];
  if (!live.length) return "";
  return `<h2 class="section-title">In arrivo <span class="n">${live.length}</span></h2>
    <div class="marquee">${live.map(screenCard).join("")}</div>`;
}

function posterGrid(results) {
  return `<div class="posters">${results
    .map(
      (m) => `<a class="poster-link" href="${m.kind === "tv" ? "#/serie/" : "#/film/"}${m.tmdbId}"><div class="poster">${posterImage(m.posterUrl, m.title)}${m.inLibrary ? `<span class="owned">${ICONS.tick}<span>Ce l'hai</span></span>` : ""}</div>
        <div class="t">${esc(m.title)}</div><div class="y">${[m.kind === "tv" ? "Serie" : "", m.year].filter(Boolean).map(esc).join(" · ")}</div></a>`,
    )
    .join("")}</div>`;
}

function catalogProblem(error) {
  if (error.code === "catalog_not_configured")
    return state.user?.isAdmin
      ? `<p class="notice">Per cercare film e serie serve la chiave di TMDB. <a href="#/impostazioni">Aggiungila nelle Impostazioni</a>.</p>`
      : `<p class="notice">Per cercare film e serie chi amministra Sala-server deve aggiungere la chiave di TMDB.</p>`;
  return `<p class="notice bad">${esc(error.message)}</p>`;
}

async function homeScreen(query = "") {
  $app.innerHTML = shell(
    "home",
    `<h1 class="sr">Cerca un film o una serie</h1>
    <form class="search" id="search" role="search">
      ${ICONS.search}
      <label for="q" class="sr">Titolo del film o della serie</label>
      <input id="q" type="search" placeholder="Che film o serie vuoi vedere?" value="${esc(query)}" enterkeyhint="search" autocomplete="off">
    </form>
    <div id="results">${query ? '<p class="loading">Cerco…</p>' : ""}</div>
    ${query ? "" : '<div data-live="home"></div><div id="trending"></div><div id="trending-tv"></div>'}`,
  );
  bindShell();
  const input = document.getElementById("q");
  if (!query && matchMedia("(min-width: 900px)").matches) input.focus();
  document.getElementById("search").addEventListener("submit", (event) => {
    event.preventDefault();
    input.blur();
    const q = input.value.trim();
    location.hash = q ? `#/cerca/${encodeURIComponent(q)}` : "#/";
  });
  input.addEventListener("search", () => {
    if (!input.value && query) location.hash = "#/";
  });

  if (query) {
    const box = document.getElementById("results");
    try {
      const data = await api(`/catalog/search?q=${encodeURIComponent(query)}&kind=all`);
      box.innerHTML = data.results.length
        ? `<h2 class="section-title">Risultati per “${esc(query)}”</h2>${posterGrid(data.results)}`
        : `<div class="empty"><h2>Niente trovato</h2><p class="dim">TMDB non conosce film o serie con il titolo “${esc(query)}”. Prova con il titolo originale o con meno parole.</p></div>`;
    } catch (error) {
      box.innerHTML = catalogProblem(error);
    }
    return;
  }

  if (!state.requestsLoaded) await loadRequests();
  const live = document.querySelector('[data-live="home"]');
  if (live) live.innerHTML = homeLive();
  const trending = document.getElementById("trending");
  if (!trending) return;
  try {
    if (!state.trending) state.trending = (await api("/catalog/trending")).results;
    if (currentRoute().name !== "home" || currentRoute().arg) return;
    trending.innerHTML = state.trending.length ? `<h2 class="section-title">Film di tendenza questa settimana</h2>${posterGrid(state.trending.slice(0, 18))}` : "";
  } catch (error) {
    trending.innerHTML = catalogProblem(error);
    return;
  }
  try {
    if (!state.trendingTv) state.trendingTv = (await api("/catalog/trending?kind=tv")).results;
    const box = document.getElementById("trending-tv");
    if (!box || currentRoute().name !== "home" || currentRoute().arg) return;
    box.innerHTML = state.trendingTv.length ? `<h2 class="section-title">Serie di tendenza questa settimana</h2>${posterGrid(state.trendingTv.slice(0, 18))}` : "";
  } catch {
    /* the films above already say what is wrong */
  }
}

// ---------- film page ----------

function filmLive(tmdbId) {
  const r = state.requests.find((x) => !isSeason(x) && x.tmdbId === tmdbId && !["failed", "cancelled"].includes(x.group));
  if (!r) return "";
  if (r.group === "ready") return `<div class="have">${ICONS.check}<span>È arrivato: lo trovi in Jellyfin</span></div>`;
  if (r.group === "choose")
    return `<div class="film-status"><p class="warn-text">Nessuna copia va bene da sola: scegli tu quale scaricare.</p><a class="button primary" href="#/miei/scegli/${r.id}">Scegli la copia</a></div>`;
  const downloading = r.state === "downloading" && r.progress > 0;
  return `<div class="film-status">
    <div class="fs-top"><span class="fs-label">In arrivo</span>${downloading ? `<span class="fs-pct">${percent(r)}</span>` : ""}</div>
    <p class="fs-msg">${esc([r.message, downloading ? speed(r.downloadRate) : "", downloading ? timeLeft(r) : ""].filter(Boolean).join(", "))}</p>
    ${downloading ? `<div class="meter" role="progressbar" aria-label="Avanzamento" aria-valuenow="${Math.round(r.progress * 100)}" aria-valuemin="0" aria-valuemax="100"><i style="width:${(r.progress * 100).toFixed(1)}%"></i></div>` : ""}
    <a class="button quiet fs-link" href="#/miei">Vedi in I miei film</a>
  </div>`;
}

async function filmScreen(tmdbId) {
  $app.innerHTML = shell("home", '<p class="loading">Carico il film…</p>', { film: true });
  bindShell();
  const main = document.getElementById("main");
  let movie;
  try {
    [movie] = await Promise.all([api(`/movies/${tmdbId}`), state.requestsLoaded ? null : loadRequests()]);
  } catch (error) {
    main.innerHTML = catalogProblem(error);
    return;
  }
  if (currentRoute().name !== "film") return;
  document.title = `${movie.title} · Sala`;
  const request = state.requests.find((r) => !isSeason(r) && r.tmdbId === movie.tmdbId && ["choose", "coming", "ready"].includes(r.group));
  const have = movie.inLibrary;
  let actions;
  if (request) actions = "";
  else if (have)
    actions = `<div class="have">${ICONS.check}<span>Ce l'hai già in Jellyfin${have.width ? `, in ${quality(have.width)}` : ""}</span></div>
      <div class="field"><label for="ask-language">Aggiungi un'altra lingua</label><select id="ask-language"><option value="">Scegli la lingua</option>${LANGUAGES.map(([code, name]) => `<option value="${code}">${esc(name)}</option>`).join("")}</select></div>
      <button type="button" id="ask-dub" disabled>Aggiungi l'audio</button>
      <p class="note">Sala cerca una copia con quella lingua e ne aggiunge l'audio al film che hai.</p>
      <button type="button" id="ask" data-replace="1">Cerca una copia migliore</button>
      <p class="note">Se Sala ne trova una migliore, la vecchia va nel cestino di Sala per 30 giorni.</p>`;
  else
    actions = `<button class="primary" type="button" id="ask">Scarica il film</button>
      <p class="note">Sala cerca la copia migliore tra le tue fonti e, quando è arrivata, la mette in Jellyfin.</p>`;
  const facts = [movie.year, runtime(movie.runtimeMinutes), ...(movie.genres || []).slice(0, 3)].filter(Boolean);
  main.innerHTML = `
    <div class="hero${movie.backdropUrl ? "" : " no-art"}">
      ${movie.backdropUrl ? `<img src="${esc(movie.backdropUrl)}" alt="">` : ""}
      <button class="icon-button back" type="button" aria-label="Indietro" id="back">${ICONS.back}</button>
    </div>
    <div class="film-head">
      <h1 class="display film-title">${esc(movie.title)}</h1>
      ${movie.originalTitle && movie.originalTitle !== movie.title ? `<p class="original">Titolo originale: ${esc(movie.originalTitle)}</p>` : ""}
      <p class="facts">${facts.map((f) => `<span>${esc(f)}</span>`).join("")}</p>
      <div data-live="film">${filmLive(movie.tmdbId)}</div>
      <div class="film-actions">${actions}<p class="error" id="ask-error" role="alert"></p></div>
      <p class="plot">${esc(movie.overview || "TMDB non ha una trama per questo film.")}</p>
    </div>`;
  document.getElementById("back").addEventListener("click", () => (history.length > 1 ? history.back() : (location.hash = "#/")));
  const ask = async (button, body) => {
    const label = button.textContent;
    button.disabled = true;
    button.textContent = "Lo chiedo a Sala…";
    try {
      const data = await api("/requests", { method: "POST", body: { tmdbId: movie.tmdbId, ...body } });
      upsertRequest(data.request);
      toast(data.created ? "Fatto: Sala comincia a cercarlo" : "L'avevi già chiesto");
      filmScreen(tmdbId);
    } catch (error) {
      document.getElementById("ask-error").textContent = error.message;
      button.disabled = false;
      button.textContent = label;
    }
  };
  document.getElementById("ask")?.addEventListener("click", (event) => ask(event.currentTarget, { replace: event.currentTarget.dataset.replace === "1" }));
  const language = document.getElementById("ask-language"), dub = document.getElementById("ask-dub");
  language?.addEventListener("change", () => (dub.disabled = !language.value));
  dub?.addEventListener("click", () => ask(dub, { language: language.value }));
}

// ---------- series page ----------

function seriesLive(tmdbId) {
  const live = state.requests.filter((r) => isSeason(r) && r.tmdbId === tmdbId && ["choose", "coming"].includes(r.group));
  return live.map((r) => {
    if (r.group === "choose")
      return `<div class="film-status"><p class="warn-text">${esc(r.label)}: nessuna copia va bene da sola, scegli tu.</p><a class="button primary" href="#/miei/scegli/${r.id}">Scegli la copia</a></div>`;
    const downloading = r.state === "downloading" && r.progress > 0;
    return `<div class="film-status">
      <div class="fs-top"><span class="fs-label">${esc(r.label)} in arrivo</span>${downloading ? `<span class="fs-pct">${percent(r)}</span>` : ""}</div>
      <p class="fs-msg">${esc([r.episodesReady ? seasonProgress(r) : "", r.message, downloading ? speed(r.downloadRate) : "", downloading ? timeLeft(r) : ""].filter(Boolean).join(", "))}</p>
      ${downloading ? `<div class="meter" role="progressbar" aria-label="Avanzamento" aria-valuenow="${Math.round(r.progress * 100)}" aria-valuemin="0" aria-valuemax="100"><i style="width:${(r.progress * 100).toFixed(1)}%"></i></div>` : ""}
    </div>`;
  }).join("");
}

const EPISODE_STATE = {
  inLibrary: ["In Jellyfin", "ok"],
  ready: ["Arrivato", "ok"],
  coming: ["In arrivo", ""],
  missing: ["Manca", "warn"],
  notAired: ["Non ancora uscito", ""],
};

function seasonRow(show, s) {
  const out = s.aired;
  const missing = Math.max(0, s.episodeCount - s.inLibrary);
  let sub = `${s.inLibrary} di ${s.episodeCount} episodi in Jellyfin`;
  let tone = s.inLibrary && !missing ? "ok" : "";
  let buttons = "";
  if (!out) {
    sub = s.airDate ? `Esce il ${new Date(s.airDate).toLocaleDateString("it-IT", { day: "numeric", month: "long", year: "numeric" })}` : "Non ancora uscita";
    tone = "";
  } else if (s.request) {
    sub += ". In arrivo";
  } else if (missing && show.seriesEnabled) {
    buttons = `<button class="primary" type="button" data-season="${s.season}">${s.inLibrary ? "Scarica quelli che mancano" : "Scarica la stagione"}</button>`;
  }
  return `<li class="row-item season-row">
    <div class="thumb">${s.posterUrl || show.posterUrl ? `<img src="${esc(s.posterUrl || show.posterUrl)}" alt="" loading="lazy">` : ""}</div>
    <div class="name"><button class="linkish" type="button" data-open="${s.season}" aria-expanded="false" aria-controls="ep-${s.season}">${esc(s.name)}</button></div>
    <div><div class="sub ${tone}">${esc(sub)}</div></div>
    ${buttons ? `<div class="acts">${buttons}</div>` : ""}
    <div class="episodes" id="ep-${s.season}" hidden></div>
  </li>`;
}

function episodeList(show, data) {
  return `<ol class="episode-list">${data.episodes
    .map((e) => {
      const [label, tone] = EPISODE_STATE[e.state] || ["", ""];
      const ask = e.state === "missing" && show.seriesEnabled && !data.request
        ? `<button class="quiet" type="button" data-episode="${e.episode}" data-of="${data.season}">Scarica</button>` : "";
      return `<li><span class="ep-n">${e.episode}</span><span class="ep-t">${esc(e.title || `Episodio ${e.episode}`)}</span>
        <span class="ep-s ${tone}">${esc(label)}</span>${ask}</li>`;
    })
    .join("")}</ol>`;
}

async function seriesScreen(tmdbId) {
  $app.innerHTML = shell("home", '<p class="loading">Carico la serie…</p>', { film: true });
  bindShell();
  const main = document.getElementById("main");
  let show;
  try {
    [show] = await Promise.all([api(`/series/${tmdbId}`), state.requestsLoaded ? null : loadRequests()]);
  } catch (error) {
    main.innerHTML = catalogProblem(error);
    return;
  }
  if (currentRoute().name !== "series") return;
  document.title = `${show.title} · Sala`;
  const seasons = show.seasons.filter((s) => s.season > 0 || s.inLibrary);
  const askable = seasons.filter((s) => s.season > 0 && s.aired && !s.request && s.episodeCount > s.inLibrary);
  let actions = "";
  if (!show.seriesEnabled)
    actions = `<p class="notice">Per scaricare le serie Sala-server ha bisogno di una cartella per le serie (SALA_SERIES_DIR).</p>`;
  else if (askable.length > 1)
    actions = `<button class="primary" type="button" id="ask-all">Scarica tutto quello che manca</button>
      <p class="note">Sala cerca le stagioni intere tra le tue fonti, poi gli episodi singoli, e mette in Jellyfin solo quelli che non hai.</p>`;
  else if (show.inLibrary && !seasons.some((s) => s.season > 0 && s.aired && s.episodeCount > s.inLibrary))
    actions = `<div class="have">${ICONS.check}<span>Hai già tutti gli episodi usciti</span></div>`;
  const facts = [show.year, "Serie", show.inProduction ? "In corso" : "", ...(show.genres || []).slice(0, 2)].filter(Boolean);
  main.innerHTML = `
    <div class="hero${show.backdropUrl ? "" : " no-art"}">
      ${show.backdropUrl ? `<img src="${esc(show.backdropUrl)}" alt="">` : ""}
      <button class="icon-button back" type="button" aria-label="Indietro" id="back">${ICONS.back}</button>
    </div>
    <div class="film-head">
      <h1 class="display film-title">${esc(show.title)}</h1>
      ${show.originalTitle && show.originalTitle !== show.title ? `<p class="original">Titolo originale: ${esc(show.originalTitle)}</p>` : ""}
      <p class="facts">${facts.map((f) => `<span>${esc(f)}</span>`).join("")}</p>
      <div data-live="series">${seriesLive(show.tmdbId)}</div>
      <div class="film-actions">${actions}<p class="error" id="ask-error" role="alert"></p></div>
      <p class="plot">${esc(show.overview || "TMDB non ha una trama per questa serie.")}</p>
      <h2 class="section-title">Stagioni <span class="n">${seasons.filter((s) => s.season > 0).length}</span></h2>
      <ul class="rows">${seasons.map((s) => seasonRow(show, s)).join("")}</ul>
    </div>`;
  document.getElementById("back").addEventListener("click", () => (history.length > 1 ? history.back() : (location.hash = "#/")));

  const ask = async (button, body, busy) => {
    const before = button.textContent;
    button.disabled = true;
    button.textContent = busy;
    try {
      const data = await api("/requests", { method: "POST", body: { tmdbId: show.tmdbId, kind: "tv", ...body } });
      (data.requests || [data.request]).forEach(upsertRequest);
      toast(data.created ? "Fatto: Sala comincia a cercarla" : "L'avevi già chiesta");
      seriesScreen(tmdbId);
    } catch (error) {
      document.getElementById("ask-error").textContent = error.message;
      button.disabled = false;
      button.textContent = before;
    }
  };
  document.getElementById("ask-all")?.addEventListener("click", (event) => ask(event.currentTarget, {}, "Lo chiedo a Sala…"));
  main.addEventListener("click", async (event) => {
    const season = event.target.closest("button[data-season]");
    if (season) return ask(season, { season: Number(season.dataset.season) }, "La chiedo a Sala…");
    const episode = event.target.closest("button[data-episode]");
    if (episode)
      return ask(episode, { season: Number(episode.dataset.of), episodes: [Number(episode.dataset.episode)] }, "…");
    const open = event.target.closest("button[data-open]");
    if (!open) return;
    const box = document.getElementById(`ep-${open.dataset.open}`);
    const expanded = open.getAttribute("aria-expanded") === "true";
    open.setAttribute("aria-expanded", String(!expanded));
    box.hidden = expanded;
    if (expanded || box.dataset.loaded) return;
    box.innerHTML = '<p class="loading">Carico gli episodi…</p>';
    try {
      box.innerHTML = episodeList(show, await api(`/series/${show.tmdbId}/seasons/${open.dataset.open}`));
      box.dataset.loaded = "1";
    } catch (error) {
      box.innerHTML = `<p class="notice bad">${esc(error.message)}</p>`;
    }
  });
}

// ---------- my films ----------

const GROUPS = [
  ["choose", "Da scegliere"],
  ["coming", "In arrivo"],
  ["ready", "Pronti"],
  ["failed", "Non riusciti"],
];

function rowItem(r) {
  const downloading = r.state === "downloading" && r.progress > 0;
  let sub = r.message || "";
  let tone = "";
  let buttons = "";
  if (r.group === "choose") {
    sub = "Nessuna copia va bene da sola: scegli tu";
    tone = "warn";
    buttons = `<button class="primary" type="button" data-pick="${r.id}">Scegli la copia</button><button class="danger" type="button" data-cancel="${r.id}">Annulla</button>`;
  }
  if (r.group === "coming") {
    if (downloading) sub = [percent(r), speed(r.downloadRate), timeLeft(r)].filter(Boolean).join(", ");
    buttons = `<button class="quiet" type="button" data-copies="${r.id}">Cambia copia</button><button class="danger" type="button" data-cancel="${r.id}">Annulla</button>`;
  }
  if (r.group === "coming" && isSeason(r) && r.episodesReady) sub = `${seasonProgress(r)}. ${sub}`;
  if (r.group === "ready") {
    sub = r.message || (r.sharing ? "In Jellyfin. Lo stai ancora condividendo con chi lo scarica" : "In Jellyfin");
    if (isSeason(r)) sub = r.episodesMissing ? `${seasonProgress(r)}. ${r.message || ""}` : `${r.episodesReady} episodi in Jellyfin`;
    tone = r.episodesMissing ? "warn" : "ok";
    if (r.canRetry) buttons = `<button type="button" data-retry="${r.id}">Cerca quelli che mancano</button>`;
  }
  if (r.group === "failed") {
    sub = r.message || "Non è arrivato";
    tone = "bad";
    buttons = `<button type="button" data-retry="${r.id}">Riprova</button>`;
  }
  return `<li class="row-item" id="req-${r.id}">
    <div class="thumb">${r.posterUrl ? `<img src="${esc(r.posterUrl)}" alt="" loading="lazy">` : ""}</div>
    <div class="name"><a href="${requestLink(r)}">${esc(requestTitle(r))}</a>${r.year ? ` <span class="y">${esc(r.year)}</span>` : ""}</div>
    <div><div class="sub ${tone}">${esc(sub)}</div>
      ${downloading ? `<div class="meter" role="progressbar" aria-label="Avanzamento di ${esc(r.title)}" aria-valuenow="${Math.round(r.progress * 100)}" aria-valuemin="0" aria-valuemax="100"><i style="width:${(r.progress * 100).toFixed(1)}%"></i></div>` : ""}</div>
    ${buttons ? `<div class="acts">${buttons}</div>` : ""}
  </li>`;
}

function mineList() {
  if (!state.requests.filter((r) => r.group !== "cancelled").length) {
    if (state.library?.length) return "";
    return `<div class="empty"><h2>Ancora niente</h2><p class="dim">Qui trovi i film e le serie che chiedi a Sala, mentre arrivano e quando sono in Jellyfin.</p><a class="button primary" href="#/">Cerca un film o una serie</a></div>`;
  }
  return GROUPS.map(([key, title]) => {
    const items = byGroup(key);
    return items.length ? `<h2 class="section-title">${title} <span class="n">${items.length}</span></h2><ul class="rows">${items.map(rowItem).join("")}</ul>` : "";
  }).join("");
}

async function mineScreen(pickId) {
  $app.innerHTML = shell(
    "mine",
    `<h1 class="page-title">I miei titoli</h1><div data-live="mine">${state.requestsLoaded ? mineList() : '<p class="loading">Carico…</p>'}</div>
    <section id="library" aria-labelledby="library-title">${libraryBlock()}</section>
    <dialog class="sheet" id="copies" aria-labelledby="copies-title"></dialog>`,
  );
  bindShell();
  const main = document.getElementById("main");
  main.addEventListener("click", async (event) => {
    const target = event.target.closest("button[data-pick], button[data-copies], button[data-cancel], button[data-retry]");
    if (!target) return;
    const { pick, copies, cancel, retry } = target.dataset;
    try {
      if (pick || copies) return openCopies(Number(pick || copies));
      target.disabled = true;
      if (cancel) {
        upsertRequest(await api(`/requests/${cancel}/cancel`, { method: "POST" }));
        toast("Annullato");
      }
      if (retry) {
        upsertRequest(await api(`/requests/${retry}/retry`, { method: "POST" }));
        toast("Sala ci riprova");
      }
      refreshLive();
    } catch (error) {
      target.disabled = false;
      toast(error.message, true);
    }
  });
  bindLibrary();
  await Promise.all([loadRequests(), loadLibrary()]);
  if (currentRoute().name !== "mine") return;
  main.querySelector('[data-live="mine"]').innerHTML = mineList();
  showLibrary();
  if (pickId) openCopies(Number(pickId));
}

// ---------- films already in Jellyfin ----------

async function loadLibrary() {
  try {
    state.library = (await api("/library")).movies;
    state.libraryError = "";
  } catch (error) {
    state.libraryError = error.message;
  }
}

function libraryMatches() {
  const words = state.libraryFilter.toLocaleLowerCase("it").split(/\s+/).filter(Boolean);
  if (!words.length) return state.library;
  return state.library.filter((m) => {
    const text = `${m.name} ${m.year || ""}`.toLocaleLowerCase("it");
    return words.every((w) => text.includes(w));
  });
}

function libraryCard(m) {
  const img = m.hasPoster
    ? `<img src="${API}/library/${encodeURIComponent(m.jellyfinId)}/poster?token=${encodeURIComponent(state.token)}" alt="" loading="lazy" decoding="async">`
    : `<span class="no-img">${esc(m.name)}</span>`;
  const inner = `<div class="poster">${img}</div><div class="t">${esc(m.name)}</div>${m.year ? `<div class="y">${esc(m.year)}</div>` : ""}`;
  return m.tmdbId ? `<a class="poster-link" href="#/film/${m.tmdbId}">${inner}</a>` : `<div class="poster-link">${inner}</div>`;
}

function libraryGrid() {
  const found = libraryMatches();
  if (!found.length) return `<p class="dim">Nessun tuo film corrisponde a “${esc(state.libraryFilter)}”.</p>`;
  const shown = found.slice(0, state.libraryShown);
  const more = found.length - shown.length;
  return `${`<div class="posters">${shown.map(libraryCard).join("")}</div>`}${
    more > 0 ? `<button type="button" class="more" id="library-more">Mostra altri ${Math.min(more, 60)} di ${more}</button>` : ""
  }`;
}

function libraryBlock() {
  if (state.libraryError)
    return `<h2 class="section-title" id="library-title">In Jellyfin</h2><p class="notice bad">${esc(state.libraryError)}</p>`;
  if (!state.library) return `<h2 class="section-title" id="library-title">In Jellyfin</h2><p class="loading">Leggo i tuoi film…</p>`;
  if (!state.library.length)
    return `<h2 class="section-title" id="library-title">In Jellyfin</h2><p class="dim">Jellyfin non ha ancora film nelle sue librerie.</p>`;
  const n = state.library.length;
  return `<h2 class="section-title" id="library-title">In Jellyfin <span class="n">${n === 1 ? "un film" : `${n} film`}</span></h2>
    <p class="dim library-note">Sala non riscarica questi film: se ne cerchi uno, ti dice che ce l'hai già.</p>
    ${n > 12 ? `<form class="search library-search" role="search" id="library-search">${ICONS.search}<label for="lq" class="sr">Cerca tra i tuoi film</label><input id="lq" type="search" placeholder="Cerca tra i tuoi film" value="${esc(state.libraryFilter)}" autocomplete="off" enterkeyhint="search"></form>` : ""}
    <div id="library-grid">${libraryGrid()}</div>`;
}

function showLibrary() {
  const box = document.getElementById("library");
  if (box) box.innerHTML = libraryBlock();
}

function bindLibrary() {
  const box = document.getElementById("library");
  box.addEventListener("input", (event) => {
    if (event.target.id !== "lq") return;
    state.libraryFilter = event.target.value;
    state.libraryShown = 60;
    document.getElementById("library-grid").innerHTML = libraryGrid();
  });
  box.addEventListener("submit", (event) => {
    event.preventDefault();
    document.getElementById("lq")?.blur();
  });
  box.addEventListener("click", (event) => {
    if (event.target.closest("#library-more")) {
      state.libraryShown += 60;
      document.getElementById("library-grid").innerHTML = libraryGrid();
    }
  });
}

function copyQuality(c) {
  if (!c.resolution) return "Qualità sconosciuta";
  return c.resolution >= 2160 ? "4K" : `${c.resolution}p`;
}

function copyBlock(c) {
  const canPick = c.status !== "failed" && !c.chosen;
  const why = [
    ...(c.reasons || []).filter((t) => !/^Condivisa da/.test(t) && !/^\d+p$|^4K$/.test(t)).map((t) => `<li class="good">${esc(t)}</li>`),
    ...(c.problems || []).map((t) => `<li class="bad">${esc(t)}</li>`),
    c.failure ? `<li class="bad">${esc(c.failure)}</li>` : "",
  ].join("");
  return `<div class="copy${c.chosen ? " is-chosen" : ""}${c.status === "failed" ? " failed" : ""}">
    <div class="copy-top"><div class="q">${esc(copyQuality(c))}<span>${esc(gb(c.sizeBytes))}</span></div>
      ${c.chosen ? '<span class="pick-tag">La sta scaricando</span>' : ""}</div>
    <p class="who-shares">${c.seeders ? `La condividono ${esc(people(c.seeders))}` : "Nessuno la condivide adesso"}${c.sourceName ? `, trovata su ${esc(c.sourceName)}` : ""}</p>
    ${why ? `<ul class="why">${why}</ul>` : ""}
    <p class="file">${esc(c.title)}</p>
    ${canPick ? `<button type="button" class="${c.autoOk ? "primary" : ""}" data-choose="${c.id}">Scegli questa copia</button>` : ""}
  </div>`;
}

async function openCopies(requestId) {
  const dialog = document.getElementById("copies");
  if (!dialog) return;
  let request;
  try {
    request = await api(`/requests/${requestId}`);
  } catch (error) {
    toast(error.message, true);
    return;
  }
  const choosing = request.group === "choose";
  const copies = [...request.copies].sort((a, b) => Number(b.chosen) - Number(a.chosen));
  dialog.innerHTML = `
    <div class="sheet-head">
      <h2 id="copies-title" tabindex="-1" autofocus>${choosing ? "Scegli la copia" : "Cambia copia"}</h2>
      <p>${esc(request.title)}${request.year ? ` (${esc(request.year)})` : ""}. ${choosing ? "Nessuna rispetta tutte le tue regole, quindi Sala non ne ha presa una da solo. Sotto ogni copia c'è il perché." : "Sono in ordine dalla migliore. Se ne scegli un'altra, Sala lascia questa e ricomincia."}</p>
      <button class="icon-button" type="button" data-close aria-label="Chiudi">${ICONS.close}</button>
    </div>
    <div class="sheet-body">${copies.length ? copies.map(copyBlock).join("") : '<p class="notice">Nessuna copia trovata nelle tue fonti.</p>'}<p class="error" id="pick-error" role="alert"></p></div>`;
  dialog.onclick = async (event) => {
    if (event.target === dialog) return dialog.close();
    const button = event.target.closest("button");
    if (!button) return;
    if (button.dataset.close !== undefined) return dialog.close();
    if (button.dataset.choose) {
      button.disabled = true;
      button.textContent = "Scelgo…";
      try {
        upsertRequest(await api(`/requests/${requestId}/pick`, { method: "POST", body: { copyId: Number(button.dataset.choose) } }));
        dialog.close();
        toast("Fatto: Sala scarica questa copia");
      } catch (error) {
        button.disabled = false;
        button.textContent = "Scegli questa copia";
        document.getElementById("pick-error").textContent = error.message;
      }
    }
  };
  dialog.onclose = () => {
    if (location.hash.startsWith("#/miei/scegli")) history.replaceState(null, "", "#/miei");
    refreshLive();
  };
  dialog.showModal();
}

// ---------- preferences, shared by the first start and the settings ----------

function languagePicker(id, selected, empty) {
  const options = LANGUAGES.filter(([code]) => !selected.includes(code))
    .map(([code, name]) => `<option value="${code}">${name}</option>`)
    .join("");
  const name = (code) => esc(LANGUAGE_NAME[code] || code);
  return `<div data-langs="${id}">
    ${selected.length
      ? `<ol class="langs">${selected
          .map(
            (code, i) => `<li class="lang"><span class="n">${i + 1}</span><span class="l">${name(code)}</span>
            <button class="icon-button" type="button" data-move="-1" data-code="${code}" aria-label="Sposta su ${name(code)}" ${i === 0 ? "disabled" : ""}>${ICONS.up}</button>
            <button class="icon-button" type="button" data-move="1" data-code="${code}" aria-label="Sposta giù ${name(code)}" ${i === selected.length - 1 ? "disabled" : ""}>${ICONS.down}</button>
            <button class="icon-button" type="button" data-drop="${code}" aria-label="Togli ${name(code)}">${ICONS.close}</button></li>`,
          )
          .join("")}</ol>`
      : `<p class="hint" style="margin:0 0 10px">${esc(empty)}</p>`}
    <select aria-label="Aggiungi una lingua"><option value="">Aggiungi una lingua…</option>${options}</select>
  </div>`;
}

function bindLanguagePickers(root, prefs, changed) {
  root.querySelectorAll("[data-langs]").forEach((box) => {
    const key = box.dataset.langs;
    box.querySelector("select").addEventListener("change", (event) => {
      if (event.target.value) prefs[key] = [...prefs[key], event.target.value];
      changed();
    });
    box.querySelectorAll("button[data-move]").forEach((button) =>
      button.addEventListener("click", () => {
        const list = prefs[key];
        const i = list.indexOf(button.dataset.code);
        const j = i + Number(button.dataset.move);
        [list[i], list[j]] = [list[j], list[i]];
        changed();
      }),
    );
    box.querySelectorAll("button[data-drop]").forEach((button) =>
      button.addEventListener("click", () => {
        prefs[key] = prefs[key].filter((c) => c !== button.dataset.drop);
        changed();
      }),
    );
  });
}

function languagesForm(prefs) {
  return `
    <div class="field"><span class="label" id="l-audio">Audio, in ordine di preferenza</span>
      ${languagePicker("audioLanguages", prefs.audioLanguages, "Nessuna lingua: aggiungine almeno una.")}
      <p class="hint">Sala prende in automatico soltanto copie con l'audio in una di queste lingue.</p></div>
    <label class="check"><input type="checkbox" id="accept-original" ${prefs.acceptOriginalLanguage ? "checked" : ""}><span>Va bene anche la lingua originale del film</span></label>
    <div class="field" id="original-box" ${prefs.acceptOriginalLanguage ? "" : "hidden"}><span class="label">Solo se la lingua originale è una di queste</span>
      ${languagePicker("originalLanguages", prefs.originalLanguages, "Qualsiasi lingua originale va bene.")}</div>
    <label class="check"><input type="checkbox" id="prefer-both" ${prefs.preferBothLanguages ? "checked" : ""}><span>Preferisci le copie con la tua lingua e quella originale insieme</span></label>
    <label class="check" id="ask-both-box" ${prefs.preferBothLanguages ? "" : "hidden"}><input type="checkbox" id="ask-both" ${prefs.askWithoutBoth ? "checked" : ""}><span>Se un film non si trova con tutte e due, chiedimi quale copia prendere</span></label>
    <div class="field"><span class="label">Sottotitoli</span>
      ${languagePicker("subtitleLanguages", prefs.subtitleLanguages, "Nessuna preferenza sui sottotitoli.")}</div>`;
}

const num = (id, label, value, step = "1", hint = "") =>
  `<div class="field"><label for="${id}">${label}</label><input id="${id}" type="number" inputmode="decimal" min="0" step="${step}" value="${esc(value)}">${hint ? `<p class="hint">${hint}</p>` : ""}</div>`;

function qualityForm(prefs) {
  return `
    <div class="field"><label for="max-res">Qualità massima</label><select id="max-res">
      ${[2160, 1080, 720, 480].map((r) => `<option value="${r}" ${prefs.maxResolution === r ? "selected" : ""}>${r === 2160 ? "4K" : r + "p"}</option>`).join("")}
    </select></div>
    <p class="label">Peso massimo di un film</p>
    <div class="pair" style="grid-template-columns:repeat(3,1fr)">${num("gb-2160", "4K, GB", prefs.maxGb2160, "0.5")}${num("gb-1080", "1080p, GB", prefs.maxGb1080, "0.5")}${num("gb-720", "720p, GB", prefs.maxGb720, "0.5")}</div>
    <p class="hint" style="margin-top:-8px">Tengono il 4K guardabile in streaming e il disco del NAS libero.</p>
    <p class="label">Peso massimo di un episodio</p>
    <div class="pair" style="grid-template-columns:repeat(3,1fr)">${num("ep-2160", "4K, GB", prefs.episodeMaxGb2160, "0.5")}${num("ep-1080", "1080p, GB", prefs.episodeMaxGb1080, "0.5")}${num("ep-720", "720p, GB", prefs.episodeMaxGb720, "0.5")}</div>
    <p class="hint" style="margin-top:-8px">Per una stagione intera conta il peso diviso per gli episodi.</p>`;
}

function advancedForm(prefs) {
  return `
    <div class="pair">${num("min-seed", "Persone che la condividono, almeno", prefs.minSeeders)}${num("max-active", "Film che arrivano insieme", prefs.maxActiveDownloads)}</div>
    <div class="pair">${num("dl", "Velocità in entrata, KB/s", prefs.downloadKbps, "1", "0 vuol dire senza limite")}${num("ul", "Velocità in uscita, KB/s", prefs.uploadKbps, "1", "0 vuol dire senza limite")}</div>
    <div class="pair">${num("ratio", "Condividi fino al rapporto", prefs.seedRatio, "0.1")}${num("hours", "oppure per ore", prefs.seedHours)}</div>
    <div class="field"><label for="avoid">Parole da evitare nei nomi delle copie</label><input id="avoid" type="text" value="${esc((prefs.avoidWords || []).join(", "))}" placeholder="Per esempio: CAM, TS"><p class="hint">Separale con una virgola.</p></div>
    <div class="field"><label for="catalog-lang">Lingua di titoli e trame</label><select id="catalog-lang">
      ${CATALOG_LANGUAGES.map(([code, name]) => `<option value="${code}" ${prefs.catalogLanguage === code ? "selected" : ""}>${name}</option>`).join("")}
    </select></div>`;
}

function readPrefs(root, prefs) {
  const value = (id) => root.querySelector(`#${id}`)?.value;
  const number = (id, fallback) => {
    const v = parseFloat(String(value(id) ?? "").replace(",", "."));
    return Number.isFinite(v) ? v : fallback;
  };
  const out = { ...prefs };
  const original = root.querySelector("#accept-original");
  if (original) out.acceptOriginalLanguage = original.checked;
  const both = root.querySelector("#prefer-both");
  if (both) {
    out.preferBothLanguages = both.checked;
    out.askWithoutBoth = root.querySelector("#ask-both").checked;
  }
  if (root.querySelector("#max-res")) {
    Object.assign(out, {
      maxResolution: Number(value("max-res")),
      maxGb2160: number("gb-2160", prefs.maxGb2160),
      maxGb1080: number("gb-1080", prefs.maxGb1080),
      maxGb720: number("gb-720", prefs.maxGb720),
      episodeMaxGb2160: number("ep-2160", prefs.episodeMaxGb2160),
      episodeMaxGb1080: number("ep-1080", prefs.episodeMaxGb1080),
      episodeMaxGb720: number("ep-720", prefs.episodeMaxGb720),
    });
  }
  if (root.querySelector("#min-seed")) {
    Object.assign(out, {
      catalogLanguage: value("catalog-lang"),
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

function sourceFields(source = {}) {
  return `
    <div class="field"><label for="s-name">Nome</label><input id="s-name" type="text" required value="${esc(source.name || "")}" placeholder="Per esempio: Jackett di casa"></div>
    <div class="field"><label for="s-url">Indirizzo Torznab</label><input id="s-url" type="url" inputmode="url" autocapitalize="none" spellcheck="false" required value="${esc(source.url || "")}" placeholder="http://192.168.1.10:9117/api/v2.0/indexers/all/results/torznab/">
      <p class="hint">In Jackett è il pulsante "Copy Torznab Feed" accanto a ogni fonte.</p></div>
    <div class="field"><label for="s-key">Chiave API</label><input id="s-key" type="password" autocomplete="off" spellcheck="false">
      <p class="hint">In Jackett è in alto a destra, "API Key".</p></div>`;
}

function readSource(root) {
  return { name: root.querySelector("#s-name").value.trim(), url: root.querySelector("#s-url").value.trim(), apiKey: root.querySelector("#s-key").value.trim() };
}

// ---------- first start ----------

async function welcomeScreen(step = 1) {
  if (!state.prefs) state.prefs = await api("/settings/preferences");
  const prefs = state.prefs;
  if (!prefs.audioLanguages.length && step === 1 && !prefs._touched) {
    const browser = (navigator.language || "it").slice(0, 2);
    prefs.audioLanguages = LANGUAGE_NAME[browser] ? [browser] : [];
    prefs.originalLanguages = prefs.originalLanguages.length ? prefs.originalLanguages : ["en"];
    prefs._touched = true;
  }
  const names = ["Lingue", "Catalogo", "Fonti"];
  const steps = `<ol class="steps" aria-label="Passi">${names
    .map((n, i) => `<li class="${i + 1 < step ? "done" : ""}" ${i + 1 === step ? 'aria-current="step"' : ""}>${i + 1}. ${n}</li>`)
    .join("")}</ol>`;
  let body = "";
  if (step === 1)
    body = `<h1 class="page-title">In che lingua guardi i film?</h1>
      <p class="lead">Sala sceglie le copie in base a questo. Puoi cambiarlo quando vuoi nelle Impostazioni.</p>
      <form id="w">${languagesForm(prefs)}<p class="error" id="w-error" role="alert"></p><div class="door-actions"><button class="primary" type="submit">Avanti</button></div></form>`;
  if (step === 2)
    body = `<h1 class="page-title">Il catalogo dei film</h1>
      <p class="lead">Titoli, trame e immagini arrivano da TMDB. La chiave è gratuita: crea un account su themoviedb.org, apri Impostazioni › API e copia la chiave API o il token di lettura.</p>
      <form id="w"><div class="field"><label for="tmdb">Chiave TMDB</label><input id="tmdb" type="password" autocomplete="off" spellcheck="false" required></div>
      <p class="error" id="w-error" role="alert"></p><div class="door-actions"><button class="primary" type="submit">Avanti</button><button class="quiet" type="button" id="skip">Lo faccio dopo</button></div></form>`;
  if (step === 3)
    body = `<h1 class="page-title">Dove cercare le copie</h1>
      <p class="lead">Sala non ha fonti già pronte: aggiungi l'indirizzo Torznab di una fonte che usi già, per esempio dal tuo Jackett.</p>
      <form id="w">${sourceFields()}<p class="error" id="w-error" role="alert"></p><div class="door-actions"><button class="primary" type="submit">Aggiungi e comincia</button><button class="quiet" type="button" id="skip">Lo faccio dopo</button></div></form>`;
  $app.innerHTML = `<main class="door wide"><p class="wordmark" style="font-size:40px;margin-bottom:28px">Sala</p>${steps}${body}</main>`;
  const form = document.getElementById("w");
  const error = document.getElementById("w-error");
  if (step === 1) {
    bindLanguagePickers(form, prefs, () => {
      Object.assign(prefs, readPrefs(form, prefs));
      welcomeScreen(1);
    });
    form.querySelector("#accept-original").addEventListener("change", (e) => (form.querySelector("#original-box").hidden = !e.target.checked));
    form.querySelector("#prefer-both").addEventListener("change", (e) => (form.querySelector("#ask-both-box").hidden = !e.target.checked));
  }
  document.getElementById("skip")?.addEventListener("click", () => (step === 2 ? welcomeScreen(3) : finishWelcome()));
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = event.submitter;
    if (button) button.disabled = true;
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
      if (button) button.disabled = false;
    }
  });
}

function finishWelcome() {
  state.health = null;
  state.trending = null;
  location.hash = "#/";
  render();
}

// ---------- settings ----------

async function settingsScreen() {
  $app.innerHTML = shell("settings", '<h1 class="page-title">Impostazioni</h1><p class="loading">Carico…</p>');
  bindShell();
  const main = document.getElementById("main");
  let prefs, tmdb, sources, health;
  try {
    [prefs, tmdb, sources, health] = await Promise.all([api("/settings/preferences"), api("/settings/tmdb"), api("/sources"), api("/health")]);
  } catch (error) {
    main.innerHTML = `<h1 class="page-title">Impostazioni</h1><p class="notice bad">${esc(error.message)}</p>`;
    return;
  }
  let saved = JSON.stringify(prefs);
  const openMore = { value: false };

  const sourceItem = (s) => `<li class="source">
      <div class="name">${esc(s.name)}${s.enabled ? "" : ' <span class="faint">(spenta)</span>'}</div>
      <div class="url">${esc(s.url)}</div>
      <div class="acts"><button class="quiet" type="button" data-test="${s.id}">Prova</button><button class="danger" type="button" data-del="${s.id}">Togli</button></div>
      <p class="result" id="test-${s.id}" role="status"></p></li>`;

  const draw = () => {
    const status = [
      `<span>Sala-server ${esc(health.version)}</span>`,
      `<span><i class="dot${health.jellyfin === "ok" ? "" : " bad"}"></i>Jellyfin ${health.jellyfin === "ok" ? "raggiungibile" : "non raggiungibile"}</span>`,
      health.vpn === "off" ? "" : `<span><i class="dot${health.vpn === "ok" ? "" : " bad"}"></i>${health.vpn === "ok" ? "VPN collegata" : "VPN spenta: download in pausa"}</span>`,
    ].join("");
    main.innerHTML = `
      <div class="settings">
        <h1 class="page-title">Impostazioni</h1>
        <p class="status-line">${status}</p>

        <section aria-labelledby="h-lang"><h2 class="section-title" id="h-lang">Lingue</h2>
          <form id="f-lang">${languagesForm(prefs)}</form></section>

        <section aria-labelledby="h-q"><h2 class="section-title" id="h-q">Qualità e spazio</h2>
          <form id="f-q">${qualityForm(prefs)}
            <details class="more" ${openMore.value ? "open" : ""}><summary>Altre regole</summary><div>${advancedForm(prefs)}</div></details>
          </form></section>

        <section aria-labelledby="h-src"><h2 class="section-title" id="h-src">Fonti</h2>
          <p class="lead">Dove Sala cerca le copie. Le prova tutte e confronta quello che trova.</p>
          ${sources.length ? `<ul class="rows" style="border:0">${sources.map(sourceItem).join("")}</ul>` : '<p class="notice">Nessuna fonte: senza, Sala non trova copie.</p>'}
          <details class="more" ${sources.length ? "" : "open"}><summary>Aggiungi una fonte</summary><div>
            <form id="add-source">${sourceFields()}<p class="error" id="src-error" role="alert"></p><button type="submit">Aggiungi la fonte</button></form>
          </div></details></section>

        <section aria-labelledby="h-away"><h2 class="section-title" id="h-away">Da fuori casa</h2>
          <p class="lead">${{
            online: "Il collegamento è attivo. Abbina un iPad o un iPhone e l'app raggiunge casa anche da fuori, senza VPN.",
            starting: "Il collegamento si sta avviando. Ricarica la pagina tra poco.",
            failed: "Il collegamento non è partito: il motivo è nel registro di Sala-server.",
          }[health.bridge] || "Il collegamento è spento su questo server."}</p>
          ${health.bridge === "online" ? '<a class="button" href="/pair">Abbina un dispositivo</a>' : ""}</section>

        <section aria-labelledby="h-tmdb"><h2 class="section-title" id="h-tmdb">Catalogo TMDB</h2>
          <p class="lead">${tmdb.configured ? "La chiave è salvata. Scrivine una nuova solo se vuoi cambiarla." : "Manca la chiave: senza, la ricerca dei film non funziona."}</p>
          <form id="tmdb-form"><div class="field"><label for="tmdb">${tmdb.configured ? "Nuova chiave" : "Chiave"} TMDB</label><input id="tmdb" type="password" autocomplete="off" spellcheck="false"></div>
            <p class="error" id="tmdb-error" role="alert"></p><button type="submit">Salva la chiave</button></form>
          <p class="attribution">Dati dei film forniti da TMDB. Sala usa l'API di TMDB ma non è approvato né certificato da TMDB.</p></section>
      </div>
      <div class="savebar" id="savebar" hidden><span>Modifiche non salvate</span><button class="primary" type="button" id="save">Salva</button></div>`;
    bind();
  };

  const collect = () => readPrefs(main.querySelector("#f-q"), readPrefs(main.querySelector("#f-lang"), prefs));
  const checkDirty = () => {
    main.querySelector("#savebar").hidden = JSON.stringify(collect()) === saved;
  };

  const bind = () => {
    const lang = main.querySelector("#f-lang");
    bindLanguagePickers(lang, prefs, () => {
      Object.assign(prefs, collect());
      openMore.value = main.querySelector("#f-q details").open;
      const y = scrollY;
      draw();
      scrollTo(0, y);
      checkDirty();
    });
    lang.querySelector("#accept-original").addEventListener("change", (e) => (lang.querySelector("#original-box").hidden = !e.target.checked));
    lang.querySelector("#prefer-both").addEventListener("change", (e) => (lang.querySelector("#ask-both-box").hidden = !e.target.checked));
    main.querySelectorAll("#f-lang, #f-q").forEach((f) => {
      f.addEventListener("input", checkDirty);
      f.addEventListener("change", checkDirty);
      f.addEventListener("submit", (e) => e.preventDefault());
    });
    main.querySelector("#save").addEventListener("click", async (event) => {
      const button = event.currentTarget;
      button.disabled = true;
      try {
        const { _touched, ...body } = collect();
        prefs = await api("/settings/preferences", { method: "PUT", body });
        saved = JSON.stringify(prefs);
        state.trending = null;
        main.querySelector("#savebar").hidden = true;
        toast("Impostazioni salvate");
      } catch (error) {
        toast(error.message, true);
      }
      button.disabled = false;
    });
    main.querySelector("#add-source").addEventListener("submit", async (event) => {
      event.preventDefault();
      try {
        sources.push(await api("/sources", { method: "POST", body: readSource(event.target) }));
        Object.assign(prefs, collect());
        draw();
        toast("Fonte aggiunta: premi Prova per controllarla");
      } catch (error) {
        main.querySelector("#src-error").textContent = error.message;
      }
    });
    main.querySelectorAll("[data-test]").forEach((button) =>
      button.addEventListener("click", async () => {
        const out = main.querySelector(`#test-${button.dataset.test}`);
        out.textContent = "Provo…";
        out.className = "result faint";
        const result = await api(`/sources/${button.dataset.test}/test`, { method: "POST" }).catch((e) => ({ ok: false, message: e.message }));
        out.textContent = result.message;
        out.className = `result ${result.ok ? "dim" : "error"}`;
      }),
    );
    main.querySelectorAll("[data-del]").forEach((button) =>
      button.addEventListener("click", async () => {
        const source = sources.find((s) => String(s.id) === button.dataset.del);
        if (!confirm(`Togliere la fonte “${source?.name}”?`)) return;
        try {
          await api(`/sources/${button.dataset.del}`, { method: "DELETE" });
          sources = sources.filter((s) => String(s.id) !== button.dataset.del);
          Object.assign(prefs, collect());
          draw();
        } catch (error) {
          toast(error.message, true);
        }
      }),
    );
    main.querySelector("#tmdb-form").addEventListener("submit", async (event) => {
      event.preventDefault();
      const error = main.querySelector("#tmdb-error");
      try {
        tmdb = await api("/settings/tmdb", { method: "PUT", body: { apiKey: main.querySelector("#tmdb").value.trim() } });
        state.trending = null;
        Object.assign(prefs, collect());
        draw();
        toast("Chiave TMDB salvata");
      } catch (e) {
        error.textContent = e.message;
      }
    });
  };
  draw();
}

// ---------- router ----------

function currentRoute() {
  const parts = location.hash.replace(/^#\/?/, "").split("/");
  const [head, ...rest] = parts;
  if (head === "film" && rest[0]) return { name: "film", arg: rest[0] };
  if (head === "serie" && rest[0]) return { name: "series", arg: rest[0], season: rest[1] };
  if (head === "miei") return { name: "mine", arg: rest[0] === "scegli" ? rest[1] : "" };
  if (head === "impostazioni") return { name: "settings" };
  if (head === "cerca") return { name: "home", arg: decodeURIComponent(rest.join("/")) };
  return { name: "home", arg: "" };
}

async function render() {
  document.title = "Sala";
  if (!state.token) return loginScreen();
  try {
    if (!state.user) state.user = await api("/auth/me");
    if (!state.health) state.health = await api("/health");
  } catch (error) {
    if (state.token) $app.innerHTML = `<main class="door"><p class="wordmark">Sala</p><p class="notice bad">${esc(error.message)}</p><button type="button" onclick="location.reload()">Riprova</button></main>`;
    return;
  }
  connectEvents();
  if (state.health.setupNeeded) {
    if (state.user.isAdmin) return welcomeScreen(1);
    $app.innerHTML = `<main class="door"><p class="wordmark">Sala</p><h1 class="page-title">Quasi pronto</h1><p class="lead">Chi amministra Jellyfin deve ancora scegliere le lingue di Sala-server. Riprova tra un po'.</p><button type="button" data-signout>Esci</button></main>`;
    bindShell();
    return;
  }
  const route = currentRoute();
  scrollTo(0, 0);
  if (route.name === "film") return filmScreen(Number(route.arg));
  if (route.name === "series") return seriesScreen(Number(route.arg));
  if (route.name === "mine") return mineScreen(route.arg);
  if (route.name === "settings" && state.user.isAdmin) return settingsScreen();
  return homeScreen(route.arg);
}

window.addEventListener("hashchange", render);
render();
