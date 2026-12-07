// Ultimatum swarm stage view. Replays the recorded run that load.js loaded (window.RUN).
// Every number on screen comes from the recorded per-capsule timeline; nothing is simulated.
(function () {
  "use strict";
  const RUN = window.RUN;
  const WAVES = {
    A: { name: "Wave A", what: "Llama 3.1 8B Instruct, no persona", color: "var(--wA)", hex: "#457cfe" },
    B: { name: "Wave B", what: "Llama 3.1 8B Instruct, with persona", color: "var(--wB)", hex: "#0eb49c" },
    C: { name: "Wave C", what: "Minitaur 8B, no persona", color: "var(--wC)", hex: "#fb2361" },
  };
  const fmt = (n) => n.toLocaleString("en-US");
  // a wave named in text: ink label, series colour as a marker beside it (never coloured text)
  const wv = (k, label) => `<span class="wv"><i style="background:${WAVES[k].hex}"></i>${label}</span>`;
  const $ = (id) => document.getElementById(id);

  // Journeys are shown SLOW times longer than recorded so each can be seen.
  // The counters, the chart and the grid all run on this one stretched clock, so they finish together.
  const SLOW = 3;
  // Per wave: sorted event times for the counters, and answers sorted by arrival for the chart.
  const prepared = {};
  for (const [w, data] of Object.entries(RUN.waves)) {
    const sl = (r, x) => r[0] + (x - r[0]) * SLOW;     // a recorded time, on the stretched clock
    const launch = data.rows.map((r) => r[0]).sort((a, b) => a - b);
    const up = data.rows.filter((r) => r[1] >= 0).map((r) => sl(r, r[1])).sort((a, b) => a - b);
    const answers = data.rows.filter((r) => r[4] >= 0).map((r) => [sl(r, r[2]), r[3], r[4]]).sort((a, b) => a[0] - b[0]);
    const fails = data.rows.filter((r) => r[4] < 0).map((r) => sl(r, r[2])).sort((a, b) => a - b);
    const end = Math.max(...data.rows.map((r) => sl(r, r[2])));
    prepared[w] = { launch, up, answers, answersT: answers.map((a) => a[0]), fails, end, data };
  }
  const countUpTo = (arr, t) => { let lo = 0, hi = arr.length; while (lo < hi) { const m = (lo + hi) >> 1; if (arr[m] <= t) lo = m + 1; else hi = m; } return lo; };

  // ---------- chart ----------
  const svg = $("chart"), L = 56, R = 16, T = 12, B = 48;
  let W = 520, H = 380;   // follow the chart's on-screen size, so it fills its card
  const xs = (i) => L + (i * (W - L - R)) / 5, ys = (v) => T + (1 - v) * (H - T - B);
  function el(tag, attrs, parent) { const e = document.createElementNS("http://www.w3.org/2000/svg", tag); for (const k in attrs) e.setAttribute(k, attrs[k]); (parent || svg).appendChild(e); return e; }
  function drawAxes(target) {
    target = target || svg;
    W = Math.max(320, Math.round(target.clientWidth)) || 520; H = Math.max(240, Math.round(target.clientHeight)) || 380;
    target.setAttribute("viewBox", `0 0 ${W} ${H}`);
    target.innerHTML = "";
    for (let g = 0; g <= 4; g++) {
      const y = ys(g / 4);
      el("line", { x1: L, x2: W - R, y1: y, y2: y, class: "axis", "stroke-width": 1 }, target);
      el("text", { x: L - 10, y: y + 4, "text-anchor": "end" }, target).textContent = `${g * 25}%`;
    }
    RUN.offers_receiver_gets.forEach((d, i) => { el("text", { x: xs(i), y: H - B + 22, "text-anchor": "middle" }, target).textContent = `$${d}`; });
    el("text", { x: (L + W - R) / 2, y: H - 8, "text-anchor": "middle" }, target).textContent = "offer to the receiver (of $5)";
    pathFor(RUN.human_reject_rate, "#ffffff", { dash: "7 5", width: 2.5, id: "human" }, target);
  }
  function pathFor(rates, color, opt, target) {
    target = target || svg;
    const pts = rates.map((v, i) => (v == null ? null : [xs(i), ys(v)])).filter(Boolean);
    if (!pts.length) return;
    const g = el("g", { opacity: opt.opacity == null ? 1 : opt.opacity }, target);
    el("polyline", { points: pts.map((p) => p.join(",")).join(" "), fill: "none", stroke: color, "stroke-width": opt.width || 3,
      "stroke-dasharray": opt.dash || "", "stroke-linejoin": "round" }, g);
    if (!opt.dash) pts.forEach((p) => el("circle", { cx: p[0], cy: p[1], r: 4.5, fill: color }, g));
    return g;
  }

  // ---------- launch rate (drawn above the lifecycle grid) ----------
  prepared.__maxRate = Object.keys(RUN.waves).map((w) => {
    const p = prepared[w], n = Math.ceil(p.end / 1000), c = new Array(n).fill(0);
    for (const x of p.launch) c[Math.min(n - 1, Math.floor(x / 1000))]++;
    return Math.max(...c);
  });

  // The run label is plain text from build_data.py --label; the repository name in it links to the repo.
  const REPO_NAME = "ultimatum-swarm-12k-burst";
  const REPO_URL = "https://github.com/ewdegraaff/" + REPO_NAME;
  function labelHtml(text) {
    const esc = String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
    return esc.replace(REPO_NAME, `<a href="${REPO_URL}" target="_blank" rel="noopener noreferrer">${REPO_NAME}</a>`);
  }

  // ---------- capsule lifecycle ----------
  // A contribution-style grid: one square per capsule, filled column by column in launch order. Each square moves through
  // queued -> spawning -> inferring -> torn down, from that capsule's recorded times. Stage colours are fixed for every wave.
  // A capsule lives well under a second, so each journey is stretched SLOW times to be visible; the counts are the real ones.
  const lc = $("life-canvas"), lctx = lc.getContext("2d");
  const REDUCED = window.matchMedia && matchMedia("(prefers-reduced-motion: reduce)");
  const POP_MS = 6000;                   // run time after the last exit by which every square has settled
  let lifeAriaAt = 0;
  const css = (v) => getComputedStyle(document.documentElement).getPropertyValue(v).trim();
  // [r, g, b]. Spawning is white, inferring takes the wave's colour (set per draw), torn down settles to grey.
  const STAGE = { queued: [42, 42, 46], spawn: [255, 255, 255], infer: [69, 124, 254], done: [104, 104, 112], fail: [248, 29, 95] };
  const hexRgb = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
  const mix = (a, b, k) => [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k, a[2] + (b[2] - a[2]) * k];
  const rgb = (c) => `rgb(${c[0] | 0},${c[1] | 0},${c[2] | 0})`;
  const CQ = rgb(STAGE.queued), CD = rgb(STAGE.done), CF = rgb(STAGE.fail);
  const ease = (k) => 1 - (1 - k) * (1 - k);
  // Each column block of the grid is one second of the run. A capsule goes in the block of the second it launched in,
  // in the next free slot (filled bottom to top), so a block is as tall as the number of launches in that second.
  const spanCache = {};
  function spans(w) {
    if (spanCache[w]) return spanCache[w];
    const rows = RUN.waves[w].rows, B = new Int32Array(rows.length), K = new Int32Array(rows.length), cnt = [];
    rows.forEach((r, i) => { const b = Math.floor(r[0] / 1000); B[i] = b; K[i] = cnt[b] = (cnt[b] || 0) + 1; K[i]--; });
    for (let b = 0; b < cnt.length; b++) cnt[b] = cnt[b] || 0;
    return (spanCache[w] = { B, K, cnt, nb: cnt.length, max: Math.max(...cnt, 1) });
  }
  // Largest squares that fit: they fill the panel's height exactly, each second is as wide as a typical busy second needs
  // (a burst second gets a wider column instead of shrinking everything), and the spare width becomes gaps between seconds.
  function layout(sp, w, gw, gh) {
    const key = `${w}|${gw}|${gh}`;
    if (sp.lay && sp.lay.key === key) return sp.lay;
    const nb = sp.nb, sorted = sp.cnt.filter((n) => n > 0).sort((x, y) => x - y), med = sorted[sorted.length >> 1] || 1;
    const ref = Math.max(med, ...sorted.filter((n) => n <= med * 1.6));      // a busy second that is not a burst
    let nr = Math.max(1, Math.ceil(gh / 14)), step, mb, cells;
    for (; ; nr++) {
      step = gh / nr;
      const m = Math.max(1, Math.ceil(ref / nr));
      mb = sp.cnt.map((n) => Math.max(m, Math.ceil(n / nr)));
      cells = mb.reduce((s, x) => s + x, 0);
      if ((cells + (nb - 1) * 0.6) * step <= gw || nr >= gh) break;
    }
    const gap = nb > 1 ? Math.min(Math.max((gw - cells * step) / (nb - 1), 0), step * 3) : 0;
    const used = cells * step + (nb - 1) * gap, bx = [];
    let x = (gw - used) / 2;
    for (let b = 0; b < nb; b++) { bx.push(x); x += mb[b] * step + gap; }
    return (sp.lay = { key, nr, step, mb, bx });
  }
  // All three waves finished: one panel per wave side by side, every capsule in the colour of the config it ran with.
  function drawLifeAll() {
    const dpr = window.devicePixelRatio || 1, cw = lc.clientWidth, ch = lc.clientHeight;
    if (!cw) return;
    if (lc.width !== Math.round(cw * dpr) || lc.height !== Math.round(ch * dpr)) { lc.width = Math.round(cw * dpr); lc.height = Math.round(ch * dpr); }
    const g = lctx; g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, cw, ch);
    const muted = css("--ink-muted"), ink = css("--ink"), mono = css("--font-mono");
    const keys = Object.keys(RUN.waves), gap = cw < 700 ? 10 : 24, pw = (cw - gap * (keys.length - 1)) / keys.length;
    const head = 44, axis = 16, gh = ch - head - axis;
    keys.forEach((k, j) => {
      const x0 = j * (pw + gap), sp = spans(k), lay = layout(sp, "all" + k, pw, gh), nr = lay.nr, step = lay.step, oy = head + gh - nr * step;
      const side = Math.max(1.5, step - Math.max(1, step * 0.22)), rows = RUN.waves[k].rows, col = WAVES[k].hex;
      let failed = 0;
      for (let i = 0; i < rows.length; i++) {
        const b = sp.B[i], kk = sp.K[i], mw = lay.mb[b];
        const bad = rows[i][4] < 0; if (bad) failed++;
        g.fillStyle = bad ? CF : col;
        g.fillRect(x0 + lay.bx[b] + (kk % mw) * step, oy + (nr - 1 - Math.floor(kk / mw)) * step, side, side);
      }
      g.fillStyle = col; g.fillRect(x0, 6, 12, 12);
      g.textAlign = "left"; g.textBaseline = "alphabetic";
      g.fillStyle = ink; g.font = `600 ${cw < 700 ? 15 : 20}px ${mono}`; g.fillText(fmt(rows.length), x0 + 20, 18);
      g.fillStyle = muted; g.font = "500 12px Inter, system-ui, sans-serif"; g.fillText(WAVES[k].name.toUpperCase(), x0 + 20, 35);
      if (failed) { g.textAlign = "right"; g.fillStyle = CF; g.fillText(`${fmt(failed)} failed`, x0 + pw, 35); }
      g.textAlign = "left"; g.fillStyle = muted; g.font = "10px Inter, system-ui, sans-serif";
      for (let b = 0; b < sp.nb; b += 10) g.fillText(`${b}s`, x0 + lay.bx[b], ch - 3);
    });
    lc.setAttribute("aria-label", `Capsule life cycle of all three waves side by side, one square per capsule, each wave in its own colour.`);
  }
  function drawLife(w, t) {
    if (current.lifeAll) return drawLifeAll();
    const dpr = window.devicePixelRatio || 1, cw = lc.clientWidth, ch = lc.clientHeight;
    if (!cw) return;
    if (lc.width !== Math.round(cw * dpr) || lc.height !== Math.round(ch * dpr)) { lc.width = Math.round(cw * dpr); lc.height = Math.round(ch * dpr); }
    const g = lctx; g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, cw, ch);
    const muted = css("--ink-muted"), ink = css("--ink"), mono = css("--font-mono"), calm = REDUCED && REDUCED.matches;
    const data = RUN.waves[w], rows = data.rows, N = rows.length;
    STAGE.infer = hexRgb(WAVES[w].hex);
    // legend with live counts, along the top
    const head = 44, axis = 16, gx = 0, gy = head, gw = cw, gh = ch - head - axis;
    const sp = spans(w);
    const lay = layout(sp, w, gw, gh), nr = lay.nr, step = lay.step, ox = gx, oy = gy + gh - nr * step;
    const side = Math.max(1.5, step - Math.max(1, step * 0.22));
    let queued = 0, spawning = 0, inferring = 0, done = 0, failed = 0;
    for (let i = 0; i < N; i++) {
      const r = rows[i], dur = Math.max(1, r[2] - r[0]), life = dur * SLOW, p = (t - r[0]) / life;
      const k = sp.K[i], mw = lay.mb[sp.B[i]], cx = ox + lay.bx[sp.B[i]] + (k % mw) * step, cy = oy + (nr - 1 - Math.floor(k / mw)) * step;
      const fUp = r[1] >= 0 ? (r[1] - r[0]) / dur : 1;
      // stage on the stretched clock, for the counts
      if (p < 0) queued++; else if (p >= 1) { done++; if (r[4] < 0) failed++; }
      else if (p < fUp) spawning++; else inferring++;
      let color, s = 1;
      if (p < 0) color = CQ;
      else if (p < fUp) {                                   // spawning: a white pop that settles
        const k = p / Math.max(fUp, 1e-6);
        color = rgb(mix(STAGE.queued, STAGE.spawn, Math.min(1, k * 6)));
        if (!calm) s = 1 + 0.9 * (1 - ease(Math.min(1, k * 1.5)));
      } else if (p < 1) {                                   // inferring: turquoise, breathing
        const k = (p - fUp) / Math.max(1 - fUp, 1e-6);
        const base = mix(STAGE.spawn, STAGE.infer, Math.min(1, k * 5));
        const br = calm ? 1 : 0.8 + 0.2 * Math.sin(t / 160 + i * 1.7);
        color = rgb(mix(STAGE.queued, base, br));
      } else {                                              // torn down: settle to grey
        const k = Math.min(1, (p - 1) / 0.35), end = r[4] < 0 ? STAGE.fail : STAGE.done;
        color = k >= 1 ? (r[4] < 0 ? CF : CD) : rgb(mix(STAGE.infer, end, ease(k)));
      }
      g.fillStyle = color;
      if (s === 1) g.fillRect(cx, cy, side, side);
      else { const d = (side * s - side) / 2; g.fillRect(cx - d, cy - d, side * s, side * s); }
    }
    // time axis under the blocks
    g.fillStyle = muted; g.font = "10px Inter, system-ui, sans-serif"; g.textAlign = "left"; g.textBaseline = "alphabetic";
    for (let b = 0; b < sp.nb; b += 10) g.fillText(`${b}s`, ox + lay.bx[b], ch - 3);
    // legend / counters
    const now = performance.now();
    if (now - lifeAriaAt > 1000) {
      lifeAriaAt = now;
      lc.setAttribute("aria-label", `Capsule life cycle, one square per capsule: ${fmt(queued)} queued, ${fmt(spawning)} spawning, ${fmt(inferring)} inferring, ${fmt(done)} torn down${failed ? `, ${fmt(failed)} failed` : ""}.`);
    }
    const items = [["queued", queued, STAGE.queued], ["spawning", spawning, STAGE.spawn], ["inferring", inferring, STAGE.infer], ["torn down", done, STAGE.done]];
    const small = cw < 700, colW = cw / 4;
    items.forEach(([name, n, c], k) => {
      const x = k * colW;
      g.fillStyle = rgb(c); g.fillRect(x, 6, 12, 12);
      g.textAlign = "left"; g.textBaseline = "alphabetic";
      g.fillStyle = ink; g.font = `600 ${small ? 15 : 20}px ${mono}`; g.fillText(fmt(n), x + 20, 18);
      g.fillStyle = muted; g.font = `500 ${small ? 11 : 12}px Inter, system-ui, sans-serif`; g.fillText(name.toUpperCase(), x + 20, 35);
    });
    if (failed) { g.textAlign = "right"; g.fillStyle = rgb(STAGE.fail); g.font = "500 12px Inter, system-ui, sans-serif"; g.fillText(`${fmt(failed)} failed`, cw, 35); }
    g.textAlign = "left";
  }
  function redrawChart() {
    if (current.running || !$("summary").hidden) return;
    drawAxes();
    for (const k of Object.keys(RUN.waves)) if (current.done[k]) pathFor(RUN.waves[k].reject_rate, WAVES[k].hex, { width: k === current.wave ? 3.5 : 3 });
  }
  window.addEventListener("resize", () => { redrawChart(); if (!current.running) drawLife(current.wave, current.finalLifeT == null ? -1 : current.finalLifeT); });

  // Run time at which the last square of a wave has finished its (stretched) journey.
  function lifeEnd(w) {
    return Math.max(...RUN.waves[w].rows.map((r) => r[0] + Math.max(1, r[2] - r[0]) * SLOW)) + 50;
  }
  let lifeTail = 0;
  function finishLife(w) {
    const id = ++lifeTail, end = lifeEnd(w);
    (function step() {
      if (id !== lifeTail || current.wave !== w || current.running) return;   // a new wave started
      const t = elapsed();
      drawLife(w, t);
      if (t < end && !current.paused) requestAnimationFrame(step);
    })();
  }

  // ---------- playback ----------
  const current = { wave: "A", t0: 0, paused: false, pausedAt: 0, chain: [], done: {} };
  let speed = 1;
  function startWave(w, chain) {
    clearTimeout(current.timer); current.timer = null;
    $("summary").hidden = true; $("stage").hidden = false;
    lifeTail++; current.wave = w; current.chain = chain || []; current.paused = false; current.running = true; current.finalLifeT = null; current.lifeAll = false;
    current.t0 = performance.now();
    document.querySelectorAll("[data-wave]").forEach((b) => b.classList.toggle("on", b.dataset.wave === w));
    $("pause").textContent = "Pause";
    const d = RUN.waves[w];
    $("wave-line").innerHTML = `<b>${wv(w, WAVES[w].name)}</b> &middot; ${WAVES[w].what}`;
    $("of-total").textContent = fmt(d.capsules);
    requestAnimationFrame(frame);
  }
  function elapsed() { return current.paused ? current.pausedAt : (performance.now() - current.t0) * speed; }
  function frame() {
    if (!current.running) return;
    const w = current.wave, p = prepared[w], t = elapsed();
    const launched = countUpTo(p.launch, t), up = countUpTo(p.up, t), fails = countUpTo(p.fails, t);
    const nAns = countUpTo(p.answersT, t);
    $("launched").textContent = fmt(launched);
    $("up").textContent = fmt(up);
    $("answered").textContent = fmt(nAns);
    $("failed").textContent = fmt(fails); $("failed").classList.toggle("zero", fails === 0);
    $("clock").textContent = `${(Math.min(t, p.end) / 1000).toFixed(1)} s`;
    drawLife(w, t);
    // chart: finished waves faint, this wave live from the answers back so far
    drawAxes();
    for (const k of Object.keys(current.done)) if (k !== w) pathFor(RUN.waves[k].reject_rate, WAVES[k].hex, { opacity: 0.35, width: 2 });
    const n = [0, 0, 0, 0, 0, 0], rej = [0, 0, 0, 0, 0, 0];
    for (let i = 0; i < nAns; i++) { const a = p.answers[i]; n[a[1]]++; rej[a[1]] += a[2]; }
    pathFor(n.map((c, i) => (c ? rej[i] / c : null)), WAVES[w].hex, { width: 3.5 });
    legend(w);
    const finished = t >= p.end;
    $("score").innerHTML = finished
      ? `Individual accuracy <b>${(RUN.waves[w].accuracy * 100).toFixed(1)}%</b> &middot; distinct answer patterns <b>${RUN.waves[w].distinct_patterns}</b> (humans ${RUN.human_distinct_patterns})`
      : "";
    if (finished) {
      current.done[w] = true; current.running = false; current.finalLifeT = p.end + POP_MS;
      // the grid's journeys are stretched, so the last squares are still mid-way: keep animating until they are all torn down,
      // and hold the next wave (or the summary) until then
      const tail = lifeEnd(w) - t, hold = Math.max(2500 / Math.min(speed, 2), tail / speed + 400);
      finishLife(w);
      if (current.chain.length) { const next = current.chain.shift(); current.timer = setTimeout(() => startWave(next, current.chain), hold); return; }
      if (current.chainSummary) { current.chainSummary = false; current.timer = setTimeout(() => { current.timer = null; showSummary(); }, hold); }
      return;
    }
    if (!current.paused) requestAnimationFrame(frame);
  }
  function legend(w) {
    const items = [`<span><i class="dash"></i>humans (Twin-2K-500, n=${fmt(RUN.people)})</span>`];
    for (const k of Object.keys(RUN.waves)) if (k === w || current.done[k]) items.push(`<span><i style="background:${WAVES[k].hex}"></i>${WAVES[k].name}</span>`);
    $("legend").innerHTML = items.join("");
  }
  function showSummary() {
    $("stage").hidden = true; $("summary").hidden = false;
    document.querySelectorAll("[data-wave]").forEach((b) => b.classList.remove("on"));
    const total = Object.values(RUN.waves).reduce((s, d) => s + d.capsules, 0);
    $("sum-total").textContent = fmt(total);
    const SHORT = { A: "Llama 3.1 8B, no persona", B: "Llama 3.1 8B + persona", C: "Minitaur 8B, no persona" };
    let html = `<tr><th></th><th>Config (${fmt(RUN.waves.A.capsules)} capsules each)</th><th>All up</th><th>All back</th><th>At once</th><th>Failures</th><th>Accuracy</th></tr>`;
    for (const [k, d] of Object.entries(RUN.waves)) {
      html += `<tr><td class="big">${wv(k, k)}</td><td>${SHORT[k] || WAVES[k].what}</td>` +
        `<td class="big">${d.all_up_s.toFixed(0)} s</td><td>${d.wall_s.toFixed(0)} s</td>` +
        `<td>${d.mean_in_flight == null ? "" : Math.round(d.mean_in_flight)}</td>` +
        `<td class="big ok">${d.failed}</td><td>${(d.accuracy * 100).toFixed(1)}%</td></tr>`;
    }
    $("sum-table").innerHTML = html;
    // the chart with every line: the people and each wave's final reject rates
    const ss = $("sum-svg");
    drawAxes(ss);
    for (const [k, d] of Object.entries(RUN.waves)) pathFor(d.reject_rate, WAVES[k].hex, { width: 3 }, ss);
    $("sum-legend").innerHTML = [`<span><i class="dash"></i>humans (Twin-2K-500, n=${fmt(RUN.people)})</span>`]
      .concat(Object.keys(RUN.waves).map((k) => `<span><i style="background:${WAVES[k].hex}"></i>${WAVES[k].name}</span>`)).join("");
    const retried = Object.values(RUN.waves).reduce((s, d) => s + (d.first_attempt_refused || 0), 0);
    $("sum-note").innerHTML = `Every capsule is a separate sealed <code>mur run</code> answering one offer as one person. ` +
      `At once: the average number of capsules alive at the same time during the wave, from launch to answer (the launcher was set to 200; ` +
      (new Set(Object.values(RUN.waves).map((d) => d.peak_in_flight)).size === 1
        ? `every wave peaked at ${Object.values(RUN.waves)[0].peak_in_flight}`
        : Object.entries(RUN.waves).map(([k, d]) => `wave ${k} peaked at ${d.peak_in_flight}`).join(", ")) + `). ` +
      `Failures counts capsules without a valid answer after retries; ${fmt(retried)} launches were refused on their first attempt and retried. ` +
      `Accuracy: share of each person's six accept or reject answers that match what that person actually chose. ${labelHtml(RUN.label)}.`;
  }

  // Play all three, second click: every wave finished, all three lines on the chart, no summary page.
  function showAllFinished() {
    clearTimeout(current.timer); current.timer = null;
    current.running = false; current.paused = false; current.chain = []; current.chainSummary = false;
    current.allMode = "finished"; current.lifeAll = true;
    $("summary").hidden = true; $("stage").hidden = false;
    document.querySelectorAll("[data-wave]").forEach((b) => b.classList.remove("on"));
    $("play-all").classList.add("on");
    $("pause").textContent = "Pause";
    const keys = Object.keys(RUN.waves), ws = keys.map((k) => RUN.waves[k]), sum = (f) => ws.reduce((s, d) => s + f(d), 0);
    $("wave-line").innerHTML = "All three waves finished: " +
      keys.map((k) => `<b>${wv(k, WAVES[k].name)}</b>`).join(" &middot; ");
    $("launched").textContent = fmt(sum((d) => d.capsules));
    $("of-total").textContent = fmt(sum((d) => d.capsules));
    $("up").textContent = fmt(keys.reduce((s, k) => s + prepared[k].up.length, 0));
    $("answered").textContent = fmt(keys.reduce((s, k) => s + prepared[k].answers.length, 0));
    const fails = sum((d) => d.failed);
    $("failed").textContent = fmt(fails); $("failed").classList.toggle("zero", fails === 0);
    $("clock").textContent = `${(keys.reduce((s, k) => s + prepared[k].end, 0) / 1000).toFixed(1)} s`;
    current.wave = keys[keys.length - 1]; current.finalLifeT = prepared[current.wave].end + POP_MS; drawLife(current.wave, current.finalLifeT);
    drawAxes();
    for (const k of keys) pathFor(RUN.waves[k].reject_rate, WAVES[k].hex, { width: 3 });
    for (const k of keys) current.done[k] = true;
    legend(keys[keys.length - 1]);
    $("score").innerHTML = "Individual accuracy " +
      keys.map((k) => `${wv(k, k)} <b>${(RUN.waves[k].accuracy * 100).toFixed(1)}%</b>`).join(" &middot; ") +
      ` &middot; distinct answer patterns ${keys.map((k) => `${k} <b>${RUN.waves[k].distinct_patterns}</b>`).join(", ")} (humans ${RUN.human_distinct_patterns})`;
  }
  function startAll() {
    current.allMode = "playing"; $("play-all").classList.add("on");
    current.done = {}; current.chainSummary = true; startWave("A", ["B", "C"]);
  }
  function leaveAll() { current.allMode = null; $("play-all").classList.remove("on"); }

  // ---------- controls ----------
  document.querySelectorAll("[data-wave]").forEach((b) => b.addEventListener("click", () => { leaveAll(); current.done = {}; startWave(b.dataset.wave); }));
  // first click plays A, B, C; second click jumps to all three finished; a further click replays
  $("play-all").addEventListener("click", () => { if (current.allMode && current.allMode !== "finished") showAllFinished(); else startAll(); });
  $("show-summary").addEventListener("click", showSummary);
  $("pause").addEventListener("click", () => {
    if (!current.running) return;
    if (current.paused) { current.paused = false; current.t0 = performance.now() - current.pausedAt / speed; $("pause").textContent = "Pause"; requestAnimationFrame(frame); }
    else { current.pausedAt = elapsed(); current.paused = true; $("pause").textContent = "Resume"; }
  });
  $("speed").addEventListener("change", (e) => {
    const t = elapsed(); speed = Number(e.target.value); current.t0 = performance.now() - t / speed;
    const sb = $("speed-badge"); sb.hidden = speed === 1; sb.textContent = `${speed}× faster than recorded`;
  });
  document.addEventListener("keydown", (e) => {
    if (e.target.closest && e.target.closest("select, input, textarea")) return;  // keys belong to the control
    if (e.key === " ") {
      e.preventDefault();
      if (!$("about").hidden || current.timer) return;
      if (current.running) $("pause").click(); else startAll();
    }
    if (["1", "2", "3"].includes(e.key)) { leaveAll(); current.done = {}; startWave(["A", "B", "C"][Number(e.key) - 1]); }
    if (e.key === "s") showSummary();
  });
  // ---------- about tab ----------
  const ABOUT = {
    A: { prompt: "system: \"You are a participant in an economics experiment. Reply with exactly one word: accept or reject.\"\ntask:   <the offer text> Would you accept the offer ($X for the other person, $Y for you) or reject it ($0 for both)?\nanswer: accept | reject" },
    B: { prompt: "system: \"You are the person described in the profile. Answer as that person would. Reply with exactly one word: accept or reject.\"\ntask:   Profile: <the person's own words about themselves + Big Five scores>  <the offer text> Would you accept ... or reject it ($0 for both)?\nanswer: accept | reject" },
    C: { prompt: "prompt (transcript style):\n\"In this experiment, you will play the ultimatum game as the receiver. Another person was given $5 and proposes how to split it ... indicate your decision by pressing a key: P to accept, D to reject.\"\n\"The other person offers to keep $X for themselves and send you $Y. You press <<\"\n(the two key letters are swapped for half of the people)\nanswer: P | D" },
  };
  function pct(v) { return `${Math.round(v * 100)}%`; }
  function fillAbout() {
    const offers = RUN.offers_receiver_gets, h = RUN.human_reject_rate;
    let html = "";
    for (const [w, d] of Object.entries(RUN.waves)) {
      const a = ABOUT[w] || { prompt: "" };
      let t = `<table><tr><th>you get</th>${offers.map((o) => `<th>$${o}</th>`).join("")}</tr>`;
      t += `<tr><th>people</th>${h.map((v) => `<td>${pct(v)}</td>`).join("")}</tr>`;
      t += `<tr><th>${wv(w, `wave ${w}`)}</th>${d.reject_rate.map((v) => `<td>${pct(v)}</td>`).join("")}</tr></table>`;
      html += `<div class="wave-card"><h3>${wv(w, WAVES[w].name)}</h3><p>${WAVES[w].what}</p>` +
        `<div class="lbl">Prompt, in brief</div><code>${a.prompt.replace(/</g, "&lt;")}</code>` +
        `<div class="lbl">Share of offers rejected</div>${t}` +
        `<p>Individual accuracy <b>${(d.accuracy * 100).toFixed(1)}%</b> &middot; ${d.distinct_patterns} distinct patterns &middot; ${fmt(d.valid)} of ${fmt(d.capsules)} answered</p></div>`;
    }
    $("about-waves").innerHTML = html;
    $("about-hp").textContent = RUN.human_distinct_patterns;
    const acceptAll = h.reduce((s, r) => s + (1 - r), 0) / 6;
    const reject0 = (h.slice(0, 5).reduce((s, r) => s + (1 - r), 0) + h[5]) / 6;
    let b = "<tr><th>For scale</th><th>Individual accuracy</th></tr>";
    b += `<tr><td>Rule: accept everything except $0</td><td><b>${(reject0 * 100).toFixed(1)}%</b></td></tr>`;
    b += `<tr><td>Rule: always accept</td><td><b>${(acceptAll * 100).toFixed(1)}%</b></td></tr>`;
    for (const [w, d] of Object.entries(RUN.waves)) b += `<tr><td>${wv(w, `Wave ${w}: ${WAVES[w].what}`)}</td><td>${(d.accuracy * 100).toFixed(1)}%</td></tr>`;
    $("about-base").innerHTML = b;
  }
  document.querySelectorAll("[data-tab]").forEach((b) => b.addEventListener("click", () => {
    const about = b.dataset.tab === "about";
    document.querySelectorAll("[data-tab]").forEach((x) => x.classList.toggle("on", x === b));
    $("about").hidden = !about;
    $("stage").hidden = about || !$("summary").hidden;
    if (about) { $("summary").hidden = true; if (current.running && !current.paused) $("pause").click(); }
    document.querySelector("footer .controls").style.visibility = about ? "hidden" : "visible";
  }));
  fillAbout();

  $("source").innerHTML = labelHtml(RUN.label);
  // sizes from the loaded run (a local test run can be smaller than the full 2,058 people)
  $("sub-people").textContent = fmt(RUN.people);
  document.querySelectorAll(".per-wave").forEach((e) => { e.textContent = fmt(RUN.waves.A.capsules); });
  $("of-total").textContent = fmt(RUN.waves.A.capsules);

  // ---------- run picker: the two proof runs, then local runs newest first, named by their start time ----------
  const runName = (id) => {
    if (id === "proof") return "Single-host proof run";
    if (id === "multihost") return "Multi-host proof run";
    const m = id.match(/^(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z$/);
    const d = new Date(Date.UTC(+m[1], m[2] - 1, +m[3], +m[4], +m[5], +m[6]));
    return d.toLocaleString(undefined, { day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" });
  };
  const runSel = $("run-select");
  runSel.innerHTML = (window.RUN_CHOICES || ["proof"])
    .map((id) => `<option value="${id}"${id === (window.RUN_ID || "proof") ? " selected" : ""}>${runName(id)}</option>`).join("");
  runSel.addEventListener("change", () => { location.search = runSel.value === "proof" ? "" : "?run=" + runSel.value; });
  drawAxes(); legend("A"); drawLife("A", -1);
  $("wave-line").innerHTML = `Press <b>Play all three</b>, or a wave. Keys: 1 2 3, space, s.`;
})();
