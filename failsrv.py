"""Stands in for the API on port 8010 and refuses every request.

The point is the timestamps: the phone's poll interval is only visible from
the outside as the gap between one request and the next, and the app has to
believe the server is genuinely failing (500, not 401 -- a 401 signs the nurse
out instead of backing off).
"""
import http.server, time, sys

t0 = time.time()
last = [None]


class H(http.server.BaseHTTPRequestHandler):
    def _log(self):
        now = time.time()
        gap = "" if last[0] is None else "  (+%.1fs)" % (now - last[0])
        last[0] = now
        print("%7.1fs  %-28s%s" % (now - t0, self.path[:28], gap), flush=True)

    def do_GET(self):
        self._log()
        self.send_response(500)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"no")

    do_POST = do_GET

    def log_message(self, *a):
        pass


http.server.HTTPServer(("0.0.0.0", 8010), H).serve_forever()
