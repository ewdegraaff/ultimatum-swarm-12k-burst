#!/usr/bin/env python3
"""Stub OpenAI compatible upstream. STUB: it does no inference, it only proves the plumbing.

Serves /v1/chat/completions and /v1/completions. Answers "accept" or "reject" from a hash of the
request, or a fixed answer with --answer. Appends one JSON line per request to --log with the
arrival time, so the launcher can compute time to first model request.

Usage: stub_openai.py --port 8801 --log stub.jsonl [--answer accept] [--delay 0]
"""
import argparse, hashlib, json, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        body = json.dumps({"object": "list", "data": [{"id": "stub"}]}).encode()
        self.send_response(200); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)

    def do_POST(self):
        t = time.time()
        raw = self.rfile.read(int(self.headers.get("content-length", 0)))
        try:
            req = json.loads(raw)
        except Exception:
            req = {}
        text = json.dumps(req.get("messages") or req.get("prompt") or "")
        ans = A.answer or ("accept" if hashlib.sha256(text.encode()).digest()[0] % 3 else "reject")
        if A.delay:
            time.sleep(A.delay)
        chat = self.path.endswith("/chat/completions")
        choice = {"index": 0, "finish_reason": "stop"}
        if chat:
            choice["message"] = {"role": "assistant", "content": ans}
        else:
            choice["text"] = ans
        out = {"id": "stub", "object": "chat.completion" if chat else "text_completion",
               "model": req.get("model", "stub"), "choices": [choice],
               "usage": {"prompt_tokens": len(text) // 4, "completion_tokens": 1}}
        body = json.dumps(out).encode()
        with open(A.log, "a") as f:
            f.write(json.dumps({"t": t, "path": self.path, "model": req.get("model"), "bytes": len(raw)}) + "\n")
        self.send_response(200); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)


ap = argparse.ArgumentParser()
ap.add_argument("--port", type=int, default=8801); ap.add_argument("--log", default="stub.jsonl")
ap.add_argument("--answer", default=None); ap.add_argument("--delay", type=float, default=0)
A = ap.parse_args()

if __name__ == "__main__":
    ThreadingHTTPServer.request_queue_size = 4096
    ThreadingHTTPServer(("127.0.0.1", A.port), H).serve_forever()
