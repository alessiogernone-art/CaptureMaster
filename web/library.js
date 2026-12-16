/* Libreria della Console: cataloghi e sessioni del Mac, da aprire in Capture One.
   Stessi dati della Libreria di Cursori e Wheels (comando "libraryList" / "libraryOpen" del bridge),
   ma autonoma: stile e struttura sono qui dentro.
   Uso: Library.init({send, toast}); Library.open(); Library.onMsg(m) per ogni messaggio del bridge. */
(function(){
  const css = `
#lb{position:fixed;inset:0;z-index:300;background:#111113;color:#ececef;display:none;flex-direction:column;font:inherit}
#lb.on{display:flex}
#lb .lb-head{display:flex;align-items:center;gap:10px;padding:calc(env(safe-area-inset-top) + 10px) 14px 10px;border-bottom:1px solid rgba(255,255,255,.08);flex:none}
#lb .lb-head h2{margin:0;font-size:19px;font-weight:700;flex:1}
#lb .lb-btn{height:40px;min-width:40px;padding:0 12px;border-radius:12px;background:rgba(255,255,255,.08);color:inherit;border:0;font:inherit;font-size:15px;display:inline-flex;align-items:center;justify-content:center;gap:6px}
#lb .lb-btn svg{width:20px;height:20px}
#lb .lb-search{display:flex;align-items:center;gap:8px;background:rgba(255,255,255,.08);border-radius:12px;padding:0 12px;height:40px;width:min(340px,40vw)}
#lb .lb-search input{flex:1;min-width:0;background:none;border:0;outline:0;color:inherit;font:inherit;font-size:15px}
#lb .lb-search svg{width:16px;height:16px;opacity:.6}
#lb .lb-filters{display:flex;gap:8px;align-items:center;padding:12px 16px 4px;flex:none;flex-wrap:wrap}
#lb .lb-chip{height:34px;padding:0 14px;border-radius:17px;background:rgba(255,255,255,.08);color:inherit;border:0;font:inherit;font-size:14px}
#lb .lb-chip.on{background:#ececef;color:#111}
#lb .lb-filters small{margin-left:auto;opacity:.55;font-size:13px}
#lb .lb-list{flex:1;overflow-y:auto;padding:8px 16px calc(env(safe-area-inset-bottom) + 30px);-webkit-overflow-scrolling:touch}
#lb .lb-sec{margin:16px 2px 8px;font-size:12px;letter-spacing:.4px;text-transform:uppercase;opacity:.55;font-weight:600}
#lb .lb-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(250px,1fr));gap:10px}
#lb .lb-card{display:flex;gap:12px;align-items:center;padding:12px;border-radius:14px;background:#1d1d20;border:1px solid rgba(255,255,255,.07);text-align:left;color:inherit;font:inherit;min-width:0}
#lb .lb-card:active{background:#26262a}
#lb .lb-card.off{opacity:.45}
#lb .lb-card.cur{border-color:rgba(255,159,10,.7)}
#lb .lb-ic{width:44px;height:44px;border-radius:11px;display:grid;place-items:center;flex:none}
#lb .lb-ic svg{width:23px;height:23px;color:#fff}
#lb .catalog .lb-ic{background:linear-gradient(135deg,#3d8bff,#2554b8)}
#lb .session .lb-ic{background:linear-gradient(135deg,#ffb340,#d9700b)}
#lb .lb-card div{min-width:0}
#lb .lb-card b{display:block;font-size:15px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#lb .lb-card small{display:block;font-size:12.5px;opacity:.6;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#lb .lb-badge{font-size:11px;font-weight:600;color:#ff9f0a;margin-left:6px}
#lb .lb-empty{padding:60px 20px;text-align:center;opacity:.6;font-size:15px}
#lb .lb-note{display:flex;gap:12px;align-items:center;padding:12px 14px;margin:6px 0 4px;border-radius:14px;background:rgba(255,159,10,.12);font-size:14px}
#lb .lb-note span{flex:1}
#lb .lb-confirm{position:absolute;inset:0;background:rgba(0,0,0,.55);display:none;place-items:center;z-index:2}
#lb .lb-confirm.on{display:grid}
#lb .lb-box{width:min(420px,88vw);background:#222226;border-radius:18px;padding:20px}
#lb .lb-box h3{margin:0 0 8px;font-size:17px}
#lb .lb-box p{margin:0 0 18px;font-size:14px;opacity:.75;line-height:1.45}
#lb .lb-box .lb-row{display:flex;gap:10px;justify-content:flex-end}
#lb .lb-box .lb-yes{background:#ff9f0a;color:#111;font-weight:600}`;
  const IC = {
    catalog: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="18" height="16" rx="2"/><path d="M3 9h18M8 4v5"/></svg>',
    session: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>'
  };
  let LIB = null, kind = "all", scope = "recent", pending = null, opt = {}, c1 = true;
  const esc = s => String(s || "").replace(/[&<>"]/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
  const ago = iso => { if (!iso) return ""; const d = (Date.now() - new Date(iso)) / 864e5;
    return d < 1 ? "oggi" : d < 2 ? "ieri" : d < 30 ? Math.floor(d) + " giorni fa" : new Date(iso).toLocaleDateString("it-IT", {day:"numeric", month:"short", year:"numeric"}); };
  const isCur = it => LIB && LIB.current && LIB.current.name === it.name && (LIB.current.kind === "catalog") === (it.kind === "catalog");
  let root;

  function build(){
    if (root) return;
    const st = document.createElement("style"); st.textContent = css; document.head.appendChild(st);
    root = document.createElement("div"); root.id = "lb";
    root.innerHTML = `
      <div class="lb-head">
        <button class="lb-btn" data-lb="close" title="Chiudi"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M15 5l-7 7 7 7"/></svg></button>
        <h2>Libreria</h2>
        <label class="lb-search"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><circle cx="11" cy="11" r="7"/><path d="M20 20l-4-4"/></svg><input placeholder="Cerca cataloghi e sessioni"></label>
        <button class="lb-btn" data-lb="new" title="Nuova sessione"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg></button>
        <button class="lb-btn" data-lb="reload" title="Aggiorna"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M20 11a8 8 0 0 0-14.6-4.5M4 13a8 8 0 0 0 14.6 4.5"/><path d="M4 4v4h4M20 20v-4h-4"/></svg></button>
      </div>
      <div class="lb-filters"></div>
      <div class="lb-list"><div class="lb-empty">Cerco cataloghi e sessioni sul Mac…</div></div>
      <div class="lb-confirm"><div class="lb-box"><h3></h3><p></p><div class="lb-row"><button class="lb-btn" data-lb="no">Annulla</button><button class="lb-btn lb-yes" data-lb="yes">Apri</button></div></div></div>`;
    document.body.appendChild(root);
    root.querySelector("input").oninput = () => LIB && render();
    root.addEventListener("click", onClick);
  }

  function request(){
    root.querySelector(".lb-list").innerHTML = `<div class="lb-empty">Cerco cataloghi e sessioni sul Mac…</div>`;
    if (!opt.send || opt.send({t:"cmd", c:"libraryList"}) === false)
      root.querySelector(".lb-list").innerHTML = `<div class="lb-empty">Non collegato al Mac</div>`;
  }

  function render(){
    const items = LIB.items || [], q = root.querySelector("input").value.trim().toLowerCase();
    let list = items.filter(i => (kind === "all" || i.kind === kind) && (!q || i.name.toLowerCase().includes(q) || i.path.toLowerCase().includes(q)));
    if (scope === "recent" && !q) list = list.filter(i => i.date).slice(0, 16);
    const chip = (k, v, label, on) => `<button class="lb-chip${on ? " on" : ""}" data-${k}="${v}">${label}</button>`;
    root.querySelector(".lb-filters").innerHTML =
      chip("scope", "recent", "Recenti", scope === "recent") + chip("scope", "all", "Tutti", scope === "all") + `<span style="width:10px"></span>`
      + chip("kind", "all", "Cataloghi e sessioni", kind === "all") + chip("kind", "session", "Sessioni", kind === "session") + chip("kind", "catalog", "Cataloghi", kind === "catalog")
      + `<small>${list.length} elementi</small>`;
    const card = i => `<button class="lb-card ${i.kind}${i.online ? "" : " off"}${isCur(i) ? " cur" : ""}" data-path="${esc(i.path)}">
        <span class="lb-ic">${IC[i.kind] || IC.session}</span><div><b>${esc(i.name)}${isCur(i) ? '<span class="lb-badge">APERTO</span>' : ""}</b>
        <small>${i.kind === "catalog" ? "Catalogo" : "Sessione"} · ${esc(i.loc)}</small><small>${i.online ? (ago(i.date) ? "Usato " + ago(i.date) : "&nbsp;") : "Disco non collegato"}</small></div></button>`;
    let body;
    if (!list.length) body = `<div class="lb-empty">Nessun catalogo o sessione${q ? ` per «${esc(q)}»` : ""}</div>`;
    else if (scope === "all" && !q){
      const locs = [...new Set(list.map(i => i.loc))];
      body = locs.map(l => `<div class="lb-sec">${esc(l)}</div><div class="lb-grid">${list.filter(i => i.loc === l).map(card).join("")}</div>`).join("");
    } else body = `<div class="lb-grid">${list.map(card).join("")}</div>`;
    const note = !c1 ? `<div class="lb-note"><span>Capture One è chiuso sul Mac: tocca un catalogo o una sessione per aprirlo, oppure</span><button class="lb-btn" data-lb="openc1">Apri Capture One</button></div>`
      : !(LIB.current && LIB.current.name) ? `<div class="lb-note"><span>In Capture One non è aperto niente: scegli una sessione o un catalogo da aprire.</span></div>` : "";
    root.querySelector(".lb-list").innerHTML = note + body;
  }

  function onClick(e){
    const b = e.target.closest("[data-lb],[data-scope],[data-kind],[data-path]"); if (!b) return;
    if (b.dataset.scope){ scope = b.dataset.scope; render(); return; }
    if (b.dataset.kind){ kind = b.dataset.kind; render(); return; }
    const a = b.dataset.lb;
    if (a === "close") return close();
    if (a === "reload") return request();
    if (a === "new"){ close(); opt.onNew && opt.onNew(); return; }
    if (a === "openc1"){ opt.send && opt.send({t:"cmd", c:"openC1"}); return; }
    if (a === "no"){ pending = null; root.querySelector(".lb-confirm").classList.remove("on"); return; }
    if (a === "yes"){
      root.querySelector(".lb-confirm").classList.remove("on");
      if (pending){ opt.send && opt.send({t:"cmd", c:"libraryOpen", p: pending.path}); opt.toast && opt.toast("Apertura di «" + pending.name + "» in Capture One…", true); }
      return;
    }
    if (b.dataset.path && LIB){
      const it = LIB.items.find(i => i.path === b.dataset.path); if (!it) return;
      if (!it.online){ opt.toast && opt.toast("Collega il disco «" + it.loc + "» per aprirlo"); return; }
      if (isCur(it)){ close(); return; }
      pending = it;
      root.querySelector(".lb-box h3").textContent = `Aprire «${it.name}»?`;
      root.querySelector(".lb-box p").textContent = `Capture One aprirà ${it.kind === "catalog" ? "il catalogo" : "la sessione"} sul Mac`
        + (LIB.current && LIB.current.name ? `; «${LIB.current.name}» resta aperto in un'altra finestra.` : ".");
      root.querySelector(".lb-confirm").classList.add("on");
    }
  }

  function open(){ build(); root.classList.add("on"); if (!LIB) request(); else render(); }
  function close(){ if (root) root.classList.remove("on"); }

  window.Library = {
    init(o){ opt = o || {}; },
    open, close,
    isOpen: () => !!(root && root.classList.contains("on")),
    setC1(v){ c1 = !!v; if (root && LIB && root.classList.contains("on")) render(); },
    onMsg(m){
      if (m.t === "library"){ LIB = m; if (root && root.classList.contains("on")) render(); }
      else if (m.t === "document"){ LIB = null; if (root && root.classList.contains("on")) request(); }
      else if (m.t === "libraryOpened"){ opt.toast && opt.toast("Aperto in Capture One", true); close(); LIB = null; }
      else if (m.t === "error" && /^libraryOpen/.test(m.msg || "")) opt.toast && opt.toast(m.msg.replace(/^libraryOpen: /, ""));
    }
  };
})();
