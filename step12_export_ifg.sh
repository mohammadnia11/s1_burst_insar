#!/bin/bash
# =====================================================================
#  STEP 12 - export single interferograms (e.g. the co-eruption pair) with all their layers
#    For every pair: wrapped phase, unwrapped phase, LOS displacement, coherence,
#    connected components and misfit to the time series -> GeoTIFF + PNG + Google Earth KMZ,
#    plus an overview PNG and an info text file, in <dolphin folder>/ifg_<date1>_<date2>/
#  Read-only on the dolphin outputs. Run inside the project folder:   bash <package>/step12_export_ifg.sh
#  Consecutive interferograms inside IFG_SEQUENCE (+ one overview PNG):   bash <package>/step12_export_ifg.sh --sequence
#  Needs step 10. Details: step12_guide.txt
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags --sequence
cd "$W" || exit 1
mkdir -p logs
MODE=pairs; has_flag --sequence && MODE=sequence   # --sequence: consecutive pairs inside IFG_SEQUENCE

main() {
header 12
ls "$DOL"/unwrapped/*.unw.tif >/dev/null 2>&1 || { echo "ERROR: no unwrapped interferograms in $DOL/unwrapped - run step 10 first"; return 1; }
[ -f "$MASK" ] || { echo "ERROR: $MASK not found - run step 6 first"; return 1; }
need_keys ENV_PLOT QC_ZOOM_KM || return 1
resolve_ref || return 1
find_kmz || return 1
for p in $IFG_EXPORT_PAIRS; do
  [[ $p =~ ^[0-9]{8}_[0-9]{8}$ ]] || { echo "ERROR: IFG_EXPORT_PAIRS entry '$p' must be YYYYMMDD_YYYYMMDD"; return 1; }
done
if [ "$MODE" = sequence ]; then
  [[ $IFG_SEQUENCE =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}:[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
    || { echo "ERROR: IFG_SEQUENCE must be YYYY-MM-DD:YYYY-MM-DD in config.cfg (e.g. 2025-07-31:2025-12-31)"; return 1; }
else
  [ -n "$IFG_EXPORT_PAIRS" ] || [ -n "$VEL_PERIODS" ] || { echo "ERROR: set IFG_EXPORT_PAIRS (or VEL_PERIODS for the automatic choice) in config.cfg"; return 1; }
fi
activate_env "$ENV_PLOT" || return 1
ensure_deramp || return 1
echo "env: $ENV_PLOT | dolphin: $DOL | time series: $TS_DIR"

python -u - "$DOL" "$MASK" "$IFG_EXPORT_PAIRS" "$VEL_PERIODS" "$REF_RC" "$AOI" "$SUMMIT_LON" "$SUMMIT_LAT" \
    "$SITE" "$QC_ZOOM_KM" "$MODE" "$IFG_SEQUENCE" "$KMZ_DIR" "$TS_DIR" "$DERAMP" "$LIB" <<'PY' || { echo "ERROR in step 12"; return 1; }
import glob, os, re, sys, warnings
from datetime import datetime
import numpy as np
from osgeo import gdal, osr
from shapely import wkt as _wkt
from matplotlib.path import Path as _Path
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
warnings.filterwarnings("ignore", category=RuntimeWarning); gdal.UseExceptions()
dol, mask_p, pairs_s, periods_s, ref, aoi_wkt, slon, slat, site, zoom, mode, seq, kmz_dir, ts_dir, deramp, lib = sys.argv[1:17]
sys.path.insert(0, lib); from s1tools import ramp_fit
suffix = "" if deramp == "no" else f"_{deramp}_ramp_removed"                 # separate folders with DERAMP on
write_kmz = None
if kmz_dir: sys.path.insert(0, kmz_dir); from kmz_tools import write_kmz     # MAKE_KMZ=yes
rr, rc = map(int, ref.split()); zoom = float(zoom)
WL = 0.05546576                                                   # Sentinel-1 C-band wavelength (m), as in step 8
R2MM = WL / (4 * np.pi) * 1000                                    # 1 radian of phase = 4.41 mm of LOS change
day = lambda s: datetime.strptime(s, "%Y%m%d")

# time series (to pick the automatic pairs and to compute the misfit)
tsf = sorted(glob.glob(os.path.join(ts_dir, "2*_2*.tif")))
tsd = {}
for f in tsf:
    a, b = re.findall(r"(\d{8})", os.path.basename(f))[:2]; tsd[a] = None; tsd[b] = f   # first date = zero
dates = sorted(tsd)

pairs = pairs_s.split() if mode == "pairs" else []
out_root = dol
if mode == "sequence":                                            # consecutive dates of the stack inside IFG_SEQUENCE
    s1, s2 = (x.replace("-", "") for x in seq.split(":"))
    sd = [d for d in dates if s1 <= d <= s2]
    pairs = [f"{a}_{b}" for a, b in zip(sd[:-1], sd[1:])]
    if not pairs: sys.exit(f"ERROR: fewer than 2 dates of the stack in {seq}")
    out_root = os.path.join(dol, f"ifg_sequence_{sd[0]}_{sd[-1]}{suffix}")
    print(f"sequence {seq}: {len(sd)} dates -> {len(pairs)} consecutive pairs: {' '.join(pairs)}")
elif not pairs:                                                     # automatic: across the gaps between periods
    per = []
    for p in periods_s.split():
        n_, a, b = p.split(":"); per.append((n_, a.replace("-", ""), b.replace("-", "")))
    per.sort(key=lambda x: x[1])
    for (n1, a1, b1), (n2, a2, b2) in zip(per[:-1], per[1:]):
        last = [d for d in dates if a1 <= d <= b1]; first = [d for d in dates if a2 <= d <= b2]
        if last and first:
            pairs.append(f"{last[-1]}_{first[0]}"); print(f"automatic pair between {n1} and {n2}: {pairs[-1]}")
if not pairs: sys.exit("ERROR: no pair to export (set IFG_EXPORT_PAIRS)")

# geometry: grid, land mask, AOI, summit, reference
g0 = gdal.Open(sorted(glob.glob(os.path.join(dol, "unwrapped", "*.unw.tif")))[0])
gt, prj, ny, nx = g0.GetGeoTransform(), g0.GetProjection(), g0.RasterYSize, g0.RasterXSize
land = gdal.Warp("", mask_p, format="MEM", dstSRS=prj, width=nx, height=ny, resampleAlg="average",
                 outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray() > 0.5
utm = osr.SpatialReference(); utm.SetFromUserInput(prj); ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
tr, inv = osr.CoordinateTransformation(ll, utm), osr.CoordinateTransformation(utm, ll)
wrap = lambda x: (x + 540) % 360 - 180
poly = np.array([tr.TransformPoint(wrap(x), y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
sx, sy = tr.TransformPoint(wrap(float(slon)), float(slat))[:2]
XX, YY = np.meshgrid(gt[0] + (np.arange(nx) + 0.5) * gt[1], gt[3] + (np.arange(ny) + 0.5) * gt[5])
inside = _Path(poly).contains_points(np.c_[XX.ravel(), YY.ravel()]).reshape((ny, nx))
rlon, rlat = inv.TransformPoint(float(XX[rr, rc]), float(YY[rr, rc]))[:2]
marks = [("summit", wrap(float(slon)), float(slat)), ("reference", rlon, rlat)]
r0, r1, c0, c1 = max(rr - 1, 0), rr + 2, max(rc - 1, 0), rc + 2
km = lambda v: v / 1e3
ext = [km(gt[0]), km(gt[0] + gt[1] * nx), km(gt[3] + gt[5] * ny), km(gt[3])]
zx = (km(poly[:, 0].min()) - zoom, km(poly[:, 0].max()) + zoom); zy = (km(poly[:, 1].min()) - zoom, km(poly[:, 1].max()) + zoom)

def read(f, cplx=False):
    d = gdal.Open(f); a = d.ReadAsArray(); nod = d.GetRasterBand(1).GetNoDataValue()
    a = a.astype("c8" if cplx else "f8")
    if nod is not None and not (isinstance(nod, float) and np.isnan(nod)): a[a == nod] = np.nan
    return a

def ts_mm(d):                                                     # time-series displacement (mm), re-referenced
    if tsd.get(d) is None: return np.zeros((ny, nx))
    a = read(tsd[d]); return (a - np.nanmean(a[r0:r1, c0:c1])) * 1000

def coh_from_phase(z, h=5):                                       # |mean(exp(i*phase))| in a (2h+1)^2 window
    e = np.exp(1j * np.angle(np.nan_to_num(z))) * np.isfinite(z)
    s = np.cumsum(np.cumsum(np.pad(e, ((h + 1, h), (h + 1, h))), 0), 1)
    n = np.cumsum(np.cumsum(np.pad(np.isfinite(z).astype(float), ((h + 1, h), (h + 1, h))), 0), 1)
    box = lambda c: c[2*h+1:, 2*h+1:] - c[:-2*h-1, 2*h+1:] - c[2*h+1:, :-2*h-1] + c[:-2*h-1, :-2*h-1]
    return np.abs(box(s)) / np.maximum(box(n), 1)

def save_tif(path, arr, dtype=gdal.GDT_Float32, nod=np.nan):
    o = gdal.GetDriverByName("GTiff").Create(path, nx, ny, 1, dtype, ["COMPRESS=DEFLATE", "TILED=YES"])
    o.SetGeoTransform(gt); o.SetProjection(prj); b = o.GetRasterBand(1); b.SetNoDataValue(nod)
    b.WriteArray(arr); o = None

def draw(ax, arr, cmap, vmin, vmax, zoomed):
    im = ax.imshow(arr, cmap=cmap, vmin=vmin, vmax=vmax, extent=ext, interpolation="nearest")
    ax.plot(km(poly[:, 0]), km(poly[:, 1]), color="#2a9d8f", lw=1.1)
    ax.plot(km(sx), km(sy), "^", ms=9, mfc="none", mec="k", mew=1.5)
    ax.plot(km(XX[rr, rc]), km(YY[rr, rc]), "s", ms=8, mfc="#ffd23f", mec="k")
    if zoomed: ax.set_xlim(*zx); ax.set_ylim(*zy)
    ax.set_facecolor("#e6eaef"); ax.set_xlabel("Easting (km)"); ax.set_ylabel("Northing (km)")
    return im

def stats(a, m):
    v = a[m & np.isfinite(a)]
    return f"median {np.median(v):8.2f} | 2% {np.percentile(v, 2):8.2f} | 98% {np.percentile(v, 98):8.2f}" if v.size else "no valid pixels"

# pixel window of the AOI zoom (for the sequence overview)
zc0 = max(int((zx[0] * 1e3 - gt[0]) / gt[1]), 0); zc1 = min(int((zx[1] * 1e3 - gt[0]) / gt[1]) + 1, nx)
zr0 = max(int((zy[1] * 1e3 - gt[3]) / gt[5]), 0); zr1 = min(int((zy[0] * 1e3 - gt[3]) / gt[5]) + 1, ny)
ext_z = [km(gt[0] + zc0 * gt[1]), km(gt[0] + zc1 * gt[1]), km(gt[3] + zr1 * gt[5]), km(gt[3] + zr0 * gt[5])]
seq_rows, seq_d0 = [], pairs[0].split("_")[0]

for pair in pairs:
    d1, d2 = pair.split("_")
    f_int = os.path.join(dol, "interferograms", f"{pair}.int.tif")
    f_unw = os.path.join(dol, "unwrapped", f"{pair}.unw.tif")
    f_unz = os.path.join(dol, "unwrapped", f"{pair}.unw.zeroed.tif")
    f_cc = os.path.join(dol, "unwrapped", f"{pair}.unw.conncomp.tif")
    f_cor = sorted(glob.glob(os.path.join(dol, "interferograms", f"{pair}*.cor.tif")))
    if not (os.path.exists(f_int) and os.path.exists(f_unw)):
        near = sorted({os.path.basename(f)[:17] for f in glob.glob(os.path.join(dol, "unwrapped", "*.unw.tif"))
                       if d1 in os.path.basename(f) or d2 in os.path.basename(f)})
        print(f"\nWARNING: {pair} is not in the dolphin network - skipped. Pairs with these dates: {' '.join(near) or 'none'}")
        continue
    out = os.path.join(out_root, f"ifg_{pair}{suffix}"); os.makedirs(out, exist_ok=True)
    dt = (day(d2) - day(d1)).days
    when = f"{day(d1):%Y-%m-%d} to {day(d2):%Y-%m-%d} ({dt} days)"
    info = [f"{site} - interferogram {pair}: {when}", f"folder: {out}", ""]

    # layers
    z = read(f_int, cplx=True); z[~land] = np.nan
    wph = np.angle(z).astype("f8"); wph[~np.isfinite(z)] = np.nan
    if f_cor:
        coh = read(f_cor[0]); src_coh = os.path.basename(f_cor[0])
    else:
        coh = coh_from_phase(z); src_coh = "not written by dolphin -> |mean exp(i*phase)| in an 11x11 window"
    coh[~land] = np.nan
    unw = read(f_unz if os.path.exists(f_unz) else f_unw)             # zeroed file: masked pixels = nodata
    cc = read(f_cc) if os.path.exists(f_cc) else np.ones((ny, nx))
    ok = land & np.isfinite(unw) & np.isfinite(cc) & (cc > 0)
    unw[~ok] = np.nan
    if deramp != "no":                                               # same ramp model and fit pixels as the time series
        use = gdal.Open(os.path.join(ts_dir, "deramp_mask.tif")).ReadAsArray() > 0
        ramp, coef, npx = ramp_fit(unw, use, XX, YY, deramp); unw -= ramp
    unw -= np.nanmean(unw[r0:r1, c0:c1])                             # re-reference to the 3x3 reference pixels
    cc_out = np.where(land & np.isfinite(cc), cc, 0)

    # LOS sign: compare with the time series of the same interval (dolphin: displacement = -wavelength/4pi * phase)
    dts = ts_mm(d2) - ts_mm(d1)
    m = ok & np.isfinite(dts) & (np.abs(dts) > 0)
    k = float(np.nansum(unw[m] * dts[m]) / np.nansum(unw[m] ** 2)) if m.sum() > 100 else -R2MM
    sign = -1.0 if k < 0 else 1.0
    disp = sign * R2MM * unw
    mis = disp - dts; mis[~ok] = np.nan
    info += [f"wrapped phase    : {os.path.basename(f_int)}",
             f"unwrapped phase  : {os.path.basename(f_unz if os.path.exists(f_unz) else f_unw)}",
             f"conncomp         : {os.path.basename(f_cc) if os.path.exists(f_cc) else 'not found (all pixels = 1)'}",
             f"coherence        : {src_coh}",
             f"time series      : {'yes' if d1 in tsd and d2 in tsd else 'one date missing -> misfit not meaningful'}",
             f"reference        : 3x3 pixels at row {rr} col {rc} (lon {rlon:.4f}, lat {rlat:.4f})",
             f"ramp             : {'not removed' if deramp == 'no' else deramp + ' ramp removed (fit pixels: ' + os.path.join(os.path.basename(ts_dir), 'deramp_mask.tif') + ')'}",
             f"wavelength {WL} m -> 1 rad = {R2MM:.3f} mm LOS, one fringe (2pi) = {2*np.pi*R2MM:.2f} mm",
             f"LOS sign from the time series: regression slope {k:.3f} mm/rad -> displacement = {sign:+.0f} x {R2MM:.3f} x phase",
             "positive displacement = toward the satellite", ""]

    unz = float(np.nanpercentile(np.abs(unw[ok & inside]), 98)) if (ok & inside).any() else np.pi
    dlim = unz * R2MM
    mlim = float(np.nanpercentile(np.abs(mis[ok & inside]), 98)) if (ok & inside).any() else 5
    ncc = int(np.nanmax(cc_out)) if np.isfinite(cc_out).any() else 1
    layers = [  # key, array, cmap, vmin, vmax, label, tif dtype/nodata, AOI stats?
        ("wrapped_phase_rad", wph, "twilight_shifted", -np.pi, np.pi, "wrapped phase (rad)"),
        ("unwrapped_phase_rad", unw, "RdBu_r", -unz, unz, "unwrapped phase (rad), re-referenced"),
        ("los_displacement_mm", disp, "RdBu_r", -dlim, dlim, "LOS displacement (mm), + toward satellite"),
        ("coherence", coh, "gray", 0, 1, "interferometric coherence"),
        ("conncomp", cc_out, "tab20", 0.5, 20.5, "connected component (0 = not unwrapped)"),
        ("ts_misfit_mm", mis, "RdBu_r", -mlim, mlim, "misfit: interferogram - time series (mm)"),
    ]
    info.append(f"{'layer':>22s}   AOI statistics")
    for key, arr, cmap, vmin, vmax, label in layers:
        base = os.path.join(out, f"{pair}_{key}")
        if key == "conncomp":
            save_tif(base + ".tif", cc_out.astype("u2"), gdal.GDT_UInt16, 0)
            show = np.where(cc_out > 0, (cc_out - 1) % 20 + 1, np.nan)    # 0 transparent, 20 colours repeat
        else:
            save_tif(base + ".tif", arr.astype("f4")); show = arr
        fig, axs = plt.subplots(1, 2, figsize=(17, 7.5), constrained_layout=True)
        for ax, zz in zip(axs, (False, True)): im = draw(ax, show, cmap, vmin, vmax, zz)
        axs[0].set_title("whole burst"); axs[1].set_title(f"AOI + {zoom:g} km")
        fig.colorbar(im, ax=axs, shrink=0.8, label=label)
        fig.suptitle(f"{site} - {pair}: {when} - {label}", fontsize=12)
        fig.savefig(base + ".png", dpi=120); plt.close(fig)
        if write_kmz:
            write_kmz(base + ".kmz", show, gt, prj, f"{site} {pair} {label}: {when}", label, cmap, vmin, vmax,
                      "dolphin interferogram (phase linked), land only; reference = yellow square in PNG", marks)
        if key == "conncomp":
            info.append(f"{key:>22s}   {ncc} components; unwrapped pixels in AOI: {(ok & inside).sum() / max((land & inside).sum(), 1) * 100:.1f} %")
        else:
            info.append(f"{key:>22s}   {stats(arr, land & inside)}")
    big = np.abs(mis) > np.pi * R2MM                                   # misfit larger than half a fringe
    info += ["", f"pixels in AOI with |misfit| > half a fringe ({np.pi*R2MM:.1f} mm): "
             f"{big[ok & inside].sum():,} of {(ok & inside).sum():,} ({big[ok & inside].mean() * 100 if (ok & inside).any() else 0:.2f} %)",
             "  (large misfit = this interferogram disagrees with the network, e.g. an unwrapping error)"]

    # overview: all layers, AOI zoom
    fig, axs = plt.subplots(2, 3, figsize=(20, 12.5), constrained_layout=True)
    for ax, (key, arr, cmap, vmin, vmax, label) in zip(axs.ravel(), layers):
        show = np.where(cc_out > 0, (cc_out - 1) % 20 + 1, np.nan) if key == "conncomp" else arr
        im = draw(ax, show, cmap, vmin, vmax, True); fig.colorbar(im, ax=ax, shrink=0.8, label=label); ax.set_title(key)
    fig.suptitle(f"{site} - interferogram {pair}: {when} (AOI + {zoom:g} km; ▲ summit, ■ reference)", fontsize=13)
    fig.savefig(os.path.join(out, f"{pair}_overview.png"), dpi=110); plt.close(fig)

    with open(os.path.join(out, f"{pair}_info.txt"), "w") as fo: fo.write("\n".join(info) + "\n")
    if mode == "sequence":
        cz = lambda a: a[zr0:zr1, zc0:zc1].astype("f4")
        seq_rows.append(dict(pair=pair, when=when, dt=dt, wph=cz(wph), disp=cz(disp), coh=cz(coh),
                             cum=cz(np.where(ok, ts_mm(d2) - ts_mm(seq_d0), np.nan)),
                             coh_med=float(np.nanmedian(coh[land & inside])),
                             unw_pct=(ok & inside).sum() / max((land & inside).sum(), 1) * 100,
                             big_pct=big[ok & inside].mean() * 100 if (ok & inside).any() else 0.0))
        print(f"  {pair} ({dt:2d} days): saved in {out}")
    else:
        print("\n" + "\n".join(info))
        print(f"\nsaved in {out}: 6 layers x (tif, png{', kmz' if write_kmz else ''}) + {pair}_overview.png + {pair}_info.txt")

if mode == "sequence" and seq_rows:
    # one figure: a row per pair - wrapped phase, LOS displacement, coherence, cumulative since the first date
    n = len(seq_rows)
    dl = max(float(np.nanpercentile(np.abs(np.concatenate([r["disp"][np.isfinite(r["disp"])] for r in seq_rows])), 98)), 1)
    cl = max(float(np.nanpercentile(np.abs(np.concatenate([r["cum"][np.isfinite(r["cum"])] for r in seq_rows])), 98)), 1)
    cols = [("wph", "twilight_shifted", -np.pi, np.pi, "wrapped phase (rad)"),
            ("disp", "RdBu_r", -dl, dl, "LOS displacement of the pair (mm, own scale per row)"),
            ("coh", "gray", 0, 1, "coherence"),
            ("cum", "RdBu_r", -cl, cl, f"cumulative since {day(seq_d0):%Y-%m-%d} (mm, time series)")]
    fig, axs = plt.subplots(n, 4, figsize=(19, 4.3 * n + 1.2), squeeze=False, constrained_layout=True)
    for i, r in enumerate(seq_rows):
        for j, (k, cmap, vmin, vmax, label) in enumerate(cols):
            ax = axs[i, j]
            if k == "disp":                                      # own scale per pair: small later pairs stay visible
                v_ = r[k][np.isfinite(r[k])]; lim = max(float(np.percentile(np.abs(v_), 98)) if v_.size else 1, 1)
                vmin, vmax = -lim, lim
            im = ax.imshow(r[k], cmap=cmap, vmin=vmin, vmax=vmax, extent=ext_z, interpolation="nearest")
            if k == "disp": fig.colorbar(im, ax=ax, shrink=0.75, pad=0.01).ax.tick_params(labelsize=7)
            ax.plot(km(poly[:, 0]), km(poly[:, 1]), color="#2a9d8f", lw=1)
            ax.plot(km(sx), km(sy), "^", ms=8, mfc="none", mec="k", mew=1.4)
            ax.plot(km(XX[rr, rc]), km(YY[rr, rc]), "s", ms=7, mfc="#ffd23f", mec="k")
            ax.set_xlim(*zx); ax.set_ylim(*zy); ax.set_facecolor("#e6eaef"); ax.tick_params(labelsize=7)
            if j == 0: ax.set_ylabel(f"{r['pair']}\n{r['dt']} days | coh {r['coh_med']:.2f}", fontsize=10)
            if i == 0: ax.set_title(label, fontsize=10)
            if i == n - 1 and k != "disp":
                fig.colorbar(im, ax=axs[:, j], orientation="horizontal", shrink=0.8, pad=0.01, label=label)
    fig.suptitle(f"{site} - consecutive interferograms {day(seq_d0):%Y-%m-%d} -> {day(seq_rows[-1]['pair'][9:]):%Y-%m-%d} "
                 f"(AOI + {zoom:g} km; ▲ summit, ■ reference; same scale in each column except pair displacement)", fontsize=13)
    png = os.path.join(out_root, f"sequence_overview_{seq_d0}_{seq_rows[-1]['pair'][9:]}.png")
    fig.savefig(png, dpi=100); plt.close(fig)
    lines = [f"{site} - consecutive interferograms, folder {out_root}", "",
             f"{'pair':>17s} {'days':>5s} {'coh (AOI median)':>17s} {'unwrapped % AOI':>16s} {'|misfit|>half fringe %':>23s}"]
    lines += [f"{r['pair']:>17s} {r['dt']:5d} {r['coh_med']:17.2f} {r['unw_pct']:16.1f} {r['big_pct']:23.2f}" for r in seq_rows]
    with open(os.path.join(out_root, "sequence_summary.txt"), "w") as fo: fo.write("\n".join(lines) + "\n")
    print("\n" + "\n".join(lines[2:]))
    print(f"\nsaved: {png}\n       {os.path.join(out_root, 'sequence_summary.txt')}\n       one folder per pair: 6 layers x (tif, png" + (", kmz" if write_kmz else "") + ") + overview + info")
PY
echo; echo "===== STEP 12 SUMMARY ====="
[ "$MODE" = sequence ] && echo "output: $DOL/ifg_sequence_<first>_<last>/" || echo "output: $DOL/ifg_<pair>/"
}

main 2>&1 | tee -a "$W/logs/step12_export_ifg.log"
exit "${PIPESTATUS[0]}"
