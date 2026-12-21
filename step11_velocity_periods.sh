#!/bin/bash
# =====================================================================
#  STEP 11 - LOS velocity in separate periods (e.g. before and after the eruption)
#    For every period of VEL_PERIODS, a straight line is fitted per pixel to the dolphin
#    time series of the dates inside the period -> velocity and its standard error (mm/yr).
#    Dates between periods (e.g. the co-dyke step) belong to no fit.
#    Outputs: GeoTIFF + Google Earth KMZ per period; PNG quicklooks. Names carry period name and dates.
#  VEL_PERIODS empty = one period with all dates (the same fit as step 10, plus its standard error).
#  Read-only on the dolphin outputs. Run inside the project folder:   bash <package>/step11_velocity_periods.sh
#  Needs step 10. Details: step11_guide.txt
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$W" || exit 1
OUT="$DOL/velocity_periods"; [ "$DERAMP" = no ] || OUT="$DOL/velocity_periods_${DERAMP}_ramp_removed"
mkdir -p logs

main() {
header 11
ls "$DOL"/timeseries/2*_2*.tif >/dev/null 2>&1 || { echo "ERROR: no time series in $DOL/timeseries - run step 10 first"; return 1; }
need_keys ENV_PLOT VEL_TCOH_MIN VEL_MIN_DATES QC_ZOOM_KM || return 1
resolve_ref || return 1
PERIODS=$VEL_PERIODS
[ -n "$PERIODS" ] || { PERIODS="all:1900-01-01:2999-12-31"; echo "VEL_PERIODS empty -> one period with all dates"; }
for p in $PERIODS; do
  [[ $p =~ ^[A-Za-z0-9_-]+:[0-9]{4}-[0-9]{2}-[0-9]{2}:[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "ERROR: VEL_PERIODS entry '$p' must be name:YYYY-MM-DD:YYYY-MM-DD"; return 1; }
done
find_kmz || return 1
mkdir -p "$OUT"
activate_env "$ENV_PLOT" || return 1
ensure_deramp || return 1
echo "env: $ENV_PLOT | time series: $TS_DIR | output: $OUT"
[ -z "$VEL_EXCLUDE_DATES" ] || echo "dates left out of the fits (VEL_EXCLUDE_DATES): $VEL_EXCLUDE_DATES"
if [ "$SNOW_SCREENING" = yes ] || [ -n "$SEL_MONTHS" ]; then DATES_TXT="snow-free dates (months ${SEL_MONTHS:-all})"; else DATES_TXT="all dates"; fi
[ "$DERAMP" = no ] || DATES_TXT="$DATES_TXT, $DERAMP ramp removed"

python -u - "$DOL" "$MASK" "$OUT" "$PERIODS" "$VEL_TCOH_MIN" "$VEL_MIN_DATES" "$REF_RC" \
    "$AOI" "$SUMMIT_LON" "$SUMMIT_LAT" "$SITE" "$QC_ZOOM_KM" "$KMZ_DIR" "$DATES_TXT" "$TS_DIR" "$VEL_EXCLUDE_DATES" <<'PY' || { echo "ERROR in step 11"; return 1; }
import glob, os, re, sys, warnings
from datetime import datetime
import numpy as np
from osgeo import gdal, osr
from shapely import wkt as _wkt
from matplotlib.path import Path as _Path
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
warnings.filterwarnings("ignore", category=RuntimeWarning); gdal.UseExceptions()
dol, mask_p, out, periods_s, tmin, nmin, ref, aoi_wkt, slon, slat, site, zoom, kmz_dir, dates_txt, ts_dir, vex = sys.argv[1:17]
vex = {x.replace("-", "") for x in vex.split()}
write_kmz = None
if kmz_dir: sys.path.insert(0, kmz_dir); from kmz_tools import write_kmz     # MAKE_KMZ=yes
tmin, nmin, zoom = float(tmin), int(nmin), float(zoom)
rr, rc = map(int, ref.split())
periods = []
for p in periods_s.split():
    name, a, b = p.split(":"); periods.append((name, datetime.fromisoformat(a), datetime.fromisoformat(b)))

# time series files: <ref date>_<date>.tif, displacement in metres relative to the first date
files = sorted(glob.glob(os.path.join(ts_dir, "2*_2*.tif")))
pair = lambda f: [datetime.strptime(x, "%Y%m%d") for x in re.findall(r"(\d{8})", os.path.basename(f))[:2]]
d0 = pair(files[0])[0]
series = [(d0, None)] + [(pair(f)[1], f) for f in files]          # the first date has zero displacement
print(f"time series: {len(series)} dates, {series[0][0]:%Y-%m-%d} -> {series[-1][0]:%Y-%m-%d}")
if vex:
    gone = [d for d, _ in series if f"{d:%Y%m%d}" in vex]
    series = [(d, f) for d, f in series if f"{d:%Y%m%d}" not in vex]
    print(f"left out (VEL_EXCLUDE_DATES): {' '.join(f'{d:%Y-%m-%d}' for d in gone) or 'none of them is in the series'}")

ds = gdal.Open(files[0]); gt, prj = ds.GetGeoTransform(), ds.GetProjection(); ny, nx = ds.RasterYSize, ds.RasterXSize
nod = ds.GetRasterBand(1).GetNoDataValue()
tc = gdal.Open(sorted(glob.glob(os.path.join(dol, "interferograms", "temporal_coherence*.tif")))[0]).ReadAsArray().astype("f4")
land = gdal.Warp("", mask_p, format="MEM", dstSRS=prj, width=nx, height=ny, resampleAlg="average",
                 outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray() > 0.5
good = land & (tc >= tmin)
r0, r1, c0, c1 = max(rr - 1, 0), rr + 2, max(rc - 1, 0), rc + 2

def load(f):
    if f is None: return np.zeros((ny, nx), "f8")
    a = gdal.Open(f).ReadAsArray().astype("f8")
    if nod is not None and not np.isnan(nod): a[a == nod] = np.nan
    a -= np.nanmean(a[r0:r1, c0:c1])                               # keep the reference at exactly zero
    return a * 1000                                                 # m -> mm

def write(path, arr):
    o = gdal.GetDriverByName("GTiff").Create(path, nx, ny, 1, gdal.GDT_Float32, ["COMPRESS=DEFLATE", "TILED=YES"])
    o.SetGeoTransform(gt); o.SetProjection(prj); b = o.GetRasterBand(1)
    b.SetNoDataValue(np.nan); b.WriteArray(np.where(good, arr, np.nan).astype("f4")); o = None

res = []
for name, a, b in periods:
    sel = [(d, f) for d, f in series if a <= d <= b]
    if len(sel) < nmin:
        print(f"\n{name}: only {len(sel)} dates in {a:%Y-%m-%d} -> {b:%Y-%m-%d} (VEL_MIN_DATES={nmin}) - skipped"); continue
    t = np.array([(d - sel[0][0]).days / 365.25 for d, _ in sel])
    # one pass over the rasters: sums for the least-squares line, NaN-aware per pixel
    n = np.zeros((ny, nx)); St = np.zeros((ny, nx)); Stt = np.zeros((ny, nx)); Sy = np.zeros((ny, nx))
    Sty = np.zeros((ny, nx)); Syy = np.zeros((ny, nx))
    for ti, (d, f) in zip(t, sel):
        y = load(f); ok = np.isfinite(y); y0 = np.where(ok, y, 0)
        n += ok; St += ok * ti; Stt += ok * ti * ti; Sy += y0; Sty += y0 * ti; Syy += y0 * y0
    Sxx = Stt - St ** 2 / np.maximum(n, 1); Sxy = Sty - St * Sy / np.maximum(n, 1)
    vel = np.where((n >= nmin) & (Sxx > 0), Sxy / Sxx, np.nan)
    ssr = np.maximum(Syy - Sy ** 2 / np.maximum(n, 1) - vel * Sxy, 0)
    sig = np.sqrt(ssr / np.maximum(n - 2, 1) / np.where(Sxx > 0, Sxx, np.nan))
    tag = f"{name}_{sel[0][0]:%Y%m%d}_{sel[-1][0]:%Y%m%d}"
    write(os.path.join(out, f"velocity_{tag}_mm_yr.tif"), vel)
    write(os.path.join(out, f"velocity_std_{tag}_mm_yr.tif"), sig)
    res.append((name, sel, vel, sig, tag))
    print(f"\n{name}: {len(sel)} dates, {sel[0][0]:%Y-%m-%d} -> {sel[-1][0]:%Y-%m-%d} ({t[-1]:.2f} yr)")
    print("  dates:", " ".join(f"{d:%Y-%m-%d}" for d, _ in sel))
    print(f"  saved: velocity_{tag}_mm_yr.tif, velocity_std_{tag}_mm_yr.tif")

if not res: sys.exit("ERROR: no period has enough dates")
outside = [d for d, _ in series if not any(a <= d <= b for _, a, b in periods)]
if outside: print("\ndates in no period:", " ".join(f"{d:%Y-%m-%d}" for d in outside))

# AOI statistics and figure
utm = osr.SpatialReference(); utm.SetFromUserInput(prj); ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
tr = osr.CoordinateTransformation(ll, utm); wrap = lambda x: (x + 540) % 360 - 180
poly = np.array([tr.TransformPoint(wrap(x), y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
sx, sy = tr.TransformPoint(wrap(float(slon)), float(slat))[:2]
XX, YY = np.meshgrid(gt[0] + (np.arange(nx) + 0.5) * gt[1], gt[3] + (np.arange(ny) + 0.5) * gt[5])
inside = _Path(poly).contains_points(np.c_[XX.ravel(), YY.ravel()]).reshape((ny, nx))
print(f"\n{'period':>16s} {'pixels':>9s} {'median':>8s} {'2%':>8s} {'98%':>8s} {'median std':>11s}   (mm/yr, AOI, tcoh >= {tmin})")
for name, sel, vel, sig, tag in res:
    m = good & inside & np.isfinite(vel)
    if m.any():
        v = vel[m]
        print(f"{name:>16s} {m.sum():>9,} {np.median(v):>8.1f} {np.percentile(v, 2):>8.1f} {np.percentile(v, 98):>8.1f} {np.nanmedian(sig[m]):>11.1f}")
    print(f"{'':>16s} velocity at the reference (3x3): {np.nanmean(vel[r0:r1, c0:c1]):.2f} mm/yr")

# Google Earth KMZ per period (velocity and standard error); file names carry period name and dates
inv = osr.CoordinateTransformation(utm, ll)
rlon, rlat = inv.TransformPoint(float(XX[rr, rc]), float(YY[rr, rc]))[:2]
marks = [("summit", wrap(float(slon)), float(slat)), ("reference", rlon, rlat)]
print()
for name, sel, vel, sig, tag in (res if write_kmz else []):
    m = good & inside & np.isfinite(vel)
    lim = float(np.nanpercentile(np.abs(vel[m]), 98)) if m.any() else 10
    when = f"{name}: {sel[0][0]:%Y-%m-%d} to {sel[-1][0]:%Y-%m-%d} ({len(sel)} dates)"
    note = (f"LOS velocity, positive = toward the satellite; {dates_txt}; before tropospheric correction; "
            f"land, temporal coherence >= {tmin}; reference = 3x3 pixels at row/col {rr} {rc}")
    k1 = write_kmz(os.path.join(out, f"velocity_{tag}_mm_yr.kmz"), np.where(good, vel, np.nan), gt, prj,
                   f"{site} LOS velocity {when}", "LOS velocity (mm/yr)", "RdBu_r", -lim, lim, note, marks)
    ms = good & inside & np.isfinite(sig)
    smax = float(np.nanpercentile(sig[ms], 98)) if ms.any() else 5
    k2 = write_kmz(os.path.join(out, f"velocity_std_{tag}_mm_yr.kmz"), np.where(good, sig, np.nan), gt, prj,
                   f"{site} velocity standard error {when}", "standard error (mm/yr)", "viridis", 0, smax, note, marks)
    print(f"saved: {os.path.basename(k1)}, {os.path.basename(k2)}")

alltag = "__".join(tag for *_, tag in res)                       # all periods (name_first_last) in the figure names
km = lambda v_: v_ / 1e3
ext = [km(gt[0]), km(gt[0] + gt[1] * nx), km(gt[3] + gt[5] * ny), km(gt[3])]
fig, axs = plt.subplots(1, len(res), figsize=(9.5 * len(res), 9), constrained_layout=True, squeeze=False)
for ax, (name, sel, vel, sig, tag) in zip(axs.ravel(), res):
    m = good & inside & np.isfinite(vel)
    lim = float(np.nanpercentile(np.abs(vel[m]), 98)) if m.any() else 10
    im = ax.imshow(np.where(good, vel, np.nan), cmap="RdBu_r", vmin=-lim, vmax=lim, extent=ext, interpolation="nearest")
    ax.plot(km(poly[:, 0]), km(poly[:, 1]), color="#2a9d8f", lw=1.2)
    ax.plot(km(sx), km(sy), "^", ms=10, mfc="none", mec="k", mew=1.6)
    ax.plot(km(XX[rr, rc]), km(YY[rr, rc]), "s", ms=9, mfc="#ffd23f", mec="k", label="reference")
    ax.set_xlim(km(poly[:, 0].min()) - zoom, km(poly[:, 0].max()) + zoom)
    ax.set_ylim(km(poly[:, 1].min()) - zoom, km(poly[:, 1].max()) + zoom)
    ax.set_facecolor("#e6eaef"); ax.legend(loc="upper right"); ax.set_xlabel("Easting (km)"); ax.set_ylabel("Northing (km)")
    fig.colorbar(im, ax=ax, shrink=0.75, label="LOS velocity (mm/yr), positive = toward the satellite")
    ax.set_title(f"{name}: {sel[0][0]:%Y-%m-%d} → {sel[-1][0]:%Y-%m-%d} ({len(sel)} dates)", fontsize=12)
if not write_kmz: print("KMZ: off (MAKE_KMZ=no)")
fig.suptitle(f"{site} - LOS velocity per period ({dates_txt}, before tropospheric correction; "
             f"land, temporal coherence ≥ {tmin}; each panel has its own colour scale)", fontsize=11)
png = os.path.join(out, f"velocity_{alltag}_quicklook.png"); fig.savefig(png, dpi=130); plt.close(fig)

fig, axs = plt.subplots(1, len(res), figsize=(9.5 * len(res), 9), constrained_layout=True, squeeze=False)
for ax, (name, sel, vel, sig, tag) in zip(axs.ravel(), res):
    m = good & inside & np.isfinite(sig)
    im = ax.imshow(np.where(good, sig, np.nan), cmap="viridis", vmin=0, vmax=float(np.nanpercentile(sig[m], 98)) if m.any() else 5,
                   extent=ext, interpolation="nearest")
    ax.plot(km(poly[:, 0]), km(poly[:, 1]), color="#ff6b6b", lw=1.2)
    ax.set_xlim(km(poly[:, 0].min()) - zoom, km(poly[:, 0].max()) + zoom)
    ax.set_ylim(km(poly[:, 1].min()) - zoom, km(poly[:, 1].max()) + zoom)
    ax.set_facecolor("#e6eaef"); fig.colorbar(im, ax=ax, shrink=0.75, label="standard error (mm/yr)")
    ax.set_title(f"{name}: standard error of the velocity", fontsize=12)
png2 = os.path.join(out, f"velocity_std_{alltag}_quicklook.png"); fig.savefig(png2, dpi=130); plt.close(fig)
print(f"\nsaved: {png}\n       {png2}")
PY
echo; echo "===== STEP 11 SUMMARY ====="
echo "output folder: $OUT"
}

main 2>&1 | tee -a "$W/logs/step11_velocity_periods.log"
exit "${PIPESTATUS[0]}"
