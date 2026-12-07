#!/usr/bin/env python3
"""Minimal Subsonic fixture for UI tests: one album, three songs, synced lyrics.

    python3 MinidiscUITests/Fixtures/lyrics-fixture-server.py --port 18994 \
        --audio MinidiscTests/AudioFixtures/stream-cbr.mp3
"""
import argparse
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

ARTIST = {"id": "ar-1", "name": "Fixture Artist", "albumCount": 1, "coverArt": "al-1"}
TITLES = ["Track One", "Track Two", "Track Three"]
SONGS = [
    {"id": f"s-{n}", "parent": "al-1", "isDir": False, "title": title, "album": "Fixture Album", "albumId": "al-1",
     "artist": ARTIST["name"], "artistId": ARTIST["id"], "track": n, "coverArt": "al-1", "contentType": "audio/mpeg",
     "suffix": "mp3", "duration": 30, "type": "music", "isVideo": False}
    for n, title in enumerate(TITLES, start=1)
]
ALBUM = {"id": "al-1", "name": "Fixture Album", "artist": ARTIST["name"], "artistId": ARTIST["id"], "coverArt": "al-1",
         "songCount": len(SONGS), "duration": 30 * len(SONGS), "created": "2026-01-01T00:00:00Z", "year": 2026}


def lyrics(song_id):
    """15 synced lines, one every 0.4 s, so a 6 s song scrolls well past the first screen."""
    prefix = next((s["title"] for s in SONGS if s["id"] == song_id), "Line")
    lines = [{"start": i * 400, "value": f"{prefix} line {i}"} for i in range(15)]
    return [{"lang": "xxx", "synced": True, "offset": 0, "line": lines}]


class Handler(BaseHTTPRequestHandler):
    audio = b""

    def log_message(self, *args):
        pass

    def send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def ok(self, **payload):
        response = {"status": "ok", "version": "1.16.1", "type": "navidrome", "serverVersion": "0.53.3",
                    "openSubsonic": True}
        response.update(payload)
        self.send(200, {"subsonic-response": response})

    def do_GET(self):
        url = urlparse(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        endpoint = url.path.rsplit("/", 1)[-1].removesuffix(".view")
        if endpoint in ("stream", "download"):
            return self.send(200, self.audio, "audio/mpeg")
        if endpoint == "getCoverArt":
            return self.send(404, b"", "text/plain")
        if endpoint == "search3":
            words = (query.get("query") or "").strip('"').lower().split()
            hit = lambda text: words and all(w in text.lower() for w in words)
            return self.ok(searchResult3={
                "song": [s for s in SONGS if hit(f'{s["title"]} {s["artist"]} {s["album"]}')],
                "album": [ALBUM] if hit(f'{ALBUM["name"]} {ALBUM["artist"]}') else [],
                "artist": [ARTIST] if hit(ARTIST["name"]) else []})
        table = {
            "ping": {}, "getLicense": {"license": {"valid": True}},
            "getOpenSubsonicExtensions": {"openSubsonicExtensions": [{"name": "songLyrics", "versions": [1]}]},
            "getUser": {"user": {"username": "test", "streamRole": True, "downloadRole": True, "playlistRole": True,
                                 "coverArtRole": True, "scrobblingEnabled": True, "folder": [1]}},
            "getMusicFolders": {"musicFolders": {"musicFolder": [{"id": 1, "name": "Music"}]}},
            "getArtists": {"artists": {"ignoredArticles": "", "index": [{"name": "F", "artist": [ARTIST]}]}},
            "getIndexes": {"indexes": {"ignoredArticles": "", "index": [{"name": "F", "artist": [ARTIST]}]}},
            "getArtist": {"artist": dict(ARTIST, album=[ALBUM])},
            "getAlbumList2": {"albumList2": {"album": [ALBUM]}}, "getAlbumList": {"albumList": {"album": [ALBUM]}},
            "getAlbum": {"album": dict(ALBUM, song=SONGS)},
            "getSong": {"song": next((s for s in SONGS if s["id"] == query.get("id")), SONGS[0])},
            "getRandomSongs": {"randomSongs": {"song": SONGS}}, "getSongsByGenre": {"songsByGenre": {"song": []}},
            "getStarred2": {"starred2": {}}, "getStarred": {"starred": {}},
            "getPlaylists": {"playlists": {"playlist": []}}, "getGenres": {"genres": {"genre": []}},
            "getScanStatus": {"scanStatus": {"scanning": False, "count": len(SONGS)}},
            "getInternetRadioStations": {"internetRadioStations": {}}, "getNowPlaying": {"nowPlaying": {}},
            "getArtistInfo2": {"artistInfo2": {}}, "getAlbumInfo2": {"albumInfo": {}},
            "getTopSongs": {"topSongs": {"song": []}}, "getSimilarSongs2": {"similarSongs2": {"song": []}},
            "getLyricsBySongId": {"lyricsList": {"structuredLyrics": lyrics(query.get("id"))}},
            "getPlayQueue": {}, "savePlayQueue": {}, "scrobble": {}, "star": {}, "unstar": {},
        }
        if endpoint not in table:
            sys.stderr.write(f"fixture: unknown endpoint {endpoint}\n")
        return self.ok(**table.get(endpoint, {}))

    do_POST = do_GET


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18994)
    parser.add_argument("--audio", required=True)
    args = parser.parse_args()
    with open(args.audio, "rb") as f:
        audio = f.read()
    # Repeat the ~6 s clip so a song does not end while a test looks at it (ID3 tag kept only once).
    tag = 10 + sum((b & 0x7F) << (7 * (3 - i)) for i, b in enumerate(audio[6:10])) if audio[:3] == b"ID3" else 0
    frames = audio[tag:]
    Handler.audio = audio + frames * 4
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"lyrics fixture on 127.0.0.1:{args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
