#!/bin/bash
# =====================================================================
#  STEP 13 - dolphin results -> MintPy folder (HDF5 files in MintPy format)
#    timeseries.h5 (+ timeseries_ramp.h5 with DERAMP), temporalCoherence.h5, maskTempCoh.h5, velocity*.h5, avgSpatialCoh.h5,
#    inputs/geometryGeo.h5 (height, incidence, azimuth, slant range, water mask from the orbit + DEM),
#    inputs/ifgramStack.h5 (all unwrapped interferograms, coherence, connected components)
#  Afterwards every MintPy tool works on it (tsview.py, view.py, plot_network.py, timeseries2velocity.py ...)
#  Grid: MINTPY_CRS=latlon (WGS84, all MintPy tools) or utm (exact dolphin pixels).
#  Read-only on the dolphin outputs. Run inside the project folder:   bash <package>/step13_export_mintpy.sh
#  Only the per-period time series (fast, from the existing timeseries.h5):   bash <package>/step13_export_mintpy.sh --periods
#  Needs step 10. Details: step13_guide.txt
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags --periods
cd "$W" || exit 1
OUT="$DOL/mintpy_${MINTPY_AREA}_${MINTPY_CRS}"
mkdir -p logs
ONLY_PERIODS=no; has_flag --periods && ONLY_PERIODS=yes   # --periods: only rebuild timeseries_<period>.h5

main() {
header 13
need_keys ENV_MINTPY MINTPY_CRS MINTPY_AREA MINTPY_AOI_BUFFER_KM MINTPY_IFGRAM VEL_TCOH_MIN || return 1
[[ $MINTPY_AREA =~ ^(aoi|burst)$ ]] || { echo "ERROR: MINTPY_AREA must be aoi or burst"; return 1; }
[[ $MINTPY_CRS =~ ^(latlon|utm)$ ]] || { echo "ERROR: MINTPY_CRS must be latlon or utm"; return 1; }
need_yesno MINTPY_IFGRAM || return 1
ls "$DOL"/timeseries/2*_2*.tif >/dev/null 2>&1 || { echo "ERROR: no time series in $DOL/timeseries - run step 10 first"; return 1; }
for f in "$MASK" "$DEM"; do [ -f "$f" ] || { echo "ERROR: $f not found"; return 1; }; done
CSLC=$(ls "$CSLC_DIR/$CID"/2*/*.h5 2>/dev/null | head -1)
[ -n "$CSLC" ] || { echo "ERROR: no CSLC in $CSLC_DIR/$CID (its orbit is needed for the geometry)"; return 1; }
resolve_ref || return 1
activate_env "$ENV_MINTPY" || return 1
ensure_deramp || return 1
TSF=timeseries.h5; VSUF=""
[ "$DERAMP" = no ] || { TSF=timeseries_ramp.h5; VSUF="_ramp"; }       # velocities and periods from the deramped series
EXD=""; [ -z "$VEL_EXCLUDE_DATES" ] || EXD="--ex ${VEL_EXCLUDE_DATES//-/}"
python -c "import mintpy, h5py; from osgeo import gdal" 2>/dev/null || { echo "ERROR: env '$ENV_MINTPY' needs mintpy, h5py and gdal"; return 1; }
MV=$(python -c "import mintpy; print(mintpy.__version__)")
python - "$MV" <<'PY' || { echo "ERROR: MintPy >= 1.5 is needed (UTM support); env '$ENV_MINTPY' has $MV"; return 1; }
import sys, re; v = tuple(int(x) for x in re.findall(r"\d+", sys.argv[1])[:2]); sys.exit(0 if v >= (1, 5) else 1)
PY
echo "env: $ENV_MINTPY | MintPy $MV | output: $OUT"
mkdir -p "$OUT/inputs"

if [ "$ONLY_PERIODS" = yes ]; then
  [ -f "$OUT/$TSF" ] || { echo "ERROR: $OUT/$TSF not found - run step 13 without --periods first"; return 1; }
  echo "  --periods: only the per-period time series are rebuilt"
else
echo; echo "---------- 13A. HDF5 files ----------"
python -u - "$DOL" "$OUT" "$MASK" "$DEM" "$CSLC" "$AOI" "$MINTPY_AREA" "$MINTPY_AOI_BUFFER_KM" "$MINTPY_IFGRAM" \
    "$REF_RC" "$SITE" "$MINTPY_CRS" "$TS_DIR" "$DERAMP" <<'PY' || { echo "ERROR in 13A"; return 1; }
import glob, os, re, sys, warnings
from datetime import datetime, timedelta
import numpy as np, h5py
from osgeo import gdal, osr
from shapely import wkt as _wkt
from mintpy.utils import writefile
warnings.filterwarnings("ignore", category=RuntimeWarning); gdal.UseExceptions()
dol, out, mask_p, dem_p, cslc_p, aoi_wkt, area, buf_km, do_ifg, ref, site, crs, ts_dir, deramp = sys.argv[1:15]
rr0, rc0 = map(int, ref.split()); buf = float(buf_km) * 1e3
WL = 0.05546576                                                   # Sentinel-1 C-band wavelength (m)

# ---- grid and crop ----
tsf = sorted(glob.glob(os.path.join(dol, "timeseries", "2*_2*.tif")))
g0 = gdal.Open(tsf[0]); gt, prj, NY, NX = g0.GetGeoTransform(), g0.GetProjection(), g0.RasterYSize, g0.RasterXSize
utm = osr.SpatialReference(); utm.SetFromUserInput(prj); ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
to_utm, to_ll = osr.CoordinateTransformation(ll, utm), osr.CoordinateTransformation(utm, ll)
wrap = lambda x: (x + 540) % 360 - 180
epsg = utm.GetAuthorityCode(None) or ""
if area == "aoi":
    p = np.array([to_utm.TransformPoint(wrap(x), y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
    c0 = int(np.floor((p[:, 0].min() - buf - gt[0]) / gt[1])); c1 = int(np.ceil((p[:, 0].max() + buf - gt[0]) / gt[1]))
    r0 = int(np.floor((p[:, 1].max() + buf - gt[3]) / gt[5])); r1 = int(np.ceil((p[:, 1].min() - buf - gt[3]) / gt[5]))
    r0, c0, r1, c1 = max(r0, 0), max(c0, 0), min(r1, NY), min(c1, NX)
    if not (r0 <= rr0 < r1 and c0 <= rc0 < c1):
        r0, c0, r1, c1 = min(r0, rr0 - 10), min(c0, rc0 - 10), max(r1, rr0 + 11), max(c1, rc0 + 11)
        r0, c0, r1, c1 = max(r0, 0), max(c0, 0), min(r1, NY), min(c1, NX); print("  crop enlarged to include the reference point")
else:
    r0, c0, r1, c1 = 0, 0, NY, NX
# target grid: utm = the dolphin grid itself (exact copy) | latlon = WGS84 lon/lat grid of the same pixel size
px = abs(gt[1])
NB = (gt[0] + c0 * gt[1], gt[3] + r1 * gt[5], gt[0] + c1 * gt[1], gt[3] + r0 * gt[5])     # xmin, ymin, xmax, ymax
rx, ry = gt[0] + (rc0 + 0.5) * gt[1], gt[3] + (rr0 + 0.5) * gt[5]                     # reference pixel centre (UTM)
rlon, rlat = to_ll.TransformPoint(float(rx), float(ry))[:2]
if crs == "utm":
    dst, ny, nx = prj, r1 - r0, c1 - c0
    G = (NB[0], gt[1], 0, NB[3], 0, gt[5]); rr, rc = rr0 - r0, rc0 - c0
else:
    ex = [to_ll.TransformPoint(float(x), float(y))[:2] for x in np.linspace(NB[0], NB[2], 30) for y in np.linspace(NB[1], NB[3], 30)]
    ex = np.array(ex); W_, E_, S_, N_ = ex[:, 0].min(), ex[:, 0].max(), ex[:, 1].min(), ex[:, 1].max()
    dlat = px / 111320.0; dlon = px / (111320.0 * np.cos(np.deg2rad((S_ + N_) / 2)))
    nx, ny = int(np.ceil((E_ - W_) / dlon)), int(np.ceil((N_ - S_) / dlat))
    dst, G = "EPSG:4326", (W_, dlon, 0, N_, 0, -dlat)
    rr, rc = int((N_ - rlat) / dlat), int((rlon - W_) / dlon)
print(f"  area: {area} | dolphin grid {NY} x {NX} (EPSG {epsg}) -> MintPy grid {ny} x {nx} in "
      f"{'UTM, exact dolphin pixels' if crs == 'utm' else f'lon/lat, {G[1]:.6f} x {-G[5]:.6f} deg (~{px:g} m), nearest neighbour'}")

def get(f, alg="near"):                                              # any raster -> target grid, nodata = NaN
    return gdal.Warp("", f, format="MEM", dstSRS=dst, width=nx, height=ny, resampleAlg=alg,
                     outputBounds=(G[0], G[3] + ny * G[5], G[0] + nx * G[1], G[3]),
                     outputType=gdal.GDT_Float32, dstNodata=float("nan")).ReadAsArray().astype("f4")

# ---- orbit from the CSLC (OPERA CSLC-S1 layout: .../orbit/{time, position_*, velocity_*, reference_epoch}) ----
with h5py.File(cslc_p, "r") as h:
    found = {}
    def _add(n, o):                                                  # must return None, or visititems stops
        if isinstance(o, h5py.Dataset): found.setdefault(n.split("/")[-1], n)
    h.visititems(_add)
    need = ["position_x", "position_y", "position_z", "time", "reference_epoch"]
    if not all(k in found for k in need): sys.exit(f"ERROR: orbit datasets not found in {cslc_p}")
    grp = os.path.dirname(found["position_x"])
    T = h[f"{grp}/time"][()].astype("f8") if f"{grp}/time" in h else h[found["time"]][()].astype("f8")
    P = np.stack([h[f"{grp}/position_{k}"][()] for k in "xyz"], 1).astype("f8")
    ep = h[f"{grp}/reference_epoch"][()] if f"{grp}/reference_epoch" in h else h[found["reference_epoch"]][()]
    ep = (ep.decode() if isinstance(ep, bytes) else str(ep)).strip().replace("T", " ")
epoch = None
for fmt in ("%Y-%m-%d %H:%M:%S.%f", "%Y-%m-%d %H:%M:%S"):
    try: epoch = datetime.strptime(ep[:26], fmt); break
    except ValueError: pass
if epoch is None: sys.exit(f"ERROR: cannot read reference_epoch '{ep}'")

A, E2 = 6378137.0, 6.69437999014e-3
def ecef(lat, lon, h):
    la, lo = np.deg2rad(lat), np.deg2rad(lon); N = A / np.sqrt(1 - E2 * np.sin(la) ** 2)
    return np.stack([(N + h) * np.cos(la) * np.cos(lo), (N + h) * np.cos(la) * np.sin(lo), (N * (1 - E2) + h) * np.sin(la)], -1)

# ---- geometry on a coarse grid, then interpolated (it changes slowly) ----
dem = get(dem_p, "bilinear"); land = np.nan_to_num(get(mask_p, "average")) > 0.5
step = 16
yc = np.unique(np.r_[np.arange(0, ny, step), ny - 1]); xc = np.unique(np.r_[np.arange(0, nx, step), nx - 1])
XX = G[0] + (xc + 0.5) * G[1]; YY = G[3] + (yc + 0.5) * G[5]
if crs == "utm":
    latlon = np.array([[to_ll.TransformPoint(float(x), float(y))[:2] for x in XX] for y in YY])   # [..., (lon, lat)]
    lon, lat = latlon[..., 0], latlon[..., 1]
else:
    lon, lat = np.meshgrid(XX, YY)
hc = np.nan_to_num(dem[np.ix_(yc, xc)], nan=0.0)
Xg = ecef(lat, lon, hc).reshape(-1, 3)
i0 = int(np.argmin(np.linalg.norm(P - Xg.mean(0), axis=1)))           # orbit sample closest to the scene
sel = slice(max(i0 - 6, 0), min(i0 + 7, len(T)))
tm, ts_ = T[sel].mean(), T[sel].std() or 1.0
cf = [np.polyfit((T[sel] - tm) / ts_, P[sel, k], min(7, len(T[sel]) - 1)) for k in range(3)]
pos = lambda t: np.stack([np.polyval(c, (t - tm) / ts_) for c in cf], -1)
vel = lambda t: np.stack([np.polyval(np.polyder(c), (t - tm) / ts_) / ts_ for c in cf], -1)
t = np.full(len(Xg), T[i0])
for _ in range(10):                                                  # zero-Doppler time of every coarse pixel
    Ps, Vs = pos(t), vel(t)
    t -= np.sum((Ps - Xg) * Vs, 1) / np.sum(Vs * Vs, 1)
Ps, Vs = pos(t), vel(t)
los = Ps - Xg; rng = np.linalg.norm(los, axis=1); u = los / rng[:, None]
la, lo = np.deg2rad(lat.ravel()), np.deg2rad(lon.ravel())
e = np.stack([-np.sin(lo), np.cos(lo), np.zeros_like(lo)], 1)
n = np.stack([-np.sin(la) * np.cos(lo), -np.sin(la) * np.sin(lo), np.cos(la)], 1)
up = np.stack([np.cos(la) * np.cos(lo), np.cos(la) * np.sin(lo), np.sin(la)], 1)
ue, un, uu = (u * e).sum(1), (u * n).sum(1), (u * up).sum(1)
inc = np.rad2deg(np.arccos(uu))                                      # incidence angle from vertical
azi = np.rad2deg(np.arctan2(-ue, un))                                # MintPy: LOS ground->satellite, from north, anti-clockwise +
ve, vn = (Vs * e).sum(1), (Vs * n).sum(1)
heading = float(np.rad2deg(np.arctan2(ve.mean(), vn.mean())))       # flight direction, from north, clockwise +
side = np.sign(np.sum(np.cross(Vs, Ps - Xg) * Ps, 1)).mean()          # > 0: target to the right of the track
look = "right" if side > 0 else "left"
tc_mid = epoch + timedelta(seconds=float(np.median(t)))

def up_interp(a):                                                    # coarse grid -> full grid (bilinear)
    a = a.reshape(len(yc), len(xc))
    tmp = np.stack([np.interp(np.arange(nx), xc, row) for row in a])
    return np.stack([np.interp(np.arange(ny), yc, tmp[:, j]) for j in range(nx)], 1).astype("f4")
INC, AZI, RNG = up_interp(inc), up_interp(azi), up_interp(rng)
print(f"  geometry from the orbit in {os.path.basename(cslc_p)}: incidence {inc.min():.1f}-{inc.max():.1f} deg, "
      f"azimuth {azi.mean():.1f} deg, heading {heading:.1f} deg, {look}-looking, "
      f"slant range {rng.min()/1e3:.1f}-{rng.max()/1e3:.1f} km, centre time {tc_mid:%H:%M:%S} UTC")

# ---- time series ----
dates = []
for f in tsf:
    a, b = re.findall(r"(\d{8})", os.path.basename(f))[:2]
    if not dates: dates.append(a)
    dates.append(b)
nd = len(dates)
sat_h = float(np.linalg.norm(Ps, axis=1).mean() - np.linalg.norm(Xg, axis=1).mean())
meta = {
    "PROJECT_NAME": site, "PROCESSOR": "dolphin", "PLATFORM": "Sen", "ANTENNA_SIDE": "-1" if look == "right" else "1",
    "ORBIT_DIRECTION": "DESCENDING" if vn.mean() < 0 else "ASCENDING", "HEADING": f"{heading:.4f}",
    "WAVELENGTH": str(WL), "CENTER_LINE_UTC": str(tc_mid.hour * 3600 + tc_mid.minute * 60 + tc_mid.second),
    "LENGTH": str(ny), "WIDTH": str(nx), "X_FIRST": f"{G[0]:.4f}", "Y_FIRST": f"{G[3]:.4f}",
    "X_STEP": f"{G[1]:.10g}", "Y_STEP": f"{G[5]:.10g}",
    "REF_Y": str(rr), "REF_X": str(rc), "REF_LAT": f"{rlat:.6f}", "REF_LON": f"{rlon:.6f}",
    "STARTING_RANGE": f"{float(rng.min()):.3f}", "RANGE_PIXEL_SIZE": "2.329562", "AZIMUTH_PIXEL_SIZE": "13.9",
    "RLOOKS": "1", "ALOOKS": "1", "HEIGHT": f"{sat_h:.1f}", "EARTH_RADIUS": f"{float(np.linalg.norm(Xg, axis=1).mean()):.1f}",
    "beam_mode": "IW", "DATA_TYPE": "float32",
}
if crs == "utm":
    z = utm.GetUTMZone()
    meta.update(X_UNIT="meters", Y_UNIT="meters", EPSG=str(epsg), UTM_ZONE=f"{abs(z)}{'N' if z > 0 else 'S'}")
else:
    meta.update(X_UNIT="degrees", Y_UNIT="degrees", EPSG="4326")
r3 = (slice(max(rr - 1, 0), rr + 2), slice(max(rc - 1, 0), rc + 2))
def write_ts(tsf, name, note):
  f_ts = os.path.join(out, name)
  m = dict(meta, FILE_TYPE="timeseries", UNIT="m", REF_DATE=dates[0], START_DATE=dates[0], END_DATE=dates[-1])
  writefile.layout_hdf5(f_ts, {"date": [np.dtype("S8"), (nd,), np.array(dates, dtype="S8")],
                               "bperp": [np.float32, (nd,), np.zeros(nd, "f4")],
                               "timeseries": [np.float32, (nd, ny, nx), None]}, metadata=m, print_msg=False)
  writefile.write_hdf5_block(f_ts, np.zeros((1, ny, nx), "f4"), "timeseries", block=[0, 1, 0, ny, 0, nx], print_msg=False)
  gap = np.zeros((ny, nx), bool); seen = np.zeros((ny, nx), bool); fixed_ref = False
  for i, f in enumerate(tsf, start=1):
      a = get(f); m3 = np.nanmean(a[r3]); a -= m3                    # re-reference: 3x3 mean at the reference pixel
      if not np.isfinite(a[rr, rc]): a[rr, rc] = -m3; fixed_ref = True # dolphin: reference pixel = exactly 0 = its nodata value
      ok_ = np.isfinite(a); gap |= ~ok_; seen |= ok_
      writefile.write_hdf5_block(f_ts, a[None], "timeseries", block=[i, i + 1, 0, ny, 0, nx], print_msg=False)
  # MintPy rule: a pixel is valid on all dates or on none (timeseries2velocity.py etc. fail on partial NaN)
  part = gap & seen
  with h5py.File(f_ts, "r+") as h:
      d_ = h["timeseries"]
      for i in range(nd):
          b_ = d_[i]; b_[gap] = np.nan; d_[i] = b_
  if fixed_ref:
      print("  reference pixel: dolphin stores it as exactly 0, which is also its nodata value -> restored "
            "(MintPy always uses the reference pixel)")
  with h5py.File(f_ts, "r") as h:
      if not np.all(np.isfinite(h["timeseries"][:, rr, rc])):
          sys.exit(f"ERROR: the reference pixel (row {rr}, col {rc}) has no data in {name}")
  print(f"  pixels with data on some dates only: {part.sum():,} ({part.sum() / max(seen.sum(), 1) * 100:.2f} % of pixels "
        f"with data; {(part & land).sum():,} on land) -> set to NaN on all dates")
  print(f"  {name} ({note}): {nd} dates {dates[0]} -> {dates[-1]}, metres, re-referenced to 3x3 at row {rr} col {rc} "
        f"(lon {rlon:.4f}, lat {rlat:.4f}); bperp set to 0 (dolphin gives no baselines)")
write_ts(tsf, "timeseries.h5", "dolphin time series")
if deramp != "no":                                                  # MintPy name: _ramp = ramp removed
    write_ts(sorted(glob.glob(os.path.join(ts_dir, "2*_2*.tif"))), "timeseries_ramp.h5", f"{deramp} ramp removed")

# ---- temporal coherence, geometry ----
tcf = sorted(glob.glob(os.path.join(dol, "interferograms", "temporal_coherence*.tif")))
tc = np.nan_to_num(get(tcf[0]), nan=0.0)
writefile.write({"temporalCoherence": tc}, os.path.join(out, "temporalCoherence.h5"),
                metadata=dict(meta, FILE_TYPE="temporalCoherence", UNIT="1"), print_msg=False)
writefile.write({"height": np.nan_to_num(dem, nan=0.0), "incidenceAngle": INC, "azimuthAngle": AZI,
                 "slantRangeDistance": RNG, "waterMask": land.astype(np.bool_)},
                os.path.join(out, "inputs", "geometryGeo.h5"), metadata=dict(meta, FILE_TYPE="geometry"), print_msg=False)
print(f"  temporalCoherence.h5 ({os.path.basename(tcf[0])}) | inputs/geometryGeo.h5: height (DEM, ellipsoid), "
      "incidenceAngle, azimuthAngle, slantRangeDistance, waterMask (1 = land)")

# ---- interferogram stack ----
if do_ifg == "yes":
    unw = sorted(f for f in glob.glob(os.path.join(dol, "unwrapped", "2*_2*.unw.tif")))
    pairs = [os.path.basename(f)[:17] for f in unw]
    f_ig = os.path.join(out, "inputs", "ifgramStack.h5"); k = len(pairs)
    writefile.layout_hdf5(f_ig, {
        "date": [np.dtype("S8"), (k, 2), np.array([p.split("_") for p in pairs], dtype="S8")],
        "bperp": [np.float32, (k,), np.zeros(k, "f4")], "dropIfgram": [np.bool_, (k,), np.ones(k, np.bool_)],
        "unwrapPhase": [np.float32, (k, ny, nx)], "coherence": [np.float32, (k, ny, nx)],
        "connectComponent": [np.int16, (k, ny, nx)]},
        metadata=dict(meta, FILE_TYPE="ifgramStack", UNIT="radian"), print_msg=False)
    for i, p in enumerate(pairs):
        fz = os.path.join(dol, "unwrapped", f"{p}.unw.zeroed.tif")
        u_ = get(fz if os.path.exists(fz) else os.path.join(dol, "unwrapped", f"{p}.unw.tif"))
        fc = os.path.join(dol, "unwrapped", f"{p}.unw.conncomp.tif")
        cc = get(fc) if os.path.exists(fc) else np.ones((ny, nx), "f4")
        cor = sorted(glob.glob(os.path.join(dol, "interferograms", f"{p}*.cor.tif")))
        co = get(cor[0]) if cor else np.ones((ny, nx), "f4")
        bad = ~np.isfinite(u_)
        cc = np.where(bad | ~np.isfinite(cc), 0, cc)
        blk = [i, i + 1, 0, ny, 0, nx]
        writefile.write_hdf5_block(f_ig, np.where(bad, 0, u_)[None].astype("f4"), "unwrapPhase", block=blk, print_msg=False)
        writefile.write_hdf5_block(f_ig, np.nan_to_num(co, nan=0.0)[None].astype("f4"), "coherence", block=blk, print_msg=False)
        writefile.write_hdf5_block(f_ig, cc[None].astype("i2"), "connectComponent", block=blk, print_msg=False)
        if (i + 1) % 25 == 0 or i + 1 == k: print(f"  inputs/ifgramStack.h5: {i + 1}/{k} interferograms", flush=True)
PY

cd "$OUT" || return 1
echo; echo "---------- 13B. MintPy tools ----------"
export PYTHONWARNINGS="ignore::RuntimeWarning"     # "Mean of empty slice" for fully masked pixels
generate_mask.py temporalCoherence.h5 -m "$VEL_TCOH_MIN" -o maskTempCoh.h5 \
    --base inputs/geometryGeo.h5 --base-dset waterMask --base-value 0 > /dev/null || { echo "ERROR: generate_mask.py"; return 1; }
echo "  maskTempCoh.h5: temporal coherence >= $VEL_TCOH_MIN and land"
if [ -f inputs/ifgramStack.h5 ]; then
  temporal_average.py inputs/ifgramStack.h5 -d coherence -o avgSpatialCoh.h5 > /dev/null || { echo "ERROR: temporal_average.py"; return 1; }
  echo "  avgSpatialCoh.h5: mean coherence of all interferograms"
fi
timeseries2velocity.py $TSF $EXD -o velocity${VSUF}.h5 > /dev/null || { echo "ERROR: timeseries2velocity.py"; return 1; }
VFILES="velocity${VSUF}.h5"
for p in $VEL_PERIODS; do
  IFS=: read -r name d1 d2 <<< "$p"
  timeseries2velocity.py $TSF $EXD --start-date "${d1//-/}" --end-date "${d2//-/}" -o "velocity${VSUF}_${name}.h5" > /dev/null \
    || { echo "ERROR: timeseries2velocity.py for $name"; return 1; }
  VFILES="$VFILES velocity${VSUF}_${name}.h5"
done
echo "  velocity: $VFILES (from $TSF; MintPy timeseries2velocity.py; velocity in m/yr)${EXD:+; left out: $VEL_EXCLUDE_DATES}"
for v in $VFILES; do
  view.py "$v" velocity -m maskTempCoh.h5 -u mm --nodisplay --dpi 150 -o "${v%.h5}.png" > /dev/null 2>&1 \
    && echo "  quicklook: ${v%.h5}.png" || echo "  WARNING: view.py could not draw $v"
done
fi
cd "$OUT" || return 1

echo; echo "---------- 13C. Time series per period (VEL_PERIODS) ----------"
python -u - "$VEL_PERIODS" "$TSF" <<'PY' || { echo "ERROR in 13C"; return 1; }
import sys, numpy as np, h5py
from mintpy.utils import readfile, writefile
periods = [p.split(":") for p in sys.argv[1].split()]
if not periods: print("  VEL_PERIODS is empty - nothing to do")
tsf = sys.argv[2]
with h5py.File(tsf, "r") as h:
    dates = np.array([d.decode() for d in h["date"][()]])
atr = readfile.read_attribute(tsf)
ny, nx = int(atr["LENGTH"]), int(atr["WIDTH"])
for name, d1, d2 in periods:
    d1, d2 = d1.replace("-", ""), d2.replace("-", "")
    idx = np.where((dates >= d1) & (dates <= d2))[0]
    if idx.size < 2:
        print(f"  WARNING: {name}: {idx.size} date(s) in {d1}-{d2} - skipped"); continue
    out = f"{tsf[:-3]}_{name}.h5"; sub = dates[idx]
    m = dict(atr, REF_DATE=sub[0], START_DATE=sub[0], END_DATE=sub[-1])
    writefile.layout_hdf5(out, {"date": [np.dtype("S8"), (idx.size,), sub.astype("S8")],
                                "bperp": [np.float32, (idx.size,), np.zeros(idx.size, "f4")],
                                "timeseries": [np.float32, (idx.size, ny, nx), None]}, metadata=m, print_msg=False)
    with h5py.File(tsf, "r") as h:
        first = h["timeseries"][idx[0]]
        for k, i in enumerate(idx):                              # first date of the period = 0
            writefile.write_hdf5_block(out, (h["timeseries"][i] - first)[None], "timeseries",
                                       block=[k, k + 1, 0, ny, 0, nx], print_msg=False)
    print(f"  {out}: {idx.size} dates {sub[0]} -> {sub[-1]}, zero on {sub[0]}, same reference pixel")
PY

echo; echo "===== STEP 13 SUMMARY ====="
ls -lh "$OUT"/*.h5 "$OUT"/inputs/*.h5 | awk '{printf "  %-6s %s\n", $5, $9}'
echo "MintPy folder: $OUT"
}

main 2>&1 | tee -a "$W/logs/step13_export_mintpy.log"
exit "${PIPESTATUS[0]}"
