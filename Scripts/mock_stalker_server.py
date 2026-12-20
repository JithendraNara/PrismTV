#!/usr/bin/env python3
"""
Local mock Stalker / Ministra portal server for PrismTV end-to-end verification.

Implements:
  - /portal.php and /server/load.php
  - Cookie: mac=... validation + Authorization: Bearer <token> enforcement
    (returns HTTP 200 plain text "Authorization failed." when missing/invalid)
  - handshake, get_profile, get_main_info, get_events (watchdog)
  - Live TV: get_genres, get_all_channels, get_ordered_list, get_epg_info, get_short_epg, create_link
  - Movies (VOD): get_categories, get_ordered_list, create_link
  - Series: get_categories, get_ordered_list (shows, seasons, episodes), create_link
  - Radio: get_ordered_list, create_link
  - Real FFmpeg-generated H.264+AAC MPEG-TS and MP4 test streams served with HTTP Range support
"""

import argparse
import base64
import json
import os
import re
import shutil
import subprocess
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

MEDIA_DIR = "/tmp/prismtv_mock_media"
VOD_MP4_PATH = os.path.join(MEDIA_DIR, "vod_sample_v2.mp4")
ISSUED_TOKENS = {}


def ffmpeg_bin() -> str:
    ffmpeg = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
    if not os.path.exists(ffmpeg):
        raise RuntimeError("ffmpeg not found; install ffmpeg via Homebrew to generate test streams.")
    return ffmpeg


def ensure_sample_media():
    os.makedirs(MEDIA_DIR, exist_ok=True)
    ffmpeg = ffmpeg_bin()

    if not os.path.exists(VOD_MP4_PATH):
        subprocess.run(
            [
                ffmpeg,
                "-y",
                "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=30",
                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=30",
                "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                "-g", "60", "-keyint_min", "60", "-sc_threshold", "0",
                "-force_key_frames", "expr:gte(t,n_forced*2)",
                "-c:a", "aac", "-b:a", "128k",
                "-movflags", "+faststart",
                VOD_MP4_PATH,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )


def parse_mac_from_cookie(cookie_header: str) -> str:
    if not cookie_header:
        return ""
    for part in cookie_header.split(";"):
        part = part.strip()
        if part.lower().startswith("mac="):
            return unquote(part.split("=", 1)[1]).strip().upper()
    return ""


def make_handler(host_url: str):
    now = int(time.time())
    half_hour = (now // 1800) * 1800

    live_genres = [
        {"id": "*", "title": "All", "alias": "all"},
        {"id": "10", "title": "News & World", "alias": "news"},
        {"id": "20", "title": "Science & Space", "alias": "science"},
        {"id": "30", "title": "Sports", "alias": "sports"},
    ]

    live_channels = [
        {
            "id": "101",
            "number": "1",
            "name": "Prism News 4K",
            "cmd": "ffrt http://localhost/ch/101_",
            "tv_genre_id": "10",
            "use_http_tmp_link": "1",
            "hd": "1",
            "logo": "",
        },
        {
            "id": "102",
            "number": "2",
            "name": "Orbital Science FHD",
            "cmd": "ffrt http://localhost/ch/102_",
            "tv_genre_id": "20",
            "use_http_tmp_link": "1",
            "hd": "1",
            "logo": "",
        },
        {
            "id": "103",
            "number": "3",
            "name": "Arena Sports HD",
            "cmd": f"ffrt {host_url}/media/live.ts",
            "tv_genre_id": "30",
            "use_http_tmp_link": "0",
            "hd": "1",
            "logo": "",
        },
    ]

    epg_map = {
        "101": [
            {
                "id": "e101-1",
                "ch_id": "101",
                "name": "Evening World Briefing",
                "descr": "Live global headlines, markets, and technology desk coverage.",
                "start_timestamp": half_hour,
                "stop_timestamp": half_hour + 3600,
            },
            {
                "id": "e101-2",
                "ch_id": "101",
                "name": "Nightline Special Report",
                "descr": "In-depth reporting on science, climate, and engineering.",
                "start_timestamp": half_hour + 3600,
                "stop_timestamp": half_hour + 7200,
            },
        ],
        "102": [
            {
                "id": "e102-1",
                "ch_id": "102",
                "name": "Deep Space Telemetry Live",
                "descr": "Real-time mission feeds and observatory imagery.",
                "start_timestamp": half_hour,
                "stop_timestamp": half_hour + 5400,
            },
        ],
        "103": [
            {
                "id": "e103-1",
                "ch_id": "103",
                "name": "Championship Matchday Live",
                "descr": "Pre-game analysis and live stadium broadcast.",
                "start_timestamp": half_hour,
                "stop_timestamp": half_hour + 7200,
            },
        ],
    }

    vod_categories = [
        {"id": "*", "title": "All", "alias": "all"},
        {"id": "100", "title": "Sci-Fi", "alias": "scifi"},
        {"id": "101", "title": "Documentaries", "alias": "docs"},
    ]

    vod_items = [
        {
            "id": "5001",
            "name": "Orbital Horizon",
            "description": "A test film demonstrating native hardware-accelerated playback and resume progress.",
            "year": "2026",
            "director": "Prism Studios",
            "actors": "Sample Cast",
            "genres_str": "Sci-Fi",
            "rating_imdb": "8.6",
            "time": "12",
            "category_id": "100",
            "cmd": "/media/vod/5001.mp4",
            "is_series": "0",
        },
        {
            "id": "5002",
            "name": "Signal & Glass (Mini-Series)",
            "description": "A VOD-embedded mini-series with three episodes.",
            "year": "2026",
            "genres_str": "Documentary",
            "rating_imdb": "8.2",
            "category_id": "101",
            "cmd": "/media/vod/5002.mp4",
            "is_series": "1",
            "series": [1, 2, 3],
        },
    ]

    series_categories = [
        {"id": "*", "title": "All", "alias": "all"},
        {"id": "200", "title": "Drama", "alias": "drama"},
    ]

    series_items = [
        {
            "id": "7001",
            "name": "Meridian Station",
            "description": "Multi-season test series using standard Stalker series seasons & episodes.",
            "year": "2026",
            "genres_str": "Sci-Fi Drama",
            "rating_imdb": "8.9",
            "category_id": "200",
            "cmd": "/media/series/7001",
            "is_series": "1",
        },
    ]

    radio_items = [
        {
            "id": "901",
            "number": "1",
            "name": "Prism Synth FM",
            "cmd": f"ffrt {host_url}/media/vod.mp4",
            "use_http_tmp_link": "0",
        },
    ]

    class StalkerMockHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def send_json(self, payload, status=200):
            body = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def send_text(self, text, status=200):
            body = text.encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def serve_file(self, path: str, content_type: str):
            size = os.path.getsize(path)
            range_hdr = self.headers.get("Range")
            start = 0
            end = size - 1
            status = 200
            if range_hdr:
                m = re.match(r"bytes=(\d*)-(\d*)", range_hdr)
                if m:
                    if m.group(1):
                        start = int(m.group(1))
                    if m.group(2):
                        end = min(int(m.group(2)), size - 1)
                    status = 206

            length = max(0, end - start + 1)
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(length))
            if status == 206:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.end_headers()

            if self.command == "HEAD":
                return
            with open(path, "rb") as f:
                f.seek(start)
                remaining = length
                while remaining > 0:
                    chunk = f.read(min(65536, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)

        def serve_live_mpegts(self):
            self.send_response(200)
            self.send_header("Content-Type", "video/mp2t")
            self.send_header("Cache-Control", "no-cache, no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            if self.command == "HEAD":
                return

            proc = subprocess.Popen(
                [
                    ffmpeg_bin(),
                    "-hide_banner", "-loglevel", "error",
                    "-re", "-stream_loop", "-1",
                    "-i", VOD_MP4_PATH,
                    "-c", "copy",
                    "-bsf:v", "h264_mp4toannexb",
                    "-mpegts_flags", "+resend_headers",
                    "-f", "mpegts",
                    "pipe:1",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
            try:
                assert proc.stdout is not None
                while True:
                    chunk = proc.stdout.read(32768)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()

        def do_HEAD(self):
            parsed = urlparse(self.path)
            if parsed.path == "/media/live.ts":
                self.serve_live_mpegts()
            elif parsed.path == "/media/vod.mp4":
                self.serve_file(VOD_MP4_PATH, "video/mp4")
            else:
                self.send_text("Not Found", status=404)

        def do_GET(self):
            parsed = urlparse(self.path)
            if parsed.path == "/media/live.ts":
                self.serve_live_mpegts()
                return
            if parsed.path == "/media/vod.mp4" or parsed.path.startswith("/timeshift/"):
                self.serve_file(VOD_MP4_PATH, "video/mp4")
                return
            if parsed.path.startswith("/live/") and parsed.path.endswith(".ts"):
                self.serve_live_mpegts()
                return
            if parsed.path.startswith("/movie/") or parsed.path.startswith("/series/"):
                self.serve_file(VOD_MP4_PATH, "video/mp4")
                return

            if parsed.path == "/playlist.m3u":
                m3u = (
                    f'#EXTM3U x-tvg-url="{host_url}/xmltv.php" catchup="flussonic"\n'
                    f'#EXTINF:-1 tvg-id="prism.news" tvg-name="Prism News 4K" group-title="News & World" catchup-days="3",Prism News 4K\n'
                    f"{host_url}/media/live.ts\n"
                    f'#EXTINF:-1 tvg-id="orbital.sci" tvg-name="Orbital Science FHD" group-title="Science & Space",Orbital Science FHD\n'
                    f"{host_url}/media/live.ts\n"
                    f'#EXTINF:-1 tvg-id="prism.movie" group-title="Movies",Prism Test Feature (2025)\n'
                    f"{host_url}/media/vod.mp4\n"
                )
                self.send_text(m3u, status=200)
                return

            if parsed.path == "/xmltv.php":
                t0 = datetime.fromtimestamp(half_hour, tz=timezone.utc).strftime("%Y%m%d%H%M%S +0000")
                t1 = datetime.fromtimestamp(half_hour + 3600, tz=timezone.utc).strftime("%Y%m%d%H%M%S +0000")
                xml = (
                    '<?xml version="1.0" encoding="UTF-8"?>\n'
                    "<tv>\n"
                    '  <channel id="prism.news"><display-name>Prism News 4K</display-name></channel>\n'
                    f'  <programme start="{t0}" stop="{t1}" channel="prism.news">\n'
                    "    <title>Global Evening Report</title>\n"
                    "    <desc>Live international broadcast test feed.</desc>\n"
                    "  </programme>\n"
                    "</tv>\n"
                )
                body = xml.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/xml; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            if parsed.path == "/player_api.php":
                xq = {k: v[0] for k, v in parse_qs(parsed.query).items()}
                xaction = xq.get("action")
                if not xaction:
                    self.send_json({
                        "user_info": {
                            "username": xq.get("username", "demo"),
                            "auth": 1,
                            "status": "Active",
                            "exp_date": str(now + 86400 * 365),
                            "active_cons": "0",
                            "max_connections": "4",
                        },
                        "server_info": {
                            "url": urlparse(host_url).hostname or "127.0.0.1",
                            "port": str(urlparse(host_url).port or 18089),
                            "server_protocol": "http",
                            "timezone": "UTC",
                        },
                    })
                    return
                if xaction == "get_live_categories":
                    self.send_json([{"category_id": g["id"], "category_name": g["title"]} for g in live_genres if g["id"] != "*"])
                    return
                if xaction == "get_live_streams":
                    self.send_json([
                        {
                            "stream_id": int(c["id"]),
                            "num": int(c["number"]),
                            "name": c["name"],
                            "category_id": c["tv_genre_id"],
                            "epg_channel_id": "prism.news",
                            "tv_archive": 1,
                            "tv_archive_duration": 3,
                        }
                        for c in live_channels
                    ])
                    return
                if xaction == "get_vod_categories":
                    self.send_json([{"category_id": c["id"], "category_name": c["title"]} for c in vod_categories if c["id"] != "*"])
                    return
                if xaction == "get_vod_streams":
                    self.send_json([
                        {
                            "stream_id": int(v["id"]),
                            "name": v["name"],
                            "category_id": v["category_id"],
                            "container_extension": "mp4",
                        }
                        for v in vod_items
                    ])
                    return
                if xaction in ("get_short_epg", "get_simple_data_table"):
                    title_b64 = base64.b64encode(b"Prism Evening News").decode("ascii")
                    desc_b64 = base64.b64encode(b"Mock catch-up enabled broadcast.").decode("ascii")
                    self.send_json({
                        "epg_listings": [
                            {
                                "id": "xt-past-1",
                                "title": title_b64,
                                "description": desc_b64,
                                "start_timestamp": str(half_hour - 3600),
                                "stop_timestamp": str(half_hour),
                                "has_archive": 1,
                            }
                        ]
                    })
                    return
                self.send_json([])
                return

            if parsed.path not in ("/portal.php", "/server/load.php"):
                self.send_text("Not Found", status=404)
                return

            q = {k: v[0] for k, v in parse_qs(parsed.query).items()}
            req_type = q.get("type", "")
            action = q.get("action", "")
            mac = parse_mac_from_cookie(self.headers.get("Cookie", ""))

            if req_type == "stb" and action == "handshake":
                if not mac:
                    self.send_text("Authorization failed.", status=200)
                    return
                existing = q.get("token", "").strip()
                token = existing if existing and existing == ISSUED_TOKENS.get(mac) else f"PRISMTOK{abs(hash(mac)) % 1000000:06d}"
                ISSUED_TOKENS[mac] = token
                self.send_json({"js": {"token": token, "random": "abcdef0123456789"}})
                return

            if req_type == "stb" and action == "get_profile":
                self.send_json({
                    "js": {
                        "id": "1",
                        "mac": mac,
                        "status": 0,
                        "watchdog_timeout": 120,
                    }
                })
                return

            # Enforce Bearer token on all protected actions (returning HTTP 200 plain text on failure!)
            auth = self.headers.get("Authorization", "")
            expected = ISSUED_TOKENS.get(mac)
            if not expected or auth != f"Bearer {expected}":
                self.send_text("Authorization failed.", status=200)
                return

            if req_type == "account_info" and action == "get_main_info":
                self.send_json({
                    "js": {
                        "mac": mac,
                        "phone": "2028-12-31",
                        "tariff_plan": "PrismTV Local Test Plan",
                        "status": "Active",
                    }
                })
                return

            if req_type == "watchdog" and action == "get_events":
                self.send_json({"js": {"data": {"msgs": 0}}})
                return

            if req_type == "tv_archive" and action == "create_link":
                self.send_json({"js": {"cmd": f"ffmpeg {host_url}/media/vod.mp4"}})
                return

            if req_type == "epg" and action == "get_simple_data_table":
                ch_id = q.get("ch_id", "101")
                self.send_json({"js": {"total_items": len(epg_map.get(ch_id, [])), "data": epg_map.get(ch_id, [])}})
                return

            if req_type == "itv":
                if action == "get_genres":
                    self.send_json({"js": live_genres})
                    return
                if action == "get_all_channels":
                    self.send_json({"js": {"data": live_channels}})
                    return
                if action == "get_ordered_list":
                    genre = q.get("genre", "*")
                    filtered = [c for c in live_channels if genre == "*" or c["tv_genre_id"] == genre]
                    self.send_json({"js": {"total_items": len(filtered), "max_page_items": 14, "data": filtered}})
                    return
                if action == "get_epg_info":
                    self.send_json({"js": {"data": epg_map}})
                    return
                if action == "get_short_epg":
                    ch_id = q.get("ch_id", "")
                    self.send_json({"js": epg_map.get(ch_id, [])})
                    return
                if action == "create_link":
                    self.send_json({"js": {"cmd": f"ffrt {host_url}/media/live.ts"}})
                    return

            if req_type == "vod":
                if action == "get_categories":
                    self.send_json({"js": vod_categories})
                    return
                if action == "get_ordered_list":
                    cat = q.get("category", "*")
                    search = q.get("search", "").lower()
                    filtered = [
                        v for v in vod_items
                        if (cat == "*" or v["category_id"] == cat)
                        and (not search or search in v["name"].lower())
                    ]
                    self.send_json({"js": {"total_items": len(filtered), "max_page_items": 14, "data": filtered}})
                    return
                if action == "create_link":
                    self.send_json({"js": {"cmd": f"ffmpeg {host_url}/media/vod.mp4"}})
                    return

            if req_type == "series":
                if action == "get_categories":
                    self.send_json({"js": series_categories})
                    return
                if action == "get_ordered_list":
                    movie_id = q.get("movie_id")
                    season_id = q.get("season_id", "0")
                    if movie_id and season_id == "0":
                        self.send_json({
                            "js": {
                                "total_items": 1,
                                "max_page_items": 14,
                                "data": [
                                    {"id": "s1", "name": "Season 1", "season_number": 1, "cmd": "/media/series/7001/s1"},
                                ],
                            }
                        })
                        return
                    if movie_id and season_id != "0":
                        self.send_json({
                            "js": {
                                "total_items": 2,
                                "max_page_items": 14,
                                "data": [
                                    {"id": "ep1", "name": "Pilot: First Signal", "series_number": 1, "cmd": "/media/series/7001/s1e1", "time": "45"},
                                    {"id": "ep2", "name": "Refraction", "series_number": 2, "cmd": "/media/series/7001/s1e2", "time": "48"},
                                ],
                            }
                        })
                        return
                    self.send_json({"js": {"total_items": len(series_items), "max_page_items": 14, "data": series_items}})
                    return

            if req_type == "radio":
                if action == "get_ordered_list":
                    self.send_json({"js": {"total_items": len(radio_items), "max_page_items": 14, "data": radio_items}})
                    return
                if action == "create_link":
                    self.send_json({"js": {"cmd": f"{host_url}/media/vod.mp4"}})
                    return

            self.send_json({"js": []})

    return StalkerMockHandler


def main():
    parser = argparse.ArgumentParser(description="PrismTV Local Mock Stalker Portal Server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18089)
    args = parser.parse_args()

    ensure_sample_media()
    host_url = f"http://{args.host}:{args.port}"
    server = ThreadingHTTPServer((args.host, args.port), make_handler(host_url))
    print(f"PrismTV Mock Stalker Portal running at {host_url}/c/ (MAC: 00:1A:79:12:34:56)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
