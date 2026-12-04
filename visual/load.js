// Picks the run to show, loads its data file, then the page script. Plain script tags, so the page works from file://.
// The proof run ships with the repository (data/proof.js). Runs built locally by build_data.py are data/run-<UTC time>.js,
// listed in data/local-runs.js (window.LOCAL_RUNS); neither is committed. ?run=<UTC time> picks one, the default is the proof run.
(function () {
  "use strict";
  const add = (src, ok, bad) => {
    const s = document.createElement("script");
    s.src = src; s.onload = ok || null; s.onerror = bad || null;
    document.body.appendChild(s);
  };
  const start = () => {
    const ids = (window.LOCAL_RUNS || []).filter((id) => /^\d{8}T\d{6}Z$/.test(id)).sort().reverse();
    const want = new URLSearchParams(location.search).get("run");
    const id = ids.includes(want) ? want : "proof";
    window.RUN_CHOICES = ["proof"].concat(ids);
    window.RUN_ID = id;
    const file = id === "proof" ? "data/proof.js" : `data/run-${id}.js`;
    add(file, () => add("app.js"), () => { location.search = ""; });  // a listed run whose file is gone: back to the proof run
  };
  add("data/local-runs.js", start, start);  // absent until a run is built locally
})();
