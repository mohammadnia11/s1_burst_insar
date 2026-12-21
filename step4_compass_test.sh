#!/bin/bash
# =====================================================================
#  STEP 4 - (optional) test COMPASS on two dates before the whole stack
#    4A burst database (EPSG and bounds of this burst)
#    4B single-burst patch for COMPASS (idempotent, keeps .orig backups; step 5 applies it too)
#    4C choose two test dates
#    4D COMPASS on the two dates (time + RAM per date)
#    4E quality check of the pair: grid, interferogram, coherence
#  Run inside the project folder:   bash <package>/step4_compass_test.sh   [config.cfg]
#  Needs steps 1-3. Details: step4_guide.txt
#  Uses the COMPASS settings of config.cfg (CSLC_DX, CSLC_DY, CSLC_BBOX, ...), the same as step 5.
#  Optional: step 5 does not need it. Safe to run again: compass_test/ is rebuilt each time.
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$D" || { echo "ERROR: burst folder $D not found - run step 1 first"; exit 1; }
mkdir -p logs
compass_args || exit 1

main() {
header 4
for x in safe orbits; do [ -d "$x" ] || { echo "ERROR: $D/$x not found - run steps 1-3 first"; return 1; }; done
[ -f "$DEM" ] || { echo "ERROR: $DEM not found - run step 2 first"; return 1; }
need_keys ENV_COMPASS BURST_DB || return 1
activate_env "$ENV_COMPASS" || return 1
python -c "from importlib.metadata import version as v; print('env:', '$ENV_COMPASS', '| compass', v('compass'), '| s1reader', v('s1reader'))"

echo; echo "---------- 4A. Burst database ----------"
copy_burst_db || return 1
python - "$DB" "$CID" <<'PY' || return 1
import sqlite3, sys
con = sqlite3.connect(sys.argv[1]); cur = con.cursor()
cols = [c[1] for c in cur.execute("PRAGMA table_info(burst_id_map)")]
row = cur.execute("SELECT * FROM burst_id_map WHERE burst_id_jpl=?", (sys.argv[2],)).fetchone()
if not row: sys.exit(f"ERROR: {sys.argv[2]} NOT FOUND in {sys.argv[1]}")
for c, v in zip(cols, row): print(f"  {c:14s} {v}")
PY

echo; echo "---------- 4B. Single-burst patch for COMPASS ----------"
python "$LIB/compass_patch.py" || return 1

echo; echo "---------- 4C. Test dates ----------"
read T1 T2 <<< "$(python - "$BURST" "${TEST_DATE1:-}" "${TEST_DATE2:-}" "$SEL_MONTHS" <<'PY'
# automatic choice: dates inside SEL_MONTHS (snow-free months; empty = all months);
# the latest non-S1A date (S1B/S1C/S1D) and the S1A date closest to it, so two satellites are tested;
# if the burst has only one satellite: the last two dates
import csv, sys
from datetime import date
from pathlib import Path
B, t1, t2 = sys.argv[1].upper(), sys.argv[2].strip(), sys.argv[3].strip()
months = [int(m) for m in sys.argv[4].split()] or list(range(1, 13))
say = lambda *a: print(*a, file=sys.stderr)
if t1 and t2:
    say(f"  from config.cfg: {t1} {t2}"); print(t1, t2); sys.exit()
have = {p.name.split("_")[5][:8] for p in Path("safe").glob("*.SAFE")}
rows = [r for r in csv.DictReader(open(f"inventory/burst_inventory_{B}.csv")) if r["date"].replace("-", "") in have]
pool = [r for r in rows if int(r["date"][5:7]) in months] or rows
if len(pool) < 2: sys.exit("fewer than 2 SAFE files on disk")
s1a = [r for r in pool if r["platform"].upper().endswith("1A")]
other = [r for r in pool if not r["platform"].upper().endswith("1A")]
d = lambda r: date.fromisoformat(r["date"])
if other and s1a:
    b = other[-1]; a = min(s1a, key=lambda r: abs((d(r) - d(b)).days))
else:
    a, b = pool[-2], pool[-1]
a, b = sorted((a, b), key=d)
say(f"  automatic (months {months}): {a['date']} {a['platform']}  +  {b['date']} {b['platform']}  ({(d(b) - d(a)).days} days apart)")
print(a["date"].replace("-", ""), b["date"].replace("-", ""))
PY
)"
[ -n "$T1" ] && [ -n "$T2" ] || { echo "ERROR: could not choose test dates (set TEST_DATE1/TEST_DATE2 in config.cfg)"; return 1; }
for t in $T1 $T2; do
  n=$(ls -d safe/S1?_*_${t}T*.SAFE 2>/dev/null | wc -l)
  [ "$n" -eq 1 ] || { echo "ERROR: expected 1 SAFE for $t, found $n"; return 1; }
done

echo; echo "---------- 4D. COMPASS on $T1 and $T2 ----------"
echo "COMPASS options: ${CARGS[*]}"
rm -rf compass_test; mkdir -p compass_test/safe
for t in $T1 $T2; do ln -s "$(realpath safe/S1?_*_${t}T*.SAFE)" compass_test/safe/; done
s1_geocode_stack.py -s "$D/compass_test/safe" -o "$D/orbits" -d "$DEM" --unzipped \
    -b "$CID" --burst-db-file "$DB" -w "$D/compass_test/out" "${CARGS[@]}" || { echo "ERROR: s1_geocode_stack.py failed"; return 1; }
nrun=$(ls compass_test/out/run_files/*.sh 2>/dev/null | wc -l)
[ "$nrun" -eq 2 ] || { echo "ERROR: expected 2 run files, found $nrun"; return 1; }
for f in compass_test/out/run_files/*.sh; do
  echo "==== $(basename "$f")"
  if [ -x /usr/bin/time ]; then
    /usr/bin/time -f "     elapsed %E | max RAM %M KB" sh "$f" || { echo "ERROR: $f failed"; return 1; }
  else
    t0=$(date +%s); sh "$f" || { echo "ERROR: $f failed"; return 1; }
    echo "     elapsed $(( $(date +%s) - t0 )) s | max RAM n/a (/usr/bin/time not installed)"
  fi
done

echo; echo "---------- 4E. Pair check ----------"
H1=$(find compass_test/out -name "*${T1}*.h5" | head -1)
H2=$(find compass_test/out -name "*${T2}*.h5" | head -1)
[ -n "$H1" ] && [ -n "$H2" ] || { echo "ERROR: CSLC .h5 not found"; return 1; }
python - "$H1" "$H2" "compass_test/pair_${T1}_${T2}" "$POL" <<'PY' || return 1
import os, sys, h5py, numpy as np
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
ref, sec, out, pol = sys.argv[1:5]
def info(f):
    with h5py.File(f, "r") as h:
        d = h[f"/data/{pol}"]; x, y = h["/data/x_coordinates"][()], h["/data/y_coordinates"][()]
        epsg = h["/data/projection"][()] if "/data/projection" in h else "n/a"
        plat = h["/identification/mission_id"][()] if "/identification/mission_id" in h else b"?"
        plat = plat.decode() if isinstance(plat, bytes) else plat
        print(f"  {os.path.basename(f)}\n    platform={plat} shape={d.shape} dx={x[1]-x[0]:.1f} dy={y[1]-y[0]:.1f} "
              f"epsg={epsg} size={os.path.getsize(f)/1e6:.0f} MB")
        return d[()], x, y
s1, x1, y1 = info(ref); s2, x2, y2 = info(sec)
same = s1.shape == s2.shape and np.allclose(x1, x2) and np.allclose(y1, y2)
print("  same geogrid:", same)
if not same: sys.exit("ERROR: the two CSLCs are not on the same grid")
s1, s2 = np.nan_to_num(s1), np.nan_to_num(s2)
lx, ly = 8, 4
ny, nx = (s1.shape[0] // ly) * ly, (s1.shape[1] // lx) * lx
ml = lambda z: z[:ny, :nx].reshape(ny // ly, ly, nx // lx, lx).sum(axis=(1, 3))
ifg, p1, p2 = ml(s1 * np.conj(s2)), ml(np.abs(s1) ** 2), ml(np.abs(s2) ** 2)
ok = (p1 > 0) & (p2 > 0)
coh = np.where(ok, np.abs(ifg) / np.sqrt(p1 * p2 + 1e-30), np.nan)
amp = np.where(ok, 10 * np.log10(p1 / (lx * ly) + 1e-12), np.nan)
pha = np.where(ok, np.angle(ifg), np.nan)
c = coh[np.isfinite(coh)]
print(f"  multilook {lx}x{ly} -> {coh.shape}")
print("  coherence percentiles 10/50/90:", np.round(np.percentile(c, [10, 50, 90]), 3),
      "| fraction > 0.4:", round(float((c > 0.4).mean()), 3))
ext = [x1[0], x1[-1], y1[-1], y1[0]]
r = abs(ext[3] - ext[2]) / abs(ext[1] - ext[0])        # figure height follows the burst shape
fig, ax = plt.subplots(3, 1, figsize=(12, 3 * 10.5 * r + 1.2), constrained_layout=True)
lo, hi = np.nanpercentile(amp, [2, 98])
for a_, img, cm, vr, t in [(ax[0], amp, "gray", (lo, hi), "Amplitude (dB), date 1"),
                           (ax[1], pha, "twilight", (-np.pi, np.pi), "Interferometric phase (rad)"),
                           (ax[2], coh, "magma", (0, 1), "Coherence")]:
    im = a_.imshow(img, cmap=cm, vmin=vr[0], vmax=vr[1], extent=ext, interpolation="nearest")
    a_.set_title(t, fontsize=11); fig.colorbar(im, ax=a_, shrink=0.8)
fig.suptitle(f"{os.path.basename(ref)}  vs  {os.path.basename(sec)}", fontsize=9)
fig.savefig(out + "_check.png", dpi=130); print("  saved:", out + "_check.png")
PY

echo; echo "===== STEP 4 SUMMARY ====="
echo "test dates: $T1 $T2"
grep -h "elapsed" "$D/logs/step4_compass_test.log" 2>/dev/null | tail -2
find compass_test/out -name "*.h5" -exec ls -lh {} \; | awk '{print "  " $5 "  " $9}'
echo "figure: $D/compass_test/pair_${T1}_${T2}_check.png"
}

main 2>&1 | tee -a "$D/logs/step4_compass_test.log"
exit "${PIPESTATUS[0]}"
