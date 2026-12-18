import json
import os
from http.server import BaseHTTPRequestHandler, HTTPServer

REQUEST_COUNT = {"/health": 0, "/info": 0, "/metrics": 0}

class SecurityHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in REQUEST_COUNT:
            REQUEST_COUNT[self.path] += 1

        if self.path == "/health":
            self._respond(200, {"status": "healthy"})
        elif self.path == "/info":
            try:
                with open("/test-write", "w") as f:
                    f.write("test")
                fs_status = "writable (INSECURE)"
            except OSError:
                fs_status = "read-only (HARDENED)"

            self._respond(200, {
                "uid": os.getuid(),
                "gid": os.getgid(),
                "root_fs": fs_status
            })
        elif self.path == "/metrics":
            lines = [
                "# HELP sec_app_requests_total Total HTTP requests by path",
                "# TYPE sec_app_requests_total counter",
            ]
            for path, count in REQUEST_COUNT.items():
                lines.append(f'sec_app_requests_total{{path="{path}"}} {count}')
            body = ("\n".join(lines) + "\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4")
            self.end_headers()
            self.wfile.write(body)
        else:
            self._respond(404, {"error": "not found"})

    def _respond(self, code, payload):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(payload).encode())

if __name__ == "__main__":
    HTTPServer(("0.0.0.0", 8080), SecurityHandler).serve_forever()
