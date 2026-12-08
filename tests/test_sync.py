"""Prueba sin red: simula TMDB y ejecuta el flujo completo con el group.json real."""
import json, os, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tmdb_sync as t

TODAY = "2026-12-08"
def ep(s, e, d): return {"season_number": s, "episode_number": e, "air_date": d}
def show(i, name, status, seasons, last=None, nxt=None, tvdb=1):
    return {"id": i, "name": name, "original_name": name, "status": status, "number_of_seasons": len(seasons),
            "seasons": [{"season_number": n, "episode_count": c} for n, c in seasons],
            "last_episode_to_air": last, "next_episode_to_air": nxt, "external_ids": {"tvdb_id": tvdb},
            "networks": [{"name": "X"}], "first_air_date": "2010-01-01", "last_air_date": "2020-01-01"}

# --- estados
assert t.derive_status(show(1,"a","Ended",[(1,10)],ep(1,10,"2020-01-01")), TODAY) == "finalizada"
assert t.derive_status(show(1,"a","Canceled",[(1,10)],ep(1,10,"2020-01-01")), TODAY) == "cancelada"
assert t.derive_status(show(1,"a","Returning Series",[(1,10)],ep(1,4,"2026-12-01"),ep(1,5,"2026-12-15")), TODAY) == "emision"
assert t.derive_status(show(1,"a","Returning Series",[(1,10),(2,8)],ep(1,10,"2026-06-01"),ep(2,1,"2027-02-01")), TODAY) == "renovada"
assert t.derive_status(show(1,"a","Returning Series",[(1,10),(2,0)],ep(1,10,"2026-06-01")), TODAY) == "renovada"   # T2 anunciada sin fecha
assert t.derive_status(show(1,"a","Returning Series",[(1,10)],ep(1,10,"2026-06-01")), TODAY) == "sin_confirmar"
# estreno hoy cuenta como en emisión
assert t.derive_status(show(1,"a","Returning Series",[(1,10),(2,8)],ep(1,10,"2026-06-01"),ep(2,1,TODAY)), TODAY) == "emision"
print("derive_status OK")

# --- flujo completo con TMDB falso
calls = {"search": 0, "tv": 0}
def fake_get(path, **p):
    if path == "/search/tv":
        calls["search"] += 1
        q = p["query"]
        if q.lower().startswith("zzz"): return {"results": []}
        return {"results": [{"id": abs(hash(q)) % 100000, "name": q, "original_name": q}]}
    if "/season/" in path:       # T1 con los episodios 1-4 ya emitidos y el 5 futuro
        return {"episodes": [{"episode_number": n, "air_date": "2020-01-0%d" % n} for n in range(1, 5)]
                + [{"episode_number": 5, "air_date": "2999-01-01"}]}
    calls["tv"] += 1
    i = int(path.split("/")[-1])
    return show(i, f"Show{i}", "Returning Series", [(1,10),(2,10),(3,10)], ep(3,10,"2026-06-01"), None)
t.tmdb_get = fake_get

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
tmp = tempfile.mkdtemp()
os.makedirs(os.path.join(tmp, "data"))
open(os.path.join(tmp, "data", "group.json"), "w").write(open(os.path.join(root, "data/group.json")).read())
out = os.path.join(tmp, "catalog.json")
sys.argv = ["x", "--group", os.path.join(tmp, "data/group.json"), "--overrides", os.path.join(root, "overrides.json"), "--out", out]
t.main()
cat = json.load(open(out))
g = json.load(open(os.path.join(root, "data/group.json")))
assert len(cat["series"]) == len(g["series"]), (len(cat["series"]), len(g["series"]))
s = next(x for x in cat["series"] if x["title"] == "La Que Se Avecina")
assert s["group_seasons"] == list(range(1, 17)), s["group_seasons"]
assert s["missing"] == [], s["missing"]           # el mock dice 3 temporadas emitidas, el grupo tiene 16
# 2ª ejecución: debe usar matches.json y no volver a buscar
n = calls["search"]; sys.argv = sys.argv[:]; t.main()
assert calls["search"] == n, "no debería buscar de nuevo"
print("flujo completo OK:", len(cat["series"]), "series;", calls)

# --- episodios sueltos: faltan exactamente los que no están y ya se emitieron
g1 = {"topic_id": 1, "title": "X", "size_gb": 1, "file_count": 3, "last_activity": "2026-01-01",
      "seasons": {"1": {"packed": 0, "episodes": [1, 3, 4]}, "2": {"packed": 1, "episodes": []}}}
e = t.build_entry(g1, show(7, "X", "Returning Series", [(1, 10), (2, 10)], ep(2, 10, "2026-06-01")), "exacta", TODAY)
assert e["partial"] == [{"season": 1, "have": 3, "of": 4, "missing_eps": [2]}], e["partial"]
print("episodios sueltos OK")

# --- archivos sin reconocer aclarados a mano
g2 = {"seasons": {"1": {"packed": 0, "episodes": [1]}},
      "unrecognized": [{"key": "A", "count": 3}, {"key": "B", "count": 1}, {"key": "C", "count": 2}, {"key": "D", "count": 1}]}
r = t.apply_file_rules(g2, {"A": {"season": 2}, "B": {"season": 1, "episode": 4}, "C": {"ignore": True}})
assert r["seasons"] == {"1": {"packed": 0, "episodes": [1, 4]}, "2": {"packed": 3, "episodes": []}}, r["seasons"]
assert r["unrecognized"] == [{"key": "D", "count": 1}], r["unrecognized"]
assert g2["seasons"] == {"1": {"packed": 0, "episodes": [1]}}      # no modifica el original
print("reglas de archivos OK")
