#!/bin/bash
# =====================================================================
#  Run several steps one after the other, or show what is done in a project
#  (in a project folder, run.sh calls this script with the project's config.cfg)
#    bash run.sh 1-5            steps 1 to 5 (stops at the first error)
#    bash run.sh 6 7            steps 6 and 7
#    bash run.sh 10 --summary   options go to the steps that have them:
#                               --summary (8, 10), --sequence (12), --periods (13)
#    bash run.sh status         what is done in this project, and the switches
#    bash run.sh edit           open config.cfg in gedit
#  Without run.sh:  bash <package>/run_steps.sh /path/to/project/config.cfg 1-5
#  Everything runs in this terminal, in the foreground. Each step writes its own log in logs/.
#  Usual stops to look at the results: after 6 (snow_screening.png -> SEL_* thresholds),
#  after 7 (date_selection.png), after 9 (qc_*.png -> DOLPHIN_REF_POINT).
# =====================================================================
set -o pipefail
S1_RUNNER=yes          # BURST may still be empty: step 1 chooses it
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
[ ${#S1_ARGS[@]} -gt 0 ] || { sed -n '3,15p' "$0" | sed 's/^# \{0,2\}//'; exit 1; }

status() {
  local n ok
  line() { printf "  %-3s %-34s %s\n" "$1" "$2" "$3"; }
  cnt() { ls -d $1 2>/dev/null | wc -l; }
  echo "project: $W"; [ "$D" != "$W" ] && echo "burst folder: $D"
  echo "site $SITE | burst ${BURST:-(empty: step 1 chooses it, ORBIT=$ORBIT)} | $POL | $START -> $END | summit $SUMMIT_LON $SUMMIT_LAT"
  echo "switches: LANDMASK=$LANDMASK | SNOW_SCREENING=$SNOW_SCREENING | MAKE_KMZ=$MAKE_KMZ | DERAMP=$DERAMP | DOLPHIN_GPU=${DOLPHIN_GPU:-?} | DOLPHIN_REF_POINT=${DOLPHIN_REF_POINT:-?}"
  if [ -n "$EVENTS" ]; then echo; events_py report | sed 's/^/  /'; fi
  echo
  n=$(cnt "$D/safe/*.SAFE"); ok=$( [ -f "$D/inventory/burst_inventory_${BURST}.csv" ] && echo "of $(( $(wc -l < "$D/inventory/burst_inventory_${BURST}.csv") - 1 )) on ASF" )
  line 1 "SAFE downloaded" "$n $ok"
  line 2 "DEM" "$( [ -f "$DEM" ] && echo done || echo - )"
  line 3 "orbit files" "$(cnt "$D/orbits/*.EOF")$( [ -s "$D/logs/step3_missing_orbits.txt" ] && echo " (some SAFE without orbit)")"
  line 4 "COMPASS test (optional)" "$( ls "$D"/compass_test/pair_*_check.png >/dev/null 2>&1 && echo done || echo - )"
  line 5 "CSLC" "$(cnt "$CSLC_DIR/$CID/2*/*.h5") in $(basename "$CSLC_DIR")$( [ -s "$CSLC_DIR/logs/failed_dates.txt" ] && echo " (failed dates: $(tr '\n' ' ' < "$CSLC_DIR/logs/failed_dates.txt"))")"
  line 6 "mask ($LANDMASK)" "$( [ -f "$MASK" ] && echo "done ($(cat "${MASK%.tif}.settings" 2>/dev/null))" || echo - )"
  if [ "$SNOW_SCREENING" = yes ]; then line 6 "snow screening" "$( [ -f "$SCR/snow_screening.csv" ] && echo done || echo - )"
  else line 6 "snow screening" "off"; fi
  line 7 "selected dates" "$( [ -f "$SCR/cslc_selected.txt" ] && echo "$(grep -c . "$SCR/cslc_selected.txt")" || echo - )"
  line 8 "dolphin interferograms" "$(cnt "$DOL/interferograms/*.int.tif") in $(basename "$DOL")"
  line 9 "reference candidates" "$( [ -s "$DOL/qc/reference_candidates.csv" ] && echo "$(( $(wc -l < "$DOL/qc/reference_candidates.csv") - 1 ))" || echo - )"
  line 10 "unwrapped / time series" "$(cnt "$DOL/unwrapped/*.unw.tif") / $(cnt "$DOL/timeseries/2*_2*.tif")$( [ -f "$DOL/timeseries/velocity.tif" ] && echo " + velocity")"
  [ "$DERAMP" = no ] || line 10 "ramp removed ($DERAMP)" "$(cnt "$TS_DIR/2*_2*.tif") dates in $(basename "$TS_DIR")"
  line 11 "period velocities" "$(cnt "$DOL/velocity_periods*/velocity_[!s]*_mm_yr.tif")"
  line 12 "exported interferograms" "$(ls -d "$DOL"/ifg_2* "$DOL"/ifg_sequence_* 2>/dev/null | wc -l) folders"
  line 13 "MintPy" "$(ls -d "$DOL"/mintpy_* 2>/dev/null | xargs -r -n1 basename | tr '\n' ' ')"
}

if [ "${S1_ARGS[0]}" = status ]; then status; exit 0; fi
if [ "${S1_ARGS[0]}" = edit ]; then gedit "$CONFIG" 2>/dev/null; exit 0; fi

STEPS=(); FLAGS=()
declare -A TAKES=([--summary]="8 10" [--sequence]="12" [--periods]="13")   # step options and the steps that have them
for a in "${S1_ARGS[@]}"; do
  if [[ $a == --* ]]; then
    [ -n "${TAKES[$a]:-}" ] || { echo "ERROR: unknown option '$a' (known: ${!TAKES[*]})"; exit 1; }
    FLAGS+=("$a")
  elif [[ $a =~ ^([0-9]+)-([0-9]+)$ ]]; then
    for ((i = BASH_REMATCH[1]; i <= BASH_REMATCH[2]; i++)); do STEPS+=("$i"); done
  elif [[ $a =~ ^[0-9]+$ ]]; then STEPS+=("$a")
  else echo "ERROR: '$a' is not a step number, a range (e.g. 1-5) or 'status'"; exit 1; fi
done
for s in "${STEPS[@]}"; do
  f=$(ls "$PKG"/step${s}_*.sh 2>/dev/null | head -1)
  [ -n "$f" ] || { echo "ERROR: there is no step $s"; exit 1; }
done
for g in "${FLAGS[@]}"; do
  ok=no; for s in "${STEPS[@]}"; do [[ " ${TAKES[$g]} " == *" $s "* ]] && ok=yes; done
  [ $ok = yes ] || { echo "ERROR: $g is an option of step(s) ${TAKES[$g]} only"; exit 1; }
done
echo "steps: ${STEPS[*]}${FLAGS:+ | options: ${FLAGS[*]}} | config: $CONFIG"
for s in "${STEPS[@]}"; do
  f=$(ls "$PKG"/step${s}_*.sh | head -1)
  opts=(); for g in "${FLAGS[@]}"; do [[ " ${TAKES[$g]} " == *" $s "* ]] && opts+=("$g"); done
  echo; echo "################ $(basename "$f") ${opts[*]} ################"
  bash "$f" "$CONFIG" "${opts[@]}" || { echo; echo "STOPPED: step $s failed (see the messages above and $(basename "$f" .sh).log)"; exit 1; }
done
echo; echo "finished steps: ${STEPS[*]}"
