#!/bin/bash
# =====================================================================
#  STEP 8 - dolphin, stage 1: phase linking and wrapped interferograms
#    8A dolphin config from config.cfg (validated by dolphin's own class)
#    8B dolphin run (GPU if DOLPHIN_GPU=yes); unwrapping and time series are OFF here
#    8C summary: interferograms, temporal coherence (+ PNG quicklook)
#  Run inside the project folder:   bash <package>/step8_dolphin_wrapped.sh            (8A + 8B + 8C)
#                                   bash <package>/step8_dolphin_wrapped.sh --summary  (only 8C, after a finished run)
#  Needs steps 6-7 (mask and CSLC list). Details: step8_guide.txt
#  Output folder is named after the CSLC spacing and the strides, e.g. dolphin_5x10m_st4x2/.
#  Safe to run again: dolphin skips outputs that already exist.
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags --summary
cd "$W" || exit 1
LIST="$SCR/cslc_selected.txt"
CFG="$DOL/dolphin_config_stage1.yaml"
ONLY_SUMMARY=no; has_flag --summary && ONLY_SUMMARY=yes
mkdir -p logs

main() {
header 8
[ -f "$MASK" ] || { echo "ERROR: $MASK not found - run step 6 first"; return 1; }
[ -s "$LIST" ] || { echo "ERROR: $LIST not found or empty - run step 7 first"; return 1; }
need_keys ENV_DOLPHIN ENV_PLOT || return 1
for v in DOLPHIN_STRIDE_X DOLPHIN_STRIDE_Y DOLPHIN_HALF_WINDOW_X DOLPHIN_HALF_WINDOW_Y DOLPHIN_MINISTACK DOLPHIN_THREADS; do
  [[ ${!v} =~ ^[0-9]+$ ]] || { echo "ERROR: $v must be a whole number"; return 1; }
done
need_yesno DOLPHIN_GPU || return 1
[[ $DOLPHIN_BLOCK_SHAPE == auto || $DOLPHIN_BLOCK_SHAPE =~ ^[0-9]+\ [0-9]+$ ]] || { echo "ERROR: DOLPHIN_BLOCK_SHAPE must be auto or two numbers, e.g. \"256 256\""; return 1; }
[[ $DOLPHIN_SHP_METHOD =~ ^(glrt|ks|rect)$ ]] || { echo "ERROR: DOLPHIN_SHP_METHOD must be glrt, ks or rect"; return 1; }
nlist=$(grep -c . "$LIST")
nmiss=$(while read -r f; do [ -f "$f" ] || echo "$f"; done < "$LIST" | wc -l)
[ "$nmiss" -eq 0 ] || { echo "ERROR: $nmiss files of $LIST do not exist"; return 1; }

if [ "$ONLY_SUMMARY" = no ]; then
activate_env "$ENV_DOLPHIN" || return 1
# phase-linking settings must not change while old outputs are in the folder
extra=$(python "$LIB/dolphin_options.py" stamp pl) || return 1     # other phase-linking options that are not default
set_now="strides=${DOLPHIN_STRIDE_X}x${DOLPHIN_STRIDE_Y} hw=${DOLPHIN_HALF_WINDOW_X}x${DOLPHIN_HALF_WINDOW_Y} shp=$DOLPHIN_SHP_METHOD ministack=$DOLPHIN_MINISTACK bandwidth=$DOLPHIN_BANDWIDTH list=$(md5sum < "$LIST" | cut -c1-12) mask=$(md5sum < "$MASK" | cut -c1-12)${extra:+ | $extra}"
stamp="$DOL/phase_linking_settings.txt"
if [ -f "$stamp" ] && [ "$(cat "$stamp")" != "$set_now" ]; then
  echo "ERROR: $DOL/ was made with other phase-linking settings or another date list:"
  echo "       before: $(cat "$stamp")"
  echo "       now:    $set_now"
  echo "       Put the old settings back in config.cfg, or delete $DOL/ to start again."
  return 1
fi
mkdir -p "$DOL"; echo "$set_now" > "$stamp"

python -c "from importlib.metadata import version as v; print('env:', '$ENV_DOLPHIN', '| dolphin', v('dolphin'))"
echo "CSLCs: $nlist ($LIST) | output: $DOL"

echo; echo "---------- 8A. Block size and dolphin config ----------"
# GPU memory of the covariance step for a b x b block (measured on dolphin 0.42):
#   2 x Ro x Co x N x W x 8 bytes + Ro x Co x N^2 x 8 bytes, Ro=(b+2*hy)/sy, Co=(b+2*hx)/sx, W=(2hx+1)(2hy+1)
read BLK_Y BLK_X <<< "$(python - "$DOLPHIN_BLOCK_SHAPE" "$nlist" "$DOLPHIN_STRIDE_X" "$DOLPHIN_STRIDE_Y" \
    "$DOLPHIN_HALF_WINDOW_X" "$DOLPHIN_HALF_WINDOW_Y" "$DOLPHIN_GPU" <<'PY'
import subprocess, sys
shape, n, sx, sy, hx, hy, gpu = sys.argv[1], *map(int, sys.argv[2:7]), sys.argv[7]
say = lambda *a: print(*a, file=sys.stderr)
W = (2 * hx + 1) * (2 * hy + 1)
need = lambda b: (2 * ((b + 2 * hy) / sy) * ((b + 2 * hx) / sx) * n * W * 8 + ((b + 2 * hy) / sy) * ((b + 2 * hx) / sx) * n * n * 8) / 2**30
if shape.strip() != "auto":
    by, bx = map(int, shape.split())
    say(f"  block {by} x {bx} (from config) | estimated GPU memory per block ~{need(max(by, bx)):.1f} GB")
    print(by, bx); sys.exit()
free = None
if gpu == "yes":
    try:
        out = subprocess.check_output(["nvidia-smi", "--query-gpu=memory.free,memory.total", "--format=csv,noheader,nounits"], text=True)
        free, total = (float(x) / 1024 for x in out.splitlines()[0].split(","))
        say(f"  GPU memory: {free:.1f} GB free of {total:.1f} GB")
    except Exception:
        say("  nvidia-smi not available - using 256 x 256 blocks")
if free is None:
    print(256, 256); sys.exit()
for b in (512, 384, 256, 192, 128, 96, 64):
    if need(b) < 0.25 * free: break   # measured: an 11 GB block failed on a 24 GB card with 23 GB free
say(f"  block {b} x {b} chosen | estimated GPU memory per block ~{need(b):.1f} GB (limit 25% of free = {0.25 * free:.1f} GB)")
print(b, b)
PY
)"
[ -n "$BLK_X" ] || { echo "ERROR: could not set the block size (check DOLPHIN_BLOCK_SHAPE)"; return 1; }
python - "$LIST" "$MASK" "$DOL" "$CFG" "$POL" "$BLK_Y" "$BLK_X" "$LIB" <<'PY' || { echo "ERROR in 8A"; return 1; }
# every dolphin option of config.cfg (lib/dolphin_options.py); empty values = package defaults
import sys
from pathlib import Path
from dolphin.workflows.config import DisplacementWorkflow
lst, mask, wd, out, pol, by, bx, lib = sys.argv[1:9]
sys.path.insert(0, lib); import dolphin_options as dop
files = [Path(l.strip()) for l in open(lst) if l.strip()]
d = dop.collect(1)
pl = d["phase_linking"]
if pl["ministack_size"] <= 1: pl["ministack_size"] = len(files)          # 0 = all dates in one ministack
d.setdefault("worker_settings", {})["block_shape"] = (int(by), int(bx))
d["unwrap_options"] = {"run_unwrap": False}                               # stage 1: wrapped phase only
d["timeseries_options"] = {"run_inversion": False, "run_velocity": False}
dop.prune(DisplacementWorkflow, d)
cfg = DisplacementWorkflow(cslc_file_list=files, mask_file=Path(mask), work_directory=Path(wd),
                           input_options={"subdataset": f"/data/{pol}", "wavelength": 0.05546576},   # Sentinel-1 C-band (m)
                           **d)
cfg.to_yaml(out)
p, n, o = cfg.phase_linking, cfg.interferogram_network, cfg.output_options
net = (f"nearest-{n.max_bandwidth}" if n.max_bandwidth else f"max {n.max_temporal_baseline} days" if n.max_temporal_baseline
       else f"single reference {n.reference_idx}")
print(f"  {len(files)} CSLCs | ministack {p.ministack_size} | strides {o.strides.x} x {o.strides.y} | half-window "
      f"{p.half_window.x} x {p.half_window.y} | shp {p.shp_method.value} | {net} network | GPU {cfg.worker_settings.gpu_enabled} "
      f"| block {by} x {bx}" + (" | cropped to DOLPHIN_BOUNDS_WKT" if o.bounds_wkt else ""))
extra = dop.stamp("pl")
if extra: print("  non-default phase-linking options:", extra)
print("  saved:", out, "(all dolphin options, with their values)")
PY

echo; echo "---------- 8B. dolphin run (stage 1) ----------"
export XLA_PYTHON_CLIENT_PREALLOCATE=false      # do not grab the whole GPU memory at start
t0=$(date +%s)
if [ -x /usr/bin/time ]; then
  /usr/bin/time -f "elapsed %E | max RAM %M KB" dolphin run "$CFG" || { echo "ERROR: dolphin failed"; return 1; }
else
  dolphin run "$CFG" || { echo "ERROR: dolphin failed"; return 1; }
  echo "elapsed $(( $(date +%s) - t0 )) s"
fi

fi
echo; echo "---------- 8C. Summary (env: $ENV_PLOT) ----------"
IDIR="$DOL/interferograms"
TC=$(ls "$IDIR"/temporal_coherence_*.tif 2>/dev/null | head -1)
[ -n "$TC" ] || { echo "ERROR: no temporal_coherence file in $IDIR - run step 8 without --summary"; return 1; }
echo "interferograms: $(ls "$IDIR"/*.int.tif 2>/dev/null | wc -l) | closure-phase files: $(ls "$IDIR"/closure_phase_*.tif 2>/dev/null | wc -l)"
activate_env "$ENV_PLOT" || return 1
python - "$TC" "$MASK" "$AOI" <<'PY' || { echo "ERROR in 8C"; return 1; }
import os, sys, warnings
import numpy as np
from osgeo import gdal, osr
warnings.filterwarnings("ignore", category=RuntimeWarning)
gdal.UseExceptions()
tc_path, mask_path, aoi_wkt = sys.argv[1:4]
ds = gdal.Open(tc_path)
tc = ds.ReadAsArray().astype("f4"); gt = ds.GetGeoTransform(); ny, nx = tc.shape
land = gdal.Warp("", mask_path, format="MEM", dstSRS=ds.GetProjection(), width=nx, height=ny, resampleAlg="average",
                 outputBounds=(gt[0], gt[3] + ny * gt[5], gt[0] + nx * gt[1], gt[3])).ReadAsArray() > 0.5
ok = land & np.isfinite(tc) & (tc > 0)
stat = lambda v: f"median {np.median(v):.2f} | >= 0.5: {(v >= 0.5).mean()*100:.1f}% | >= 0.7: {(v >= 0.7).mean()*100:.1f}%"
print(f"grid {nx} x {ny} | pixel {gt[1]:.0f} x {abs(gt[5]):.0f} m")
print("temporal coherence, land of the whole burst:", stat(tc[ok]))
# AOI polygon in the dolphin grid
from shapely import wkt as _wkt
from matplotlib.path import Path as _Path
utm = osr.SpatialReference(); utm.SetFromUserInput(ds.GetProjection())
ll = osr.SpatialReference(); ll.ImportFromEPSG(4326)
for s_ in (utm, ll): s_.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
tr = osr.CoordinateTransformation(ll, utm)
poly = np.array([tr.TransformPoint((x + 540) % 360 - 180, y)[:2] for x, y in _wkt.loads(aoi_wkt).exterior.coords])
XX, YY = np.meshgrid(gt[0] + (np.arange(nx) + 0.5) * gt[1], gt[3] + (np.arange(ny) + 0.5) * gt[5])
inside = _Path(poly).contains_points(np.c_[XX.ravel(), YY.ravel()]).reshape(tc.shape)
if (ok & inside).any(): print("temporal coherence, land inside the AOI:      ", stat(tc[ok & inside]))
import matplotlib; matplotlib.use("Agg"); import matplotlib.pyplot as plt
ext = [gt[0] / 1e3, (gt[0] + gt[1] * nx) / 1e3, (gt[3] + gt[5] * ny) / 1e3, gt[3] / 1e3]
fig, ax = plt.subplots(figsize=(15, 15 * ny * abs(gt[5]) / (nx * gt[1]) + 1.2), constrained_layout=True)
im = ax.imshow(np.where(ok, tc, np.nan), cmap="magma", vmin=0, vmax=1, extent=ext, interpolation="nearest")
ax.plot(poly[:, 0] / 1e3, poly[:, 1] / 1e3, color="#3bd3c9", lw=1.4, label="AOI")
ax.set_facecolor("#dfe6ee"); fig.colorbar(im, ax=ax, shrink=0.85, label="temporal coherence"); ax.legend(loc="upper right")
ax.set_title(f"Temporal coherence (land only) - {os.path.basename(tc_path)}", fontsize=11)
ax.set_xlabel("Easting (km)"); ax.set_ylabel("Northing (km)")
png = os.path.splitext(tc_path)[0] + "_quicklook.png"; fig.savefig(png, dpi=130); print("saved:", png)
PY
echo; echo "===== STEP 8 SUMMARY ====="
echo "dolphin folder: $DOL | config: $CFG"
}

main 2>&1 | tee -a "$W/logs/step8_dolphin_wrapped.log"
exit "${PIPESTATUS[0]}"
