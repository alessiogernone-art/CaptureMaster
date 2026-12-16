// Foto per lo strumento Ritaglio: intera, con le regolazioni, e ferma mentre si sposta la cornice.
// (La miniatura /thumb è già ritagliata: usarla qui faceva muovere la foto insieme alla cornice.)
(() => {
  let hooks = null, busy = false, again = false, url = null, shownID = null, key = "", n = 0, late = 0;
  async function load(){
    if (!hooks || !hooks.on() || !hooks.id()) return;
    if (busy){ again = true; return; }
    busy = true; again = false;
    const id = hooks.id();
    try {
      const r = await fetch(`/full/${encodeURIComponent(id)}?n=${++n}`, {cache: "no-store"});
      if (r.status === 503){ clearTimeout(late); late = setTimeout(load, 400); }      // la cornice si sta ancora muovendo: si riprova dopo
      else if (r.ok){
        const u = URL.createObjectURL(await r.blob()), img = new Image(); img.src = u; await img.decode();
        if (hooks.on() && hooks.id() === id){ hooks.show(u); if (url) URL.revokeObjectURL(url); url = u; shownID = id; } else URL.revokeObjectURL(u);
      }
    } catch(e){}
    busy = false;
    if (again) load();
  }
  window.CropImage = {
    setup(h){ hooks = h; if (h.on()) load(); },
    open(){ load(); },
    ready(){ return !!hooks && shownID === hooks.id(); },
    /** Una regolazione sta cambiando (es. rotazione, trapezio): si aggiorna subito e ancora una volta alla fine. */
    touch(){ load(); clearTimeout(late); late = setTimeout(load, 250); },
    /** Stato da Capture One: la cornice da sola non conta, la foto intera resta quella. */
    state(m){ const k = JSON.stringify([m.variant, m.dims, m.adj]); if (k !== key){ key = k; load(); } },
  };
})();
