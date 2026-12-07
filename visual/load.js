// Picks the run to show, loads its data file, then the page script. Plain script tags, so the page works from file://.
// Two proof runs ship with the repository: single-host (data/proof.js, the default) and multi-host (data/multihost.js).
// Runs built locally by build_data.py are data/run-<UTC time>.js, listed in data/local-runs.js (window.LOCAL_RUNS); neither
// of those is committed. ?run=multihost or ?run=<UTC time> picks one.
(function () {
  "use strict";
  const add = (src, ok, bad) => {
    const s = document.createElement("script");
    s.src = src; s.onload = ok || null; s.onerror = bad || null;
    document.body.appendChild(s);
  };
  const shipped = { proof: "data/proof.js", multihost: "data/multihost.js" };
  const start = () => {
    const ids = (window.LOCAL_RUNS || []).filter((id) => /^\d{8}T\d{6}Z$/.test(id)).sort().reverse();
    const want = new URLSearchParams(location.search).get("run");
    const choices = Object.keys(shipped).concat(ids);
    const id = choices.includes(want) ? want : "proof";
    window.RUN_CHOICES = choices;
    window.RUN_ID = id;
    const file = shipped[id] || `data/run-${id}.js`;
    add(file, () => add("app.js"), () => { location.search = ""; });  // a listed run whose file is gone: back to the default
  };
  add("data/local-runs.js", start, start);  // absent until a run is built locally
})();
