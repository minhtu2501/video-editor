"""Plays GitHub for test-scripts.sh, so that installing can be checked without the real network.

Arguments: a folder with cert.pem and key.pem, and the version of the latest release. Files are served from the folder's
"release" folder, the installer from its "install.sh" file. What is written in its "mode" file makes the server
misbehave. Every request is noted in its "requests" file, its port in "port".
"""
import http.server
import pathlib
import ssl
import sys

folder, version = pathlib.Path(sys.argv[1]), sys.argv[2]
repo = "/minhtu2501/video-editor/releases/"
storage = "https://release-assets.githubusercontent.com/"
# Where the latest release is said to be, and where a file of it is said to be stored.
wrong_release = {
    "of another project": f"https://github.com/other/video-editor/releases/tag/v{version}",
    "without a version": f"https://github.com{repo}tag/v{version}/../../../../other/video-editor",
    "not there yet": f"https://github.com{repo[:-1]}",
}
wrong_storage = {
    "foreign": "https://example.com/",
    "unencrypted": "http://release-assets.githubusercontent.com/",
    "from another project": f"https://github.com/other/video-editor/releases/download/v{version}/",
    "from another port": "https://release-assets.githubusercontent.com:444/",
    "with a login": "https://release-assets.githubusercontent.com@example.com/",
}


class GitHub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        host, name = self.headers["Host"].split(":")[0], self.path.split("/")[-1]
        with open(folder / "requests", "a") as log:
            log.write(f"{host}{self.path} {self.headers['User-Agent']}\n")
        mode = (folder / "mode").read_text().strip()
        if host == "raw.githubusercontent.com" and self.path == "/minhtu2501/video-editor/main/install.sh":
            data = (folder / "install.sh").read_bytes()
            if mode == "installer moved":
                self.redirect("https://example.com/install.sh", data)
            elif mode == "installer too long":
                self.send(data + b"\n" * 10_000_000, None)
            else:
                self.send(data, len(data) + (1 if mode == "installer cut off" else 0))
        elif host == "github.com" and self.path == repo + "latest":
            self.redirect(wrong_release.get(mode, f"https://github.com{repo}tag/v{version}"))
        elif host == "github.com" and self.path == repo + f"download/v{version}/" + name:
            self.redirect(wrong_storage.get(mode, storage) + name)
        elif host != "github.com" and (folder / "release" / name).is_file():
            data = (folder / "release" / name).read_bytes()
            if mode == "endless" and name.endswith(".sha256"):
                self.send(data + bytes(10_000_000), None)
            else:
                self.send(data[:len(data) // 2] if mode == "cut off" and name.endswith(".zip") else data, len(data))
        else:
            self.send_error(404)

    def send(self, data, promised):
        self.send_response(200)
        if promised is not None:
            self.send_header("Content-Length", str(promised))
        self.end_headers()
        self.wfile.write(data)

    def redirect(self, url, data=b""):
        self.send_response(302)
        self.send_header("Location", url)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), GitHub)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(folder / "cert.pem", folder / "key.pem")
server.socket = context.wrap_socket(server.socket, server_side=True)
(folder / "port").write_text(str(server.server_port))
server.serve_forever()
