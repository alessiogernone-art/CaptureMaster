/* Pannello Esporta completo, uguale in Console, Cursori e Wheels (grafica di Wheels).
   A sinistra: ricette di Capture One ed esportazione sul Mac, copia JPEG sull'iPad.
   A destra: le foto da esportare (expbrowser.js). Si esportano solo le foto scelte qui; senza scelte, la foto mostrata.
   Uso:  ExportPanel.init({send: (comando, extra) => …, toast: (msg, info) => …})
         ExportPanel.mount(elemento)        ogni volta che il pannello viene mostrato
         ExportPanel.onMsg(m)               per ogni messaggio del bridge (recipes, exportStatus, ipadReady)
         ExportPanel.error(msg)             errore di un comando di esportazione  */
(function(){
  const css = `
  .ep{display:grid;grid-template-columns:minmax(270px,330px) 1fr;height:100%;min-height:0;color:#f2f2f4;font-size:14px}
  .ep-left{overflow-y:auto;-webkit-overflow-scrolling:touch;border-right:1px solid rgba(255,255,255,.08);min-height:0}
  .ep-right{display:flex;flex-direction:column;min-height:0;min-width:0;padding:0 14px 10px}
  .ep-sec{border-bottom:1px solid rgba(255,255,255,.08);padding:0 18px 12px}
  .ep h3{margin:0;display:flex;align-items:center;gap:8px;padding:13px 0 9px;font-size:13px;font-weight:600;color:#e6e6ea;letter-spacing:.2px}
  .ep-right h3{padding-left:4px}
  .ep-chips{display:flex;flex-wrap:wrap;gap:7px;padding:2px 0 8px}
  .ep-chip{padding:7px 12px;border-radius:999px;background:rgba(255,255,255,.08);border:0;font:inherit;font-size:12.5px;color:#ddd}
  .ep-chip.on{background:#f2f2f4;color:#111}
  .ep-row{display:flex;gap:8px;align-items:center}
  .ep-seg{flex:1;display:flex;background:rgba(255,255,255,.08);border-radius:10px;padding:3px;min-width:0}
  .ep-seg button{flex:1;padding:7px 0;border-radius:8px;border:0;background:none;font:inherit;font-size:12.5px;color:#ccc;min-width:0}
  .ep-seg button.on{background:#5a5a60;color:#fff}
  .ep-big{flex:1;display:flex;align-items:center;justify-content:center;padding:12px;border-radius:12px;border:0;background:rgba(255,255,255,.1);color:#f2f2f4;font:inherit;font-size:14px}
  .ep-acc{padding:9px 16px;border-radius:999px;border:0;background:#f5a524;color:#111;font:inherit;font-size:13px;font-weight:600;white-space:nowrap}
  .ep-ico{width:40px;height:40px;flex:none;border-radius:12px;border:0;background:rgba(255,255,255,.08);color:#ddd;font-size:17px}
  .ep button:disabled{opacity:.5}
  .ep-info{font-size:12.5px;color:#cfcfd4;margin:7px 0 0;min-height:1em;font-variant-numeric:tabular-nums}
  .ep-info.err{color:#ff6b61}
  .ep-note{font-size:12px;color:#9a9aa1}
  .ep-card{display:flex;gap:10px;margin-top:10px;align-items:flex-start}
  .ep-card img{width:96px;height:96px;object-fit:cover;border-radius:8px;background:#000;flex:none}
  .ep-card b{display:block;font-size:13px;word-break:break-all}
  .ep-card small{display:block;color:#9a9aa1;font-size:11.5px;margin:3px 0 6px}
  .ep-card .ep-chips{padding:0}
  .ep-browser{flex:1;min-height:0}
  .ep-view{position:fixed;inset:0;z-index:300;background:rgba(0,0,0,.92);display:none;flex-direction:column;align-items:center;justify-content:center;gap:12px}
  .ep-view.on{display:flex}
  .ep-view img{max-width:94%;max-height:84%;object-fit:contain;-webkit-touch-callout:default;-webkit-user-select:auto;user-select:auto}
  .ep-view p{color:#bbb;font-size:13px;margin:0}
  @media (max-width:760px), (max-aspect-ratio:1/1){
    .ep{grid-template-columns:1fr;grid-template-rows:auto 1fr;overflow-y:auto}
    .ep-left{border-right:0;overflow:visible}
    .ep-right{min-height:520px}
  }`;
  const st = document.createElement("style"); st.textContent = css; document.head.appendChild(st);
  const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const SIZES = [["2048", "2048"], ["3000", "3000"], ["4096", "4096"], ["10000", "Orig."]];

  let opt = {send(){}, toast(){}}, root = null, recipes = null, asked = false;
  let lastCopy = null, copyT = 0, copyKey = "[]", macMsg = ["", false], ipadMsg = ["", false], busy = false;
  const chosen = new Set(JSON.parse(localStorage.getItem("c1recipes") || "[]"));
  const size = () => localStorage.getItem("c1ipadSize") || "3000";
  const ids = () => window.ExpBrowser ? ExpBrowser.ids() : [];
  const $ = s => root && root.querySelector(s);
  const shown = () => !!(root && root.isConnected && root.offsetParent !== null);

  function setInfo(which, msg, err){
    if (which === "mac") macMsg = [msg, !!err]; else ipadMsg = [msg, !!err];
    const el = $(which === "mac" ? "[data-ep=macinfo]" : "[data-ep=ipadinfo]");
    if (el){ el.textContent = msg; el.classList.toggle("err", !!err); }
  }
  function renderRecipes(){
    const box = $("[data-ep=recipes]"); if (!box) return;
    box.innerHTML = !recipes ? `<span class="ep-note">Carico le ricette…</span>`
      : recipes.length ? recipes.map(r => `<button class="ep-chip${chosen.has(r.name) ? " on" : ""}" data-recipe="${esc(r.name)}">${esc(r.name)}</button>`).join("")
      : `<span class="ep-note">Nessuna ricetta nella sessione</span>`;
  }
  function renderButtons(){
    const n = ids().length;
    const mb = $("[data-ep=mac]"); if (mb) mb.textContent = n ? `Esporta ${n} foto` : "Esporta";
    const ib = $("[data-ep=ipad]"); if (ib){ ib.textContent = n > 1 ? `Crea ${n} copie` : n ? "Crea 1 copia" : "Crea"; ib.disabled = busy; }
  }
  function renderCard(){
    const box = $("[data-ep=card]"); if (!box) return;
    if (!lastCopy){ box.innerHTML = ""; return; }
    const m = lastCopy, files = m.files || [{name: m.name, url: m.url, bytes: m.bytes}];
    const many = files.length > 1, mb = files.reduce((a, f) => a + (f.bytes || 0), 0) / 1048576;
    const fa = many ? ` data-files="${esc(JSON.stringify(files))}"` : "";
    box.innerHTML = `<div class="ep-card"><img src="${esc(m.url)}?t=${copyT}" alt="" data-ep-open><div><b>${many ? files.length + " foto" : esc(m.name)}</b>
      <small>${mb.toFixed(1)} MB${m.partial ? " · alcune non pronte" : ""}</small>
      <div class="ep-chips"><button class="ep-chip on" data-savecopy="photos" data-url="${esc(m.url)}" data-name="${esc(m.name)}"${fa}>${many ? "Salva tutte in Foto" : "Salva in Foto"}</button>
      <button class="ep-chip" data-savecopy="files" data-url="${esc(m.url)}" data-name="${esc(m.name)}"${fa}>Salva in File</button></div></div></div>`;
  }
  function render(){
    root.innerHTML = `<div class="ep">
      <div class="ep-left">
        <section class="ep-sec"><h3>Ricette</h3><div class="ep-chips" data-ep="recipes"></div>
          <div class="ep-row"><button class="ep-big" data-ep="mac">Esporta</button><button class="ep-ico" data-ep="reload" title="Ricarica le ricette di Capture One" aria-label="Ricarica">↻</button></div>
          <div class="ep-info" data-ep="macinfo"></div></section>
        <section class="ep-sec"><h3>Copia JPEG sull'iPad</h3>
          <div class="ep-row"><div class="ep-seg" data-ep="size">${SIZES.map(([v, l]) => `<button data-v="${v}"${v === size() ? ' class="on"' : ""}>${l}</button>`).join("")}</div>
          <button class="ep-acc" data-ep="ipad">Crea</button></div>
          <div class="ep-info" data-ep="ipadinfo"></div><div data-ep="card"></div></section>
      </div>
      <div class="ep-right"><h3>Foto da esportare</h3><div class="ep-browser" data-ep="browser"></div></div>
    </div>`;
    renderRecipes(); renderCard(); setInfo("mac", ...macMsg); setInfo("ipad", ...ipadMsg);
    if (window.ExpBrowser){
      ExpBrowser.onChange = list => {
        renderButtons();
        // le foto scelte sono cambiate: la copia pronta non corrisponde più, va ricreata
        if (lastCopy && JSON.stringify(list) !== copyKey){ lastCopy = null; renderCard(); setInfo("ipad", ""); }
      };
      ExpBrowser.mount($("[data-ep=browser]"));
    }
    renderButtons();
  }
  function onClick(e){
    const r = e.target.closest("[data-recipe]");
    if (r){ const n = r.dataset.recipe; chosen.has(n) ? chosen.delete(n) : chosen.add(n);
      localStorage.setItem("c1recipes", JSON.stringify([...chosen])); r.classList.toggle("on"); return; }
    const sz = e.target.closest("[data-ep=size] [data-v]");
    if (sz){ localStorage.setItem("c1ipadSize", sz.dataset.v); [...sz.parentNode.children].forEach(b => b.classList.toggle("on", b === sz)); return; }
    const b = e.target.closest("[data-ep]"); if (!b) return;
    if (e.target.closest("[data-ep-open]")) return openView();
    switch (b.dataset.ep){
      case "reload": recipes = null; renderRecipes(); opt.send("recipes"); break;
      case "mac": {
        const list = (recipes || []).map(x => x.name).filter(n => chosen.has(n));
        if (!list.length) return opt.toast("Scegli almeno una ricetta");
        setInfo("mac", "Avvio esportazione…");
        opt.send("exportMac", {recipes: list, selected: false, ids: ids()}); break;
      }
      case "ipad":
        busy = true; lastCopy = null; renderCard(); renderButtons(); setInfo("ipad", "Preparo la ricetta…");
        copyKey = JSON.stringify(ids());
        opt.send("exportIPad", {v: +size(), ids: ids()});
        setTimeout(() => { busy = false; renderButtons(); }, 4000); break;
    }
  }
  function openView(){
    if (!lastCopy) return;
    let v = document.querySelector(".ep-view");
    if (!v){ v = document.createElement("div"); v.className = "ep-view"; v.innerHTML = `<img alt=""><p>Tieni premuta l'immagine per salvarla · tocca per chiudere</p>`;
      v.addEventListener("click", () => v.classList.remove("on")); document.body.appendChild(v); }
    v.querySelector("img").src = lastCopy.url + "?t=" + copyT; v.classList.add("on");
  }
  // chiede le ricette finché non arrivano (al caricamento la connessione può non essere ancora pronta)
  function ask(){ if (recipes || asked) return; asked = true; opt.send("recipes"); setTimeout(() => { asked = false; if (!recipes && shown()) ask(); }, 2500); }
  window.ExportPanel = {
    init(o){ opt = Object.assign(opt, o || {}); },
    mount(el){
      if (!el) return;
      if (root !== el){ root = el; el.addEventListener("click", onClick); }
      render();
      ask();
    },
    onMsg(m){
      if (m.t === "recipes"){
        recipes = m.list || []; asked = false;
        if (!chosen.size) recipes.filter(r => r.enabled).forEach(r => chosen.add(r.name));
        renderRecipes(); return true;
      }
      if (m.t === "exportStatus"){
        if (m.kind === "ipad"){ setInfo("ipad", m.msg, m.error); if (m.error){ busy = false; renderButtons(); } }
        else setInfo("mac", m.msg, m.error);
        if (!shown()) opt.toast(m.msg);
        return true;
      }
      if (m.t === "ipadReady"){
        const quick = window.c1QuickSave && c1QuickSave.onMsg(m);   // pressione lunga sull'immagine: si salva da sola
        lastCopy = m; copyT = Date.now(); busy = false;
        setInfo("ipad", "Copia pronta"); renderCard(); renderButtons();
        if (!quick && !shown()) opt.toast("Copia JPEG pronta: aprila da Esporta");
        return true;
      }
      return false;
    },
    error(msg){ busy = false; setInfo("ipad", msg, true); renderButtons(); },
  };
})();
