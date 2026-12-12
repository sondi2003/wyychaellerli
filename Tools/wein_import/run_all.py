"""Wöchentlicher Lauf: alle Händler abrufen, Duplikate abgleichen, zusammenführen.

Drei Stufen:
  1. Alle Abrufe gleichzeitig. Jeder Shop bremst nur die Anfragen an sich selbst, und jedes
     fetch_-Skript schreibt nur eigene Dateien; den Katalog-Export liest es bloss.
     Jedes Skript schreibt in ein eigenes Protokoll unter logs/, das nach seinem Ende
     am Stück ins Hauptprotokoll kommt (so bleiben die Zeilen nicht durcheinander).
  2. Duplikat-Abgleiche, nacheinander: dedupe_landi braucht die vier Grossverteiler,
     dedupe_schuler zusätzlich das Ergebnis von dedupe_landi.
  3. merge_catalog.py.
"""
import json
import os
import subprocess
import sys
import time
from datetime import datetime, timezone

FETCHES = [
    "fetch_migros.py",
    "fetch_denner.py",
    "fetch_aldi.py",
    "fetch_lidl.py",
    "fetch_landi.py",
    "fetch_volg.py",
    "fetch_divino.py",
    "fetch_weinmeister.py",
    "fetch_schuler.py",
]
AFTER = ["dedupe_landi.py", "dedupe_schuler.py", "merge_catalog.py"]
SCRIPTS = FETCHES + AFTER

BASE = os.environ.get("WEIN_IMPORT_DIR", "/root/wein_import")
PYTHON = os.environ.get("WEIN_PYTHON", f"{BASE}/.venv/bin/python")
STATUS_FILE = f"{BASE}/status.json"
LOG_DIR = f"{BASE}/logs"

# Fällt einer dieser Schritte aus, läuft der Import ohne diesen Händler weiter, statt ganz
# abzubrechen. Seine Katalogdatei wird gelöscht, damit nichts Veraltetes importiert wird;
# seine Preise bleiben, weil merge_catalog.py nur frisch abgerufene Händler anfasst.
#   Schritt -> (Händler, Katalogdatei, Schritte, die ohne ihn ausfallen)
OPTIONAL = {
    "fetch_landi.py": ("LANDI", f"{BASE}/landi_catalog_wines.json", {"dedupe_landi.py"}),
    "dedupe_landi.py": ("LANDI", f"{BASE}/landi_catalog_wines.json", set()),
    "fetch_volg.py": ("Volg", f"{BASE}/volg_catalog_wines.json", set()),
    "fetch_divino.py": ("Rutishauser-DiVino", f"{BASE}/divino_catalog_wines.json", set()),
    "fetch_weinmeister.py": ("Weinmeister", f"{BASE}/weinmeister_catalog_wines.json", set()),
    # Schuler ohne Produzent: wie LANDI erst nach dem Duplikat-Abgleich in den Import.
    "fetch_schuler.py": ("Schuler", f"{BASE}/schuler_catalog_wines.json", {"dedupe_schuler.py"}),
    "dedupe_schuler.py": ("Schuler", f"{BASE}/schuler_catalog_wines.json", set()),
}

# Ausgabe der Skripte sofort in ihr Protokoll (sonst puffert Python bei Ausgabe in eine Datei).
CHILD_ENV = dict(os.environ, PYTHONUNBUFFERED="1")

warnings = []
skip = set()
steps = {}          # Skript -> Ergebnis, Dauer in Sekunden, Hinweis
started = time.time()


def now() -> str:
    return datetime.now().strftime("%H:%M:%S")


def duration(seconds: float) -> str:
    seconds = int(round(seconds))
    return f"{seconds // 60}:{seconds % 60:02d}"


def summary(final: str) -> None:
    """Übersicht am Schluss: ein Blick zeigt, welches Skript wie lief."""
    print("\n" + "=" * 60, flush=True)
    print(f"ÜBERSICHT ({final}, gesamt {duration(time.time() - started)} Min.)")
    print("=" * 60)
    marks = {"ok": "OK  ", "fehlgeschlagen": "FEHL", "ausgelassen": "--  ", "abgebrochen": "STOP"}
    for script in SCRIPTS:
        step = steps.get(script)
        if step is None:
            print(f"  --   {script:<22}      –  (nicht gelaufen)")
            continue
        detail = f"  ({step['hinweis']})" if step.get("hinweis") else ""
        print(f"  {marks[step['ergebnis']]} {script:<22} {duration(step['sekunden']):>6}{detail}")
    print("=" * 60, flush=True)


def write_status(status: dict) -> None:
    status["zeit"] = datetime.now(timezone.utc).isoformat()
    status["schritte"] = [dict(skript=s, **steps[s]) for s in SCRIPTS if s in steps]
    with open(STATUS_FILE, "w", encoding="utf-8") as f:
        json.dump(status, f, indent=2, ensure_ascii=False)


def abort(script: str, code: int) -> None:
    write_status({"status": "error", "script": script})
    summary("ABGEBROCHEN")
    sys.exit(code)


def handle_result(script: str, code: int, seconds: float) -> None:
    """Ergebnis eines Skripts verbuchen; ein Pflicht-Skript bricht bei Fehler ab."""
    global skip
    seconds = round(seconds, 1)
    if code == 0:
        steps[script] = {"ergebnis": "ok", "sekunden": seconds}
        return
    if script in OPTIONAL:
        retailer, catalog_file, follow_ups = OPTIONAL[script]
        print(f"!!! {script} fehlgeschlagen – {retailer} wird diese Woche ausgelassen.", flush=True)
        warnings.append(f"{script} fehlgeschlagen (Code {code})")
        steps[script] = {"ergebnis": "fehlgeschlagen", "sekunden": seconds,
                         "hinweis": f"Code {code}, {retailer} diese Woche ausgelassen"}
        if os.path.exists(catalog_file):
            os.remove(catalog_file)
        skip |= follow_ups
        return
    print(f"!!! {script} fehlgeschlagen – ganzer Lauf wird abgebrochen.", flush=True)
    steps[script] = {"ergebnis": "abgebrochen", "sekunden": seconds,
                     "hinweis": f"Code {code}, ganzer Lauf abgebrochen"}


# ---------- Stufe 1: alle Abrufe gleichzeitig ----------
os.makedirs(LOG_DIR, exist_ok=True)
print(f"=== Stufe 1: {len(FETCHES)} Abrufe gleichzeitig ({now()}) ===", flush=True)
running = {}
for script in FETCHES:
    log_path = f"{LOG_DIR}/{script.removesuffix('.py')}.log"
    log = open(log_path, "w", encoding="utf-8")
    proc = subprocess.Popen([PYTHON, f"{BASE}/{script}"], env=CHILD_ENV,
                            stdout=log, stderr=subprocess.STDOUT, cwd=BASE)
    running[script] = (proc, log, log_path, time.time())

failed_required = None
while running:
    time.sleep(1)
    for script, (proc, log, log_path, t0) in list(running.items()):
        code = proc.poll()
        if code is None:
            continue
        log.close()
        del running[script]
        print(f"\n=== {script} (fertig {now()}, {duration(time.time() - t0)} Min.) ===", flush=True)
        with open(log_path, encoding="utf-8", errors="replace") as f:
            sys.stdout.write(f.read())
        sys.stdout.flush()
        handle_result(script, code, time.time() - t0)
        if steps[script]["ergebnis"] == "abgebrochen" and failed_required is None:
            failed_required = (script, code)
    if running and failed_required:
        # Pflicht-Händler ausgefallen: die übrigen Abrufe sind nutzlos, also beenden.
        for script, (proc, log, _, t0) in running.items():
            proc.terminate()
            try:
                proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            log.close()
            steps[script] = {"ergebnis": "abgebrochen", "sekunden": round(time.time() - t0, 1),
                             "hinweis": "beendet, weil ein Pflicht-Händler fehlte"}
        running.clear()

if failed_required:
    abort(*failed_required)

print(f"\n=== Stufe 1 fertig ({now()}) ===", flush=True)

# ---------- Stufe 2 und 3: Abgleiche, dann Zusammenführen ----------
for script in AFTER:
    if script in skip:
        steps[script] = {"ergebnis": "ausgelassen", "sekunden": 0,
                         "hinweis": "Abruf davor fehlgeschlagen"}
        continue  # ohne Abruf kein Abgleich
    print(f"\n=== Starte {script} ({now()}) ===", flush=True)
    t0 = time.time()
    res = subprocess.run([PYTHON, f"{BASE}/{script}"], env=CHILD_ENV, cwd=BASE)
    handle_result(script, res.returncode, time.time() - t0)
    if steps[script]["ergebnis"] == "abgebrochen":
        abort(script, res.returncode)

write_status({"status": "ok", "warnungen": warnings})
summary("mit Warnungen" if warnings else "alles ok")
print("\nAlle Händler erfolgreich aktualisiert und gemergt!" if not warnings
      else f"\nFertig, aber {len(warnings)} Händler ausgelassen – siehe Übersicht.", flush=True)
