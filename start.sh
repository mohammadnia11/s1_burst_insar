#!/bin/bash
# =====================================================================
#  start.sh - start a project of the s1_burst_insar package
#
#  Put this file in the folder where the project folder should be made, then run:
#      bash start.sh
#  It asks for the project name, makes <this folder>/<name>/ with config.cfg and run.sh
#  (through the package's own new_project.sh), shows which settings to fill in,
#  opens config.cfg in gedit, and prints the next commands.
#  If <name>/config.cfg already exists, your config is kept and only run.sh is rewritten.
# =====================================================================
PKG="${S1_PKG:-/media/insar/DATA1/Kamchatka/COMPASS_Dolphin/code_pakage/s1_burst_insar}"   # the package (fixed)
HERE=$(pwd)

B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'
line() { printf '%s\n' "------------------------------------------------------------------"; }

[ -f "$PKG/new_project.sh" ] || { echo "${R}ERROR:${N} package not found: $PKG (new_project.sh missing)"; exit 1; }

line
echo "${B}s1_burst_insar - new project${N}"
echo "package : $PKG"
echo "here    : $HERE"
line

read -rp "Project name (e.g. Krasheninnikov_ASC): " NAME
NAME=$(echo "$NAME" | xargs)
[[ -n $NAME && $NAME =~ ^[A-Za-z0-9._-]+$ ]] || { echo "${R}ERROR:${N} use letters, digits, . _ - only (no spaces, no /)"; exit 1; }
DEST="$HERE/$NAME"

if [ -f "$DEST/config.cfg" ]; then
  # ---- existing project: keep config.cfg, point run.sh to this package ----
  echo; echo "${Y}$DEST/config.cfg already exists - it is kept as it is.${N}"
  bash "$PKG/new_project.sh" --launcher "$DEST" || exit 1
  # step scripts copied into the project by hand do not work here (they need the package's lib/) -> put aside, not deleted
  OLD=$(cd "$DEST" && ls step*.sh step*_guide.txt kmz_tools.py 2>/dev/null)
  if [ -n "$OLD" ]; then
    mkdir -p "$DEST/_old_copies" && (cd "$DEST" && mv $OLD _old_copies/) \
      && echo "moved copied scripts (not needed, the package runs them) to: $DEST/_old_copies/"
  fi
else
  # ---- new project ----
  echo
  read -rp "Another burst of a site you already processed (e.g. the ascending track)? [y/N]: " A
  if [[ $A =~ ^[Yy] ]]; then
    read -rp "Folder of that project (full path): " SRC
    SRC=$(echo "$SRC" | xargs)
    [ -f "$SRC/config.cfg" ] || { echo "${R}ERROR:${N} no config.cfg in $SRC"; exit 1; }
    bash "$PKG/new_project.sh" "$DEST" --from "$SRC" --no-edit || exit 1
  else
    bash "$PKG/new_project.sh" "$DEST" --no-edit || exit 1
  fi
fi

CFG="$DEST/config.cfg"
val() { grep -m1 -E "^$1=" "$CFG" | cut -d= -f2- | sed -E 's/[[:space:]]+#.*$//; s/^"(.*)"$/\1/'; }
show() { # show <key> <what to write>
  if ! grep -qE "^$1=" "$CFG"; then printf "  %-13s ${Y}%s${N}\n" "$1" "(not in this config)"
  else v=$(val "$1")
    if [ -z "$v" ] && [[ " BURST START END VEL_PERIODS " == *" $1 "* ]]; then printf "  %-13s ${Y}%-28s${N} %s\n" "$1" "auto" "$2"
    elif [ -z "$v" ]; then printf "  %-13s ${R}%-28s${N} %s\n" "$1" "EMPTY - fill in" "$2"
    else printf "  %-13s ${G}%-28s${N} %s\n" "$1" "${v:0:28}" "$2"; fi
  fi
}
report() {
  echo; line
  echo "${B}Fill in now (this project):${N}"
  show SITE       "short name, one word"
  show AOI        "WKT polygon from ASF Vertex, inside \"...\""
  show SUMMIT_LON "summit longitude (empty = AOI centre)"
  show SUMMIT_LAT "summit latitude  (empty = AOI centre)"
  show ORBIT      "ASC or DSC"
  show EVENTS     "name:YYYY-MM-DDTHH:MM (UTC), e.g. quake:2025-07-29T23:24"
  echo
  echo "${B}Found automatically when empty:${N}"
  show BURST      "step 1: burst over the summit (ORBIT)"
  show START      "empty = from 2014-10"
  show END        "empty = until today"
  show VEL_PERIODS "after step 7: from EVENTS"
  echo
  echo "${B}Check (same on this computer for every project):${N}"
  show CONDA_BIN   "output of: which conda (base env)"
  show ENV_COMPASS "conda env of COMPASS"
  show ENV_DOLPHIN "conda env of dolphin"
  show BURST_DB    "opera-burst-bbox-only.sqlite3"
  line
}
report

if command -v gedit >/dev/null 2>&1 && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
  read -rp "Open config.cfg in gedit now? [Y/n]: " A
  if [[ ! $A =~ ^[Nn] ]]; then
    echo "gedit is open - fill in, save, close gedit to come back here"
    gedit "$CFG" 2>/dev/null
    report
  fi
fi

echo
echo "${B}Next:${N}"
echo "  cd $DEST"
echo "  bash run.sh status      # what is done, and the switches"
echo "  bash run.sh 1           # step 1 (then 2, 3 ... one at a time)"
echo "  bash run.sh edit        # open config.cfg again"
echo "Stops to look at the results: after 4 (test CSLC), 6-7 (snow / dates), 9 (reference point -> DOLPHIN_REF_POINT)."
