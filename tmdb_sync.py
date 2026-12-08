#!/usr/bin/env python3
"""Cruza data/group.json con TMDB y genera docs/catalog.json (lo que lee la web).

Variables de entorno:  TMDB_API_KEY  (clave v3 o "Read Access Token" v4, vale cualquiera)
Uso:  python tmdb_sync.py            # todas las series
      python tmdb_sync.py --only 7489 # un tema concreto (id de tema de Telegram)

Solo usa la librería estándar.
"""
import argparse
import json
import os
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timezone

API = "https://api.themoviedb.org/3"
LANG = "es-ES"


# --------------------------------------------------------------------- HTTP
def _auth():
    key = os.environ.get("TMDB_API_KEY", "").strip()
    if not key:
        sys.exit("Falta la variable de entorno TMDB_API_KEY")
    if key.startswith("eyJ"):          # token v4 (JWT)
        return {"Authorization": f"Bearer {key}"}, {}
    return {}, {"api_key": key}        # clave v3


def tmdb_get(path, **params):
    headers, extra = _auth()
    qs = urllib.parse.urlencode({**extra, **{k: v for k, v in params.items() if v is not None}})
    req = urllib.request.Request(f"{API}{path}?{qs}", headers={**headers, "Accept": "application/json"})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code == 429 or e.code >= 500:
                time.sleep(2 ** attempt)
                continue
            if e.code == 404:
                return None
            raise
        except urllib.error.URLError:
            time.sleep(2 ** attempt)
    raise RuntimeError(f"TMDB no responde: {path}")


# ------------------------------------------------------------------ búsqueda
def norm(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def find_show(names, year):
    """Devuelve (tmdb_id, confianza) o (None, None)."""
    for name in names:
        for y in ([year, None] if year else [None]):
            res = (tmdb_get("/search/tv", query=name, language=LANG, first_air_date_year=y) or {}).get("results", [])
            if not res:
                continue
            for r in res:
                if norm(name) in (norm(r.get("name")), norm(r.get("original_name"))):
                    return r["id"], "exacta"
            return res[0]["id"], "revisar"   # primera por popularidad: conviene mirarla
    return None, None


# --------------------------------------------------------------- estado/TMDB
def derive_status(d, today):
    """Estado en español a partir de la ficha de TMDB.

    finalizada  - TMDB dice Ended
    cancelada   - TMDB dice Canceled
    emision     - hay episodio próximo dentro de una temporada ya empezada
    renovada    - hay una temporada futura anunciada (con o sin fecha)
    sin_confirmar - sigue "Returning Series" pero no hay nada anunciado
    """
    st = d.get("status")
    if st == "Ended":
        return "finalizada"
    if st == "Canceled":
        return "cancelada"
    nxt, last = d.get("next_episode_to_air"), d.get("last_episode_to_air")
    if nxt:
        ad = nxt.get("air_date") or ""
        if nxt.get("episode_number") == 1 and ad > today:
            return "renovada"             # estreno de temporada futura con fecha
        return "emision"
    last_season = (last or {}).get("season_number", 0)
    if any(s["season_number"] > max(last_season, 0) for s in d.get("seasons", [])):
        return "renovada"                 # temporada anunciada sin fecha
    return "sin_confirmar"


def aired_episodes(show_id, season, today):
    """Números de episodio ya emitidos de una temporada según TMDB, o None si no se pudo consultar."""
    s = tmdb_get(f"/tv/{show_id}/season/{season}", language=LANG)
    if not s:
        return None
    return sorted(e["episode_number"] for e in s.get("episodes", [])
                  if e.get("air_date") and e["air_date"] <= today)


def apply_file_rules(g, rules):
    """Aplica lo que has aclarado a mano sobre archivos sin reconocer (overrides.json -> "files").

    rules: {clave_de_archivo: {"season": N, "episode": M?}  |  {"ignore": true}}
    Sin episodio, el archivo cuenta como parte de un pack (temporada completa).
    Devuelve una copia de g con las temporadas ajustadas y la lista de lo que sigue sin reconocer.
    """
    left, seasons = [], json.loads(json.dumps(g.get("seasons", {})))
    for u in g.get("unrecognized", []):
        r = (rules or {}).get(u["key"])
        if not r:
            left.append(u)
        elif r.get("ignore"):
            continue
        elif r.get("season") is not None:
            d = seasons.setdefault(str(r["season"]), {"packed": 0, "episodes": []})
            if r.get("episode") is None:
                d["packed"] += u["count"]
            elif r["episode"] not in d["episodes"]:
                d["episodes"] = sorted(d["episodes"] + [r["episode"]])
        else:
            left.append(u)
    return {**g, "seasons": seasons, "unrecognized": left}


def build_entry(g, d, confianza, today):
    last = d.get("last_episode_to_air") or {}
    nxt = d.get("next_episode_to_air") or None
    tm_seasons = {s["season_number"]: s for s in d.get("seasons", []) if s["season_number"] > 0}
    aired_max = last.get("season_number") or (max(tm_seasons) if d.get("status") == "Ended" and tm_seasons else 0)
    group = {int(k): v for k, v in g["seasons"].items() if int(k) > 0}
    missing = [n for n in range(1, aired_max + 1) if n not in group]
    # temporadas cuyo nº de episodios sueltos es menor que el de TMDB (solo si ya emitida completa)
    # Episodios sueltos: se comprueba cuáles faltan exactamente (solo los ya emitidos).
    partial = []
    for n, v in sorted(group.items()):
        t = tm_seasons.get(n)
        if not (v["episodes"] and t) or v["packed"]:
            continue                      # un pack es siempre la temporada completa: no se comprueba
        have = set(v["episodes"])
        if len(have) >= t["episode_count"]:
            continue
        aired = aired_episodes(d["id"], n, today)
        if aired is None:                 # sin datos por episodio: comparación por cantidad
            if n < aired_max:
                partial.append({"season": n, "have": len(have), "of": t["episode_count"], "missing_eps": []})
            continue
        miss = [e for e in aired if e not in have]
        if miss:
            partial.append({"season": n, "have": len(aired) - len(miss), "of": len(aired), "missing_eps": miss})
    # Coincidencia "exacta" pero el grupo tiene más temporadas de las que TMDB conoce: casi seguro otra serie
    gmax = max(group) if group else 0
    if confianza == "exacta" and gmax > max(d.get("number_of_seasons") or 0, aired_max):
        confianza = "revisar"
    order = g.get("order", "tmdb")
    if order == "tvdb":
        # La numeración de temporadas de TVDB puede no coincidir con la de TMDB: no se compara.
        missing, partial = [], []
    ext = d.get("external_ids") or {}
    return {
        "order": order,
        "topic_id": g["topic_id"],
        "title": g["title"],
        "tmdb_id": d["id"],
        "tvdb_id": ext.get("tvdb_id"),
        "tmdb_name": d.get("name"),
        "original_name": d.get("original_name"),
        "match": confianza,
        "poster": d.get("poster_path"),
        "estado": derive_status(d, today),
        "tmdb_status": d.get("status"),
        "network": (d.get("networks") or [{}])[0].get("name"),
        "first_air": d.get("first_air_date"),
        "last_air": d.get("last_air_date"),
        "tmdb_seasons": d.get("number_of_seasons"),
        "tmdb_aired_seasons": aired_max,
        "next_air": (nxt or {}).get("air_date"),
        "next_ep": ({"season": nxt["season_number"], "episode": nxt["episode_number"]} if nxt else None),
        "group_seasons": sorted(group),
        "group_seasons_detail": {str(n): {"packed": v["packed"], "episodes": len(v["episodes"]),
                                         "tmdb_eps": (tm_seasons.get(n) or {}).get("episode_count")}
                                 for n, v in sorted(group.items())},
        "missing": missing,
        "partial": partial,
        "size_gb": g["size_gb"],
        "files": g["file_count"],
        "last_activity": g["last_activity"],
        "unrecognized": g.get("unrecognized", []),
    }


# ----------------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--group", default="data/group.json")
    ap.add_argument("--overrides", default="overrides.json")
    ap.add_argument("--out", default="docs/catalog.json")
    ap.add_argument("--only", type=int)
    a = ap.parse_args()

    group = json.load(open(a.group, encoding="utf-8"))
    try:
        overrides = json.load(open(a.overrides, encoding="utf-8"))
    except FileNotFoundError:
        overrides = {}
    matches_path = os.path.join(os.path.dirname(a.group) or ".", "matches.json")
    try:
        matches = json.load(open(matches_path, encoding="utf-8"))
    except FileNotFoundError:
        matches = {}

    today = date.today().isoformat()
    series, unmatched = [], []
    for g in group["series"]:
        tid = str(g["topic_id"])
        if a.only and g["topic_id"] != a.only:
            continue
        ov = overrides.get(tid, {})
        if ov.get("ignore"):
            continue
        g = apply_file_rules(g, (overrides.get("files") or {}).get(tid))
        if ov.get("tmdb_id"):
            matches[tid] = {"tmdb_id": ov["tmdb_id"], "match": "manual"}
        elif tid not in matches:
            tid_found, conf = find_show(g["search_names"], g.get("year_hint"))
            if tid_found:
                matches[tid] = {"tmdb_id": tid_found, "match": conf}
        m = matches.get(tid)
        if not m:
            unmatched.append(g["title"])
            series.append({"topic_id": g["topic_id"], "title": g["title"], "tmdb_id": None, "estado": "sin_match",
                           "group_seasons": sorted(int(k) for k in g["seasons"] if int(k) > 0),
                           "size_gb": g["size_gb"], "files": g["file_count"],
                           "last_activity": g["last_activity"], "missing": [], "partial": []})
            continue
        d = tmdb_get(f"/tv/{m['tmdb_id']}", language=LANG, append_to_response="external_ids")
        if not d:
            unmatched.append(g["title"])
            continue
        series.append(build_entry(g, d, m["match"], today))
        print(f"{g['title'][:38]:38} -> {d.get('name')[:30]:30} {series[-1]['estado']}", file=sys.stderr)

    if a.only:   # actualización parcial: mezclar con lo ya generado
        try:
            old = json.load(open(a.out, encoding="utf-8"))["series"]
            keep = [s for s in old if s["topic_id"] != a.only]
            series = keep + series
        except (FileNotFoundError, KeyError):
            pass

    series.sort(key=lambda s: s["title"].lower())
    json.dump(matches, open(matches_path, "w", encoding="utf-8"), ensure_ascii=False, indent=1, sort_keys=True)
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    out = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "group_parsed_at": group.get("generated_at"),
        "series": series,
        "others": [{"title": o["title"], "kind": o["kind"], "files": o["file_count"],
                    "size_gb": o["size_gb"], "last_activity": o["last_activity"]} for o in group["others"]],
    }
    json.dump(out, open(a.out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"{len(series)} series en {a.out}; sin encontrar: {unmatched or 'ninguna'}", file=sys.stderr)


if __name__ == "__main__":
    main()
