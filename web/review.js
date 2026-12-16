/* Pagina Review: tutte le foto della sessione, filtri, stelle ed etichette colore (su una o più foto).
   Uguale in Console, Cursori e Wheels.  Review.mount(el)  Review.setFilm(lista)  Review.setCurrent(id) */
(function(){
  const css = `
  .rv{display:flex;flex-direction:column;gap:8px;height:100%;min-height:0}
  .rv-bar{display:flex;flex-wrap:wrap;align-items:center;gap:6px}
  .rv input[type=search]{flex:1 1 150px;min-width:0;height:34px;border-radius:9px;border:1px solid rgba(255,255,255,.12);background:rgba(255,255,255,.06);color:inherit;padding:0 10px;font:inherit;font-size:14px}
  .rv-chip{height:32px;padding:0 11px;border-radius:999px;border:1px solid rgba(255,255,255,.12);background:rgba(255,255,255,.06);color:inherit;font:inherit;font-size:12.5px;white-space:nowrap}
  .rv-chip.on{background:#f2a33a;border-color:#f2a33a;color:#111;font-weight:600}
  .rv-dot{width:22px;height:22px;border-radius:50%;border:2px solid transparent;padding:0;flex:none}
  .rv-dot.on{border-color:#fff;box-shadow:0 0 0 2px #000 inset}
  .rv-dot.none{background:repeating-linear-gradient(45deg,#555 0 3px,#333 3px 6px)}
  .rv-sp{flex:1}
  .rv-info{font-size:12.5px;color:rgba(255,255,255,.55)}
  .rv-grid{flex:1;min-height:200px;overflow-y:auto;-webkit-overflow-scrolling:touch;touch-action:pan-y;display:grid;gap:8px;align-content:start;padding:2px}
  .rv-it{position:relative;border-radius:10px;overflow:hidden;background:#000;border:2px solid transparent;padding:0}
  .rv-it{min-width:0;min-height:0}
  .rv-it img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;display:block;pointer-events:none}
  .rv-it.cur{border-color:#fff}
  .rv-it.sel{border-color:#f2a33a}
  .rv-it .ck{position:absolute;right:5px;top:5px;width:22px;height:22px;border-radius:50%;border:2px solid #fff;background:rgba(0,0,0,.35);display:none}
  .rv.selmode .rv-it .ck{display:block}
  .rv-it.sel .ck{background:#f2a33a;border-color:#f2a33a}
  .rv-it.sel .ck::after{content:"";position:absolute;left:6px;top:2px;width:5px;height:10px;border:solid #111;border-width:0 2px 2px 0;transform:rotate(45deg)}
  .rv-it .ft{position:absolute;left:0;right:0;bottom:0;display:flex;align-items:center;gap:4px;padding:12px 6px 4px;font-size:10.5px;color:#fff;background:linear-gradient(transparent,rgba(0,0,0,.8));text-align:left}
  .rv-it .ft span{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  .rv-it .ft b{color:#f2c94c;font-weight:400;letter-spacing:-1px}
  .rv-it .ft i{width:10px;height:10px;border-radius:50%;flex:none}
  .rv-it .zm{position:absolute;left:5px;top:5px;width:28px;height:28px;border-radius:8px;background:rgba(0,0,0,.5);color:#fff;display:grid;place-items:center;font-size:15px}
  .rv-act{display:flex;flex-wrap:wrap;align-items:center;gap:6px;padding:8px 10px;border-radius:12px;background:rgba(255,255,255,.05)}
  .rv-act .who{font-size:12.5px;color:rgba(255,255,255,.65);margin-right:4px;white-space:nowrap}
  .rv-star{width:34px;height:34px;border-radius:8px;font-size:20px;color:#666;padding:0;background:none;border:0}
  .rv-star.on{color:#f2c94c}
  .rv-act .rv-dot{width:26px;height:26px}
  .rv-empty{grid-column:1/-1;text-align:center;color:rgba(255,255,255,.45);padding:30px 0;font-size:14px}
  .rv-big{position:fixed;inset:0;z-index:400;background:#000;display:flex;flex-direction:column;align-items:stretch;gap:8px;padding:12px 12px max(12px, env(safe-area-inset-bottom));touch-action:none;-webkit-user-select:none;user-select:none}
  .rv-big .stage{flex:1;min-height:0;position:relative;overflow:hidden}
  .rv-big .stage img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;transition:transform .22s ease;pointer-events:none}
  .rv-big .count{color:rgba(255,255,255,.55);font-size:12.5px}
  .rv-big .nav{position:absolute;top:50%;transform:translateY(-50%);width:46px;height:74px;border-radius:12px;background:rgba(255,255,255,.08);color:#fff;font-size:30px;border:0;z-index:2}
  .rv-big .nav.l{left:4px}.rv-big .nav.r{right:4px}
  .rv-big .bar{display:flex;align-items:center;gap:8px;flex-wrap:wrap;justify-content:center}
  .rv-big .nm{color:#fff;font-size:14px}`;
  const st = document.createElement("style"); st.textContent = css; document.head.appendChild(st);
  const TAGC = ["", "#e5484d", "#f2994a", "#f2d94e", "#46b65b", "#3b82f6", "#e86fb5", "#9b6cf0"];
  const esc = s => String(s ?? "").replace(/[&<>"]/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
  const send = (c, o) => window.cmd && window.cmd(c, o);
  let film = [], cur = null, root = null, selMode = false, big = null;
  const sel = new Set();
  const f = {q: ""}, F = window.C1Filter;      // stelle ed etichette: filtro unico dell'iPad (filter.js)
  let size = +(localStorage.getItem("c1rvSize") || 150);
  const pass = x => (!f.q || (x.name || "").toLowerCase().includes(f.q)) && F.pass(x);
  const shown = () => film.filter(pass);
  const byId = id => film.find(x => x.id === id);
  // a chi vanno stelle ed etichette: le foto scelte, altrimenti la foto aperta
  const targets = () => sel.size ? [...sel] : cur ? [cur] : [];
  function rate(v){
    const t = targets(); if (!t.length) return;
    if (t.length === 1 && t[0] === cur && !sel.size) send("rating", {v}); else send("rateIds", {v, ids: t});
    t.forEach(id => { const x = byId(id); if (x) x.rating = v; }); render(); bigSync();
  }
  function tag(v){
    const t = targets(); if (!t.length) return;
    if (t.length === 1 && t[0] === cur && !sel.size) send("tag", {v}); else send("tagIds", {v, ids: t});
    t.forEach(id => { const x = byId(id); if (x) x.tag = v; }); render(); bigSync();
  }
  function actHTML(){
    const t = targets(), one = t.length === 1 ? byId(t[0]) : null;
    const r = one ? one.rating || 0 : -1, tg = one ? one.tag || 0 : -1;
    return `<span class="who">${sel.size ? `${sel.size} foto scelte` : one ? esc(one.name) : "Nessuna foto"}</span>`
      + [1,2,3,4,5].map(v => `<button class="rv-star${v <= r ? " on" : ""}" data-rr="${v}">★</button>`).join("")
      + `<button class="rv-chip" data-rr="0">0</button><span style="width:8px"></span>`
      + [1,2,3,4,5,6,7].map(v => `<button class="rv-dot${v === tg ? " on" : ""}" data-rt="${v}" style="background:${TAGC[v]}"></button>`).join("")
      + `<button class="rv-dot none${tg === 0 ? " on" : ""}" data-rt="0" title="Nessuna etichetta"></button>`;
  }
  function renderBar(){
    root.querySelector(".rv-filt").innerHTML =
      `<button class="rv-chip${F.f.ratings.length + F.f.tags.length ? "" : " on"}" data-fr="all">Tutte</button>` + [0,1,2,3,4,5].map(r => `<button class="rv-chip${F.f.ratings.includes(r) ? " on" : ""}" data-fr="${r}" title="${r ? "Con " + r + " stelle" : "Senza stelle"}">${r ? "★".repeat(r) : "0★"}</button>`).join("")
      + `<span style="width:6px"></span>` + [1,2,3,4,5,6,7,0].map(t => `<button class="rv-dot${t ? "" : " none"}${F.f.tags.includes(t) ? " on" : ""}" data-ft="${t}" style="${t ? "background:" + TAGC[t] : ""}"></button>`).join("")
      + `<button class="rv-chip${F.multi ? " on" : ""}" data-fm title="Somma più stelle ed etichette (filtra solo l'iPad)">Più scelte</button>`
      + (F.count() || F.hidden ? `<button class="rv-chip" data-fx>Azzera filtri</button>` : "");
    root.querySelector("[data-selmode]").classList.toggle("on", selMode);
    root.querySelector("[data-selmode]").textContent = selMode ? "Fine selezione" : "Seleziona";
    root.querySelectorAll("[data-sz]").forEach(b => b.classList.toggle("on", +b.dataset.sz === size));
  }
  function renderGrid(){
    const list = shown(), g = root.querySelector(".rv-grid"), y = g.scrollTop;
    g.style.gridTemplateColumns = `repeat(auto-fill,minmax(${size}px,1fr))`;
    g.style.gridAutoRows = Math.round(size * 1.1) + "px";   // altezza fissa delle righe: niente sovrapposizioni con le miniature grandi
    g.innerHTML = list.length ? list.map(x => `<button class="rv-it${sel.has(x.id) ? " sel" : ""}${x.id === cur ? " cur" : ""}" data-rid="${esc(x.id)}">
      <img loading="lazy" src="${c1ThumbURL(x.id, size > 200 ? 640 : 0)}" alt=""><i class="ck"></i>
      <span class="ft"><span>${esc(x.name)}</span>${x.rating ? `<b>${"★".repeat(x.rating)}</b>` : ""}${x.tag ? `<i style="background:${TAGC[x.tag]}"></i>` : ""}</span></button>`).join("")
      : `<div class="rv-empty">${F.emptyNote(film.length)}</div>`;
    g.scrollTop = y;
    root.querySelector(".rv-info").textContent = `${list.length} di ${film.length} foto` + (sel.size ? ` · ${sel.size} scelte` : "") + (F.macNote() ? " · " + F.macNote() : "");
    root.querySelector(".rv-act").innerHTML = actHTML();
  }
  function render(){ if (!root || !root.isConnected) return; root.querySelector(".rv").classList.toggle("selmode", selMode); renderBar(); renderGrid(); }
  // foto grande, a tutto schermo: frecce per scorrere, stelle ed etichette sotto
  function openBig(id){
    big = id; let ov = document.querySelector(".rv-big");
    if (!ov){ ov = document.createElement("div"); ov.className = "rv-big"; document.body.appendChild(ov);
      ov.addEventListener("click", e => {
        const b = e.target.closest("button");
        if (!b){ if (e.target === ov) closeBig(); return; }
        if (b.dataset.bx != null) return closeBig();
        if (b.dataset.bn != null){ step(+b.dataset.bn); return; }
        if (b.dataset.rr != null){ const v = +b.dataset.rr; send("rateIds", {v, ids: [big]}); const x = byId(big); if (x) x.rating = v; render(); bigSync(); }
        if (b.dataset.rt != null){ const v = +b.dataset.rt; send("tagIds", {v, ids: [big]}); const x = byId(big); if (x) x.tag = v; render(); bigSync(); }
      }); }
    send("selectVariant", {s: id}); cur = id; bigSync(true);
    // scorrimento orizzontale col dito
    let sx = null, sy = 0, moved = 0;
    ov.onpointerdown = e => { if (e.target.closest("button")) return; sx = e.clientX; sy = e.clientY; moved = 0; };
    ov.onpointermove = e => { if (sx == null) return; moved = e.clientX - sx; const im = ov.querySelector(".stage img"); if (im) im.style.transition = "none", im.style.transform = `translateX(${moved}px)`; };
    ov.onpointerup = ov.onpointercancel = e => { if (sx == null) return; const dx = e.clientX - sx, dy = e.clientY - sy; sx = null;
      const im = ov.querySelector(".stage img"); if (im){ im.style.transition = ""; im.style.transform = ""; }
      if (Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)) step(dx < 0 ? 1 : -1);
      else if (dy > 110 && Math.abs(dy) > Math.abs(dx)) closeBig(); };
  }
  function step(d){
    const l = shown(), i = l.findIndex(x => x.id === big), n = l[i + d]; if (!n) return;
    big = n.id; cur = n.id; send("selectVariant", {s: n.id}); bigSync(true);
  }
  addEventListener("keydown", e => { if (!big) return; if (e.key === "ArrowRight") step(1); else if (e.key === "ArrowLeft") step(-1); else if (e.key === "Escape") closeBig(); });
  const bigURL = id => c1ThumbURL(id, 1600);
  function bigSync(full){
    const ov = document.querySelector(".rv-big"); if (!ov || !big) return;
    const x = byId(big) || {}, r = x.rating || 0, tg = x.tag || 0, l = shown(), i = l.findIndex(y => y.id === big);
    // foto vicine già pronte, così lo scorrimento è immediato
    [l[i - 1], l[i + 1]].forEach(y => { if (y) (new Image()).src = bigURL(y.id); });
    if (!full && ov.querySelector(".stage")){ ov.querySelector(".rv-bot").innerHTML = botHTML(r, tg); return; }
    ov.innerHTML = `<div class="bar"><span class="nm">${esc(x.name)}</span><span class="count">${i + 1} di ${l.length}</span><span class="rv-sp"></span><button class="rv-chip" data-bx>Chiudi</button></div>
      <div class="stage"><img src="${bigURL(big)}" alt="">${i > 0 ? `<button class="nav l" data-bn="-1">‹</button>` : ""}${i < l.length - 1 ? `<button class="nav r" data-bn="1">›</button>` : ""}</div>
      <div class="bar rv-bot">${botHTML(r, tg)}</div>`;
  }
  function botHTML(r, tg){
    return `${[1,2,3,4,5].map(v => `<button class="rv-star${v <= r ? " on" : ""}" data-rr="${v}">★</button>`).join("")}<button class="rv-chip" data-rr="0">0</button><span style="width:10px"></span>
      ${[1,2,3,4,5,6,7].map(v => `<button class="rv-dot${v === tg ? " on" : ""}" data-rt="${v}" style="background:${TAGC[v]};width:28px;height:28px"></button>`).join("")}<button class="rv-dot none${tg === 0 ? " on" : ""}" data-rt="0" style="width:28px;height:28px"></button>`;
  }
  function closeBig(){ big = null; document.querySelector(".rv-big")?.remove(); renderGrid(); }
  const api = {
    mount(el){
      if (!el) return; root = el;
      el.innerHTML = `<div class="rv"><div class="rv-bar"><input type="search" placeholder="Cerca per nome…" value="${esc(f.q)}" autocomplete="off" autocorrect="off" spellcheck="false">
          <button class="rv-chip" data-selmode>Seleziona</button><button class="rv-chip" data-xall>Tutte</button><button class="rv-chip" data-xnone>Nessuna</button>
          <span class="rv-sp"></span><button class="rv-chip" data-sz="110">S</button><button class="rv-chip" data-sz="150">M</button><button class="rv-chip" data-sz="230">L</button></div>
        <div class="rv-bar rv-filt"></div><div class="rv-act"></div><div class="rv-info"></div><div class="rv-grid"></div></div>`;
      el.querySelector("input").addEventListener("input", e => { f.q = e.target.value.trim().toLowerCase(); renderGrid(); });
      el.addEventListener("click", e => {
        const bg = e.target.closest("[data-big]"); if (bg){ e.stopPropagation(); openBig(bg.dataset.big); return; }
        const it = e.target.closest("[data-rid]");
        if (it){ const id = it.dataset.rid;
          if (selMode){ sel.has(id) ? sel.delete(id) : sel.add(id); renderGrid(); }
          else openBig(id);
          return; }
        const b = e.target.closest("button"); if (!b) return;
        if (b.dataset.rr != null) return rate(+b.dataset.rr);
        if (b.dataset.rt != null) return tag(+b.dataset.rt);
        if (b.dataset.fr != null) return b.dataset.fr === "all" ? F.clear("stars") : F.toggle("ratings", +b.dataset.fr);
        else if (b.dataset.ft != null) return F.toggle("tags", +b.dataset.ft);
        else if (b.hasAttribute("data-fm")) return F.setMulti(!F.multi);
        else if (b.hasAttribute("data-fx")) return F.clear();
        else if (b.dataset.sz != null){ size = +b.dataset.sz; localStorage.setItem("c1rvSize", size); }
        else if (b.hasAttribute("data-selmode")){ selMode = !selMode; if (!selMode) sel.clear(); }
        else if (b.hasAttribute("data-xall")){ selMode = true; shown().forEach(x => sel.add(x.id)); }
        else if (b.hasAttribute("data-xnone")) sel.clear();
        else return;
        render();
      });
      render();
    },
    setFilm(list){ film = (list || []).map(x => ({...x})); const ids = new Set(film.map(x => x.id)); [...sel].forEach(id => { if (!ids.has(id)) sel.delete(id); }); render(); bigSync(); },
    setCurrent(id){ if (id === cur) return; cur = id; if (root && root.isConnected){ root.querySelectorAll(".rv-it").forEach(b => b.classList.toggle("cur", b.dataset.rid === cur)); if (!sel.size) root.querySelector(".rv-act").innerHTML = actHTML(); } },
  };
  F.onChange(() => { render(); bigSync(); });
  window.Review = api;
})();
