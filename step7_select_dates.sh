#!/bin/bash
# =====================================================================
#  STEP 7 - Select the dates for dolphin and write the CSLC list
#    Every date is kept when it is inside SEL_START..SEL_END, its month is in SEL_MONTHS and it is
#    not in SEL_EXCLUDE_DATES. With SNOW_SCREENING=yes the snow tests of step 6 apply as well:
#    wet(mid) <= SEL_WET_MID, wet(high) <= SEL_WET_HIGH, max coherence(high) >= SEL_COH_HIGH.
#  Takes seconds: change the SEL_* values and run again as often as needed.
#  Run inside the project folder:   bash <package>/step7_select_dates.sh   [config.cfg]
#  Needs step 6 (with SNOW_SCREENING=no only step 5). Details: step7_guide.txt
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$W" || exit 1
mkdir -p logs "$SCR"

main() {
header 7
ls "$CSLC_DIR/$CID"/2*/*.h5 >/dev/null 2>&1 || { echo "ERROR: no CSLCs in $CSLC_DIR/$CID - run step 5 first"; return 1; }
if [ "$SNOW_SCREENING" = yes ]; then
  [ -f "$SCR/snow_screening.csv" ] || { echo "ERROR: $SCR/snow_screening.csv not found - run step 6 first (or set SNOW_SCREENING=no)"; return 1; }
  need_keys SEL_MID_BAND SEL_HIGH_BAND SEL_WET_MID SEL_WET_HIGH SEL_COH_HIGH || return 1
  need_number SEL_WET_MID SEL_WET_HIGH SEL_COH_HIGH || return 1
fi
for v in SEL_START SEL_END; do
  [ -z "${!v}" ] || [[ ${!v} =~ ^[0-9]{4}-?[0-9]{2}-?[0-9]{2}$ ]] || { echo "ERROR: $v must be YYYY-MM-DD or empty"; return 1; }
done
need_keys ENV_COMPASS || return 1
activate_env "$ENV_COMPASS" || return 1
echo "switches: SNOW_SCREENING=$SNOW_SCREENING"
python -u - "$SCR/snow_screening.csv" "$CSLC_DIR/$CID/2*/*.h5" "$SCR" "$SNOW_SCREENING" \
    "${SEL_MID_BAND:-}" "${SEL_HIGH_BAND:-}" "${SEL_WET_MID:-1}" "${SEL_WET_HIGH:-1}" "${SEL_COH_HIGH:-0}" \
    "$SEL_MONTHS" "$SEL_EXCLUDE_DATES" "$SEL_START" "$SEL_END" "$AOI" <<'PY'
import csv, glob, math, os, re, sys
from collections import defaultdict
from datetime import datetime
(src, pattern, out, snow, mid, high, wet_mid, wet_high, coh_high,
 months_s, manual_s, d_start, d_end, aoi_wkt) = sys.argv[1:15]
snow = snow == "yes"
wet_mid, wet_high, coh_high = float(wet_mid), float(wet_high), float(coh_high)
months = [int(m) for m in months_s.split()] or list(range(1, 13))
manual = {d.replace("-", "") for d in manual_s.split()}
d_start, d_end = d_start.replace("-", "") or "00000000", d_end.replace("-", "") or "99999999"
iso = lambda ymd: f"{ymd[:4]}-{ymd[4:6]}-{ymd[6:]}"

files = {re.findall(r"(\d{8})", os.path.basename(p))[-1]: os.path.abspath(p) for p in glob.glob(pattern)}
g = lambda r, k: float(r[k]) if r.get(k, "") != "" else float("nan")
tab = {}
if snow:
    R = list(csv.DictReader(open(src)))
    need = [f"wet_{mid}", f"wet_{high}", f"cohp_{high}", f"cohn_{high}"]
    if [k for k in need if k not in R[0]]:
        bands = sorted({k[4:] for k in R[0] if k.startswith("wet_")})
        sys.exit(f"ERROR: SEL_MID_BAND / SEL_HIGH_BAND do not match the bands of step 6. Available: {bands}")
    for b in (mid, high):
        if all(r[f"wet_{b}"] == "" for r in R):
            sys.exit(f"ERROR: band {b} has no land cells in the screening area of step 6. "
                     "Change SNOW_BANDS, SNOW_AOI_BUFFER_KM or SEL_MID_BAND / SEL_HIGH_BAND, then run steps 6 and 7 again.")
    tab = {r["date"].replace("-", ""): r for r in R}

def cmax(r):
    v = [x for x in (g(r, f"cohp_{high}"), g(r, f"cohn_{high}")) if not math.isnan(x)]
    return max(v) if v else float("nan")

rows, keep = [], []
for ymd in sorted(set(files) | set(tab)):
    why = []
    if not d_start <= ymd <= d_end: why.append("range")
    if int(ymd[4:6]) not in months: why.append(f"month={ymd[4:6]}")
    if ymd in manual: why.append("manual")
    wm = wh = ch = float("nan")
    if snow:
        if ymd not in tab:
            why.append("not_screened")
        else:
            r = tab[ymd]; wm, wh, ch = g(r, f"wet_{mid}"), g(r, f"wet_{high}"), cmax(r)
            if not wm <= wet_mid: why.append(f"wet_mid={wm:.2f}")
            if not wh <= wet_high: why.append(f"wet_high={wh:.2f}")
            if not ch >= coh_high: why.append(f"coh_high={ch:.2f}")
    if ymd not in files: why.append("no_cslc")
    f3 = lambda x: "" if math.isnan(x) else round(x, 3)
    rows.append({"date": iso(ymd), "keep": int(not why), "month": int(ymd[4:6]), "wet_mid": f3(wm), "wet_high": f3(wh),
                 "cohmax_high": f3(ch), "reason": ";".join(why)})
    if not why: keep.append(iso(ymd))
if not rows: sys.exit("ERROR: no dates found")
with open(os.path.join(out, "date_selection.csv"), "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0].keys())); w.writeheader(); w.writerows(rows)
with open(os.path.join(out, "cslc_selected.txt"), "w") as fh:
    for d in keep: fh.write(files[d.replace("-", "")] + "\n")

by = defaultdict(list)
for d in keep: by[d[:4]].append(d[5:])
print(f"dates: {len(rows)} | range: {iso(d_start) if d_start != '00000000' else 'first'} -> "
      f"{iso(d_end) if d_end != '99999999' else 'last'} | months: {months}" + (f" | excluded by hand: {sorted(manual)}" if manual else ""))
unknown = sorted(manual - set(files) - set(tab))
if unknown: print("WARNING - SEL_EXCLUDE_DATES not in the stack:", unknown)
if snow:
    print(f"snow tests: wet({mid}) <= {wet_mid} | wet({high}) <= {wet_high} | coh({high}) >= {coh_high}")
    nots = [r["date"] for r in rows if "not_screened" in r["reason"]]
    if nots: print(f"WARNING - {len(nots)} CSLC dates are not in snow_screening.csv (run step 6 again): {nots}")
else:
    print("snow tests: off (SNOW_SCREENING=no)")
print(f"\n{'year':>6s} {'kept':>5s}  first -> last")
for y in sorted({r['date'][:4] for r in rows}):
    v = by.get(y, [])
    print(f"{y:>6s} {len(v):>5d}  " + (f"{v[0]} -> {v[-1]}" if v else "-"))
cnt = defaultdict(int)
for r in rows:
    for x in r["reason"].split(";"):
        if x: cnt[x.split("=")[0]] += 1   # range, month, manual, wet_mid, wet_high, coh_high, not_screened, no_cslc
print("\nexcluded by (a date can fail several tests):", dict(cnt) if cnt else "nothing")
ins = [r for r in rows if not any(x.split("=")[0] in ("range", "month") for x in r["reason"].split(";"))]
only = defaultdict(int)
for r in ins:
    t = [x.split("=")[0] for x in r["reason"].split(";") if x]
    if len(t) == 1: only[t[0]] += 1
    elif len(t) > 1: only["several"] += 1
print(f"dates inside the range and SEL_MONTHS: {len(ins)} | kept {len(keep)} | excluded by one test only: {dict(only) if only else 'none'}")
if len(keep) < 10: print(f"WARNING - only {len(keep)} dates kept; phase linking needs many more. Relax the SEL_* values.")

import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
from shapely import wkt as _wkt
lat0 = _wkt.loads(aoi_wkt).centroid.y
d = [datetime.strptime(r["date"], "%Y-%m-%d") for r in rows]; kp = [r["keep"] for r in rows]
fig, ax = plt.subplots(figsize=(15, 3.6), constrained_layout=True)
for y in range(d[0].year, d[-1].year + 1):
    a, b = (datetime(y - 1, 11, 1), datetime(y, 5, 1)) if lat0 >= 0 else (datetime(y, 5, 1), datetime(y, 11, 1))
    ax.axvspan(a, b, color="#e9eef5", zorder=0)
if snow:
    yv = [r["cohmax_high"] if r["cohmax_high"] != "" else float("nan") for r in rows]
    ax.plot(d, yv, "-", color="#9aa5b4", lw=0.8, zorder=1)
    ax.axhline(coh_high, color="k", ls="--", lw=0.8); ax.set_ylabel(f"max coherence\n({high})")
    title = f"Selected dates (months {months}; wet_mid ≤ {wet_mid}, wet_high ≤ {wet_high}, coh_high ≥ {coh_high})"
else:
    yv = [r["month"] for r in rows]
    ax.set_ylabel("month"); ax.set_yticks(range(1, 13)); ax.set_ylim(0.5, 12.5)
    title = f"Selected dates (months {months}; no snow tests)"
ax.scatter([x for x, k in zip(d, kp) if not k], [c for c, k in zip(yv, kp) if not k], s=14, color="#b8423a", label="excluded", zorder=2)
ax.scatter([x for x, k in zip(d, kp) if k], [c for c, k in zip(yv, kp) if k], s=26, color="#1b7f79", label=f"kept ({len(keep)})", zorder=3)
ax.grid(alpha=0.3); ax.legend(loc="upper left", fontsize=9)
ax.set_title(title + "; shaded = " + ("Nov–Apr" if lat0 >= 0 else "May–Oct"), fontsize=11)
fig.savefig(os.path.join(out, "date_selection.png"), dpi=130)
print("\n===== STEP 7 SUMMARY =====")
print(f"kept {len(keep)} of {len(rows)} dates")
print(f"saved: {out}/cslc_selected.txt (dolphin input), date_selection.csv, date_selection.png")
if not keep: sys.exit("ERROR: no date kept")
PY
[ "${PIPESTATUS[0]:-0}" -eq 0 ] || return 1
if [ -n "$EVENTS" ]; then
  echo; echo "---------- EVENTS -> pairs and periods for steps 9-13 (empty keys only) ----------"
  events_py report || return 1
fi
}

main 2>&1 | tee -a "$W/logs/step7_select_dates.log"
exit "${PIPESTATUS[0]}"
