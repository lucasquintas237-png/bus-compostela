"""Cliente no oficial de la API de MáisBus (TUSSA, Santiago de Compostela).

Solo usa la biblioteca estándar (Python 3.9+).

Uso como librería:
    from maisbus import MaisBus
    mb = MaisBus()
    for l in mb.parada(212)["lineas"]:
        print(l["sinoptico"], l["minutosProximoPaso"], "min")

Uso desde la terminal:
    python maisbus.py parada 212
    python maisbus.py cerca 42.9028 -8.5099
    python maisbus.py buscar "Decathlon"
    python maisbus.py lineas
    python maisbus.py linea 26
    python maisbus.py trayectos 26
    python maisbus.py paradas-trayecto 25
    python maisbus.py incidencias
    (añade --json para ver la respuesta en bruto)

Aviso: es una API interna, no documentada. Puede cambiar sin aviso.
Úsala con moderación.
"""

from __future__ import annotations

import argparse
import html
import json
import re
import sys
import time
import urllib.error
import urllib.request
from typing import Any

BASE_URL = "https://app.tussa.org/tussa/api"


class MaisBusError(Exception):
    """Error al llamar a la API."""


class MaisBus:
    def __init__(self, base_url: str = BASE_URL, timeout: float = 15.0,
                 cache_ttl: float = 3600.0, lang: str = "es"):
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.cache_ttl = cache_ttl  # solo para datos estáticos (líneas, trayectos)
        self.lang = lang
        self._cache: dict[str, tuple[float, Any]] = {}

    # ---------- HTTP ----------
    def _request(self, method: str, path: str, body: Any = None, cache: bool = False) -> Any:
        key = f"{method} {path} {json.dumps(body, sort_keys=True)}"
        if cache and key in self._cache:
            ts, data = self._cache[key]
            if time.time() - ts < self.cache_ttl:
                return data

        data_bytes = None
        headers = {"Accept": "application/json", "User-Agent": "maisbus-python/1.0"}
        if method == "POST":
            data_bytes = json.dumps(body if body is not None else {}).encode("utf-8")
            headers["Content-Type"] = "application/json; charset=utf-8"

        req = urllib.request.Request(self.base_url + path, data=data_bytes,
                                     headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            raise MaisBusError(f"HTTP {e.code} en {method} {path}") from e
        except urllib.error.URLError as e:
            raise MaisBusError(f"No se pudo conectar: {e.reason}") from e

        data = json.loads(raw) if raw.strip() else None
        if cache:
            self._cache[key] = (time.time(), data)
        return data

    # ---------- Tiempo real ----------
    def parada(self, id_parada: int) -> dict:
        """Info de la parada y próximos pasos (tiempo real)."""
        return self._request("GET", f"/paradas/{id_parada}")

    def parada_linea(self, id_parada: int, id_linea: int) -> dict:
        """Próximo paso de una línea concreta en una parada (tiempo real)."""
        return self._request("GET", f"/lineas/{id_linea}/parada/{id_parada}")

    # ---------- Paradas ----------
    def paradas_cercanas(self, lat: float, lon: float) -> list:
        """Paradas cercanas a unas coordenadas, con 'distancia' en metros."""
        return self._request("POST", f"/paradas/{lat}/{lon}", {})

    def buscar_paradas(self, nombre: str) -> list:
        """Busca paradas por nombre."""
        return self._request("POST", "/paradas", {"nombre": nombre})

    # ---------- Líneas (estático, cacheado) ----------
    def lineas(self) -> list:
        return self._request("GET", "/lineas", cache=True)

    def linea(self, id_linea: int, lang: str | None = None) -> dict:
        """Ficha de línea. 'informacion' viene en HTML (usa html_a_texto)."""
        return self._request("GET", f"/lineas/{id_linea}?lang={lang or self.lang}", cache=True)

    def trayectos(self, id_linea: int) -> list:
        return self._request("GET", f"/lineas/{id_linea}/trayectos", cache=True)

    def paradas_trayecto(self, id_trayecto: int) -> list:
        return self._request("GET", f"/trayectos/{id_trayecto}/paradas", cache=True)

    # ---------- Otros ----------
    def incidencias(self, lang: str | None = None) -> list:
        return self._request("GET", f"/incidencias?lang={lang or self.lang}")


def html_a_texto(s: str | None) -> str:
    """Convierte el HTML de 'informacion'/'descripcion' en texto plano."""
    if not s:
        return ""
    s = re.sub(r"(?i)<br\s*/?>|</p>|</li>", "\n", s)
    s = re.sub(r"<[^>]+>", "", s)
    s = html.unescape(s).replace("\xa0", " ")
    lines = [re.sub(r"[ \t]+", " ", l).strip() for l in s.splitlines()]
    out, blank = [], False
    for l in lines:
        if l:
            out.append(l)
            blank = False
        elif not blank and out:
            out.append("")
            blank = True
    return "\n".join(out).strip()


# ---------------- CLI ----------------
def _print_parada(p: dict) -> None:
    print(f"Parada {p.get('codigo', p.get('id'))} - {p.get('nombre')} ({p.get('zona', '')})")
    lineas = p.get("lineas") or []
    con_paso = [l for l in lineas if l.get("minutosProximoPaso") is not None]
    if not con_paso:
        print("  Sin próximos pasos ahora mismo.")
        return
    for l in sorted(con_paso, key=lambda x: x["minutosProximoPaso"]):
        print(f"  {l['sinoptico']:<5} {l['minutosProximoPaso']:>3} min  ({l.get('proximoPaso', '')})  {l.get('nombre', '')}")


def _print_lista_paradas(ps: list) -> None:
    for p in ps:
        lin = ", ".join(l["sinoptico"] for l in p.get("lineas") or [])
        dist = f"{p['distancia']:6.0f} m  " if "distancia" in p else ""
        print(f"  {dist}{p['id']:>5}  {p['nombre']}  [{lin}]")


def main(argv: list[str] | None = None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")

    ap = argparse.ArgumentParser(description="Cliente no oficial de MáisBus (Santiago de Compostela)")
    ap.add_argument("--json", action="store_true", help="mostrar la respuesta JSON en bruto")
    ap.add_argument("--lang", default="es", choices=["es", "gl", "en"])
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("parada", help="tiempos en tiempo real de una parada")
    s.add_argument("id", type=int)
    s.add_argument("--linea", type=int, help="filtrar por id de línea")
    s = sub.add_parser("cerca", help="paradas cercanas a unas coordenadas")
    s.add_argument("lat", type=float)
    s.add_argument("lon", type=float)
    s.add_argument("-n", type=int, default=10, help="número de paradas (10)")
    s = sub.add_parser("buscar", help="buscar paradas por nombre")
    s.add_argument("nombre")
    sub.add_parser("lineas", help="listar líneas")
    s = sub.add_parser("linea", help="ficha y horarios de una línea")
    s.add_argument("id", type=int)
    s = sub.add_parser("trayectos", help="trayectos de una línea")
    s.add_argument("id", type=int)
    s = sub.add_parser("paradas-trayecto", help="paradas de un trayecto")
    s.add_argument("id", type=int)
    sub.add_parser("incidencias", help="incidencias del servicio")

    a = ap.parse_args(argv)
    mb = MaisBus(lang=a.lang)

    try:
        if a.cmd == "parada":
            data = mb.parada_linea(a.id, a.linea) if a.linea else mb.parada(a.id)
        elif a.cmd == "cerca":
            data = mb.paradas_cercanas(a.lat, a.lon)[: a.n]
        elif a.cmd == "buscar":
            data = mb.buscar_paradas(a.nombre)
        elif a.cmd == "lineas":
            data = mb.lineas()
        elif a.cmd == "linea":
            data = mb.linea(a.id)
        elif a.cmd == "trayectos":
            data = mb.trayectos(a.id)
        elif a.cmd == "paradas-trayecto":
            data = mb.paradas_trayecto(a.id)
        else:
            data = mb.incidencias()
    except MaisBusError as e:
        print(f"Error: {e}", file=sys.stderr)
        return 1

    if a.json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
        return 0

    if a.cmd == "parada":
        _print_parada(data)
    elif a.cmd in ("cerca", "buscar", "paradas-trayecto"):
        if not data:
            print("Sin resultados.")
        _print_lista_paradas(data)
    elif a.cmd == "lineas":
        for l in data:
            inc = f"  ⚠ {l['incidencias']} incidencia(s)" if l.get("incidencias") else ""
            print(f"  {l['id']:>3}  {l['sinoptico']:<5} {l['nombre']}  ({l.get('empresa', '')}){inc}")
    elif a.cmd == "linea":
        print(f"{data['sinoptico']} - {data['nombre']}\n")
        print(html_a_texto(data.get("informacion")))
    elif a.cmd == "trayectos":
        for t in data:
            print(f"  {t['id']:>4}  {t['nombre']}  ({t.get('sentido', '')})")
    else:
        for i in data:
            fecha = time.strftime("%Y-%m-%d", time.localtime(i["stamp"] / 1000)) if i.get("stamp") else ""
            print(f"[{fecha}] {i.get('titulo', '')}\n{html_a_texto(i.get('descripcion'))}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
