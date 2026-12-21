#!/bin/bash
# =====================================================================
#  STEP 1 - Find and download every acquisition of ONE Sentinel-1 burst
#  Run inside the project folder:   bash <package>/step1_download_bursts.sh   [config.cfg]
#  Writes into the burst folder (BURST_DIR, default = project folder). Details: step1_guide.txt
#  Safe to run again: dates already on disk are skipped, new dates are added.
# =====================================================================
set -o pipefail
S1_FIND_BURST=yes      # BURST may be empty here: it is chosen below and written into config.cfg
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
mkdir -p "$D" && cd "$D" || exit 1
mkdir -p logs inventory safe

# ---------- 1-0. BURST empty: choose the burst over the summit (ORBIT direction) ----------
find_burst() {
  echo "===== STEP 1 - burst choice | $(date '+%F %T') | project: $W"
  activate_env "$ENV_DOWNLOAD" || return 1
  echo "BURST is empty -> searching ASF for $ORBIT bursts over the summit ($SUMMIT_LON, $SUMMIT_LAT)"
  [ "$SUMMIT_FROM_AOI" = yes ] && echo "  (SUMMIT_LON/LAT empty: centre of the AOI is used)"
  python -u - "$SUMMIT_LON" "$SUMMIT_LAT" "$ORBIT" "$POL" "$START" "$END" "$AOI" <<'PY' | tee "$D/inventory/burst_choice.txt"
import math, sys
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import asf_search as asf
from shapely import wkt
from shapely.geometry import Point, Polygon, shape
lon, lat, orbit, pol, start, end, aoi_wkt = float(sys.argv[1]), float(sys.argv[2]), *sys.argv[3:8]
lon = (lon + 180) % 360 - 180
direction = {"ASC": "ASCENDING", "DSC": "DESCENDING"}[orbit]
t1 = datetime.fromisoformat(end).replace(hour=23, minute=59, tzinfo=timezone.utc)
t0 = datetime.fromisoformat(start).replace(tzinfo=timezone.utc)
res = []
for w0 in (max(t0, t1 - timedelta(days=400)), t0):            # last ~13 months first (fast), else the whole range
    res = asf.search(dataset=asf.DATASET.SLC_BURST, intersectsWith=f"POINT({lon} {lat})", polarization=pol,
                     flightDirection=direction, start=w0, end=t1)
    if len(res) or w0 == t0: break
if not len(res): sys.exit(f"ERROR: no {direction} {pol} burst over {lat:.4f} N {lon:.4f} E between {start} and {end}")
k = 111.32
xy = lambda x, y: ((((x - lon + 180) % 360) - 180) * k * math.cos(math.radians(lat)), (y - lat) * 110.57)
aoi = Polygon([xy(x, y) for x, y in wkt.loads(aoi_wkt).exterior.coords])
B = defaultdict(lambda: {"dates": set()})
for p in res:
    pr = p.properties; bid = str((pr.get("burst") or {}).get("fullBurstID", "")).upper()
    if not bid: continue
    b = B[bid]; b["dates"].add(pr["startTime"][:10]); b["path"] = pr.get("pathNumber", "")
    if "fp" not in b: b["fp"] = Polygon([xy(x, y) for x, y in shape(p.geometry).exterior.coords])
rows = []
for bid, b in B.items():
    fp = b["fp"]; inside = fp.contains(Point(0, 0))
    edge = fp.exterior.distance(Point(0, 0)) * (1 if inside else -1)          # km, negative = summit outside
    cov = aoi.intersection(fp).area / aoi.area if aoi.area else 0
    rows.append((inside, round(cov, 2), edge, bid, b["path"], len(b["dates"]), min(b["dates"]), max(b["dates"])))
rows.sort(reverse=True)
print(f"{direction} bursts over the summit (dates counted in the searched window):")
print(f"  {'burst':<16s} {'track':>5s} {'summit to burst edge':>21s} {'AOI inside':>11s} {'dates':>6s}")
for r in rows:
    print(f"  {r[3]:<16s} {str(r[4]):>5s} {r[2]:>18.1f} km {r[1]*100:>10.0f}% {r[5]:>6d}")
best = rows[0]
if not best[0]: sys.exit("ERROR: no burst contains the summit - check SUMMIT_LON/LAT and ORBIT")
print(f"CHOSEN {best[3]} track {best[4]}: summit {best[2]:.1f} km inside the burst edge, {best[1]*100:.0f}% of the AOI inside")
PY
  local rc=${PIPESTATUS[0]} b
  [ "$rc" -eq 0 ] || return 1
  b=$(awk '/^CHOSEN/ {print $2}' "$D/inventory/burst_choice.txt")
  [[ $b =~ ^[0-9]{3}_[0-9]{6}_IW[123]$ ]] || { echo "ERROR: no burst chosen"; return 1; }
  set_config_key BURST "$b" "chosen by step 1 ($ORBIT, summit $SUMMIT_LAT $SUMMIT_LON); see inventory/burst_choice.txt"
  echo "written into $CONFIG:  BURST=$b   (old file kept as config.cfg.before_auto)"
}
if [ -z "$BURST" ]; then
  find_burst 2>&1 | tee -a "$D/logs/step1_download_bursts.log"
  [ "${PIPESTATUS[0]}" -eq 0 ] || exit 1
  echo; exec bash "$(readlink -f "$0")" "$CONFIG" "${S1_ARGS[@]}"    # step 1 again, now with BURST
fi

main() {
header 1
need_keys ENV_DOWNLOAD START END || return 1
[ -f burst_id.txt ] || echo "$BURST" > burst_id.txt          # one burst per burst folder
activate_env "$ENV_DOWNLOAD" || return 1
echo "env: $ENV_DOWNLOAD | burst $BURST | $POL | $START -> $END${ORBIT:+ | ORBIT=$ORBIT}"

echo; echo "---------- 1A. Inventory on ASF (nothing is downloaded here) ----------"
python -u - "$BURST" "$POL" "$START" "$END" "$AOI" "$ORBIT" <<'PY' || { echo "ERROR in 1A"; return 1; }
import csv, json, statistics, sys
from collections import Counter
from datetime import date, datetime, timezone
import asf_search as asf
from shapely import wkt
from shapely.geometry import shape, mapping, Polygon
from shapely.ops import unary_union

B, POL, START, END, AOI, ORBIT = sys.argv[1].upper(), sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6]
t0 = datetime.fromisoformat(START).replace(tzinfo=timezone.utc)
t1 = datetime.fromisoformat(END).replace(hour=23, minute=59, second=59, tzinfo=timezone.utc)
res = asf.search(dataset=asf.DATASET.SLC_BURST, fullBurstID=B, polarization=POL, start=t0, end=t1)
print(f"ASF returned {len(res)} products")

def unwrap(g):                       # keep footprints continuous across the antimeridian
    if g.geom_type != "Polygon": return g
    xs = [x for x, _ in g.exterior.coords]
    if max(xs) - min(xs) > 180:
        g = Polygon([(x + 360 if x < 0 else x, y) for x, y in g.exterior.coords])
    return g

seen, other, dup = {}, 0, 0
for p in res:
    pr = p.properties
    if str((pr.get("burst") or {}).get("fullBurstID", B)).upper() != B:
        other += 1; continue          # never keep another burst
    d = pr["startTime"][:10]
    if d in seen:
        dup += 1; continue
    seen[d] = dict(date=d, platform=pr["platform"], orbit=pr["orbit"], direction=pr.get("flightDirection", ""),
                   path=pr.get("pathNumber", ""), fileID=pr["fileID"], geom=unwrap(shape(p.geometry)))
if not seen: sys.exit("No acquisitions found - check BURST, POL, START and END in config.cfg")
if other: print(f"ignored {other} products of another burst")
if dup: print(f"ignored {dup} duplicate products on the same date")
dates = sorted(seen)
union = unary_union([seen[d]["geom"] for d in dates])
W, S, E, N = union.bounds

cx = union.centroid.x
wrap = lambda x: x - 360 * round((x - cx) / 360)
aoi = wkt.loads(AOI)
aoi = Polygon([(wrap(x), y) for x, y in aoi.exterior.coords])
for d in dates:
    seen[d]["aoi_cover"] = round(aoi.intersection(seen[d]["geom"]).area / aoi.area, 3)

with open(f"inventory/burst_inventory_{B}.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=["date", "platform", "orbit", "direction", "path", "fileID", "aoi_cover"],
                       extrasaction="ignore")
    w.writeheader(); [w.writerow(seen[d]) for d in dates]
with open(f"inventory/burst_bbox_{B}.txt", "w") as f:
    f.write(f"{W:.4f} {S:.4f} {E:.4f} {N:.4f}\n")
with open(f"inventory/aoi_{B}.wkt", "w") as f:
    f.write(aoi.wkt + "\n")
with open(f"inventory/burst_footprints_{B}.geojson", "w") as f:
    json.dump({"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {"name": f"{B} footprint, union of {len(dates)} dates"}, "geometry": mapping(union)},
        {"type": "Feature", "properties": {"name": "AOI"}, "geometry": mapping(aoi)}]}, f)

print(f"\nBurst {B}: {len(dates)} dates, {dates[0]} -> {dates[-1]}")
print("orbit direction:", dict(Counter(seen[d]["direction"] for d in dates)),
      "| relative orbit:", dict(Counter(seen[d]["path"] for d in dates)))
print("satellites:", dict(Counter(seen[d]["platform"] for d in dates)))
want = {"ASC": "ASCENDING", "DSC": "DESCENDING"}.get(ORBIT, "")
if want and any(str(seen[d]["direction"]).upper() != want for d in dates):
    print(f"WARNING: ORBIT={ORBIT} in config.cfg, but burst {B} is not {want} - check BURST / ORBIT")
cnt = Counter((d[:4], int(d[5:7])) for d in dates)
print("\nyear  " + " ".join(f"{m:>3d}" for m in range(1, 13)) + "  total")
for y in sorted({d[:4] for d in dates}):
    row = [cnt.get((y, m), 0) for m in range(1, 13)]
    print(y, " " + " ".join(f"{v:>3d}" for v in row), f"{sum(row):>6d}")
dd = [date.fromisoformat(d) for d in dates]
gaps = sorted(((dd[k + 1] - dd[k]).days, dates[k], dates[k + 1]) for k in range(len(dd) - 1))[::-1][:5]
print("\nlongest gaps:", "; ".join(f"{g} d ({x} -> {y})" for g, x, y in gaps))
print(f"burst bbox (W S E N): {W:.4f} {S:.4f} {E:.4f} {N:.4f}")
aw, as_, ae, an = aoi.bounds
cv = [seen[d]["aoi_cover"] for d in dates]
print(f"AOI bbox  (W S E N): {aw:.4f} {as_:.4f} {ae:.4f} {an:.4f}")
print(f"AOI inside the burst: min {min(cv)*100:.0f}% | median {statistics.median(cv)*100:.0f}% | max {max(cv)*100:.0f}%")
if statistics.median(cv) < 0.999:
    print("  -> only the part of the AOI inside this burst will be processed; no other burst is downloaded")
zero = [d for d in dates if seen[d]["aoi_cover"] == 0]
if len(zero) == len(dates):
    sys.exit("ERROR: the AOI is outside this burst on every date - check BURST and AOI in config.cfg. Nothing downloaded.")
if zero: print("WARNING - dates whose footprint misses the AOI:", zero)
print(f"\nest. download size: {len(dates)} x ~130 MB = ~{len(dates) * 130 / 1024:.0f} GB")
PY

echo; echo "free disk space here: $(df -h . | awk 'NR==2 {print $4}')"
echo; echo "---------- 1B. Download (one SAFE per date, only this burst) ----------"
python -u - "$BURST" "$START" "$END" <<'PY' || { echo "ERROR in 1B"; return 1; }
import csv, subprocess, sys
from pathlib import Path
B, START, END = sys.argv[1].upper(), sys.argv[2], sys.argv[3]
OUT = Path("safe").resolve()
rows = [r for r in csv.DictReader(open(f"inventory/burst_inventory_{B}.csv")) if START <= r["date"] <= END]
key = "_".join(B.split("_")[1:])              # e.g. 127476_IW1, part of every ASF burst fileID
bad = [r["fileID"] for r in rows if key not in r["fileID"].upper()]
if bad: sys.exit(f"{len(bad)} fileIDs do not belong to {B} (first: {bad[0]}). Nothing downloaded.")
failed = []
for i, r in enumerate(rows, 1):
    ymd = r["date"].replace("-", "")
    if any(ymd in p.name for p in OUT.glob("*.SAFE")):
        print(f"[{i}/{len(rows)}] {r['date']} on disk, skip"); continue
    print(f"[{i}/{len(rows)}] {r['date']} {r['platform']} {r['fileID']}")
    for attempt in range(3):
        rc = subprocess.run(["burst2safe", r["fileID"], "--all-anns", "--output-dir", str(OUT)],
                            stdin=subprocess.DEVNULL).returncode
        if rc == 0: break
        print(f"   attempt {attempt + 1} failed")
    else:
        failed.append(r["date"])
odd = [(s.name, len(list((s / "measurement").glob("*.tif*")))) for s in sorted(OUT.glob("*.SAFE"))]
odd = [o for o in odd if o[1] != 1]
Path("logs/step1_failed_dates.txt").write_text("\n".join(failed) + ("\n" if failed else ""))
print("\n===== STEP 1 SUMMARY =====")
print(f"dates requested: {len(rows)} | SAFE on disk: {len(list(OUT.glob('*.SAFE')))} | failed: {len(failed)}")
if failed: print("failed dates (run step 1 again to retry):", " ".join(failed))
print("SAFE with a TIFF count other than 1:", len(odd))
for n, k in odd: print(f"   {n}: {k} TIFF")
PY
}

main 2>&1 | tee -a "$D/logs/step1_download_bursts.log"
exit "${PIPESTATUS[0]}"
