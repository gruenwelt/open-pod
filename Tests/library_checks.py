"""Run with python3 Tests/library_checks.py. Uses a loopback-only fake server."""
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import tempfile
import threading
from urllib.parse import parse_qs, urlsplit

counts = Counter()
songs = [dict(id=str(i), created="2026-01-01T00:00:00Z") for i in range(649)]
songs[0].update(starred="yes", played="2026-01-02T00:00:00Z", playCount=2)


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        op = Path(url.path).stem
        counts[op] += 1
        result = dict(status="ok")
        if op == "search3":
            if counts[op] > 2:
                self.send_error(503)
                return
            start = int(parse_qs(url.query)["songOffset"][0])
            result["searchResult3"] = dict(song=songs[start:start+500])
        elif op == "getPlaylists":
            result["playlists"] = dict(playlist=[dict(id="one")])
        elif op == "getPlaylist":
            result["playlist"] = dict(entry=songs[:1])
        elif op == "getInternetRadioStations":
            result["internetRadioStations"] = dict(internetRadioStation=[
                dict(id="radio", name="Station", streamUrl="https://example.invalid")])
        elif op != "unstar":
            self.send_error(404)
            return
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps({"subsonic-response":result}).encode())


with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1",0), Fixture) as http:
    executable = Path(tmp)/"check"
    subprocess.run(["xcrun","swiftc","OpenPod/Server.swift","OpenPod/DemoLibrary.swift",
                    "OpenPod/StationDirectory.swift","OpenPod/Routes.swift",
                    "Tests/LibraryChecks.swift","-o",executable], check=True,
                   cwd=Path(__file__).resolve().parents[1])
    threading.Thread(target=http.serve_forever,daemon=True).start()
    subprocess.run([executable,f"http://127.0.0.1:{http.server_port}"],check=True)
    assert counts == dict(search3=3,getPlaylists=2,getPlaylist=1,getInternetRadioStations=1,unstar=1), counts
    print("PASS 649 songs, repeated browsing, restart, isolation, favorites and failed refresh", counts)
