#!/bin/bash
# =====================================================================
#  STEP 5 - COMPASS for every date of the burst (geocoded CSLC stack)
#    5A checks: patch, burst database, settings, disk space, RAM
#    5B runconfigs and run files (s1_geocode_stack.py, absolute paths)
#    5C run files in parallel, in this terminal (NJOBS dates at a time)
#    5D summary and list of failed dates
#  Run inside the project folder:   bash <package>/step5_compass_stack.sh   [config.cfg]
#  Needs steps 1-3 (step 4 is optional). Works in the burst folder (BURST_DIR). Details: step5_guide.txt
#  Output folder is named after the pixel spacing, e.g. cslc_5x10m/.
#  Safe to run again: finished dates are skipped, failed ones are retried.
# =====================================================================
set -o pipefail
source "$(dirname "$(readlink -f "$0")")/lib/common.sh" "$@" || exit 1
check_flags
cd "$D" || { echo "ERROR: burst folder $D not found - run step 1 first"; exit 1; }
compass_args || exit 1
mkdir -p logs "$CSLC_DIR/done" "$CSLC_DIR/logs"
CSLC_NAME=$(basename "$CSLC_DIR")

run_one() {   # one run file -> one CSLC; prints a single OK/SKIP/FAIL line
  f=$1; n=$(basename "$f" .sh); d=$(echo "$n" | cut -d_ -f2)
  flag="$CSLC_DIR/done/$d.done"
  if [ -f "$flag" ] && ls "$CSLC_DIR/$CID/$d/"*.h5 >/dev/null 2>&1; then echo "SKIP $d"; return 0; fi
  rm -f "$flag"; t0=$(date +%s)
  if sh "$f" > "$CSLC_DIR/logs/$n.log" 2>&1 && ls "$CSLC_DIR/$CID/$d/"*.h5 >/dev/null 2>&1; then
    touch "$flag"; echo "OK   $d  $(( $(date +%s) - t0 )) s"
  else
    echo "FAIL $d  (see $CSLC_NAME/logs/$n.log)"
  fi
}
export -f run_one; export CID CSLC_DIR CSLC_NAME

main() {
header 5
for x in safe orbits; do [ -d "$x" ] || { echo "ERROR: $D/$x not found - run steps 1-3 first"; return 1; }; done
[ -f "$DEM" ] || { echo "ERROR: $DEM not found - run step 2 first"; return 1; }
need_keys ENV_COMPASS BURST_DB NJOBS NTHREADS || return 1
activate_env "$ENV_COMPASS" || return 1

echo; echo "---------- 5A. Checks ----------"
copy_burst_db || return 1
python "$LIB/compass_patch.py" || return 1
echo "  output folder: $CSLC_DIR | COMPASS options: ${CARGS[*]} ${EXARGS[*]}"
stamp="$CSLC_DIR/compass_settings.txt"
if [ -f "$stamp" ] && [ "$(cat "$stamp")" != "${CARGS[*]}" ]; then
  echo "ERROR: $CSLC_DIR/ was made with other COMPASS settings: $(cat "$stamp")"
  echo "       now: ${CARGS[*]}"
  echo "       Put the old settings back in config.cfg, or delete $CSLC_DIR/ to start again."
  return 1
fi
echo "${CARGS[*]}" > "$stamp"
nsafe=$(find safe -maxdepth 1 -name "*.SAFE" | wc -l)
ndone=$(ls "$CSLC_DIR"/done/*.done 2>/dev/null | wc -l)
scale=$(awk -v x="$CSLC_DX" -v y="$CSLC_DY" 'BEGIN {print 50 / (x * y)}')    # relative to 5 x 10 m
mb=$(awk -v s="$scale" 'BEGIN {printf "%d", 260 * s}')
need_gb=$(( (nsafe - ndone) * mb / 1024 + 1 ))
free_gb=$(df -BG --output=avail . | tail -1 | tr -dc 0-9)
ram_gb=$(free -g | awk '/^Mem:/ {print $7}')
echo "  SAFE: $nsafe | already done: $ndone | ~${mb} MB per CSLC (whole burst) | disk needed ~${need_gb} GB, free ${free_gb} GB"
echo "  CPU cores: $(nproc) | RAM available: ${ram_gb} GB | NJOBS=$NJOBS x NTHREADS=$NTHREADS"
[ "$free_gb" -gt "$need_gb" ] || { echo "ERROR: not enough disk space"; return 1; }
awk -v s="$scale" -v n="$NJOBS" -v r="$ram_gb" 'BEGIN {g = n * 6 * (s > 1 ? s : 1); if (g > r) printf "  WARNING: ~%d GB RAM needed for %d jobs - consider a smaller NJOBS\n", g, n}'
[ -n "$CSLC_BBOX" ] && echo "  (CSLC_BBOX is set: real size and time will be smaller than these estimates)"
echo "  estimated time: ~$(awk -v n=$((nsafe - ndone)) -v s="$scale" -v j="$NJOBS" 'BEGIN {printf "%d", n * 90 * s / j / 60 + 1}') min"

echo; echo "---------- 5B. Runconfigs and run files ----------"
s1_geocode_stack.py -s "$D/safe" -o "$D/orbits" -d "$DEM" --unzipped \
    -b "$CID" --burst-db-file "$DB" -w "$CSLC_DIR" "${CARGS[@]}" "${EXARGS[@]}" \
    > "$CSLC_DIR/logs/geocode_stack_setup.log" 2>&1 \
    || { echo "ERROR: s1_geocode_stack.py failed - see $CSLC_DIR/logs/geocode_stack_setup.log"; return 1; }
nrun=$(ls "$CSLC_DIR"/run_files/*.sh 2>/dev/null | wc -l)
nex=$(( ${#EXARGS[@]} > 0 ? ${#EXARGS[@]} - 1 : 0 ))
echo "  run files: $nrun (SAFE $nsafe, excluded dates $nex)"
[ "$nrun" -eq $(( nsafe - nex )) ] || echo "  WARNING: unexpected number of run files - see $CSLC_DIR/logs/geocode_stack_setup.log"

echo; echo "---------- 5C. COMPASS, $NJOBS dates at a time (Ctrl+C stops all; run again to continue) ----------"
export OMP_NUM_THREADS=$NTHREADS
t0=$(date +%s)
ls "$CSLC_DIR"/run_files/*.sh | xargs -P "$NJOBS" -I{} bash -c 'run_one "$1"' _ {} | tee "$CSLC_DIR/logs/run_status.log"
el=$(( $(date +%s) - t0 ))

echo; echo "===== STEP 5 SUMMARY ====="
st="$CSLC_DIR/logs/run_status.log"
nok=$(grep -c '^OK' "$st"); nskip=$(grep -c '^SKIP' "$st"); nfail=$(grep -c '^FAIL' "$st")
grep '^FAIL' "$st" | awk '{print $2}' | sort > "$CSLC_DIR/logs/failed_dates.txt"
nh5=$(find "$CSLC_DIR/$CID" -name "*.h5" 2>/dev/null | wc -l)
echo "this run: OK $nok | SKIP $nskip | FAIL $nfail | time $(( el / 3600 )) h $(( el % 3600 / 60 )) min"
echo "CSLC in $CSLC_NAME/: $nh5 (run files $nrun) | total size: $(du -sh "$CSLC_DIR/$CID" 2>/dev/null | cut -f1)"
if [ "$nfail" -gt 0 ]; then
  echo "failed dates ($CSLC_DIR/logs/failed_dates.txt): $(tr '\n' ' ' < "$CSLC_DIR/logs/failed_dates.txt")"
  echo "Run step 5 again to retry them. A date that always fails can go into CSLC_EXCLUDE_DATES."
  return 1
fi
}

main 2>&1 | tee -a "$D/logs/step5_compass_stack.log"
exit "${PIPESTATUS[0]}"
