#!/bin/bash
# =====================================================================
#  Make a new project folder: config.cfg + run.sh, then open config.cfg in gedit
#
#  bash new_project.sh <name>
#       new region. <name> is a folder name (made in the current folder) or a full path.
#       config.cfg starts from examples/default.cfg (your usual settings): computer, technical and
#       dolphin settings are kept; burst, site and event keys are cleared for you to fill in.
#  bash new_project.sh <name> --from <project folder | config.cfg | name of a file in examples/>
#       another burst of the same site (e.g. the ascending track): the site (SITE, AOI, summit,
#       periods) is kept as well; only the burst-specific keys are cleared.
#  bash new_project.sh <name> --from <project folder> --same-burst
#       a second site on the SAME burst: BURST is kept and BURST_DIR points to the old burst folder
#       (its CSLCs are reused, start at step 6); SITE, AOI and summit are cleared.
#  bash new_project.sh <name> --empty         start from the bare config_template.cfg
#  Add --no-edit to skip gedit.
#
#  bash new_project.sh --launcher <project folder>
#       (re)write run.sh of an existing project, e.g. after moving the package
#  bash new_project.sh --upgrade <project>/config.cfg
#       rewrite an older config.cfg in the current layout; values kept, new keys get defaults (backup made)
#
#  In the project folder afterwards:   bash run.sh status | bash run.sh 1-5 | bash run.sh edit
# =====================================================================
set -o pipefail
PKG="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
TPL="$PKG/config_template.cfg"
DEF="$PKG/examples/default.cfg"
[ -f "$TPL" ] || { echo "ERROR: $TPL not found"; exit 1; }

usage() { sed -n '3,25p' "$0" | sed 's/^# \{0,2\}//'; exit 1; }

# merge TEMPLATE SOURCE "KEYS TO RESET": template layout, values of SOURCE, except the reset keys
merge() {
  local tpl=$1 src=$2 reset=" $3 " vals
  vals=$( (source "$src" >/dev/null 2>&1
           for k in $(grep -oE '^[A-Z][A-Z0-9_]*=' "$src" | tr -d '=' | sort -u); do printf '%s\t%s\n' "$k" "${!k}"; done) )
  awk -v reset="$reset" -v srcname="$src" '
    FNR == NR { i = index($0, "\t"); if (i < 2) next; k = substr($0, 1, i - 1); v[k] = substr($0, i + 1); have[k] = 1; next }
    {
      if (match($0, /^[A-Z][A-Z0-9_]*=/)) {
        k = substr($0, 1, RLENGTH - 1); intpl[k] = 1
        if ((k in have) && index(reset, " " k " ") == 0) {
          rest = substr($0, RLENGTH + 1); c = ""
          if (match(rest, /[ \t]+#.*/)) { c = substr(rest, RSTART); sub(/^[ \t]+/, "", c) }
          print fmt(k, v[k], c); next
        }
      }
      print
    }
    END {
      n = 0
      for (k in have) if (!(k in intpl) && index(reset, " " k " ") == 0) {
        if (n++ == 0) printf "\n# ---------- keys copied from %s that the template does not have ----------\n", srcname
        print fmt(k, v[k], "")
      }
    }
    function fmt(k, val, c,   q, line, pad) {
      q = val
      if (val != "" && val ~ /[^A-Za-z0-9_.\/:+,@%=-]/) {
        gsub(/\\/, "\\\\", q); gsub(/"/, "\\\"", q); gsub(/\$/, "\\$", q); gsub(/`/, "\\`", q); q = "\"" q "\""
      }
      line = k "=" q
      if (c != "") { pad = 28 - length(line); if (pad < 1) pad = 1; line = line sprintf("%" pad "s", "") c }
      return line
    }' <(printf '%s\n' "$vals") "$tpl"
}

launcher() { # launcher <project folder>: write run.sh that calls this package
  cat > "$1/run.sh" <<EOF
#!/bin/bash
# Launcher of this project, written by new_project.sh. It runs the steps of the package below for this project:
#   bash run.sh status          what is done, and the switches
#   bash run.sh 1-5             steps 1 to 5 (stops at the first error)
#   bash run.sh 12 --sequence   one step with its option (--summary for 8/10, --sequence for 12, --periods for 13)
#   bash run.sh edit            open config.cfg in gedit
PKG="$PKG"
[ -d "\$PKG" ] || { echo "ERROR: package not found: \$PKG"; echo "  moved? run:  bash <package>/new_project.sh --launcher \$(dirname "\$(readlink -f "\$0")")"; exit 1; }
exec bash "\$PKG/run_steps.sh" "\$(dirname "\$(readlink -f "\$0")")/config.cfg" "\$@"
EOF
  chmod +x "$1/run.sh"
}

find_src() { # project folder, config file, or a name in examples/
  local a=$1 m
  if [ -d "$a" ] && [ -f "$a/config.cfg" ]; then readlink -f "$a/config.cfg"; return; fi
  if [ -f "$a" ]; then readlink -f "$a"; return; fi
  for m in "$PKG/examples/$a" "$PKG/examples/$a.cfg"; do [ -f "$m" ] && { echo "$m"; return; }; done
  m=$(ls "$PKG"/examples/*"$a"*.cfg 2>/dev/null | head -1); [ -n "$m" ] && echo "$m"
}

case "${1:-}" in
  --upgrade)
    CFG=$(readlink -f "${2:-}" 2>/dev/null); [ -f "$CFG" ] || usage
    BAK="$CFG.bak_$(date +%Y%m%d_%H%M%S)"
    cp "$CFG" "$BAK" || exit 1
    merge "$TPL" "$BAK" "" > "$CFG.tmp" && mv "$CFG.tmp" "$CFG" || { echo "ERROR: upgrade failed, $CFG unchanged"; rm -f "$CFG.tmp"; exit 1; }
    echo "upgraded: $CFG   (backup: $BAK)"
    echo "keys that were not in the old file now have their defaults:"
    for k in $(grep -oE '^[A-Z][A-Z0-9_]*=' "$CFG" | tr -d '='); do grep -qE "^$k=" "$BAK" || printf '  %s' "$k"; done; echo
    [ -f "$(dirname "$CFG")/run.sh" ] || { launcher "$(dirname "$CFG")"; echo "written: $(dirname "$CFG")/run.sh"; }
    exit 0 ;;
  --launcher)
    P=$(readlink -f "${2:-.}"); [ -f "$P/config.cfg" ] || { echo "ERROR: no config.cfg in $P"; exit 1; }
    launcher "$P"; echo "written: $P/run.sh  (package: $PKG)"; exit 0 ;;
  ""|--*) usage ;;
esac

DEST=$(readlink -m "$1"); shift
SRC=""; SAME=no; EMPTY=no; EDIT=yes
while [ $# -gt 0 ]; do
  case "$1" in
    --from) [ -n "${2:-}" ] || usage; SRC=$(find_src "$2"); [ -n "$SRC" ] || { echo "ERROR: '$2' is not a project folder, a config file or a file in $PKG/examples"; exit 1; }; shift 2 ;;
    --same-burst) SAME=yes; shift ;;
    --empty) EMPTY=yes; shift ;;
    --no-edit) EDIT=no; shift ;;
    *) echo "ERROR: unknown argument '$1'"; usage ;;
  esac
done
[ -f "$DEST/config.cfg" ] && { echo "ERROR: $DEST/config.cfg already exists - nothing changed"; exit 1; }
[ $SAME = yes ] && [ -z "$SRC" ] && { echo "ERROR: --same-burst needs --from <first project folder>"; exit 1; }
mkdir -p "$DEST" || exit 1

# keys of the burst (and of its dates: the event pairs, periods and sequence depend on the track's dates)
BURST_KEYS="BURST ORBIT BURST_DIR TEST_DATE1 TEST_DATE2 CSLC_EXCLUDE_DATES SEL_EXCLUDE_DATES DOLPHIN_REF_POINT QC_IFG_PAIRS IFG_EXPORT_PAIRS VEL_EXCLUDE_DATES VEL_PERIODS IFG_SEQUENCE"
SITE_KEYS="SITE AOI SUMMIT_LON SUMMIT_LAT EVENTS START END CSLC_BBOX DOLPHIN_BOUNDS_WKT"
if [ $EMPTY = yes ] || { [ -z "$SRC" ] && [ ! -f "$DEF" ]; }; then
  cp "$TPL" "$DEST/config.cfg"; FROM="config_template.cfg"; CLEARED="(empty template)"
elif [ -z "$SRC" ]; then
  merge "$TPL" "$DEF" "$BURST_KEYS $SITE_KEYS" > "$DEST/config.cfg" || exit 1
  FROM="examples/default.cfg"; CLEARED="$BURST_KEYS $SITE_KEYS"
elif [ $SAME = no ]; then
  merge "$TPL" "$SRC" "$BURST_KEYS" > "$DEST/config.cfg" || exit 1
  FROM="$SRC"; CLEARED="$BURST_KEYS"
else
  OLD_D=$( (source "$SRC" >/dev/null 2>&1; d=${BURST_DIR:-$(dirname "$SRC")}; case "$d" in /*) ;; *) d="$(dirname "$SRC")/$d" ;; esac; readlink -m "$d") )
  CLEARED="BURST_DIR SITE AOI SUMMIT_LON SUMMIT_LAT DOLPHIN_REF_POINT SEL_EXCLUDE_DATES DOLPHIN_BOUNDS_WKT"
  merge "$TPL" "$SRC" "$CLEARED" | sed "s#^BURST_DIR=.*#BURST_DIR=$OLD_D   \# burst data of the first site (steps 1-5 already done there)#" > "$DEST/config.cfg" || exit 1
  FROM="$SRC (same burst, data in $OLD_D)"
fi
launcher "$DEST"

echo "new project : $DEST"
echo "config from : $FROM"
echo "cleared     : $CLEARED"
echo
if [ $SAME = yes ]; then
  echo "fill in: SITE, AOI, SUMMIT_LON/LAT (and EVENTS); keep LANDMASK / MASK_* as in the first project; then start at step 6 (bash run.sh 6)"
elif [ -z "$SRC" ]; then
  echo "fill in: SITE, AOI, SUMMIT_LON/LAT, ORBIT (ASC or DSC) and EVENTS (name:YYYY-MM-DDTHH:MM, UTC)"
  echo "         BURST, START, END, periods and event pairs are then found automatically"
  echo "         check the switches (section 2) and the season settings (section 3) for this region"
else
  echo "fill in: ORBIT (the other track: ASC or DSC); BURST, periods and event pairs are found again for this track"
fi
if [ $EDIT = yes ] && command -v gedit >/dev/null 2>&1 && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
  echo; echo "opening config.cfg in gedit - save and close gedit to come back here"
  gedit "$DEST/config.cfg" 2>/dev/null
fi
echo
echo "next:  cd $DEST"
echo "       bash run.sh status"
echo "       bash run.sh 1"
