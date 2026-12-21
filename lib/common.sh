# =====================================================================
#  lib/common.sh - shared part of every step script (sourced, never run on its own)
#
#  Which config is used (first match):
#    1. an argument ending in .cfg          bash step7_select_dates.sh /data/Krash_A/config.cfg
#    2. the environment variable S1_CONFIG
#    3. config.cfg in the current folder    cd /data/Krash_A && bash ~/s1_burst_insar/step7_select_dates.sh
#    4. config.cfg next to the scripts      (old layout: scripts copied into the project folder)
#
#  Folders:
#    W = project folder = folder of the config file. Site results: screening tables, dolphin, logs.
#    D = burst folder   = BURST_DIR, empty = W. Burst data: inventory, safe, orbits, dem, CSLCs, land mask.
#        Several sites (volcanoes) of one burst can share one burst folder; steps 1-5 run once there.
#
#  Keys added after the first version get defaults here, so older config files keep working.
#  BURST may be empty: step 1 then chooses it from the summit and ORBIT and writes it into config.cfg.
#  EVENTS fills the empty event keys (VEL_PERIODS, QC_IFG_PAIRS, IFG_EXPORT_PAIRS, IFG_SEQUENCE): lib/events.py
# =====================================================================

PKG="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
LIB="$PKG/lib"

# ---- arguments: the config file and flags such as --summary ----
S1_ARGS=()
_cfg=""
for _a in "$@"; do
  case "$_a" in
    *.cfg) _cfg=$_a ;;
    *) S1_ARGS+=("$_a") ;;
  esac
done
if [ -z "$_cfg" ]; then
  if [ -n "${S1_CONFIG:-}" ]; then _cfg=$S1_CONFIG
  elif [ -f "$PWD/config.cfg" ]; then _cfg=$PWD/config.cfg
  elif [ -f "$PKG/config.cfg" ]; then _cfg=$PKG/config.cfg
  fi
fi
if [ -z "$_cfg" ] || [ ! -f "$_cfg" ]; then
  echo "ERROR: no config file found${_cfg:+ ($_cfg)}."
  echo "       Run the step inside a project folder that holds config.cfg, or give the config as an argument:"
  echo "         bash $(basename "$0") /path/to/project/config.cfg"
  echo "       A new project folder is made with:  bash $PKG/new_project.sh /path/to/project"
  exit 1
fi
CONFIG=$(readlink -f "$_cfg")
W=$(dirname "$CONFIG")
if grep -q $'\r' "$CONFIG"; then
  echo "ERROR: $CONFIG has Windows line endings. Fix with:  sed -i 's/\r\$//' $CONFIG"; exit 1
fi
# every key of the config is exported, so that the Python parts (e.g. lib/dolphin_options.py) can read it
set -a
# shellcheck disable=SC1090
source "$CONFIG"

# ---- defaults for keys that older config files do not have ----
: "${BURST_DIR:=}"
: "${LANDMASK:=worldcover}"           # worldcover | none
: "${SNOW_SCREENING:=yes}"            # yes | no
: "${MAKE_KMZ:=yes}"                  # yes | no
: "${SEL_START:=}"
: "${SEL_END:=}"
: "${SEL_MONTHS:=}"
: "${SEL_EXCLUDE_DATES:=}"
: "${ENV_PLOT:=$ENV_COMPASS}"
: "${DOLPHIN_SNAPHU_REOPTIMIZE:=no}"
: "${QC_IFG_PAIRS:=}"
: "${VEL_PERIODS:=}"
: "${IFG_EXPORT_PAIRS:=}"
: "${IFG_SEQUENCE:=}"
: "${SNOW_BANDS:=0 500 1000 9000}"
: "${VEL_TCOH_MIN:=0.5}"
: "${VEL_EXCLUDE_DATES:=}"
: "${ORBIT:=}"                         # ASC | DSC: direction for the automatic burst choice of step 1
: "${EVENTS:=}"                        # name:YYYY-MM-DDTHH:MM (UTC) ...: periods and pairs from the events
: "${START:=2014-10-03}"               # empty = from the first Sentinel-1 data
: "${END:=$(date -u +%F)}"             # empty = until today
: "${VEL_MIN_DATES:=5}"
: "${DERAMP:=no}"                     # no | linear | quadratic
: "${DERAMP_TCOH_MIN:=0.7}"
: "${DERAMP_EXCLUDE_KM:=2}"
# dolphin settings that name folders or settings stamps (all other dolphin options: lib/dolphin_options.py)
: "${DOLPHIN_STRIDE_X:=4}"; : "${DOLPHIN_STRIDE_Y:=2}"
: "${DOLPHIN_HALF_WINDOW_X:=11}"; : "${DOLPHIN_HALF_WINDOW_Y:=5}"
: "${DOLPHIN_SHP_METHOD:=glrt}"; : "${DOLPHIN_MINISTACK:=0}"; : "${DOLPHIN_BANDWIDTH:=3}"
: "${DOLPHIN_THREADS:=4}"; : "${DOLPHIN_GPU:=yes}"; : "${DOLPHIN_BLOCK_SHAPE:=auto}"
: "${DOLPHIN_UNWRAP_METHOD:=snaphu}"; : "${DOLPHIN_SNAPHU_TILES:=2 4}"; : "${DOLPHIN_SNAPHU_OVERLAP:=250}"
: "${DOLPHIN_INTERPOLATE:=yes}"; : "${DOLPHIN_ZERO_MASKED:=yes}"
: "${DOLPHIN_TS_METHOD:=L1}"; : "${DOLPHIN_CORR_THRESHOLD:=0.2}"
set +a

# ---- folders and file names ----
if [ -n "$BURST_DIR" ]; then
  case "$BURST_DIR" in /*) ;; *) BURST_DIR="$W/$BURST_DIR" ;; esac
  D=$(readlink -m "$BURST_DIR")
else
  D=$W
fi
BURST=${BURST^^}
TAG="${CSLC_DX}x${CSLC_DY}m"                       # CSLC pixel spacing, e.g. 5x10m
CID="t${BURST,,}"                                  # COMPASS burst ID, e.g. t060_127476_iw1
CSLC_DIR="$D/cslc_${TAG}"
DEM="$D/dem/S1_${BURST}_COP_DEM.tif"
DB="$D/SQLite/$(basename "${BURST_DB:-opera-burst-bbox-only.sqlite3}")"
MASK="$D/masks/landmask_${TAG}.tif"
SCR_D="$D/screening_${TAG}"                        # multilooked stack of step 6 (burst level, shared)
SCR="$W/screening_${TAG}"                          # snow table and date list of this site
DOL="$W/dolphin_${TAG}_st${DOLPHIN_STRIDE_X}x${DOLPHIN_STRIDE_Y}"
TS_RAW="$DOL/timeseries"                           # dolphin time series
TS_DIR=$TS_RAW                                     # time series used by steps 11-13
[ "$DERAMP" = no ] || TS_DIR="$DOL/timeseries_deramped"

# ---- checks that apply to every step ----
_miss=""
for _v in CONDA_BIN POL AOI SITE CSLC_DX CSLC_DY; do [ -n "${!_v:-}" ] || _miss="$_miss $_v"; done
[ -z "$_miss" ] || { echo "ERROR: missing in $CONFIG:$_miss"; echo "       fill them in (in the project folder: bash run.sh edit)"; exit 1; }
ORBIT=${ORBIT^^}; case "$ORBIT" in ASCENDING) ORBIT=ASC ;; DESCENDING) ORBIT=DSC ;; esac
[[ -z $ORBIT || $ORBIT == ASC || $ORBIT == DSC ]] || { echo "ERROR: ORBIT must be ASC or DSC (now '$ORBIT')"; exit 1; }
if [ -z "${BURST:-}" ]; then
  # step 1 (S1_FIND_BURST) and run.sh (S1_RUNNER) work without BURST: step 1 chooses it
  if [ "${S1_FIND_BURST:-}" != yes ] && [ "${S1_RUNNER:-}" != yes ]; then
    echo "ERROR: BURST is empty in $CONFIG - run step 1 first, it chooses the burst from the summit and ORBIT"; exit 1
  fi
  [ -n "$ORBIT" ] || { echo "ERROR: BURST is empty and ORBIT is empty in $CONFIG: set ORBIT=ASC or ORBIT=DSC"
                       echo "       (step 1 then chooses the burst over the summit), or give BURST yourself"; exit 1; }
else
  [[ $BURST =~ ^[0-9]{3}_[0-9]{6}_IW[123]$ ]] || { echo "ERROR: BURST='$BURST' must look like 060_127476_IW1"; exit 1; }
fi
for _v in START END; do
  [[ ${!_v} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "ERROR: $_v must be YYYY-MM-DD or empty (now '${!_v}')"; exit 1; }
done
[[ $SITE =~ ^[A-Za-z0-9_-]+$ ]] || { echo "ERROR: SITE='$SITE' must be one word (letters, digits, _ or -)"; exit 1; }
if [ -n "$BURST" ] && [ -f "$D/burst_id.txt" ] && [ "$(cat "$D/burst_id.txt")" != "$BURST" ]; then
  echo "ERROR: $D holds the data of burst $(cat "$D/burst_id.txt"), but BURST=$BURST in $CONFIG."
  echo "       Start a new project folder for this burst:  bash $PKG/new_project.sh /path/to/new/folder"
  exit 1
fi

# volcano summit (or any target point); empty = centre of the AOI
aoi_centre() {
  echo "$1" | sed 's/[^0-9., -]/ /g' | awk -F, '{
    n = 0
    for (i = 1; i <= NF; i++) { k = split($i, p, " "); if (k < 2) continue; X[++n] = p[1]; Y[n] = p[2] }
    if (n > 1 && X[1] == X[n] && Y[1] == Y[n]) n--
    sx = 0; sy = 0
    for (i = 1; i <= n; i++) { sx += X[i]; sy += Y[i] }
    if (n == 0) exit
    x = sx / n; while (x < -180) x += 360; while (x >= 180) x -= 360
    printf "%.5f %.5f\n", x, sy / n }'
}
SUMMIT_FROM_AOI=no
if [ -z "${SUMMIT_LON:-}" ] || [ -z "${SUMMIT_LAT:-}" ]; then
  read -r SUMMIT_LON SUMMIT_LAT <<< "$(aoi_centre "$AOI")"
  SUMMIT_FROM_AOI=yes
  [ -n "$SUMMIT_LAT" ] || { echo "ERROR: cannot read the AOI polygon: $AOI"; exit 1; }
fi

# ---- keys from EVENTS (lib/events.py; standard-library Python, before any conda env is active) ----
PY0="$(dirname "$CONDA_BIN")/python"; [ -x "$PY0" ] || PY0=$(command -v python3)
EV_GIVEN=("$VEL_PERIODS" "$QC_IFG_PAIRS" "$IFG_EXPORT_PAIRS" "$IFG_SEQUENCE")   # values written in config.cfg
events_py() {   # events_py shell|report
  "$PY0" "$LIB/events.py" "$1" "$EVENTS" "$VEL_MIN_DATES" "$SCR/cslc_selected.txt" \
      "$D/inventory/burst_inventory_${BURST}.csv" "$D/safe" "${EV_GIVEN[@]}"
}
AUTO_KEYS=""; EVENTS_SOURCE=""
if [ -n "$EVENTS" ]; then
  [ -n "$PY0" ] || { echo "ERROR: no python found for lib/events.py (looked for $(dirname "$CONDA_BIN")/python and python3)"; exit 1; }
  _ev=$(events_py shell) || { echo "$_ev"; exit 1; }
  eval "$_ev"
  for _v in $AUTO_KEYS; do export "$_v"; done
fi

# ---- helpers ----
header() {      # header STEP: first lines of every log
  echo "===== STEP $1 | $(date '+%F %T') | project: $W"
  echo "config: $CONFIG"
  [ "$D" != "$W" ] && echo "burst folder (BURST_DIR): $D"
  if [ -n "$AUTO_KEYS" ] && [ "${1%%[!0-9]*}" -ge 8 ] 2>/dev/null; then
    echo "from EVENTS ($EVENTS_SOURCE):"
    for _v in $AUTO_KEYS; do echo "  $_v=${!_v}"; done
  fi
  return 0
}
set_config_key() { # set_config_key KEY VALUE NOTE: write KEY=VALUE   # NOTE into config.cfg (first line of KEY)
  local tmp="$CONFIG.tmp.$$"
  [ -f "$CONFIG.before_auto" ] || cp "$CONFIG" "$CONFIG.before_auto"
  awk -v k="$1" -v v="$2" -v n="$3" '
    !done && index($0, k "=") == 1 { printf "%s=%-22s # %s\n", k, v, n; done = 1; next }
    { print }
    END { if (!done) printf "%s=%-22s # %s\n", k, v, n }' "$CONFIG" > "$tmp" && mv "$tmp" "$CONFIG"
}
has_flag() {    # has_flag --summary
  local f; for f in "${S1_ARGS[@]}"; do [ "$f" = "$1" ] && return 0; done; return 1
}
check_flags() { # check_flags --summary ...  (unknown arguments stop the step)
  local f ok g
  for f in "${S1_ARGS[@]}"; do
    ok=no; for g in "$@"; do [ "$f" = "$g" ] && ok=yes; done
    [ $ok = yes ] || { echo "ERROR: unknown argument '$f' (allowed: ${*:-none}, or a .cfg file)"; exit 1; }
  done
}
activate_env() { # activate_env NAME_OR_PATH
  eval "$("$CONDA_BIN" shell.bash hook)" || { echo "ERROR: cannot run $CONDA_BIN (check CONDA_BIN in config.cfg)"; return 1; }
  conda activate "$1" || { echo "ERROR: conda env '$1' not found (check the ENV_* keys in config.cfg)"; return 1; }
}
need_keys() {   # need_keys VAR ...: stop if a key is empty
  local v miss=""; for v in "$@"; do [ -n "${!v:-}" ] || miss="$miss $v"; done
  [ -z "$miss" ] || { echo "ERROR: missing in $CONFIG:$miss"; return 1; }
}
need_yesno() {  # need_yesno VAR ...
  local v; for v in "$@"; do
    [[ ${!v} == yes || ${!v} == no ]] || { echo "ERROR: $v must be yes or no (now '${!v}')"; return 1; }
  done
}
need_number() { # need_number VAR ...
  local v; for v in "$@"; do
    [[ ${!v} =~ ^-?[0-9]+([.][0-9]+)?$ ]] || { echo "ERROR: $v must be a number (now '${!v}')"; return 1; }
  done
}
copy_burst_db() { # copy the global OPERA burst database into the burst folder once
  [ -f "$DB" ] && return 0
  [ -n "${BURST_DB:-}" ] && [ -f "$BURST_DB" ] || {
    echo "ERROR: BURST_DB not found: ${BURST_DB:-<empty>}"
    echo "       Find a copy with:  find / -name 'opera-burst-bbox-only.sqlite3' 2>/dev/null | head"; return 1; }
  mkdir -p "$(dirname "$DB")" && cp "$BURST_DB" "$DB" && echo "  burst database copied to $DB"
}
compass_args() { # COMPASS options from config.cfg -> CARGS (output grid) and EXARGS (dates to skip)
  [[ $CSLC_DX =~ ^[0-9]+([.][0-9]+)?$ && $CSLC_DY =~ ^[0-9]+([.][0-9]+)?$ ]] \
    || { echo "ERROR: CSLC_DX and CSLC_DY must be numbers (metres)"; return 1; }
  need_yesno CSLC_FLATTEN CSLC_CORRECTIONS || return 1
  CARGS=(-dx "$CSLC_DX" -dy "$CSLC_DY")
  if [ -n "${CSLC_BBOX:-}" ]; then
    local bb
    read -ra bb <<< "$(echo $CSLC_BBOX | awk '{for (i = 1; i <= 4; i += 2) if ($i < -180) $i += 360; print}')"
    [ ${#bb[@]} -eq 4 ] || { echo "ERROR: CSLC_BBOX needs 4 numbers: W S E N"; return 1; }
    CARGS+=(--bbox "${bb[@]}")
  fi
  [ -n "${CSLC_EPSG:-}" ] && CARGS+=(-e "$CSLC_EPSG")
  [ "$CSLC_FLATTEN" = no ] && CARGS+=(-nf)
  [ "$CSLC_CORRECTIONS" = no ] && CARGS+=(-nc)
  EXARGS=()
  if [ -n "${CSLC_EXCLUDE_DATES:-}" ]; then local ex; read -ra ex <<< "$CSLC_EXCLUDE_DATES"; EXARGS=(-exd "${ex[@]}"); fi
  return 0
}
resolve_ref() { # REF_RC="row col" from DOLPHIN_REF_POINT: "row col", "lat lon" (decimal degrees) or auto
  local c="$DOL/qc/reference_candidates.csv" used tcf flag
  if [[ ${DOLPHIN_REF_POINT:-} =~ ^[0-9]+\ [0-9]+$ ]]; then
    REF_RC=$DOLPHIN_REF_POINT
  elif [[ ${DOLPHIN_REF_POINT:-} =~ ^-?[0-9]+\.[0-9]*[\ ,]+-?[0-9]+\.[0-9]*$ ]]; then
    tcf=$(ls "$DOL"/interferograms/temporal_coherence*.tif 2>/dev/null | head -1)
    [ -n "$tcf" ] || { echo "ERROR: DOLPHIN_REF_POINT as lat lon needs the dolphin grid - run step 8 first"; return 1; }
    case "$ENV_PLOT" in */*) flag=-p ;; *) flag=-n ;; esac
    REF_RC=$("$CONDA_BIN" run $flag "$ENV_PLOT" python -c "
import sys; from osgeo import gdal, osr
lat, lon = map(float, sys.argv[2].replace(',', ' ').split()); lon = (lon + 540) % 360 - 180
ds = gdal.Open(sys.argv[1]); gt = ds.GetGeoTransform()
u = osr.SpatialReference(); u.SetFromUserInput(ds.GetProjection()); g = osr.SpatialReference(); g.ImportFromEPSG(4326)
[s.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER) for s in (u, g)]
x, y = osr.CoordinateTransformation(g, u).TransformPoint(lon, lat)[:2]
r, c = int((y - gt[3]) / gt[5]), int((x - gt[0]) / gt[1])
print(r, c) if 0 <= r < ds.RasterYSize and 0 <= c < ds.RasterXSize else print('outside')" "$tcf" "$DOLPHIN_REF_POINT" 2>/dev/null | tail -1)
    [[ $REF_RC =~ ^[0-9]+\ [0-9]+$ ]] || { echo "ERROR: DOLPHIN_REF_POINT ($DOLPHIN_REF_POINT, lat lon) is outside the dolphin grid or could not be read"; return 1; }
    echo "reference point: lat lon $DOLPHIN_REF_POINT -> row col $REF_RC"
  elif [ "${DOLPHIN_REF_POINT:-}" = auto ]; then
    [ -s "$c" ] || { echo "ERROR: DOLPHIN_REF_POINT=auto but $c does not exist - run step 9 first"; return 1; }
    REF_RC=$(awk -F, 'NR == 2 {print $1, $2}' "$c")
    [[ $REF_RC =~ ^[0-9]+\ [0-9]+$ ]] || { echo "ERROR: no candidate in $c - see step 9"; return 1; }
    echo "reference point: auto -> candidate #1 of step 9, row col $REF_RC"
  else
    echo "ERROR: DOLPHIN_REF_POINT must be \"row col\", \"lat lon\" (decimal degrees) or auto (now '${DOLPHIN_REF_POINT:-}')"; return 1
  fi
  used=$(sed -n 's/.*reference=\([0-9]* [0-9]*\).*/\1/p' "$DOL/timeseries/settings.txt" 2>/dev/null)
  if [ "${1:-}" != quiet ] && [ -n "$used" ] && [ "$used" != "$REF_RC" ]; then
    echo "WARNING: the time series of step 10 was inverted with reference $used; this step re-references to $REF_RC."
    echo "         Relative motion is the same; run step 10 again to invert with the new reference."
  fi
  return 0
}
ensure_deramp() { # DERAMP=linear/quadratic: (re)build timeseries_deramped/ when it is missing or out of date
  [ "$DERAMP" = no ] && return 0
  local want
  want="deramp=$DERAMP tcoh=$DERAMP_TCOH_MIN exclude_km=$DERAMP_EXCLUDE_KM aoi=$(printf %s "$AOI" | md5sum | cut -c1-8) ref=$REF_RC"
  want="$want ts=$(cat "$TS_RAW/settings.txt" 2>/dev/null | md5sum | cut -c1-8) dates=$(ls "$TS_RAW"/2*_2*.tif 2>/dev/null | wc -l)"
  if [ "$(cat "$TS_DIR/settings.txt" 2>/dev/null)" = "$want" ]; then
    echo "ramp removal ($DERAMP): $TS_DIR is up to date"; return 0
  fi
  echo; echo "---------- ramp removal (DERAMP=$DERAMP) ----------"
  python "$LIB/deramp.py" "$DOL" "$MASK" "$AOI" "$DERAMP" "$DERAMP_TCOH_MIN" "$DERAMP_EXCLUDE_KM" "$REF_RC" \
      "$VEL_TCOH_MIN" "${KMZ_DIR:-}" "$SITE" "$SUMMIT_LON" "$SUMMIT_LAT" "${QC_ZOOM_KM:-2}" || { echo "ERROR in the ramp removal"; return 1; }
  echo "$want" > "$TS_DIR/settings.txt"
}
find_kmz() {    # KMZ_DIR = folder of kmz_tools.py; empty when MAKE_KMZ=no
  KMZ_DIR=""
  [ "$MAKE_KMZ" = yes ] || return 0
  local d; for d in "$LIB" "$PKG" "$W"; do [ -f "$d/kmz_tools.py" ] && { KMZ_DIR=$d; return 0; }; done
  echo "ERROR: MAKE_KMZ=yes but kmz_tools.py was not found (it should be in $LIB; or set MAKE_KMZ=no)"; return 1
}

# ---- switches ----
[[ $LANDMASK == worldcover || $LANDMASK == none ]] || { echo "ERROR: LANDMASK must be worldcover or none (now '$LANDMASK')"; exit 1; }
need_yesno SNOW_SCREENING MAKE_KMZ || exit 1
[[ $DERAMP =~ ^(no|linear|quadratic)$ ]] || { echo "ERROR: DERAMP must be no, linear or quadratic (now '$DERAMP')"; exit 1; }
