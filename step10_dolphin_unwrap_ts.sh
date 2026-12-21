#!/bin/bash
# =====================================================================
#  STEP 10 - dolphin, stage 2: unwrapping (SNAPHU), time series inversion and velocity
#    10A stage-2 config = the stage-1 config of step 8 + unwrapping / time-series settings
#        (phase linking is not repeated: dolphin reuses the outputs of step 8)
#    10B dolphin run; the known dolphin 0.42.x "*.unw.zeroed.tif" stop is repaired automatically
#    10C summary: files, velocity at the reference and in the AOI, velocity quicklook PNG + KMZ (period in the names)
#        DERAMP=linear/quadratic: ramp removed from every date -> timeseries_deramped/ (used by steps 11-13)
#  Run inside the project folder:   bash <package>/step10_dolphin_unwrap_ts.sh            (10A + 10B + 10C)
#                                   bash <package>/step10_dolphin_unwrap_ts.sh --summary  (only 10C)
#  Needs step 8 and DOLPHIN_REF_POINT ("row col" from step 9, or auto = candidate #1 of step 9;
#  with auto, step 9 is run first if its table is missing). Details: step10_guide.txt
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags --summary
cd "$W" || exit 1
CFG1="$DOL/dolphin_config_stage1.yaml"
CFG2="$DOL/dolphin_config_stage2.yaml"
ONLY_SUMMARY=no; has_flag --summary && ONLY_SUMMARY=yes
mkdir -p logs

main() {
header 10
[ -f "$CFG1" ] || { echo "ERROR: $CFG1 not found - run step 8 first"; return 1; }
if [ "$DOLPHIN_REF_POINT" = auto ] && [ ! -s "$DOL/qc/reference_candidates.csv" ]; then
  echo "DOLPHIN_REF_POINT=auto and no reference candidates yet -> running step 9 first"; echo
  bash "$PKG/step9_qc_reference.sh" "$CONFIG" || { echo "ERROR: step 9 failed"; return 1; }
  echo; echo "===== back in STEP 10"
fi
resolve_ref quiet || return 1
need_keys ENV_DOLPHIN ENV_PLOT || return 1
need_yesno DOLPHIN_INTERPOLATE DOLPHIN_ZERO_MASKED DOLPHIN_SNAPHU_REOPTIMIZE || return 1
[[ $DOLPHIN_TS_METHOD =~ ^(L1|L2)$ ]] || { echo "ERROR: DOLPHIN_TS_METHOD must be L1 or L2"; return 1; }
[[ $DOLPHIN_SNAPHU_TILES =~ ^[0-9]+\ [0-9]+$ ]] || { echo "ERROR: DOLPHIN_SNAPHU_TILES must be two numbers, e.g. \"2 4\""; return 1; }
find_kmz || return 1

if [ "$ONLY_SUMMARY" = no ]; then
activate_env "$ENV_DOLPHIN" || return 1
python -c "from importlib.metadata import version as v; print('env:', '$ENV_DOLPHIN', '| dolphin', v('dolphin'))"

echo; echo "---------- 10A. Stage-2 config ----------"
python - "$CFG1" "$CFG2" "$REF_RC" "$DOL" "$LIB" <<'PY' || { echo "ERROR in 10A"; return 1; }
# stage-2 config = stage-1 config of step 8 + every unwrapping / time-series option of config.cfg
import glob, os, sys
from ruamel.yaml import YAML
from dolphin.workflows.config import DisplacementWorkflow
c1, c2, ref, dol, lib = sys.argv[1:6]
sys.path.insert(0, lib); import dolphin_options as dop
rr, rc = map(int, ref.split())
new = dop.collect(2)
tc = sorted(glob.glob(os.path.join(dol, "interferograms", "temporal_coherence*.tif")))
if tc:                                            # check the reference pixel on the dolphin grid
    try:
        import rasterio
        with rasterio.open(tc[0]) as s:
            if not (0 <= rr < s.height and 0 <= rc < s.width):
                sys.exit(f"ERROR: reference point ({rr}, {rc}) is outside the dolphin grid ({s.height} x {s.width})")
            v = float(s.read(1, window=((rr, rr + 1), (rc, rc + 1)))[0, 0])
        print(f"  reference pixel (row {rr}, col {rc}): temporal coherence {v:.2f}")
        tr_, tc_ = new["unwrap_options"]["snaphu_options"]["ntiles"]; px = abs(s.transform.a)
        if new["unwrap_options"]["unwrap_method"] == "snaphu":
            print(f"  grid {s.height} x {s.width} px ({px:g} m) -> SNAPHU tiles {tr_} x {tc_} of about "
                  f"{s.height // tr_} x {s.width // tc_} px ({s.height // tr_ * px / 1e3:.1f} x {s.width // tc_ * px / 1e3:.1f} km)")
        if v < 0.5: print("  WARNING: low temporal coherence at the reference - check step 9")
    except ImportError:
        pass
d = YAML(typ="safe").load(open(c1))
d["unwrap_options"] = {**new["unwrap_options"], "run_unwrap": True}
d["timeseries_options"] = {**new["timeseries_options"], "run_inversion": True, "run_velocity": True, "reference_point": (rr, rc)}
reopt = d["unwrap_options"].get("snaphu_options", {}).get("single_tile_reoptimize")
dop.prune(DisplacementWorkflow, d)
if reopt and "single_tile_reoptimize" not in d["unwrap_options"].get("snaphu_options", {}):
    sys.exit("ERROR: this dolphin version has no single_tile_reoptimize. Set DOLPHIN_SNAPHU_REOPTIMIZE=no and "
             'DOLPHIN_SNAPHU_TILES="1 1" (whole burst as one tile) in config.cfg')
cfg = DisplacementWorkflow(**d)
cfg.to_yaml(c2)
u, t = cfg.unwrap_options, cfg.timeseries_options
txt = f"  unwrap: {u.unwrap_method.value} | {u.n_parallel_jobs} ifgs in parallel | interpolation {u.run_interpolation} | " \
      f"Goldstein {u.run_goldstein} | zero where masked {u.zero_where_masked}"
if u.unwrap_method.value == "snaphu":
    sn = u.snaphu_options
    txt += f"\n  snaphu: tiles {sn.ntiles} | overlap {sn.tile_overlap} | {sn.n_parallel_tiles} tiles in parallel | " \
           f"{sn.init_method} / {sn.cost}" + (f" | single-tile re-optimisation {sn.single_tile_reoptimize}" if hasattr(sn, "single_tile_reoptimize") else "")
print(txt)
print(f"  time series: {t.method} | reference (row {rr}, col {rc}) | correlation threshold {t.correlation_threshold}")
for g in ("unw", "ts"):
    if dop.stamp(g): print(f"  non-default {'unwrapping' if g == 'unw' else 'time-series'} options:", dop.stamp(g))
print("  phase-linking settings: copied unchanged from", os.path.basename(c1))
print("  saved:", c2, "(all dolphin options, with their values)")
PY

echo; echo "---------- 10B. dolphin run (stage 2) ----------"
# dolphin skips interferograms / dates whose output file already exists. If the unwrapping or time-series
# settings changed since the last run, the old outputs are moved (not deleted) so that nothing is mixed.
X_UNW=$(python "$LIB/dolphin_options.py" stamp unw) || return 1   # other non-default unwrapping options
X_TS=$(python "$LIB/dolphin_options.py" stamp ts) || return 1
ST_UNW="method=$DOLPHIN_UNWRAP_METHOD tiles=$DOLPHIN_SNAPHU_TILES overlap=$DOLPHIN_SNAPHU_OVERLAP reoptimize=$DOLPHIN_SNAPHU_REOPTIMIZE interpolate=$DOLPHIN_INTERPOLATE zero_masked=$DOLPHIN_ZERO_MASKED${X_UNW:+ $X_UNW}"
ST_TS="method=$DOLPHIN_TS_METHOD reference=$REF_RC corr=$DOLPHIN_CORR_THRESHOLD${X_TS:+ $X_TS} | $ST_UNW"
OLD="$DOL/old_outputs_$(date +%Y%m%d_%H%M%S)"
MOVED=no
move_old() {  # $1 = folder name inside $DOL
  [ -e "$DOL/$1" ] || return 0
  mkdir -p "$OLD" && mv "$DOL/$1" "$OLD/" && echo "  moved $1 -> $OLD/" && MOVED=yes
}
if ls "$DOL"/unwrapped/*.unw.tif >/dev/null 2>&1 && [ "$(cat "$DOL/unwrapped/settings.txt" 2>/dev/null)" != "$ST_UNW" ]; then
  echo "  unwrapping settings changed (old: $(cat "$DOL/unwrapped/settings.txt" 2>/dev/null || echo 'not recorded'))"
  echo "                               (new: $ST_UNW) -> unwrapping and everything after it is redone"
  for f in unwrapped timeseries timeseries_deramped velocity_periods; do move_old "$f"; done
  for f in "$DOL"/ifg_2*_2* "$DOL"/ifg_sequence_*; do [ -e "$f" ] && move_old "$(basename "$f")"; done
elif ls "$DOL"/timeseries/2*.tif >/dev/null 2>&1 && [ "$(cat "$DOL/timeseries/settings.txt" 2>/dev/null)" != "$ST_TS" ]; then
  echo "  time-series settings changed -> time series and everything after it is redone"
  for f in timeseries timeseries_deramped velocity_periods; do move_old "$f"; done
  for f in "$DOL"/ifg_2*_2* "$DOL"/ifg_sequence_*; do [ -e "$f" ] && move_old "$(basename "$f")"; done
fi
[ "$MOVED" = yes ] && echo "  (delete $OLD yourself when you no longer need it)"
export XLA_PYTHON_CLIENT_PREALLOCATE=false
run_dolphin() {
  t0=$(date +%s)
  if [ -x /usr/bin/time ]; then /usr/bin/time -f "elapsed %E | max RAM %M KB" dolphin run "$CFG2"
  else dolphin run "$CFG2"; rc=$?; echo "elapsed $(( $(date +%s) - t0 )) s"; return $rc; fi
}
if ! run_dolphin; then
  U="$DOL/unwrapped"
  nunw=$(ls "$U"/*.unw.tif 2>/dev/null | grep -v '\.interp\.' | wc -l)
  nz=$(ls "$U"/*.unw.zeroed.tif 2>/dev/null | grep -v '\.interp\.' | wc -l)
  if [ "$DOLPHIN_INTERPOLATE" = yes ] && [ "$DOLPHIN_ZERO_MASKED" = yes ] && [ "$nunw" -gt 0 ] && [ "$nz" -lt "$nunw" ]; then
    echo; echo "== known dolphin 0.42.x stop: $nunw unwrapped files, $nz *.unw.zeroed.tif - writing the zeroed files and running again"
    python - "$U" "$MASK" <<'PY' || { echo "ERROR while writing the zeroed files"; return 1; }
# dolphin 0.42.x with run_interpolation + zero_where_masked writes *.unw.tif / *.unw.conncomp.tif
# but then looks for *.unw.zeroed.tif / *.unw.conncomp.zeroed.tif. Write them, masked pixels = nodata.
import glob, os, shutil, sys
import numpy as np, rasterio
from rasterio.warp import reproject, Resampling
udir, mask_path = sys.argv[1:3]
unws = sorted(f for f in glob.glob(os.path.join(udir, "*.unw.tif")) if ".interp." not in f)
bak = os.path.join(udir, "_snaphu_conncomp_before_regrow"); os.makedirs(bak, exist_ok=True)
mask = None
for i, f in enumerate(unws, 1):
    base = f[: -len(".unw.tif")]
    f_cc, f_uz, f_cz = base + ".unw.conncomp.tif", base + ".unw.zeroed.tif", base + ".unw.conncomp.zeroed.tif"
    with rasterio.open(f) as s:
        unw, prof = s.read(1), s.profile
        if mask is None:
            m = np.zeros(unw.shape, "f4")
            with rasterio.open(mask_path) as ms:
                reproject(rasterio.band(ms, 1), m, dst_transform=s.transform, dst_crs=s.crs, resampling=Resampling.average)
            mask = m > 0.5
    nod = prof.get("nodata") if prof.get("nodata") is not None else 0
    with rasterio.open(f_uz, "w", **prof) as d: d.write(np.where(mask, unw, nod).astype(unw.dtype), 1)
    if os.path.exists(f_cz): shutil.move(f_cz, os.path.join(bak, os.path.basename(f_cz)))
    with rasterio.open(f_cc) as s: cc, cprof = s.read(1), s.profile
    cnod = cprof.get("nodata") if cprof.get("nodata") is not None else 0
    with rasterio.open(f_cz, "w", **cprof) as d: d.write(np.where(mask, cc, cnod).astype(cc.dtype), 1)
print(f"  zeroed files written: {len(unws)}")
PY
    run_dolphin || { echo "ERROR: dolphin failed again - see the messages above"; return 1; }
  else
    echo "ERROR: dolphin failed"; return 1
  fi
fi
mkdir -p "$DOL/unwrapped" "$DOL/timeseries"
echo "$ST_UNW" > "$DOL/unwrapped/settings.txt"; echo "$ST_TS" > "$DOL/timeseries/settings.txt"
echo "  settings recorded in unwrapped/settings.txt and timeseries/settings.txt"
fi

echo; echo "---------- 10C. Summary (env: $ENV_PLOT) ----------"
TS="$DOL/timeseries"; VEL="$TS/velocity.tif"
[ -f "$VEL" ] || { echo "ERROR: $VEL not found - run step 10 without --summary"; return 1; }
echo "unwrapped: $(ls "$DOL"/unwrapped/*.unw.tif 2>/dev/null | grep -v '\.interp\.' | wc -l) | time-series rasters: $(ls "$TS"/2*.tif 2>/dev/null | wc -l)"
activate_env "$ENV_PLOT" || return 1
python - "$VEL" "$DOL/interferograms" "$MASK" "$AOI" "$REF_RC" "$SUMMIT_LON" "$SUMMIT_LAT" "$SITE" "$QC_ZOOM_KM" \
    "$VEL_TCOH_MIN" "$KMZ_DIR" <<'PY' || { echo "ERROR in 10C"; return 1; }
import glob, os, sys, warnings
import numpy as np
from osgeo import gdal, osr
from shapely import wkt as _wkt
from matplotlib.path import Path as _Path
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
warnings.filterwarnings("ignore", category=RuntimeWarning); gdal.UseExceptions()
vel_p, idir, mask_p, aoi_wkt, ref, slon, slat, site, zoom, tmin, kmz_dir = sys.argv[1:12]
rr, rc = map(int, ref.split()); slon, slat, zoom, tmin = float(slon), float(slat), float(zoom), float(tmin)
write_kmz = None
if kmz_dir: sys.path.insert(0, kmz_dir); from kmz_tools import write_kmz     # MAKE_KMZ=yes
ds = gdal.Open(vel_p); gt, prj = ds.GetGeoTransform(), ds.GetProjection()
vel = ds.ReadAsArray().astype("f4") * 1000                      # m/yr -> mm/yr
ny, nx = vel.shape
tc = gdal.Open(sorted(glob.glob(os.path.join(idir, "temporal_coherence*.tif")))[0]).ReadAsArray().astype("f4")
land = gdal.Warp("", mask_p, format="MEM", dstSRS=prj, width=nx, height=ny, resampleAlg="average",
                 outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray() > 0.5
good = land & (tc >= tmin) & np.isfinite(vel) & (vel != 0)
utm = osr.SpatialReference(); utm.SetFromUserInput(prj); ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
tr = osr.CoordinateTransformation(ll, utm); wrap = lambda x: (x + 540) % 360 - 180
poly = np.array([tr.TransformPoint(wrap(x), y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
sx, sy = tr.TransformPoint(wrap(slon), slat)[:2]
XX, YY = np.meshgrid(gt[0] + (np.arange(nx) + 0.5) * gt[1], gt[3] + (np.arange(ny) + 0.5) * gt[5])
inside = _Path(poly).contains_points(np.c_[XX.ravel(), YY.ravel()]).reshape(vel.shape)
import re
tsd = sorted({d for f in glob.glob(os.path.join(os.path.dirname(vel_p), "2*_2*.tif")) for d in re.findall(r"(\d{8})", os.path.basename(f))})
period = f"{tsd[0][:4]}-{tsd[0][4:6]}-{tsd[0][6:]} to {tsd[-1][:4]}-{tsd[-1][4:6]}-{tsd[-1][6:]}, {len(tsd)} dates" if tsd else "?"
print(f"period of the linear fit: {period}")
r0 = vel[max(rr - 1, 0):rr + 2, max(rc - 1, 0):rc + 2]
print(f"velocity at the reference (3x3 mean): {np.nanmean(r0):.2f} mm/yr (should be ~0)")
v = vel[good & inside]
if v.size:
    print(f"LOS velocity in the AOI (tcoh >= {tmin}, {v.size:,} px): median {np.median(v):.1f} | "
          f"2-98 %: {np.percentile(v, 2):.1f} to {np.percentile(v, 98):.1f} mm/yr")
lim = float(np.nanpercentile(np.abs(v), 98)) if v.size else 10
km = lambda a: a / 1e3
fig, ax = plt.subplots(figsize=(11, 10), constrained_layout=True)
im = ax.imshow(np.where(good, vel, np.nan), cmap="RdBu_r", vmin=-lim, vmax=lim, interpolation="nearest",
               extent=[km(gt[0]), km(gt[0] + gt[1] * nx), km(gt[3] + gt[5] * ny), km(gt[3])])
ax.plot(km(poly[:, 0]), km(poly[:, 1]), color="#2a9d8f", lw=1.2)
ax.plot(km(sx), km(sy), "^", ms=10, mfc="none", mec="k", mew=1.6)
ax.plot(km(XX[rr, rc]), km(YY[rr, rc]), "s", ms=9, mfc="#ffd23f", mec="k", label="reference")
ax.set_xlim(km(poly[:, 0].min()) - zoom, km(poly[:, 0].max()) + zoom)
ax.set_ylim(km(poly[:, 1].min()) - zoom, km(poly[:, 1].max()) + zoom)
ax.set_facecolor("#e6eaef"); ax.legend(loc="upper right"); ax.set_xlabel("Easting (km)"); ax.set_ylabel("Northing (km)")
fig.colorbar(im, ax=ax, shrink=0.8, label="LOS velocity (mm/yr), positive = toward the satellite")
ax.set_title(f"{site}: mean LOS velocity {period}, before tropospheric correction\n"
             f"(land, temporal coherence >= {tmin}; one straight line through all dates - steps such as eruptions "
             "are inside this fit, see step 11 for separate periods)", fontsize=10)
ptag = f"{tsd[0]}_{tsd[-1]}" if tsd else "all"                 # fit period in the file names
png = os.path.join(os.path.dirname(vel_p), f"velocity_{ptag}_mm_yr_quicklook.png"); fig.savefig(png, dpi=130)
print("saved:", png)
rlon, rlat = osr.CoordinateTransformation(utm, ll).TransformPoint(float(XX[rr, rc]), float(YY[rr, rc]))[:2]
if write_kmz is None: print("KMZ: off (MAKE_KMZ=no)"); sys.exit()
kmz = write_kmz(os.path.join(os.path.dirname(vel_p), f"velocity_{ptag}_mm_yr.kmz"), np.where(good, vel, np.nan), gt, prj,
                f"{site} mean LOS velocity {period}", "LOS velocity (mm/yr)", "RdBu_r", -lim, lim,
                f"positive = toward the satellite; before tropospheric correction; land, temporal coherence >= {tmin}; "
                "one straight line through all dates",
                [("summit", wrap(slon), slat), ("reference", rlon, rlat)])
print("saved:", kmz)
PY
ensure_deramp || return 1                    # DERAMP=linear/quadratic: timeseries_deramped/ (lib/deramp.py)
echo; echo "===== STEP 10 SUMMARY ====="
echo "unwrapped: $DOL/unwrapped | time series: $TS | config: $CFG2"
[ "$DERAMP" = no ] || echo "time series without $DERAMP ramp (used by steps 11-13): $TS_DIR"
}

main 2>&1 | tee -a "$W/logs/step10_dolphin_unwrap_ts.log"
exit "${PIPESTATUS[0]}"
