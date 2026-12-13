"""Offline checks for the release gateway. Run python3 -m unittest discover -s tests."""
import gzip
import io
import runpy
import unittest
import urllib.error
import urllib.request
from email.message import Message
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest.mock import Mock, patch


gateway = runpy.run_path(str(Path(__file__).resolve().parents[1] / "static.py"), init_globals={
    "ThreadingHTTPServer": ThreadingHTTPServer,
    "urllib": urllib,
    "PREFIX": "",
    "SKIP_HEADERS": {"connection", "content-encoding", "transfer-encoding", "www-authenticate"},
})
serve_static = gateway["serve_static"]
JS = "chunk-vendors.5812de41bb772ce6.bundle.js"
CSS = "css/main.0123abcd.css"
SOURCE = b"/* contents of current release */\n" * 50
GZ = gzip.compress(SOURCE, mtime=0)


class Object(io.BufferedReader):
    def __init__(self, data, mime="application/octet-stream"):
        super().__init__(io.BytesIO(data))
        self.status = 200
        self.headers = Message()
        self.headers["Content-Type"] = mime
        self.headers["Content-Length"] = str(len(data))
        self.headers["ETag"] = '"object"'
        self.headers["Accept-Ranges"] = "bytes"


def missing(status=404):
    return urllib.error.HTTPError("https://storage.invalid/", status, "Missing", {}, io.BytesIO())


class StaticTests(unittest.TestCase):
    def serve(self, key, objects, encodings=("gzip",), *, head=False, status=200):
        handler = Mock(headers=Message(), wfile=io.BytesIO())
        for value in encodings:
            handler.headers["Accept-Encoding"] = value
        headers = Message()
        handler.send_header.side_effect = headers.add_header
        fetch = Mock(side_effect=list(objects.values()))
        with patch.dict(serve_static.__globals__, fetch=fetch):
            serve_static(handler, key, send_body=not head)
        self.assertEqual([call.args[0] for call in fetch.call_args_list], list(objects))
        for obj in objects.values():
            if isinstance(obj, Object):
                self.assertTrue(obj.closed)
        if status != 200:
            handler.send_error.assert_called_once_with(status)
            handler.send_response.assert_not_called()
            return
        handler.send_error.assert_not_called()
        handler.send_response.assert_called_once_with(200)
        handler.end_headers.assert_called_once()
        body = handler.wfile.getvalue()
        self.assertRegex(headers["Server-Timing"], r"origin;dur=\d+\.\d+")
        if head:
            self.assertEqual(body, b"")
        else:
            self.assertEqual(headers.get_all("Content-Length"), [str(len(body))])
        return headers, body

    def test_ingress_burst(self):
        self.assertGreaterEqual(gateway["StaticServer"].request_queue_size, 150)

    def test_precompressed_script_and_style(self):
        for key, mime in ((JS, "text/javascript"), (CSS, "text/css"), ("js/game.090a3677.js", "text/javascript")):
            with self.subTest(key=key):
                headers, body = self.serve(key, {key + ".gz": Object(GZ)}, ("br", "GZip; q=0.8"))
                self.assertEqual(body, GZ)
                self.assertEqual(headers.get_all("Content-Type"), [mime])
                self.assertEqual(headers.get_all("Content-Encoding"), ["gzip"])
                self.assertEqual(headers.get_all("Vary"), ["Accept-Encoding"])
                self.assertNotIn("Accept-Ranges", headers)

    def test_prefer_explicit_gzip_directive_over_wildcard(self):
        for encodings in ((), ("br",), ("gzip;q=0, *",), ("*", "gzip;q=0"), ("*;q=0",), ("gzip;q=bad",)):
            with self.subTest(encodings=encodings):
                headers, body = self.serve(JS, {JS: Object(SOURCE, "text/javascript")}, encodings)
                self.assertEqual(body, SOURCE)
                self.assertNotIn("Content-Encoding", headers)
                self.assertEqual(headers.get_all("Vary"), ["Accept-Encoding"])
        headers, body = self.serve(JS, {JS + ".gz": Object(GZ)}, ("br, *;q=0.4",))
        self.assertEqual(body, GZ)
        self.assertEqual(headers["Content-Encoding"], "gzip")

    def test_missing_or_non_gzip_sidecar_uses_current_source(self):
        for invalid in (missing(403), missing(), Object(b"<html>not gzip</html>", "text/html")):
            with self.subTest(sidecar=invalid):
                headers, body = self.serve(JS, {JS + ".gz": invalid, JS: Object(SOURCE)})
                self.assertEqual(gzip.decompress(body), SOURCE)
                self.assertEqual(headers["Content-Encoding"], "gzip")
                self.assertEqual(headers["Content-Type"], "text/javascript")
                self.assertNotIn("ETag", headers)

    def test_mutable_style_never_reads_sidecar(self):
        headers, body = self.serve("app.css", {"app.css": Object(SOURCE)})
        self.assertEqual(gzip.decompress(body), SOURCE)
        self.assertEqual(headers["Content-Type"], "text/css")
        self.assertEqual(headers["Vary"], "Accept-Encoding")

    def test_head_matches_get_without_response_body(self):
        for key in (JS, "app.css"):
            with self.subTest(key=key):
                def objects():
                    return {JS + ".gz": Object(GZ)} if key == JS else {key: Object(SOURCE)}
                get_headers, _ = self.serve(key, objects())
                head_headers, _ = self.serve(key, objects(), head=True)
                for name in ("Content-Length", "Content-Encoding", "Content-Type", "Vary"):
                    self.assertEqual(head_headers.get_all(name), get_headers.get_all(name))

    def test_spa_fallback_keeps_html(self):
        html = b"<!doctype html>"
        headers, body = self.serve(JS, {
            JS + ".gz": missing(), JS: missing(), "index.html": Object(html, "text/html"),
        })
        self.assertEqual(body, html)
        self.assertEqual(headers["Content-Type"], "text/html")
        self.assertNotIn("Content-Encoding", headers)

    def test_errors_do_not_become_spa_success(self):
        self.serve("index.html", {"index.html": missing()}, status=404)
        self.serve("logo.png", {"logo.png": missing(503)}, status=503)
        self.serve("logo.png", {"logo.png": TimeoutError()}, status=502)

    def test_binary_assets_stream_unchanged(self):
        headers, body = self.serve("logo.png", {"logo.png": Object(SOURCE, "image/png")})
        self.assertEqual(body, SOURCE)
        self.assertNotIn("Content-Encoding", headers)
        self.assertNotIn("Vary", headers)
        self.assertEqual(headers["Content-Type"], "image/png")
