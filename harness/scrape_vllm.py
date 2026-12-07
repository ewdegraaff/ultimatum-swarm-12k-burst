#!/usr/bin/env python3
"""Record a vLLM server's /metrics once a second to a jsonl file, until killed.

Usage: scrape_vllm.py URL OUT.jsonl [--every 1.0]      e.g. http://127.0.0.1:8000/metrics
Keeps every `vllm:` sample as {"t": epoch, "m": {"name{labels}": value}} so the prefix cache hit rate
(vllm:prefix_cache_hits_total / vllm:prefix_cache_queries_total), requests running and waiting, and
prompt tokens can be read afterwards. Names differ between vLLM versions, so nothing is filtered by name
beyond the `vllm:` prefix.
"""
import json, sys, time, urllib.request

url, out = sys.argv[1], sys.argv[2]
every = float(sys.argv[sys.argv.index("--every") + 1]) if "--every" in sys.argv else 1.0
with open(out, "a") as f:
    while True:
        t = time.time()
        try:
            txt = urllib.request.urlopen(url, timeout=5).read().decode()
            m = {}
            for line in txt.splitlines():
                if line.startswith("vllm:"):
                    k, _, v = line.rpartition(" ")
                    try:
                        m[k] = float(v)
                    except ValueError:
                        pass
            f.write(json.dumps({"t": t, "m": m}) + "\n"); f.flush()
        except Exception as e:
            f.write(json.dumps({"t": t, "err": str(e)}) + "\n"); f.flush()
        time.sleep(max(0.0, every - (time.time() - t)))
