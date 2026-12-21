"""
deramp.py - remove a linear or quadratic ramp (orbit / long-wavelength error) from every date of the
dolphin time series, like MintPy's remove_ramp.py. Called by steps 10-13 when DERAMP is linear or quadratic.

The ramp of each date is fitted on reliable land pixels outside the deforming area:
  land mask, temporal coherence >= DERAMP_TCOH_MIN, outside AOI + DERAMP_EXCLUDE_KM.
After the ramp is removed, each date is re-referenced to the 3x3 reference pixels again.

Inputs : <dolphin>/timeseries/<ref>_<date>.tif (metres)
Outputs: <dolphin>/timeseries_deramped/
           <ref>_<date>.tif         time series without ramp (metres; NaN = no data)
           velocity.tif             straight-line LOS velocity of the deramped series (m/yr)
           velocity_<first>_<last>_mm_yr_quicklook.png (+ .kmz with MAKE_KMZ=yes)
           deramp_mask.tif          pixels used for the fit (1 = used)
           deramp_check.png         last date before / ramp / after, and ramp size per date
           ramps.csv                ramp size and coefficients per date
"""
import csv, glob, os, re, sys, warnings
from datetime import datetime
import numpy as np
from osgeo import gdal, osr
from shapely import wkt as _wkt
from matplotlib.path import Path as _Path
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
warnings.filterwarnings("ignore", category=RuntimeWarning); gdal.UseExceptions()
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from s1tools import ramp_fit

(dol, mask_p, aoi_wkt, kind, tmin, excl_km, ref, vel_tmin, kmz_dir, site, slon, slat, zoom) = sys.argv[1:14]
tmin, excl_km, vel_tmin, slon, slat, zoom = map(float, (tmin, excl_km, vel_tmin, slon, slat, zoom))
rr, rc = map(int, ref.split())
if kind not in ("linear", "quadratic"): sys.exit(f"ERROR: DERAMP must be no, linear or quadratic (now '{kind}')")
src, out = os.path.join(dol, "timeseries"), os.path.join(dol, "timeseries_deramped")
files = sorted(glob.glob(os.path.join(src, "2*_2*.tif")))
if not files: sys.exit(f"ERROR: no time series in {src}")
os.makedirs(out, exist_ok=True)
for f in glob.glob(os.path.join(out, "2*_2*.tif")): os.remove(f)          # no leftovers of an older run

ds = gdal.Open(files[0]); gt, prj, ny, nx = ds.GetGeoTransform(), ds.GetProjection(), ds.RasterYSize, ds.RasterXSize
nod = ds.GetRasterBand(1).GetNoDataValue(); ds = None
tc = gdal.Open(sorted(glob.glob(os.path.join(dol, "interferograms", "temporal_coherence*.tif")))[0]).ReadAsArray().astype("f4")
land = gdal.Warp("", mask_p, format="MEM", dstSRS=prj, width=nx, height=ny, resampleAlg="average",
                 outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray() > 0.5
XX, YY = np.meshgrid(gt[0] + (np.arange(nx) + 0.5) * gt[1], gt[3] + (np.arange(ny) + 0.5) * gt[5])
utm = osr.SpatialReference(); utm.SetFromUserInput(prj); ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
tr = osr.CoordinateTransformation(ll, utm); wrap = lambda x: (x + 540) % 360 - 180
from shapely.geometry import Polygon
poly = Polygon([tr.TransformPoint(wrap(x), y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
excl = _Path(np.array(poly.buffer(excl_km * 1000).exterior.coords)).contains_points(
    np.c_[XX.ravel(), YY.ravel()]).reshape((ny, nx))
use = land & (tc >= tmin) & ~excl
r0, r1, c0, c1 = max(rr - 1, 0), rr + 2, max(rc - 1, 0), rc + 2
print(f"  ramp: {kind} | fit pixels: land, temporal coherence >= {tmin:g}, outside AOI + {excl_km:g} km: "
      f"{use.sum():,} of {land.sum():,} land pixels")
if use.sum() < 1000:
    sys.exit("ERROR: fewer than 1000 pixels for the ramp fit - lower DERAMP_TCOH_MIN or DERAMP_EXCLUDE_KM")

def save(path, arr, dtype=gdal.GDT_Float32, nodata=np.nan):
    o = gdal.GetDriverByName("GTiff").Create(path, nx, ny, 1, dtype, ["COMPRESS=DEFLATE", "TILED=YES"])
    o.SetGeoTransform(gt); o.SetProjection(prj); b = o.GetRasterBand(1); b.SetNoDataValue(nodata); b.WriteArray(arr); o = None
save(os.path.join(out, "deramp_mask.tif"), use.astype("u1"), gdal.GDT_Byte, 0)

d0 = datetime.strptime(re.findall(r"(\d{8})", os.path.basename(files[0]))[0], "%Y%m%d")
t, rows = [0.0], []
n = np.ones((ny, nx)); St = np.zeros((ny, nx)); Stt = np.zeros((ny, nx)); Sy = np.zeros((ny, nx)); Sty = np.zeros((ny, nx))
last = None
for f in files:
    d = datetime.strptime(re.findall(r"(\d{8})", os.path.basename(f))[1], "%Y%m%d")
    a = gdal.Open(f).ReadAsArray().astype("f8")
    if nod is not None and not np.isnan(nod): a[a == nod] = np.nan
    a[rr, rc] = 0.0 if not np.isfinite(a[rr, rc]) else a[rr, rc]       # dolphin: reference pixel = 0 = nodata
    ramp, coef, npx = ramp_fit(a, use, XX, YY, kind)
    b = a - ramp
    b -= np.nanmean(b[r0:r1, c0:c1])                                    # reference back to exactly zero
    save(os.path.join(out, os.path.basename(f)), b.astype("f4"))
    rm = ramp - np.nanmean(ramp[r0:r1, c0:c1])
    rms = float(np.sqrt(np.nanmean(rm[land] ** 2))) * 1000
    rows.append({"date": f"{d:%Y-%m-%d}", "fit_pixels": npx, "ramp_rms_mm": round(rms, 2),
                 "ramp_range_mm": round(float(np.nanmax(rm[land]) - np.nanmin(rm[land])) * 1000, 2),
                 "coefficients_m": " ".join(f"{c:.4g}" for c in coef) if coef is not None else "fit failed"})
    ti = (d - d0).days / 365.25; t.append(ti); ok = np.isfinite(b); y0 = np.where(ok, b, 0)
    n += ok; St += ok * ti; Stt += ok * ti * ti; Sy += y0; Sty += y0 * ti
    last = (d, a, rm, b)
with open(os.path.join(out, "ramps.csv"), "w", newline="") as fh:
    w = csv.DictWriter(fh, fieldnames=list(rows[0].keys())); w.writeheader(); w.writerows(rows)
Sxx = Stt - St ** 2 / n; Sxy = Sty - St * Sy / n
vel = np.where((n >= 3) & (Sxx > 0), Sxy / np.where(Sxx > 0, Sxx, 1), np.nan)
save(os.path.join(out, "velocity.tif"), vel.astype("f4"))
rmsv = [r["ramp_rms_mm"] for r in rows]
print(f"  {len(files) + 1} dates | ramp RMS on land: median {np.median(rmsv):.1f} mm, max {np.max(rmsv):.1f} mm "
      f"({rows[int(np.argmax(rmsv))]['date']})")

# ---- figures ----
km = lambda v: v / 1e3
ext = [km(gt[0]), km(gt[0] + gt[1] * nx), km(gt[3] + gt[5] * ny), km(gt[3])]
P = np.array(poly.exterior.coords); PB = np.array(poly.buffer(excl_km * 1000).exterior.coords)
d, a, rm, b = last
good = land & (tc >= vel_tmin)
fig = plt.figure(figsize=(18, 10), constrained_layout=True); gs = fig.add_gridspec(2, 3, height_ratios=[3, 1])
lim = float(np.nanpercentile(np.abs(np.where(good, a, np.nan) * 1000), 98)) or 1
for k, (arr, ttl) in enumerate([(a, "before"), (rm, f"{kind} ramp"), (b, "after")]):
    ax = fig.add_subplot(gs[0, k])
    im = ax.imshow(np.where(land, arr * 1000, np.nan), cmap="RdBu_r", vmin=-lim, vmax=lim, extent=ext, interpolation="nearest")
    ax.plot(km(P[:, 0]), km(P[:, 1]), color="#2a9d8f", lw=1); ax.plot(km(PB[:, 0]), km(PB[:, 1]), "k--", lw=0.8)
    ax.set_title(f"{d:%Y-%m-%d}: {ttl}", fontsize=11); ax.set_facecolor("#e6eaef"); ax.set_xlabel("Easting (km)")
fig.colorbar(im, ax=fig.axes, shrink=0.6, label="LOS displacement since first date (mm)")
ax = fig.add_subplot(gs[1, :])
ax.plot([datetime.strptime(r["date"], "%Y-%m-%d") for r in rows], rmsv, "-o", ms=3, color="#5b4a9e")
ax.set_ylabel("ramp RMS on land (mm)"); ax.grid(alpha=0.3)
fig.suptitle(f"{site} - ramp removal ({kind}); fit outside the dashed line (AOI + {excl_km:g} km), "
             f"temporal coherence ≥ {tmin:g}", fontsize=12)
fig.savefig(os.path.join(out, "deramp_check.png"), dpi=110); plt.close(fig)

dl = re.findall(r"(\d{8})", os.path.basename(files[-1]))[1]; ptag = f"{d0:%Y%m%d}_{dl}"
v = vel * 1000; m = good & np.isfinite(v); lim = float(np.nanpercentile(np.abs(v[m]), 98)) if m.any() else 10
sx, sy = tr.TransformPoint(wrap(slon), slat)[:2]
fig, ax = plt.subplots(figsize=(11, 10), constrained_layout=True)
im = ax.imshow(np.where(good, v, np.nan), cmap="RdBu_r", vmin=-lim, vmax=lim, extent=ext, interpolation="nearest")
ax.plot(km(P[:, 0]), km(P[:, 1]), color="#2a9d8f", lw=1.2); ax.plot(km(sx), km(sy), "^", ms=10, mfc="none", mec="k", mew=1.6)
ax.plot(km(XX[rr, rc]), km(YY[rr, rc]), "s", ms=9, mfc="#ffd23f", mec="k", label="reference")
ax.set_xlim(km(P[:, 0].min()) - zoom, km(P[:, 0].max()) + zoom); ax.set_ylim(km(P[:, 1].min()) - zoom, km(P[:, 1].max()) + zoom)
ax.set_facecolor("#e6eaef"); ax.legend(loc="upper right"); ax.set_xlabel("Easting (km)"); ax.set_ylabel("Northing (km)")
fig.colorbar(im, ax=ax, shrink=0.8, label="LOS velocity (mm/yr), positive = toward the satellite")
ax.set_title(f"{site}: LOS velocity {d0:%Y-%m-%d} to {datetime.strptime(dl, '%Y%m%d'):%Y-%m-%d}, {kind} ramp removed\n"
             f"(land, temporal coherence ≥ {vel_tmin:g}; straight line through all dates)", fontsize=10)
png = os.path.join(out, f"velocity_{ptag}_mm_yr_quicklook.png"); fig.savefig(png, dpi=130); plt.close(fig)
print(f"  saved: {out}/ (time series, velocity.tif, {os.path.basename(png)}, deramp_check.png, ramps.csv)")
if kmz_dir:
    sys.path.insert(0, kmz_dir); from kmz_tools import write_kmz
    inv = osr.CoordinateTransformation(utm, ll); rlon, rlat = inv.TransformPoint(float(XX[rr, rc]), float(YY[rr, rc]))[:2]
    k = write_kmz(os.path.join(out, f"velocity_{ptag}_mm_yr.kmz"), np.where(good, v, np.nan), gt, prj,
                  f"{site} LOS velocity {d0:%Y-%m-%d} to {dl}, {kind} ramp removed", "LOS velocity (mm/yr)", "RdBu_r", -lim, lim,
                  f"positive = toward the satellite; {kind} ramp removed; land, temporal coherence >= {vel_tmin:g}",
                  [("summit", wrap(slon), slat), ("reference", rlon, rlat)])
    print("  saved:", os.path.basename(k))
