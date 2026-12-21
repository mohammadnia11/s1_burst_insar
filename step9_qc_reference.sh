#!/bin/bash
# =====================================================================
#  STEP 9 - Quality check of the dolphin wrapped phase and reference-point candidates
#    9A temporal coherence by elevation band (whole burst and AOI), mean |closure phase|
#    9B reference candidates: far enough from the summit, coherent, and linked to the
#       volcano through coherent pixels (so unwrapping errors do not sit between them)
#    9C figures: full burst, AOI quality layers, example interferograms
#  Read-only on the dolphin outputs. Run inside the project folder:   bash <package>/step9_qc_reference.sh
#  Needs step 8. Details: step9_guide.txt
#  Then write the chosen "row col" in DOLPHIN_REF_POINT of config.cfg (or leave DOLPHIN_REF_POINT=auto = candidate #1).
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$W" || exit 1
OUT="$DOL/qc"
mkdir -p logs

main() {
header 9
ls "$DOL"/interferograms/temporal_coherence_*.tif >/dev/null 2>&1 || { echo "ERROR: no dolphin output in $DOL - run step 8 first"; return 1; }
[ -f "$DEM" ] || { echo "ERROR: $DEM not found (BURST_DIR?)"; return 1; }
need_keys ENV_PLOT REF_MIN_KM REF_MAX_KM REF_TCOH_MIN REF_CONNECT_TCOH REF_EDGE_KM QC_ZOOM_KM || return 1
need_number SUMMIT_LON SUMMIT_LAT REF_MIN_KM REF_MAX_KM REF_TCOH_MIN REF_CONNECT_TCOH REF_EDGE_KM QC_ZOOM_KM || return 1
mkdir -p "$OUT"
activate_env "$ENV_PLOT" || return 1
echo "env: $ENV_PLOT | dolphin folder: $DOL | output: $OUT"
[ "$SUMMIT_FROM_AOI" = yes ] && echo "SUMMIT_LON/LAT empty -> centre of the AOI is used: $SUMMIT_LON $SUMMIT_LAT"

python -u - "$DOL/interferograms" "$MASK" "$DEM" "$OUT" "$AOI" "$SUMMIT_LON" "$SUMMIT_LAT" "$REF_MIN_KM" "$REF_MAX_KM" \
    "$REF_TCOH_MIN" "$REF_CONNECT_TCOH" "$QC_ZOOM_KM" "$SNOW_BANDS" "$SITE" "$REF_EDGE_KM" "$QC_IFG_PAIRS" <<'PY' || { echo "ERROR in step 9"; return 1; }
import csv, glob, os, re, sys, warnings
from datetime import datetime
import numpy as np
from osgeo import gdal, osr
from scipy import ndimage
from shapely import wkt as _wkt
from matplotlib.path import Path as _Path
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
warnings.filterwarnings("ignore", category=RuntimeWarning)
gdal.UseExceptions()
(D, mask_path, dem_path, out, aoi_wkt, slon, slat, rmin, rmax, tmin, tconn, zoom, bands, site) = sys.argv[1:15]
slon, slat, rmin, rmax, tmin, tconn, zoom = map(float, (slon, slat, rmin, rmax, tmin, tconn, zoom))
bands = [float(b) for b in bands.split()]
edge_km = float(sys.argv[15]); ifg_pairs = sys.argv[16].split() if len(sys.argv) > 16 else []
first = lambda pat: (sorted(glob.glob(os.path.join(D, pat))) or [None])[0]
f_tcoh, f_sim, f_ampd = first("temporal_coherence*.tif"), first("similarity*.tif"), first("amp_dispersion*.tif")
f_ifgs = sorted(glob.glob(os.path.join(D, "*.int.tif")))
f_clos = sorted(glob.glob(os.path.join(D, "closure_phase_*.tif")))
print(f"interferograms: {len(f_ifgs)} | closure-phase triplets: {len(f_clos)}")

ds = gdal.Open(f_tcoh); gt = ds.GetGeoTransform(); prj = ds.GetProjection()
tcoh = ds.ReadAsArray().astype("f4"); ny, nx = tcoh.shape
def on_grid(path, alg):
    return gdal.Warp("", path, format="MEM", dstSRS=prj, width=nx, height=ny, resampleAlg=alg,
                     outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray().astype("f4")
read = lambda p: gdal.Open(p).ReadAsArray().astype("f4") if p else None
mask = on_grid(mask_path, "average") > 0.5
elev = on_grid(dem_path, "bilinear")
sim, ampd = read(f_sim), read(f_ampd)
valid = np.isfinite(tcoh) & (tcoh > 0)                      # inside the burst footprint of the dolphin output
tcoh[~mask | (tcoh <= 0)] = np.nan
edge_dist = ndimage.distance_transform_edt(valid & mask) * gt[1] / 1000   # km to the nearest invalid / water pixel

# coordinates
utm = osr.SpatialReference(); utm.SetFromUserInput(prj)
ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
to_utm, to_ll = osr.CoordinateTransformation(ll, utm), osr.CoordinateTransformation(utm, ll)
wrap = lambda x: (x + 540) % 360 - 180
sx, sy = to_utm.TransformPoint(wrap(slon), slat)[:2]
sc, sr = int((sx - gt[0]) / gt[1]), int((sy - gt[3]) / gt[5])
if not (0 <= sr < ny and 0 <= sc < nx): sys.exit("ERROR: SUMMIT_LON/LAT is outside the dolphin grid")
poly = np.array([to_utm.TransformPoint(wrap(x), y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
XX, YY = np.meshgrid(gt[0] + (np.arange(nx) + 0.5) * gt[1], gt[3] + (np.arange(ny) + 0.5) * gt[5])
inside = _Path(poly).contains_points(np.c_[XX.ravel(), YY.ravel()]).reshape(tcoh.shape)
dist = np.hypot(XX - sx, YY - sy) / 1000
print(f"grid {nx} x {ny} | pixel {gt[1]:.0f} x {abs(gt[5]):.0f} m | summit pixel (row, col) = ({sr}, {sc})")

# ---- 9A statistics ----
print("\n---------- 9A. Temporal coherence on land, by elevation band ----------")
print(f"{'band':>12s} {'area':>6s} {'n':>9s} {'median':>7s} {'>=0.5':>7s} {'>=0.7':>7s}")
for area, sel0 in (("burst", mask), ("AOI", mask & inside)):
    for lo, hi in zip(bands[:-1], bands[1:]):
        v = tcoh[sel0 & (elev > lo) & (elev <= hi) & np.isfinite(tcoh)]
        if v.size:
            print(f"{int(lo):>5}-{int(hi):<5}m {area:>6s} {v.size:>9,} {np.median(v):>7.2f} "
                  f"{(v >= 0.5).mean()*100:>6.1f}% {(v >= 0.7).mean()*100:>6.1f}%")
clos = None
if f_clos:
    acc = np.zeros((ny, nx), "f4")
    for f in f_clos: acc += np.abs(np.nan_to_num(read(f)))
    clos = acc / len(f_clos); clos[~mask] = np.nan
    v = clos[mask & inside & np.isfinite(clos) & (tcoh >= 0.5)]
    if v.size: print(f"mean |closure phase| on coherent AOI pixels (tcoh >= 0.5): median {np.median(v):.2f} rad")

# ---- 9B reference candidates ----
print("\n---------- 9B. Reference candidates ----------")
tsm = ndimage.uniform_filter(np.nan_to_num(tcoh), 3)
lab, _ = ndimage.label(mask & (tsm >= tconn))
seed = lab[(dist <= 3) & (lab > 0)]
if seed.size:
    comp = lab == np.bincount(seed).argmax()
    print(f"coherent region linked to the volcano (3x3 tcoh >= {tconn}): {comp.sum() * gt[1] * abs(gt[5]) / 1e6:.1f} km2")
else:
    comp = mask.copy(); print(f"WARNING: no pixels with tcoh >= {tconn} within 3 km of the summit - connectivity not used")
ring = mask & (dist >= rmin) & (dist <= rmax) & (tsm >= tmin) & (edge_dist >= edge_km)
cand = ring & comp
print(f"candidates ({rmin:g}-{rmax:g} km from the summit, 3x3 tcoh >= {tmin}, >= {edge_km:g} km from the data edge, "
      f"linked to the volcano): {cand.sum():,} pixels")
if not cand.any() and ring.any():
    cand = ring
    print(f"WARNING: no linked candidate - listing coherent pixels that are NOT linked to the volcano through "
          f"tcoh >= {tconn} (linked = no). Unwrapping errors may then sit between reference and volcano; "
          f"consider lowering REF_CONNECT_TCOH or changing REF_MIN_KM / REF_MAX_KM.")
picks, cr, cc = [], *np.where(cand)
for k in np.argsort(-tsm[cand]):
    r, c = cr[k], cc[k]
    if all(np.hypot((r - pr) * gt[5], (c - pc) * gt[1]) > 700 for pr, pc in picks): picks.append((r, c))
    if len(picks) == 6: break
rows = []
for r, c in picks:
    e, n_ = XX[r, c], YY[r, c]; lo_, la_ = to_ll.TransformPoint(e, n_)[:2]
    rows.append(dict(row=int(r), col=int(c), linked="yes" if comp[r, c] else "no", lon=round(lo_, 5), lat=round(la_, 5), easting=round(e), northing=round(n_),
                     elev_m=round(float(elev[r, c])), dist_km=round(float(dist[r, c]), 2), edge_km=round(float(edge_dist[r, c]), 2), tcoh3x3=round(float(tsm[r, c]), 3),
                     similarity=round(float(sim[r, c]), 3) if sim is not None else "",
                     amp_dispersion=round(float(ampd[r, c]), 3) if ampd is not None else "",
                     closure_rad=round(float(clos[r, c]), 3) if clos is not None else ""))
with open(os.path.join(out, "reference_candidates.csv"), "w", newline="") as fh:
    if rows: w = csv.DictWriter(fh, fieldnames=list(rows[0].keys())); w.writeheader(); w.writerows(rows)
if not rows: print("WARNING: no candidate - lower REF_TCOH_MIN or widen REF_MIN_KM / REF_MAX_KM")
for i, r in enumerate(rows, 1):
    print(f"  #{i}  row {r['row']:>5} col {r['col']:>5} | {r['lat']:.4f}N {r['lon']:.4f}E | {r['elev_m']:>5} m "
          f"| {r['dist_km']:>5.2f} km (edge {r['edge_km']:.1f} km) | tcoh {r['tcoh3x3']:.2f} | closure {r['closure_rad']} | linked {r['linked']}")

# ---- 9C figures ----
km = lambda v: v / 1e3
full = [km(gt[0]), km(gt[0] + gt[1] * nx), km(gt[3] + gt[5] * ny), km(gt[3])]
zx0, zx1 = poly[:, 0].min() - zoom * 1e3, poly[:, 0].max() + zoom * 1e3
zy0, zy1 = poly[:, 1].min() - zoom * 1e3, poly[:, 1].max() + zoom * 1e3
def deco(ax, refs=True, zoomed=True):
    ax.plot(km(poly[:, 0]), km(poly[:, 1]), color="#3bd3c9", lw=1.2)
    ax.plot(km(sx), km(sy), "^", ms=9, mfc="none", mec="w", mew=1.6)
    t = np.linspace(0, 2 * np.pi, 200)
    for R in (rmin, rmax): ax.plot(km(sx) + R * np.cos(t), km(sy) + R * np.sin(t), "w--", lw=0.7)
    if refs:
        for i, r in enumerate(rows, 1):
            ax.plot(km(r["easting"]), km(r["northing"]), "o", ms=7, mfc="#ffd23f", mec="k")
            ax.annotate(str(i), (km(r["easting"]), km(r["northing"])), xytext=(4, 4), textcoords="offset points",
                        fontsize=9, weight="bold", color="w")
    if zoomed: ax.set_xlim(km(zx0), km(zx1)); ax.set_ylim(km(zy0), km(zy1))
    ax.set_facecolor("#dfe6ee"); ax.set_xlabel("Easting (km)"); ax.set_ylabel("Northing (km)")
land = lambda a: np.where(mask, a, np.nan)

fig, ax = plt.subplots(figsize=(15, 15 * ny * abs(gt[5]) / (nx * gt[1]) + 1.2), constrained_layout=True)
im = ax.imshow(tcoh, cmap="magma", vmin=0, vmax=1, extent=full, interpolation="nearest")
fig.colorbar(im, ax=ax, shrink=0.85, label="temporal coherence"); deco(ax, zoomed=False)
ax.set_title(f"{site}: temporal coherence (land), AOI, summit ▲, {rmin:g}/{rmax:g} km rings, candidates ●", fontsize=11)
fig.savefig(os.path.join(out, "qc_tcoh_full.png"), dpi=130); plt.close(fig)

layers = [(tcoh, "Temporal coherence", "magma", (0, 1)), (sim, "Phase similarity", "viridis", (0, 1)),
          (clos, "Mean |closure phase| (rad)", "inferno_r", (0, 1.5)), (ampd, "Amplitude dispersion", "cividis_r", (0, 1))]
fig, axs = plt.subplots(2, 2, figsize=(14, 12), constrained_layout=True)
for ax, (arr, t, cm, vr) in zip(axs.ravel(), layers):
    if arr is None: ax.set_title(t + " (not found)"); continue
    im = ax.imshow(land(arr), cmap=cm, vmin=vr[0], vmax=vr[1], extent=full, interpolation="nearest")
    fig.colorbar(im, ax=ax, shrink=0.8); ax.set_title(t, fontsize=11); deco(ax)
fig.suptitle(f"{site} - wrapped-phase quality around the AOI", fontsize=12)
fig.savefig(os.path.join(out, "qc_aoi_quality.png"), dpi=130); plt.close(fig)

def dates_of(f):
    return [datetime.strptime(x, "%Y%m%d") for x in re.findall(r"(\d{8})", os.path.basename(f))[:2]]
info = [(f, *dates_of(f)) for f in f_ifgs]
# top row: three short pairs spread over the stack; bottom row: the three longest pairs (e.g. across a winter gap)
span = lambda i: (i[2] - i[1]).days
dmin = min(span(i) for i in info) if info else 0
short = sorted([i for i in info if span(i) <= max(dmin, 12)], key=lambda i: i[1])
pick = [short[k] for k in np.unique(np.linspace(0, len(short) - 1, 3).astype(int))] if short else []
pick += sorted([i for i in info if i not in pick], key=span)[::-1][:3]
fig, axs = plt.subplots(2, 3, figsize=(17, 11), constrained_layout=True)
im = None
for ax, (f, d1, d2) in zip(axs.ravel(), pick):
    ph = np.angle(gdal.Open(f).ReadAsArray())
    im = ax.imshow(land(ph), cmap="twilight", vmin=-np.pi, vmax=np.pi, extent=full, interpolation="nearest")
    ax.set_title(f"{d1:%Y-%m-%d} → {d2:%Y-%m-%d} ({(d2 - d1).days} d)", fontsize=10); deco(ax, refs=False)
for ax in axs.ravel()[len(pick):]: ax.axis("off")
if im is not None: fig.colorbar(im, ax=axs, shrink=0.6, label="wrapped phase (rad)")
fig.suptitle("Phase-linked interferograms: top = short pairs spread over the stack, bottom = the longest pairs", fontsize=12)
fig.savefig(os.path.join(out, "qc_ifgs.png"), dpi=120); plt.close(fig)

sel = []
for pr in ifg_pairs:
    f = os.path.join(D, f"{pr}.int.tif")
    if os.path.exists(f): sel.append((f, *dates_of(f)))
    else: print(f"WARNING: QC_IFG_PAIRS {pr} not found in {D} (only nearest-N pairs exist)")
if sel:
    fig, axs = plt.subplots(1, len(sel), figsize=(8.5 * len(sel), 8), constrained_layout=True, squeeze=False)
    for ax, (f, d1, d2) in zip(axs.ravel(), sel):
        ph = np.angle(gdal.Open(f).ReadAsArray())
        im = ax.imshow(land(ph), cmap="twilight", vmin=-np.pi, vmax=np.pi, extent=full, interpolation="nearest")
        ax.set_title(f"{d1:%Y-%m-%d} → {d2:%Y-%m-%d} ({(d2 - d1).days} d) with reference candidates", fontsize=11); deco(ax)
    fig.colorbar(im, ax=axs, shrink=0.7, label="wrapped phase (rad)")
    fig.savefig(os.path.join(out, "qc_ifgs_selected.png"), dpi=130); plt.close(fig)

print("\n===== STEP 9 SUMMARY =====")
print("figures: qc_tcoh_full.png, qc_aoi_quality.png, qc_ifgs.png" + (", qc_ifgs_selected.png" if sel else "")
      + " | table: reference_candidates.csv")
if rows: print(f'suggested: DOLPHIN_REF_POINT="{rows[0]["row"]} {rows[0]["col"]}"  (candidate #1; check the figures first; '
              'DOLPHIN_REF_POINT=auto uses this candidate)')
PY
echo "output folder: $OUT"
}

main 2>&1 | tee -a "$W/logs/step9_qc_reference.log"
exit "${PIPESTATUS[0]}"
