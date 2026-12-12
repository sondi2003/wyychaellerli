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
    "fetch_volg.py",
    "fetch_divino.py",
    "fetch_weinmeister.py",
    "fetch_schuler.py",
    "dedupe_schuler.py",
    "merge_catalog.py",
]

BASE = "/root/wein_import"
PYTHON = f"{BASE}/.venv/bin/python"
STATUS_FILE = f"{BASE}/status.json"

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
warnings = []
skip = set()

for script in SCRIPTS:
    if script in skip:
        continue  # ohne Abruf kein Abgleich
    print(f"\n=== Starte {script} ===")
    res = subprocess.run([PYTHON, f"{BASE}/{script}"])
    if res.returncode != 0 and script in OPTIONAL:
        retailer, catalog_file, follow_ups = OPTIONAL[script]
        print(f"!!! {script} fehlgeschlagen – {retailer} wird diese Woche ausgelassen.")
        warnings.append(f"{script} fehlgeschlagen (Code {res.returncode})")
        if os.path.exists(catalog_file):
            os.remove(catalog_file)
        skip |= follow_ups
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
