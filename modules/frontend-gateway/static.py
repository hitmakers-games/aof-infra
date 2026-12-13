"""Fast path embedded by server.py.tftpl alongside the existing S3 signer."""

import gzip
import re
import shutil
import ssl
import time


class StaticServer(ThreadingHTTPServer):
    # A single page fans out into >100 parallel requests from the ingress.
    request_queue_size = 256


TLS_CONTEXT = ssl.create_default_context()
HASHED_ASSET = re.compile(r"\.[0-9a-f]{8,64}(?:\.bundle)?\.(?:js|css)$")
MAX_DYNAMIC_BYTES = 4 * 1024 * 1024


def accepts_gzip(header):
    # An explicit gzip;q=0 takes priority over a wildcard.
    wildcard = False
    for part in header.lower().split(","):
        token, *params = part.split(";")
        if token.strip() not in ("gzip", "*"):
            continue
        enabled = True
        for param in params:
            name, _, value = param.partition("=")
            if name.strip() == "q":
                try:
                    enabled = 0 < float(value) <= 1
                except ValueError:
                    enabled = False
        if token.strip() == "gzip":
            return enabled
        wildcard = enabled
    return wildcard


def fetch(key):
    return urllib.request.urlopen(signed_request(key), timeout=20, context=TLS_CONTEXT)


def get_asset(key, compress):
    # Jenkins uploads sidecars before publishing index.html. Only pair immutable
    # names, as mutable keys can be replaced independently on the next release.
    if compress and HASHED_ASSET.search(key):
        try:
            sidecar = fetch(key + ".gz")
        except urllib.error.HTTPError as err:
            err.close()
        else:
            try:
                if sidecar.status == 200 and sidecar.peek(2)[:2] == b"\x1f\x8b":
                    return sidecar, True, False
            except OSError:
                pass
            sidecar.close()
    try:
        return fetch(key), False, False
    except urllib.error.HTTPError as err:
        if err.code not in (403, 404) or key.endswith("index.html"):
            raise
        err.close()
        return fetch(f"{PREFIX}/index.html" if PREFIX else "index.html"), False, True


def serve_static(handler, key, send_body):
    started = time.monotonic()
    varies = key.endswith((".js", ".css"))
    compress = varies and accepts_gzip(",".join(handler.headers.get_all("Accept-Encoding", [])))
    try:
        response, sidecar, fallback = get_asset(key, compress)
    except urllib.error.HTTPError as err:
        with err:
            handler.send_error(err.code)
        return
    except OSError:
        handler.send_error(502)
        return

    with response:
        elapsed = (time.monotonic() - started) * 1000
        body = None
        headers = response.headers
        length = int(headers.get("Content-Length", "0"))
        if (compress and not sidecar and not fallback and not headers.get("Content-Encoding")
                and response.status == 200 and 0 < length <= MAX_DYNAMIC_BYTES):
            body = gzip.compress(response.read(), compresslevel=4, mtime=0)

        handler.send_response(response.status)
        handler.send_header("Server-Timing", f"origin;dur={elapsed:.1f}")
        skip = SKIP_HEADERS | {"vary"}
        vary = [v.strip() for v in headers.get("Vary", "").split(",") if v.strip()]
        if varies and not any(v.lower() in ("accept-encoding", "*") for v in vary):
            vary.append("Accept-Encoding")
        if vary:
            handler.send_header("Vary", ", ".join(vary))
        if sidecar or body is not None:
            handler.send_header("Content-Encoding", "gzip")
            handler.send_header("Content-Type", "text/css" if key.endswith(".css") else "text/javascript")
            skip |= {"content-type", "content-disposition", "accept-ranges"}
        elif headers.get("Content-Encoding"):
            handler.send_header("Content-Encoding", headers["Content-Encoding"])
        if body is not None:
            handler.send_header("Content-Length", str(len(body)))
            skip |= {"content-length", "content-md5", "etag"}
        for name, value in headers.items():
            if name.lower() not in skip:
                handler.send_header(name, value)
        handler.end_headers()
        if send_body:
            if body is not None:
                handler.wfile.write(body)
            else:
                shutil.copyfileobj(response, handler.wfile, length=64 * 1024)
