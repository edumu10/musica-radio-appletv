#!/usr/bin/env python3
"""Addon de mentira para las pruebas: una película con un vídeo de 4 segundos.

Uso: servidor.py VIDEO.mp4 [PUERTO]. Solo escucha en este ordenador.
"""
import http.server
import json
import pathlib
import re
import sys

VIDEO = pathlib.Path(sys.argv[1]).read_bytes()
PUERTO = int(sys.argv[2]) if len(sys.argv) > 2 else 8123
PELI = {"id": "prueba1", "type": "movie", "name": "Película de prueba"}
RUTAS = {
    "/manifest.json": {
        "id": "salon.prueba", "name": "Prueba", "version": "1.0.0", "types": ["movie"],
        "resources": ["catalog", "meta", "stream"],
        "catalogs": [{"type": "movie", "id": "prueba", "name": "Prueba"}]},
    "/catalog/movie/prueba.json": {"metas": [PELI]},
    "/meta/movie/prueba1.json": {"meta": PELI},
    "/stream/movie/prueba1.json": {"streams": [
        {"name": "Prueba", "title": "Castellano 1080p", "url": f"http://127.0.0.1:{PUERTO}/prueba.mp4"}]},
}


class Servidor(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        estado, extra = 200, {}
        if self.path == "/prueba.mp4":
            tipo, datos = "video/mp4", VIDEO
            # El reproductor de Apple exige poder pedir trozos.
            extra["Accept-Ranges"] = "bytes"
            trozo = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
            if trozo:
                ini = int(trozo[1])
                fin = min(int(trozo[2] or len(VIDEO) - 1), len(VIDEO) - 1)
                estado, datos = 206, VIDEO[ini:fin + 1]
                extra["Content-Range"] = f"bytes {ini}-{fin}/{len(VIDEO)}"
        elif self.path == "/tv.m3u":
            tipo, datos = "audio/x-mpegurl", ("#EXTM3U\n" + "".join(
                f'#EXTINF:-1 tvg-id="c{n}" group-title="Prueba",Canal {n}\n'
                f"http://127.0.0.1:{PUERTO}/prueba.mp4\n" for n in range(1, 8))).encode()
        elif self.path in RUTAS:
            tipo, datos = "application/json", json.dumps(RUTAS[self.path]).encode()
        else:
            estado, tipo, datos = 404, "text/plain", b""
        self.send_response(estado)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(datos)))
        for clave, valor in extra.items():
            self.send_header(clave, valor)
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(datos)


http.server.ThreadingHTTPServer(("127.0.0.1", PUERTO), Servidor).serve_forever()
