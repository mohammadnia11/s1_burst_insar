#!/bin/bash
# =====================================================================
#  STEP 2 - Copernicus GLO-30 DEM covering the WHOLE burst (+ DEM_PAD)
#  Run inside the project folder:   bash <package>/step2_download_dem.sh   [config.cfg]
#  Needs inventory/burst_bbox_<BURST>.txt from step 1 (part 1A is enough,
#  so it can run in a second terminal while step 1 is still downloading).
#  Writes into the burst folder (BURST_DIR, default = project folder). Details: step2_guide.txt
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$D" || { echo "ERROR: burst folder $D not found - run step 1 first"; exit 1; }
mkdir -p logs dem

main() {
header 2
BB="inventory/burst_bbox_${BURST}.txt"
[ -f "$BB" ] || { echo "ERROR: $BB not found - run step 1 first"; return 1; }
need_keys ENV_DEM DEM_PAD || return 1
activate_env "$ENV_DEM" || return 1
read DW DS DE DN <<< "$(python -c "
import math, sys
p = float(sys.argv[2]); W, S, E, N = map(float, open(sys.argv[1]).read().split())
if W >= 180: W, E = W - 360, E - 360          # footprints unwrapped east of 180 deg -> back to -180..180
f = lambda x: f'{x:.2f}'
print(f(math.floor((W - p) * 100) / 100), f(math.floor((S - p) * 100) / 100),
      f(math.ceil((E + p) * 100) / 100), f(math.ceil((N + p) * 100) / 100))" "$BB" "$DEM_PAD")"
echo "env: $ENV_DEM | burst bbox: $(cat "$BB") | DEM bbox with ${DEM_PAD} deg margin (W S E N): $DW $DS $DE $DN"
awk -v w="$DW" -v e="$DE" 'BEGIN {exit !(w < 180 && e > 180)}' && \
  echo "WARNING: the DEM box crosses the antimeridian (180 deg); sardem and COMPASS may not handle this burst"

if [ -f "$DEM" ]; then
  echo "$DEM already exists - download skipped (delete it to rebuild)"
else
  sardem --bbox $DW $DS $DE $DN --data-source COP --output-format GTiff --output "$DEM" || { echo "ERROR: sardem failed"; return 1; }
fi

echo; echo "---------- checks ----------"
gdalinfo -mm "$DEM" | grep -E "Size is|Pixel Size|Computed Min"
python -c "
import json, subprocess, sys
c = json.loads(subprocess.check_output(['gdalinfo', '-json', sys.argv[1]]))['cornerCoordinates']
W, S, E, N = map(float, open(sys.argv[2]).read().split())
if W >= 180: W, E = W - 360, E - 360
ok = c['upperLeft'][0] <= W and c['lowerRight'][0] >= E and c['lowerRight'][1] <= S and c['upperLeft'][1] >= N
print('DEM upper-left', c['upperLeft'], '| lower-right', c['lowerRight'])
print('DEM covers the whole burst:', ok)" "$DEM" "$BB"

gdaldem hillshade -z 2 "$DEM" dem/_hs_tmp.tif -q
gdal_translate -of PNG -outsize 50% 50% dem/_hs_tmp.tif "${DEM%.tif}_quicklook.png" -q
rm -f dem/_hs_tmp.tif dem/*.aux.xml
echo; echo "===== STEP 2 SUMMARY ====="
ls -lh dem/
}

main 2>&1 | tee -a "$D/logs/step2_download_dem.log"
exit "${PIPESTATUS[0]}"
