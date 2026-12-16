/* Foto mostrate: comanda Capture One sul Mac (arrivano solo le foto che mostra lui); qui il filtro in più dell'iPad,
   unico per striscia, Review ed Esporta. Stelle ed etichette come in Capture One: valgono esatte e se ne può scegliere più d'una.
   Vale per la sessione in cui è stato scelto: aprendone un'altra si azzera.
   Anche: c1ThumbURL(id, lato) → indirizzo della miniatura, legato al file e non solo all'id. */
(function(){
  const KEYS = ["ratings", "tags", "exts", "days"], empty = () => ({ratings: [], tags: [], exts: [], days: []});
  let f = empty(), doc = "", hidden = 0, total = 0;
  // stelle ed etichette: con una scelta sola si accende il filtro vero di Capture One; con più d'una filtra solo l'iPad
  let linked = false, mineAt = -1e9, sendT = 0, macErr = "";
  const one = () => f.ratings.length + f.tags.length === 1 ? (f.ratings.length ? {kind: "ratings", v: f.ratings[0]} : {kind: "tags", v: f.tags[0]}) : null;
  function toMac(){
    mineAt = performance.now(); macErr = ""; clearTimeout(sendT);
    sendT = setTimeout(() => { mineAt = performance.now(); linked = !!one(); window.cmd && window.cmd("macFilter", one() || {}); }, 250);
  }
  const subs = [], tags = {}, vers = {};
  localStorage.removeItem("c1filter");      // formato vecchio: restava acceso da una sessione all'altra
  try { const s = JSON.parse(localStorage.getItem("c1filter2") || "{}"); doc = s.doc || ""; KEYS.forEach(k => { if (Array.isArray(s[k])) f[k] = s[k]; }); } catch(_){}
  linked = !!one();      // pagina riaperta: se sul Mac quel filtro non c'è più, si toglie anche qui
  const changed = () => { localStorage.setItem("c1filter2", JSON.stringify({doc, ...f})); subs.forEach(fn => fn()); };
  const api = window.C1Filter = {
    get f(){ return f; },
    get hidden(){ return hidden; },
    /** Messaggio "film" del bridge: prima di disegnare l'elenco. */
    onFilm(m){
      total = m.total || 0; hidden = Math.max(0, total - (m.list || []).length);
      for (const k in tags) delete tags[k];
      (m.list || []).forEach(x => tags[x.id] = x.k || "");
      if (m.doc && m.doc !== doc){ doc = m.doc; if (api.count()) f = empty(); changed(); }
      // filtro cambiato sul Mac (o da un altro iPad): ci si adegua. Subito dopo una scelta fatta qui si aspetta che arrivi di là
      if (performance.now() - mineAt > 4000 || JSON.stringify(m.mac || null) === JSON.stringify(one())){
        const same = m.mac && one() && m.mac.kind === one().kind && m.mac.v === one().v;
        if (m.mac ? !same : linked){ f.ratings = []; f.tags = []; if (m.mac) f[m.mac.kind] = [m.mac.v]; changed(); }
        linked = !!m.mac;
      }
    },
    onError(msg){ linked = false; macErr = msg; mineAt = -1e9; subs.forEach(fn => fn()); },
    pass: x => (!f.ratings.length || f.ratings.includes(x.rating || 0)) && (!f.tags.length || f.tags.includes(x.tag || 0))
      && (!f.exts.length || f.exts.includes(x.ext)) && (!f.days.length || f.days.includes(x.date)),
    count: () => KEYS.reduce((n, k) => n + f[k].length, 0),
    /** Un tocco fa come in Capture One: quella voce al posto delle altre stelle ed etichette (di nuovo: si spegne). Con `multi` si sommano. */
    multi: false,
    setMulti(on){ api.multi = on; if (!on && f.ratings.length + f.tags.length > 1) api.clear("stars"); else subs.forEach(fn => fn()); },
    toggle(k, v){ if (!api.multi && (k === "ratings" || k === "tags")){ const was = one(), off = was && was.kind === k && was.v === v; f.ratings = []; f.tags = []; if (!off) f[k] = [v]; changed(); return toMac(); }
      const a = f[k], i = a.indexOf(v); i < 0 ? a.push(v) : a.splice(i, 1); changed(); if (k === "ratings" || k === "tags") toMac(); },
    clear(k){ if (k === "stars"){ f.ratings = []; f.tags = []; } else if (k) f[k] = []; else { f = empty(); api.multi = false; } changed(); if (!k || ["stars", "ratings", "tags"].includes(k)) toMac(); },
    onChange(fn){ subs.push(fn); },
    /** Scritta sul filtro del Mac, vuota se non ne nasconde nessuna. */
    macNote: () => macErr ? "Filtro solo sull'iPad: " + macErr : f.ratings.length + f.tags.length > 1 ? "Con più scelte insieme filtra solo l'iPad" : hidden && linked ? "Filtro acceso anche in Capture One" : hidden ? `Filtro di Capture One: ${hidden === 1 ? "1 foto nascosta" : hidden + " foto nascoste"} sul Mac` : "",
    emptyNote: n => hidden && !n ? "Il filtro di Capture One sul Mac nasconde tutte le foto" : n ? "Nessuna foto con questi filtri" : "Nessuna foto",
  };
  window.c1ThumbURL = (id, s) => `/thumb/${encodeURIComponent(id)}?c=2${s ? "&s=" + s : ""}${tags[id] ? "&k=" + tags[id] : ""}${vers[id + tags[id]] ? "&v=" + vers[id + tags[id]] : ""}`;
  // miniatura rifatta dal bridge: anche chi la ridisegna più tardi deve chiedere quella nuova
  window.c1ThumbRefresh = id => {
    vers[id + tags[id]] = Date.now();
    const p = "/thumb/" + encodeURIComponent(id) + "?";
    document.querySelectorAll("img").forEach(i => { const u = i.getAttribute("src") || ""; if (!u.startsWith(p)) return;
      const s = /[?&]s=(\d+)/.exec(u); i.src = c1ThumbURL(id, s ? s[1] : 0); });
  };
})();
