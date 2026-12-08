#!/usr/bin/env python3
"""Lee el export JSON de Telegram (grupo con temas) y genera data/group.json.

Uso:  python parse_export.py result.json [-o data/group.json]

Por cada tema saca: nombre limpio, tipo (serie / saga-película / otro),
temporadas presentes en el grupo, nº de episodios sueltos, tamaño y fechas.
No necesita red ni dependencias.
"""
import argparse
import json
import re
import sys
from collections import defaultdict
from datetime import datetime, timezone

# --- detección de temporada -------------------------------------------------
RE_TNUM = re.compile(r"(?<![A-Za-z0-9])T(\d{1,2})(?![A-Za-z0-9])")
RE_PREFIJO = re.compile(r"^(\d{1,2})_(\d{1,3})_")  # "1_13_La_resistencia..."
RE_TEMPORADA = re.compile(r"(?:temporada|season|temp\.?)[ ._-]*(\d{1,2})\b", re.I)
RE_SXXEYY = re.compile(r"(?<![A-Za-z0-9])S(\d{1,2})[ ._-]*E(\d{1,3})(?!\d)", re.I)
RE_NXNN = re.compile(r"(?<![A-Za-z0-9])(\d{1,2})x(\d{1,3})(?![A-Za-z0-9])", re.I)
RE_NOMBRE_N = re.compile(r"^.*?[ ._-](\d{1,2})[ ._-]*[\(\[]")  # "Bones 12 (HDTV1080p)"
RE_TAG_MOVIE = re.compile(r"\[(?:SAGA|TRILOG[IÍ]A)[^\]]*\]", re.I)
SPECIAL_TOPICS = {"peliculas", "películas"}
IGNORED_TITLES = {"☁", "ℹ índice"}      # vertedero y índice: no aportan nada al catálogo
RE_TVDB = re.compile(r"tvdb", re.I)   # marca de "ordenada por TVDB" (título o texto del tema)


def plain(s):
    """Minúsculas y sin selectores de variación de emoji (☁️ == ☁)."""
    return s.replace("\ufe0f", "").strip().lower()


def season_of(fname):
    """Devuelve (temporada, episodio|None) o None si no se reconoce."""
    m = RE_SXXEYY.search(fname)
    if m:
        return int(m.group(1)), int(m.group(2))
    m = RE_NXNN.search(fname)
    if m:
        return int(m.group(1)), int(m.group(2))
    m = RE_TEMPORADA.search(fname)
    if m:
        return int(m.group(1)), None
    m = RE_TNUM.search(fname)
    if m:
        return int(m.group(1)), None
    m = RE_PREFIJO.match(fname)
    if m:
        return int(m.group(1)), int(m.group(2))
    m = RE_NOMBRE_N.match(fname)
    if m:
        return int(m.group(1)), None
    return None


def clean_title(title):
    """-> (nombres de búsqueda, año sugerido)."""
    year = None
    m = re.search(r"\((\d{4})\)", title)
    if m:
        year = int(m.group(1))
    t = re.sub(r"[\[(]?\s*(?:joined\s+)?(?:the)?tvdb\s*[\])]?", " ", title, flags=re.I)  # marca "Joined TVDB"
    t = re.sub(r"\[[^\]]*\]", " ", t)          # [SAGA], [M+], [4K]...
    t = re.sub(r"\(\d{4}\)", " ", t)           # (2024)
    t = re.sub(r"\s+", " ", t).strip(" -|/")
    names = [p.strip() for p in re.split(r"\s*[|/]\s*", t) if p.strip()]
    return (names or [t]), year


RE_PART = re.compile(r"\.part\d+\.rar$", re.I)
RE_EXT = re.compile(r"\.(rar|zip|7z|mkv|mp4|avi|m4v|r\d\d)$", re.I)


def file_key(fn):
    """Nombre sin la extensión ni el .partNN.rar: todas las partes de un mismo archivo comparten clave."""
    return RE_EXT.sub("", RE_PART.sub("", fn)).strip()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("export")
    ap.add_argument("-o", "--out", default="data/group.json")
    ap.add_argument("--overrides", default="overrides.json")
    a = ap.parse_args()
    try:
        with open(a.overrides, encoding="utf-8") as f:
            overrides = json.load(f)
    except FileNotFoundError:
        overrides = {}

    with open(a.export, encoding="utf-8") as f:
        data = json.load(f)
    msgs = data["messages"]

    topics = {}
    for m in msgs:
        if m.get("type") == "service" and m.get("action") == "topic_created":
            topics[m["id"]] = {"title": m.get("title", "").strip(), "created": m["date"]}

    per = defaultdict(lambda: {"files": [], "sizes": [], "fdates": [], "dates": [], "size": 0, "tvdb": False})
    for m in msgs:
        if m.get("type") != "message":
            continue
        tid = m.get("reply_to_message_id")
        if tid not in topics:
            continue
        p = per[tid]
        p["dates"].append(m["date"])
        txt = m.get("full_text")
        if isinstance(txt, str) and RE_TVDB.search(txt):
            p["tvdb"] = True
        fn = m.get("file_name")
        if fn:
            p["files"].append(fn)
            p["sizes"].append(m.get("file_size") or 0)
            p["fdates"].append(m["date"])
            p["size"] += m.get("file_size") or 0

    # Temas con más de una serie dentro (overrides.json -> "split"): se separan por nombre de archivo.
    for tid_s, spec in (overrides.get("split") or {}).items():
        tid = int(tid_s)
        if tid not in topics:
            continue
        p = per[tid]
        rest = list(zip(p["files"], p["sizes"], p["fdates"]))
        for i, part in enumerate(spec.get("parts", []), 1):
            rx = re.compile(part["match"], re.I)
            sel = [x for x in rest if rx.search(x[0])]
            rest = [x for x in rest if not rx.search(x[0])]
            vid = tid + 1_000_000 * i
            topics[vid] = {"title": part["title"], "created": topics[tid]["created"],
                           "search": part.get("search"), "year": part.get("year")}
            per[vid] = {"files": [x[0] for x in sel], "sizes": [x[1] for x in sel],
                        "fdates": [x[2] for x in sel], "dates": [x[2] for x in sel],
                        "size": sum(x[1] for x in sel), "tvdb": p["tvdb"]}
        p["files"], p["sizes"], p["fdates"] = [x[0] for x in rest], [x[1] for x in rest], [x[2] for x in rest]
        p["dates"], p["size"] = list(p["fdates"]), sum(p["sizes"])
        if spec.get("parent"):
            topics[tid]["title"] = spec["parent"]

    series, others = [], []
    for tid, t in topics.items():
        p = per.get(tid, {"files": [], "sizes": [], "fdates": [], "dates": [], "size": 0, "tvdb": False})
        ov = overrides.get(str(tid), {})
        if ov.get("ignore") or plain(t["title"]) in IGNORED_TITLES:
            continue
        names, year = clean_title(t["title"])
        if t.get("search"):
            names = t["search"]
        if t.get("year"):
            year = t["year"]
        base = {
            "topic_id": tid,
            "title": t["title"],
            "search_names": names,
            "year_hint": year,
            "file_count": len(p["files"]),
            "size_gb": round(p["size"] / 1e9, 2),
            "created": t["created"][:10],
            "last_activity": max(p["dates"])[:10] if p["dates"] else t["created"][:10],
        }
        low = plain(t["title"])
        if low in SPECIAL_TOPICS or low.startswith("filmograf") or RE_TAG_MOVIE.search(t["title"]):
            others.append({**base, "kind": "pelicula"})
            continue

        seasons = {}
        unknown = 0
        unk = defaultdict(int)
        for fn in p["files"]:
            r = season_of(fn)
            if r is None:
                unknown += 1
                unk[file_key(fn)] += 1
                continue
            s, e = r
            if not (0 <= s <= 60):
                unknown += 1
                unk[file_key(fn)] += 1
                continue
            d = seasons.setdefault(str(s), {"packed": 0, "episodes": []})
            if e is None:
                d["packed"] += 1       # partes de un .rar de temporada completa
            else:
                d["episodes"].append(e)
        for d in seasons.values():
            d["episodes"] = sorted(set(d["episodes"]))

        if ov.get("kind") == "pelicula":
            others.append({**base, "kind": "pelicula"})
            continue
        if not seasons and ov.get("kind") == "serie":
            for n in ov.get("assume_seasons", [1]):
                seasons[str(n)] = {"packed": 0, "episodes": [], "assumed": True}
        if not seasons:
            others.append({**base, "kind": "sin_temporadas", "unrecognized_files": unknown})
            continue
        order = ov.get("order") or ("tvdb" if (p["tvdb"] or RE_TVDB.search(t["title"])) else "tmdb")
        series.append({**base, "kind": "serie", "order": order, "seasons": seasons,
                       "unrecognized_files": unknown,
                       "unrecognized": [{"key": k, "count": c} for k, c in sorted(unk.items())]})

    series.sort(key=lambda s: s["title"].lower())
    out = {
        "source": data.get("name"),
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "series": series,
        "others": others,
    }
    import os
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=1)
    print(f"{len(series)} series, {len(others)} otros temas -> {a.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
