/* Browser delle foto per l'Esporta: filtri, selezione multipla, uguale in Console, Cursori e Wheels.
   Le pagine chiamate:  ExpBrowser.mount(elemento)   ExpBrowser.setFilm(lista)   ExpBrowser.setCurrent(id)
                        ExpBrowser.ids()  → foto scelte (nell'ordine di Capture One)   ExpBrowser.onChange = fn  */
(function(){
  const css = `
  .xb{display:flex;flex-direction:column;gap:8px;min-height:0;height:100%}
  .xb-bar{display:flex;flex-wrap:wrap;align-items:center;gap:6px}
  .xb-bar .grow{flex:1}
  .xb input[type=search]{flex:1 1 140px;min-width:0;height:34px;border-radius:9px;border:1px solid rgba(255,255,255,.12);background:rgba(255,255,255,.06);color:inherit;padding:0 10px;font:inherit;font-size:14px}
  .xb-chip{height:28px;padding:0 9px;border-radius:999px;border:1px solid rgba(255,255,255,.12);background:rgba(255,255,255,.06);color:inherit;font:inherit;font-size:12.5px;white-space:nowrap}
  .xb-chip.on{background:#f2a33a;border-color:#f2a33a;color:#111;font-weight:600}
  .xb-dot{width:18px;height:18px;border-radius:50%;border:2px solid transparent;padding:0}
  .xb-dot.on{border-color:#fff;box-shadow:0 0 0 2px #000 inset}
  .xb-dot.none{background:repeating-linear-gradient(45deg,#555 0 3px,#333 3px 6px)}
  .xb-info{font-size:12.5px;color:rgba(255,255,255,.55)}
  .xb-grid{flex:1;min-height:180px;overflow-y:auto;-webkit-overflow-scrolling:touch;touch-action:pan-y;display:grid;grid-template-columns:repeat(auto-fill,minmax(104px,1fr));grid-auto-rows:116px;gap:8px;align-content:start;padding:2px}
  .xb-it{position:relative;border-radius:10px;overflow:hidden;background:#000;border:2px solid transparent;padding:0;min-width:0;min-height:0}
  .xb-it img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;display:block;pointer-events:none}
  .xb-it.sel{border-color:#f2a33a}
  .xb-it.cur{box-shadow:0 0 0 2px #fff,0 0 14px rgba(255,255,255,.35)}
  .xb-it .ck{position:absolute;right:5px;top:5px;width:22px;height:22px;border-radius:50%;border:2px solid #fff;background:rgba(0,0,0,.35)}
  .xb-it.sel .ck{background:#f2a33a;border-color:#f2a33a}
  .xb-it.sel .ck::after{content:"";position:absolute;left:6px;top:2px;width:5px;height:10px;border:solid #111;border-width:0 2px 2px 0;transform:rotate(45deg)}
  .xb-it .nm{position:absolute;left:0;right:0;bottom:0;padding:10px 5px 3px;font-size:10.5px;color:#fff;background:linear-gradient(transparent,rgba(0,0,0,.75));white-space:nowrap;overflow:hidden;text-overflow:ellipsis;text-align:left}
  .xb-it .nm b{color:#f2c94c;font-weight:400;margin-left:4px}
  .xb-sz{display:flex;gap:4px;margin-left:auto}
  .xb-empty{grid-column:1/-1;text-align:center;color:rgba(255,255,255,.45);padding:30px 0;font-size:14px}`;
  const st = document.createElement("style"); st.textContent = css; document.head.appendChild(st);
  const TAGC = ["", "#e5484d", "#f2994a", "#f2d94e", "#46b65b", "#3b82f6", "#e86fb5", "#9b6cf0"];
  const esc = s => String(s ?? "").replace(/[&<>"]/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
  let film = [], cur = null, root = null;
  const sel = new Set();
  let size = +(localStorage.getItem("c1xbSize") || 110);       // dimensione delle miniature: S / M / L, come nel Review
  const f = {q: ""}, F = window.C1Filter;      // stelle, etichette e formato: filtro unico dell'iPad (filter.js)
  const pass = x => (!f.q || (x.name || "").toLowerCase().includes(f.q)) && F.pass(x);
  const shown = () => film.filter(pass);
  function changed(){ api.onChange && api.onChange(api.ids()); }
  function info(){
    if (!root) return;
    const n = shown().length;
    root.querySelector(".xb-info").textContent = sel.size ? `${sel.size} foto scelte` + (n < film.length ? ` · ${n} di ${film.length} mostrate` : "") : "Tocca le foto da esportare (nessuna: la foto corrente)";
    if (F.macNote()) root.querySelector(".xb-info").textContent += " · " + F.macNote();
  }
  function renderBar(){
    const exts = [...new Set(film.map(x => x.ext).filter(Boolean))].sort();
    root.querySelector(".xb-filt").innerHTML =
      `<button class="xb-chip${F.f.ratings.length + F.f.tags.length ? "" : " on"}" data-xr="all">Tutte</button>` + [0,1,2,3,4,5].map(r => `<button class="xb-chip${F.f.ratings.includes(r) ? " on" : ""}" data-xr="${r}" title="${r ? "Con " + r + " stelle" : "Senza stelle"}">${r}★</button>`).join("")
      + `<span style="width:6px"></span>` + [0,1,2,3,4,5,6,7].map(t => `<button class="xb-dot${t ? "" : " none"}${F.f.tags.includes(t) ? " on" : ""}" data-xt="${t}" style="${t ? "background:" + TAGC[t] : ""}" title="${t ? "" : "Senza etichetta"}"></button>`).join("")
      + (exts.length > 1 ? `<span style="width:6px"></span>` + exts.map(e => `<button class="xb-chip${F.f.exts.includes(e) ? " on" : ""}" data-xe="${esc(e)}">${esc(e)}</button>`).join("") : "")
      + `<button class="xb-chip${F.multi ? " on" : ""}" data-xm title="Somma più stelle ed etichette (filtra solo l'iPad)">Più scelte</button>`
      + (F.count() || F.hidden ? `<button class="xb-chip" data-xf>Azzera filtri</button>` : "");
  }
  function renderGrid(){
    if (!root) return;
    const list = shown(), g = root.querySelector(".xb-grid"), y = g.scrollTop;
    g.style.gridTemplateColumns = `repeat(auto-fill,minmax(${size}px,1fr))`;
    g.style.gridAutoRows = Math.round(size * 1.08) + "px";
    root.querySelectorAll("[data-xsz]").forEach(b => b.classList.toggle("on", +b.dataset.xsz === size));
    g.innerHTML = list.length ? list.map(x => `<button class="xb-it${sel.has(x.id) ? " sel" : ""}${x.id === cur ? " cur" : ""}" data-xid="${esc(x.id)}">
      <img loading="lazy" src="${c1ThumbURL(x.id, size > 200 ? 640 : 0)}" alt=""><i class="ck"></i><span class="nm">${esc(x.name)}${x.rating ? `<b>${"★".repeat(x.rating)}</b>` : ""}</span></button>`).join("")
      : `<div class="xb-empty">${F.emptyNote(film.length)}</div>`;
    g.scrollTop = y; info();
  }
  function render(){ if (!root) return; renderBar(); renderGrid(); }
  const api = {
    mount(el){
      if (!el) return; root = el;
      el.innerHTML = `<div class="xb"><div class="xb-bar"><input type="search" placeholder="Cerca per nome…" value="${esc(f.q)}" autocomplete="off" autocorrect="off" spellcheck="false">
          <button class="xb-chip" data-xall title="Sceglie tutte le foto mostrate">Tutte</button><button class="xb-chip" data-xnone>Nessuna</button>
          <span class="xb-sz"><button class="xb-chip" data-xsz="110" title="Miniature piccole">S</button><button class="xb-chip" data-xsz="160" title="Miniature medie">M</button><button class="xb-chip" data-xsz="240" title="Miniature grandi">L</button></span></div>
        <div class="xb-bar xb-filt"></div><div class="xb-info"></div><div class="xb-grid"></div></div>`;
      el.querySelector("input").addEventListener("input", e => { f.q = e.target.value.trim().toLowerCase(); renderGrid(); });
      el.addEventListener("click", e => {
        const it = e.target.closest("[data-xid]");
        if (it){ const id = it.dataset.xid; sel.has(id) ? sel.delete(id) : sel.add(id); it.classList.toggle("sel"); info(); changed(); return; }
        const b = e.target.closest("button"); if (!b) return;
        if (b.dataset.xr != null) return b.dataset.xr === "all" ? F.clear("stars") : F.toggle("ratings", +b.dataset.xr);
        else if (b.dataset.xt != null) return F.toggle("tags", +b.dataset.xt);
        else if (b.dataset.xe != null) return F.toggle("exts", b.dataset.xe);
        else if (b.hasAttribute("data-xm")) return F.setMulti(!F.multi);
        else if (b.hasAttribute("data-xf")) return F.clear();
        else if (b.hasAttribute("data-xall")){ shown().forEach(x => sel.add(x.id)); changed(); }
        else if (b.hasAttribute("data-xnone")){ sel.clear(); changed(); }
        else if (b.dataset.xsz != null){ size = +b.dataset.xsz; localStorage.setItem("c1xbSize", size); }
        else return;
        render();
      });
      render(); changed();
    },
    setFilm(list){
      film = list || [];
      const ids = new Set(film.map(x => x.id)); [...sel].forEach(id => { if (!ids.has(id)) sel.delete(id); });
      if (root && root.isConnected) render(); else root = null;
    },
    setCurrent(id){ if (id === cur) return; cur = id; if (root && root.isConnected) root.querySelectorAll(".xb-it").forEach(b => b.classList.toggle("cur", b.dataset.xid === cur)); },
    ids(){ return film.filter(x => sel.has(x.id)).map(x => x.id); },
    onChange: null,
  };
  F.onChange(() => { if (root && root.isConnected) render(); });
  window.ExpBrowser = api;
})();
