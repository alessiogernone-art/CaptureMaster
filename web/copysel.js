/* CaptureMaster — Copia regolazioni scegliendo cosa copiare (come la finestra "Copy Adjustments" di Capture One per iPad).
   Usata da tutte le modalità: le pagine chiamano copySel.open() dal pulsante Copia, copySel.apply() da Applica
   e passano i messaggi del bridge a copySel.onMsg(m).
   "Tutto" usa la copia di Capture One (curve, livelli e maschere compresi); le altre scelte passano dal bridge. */
(function(){
  const GROUPS = [
    ["Valutazione", [["rating","Stelle"],["tag","Etichetta colore"]], "rate"],
    ["Bilanciamento del bianco", [["temperature","Kelvin"],["tint","Tinta"]]],
    ["Esposizione", [["exposure","Esposizione"],["contrast","Contrasto"],["brightness","Luminosità"],["saturation","Saturazione"]]],
    ["HDR", [["highlight","Alte luci"],["shadow","Ombre"],["white","Bianco"],["black","Nero"]]],
    ["Livelli", [["levelShadow","Punto del nero"],["levelMid","Mezzitoni"],["levelHigh","Punto del bianco"]]],
    ["Chiarezza", [["clarityMethod","Metodo"],["clarity","Chiarezza"],["structure","Struttura"]]],
    ["Dehaze", [["dehaze","Quantità"]]],
    ["Color Balance", [["cbMasterHue","Master"],["cbMasterSat",""],["cbShadowHue","Ombre"],["cbShadowSat",""],["cbShadowLight",""],["cbMidHue","Mezzitoni"],["cbMidSat",""],["cbMidLight",""],["cbHighHue","Alte luci"],["cbHighSat",""],["cbHighLight",""]]],
    ["Color Editor", [["__ce","Base (tonalità e saturazione)"]]],
    ["Bianco e nero", [["bw","Attivo"],["bwRed","Rosso"],["bwYellow","Giallo"],["bwGreen","Verde"],["bwCyan","Ciano"],["bwBlue","Blu"],["bwMagenta","Magenta"]]],
    ["Toni suddivisi (B&N)", [["splitHHue","Tonalità luci"],["splitHSat","Saturazione luci"],["splitSHue","Tonalità ombre"],["splitSSat","Saturazione ombre"]]],
    ["Vignettatura", [["vignetteMethod","Tipo"],["vignetting","Quantità"]]],
    ["Nitidezza", [["sharpAmount","Quantità"],["sharpRadius","Raggio"],["sharpThreshold","Soglia"],["sharpHalo","Soppressione alone"]]],
    ["Riduzione rumore", [["nrLum","Luminanza"],["nrDetails","Dettagli"],["nrColor","Colore"],["nrPixel","Pixel singolo"]]],
    ["Grana", [["grainType","Tipo"],["grainImpact","Impatto"],["grainGran","Granularità"]]],
    ["Moiré", [["moireAmount","Quantità"],["moirePattern","Pattern"]]],
    ["Rotazione e rifletti", [["rotation","Rotazione"],["flip","Rifletti"]]],
    ["Keystone", [["keyVert","Verticale"],["keyHorz","Orizzontale"],["keyAmount","Quantità"],["keyAspect","Proporzioni"],["keySkew","Inclinazione"]]],
    ["Ritaglio", [["__crop","Ritaglio e proporzioni"]]],
  ];
  const ALL_KEYS = GROUPS.flatMap(g => g[1].map(x => x[0]));
  const LS = "c1copySel", MODE = "c1copyMode";
  let chosen;
  try { chosen = new Set(JSON.parse(localStorage.getItem(LS))); } catch(_){ }
  if (!chosen || !chosen.size) chosen = new Set(ALL_KEYS.filter(k => !["rating","tag","__crop"].includes(k)));
  let all = localStorage.getItem(MODE) !== "sel";
  const open = new Set();

  const css = document.createElement("style");
  css.textContent = `
#csBg{position:fixed;inset:0;z-index:95;background:rgba(0,0,0,.5);display:none;align-items:center;justify-content:center;padding:14px}
#csBg.on{display:flex}
#csBox{width:min(560px,100%);max-height:100%;display:flex;flex-direction:column;background:#1c1c1e;border:1px solid rgba(255,255,255,.1);border-radius:16px;overflow:hidden;color:#f2f2f4;
  font:15px -apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;box-shadow:0 30px 80px rgba(0,0,0,.6)}
#csBox .cshd{display:flex;align-items:center;padding:14px 16px;border-bottom:1px solid rgba(255,255,255,.08)}
#csBox .cshd b{flex:1;text-align:center;font-size:16px}
#csBox .cshd button{color:#3d8bff;font-size:16px;background:none;border:0;padding:4px 6px;cursor:pointer}
#csBox .cshd button.go{font-weight:600}
#csBox .csall{display:flex;align-items:center;gap:12px;margin:12px 16px 4px;padding:12px 14px;border-radius:12px;background:#2a2a2d;cursor:pointer}
#csBox .csall small{display:block;color:#9a9aa1;font-size:12px;margin-top:2px}
#csBox .csbar{display:flex;justify-content:space-between;align-items:center;margin:10px 18px 4px;color:#9a9aa1;font-size:13px}
#csBox .csbar button{color:#e8e8ea;background:rgba(255,255,255,.1);border:0;border-radius:999px;padding:5px 11px;font-size:12.5px;cursor:pointer}
#csList{overflow-y:auto;padding:4px 16px 18px;-webkit-overflow-scrolling:touch}
#csList.off{opacity:.35;pointer-events:none}
.csg{background:#2a2a2d;border-radius:12px;margin-top:8px;overflow:hidden}
.csh{display:flex;align-items:center;gap:12px;padding:11px 14px;cursor:pointer}
.csh span{flex:1;font-weight:600}
.csh i{font-style:normal;color:#9a9aa1;transition:transform .2s}
.csg.open .csh i{transform:rotate(180deg)}
.csi{display:none;align-items:center;gap:12px;padding:8px 14px 8px 46px;border-top:1px solid rgba(255,255,255,.06);font-size:14px;cursor:pointer}
.csg.open .csi{display:flex}
.csi span{flex:1}.csi em{font-style:normal;font-size:11.5px;color:#cfcfd4;background:rgba(255,255,255,.08);border-radius:5px;padding:2px 6px;font-variant-numeric:tabular-nums}
.cck{width:22px;height:22px;border-radius:50%;border:2px solid #5a5a60;flex:none;display:grid;place-items:center;font-size:13px;color:#fff;font-weight:700}
.cck.on{background:#3d8bff;border-color:#3d8bff}.cck.part{background:#3d8bff80;border-color:#3d8bff}
/* le pagine hanno regole generali sugli span: qui i cerchi restano cerchi e i testi a sinistra */
#csBox .cck{flex:0 0 22px!important;width:22px!important;height:22px!important;min-width:0;padding:0;margin:0;text-align:center;line-height:1}
#csBox .csh>span:not(.cck),#csBox .csi>span:not(.cck){flex:1 1 auto;text-align:left;min-width:0}
#csBox .csall>div{text-align:left}
/* Applica pronto: c'è qualcosa da incollare */
.c1paste{position:relative}
.c1paste::after{content:"";position:absolute;top:5px;right:5px;width:9px;height:9px;border-radius:50%;background:#3d8bff;box-shadow:0 0 0 2px #000}`;
  document.head.appendChild(css);
  const bg = document.createElement("div"); bg.id = "csBg";
  bg.innerHTML = `<div id="csBox"><div class="cshd"><button data-x="no">Annulla</button><b>Copia regolazioni</b><button class="go" data-x="go">Copia</button></div>
    <div class="csall" data-x="all"><span class="cck" id="csAllCk">✓</span><div>Tutto, come Capture One<small>Comprende curve, livelli, maschere e stili</small></div></div>
    <div class="csbar"><span>Oppure scegli cosa copiare</span><span><button data-x="sel">Tutte</button> <button data-x="none">Nessuna</button></span></div>
    <div id="csList"></div></div>`;
  document.body.appendChild(bg);
  const list = bg.querySelector("#csList");

  const adj = () => (typeof cur !== "undefined" && cur && cur.adj) || {};
  function valText(k){
    const a = adj(), v = a[k];
    if (k === "__ce"){ const n = Object.keys(a).filter(x => /^ce\d[hs]$/.test(x) && Math.abs(a[x] || 0) > .05).length; return n ? n + " valori" : ""; }
    if (k === "__crop" || v == null) return "";
    if (typeof v === "boolean") return v ? "sì" : "no";
    if (typeof v === "number") return (Math.abs(v) >= 100 ? v.toFixed(0) : Math.abs(v) >= 10 ? v.toFixed(1) : v.toFixed(2)).replace(/\.0+$/, "");
    return "";
  }
  function render(){
    bg.querySelector("#csAllCk").className = "cck" + (all ? " on" : "");
    bg.querySelector("#csAllCk").textContent = all ? "✓" : "";
    list.classList.toggle("off", all);
    list.innerHTML = GROUPS.map(([t, items], gi) => {
      const n = items.filter(x => chosen.has(x[0])).length;
      const st = n === items.length ? " on" : n ? " part" : "";
      return `<div class="csg${open.has(gi) ? " open" : ""}"><div class="csh" data-g="${gi}"><span class="cck${st}" data-gk="${gi}">${n ? "✓" : ""}</span><span>${t}</span>${items.length > 1 ? `<i data-tog="${gi}">▾</i>` : ""}</div>
        ${items.length > 1 ? items.filter(x => x[1]).map(([k, l]) => `<div class="csi" data-k="${k}"><span class="cck${chosen.has(k) ? " on" : ""}">${chosen.has(k) ? "✓" : ""}</span><span>${l}</span>${valText(k) ? `<em>${valText(k)}</em>` : ""}</div>`).join("") : ""}</div>`;
    }).join("");
  }
  function save(){ localStorage.setItem(LS, JSON.stringify([...chosen])); localStorage.setItem(MODE, all ? "all" : "sel"); }
  // nel Color Balance le voci senza nome seguono quella con il nome (es. "Ombre" = tonalità, saturazione, luminosità)
  function siblings(k){ for (const [, items] of GROUPS){ const i = items.findIndex(x => x[0] === k); if (i < 0) continue; const out = [k]; for (let j = i + 1; j < items.length && !items[j][1]; j++) out.push(items[j][0]); return out; } return [k]; }
  bg.addEventListener("click", e => {
    const x = e.target.closest("[data-x]")?.dataset.x;
    if (x === "no" || e.target === bg){ bg.classList.remove("on"); return; }
    if (x === "all"){ all = !all; render(); return; }
    if (x === "sel"){ all = false; ALL_KEYS.forEach(k => chosen.add(k)); render(); return; }
    if (x === "none"){ all = false; chosen.clear(); render(); return; }
    if (x === "go"){ save(); bg.classList.remove("on"); doCopy(); return; }
    const tog = e.target.closest("[data-tog]");
    if (tog){ const g = +tog.dataset.tog; open.has(g) ? open.delete(g) : open.add(g); render(); return; }
    const h = e.target.closest("[data-g]");
    if (h){ const items = GROUPS[+h.dataset.g][1], on = !items.every(x => chosen.has(x[0])); items.forEach(x => on ? chosen.add(x[0]) : chosen.delete(x[0])); all = false; render(); return; }
    const it = e.target.closest("[data-k]");
    if (it){ const ks = siblings(it.dataset.k), on = !chosen.has(ks[0]); ks.forEach(k => on ? chosen.add(k) : chosen.delete(k)); all = false; render(); }
  });
  const say = t => (typeof toast === "function" ? toast(t, true) : null);
  // pulsante Applica acceso dopo una copia (pallino blu), in tutte le pagine
  function markReady(on){ document.querySelectorAll('#bApply,[data-cmd="apply"]').forEach(b => b.classList.toggle("c1paste", on)); }
  function doCopy(){
    if (all){ cmd("copy"); markReady(true); say("Regolazioni copiate (tutto). Scegli un'altra foto e tocca Applica"); return; }
    const keys = [...chosen].filter(k => !k.startsWith("__") && k !== "rating" && k !== "tag");
    if (!keys.length && !["__ce","__crop","rating","tag"].some(k => chosen.has(k))) return say("Non hai scelto nessuna regolazione");
    cmd("copySel", {keys, ce: chosen.has("__ce"), crop: chosen.has("__crop"), rating: chosen.has("rating"), tag: chosen.has("tag")});
  }
  window.copySel = {
    open(){ render(); bg.classList.add("on"); },
    apply(){ if (localStorage.getItem(MODE) === "sel") cmd("applySel"); else { cmd("apply"); say("Regolazioni applicate alle foto selezionate"); } },
    onMsg(m){
      if (m.t === "copySel"){ markReady(m.count > 0); say(`Copiate: ${m.count} ${m.count === 1 ? "voce" : "voci"}. Scegli un'altra foto e tocca Applica`); }
      if (m.t === "applySel") say(m.errors ? `Applicate a ${m.photos} foto (${m.errors} valori rifiutati)` : `Applicate a ${m.photos} ${m.photos === 1 ? "foto" : "foto"}`);
    },
  };
})();

/* ---------- Salvataggio della copia JPEG per l'iPad: in Foto o in File ----------
   Nell'app per iPad i link «download» e il menu del browser non funzionano: la pagina
   scarica i byte e li passa all'app, che li salva con le funzioni di sistema. */
(function(){
  const inApp = () => !!(window.C1Native && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.c1native);
  // In Safari (iPhone o iPad senza l'app) «Salva in Foto» passa dal foglio di condivisione, che ha «Salva immagine».
  // Il foglio va aperto subito dopo il tocco: per questo la copia si scarica in anticipo, appena è pronta.
  const pre = {};
  function prefetch(url){
    if (!url || inApp() || pre[url]) return;
    pre[url] = {p: fetch(url.split("?")[0] + "?dl=1", {cache: "no-store"}).then(r => r.blob()).then(b => (pre[url].blob = b)).catch(() => { delete pre[url]; })};
  }
  new MutationObserver(() => document.querySelectorAll("[data-savecopy='photos']").forEach(b => {
      if (b.dataset.files) { try { JSON.parse(b.dataset.files).forEach(f => prefetch(f.url)); } catch (e) {} }
      else if (b.dataset.url) prefetch(b.dataset.url);
    })).observe(document.documentElement, {subtree: true, attributes: true, attributeFilter: ["data-url", "data-files"], childList: true});
  // Più copie insieme (tutte le foto scelte nell'Esporta, o la pressione lunga sull'immagine)
  async function saveMany(files, to){
    if (!files || !files.length) return;
    if (inApp()){ window.C1Native.send({t: "saveImages", to, items: files.map(f => ({url: f.url, name: f.name}))}); return; }
    if (files.length === 1) return save(files[0].url, files[0].name, to);
    if (to === "photos" && navigator.canShare){
      const fs = files.map(f => pre[f.url] && pre[f.url].blob ? new File([pre[f.url].blob], f.name, {type: "image/jpeg"}) : null);
      if (fs.every(Boolean) && navigator.canShare({files: fs})){ try { await navigator.share({files: fs}); } catch (e) {} return; }
      files.forEach(f => prefetch(f.url)); if (typeof toast === "function") toast("Un attimo: scarico le copie, poi tocca di nuovo"); return;
    }
    files.forEach((f, i) => setTimeout(() => { const a = document.createElement("a"); a.href = f.url + (f.url.includes("?") ? "&" : "?") + "dl=1"; a.download = f.name; document.body.appendChild(a); a.click(); a.remove(); }, i * 400));
  }
  window.c1SaveMany = saveMany; window.c1Prefetch = prefetch;
  async function save(url, name, to){
    if (!inApp()){
      const blob = pre[url] && pre[url].blob;
      if (to === "photos" && navigator.canShare){
        const f = blob ? new File([blob], name, {type: "image/jpeg"}) : null;
        if (f && navigator.canShare({files: [f]})){
          try { await navigator.share({files: [f]}); } catch (e){ /* annullato dall'utente */ }
          return;
        }
        if (!blob){ prefetch(url); if (typeof toast === "function") toast("Un attimo: scarico la copia, poi tocca di nuovo"); return; }
      }
      if (to === "files"){ const a = document.createElement("a"); a.href = url + (url.includes("?") ? "&" : "?") + "dl=1"; a.download = name; document.body.appendChild(a); a.click(); a.remove(); }
      else window.open(url, "_blank");
      return;
    }
    try {
      if (typeof toast === "function") toast(to === "photos" ? "Salvo in Foto…" : "Preparo il file…");
      const blob = await (await fetch(url.split("?")[0] + "?dl=1", {cache: "no-store"})).blob();
      const data = await new Promise((ok, ko) => { const r = new FileReader(); r.onload = () => ok(r.result); r.onerror = ko; r.readAsDataURL(blob); });
      window.C1Native.send({t: "saveImage", to, name, data});
    } catch (e){ if (typeof toast === "function") toast("Copia non scaricata dal Mac"); }
  }
  window.c1SaveCopy = save;
  // pulsanti [data-savecopy="photos|files"] con data-url e data-name
  document.addEventListener("click", e => {
    const b = e.target.closest("[data-savecopy]"); if (!b) return;
    e.preventDefault(); e.stopPropagation();
    if (b.dataset.files){ try { return saveMany(JSON.parse(b.dataset.files), b.dataset.savecopy); } catch (err) {} }
    save(b.dataset.url, b.dataset.name || "Copia.jpg", b.dataset.savecopy);
  }, true);
})();

/* ---------- Pressione lunga sull'immagine: Salva S / M / L / su File ----------
   Chiede al Mac una copia JPEG della foto mostrata e la salva appena è pronta.
   Uso: c1QuickSave.init({cmd: (c, extra) => …, current: () => idVariante}); c1QuickSave.attach(elemento);
   c1QuickSave.onMsg(m) per ogni messaggio del bridge. */
(function(){
  const SIZES = [["S", 2048, "2048 px"], ["M", 3000, "3000 px"], ["L", 10000, "dimensione originale"]];
  let opt = {}, menu = null, waiting = null, readyBtn = null;
  const inApp = () => !!(window.C1Native && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.c1native);
  const say = (t, info) => typeof toast === "function" && toast(t, info);
  function css(){
    if (document.getElementById("qsCss")) return;
    const st = document.createElement("style"); st.id = "qsCss";
    st.textContent = `#qsMenu{position:fixed;z-index:400;min-width:230px;background:rgba(40,40,44,.97);border:1px solid rgba(255,255,255,.1);border-radius:16px;padding:6px;box-shadow:0 12px 40px rgba(0,0,0,.5);display:flex;flex-direction:column;gap:2px;color:#ececef;font:15px -apple-system,system-ui,sans-serif}
@keyframes qsIn{from{opacity:0;transform:scale(.92)}to{opacity:1;transform:none}}
#qsMenu{animation:qsIn .14s ease-out;transform-origin:var(--qs-ox,50%) var(--qs-oy,100%)}
[data-qs],[data-qs] *{-webkit-touch-callout:none!important;-webkit-user-select:none!important;user-select:none!important;-webkit-user-drag:none!important}
#qsMenu button{display:flex;justify-content:space-between;align-items:center;gap:14px;background:none;border:0;color:inherit;font:inherit;text-align:left;padding:11px 12px;border-radius:11px}
#qsMenu button:active{background:rgba(255,255,255,.1)}
#qsMenu small{opacity:.55;font-size:12.5px}
#qsMenu hr{border:0;border-top:1px solid rgba(255,255,255,.1);margin:3px 6px}
#qsReady{position:fixed;z-index:400;left:50%;bottom:calc(env(safe-area-inset-bottom) + 90px);transform:translateX(-50%);background:#ff9f0a;color:#111;border:0;border-radius:22px;padding:12px 20px;font:600 15px -apple-system,system-ui,sans-serif;box-shadow:0 8px 30px rgba(0,0,0,.45)}`;
    document.head.appendChild(st);
  }
  function close(){ if (menu){ menu.remove(); menu = null; } }
  function show(x, y){
    css(); close();
    const picked = (opt.picked && opt.picked()) || [];
    if (!picked.length && (!opt.current || !opt.current())){ say("Nessuna foto da salvare"); return; }
    menu = document.createElement("div"); menu.id = "qsMenu";
    menu.innerHTML = (picked.length ? `<div style="padding:8px 12px 4px;font-size:12.5px;opacity:.6">${picked.length === 1 ? "La foto scelta" : picked.length + " foto scelte"} nell'Esporta</div>` : "") + SIZES.map(([k, v, d]) => `<button data-v="${v}" data-to="photos">Salva ${k}<small>${d}</small></button>`).join("")
      + `<hr><button data-v="10000" data-to="files">Salva su File<small>originale</small></button>`;
    document.body.appendChild(menu);
    const w = menu.offsetWidth, h = menu.offsetHeight;
    menu.style.left = Math.max(8, Math.min(x - w / 2, innerWidth - w - 8)) + "px";
    const below = y - h - 12 < 8, top = Math.max(8, Math.min(below ? y + 12 : y - h - 12, innerHeight - h - 8));
    menu.style.top = top + "px";
    menu.style.setProperty("--qs-ox", (x - parseFloat(menu.style.left)) + "px"); menu.style.setProperty("--qs-oy", below ? "0" : "100%");
    menu.addEventListener("click", e => {
      const b = e.target.closest("button[data-v]"); if (!b) return;
      e.stopPropagation(); close();
      waiting = {to: b.dataset.to};
      opt.cmd("exportIPad", {v: +b.dataset.v, ids: picked.length ? picked : [opt.current()], then: b.dataset.to});
      say(picked.length > 1 ? `Preparo ${picked.length} copie sul Mac…` : "Preparo la copia sul Mac…", true);
    });
    setTimeout(() => document.addEventListener("pointerdown", function off(e){ if (menu && !menu.contains(e.target)){ close(); } document.removeEventListener("pointerdown", off, true); }, true), 0);
  }
  function attach(el){
    if (!el || el.__qs) return; el.__qs = true;
    css(); el.setAttribute("data-qs", "");       // niente menu/sollevamento di sistema sulle immagini
    el.addEventListener("dragstart", e => e.preventDefault());
    const pts = new Map(); let t = 0, sx = 0, sy = 0, fired = false;
    el.addEventListener("pointerdown", e => {
      pts.set(e.pointerId, 1); fired = false; clearTimeout(t);
      if (pts.size !== 1 || (e.pointerType === "mouse" && e.button !== 0)) return;
      sx = e.clientX; sy = e.clientY;
      t = setTimeout(() => { fired = true; navigator.vibrate && navigator.vibrate(10); show(sx, sy); }, 600);
    });
    el.addEventListener("pointermove", e => { if (Math.hypot(e.clientX - sx, e.clientY - sy) > 10) clearTimeout(t); });
    ["pointerup", "pointercancel"].forEach(ev => el.addEventListener(ev, e => { pts.delete(e.pointerId); clearTimeout(t); }));
    // il tocco che apre il menu non deve fare anche il suo solito effetto
    el.addEventListener("click", e => { if (fired){ e.stopPropagation(); e.preventDefault(); fired = false; } }, true);
    el.addEventListener("contextmenu", e => e.preventDefault());
  }
  function onMsg(m){
    if (m.t !== "ipadReady" || !m.then || !waiting) return false;
    const files = m.files || [{url: m.url, name: m.name}];
    const to = waiting.to; waiting = null;
    if (inApp()){ window.c1SaveMany(files, to); return true; }
    // nel browser il salvataggio deve partire da un tocco: pulsante «Salva»
    css(); if (readyBtn) readyBtn.remove();
    readyBtn = document.createElement("button"); readyBtn.id = "qsReady"; readyBtn.textContent = to === "photos" ? "Copia pronta · Salva" : "Copia pronta · Scarica";
    if (to === "photos") files.forEach(f => window.c1Prefetch && c1Prefetch(f.url));     // per il foglio di condivisione
    readyBtn.onclick = () => { readyBtn.remove(); readyBtn = null; window.c1SaveMany(files, to); };
    document.body.appendChild(readyBtn);
    setTimeout(() => { if (readyBtn){ readyBtn.remove(); readyBtn = null; } }, 20000);
    return true;
  }
  window.c1QuickSave = {init(o){ opt = o || {}; }, attach, onMsg, show};
})();
