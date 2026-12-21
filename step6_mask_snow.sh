#!/bin/bash
# =====================================================================
#  STEP 6 - Land mask and (optional) snow screening of the CSLC stack
#    6A mask on the exact CSLC grid (dolphin input; 1 = keep, 0 = ignore)
#         LANDMASK=worldcover : land/water from ESA WorldCover 2021 (10 m), coastal buffer, islets removed
#         LANDMASK=none       : every valid pixel of the burst is kept (inland sites; no internet needed)
#    6B per-date snow / decorrelation metrics on land, per elevation band   (only if SNOW_SCREENING=yes)
#  Run inside the project folder:   bash <package>/step6_mask_snow.sh   [config.cfg]
#  Needs step 5. Details: step6_guide.txt
#  The mask and the multilooked stack belong to the burst folder (shared by sites of one burst);
#  the snow table belongs to the project folder.
#  Safe to run again: the mask is rebuilt only when LANDMASK / MASK_* change; the CSLCs are
#  re-read only when SNOW_LOOKS, the list of dates or the mask change.
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$W" || exit 1
mkdir -p logs "$SCR"

main() {
header 6
n=$(ls "$CSLC_DIR/$CID"/2*/*.h5 2>/dev/null | wc -l)
[ "$n" -gt 1 ] || { echo "ERROR: no CSLCs in $CSLC_DIR/$CID - run step 5 first (or check CSLC_DX/CSLC_DY, BURST_DIR)"; return 1; }
need_keys ENV_COMPASS || return 1
activate_env "$ENV_COMPASS" || return 1
echo "env: $ENV_COMPASS | CSLC folder: $CSLC_DIR ($n dates)"
echo "switches: LANDMASK=$LANDMASK | SNOW_SCREENING=$SNOW_SCREENING"

echo; echo "---------- 6A. Mask (LANDMASK=$LANDMASK) ----------"
mkdir -p "$(dirname "$MASK")"
mstamp="${MASK%.tif}.settings"
if [ "$LANDMASK" = worldcover ]; then
  need_keys MASK_BUFFER MASK_MINAREA || return 1
  mset="buffer=$MASK_BUFFER minarea=$MASK_MINAREA pol=$POL"
else
  MASK_BUFFER=0; MASK_MINAREA=0; mset="none pol=$POL"
fi
if [ -f "$MASK" ] && [ "$(cat "$mstamp" 2>/dev/null)" = "$mset" ]; then
  echo "  $MASK exists with the same settings ($mset) - kept"
elif [ -f "$MASK" ] && [ "$D" != "$W" ]; then
  echo "ERROR: the shared mask $MASK was made with other settings:"
  echo "       before: $(cat "$mstamp" 2>/dev/null) | now: $mset"
  echo "       Use the same LANDMASK / MASK_BUFFER / MASK_MINAREA as the other sites of this burst folder."
  return 1
else
  python -u - "$(ls "$CSLC_DIR/$CID"/2*/*.h5 | head -1)" "$MASK" "$POL" "$MASK_BUFFER" "$MASK_MINAREA" "$LANDMASK" <<'PY' || { echo "ERROR in 6A"; return 1; }
import math, os, sys
import numpy as np, h5py
from osgeo import gdal, osr
gdal.UseExceptions()
cslc, out, pol, buffer_m, min_area, source = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4]), float(sys.argv[5]), sys.argv[6]

# 1. grid of the CSLC (same way dolphin reads it; h5 pixel centres if GDAL gives no georeferencing)
with h5py.File(cslc, "r") as h:
    xc, yc = h["/data/x_coordinates"][()], h["/data/y_coordinates"][()]
    epsg = int(h["/data/projection"][()])
    slc = h[f"/data/{pol}"][()]
ny, nx = slc.shape
try:
    ds = gdal.Open(f'NETCDF:"{cslc}":"//data/{pol}"'); gt = ds.GetGeoTransform(); ds = None
except Exception:
    gt = (0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
if gt == (0.0, 1.0, 0.0, 0.0, 0.0, 1.0):          # no georeferencing found: use h5 pixel centres
    dxx, dyy = xc[1] - xc[0], yc[1] - yc[0]
    gt = (xc[0] - dxx / 2, dxx, 0.0, yc[0] - dyy / 2, 0.0, dyy)
srs = osr.SpatialReference(); srs.ImportFromEPSG(epsg)
dx, dy = gt[1], gt[5]
xmin, ymax = gt[0], gt[3]; xmax, ymin = xmin + nx * dx, ymax + ny * dy
print(f"  CSLC grid: {nx} x {ny}, dx={dx}, dy={dy}, EPSG:{epsg}")
footprint = np.isfinite(slc) & (np.abs(slc) > 0); del slc

if source == "none":
    land = np.ones((ny, nx), bool)
    print("  LANDMASK=none: every valid pixel of the burst is kept (no water mask)")
else:
    # 2. WorldCover tiles (3 x 3 degree) read directly from the public ESA bucket
    ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
    ll.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER); srs.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
    tr = osr.CoordinateTransformation(srs, ll)
    pts = [tr.TransformPoint(x, y)[:2] for x in (xmin, xmax) for y in (ymin, ymax)]
    lons, lats = [p[0] for p in pts], [p[1] for p in pts]
    srcs = []
    for la in range(int(math.floor(min(lats) / 3) * 3), int(math.floor(max(lats) / 3) * 3) + 1, 3):
        for lo in range(int(math.floor(min(lons) / 3) * 3), int(math.floor(max(lons) / 3) * 3) + 1, 3):
            tile = f"{'N' if la >= 0 else 'S'}{abs(la):02d}{'E' if lo >= 0 else 'W'}{abs(lo):03d}"
            srcs.append("/vsicurl/https://esa-worldcover.s3.eu-central-1.amazonaws.com/"
                        f"v200/2021/map/ESA_WorldCover_10m_2021_v200_{tile}_Map.tif")
    print("  WorldCover tiles:", ", ".join(s.split("_")[-2] for s in srcs))
    wc = gdal.Warp("", srcs, format="MEM", dstSRS=f"EPSG:{epsg}", outputBounds=(xmin, ymin, xmax, ymax),
                   width=nx, height=ny, resampleAlg="mode", srcNodata=0, dstNodata=0).ReadAsArray()
    land = (wc != 80) & (wc != 0)                        # 80 = permanent water, 0 = no data
    print(f"  land fraction inside the burst: {land[footprint].mean():.3f}")

    # 3. coastal buffer (separable min filter)
    def erode(m, rx, ry):
        out = m.copy()
        for s in range(1, rx + 1): out[:, s:] &= m[:, :-s]; out[:, :-s] &= m[:, s:]
        m2 = out.copy()
        for s in range(1, ry + 1): out[s:, :] &= m2[:-s, :]; out[:-s, :] &= m2[s:, :]
        return out
    if buffer_m > 0:
        rx, ry = math.ceil(buffer_m / abs(dx)), math.ceil(buffer_m / abs(dy))
        land = erode(land, rx, ry); print(f"  coastal buffer {buffer_m} m -> {rx} px in x, {ry} px in y")

    # 4. remove small land patches
    try:
        from scipy import ndimage
        lab, n = ndimage.label(land); sizes = np.bincount(lab.ravel())
        keep = sizes >= min_area * 1e6 / abs(dx * dy); keep[0] = False
        land = keep[lab]; print(f"  land patches: {n}, kept {int(keep.sum())} (>= {min_area} km2)")
    except ImportError:
        print("  scipy not available - small-patch filter skipped")

mask = (land & footprint).astype(np.uint8)
print(f"  kept pixels: {mask.sum():,} ({mask.sum() * abs(dx * dy) / 1e6:.1f} km2, {mask[footprint].mean() * 100:.1f}% of the burst)")
o = gdal.GetDriverByName("GTiff").Create(out, nx, ny, 1, gdal.GDT_Byte, ["COMPRESS=DEFLATE", "TILED=YES"])
o.SetGeoTransform(gt); o.SetProjection(srs.ExportToWkt())
o.GetRasterBand(1).WriteArray(mask); o.GetRasterBand(1).SetDescription("1=land(keep) 0=ignore"); o = None
print("  saved:", out)

import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
show = np.where(footprint, mask, np.nan)[::4, ::2]
r = (ymax - ymin) / (xmax - xmin)
fig, ax = plt.subplots(figsize=(14, 14 * r + 1.0), constrained_layout=True)
ax.imshow(show, cmap="Greens", vmin=-0.3, vmax=1.2, extent=[xmin, xmax, ymin, ymax], interpolation="nearest")
ax.set_title(f"Mask (green = kept) | {source}" + (f", coastal buffer {buffer_m:g} m" if source != "none" else "") + f" | {os.path.basename(cslc)}", fontsize=10)
ax.set_xlabel(f"Easting (EPSG:{epsg})"); ax.set_ylabel("Northing")
fig.savefig(os.path.splitext(out)[0] + ".png", dpi=120); print("  saved:", os.path.splitext(out)[0] + ".png")
PY
  echo "$mset" > "$mstamp"
fi

echo
if [ "$SNOW_SCREENING" = no ]; then
  echo "---------- 6B. Snow screening: skipped (SNOW_SCREENING=no) ----------"
  echo "  step 7 keeps the dates inside SEL_START/SEL_END and SEL_MONTHS, minus SEL_EXCLUDE_DATES"
  echo; echo "mask: $MASK (+ .png)"
  return 0
fi
echo "---------- 6B. Snow screening ($SNOW_WORKERS pairs at a time) ----------"
need_keys SNOW_LOOKS SNOW_BANDS SNOW_REF_MONTHS SNOW_WORKERS SNOW_AREA SNOW_AOI_BUFFER_KM || return 1
[[ $SNOW_AREA == aoi || $SNOW_AREA == burst ]] || { echo "ERROR: SNOW_AREA must be aoi or burst"; return 1; }
[ -f "$DEM" ] || { echo "ERROR: $DEM not found - run step 2 first"; return 1; }
mkdir -p "$SCR_D"
python -u - "$CSLC_DIR/$CID/2*/*.h5" "$MASK" "$DEM" "$SCR" "$POL" "$SNOW_LOOKS" "$SNOW_BANDS" "$SNOW_REF_MONTHS" "$SNOW_WORKERS" \
    "$SNOW_AREA" "$AOI" "$SNOW_AOI_BUFFER_KM" "$SCR_D" <<'PY' || { echo "ERROR in 6B"; return 1; }
# For every date, on multilooked land cells and per elevation band:
#   dsig : backscatter change (dB) against a snow-free reference (median of the reference months)
#   wet  : fraction of land cells with dsig < -3 dB (wet-snow criterion, Nagler & Rott 2000)
#   coh  : coherence with the previous and the next date (dry snow / snowfall decorrelates)
import csv, glob, multiprocessing, os, re, sys, warnings
warnings.filterwarnings("ignore", category=RuntimeWarning)   # all-NaN cells (water) are expected
from concurrent.futures import ProcessPoolExecutor
from datetime import datetime
import numpy as np, h5py
from osgeo import gdal
gdal.UseExceptions()
pattern, mask_path, dem, out, POL = sys.argv[1:6]
LX, LY = map(int, sys.argv[6].split())
bands = [int(float(b)) for b in sys.argv[7].split()]
ref_months = [int(m) for m in sys.argv[8].split()]
workers = int(sys.argv[9])
area, aoi_wkt, aoi_buf_km = sys.argv[10], sys.argv[11], float(sys.argv[12])
stack_dir = sys.argv[13]                                      # burst folder: shared by the sites of one burst
from shapely import wkt as _wkt
lat0 = _wkt.loads(aoi_wkt).centroid.y
def snow_season(y):                                           # shaded season: Nov-Apr (north), May-Oct (south)
    return (datetime(y - 1, 11, 1), datetime(y, 5, 1)) if lat0 >= 0 else (datetime(y, 5, 1), datetime(y, 11, 1))
season_txt = "Nov-Apr" if lat0 >= 0 else "May-Oct"

def ml_sum(z):
    ny, nx = (z.shape[0] // LY) * LY, (z.shape[1] // LX) * LX
    return z[:ny, :nx].reshape(ny // LY, LY, nx // LX, LX).sum(axis=(1, 3))

def read_slc(path, mask):
    with h5py.File(path, "r") as h: s = np.nan_to_num(h[f"/data/{POL}"][()])
    s[~mask] = 0
    return s

def pair_task(args):
    fi, fj, mask_npy = args
    mask = np.load(mask_npy)
    si, sj = read_slc(fi, mask), read_slc(fj, mask)
    pi, pj, cij = ml_sum(np.abs(si) ** 2), ml_sum(np.abs(sj) ** 2), ml_sum(si * np.conj(sj))
    return pi.astype("f4"), pj.astype("f4"), (np.abs(cij) / np.sqrt(pi * pj + 1e-30)).astype("f4")

date_of = lambda p: re.findall(r"(\d{8})", os.path.basename(p))[-1]
files = sorted(glob.glob(pattern), key=date_of)
dates = [datetime.strptime(date_of(p), "%Y%m%d") for p in files]
keys = np.array([d.strftime("%Y%m%d") for d in dates], dtype="S8")
print(f"  {len(files)} CSLCs: {dates[0]:%Y-%m-%d} -> {dates[-1]:%Y-%m-%d} | looks {LX} x {LY}")

mask = gdal.Open(mask_path).ReadAsArray().astype(bool)
landfrac = ml_sum(mask.astype("f4")) / (LX * LY)
ref = gdal.Open(mask_path); gt, nx, ny = ref.GetGeoTransform(), ref.RasterXSize, ref.RasterYSize
elev_full = gdal.Warp("", dem, format="MEM", dstSRS=ref.GetProjection(), width=nx, height=ny, resampleAlg="bilinear",
                      outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray().astype("f4")
elev = ml_sum(elev_full) / (LX * LY); del elev_full

stack = os.path.join(stack_dir, "ml_stack.h5")
reuse = False
if os.path.exists(stack):
    with h5py.File(stack, "r") as h:
        reuse = (tuple(h.attrs.get("looks_xy", ())) == (LX, LY) and h["dates"].shape == keys.shape
                 and (h["dates"][()] == keys).all() and h.attrs.get("mask", "") == os.path.abspath(mask_path)
                 and h.attrs.get("mask_mtime", 0) == os.path.getmtime(mask_path))
if reuse:
    print("  ml_stack.h5 matches dates, looks and mask - CSLCs are not read again")
    with h5py.File(stack, "r") as h: power, coh = h["power"][()], h["coh_next"][()]
else:
    n = len(files); shp = landfrac.shape
    mask_npy = os.path.join(stack_dir, "_mask.npy"); np.save(mask_npy, mask)
    tmp = stack + ".part"
    with h5py.File(tmp, "w") as h:
        h["dates"] = keys
        P = h.create_dataset("power", (n,) + shp, "f4"); C = h.create_dataset("coh_next", (n - 1,) + shp, "f4")
        tasks = [(files[k], files[k + 1], mask_npy) for k in range(n - 1)]
        with ProcessPoolExecutor(workers, mp_context=multiprocessing.get_context("fork")) as ex:
            for k, (pi, pj, c) in enumerate(ex.map(pair_task, tasks)):
                P[k] = pi; P[k + 1] = pj; C[k] = c
                print(f"  [{k + 1}/{n - 1}] {dates[k]:%Y-%m-%d} -> {dates[k + 1]:%Y-%m-%d}", flush=True)
        h.attrs["looks_xy"] = (LX, LY); h.attrs["mask"] = os.path.abspath(mask_path)
        h.attrs["mask_mtime"] = os.path.getmtime(mask_path)
        power, coh = P[()], C[()]
    os.replace(tmp, stack); os.remove(mask_npy)
    print("  saved:", stack)

# area used for the statistics: whole burst, or AOI + buffer
area_txt = "whole burst"
if area == "aoi":
    from osgeo import osr
    from shapely import wkt as _wkt
    from shapely.geometry import Polygon
    from matplotlib.path import Path as _Path
    utm = osr.SpatialReference(); utm.SetFromUserInput(ref.GetProjection())          # CSLC projection (UTM)
    ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
    for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
    tr = osr.CoordinateTransformation(ll, utm)
    lonlat = [((x + 540) % 360 - 180, y) for x, y in _wkt.loads(aoi_wkt).exterior.coords]   # -199.9 -> 160.1
    poly = Polygon([tr.TransformPoint(x, y)[:2] for x, y in lonlat]).buffer(aoi_buf_km * 1000)
    ny_c, nx_c = landfrac.shape
    cx = gt[0] + (np.arange(nx_c) * LX + LX / 2) * gt[1]
    cy = gt[3] + (np.arange(ny_c) * LY + LY / 2) * gt[5]
    XX, YY = np.meshgrid(cx, cy)
    inside = _Path(np.array(poly.exterior.coords)).contains_points(np.c_[XX.ravel(), YY.ravel()]).reshape(landfrac.shape)
    if not inside.any(): sys.exit("ERROR: the AOI does not overlap the burst grid")
    landfrac = np.where(inside, landfrac, 0)
    area_txt = f"AOI + {aoi_buf_km:g} km"
print(f"  statistics area: {area_txt} ({int((landfrac >= 0.5).sum()):,} land cells)")

# statistics per date and band
n = len(dates); min_land = 0.5
db = 10 * np.log10(power + 1e-30); db[:, landfrac < min_land] = np.nan
ref_idx = [k for k, d in enumerate(dates) if d.month in ref_months]
if len(ref_idx) < 3:
    print("  WARNING: fewer than 3 dates in the reference months - all dates used as reference"); ref_idx = list(range(n))
dsig = db - np.nanmedian(db[ref_idx], axis=0)
rows = []
for k, d in enumerate(dates):
    r = {"date": d.strftime("%Y-%m-%d"), "month": d.month,
         "dt_prev": (d - dates[k - 1]).days if k > 0 else "", "dt_next": (dates[k + 1] - d).days if k < n - 1 else ""}
    for lo, hi in zip(bands[:-1], bands[1:]):
        sel = (landfrac >= min_land) & (elev > lo) & (elev <= hi); t = f"{lo}-{hi}m"
        v = dsig[k][sel]; v = v[np.isfinite(v)]
        r[f"dsig_{t}"] = round(float(np.median(v)), 2) if v.size else ""
        r[f"wet_{t}"] = round(float((v < -3).mean()), 3) if v.size else ""
        r[f"cohp_{t}"] = round(float(np.nanmedian(coh[k - 1][sel])), 3) if k > 0 and sel.any() else ""
        r[f"cohn_{t}"] = round(float(np.nanmedian(coh[k][sel])), 3) if k < n - 1 and sel.any() else ""
        r[f"ncell_{t}"] = int(sel.sum())
    rows.append(r)
csv_path = os.path.join(out, "snow_screening.csv")
with open(csv_path, "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0].keys())); w.writeheader(); w.writerows(rows)
print("  saved:", csv_path)

import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt, matplotlib.dates as mdates
tags = [f"{lo}-{hi}m" for lo, hi in zip(bands[:-1], bands[1:])]
cols = ["#1b7f79", "#d08c2f", "#5b4a9e", "#b8423a", "#3b6fb6", "#6b8e23"]
f = lambda key: np.array([np.nan if r[key] == "" else float(r[key]) for r in rows])
fig, ax = plt.subplots(3, 1, figsize=(15, 9.5), sharex=True, constrained_layout=True)
for a_ in ax:
    for y in range(dates[0].year, dates[-1].year + 1):
        a_.axvspan(*snow_season(y), color="#e9eef5", zorder=0)
    a_.grid(alpha=0.3, lw=0.6)
for t, c in zip(tags, cols):
    ax[0].plot(dates, f(f"dsig_{t}"), "-o", ms=3, lw=1, color=c, label=t)
    ax[1].plot(dates, f(f"wet_{t}"), "-o", ms=3, lw=1, color=c, label=t)
    ax[2].plot(dates, np.fmax(f(f"cohp_{t}"), f(f"cohn_{t}")), "-o", ms=3, lw=1, color=c, label=t)
ax[0].axhline(-3, color="k", lw=0.8, ls="--")
ax[0].set_ylabel("median Δσ0 vs snow-free ref (dB)"); ax[1].set_ylabel("fraction of land cells\nwith Δσ0 < −3 dB")
ax[2].set_ylabel("max coherence with\nprevious / next date")
ax[0].set_title(f"Snow screening on land cells by elevation band - area: {area_txt} (reference months {ref_months}; shaded = {season_txt})", fontsize=11)
ax[0].legend(ncol=len(tags), fontsize=9, loc="lower left")
ax[2].xaxis.set_major_locator(mdates.YearLocator()); ax[2].xaxis.set_minor_locator(mdates.MonthLocator((1, 4, 7, 10)))
png = os.path.join(out, "snow_screening.png"); fig.savefig(png, dpi=130); print("  saved:", png)

print("\n===== STEP 6 SUMMARY =====")
print(f"dates: {n} | reference dates (months {ref_months}): {len(ref_idx)} | area: {area_txt}")
print(f"{'band':>12s} {'land cells':>11s} {'median wet':>11s} {'median coh':>11s}")
for t in tags:
    wv, cv = f(f"wet_{t}"), np.fmax(f(f"cohp_{t}"), f(f"cohn_{t}"))
    nc = rows[0][f'ncell_{t}']
    wtxt = f"{np.nanmedian(wv):>11.3f}" if np.isfinite(wv).any() else f"{'-':>11s}"
    ctxt = f"{np.nanmedian(cv):>11.3f}" if np.isfinite(cv).any() else f"{'-':>11s}"
    print(f"{t:>12s} {nc:>11d} {wtxt} {ctxt}" + ("   <- WARNING: too few cells; change SNOW_BANDS or SNOW_AOI_BUFFER_KM" if nc < 100 else ""))
PY
echo "mask: $MASK (+ .png) | screening: $SCR/snow_screening.csv and .png"
}

main 2>&1 | tee -a "$W/logs/step6_mask_snow.log"
exit "${PIPESTATUS[0]}"
