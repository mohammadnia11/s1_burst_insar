#!/bin/bash
# =====================================================================
#  STEP 3 - Precise orbit files (POEORB, or RESORB when POEORB is not out yet)
#  Run inside the project folder:   bash <package>/step3_download_orbits.sh   [config.cfg]
#  Needs the SAFE files from step 1. Works in the burst folder (BURST_DIR, default = project folder).
#  Details: step3_guide.txt
#  Safe to run again: orbit files already on disk are not downloaded twice.
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$D" || { echo "ERROR: burst folder $D not found - run step 1 first"; exit 1; }
mkdir -p logs orbits

main() {
header 3
n=$(find safe -maxdepth 1 -name "*.SAFE" 2>/dev/null | wc -l)
[ "$n" -gt 0 ] || { echo "ERROR: no SAFE files in $D/safe - run step 1 first"; return 1; }
need_keys ENV_COMPASS || return 1
activate_env "$ENV_COMPASS" || return 1
echo "env: $ENV_COMPASS | $n SAFE files"

eof --search-path ./safe --save-dir ./orbits --force-asf || echo "WARNING: eof returned an error - see the check below"

echo; echo "---------- check: every SAFE has an orbit of the same satellite covering its time ----------"
python -u - <<'PY'
from pathlib import Path
from datetime import datetime as dt
f = lambda s: dt.strptime(s, "%Y%m%dT%H%M%S")
eofs = []
for e in Path("orbits").glob("*.EOF"):
    p = e.stem.split("_")             # S1A_OPER_AUX_POEORB_OPOD_<prod>_V<start>_<stop>
    eofs.append((p[0], p[3], f(p[6][1:]), f(p[7])))
safes = sorted(Path("safe").glob("*.SAFE"))
miss, kinds = [], {}
for s in safes:
    q = s.stem.split("_")             # S1A_IW_SLC__1SSV_<start>_<stop>_...
    mis, t0, t1 = q[0], f(q[5]), f(q[6])
    hit = [k for m, k, a, b in eofs if m == mis and a <= t0 and b >= t1]
    if not hit: miss.append(s.name); continue
    k = "POEORB" if "POEORB" in hit else hit[0]
    kinds[(mis, k)] = kinds.get((mis, k), 0) + 1
print("\n===== STEP 3 SUMMARY =====")
print(f"SAFE: {len(safes)} | orbit files: {len(eofs)}")
for (m, k), v in sorted(kinds.items()): print(f"   {m} {k}: {v}")
print("SAFE without orbit:", len(miss))
for m in miss: print("  ", m)
Path("logs/step3_missing_orbits.txt").write_text("\n".join(miss) + ("\n" if miss else ""))
PY
}

main 2>&1 | tee -a "$D/logs/step3_download_orbits.log"
exit "${PIPESTATUS[0]}"
