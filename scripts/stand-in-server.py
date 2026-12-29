"""Plays GitHub for test-scripts.sh, so that installing can be checked without the real network.

Arguments: a folder with cert.pem and key.pem. Files are served from its "release" folder. What is written in its
"mode" file makes the server misbehave. Every request is noted in its "requests" file, its port in "port".
"""
import http.server
import pathlib
import ssl
import sys

folder = pathlib.Path(sys.argv[1])
repo = "/minhtu2501/video-editor/releases/"


class GitHub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        host, name = self.headers["Host"].split(":")[0], self.path.split("/")[-1]
        with open(folder / "requests", "a") as log:
            log.write(f"{host}{self.path}\n")
        mode = (folder / "mode").read_text().strip()
        if host == "github.com" and self.path == repo + "latest/download/" + name:
            self.redirect(f"https://github.com{repo}download/v1.0/{name}")
        elif host == "github.com" and self.path == repo + "download/v1.0/" + name:
            start = {"foreign": "https://example.com/", "unencrypted": "http://release-assets.githubusercontent.com/"}
            self.redirect(start.get(mode, "https://release-assets.githubusercontent.com/") + name)
        elif (folder / "release" / name).is_file():
            data = (folder / "release" / name).read_bytes()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data[:len(data) // 2] if mode == "cut off" and name.endswith(".zip") else data)
        else:
            self.send_error(404)

    def redirect(self, url):
        self.send_response(302)
        self.send_header("Location", url)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), GitHub)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(folder / "cert.pem", folder / "key.pem")
server.socket = context.wrap_socket(server.socket, server_side=True)
(folder / "port").write_text(str(server.server_port))
server.serve_forever()
