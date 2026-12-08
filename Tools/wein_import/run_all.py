import os
import subprocess
import sys
import json
from datetime import datetime, timezone

SCRIPTS = [
    "fetch_migros.py",
    "fetch_denner.py",
    "fetch_aldi.py",
    "fetch_lidl.py",
    "fetch_landi.py",
    "dedupe_landi.py",
    "merge_catalog.py",
]

# Fällt einer dieser Schritte aus, läuft der Import ohne LANDI weiter, statt ganz abzubrechen.
OPTIONAL = {"fetch_landi.py", "dedupe_landi.py"}
LANDI_CATALOG = "/root/wein_import/landi_catalog_wines.json"
warnings = []

PYTHON = "/root/wein_import/.venv/bin/python"
STATUS_FILE = "/root/wein_import/status.json"

for script in SCRIPTS:
    if script in OPTIONAL and any(w.startswith("fetch_landi") for w in warnings):
        continue  # ohne Abruf kein Abgleich
    print(f"\n=== Starte {script} ===")
    res = subprocess.run([PYTHON, f"/root/wein_import/{script}"])
    if res.returncode != 0 and script in OPTIONAL:
        print(f"!!! {script} fehlgeschlagen – LANDI wird diese Woche ausgelassen.")
        warnings.append(f"{script} fehlgeschlagen (Code {res.returncode})")
        if os.path.exists(LANDI_CATALOG):
            os.remove(LANDI_CATALOG)  # nichts Veraltetes von LANDI importieren
        continue
    if res.returncode != 0:
        with open(STATUS_FILE, "w", encoding="utf-8") as f:
            json.dump({
                "status": "error",
                "script": script,
                "zeit": datetime.now(timezone.utc).isoformat()
            }, f, indent=2)
        sys.exit(res.returncode)

with open(STATUS_FILE, "w", encoding="utf-8") as f:
    json.dump({
        "status": "ok",
        "zeit": datetime.now(timezone.utc).isoformat(),
        "warnungen": warnings
    }, f, indent=2)

print("\nAlle Händler erfolgreich aktualisiert und gemergt!")
