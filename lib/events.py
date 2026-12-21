"""
events.py - keys derived from EVENTS (earthquakes, eruptions ...) and the dates of the stack.

Python standard library only: common.sh runs it before any conda environment is active.

EVENTS="quake:2025-07-29T23:24 eruption:2025-08-03T00:00"     name:YYYY-MM-DDTHH:MM, UTC (seconds and the
                                                               time may be left out; date only = 00:00 UTC)
Dates used: the dates kept by step 7 (screening_*/cslc_selected.txt); before step 7, every date of the
inventory of step 1. The acquisition time of each date comes from the ASF fileID of the inventory
(or the SAFE name), so an event and an image on the same day are ordered by the hour.

For every key that is EMPTY in config.cfg:
  QC_IFG_PAIRS, IFG_EXPORT_PAIRS  the pair around each event: last image before -> first image after
  VEL_PERIODS                     pre-<first event> | <event>-to-<next event> | post-<last event>,
                                  each from its first to its last date; a period with fewer than
                                  VEL_MIN_DATES dates is left out (e.g. one image between two events)
  IFG_SEQUENCE                    last image before the first event -> last image of that year
A key with a value in config.cfg is never changed.

  python events.py shell  <args>   -> shell assignments for common.sh
  python events.py report <args>   -> table for step 7 and run.sh status
args: EVENTS VEL_MIN_DATES selected_list inventory_csv safe_dir VEL_PERIODS QC_IFG_PAIRS IFG_EXPORT_PAIRS IFG_SEQUENCE
"""
import csv, glob, os, re, shlex, sys
from datetime import datetime

mode, events_s, min_dates, sel_f, inv_f, safe_d, vp, qc, ex, sq = sys.argv[1:11]
min_dates = int(float(min_dates or 5))


def fail(msg):
    print("ERROR: " + msg)
    sys.exit(1)


# ---- events ----
events = []
for tok in events_s.split():
    m = re.fullmatch(r"([A-Za-z0-9_-]+):(\d{4}-\d{2}-\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2}))?)?", tok)
    if not m:
        fail(f"EVENTS entry '{tok}' must be name:YYYY-MM-DDTHH:MM (UTC), e.g. quake:2025-07-29T23:24")
    name, d, hh, mm, ss = m.groups()
    t = datetime.strptime(f"{d} {hh or '00'}:{mm or '00'}:{ss or '00'}", "%Y-%m-%d %H:%M:%S")
    events.append((t, name))
events.sort()
if len({n for _, n in events}) != len(events):
    fail("EVENTS: every event needs its own name")

# ---- acquisition times ----
times = {}
if os.path.isfile(inv_f):
    for r in csv.DictReader(open(inv_f)):
        m = re.search(r"_(\d{8}T\d{6})_", r.get("fileID", ""))
        if m: times[m.group(1)[:8]] = datetime.strptime(m.group(1), "%Y%m%dT%H%M%S")
for p in glob.glob(os.path.join(safe_d, "*.SAFE")):
    m = re.search(r"_(\d{8}T\d{6})_", os.path.basename(p))
    if m: times.setdefault(m.group(1)[:8], datetime.strptime(m.group(1), "%Y%m%dT%H%M%S"))

# ---- dates of the stack ----
if os.path.isfile(sel_f) and os.path.getsize(sel_f) > 0:
    src = "dates kept by step 7"
    dates = sorted({re.findall(r"(\d{8})", os.path.basename(l.strip()))[-1] for l in open(sel_f) if l.strip()})
elif os.path.isfile(inv_f):
    src = "all dates of the inventory (step 7 not run yet)"
    dates = sorted({r["date"].replace("-", "") for r in csv.DictReader(open(inv_f))})
else:
    src, dates = "none (step 1 not run yet)", []
no_time = [d for d in dates if d not in times]
acq = [(times.get(d, datetime.strptime(d + "12", "%Y%m%d%H")), d) for d in dates]   # unknown time -> noon

iso = lambda d: f"{d[:4]}-{d[4:6]}-{d[6:]}"
auto, rows = {}, []
if events and dates:
    pairs = []
    for t, name in events:
        before = [a for a in acq if a[0] < t]
        after = [a for a in acq if a[0] > t]
        b, a = (before[-1] if before else None), (after[0] if after else None)
        rows.append((name, t, b, a))
        if b and a: pairs.append(f"{b[1]}_{a[1]}")
    pairs = list(dict.fromkeys(pairs))                         # two events in one gap -> one pair
    if not qc and pairs: auto["QC_IFG_PAIRS"] = " ".join(pairs)
    if not ex and pairs: auto["IFG_EXPORT_PAIRS"] = " ".join(pairs)
    # periods: between consecutive events, from the first image after to the last image before
    edges = [None] + [t for t, _ in events] + [None]
    names = [f"pre-{events[0][1]}"] + [f"{events[k][1]}-to-{events[k + 1][1]}" for k in range(len(events) - 1)] \
            + [f"post-{events[-1][1]}"]
    per, skipped = [], []
    for k, nm in enumerate(names):
        lo, hi = edges[k], edges[k + 1]
        seg = [d for t, d in acq if (lo is None or t > lo) and (hi is None or t < hi)]
        if len(seg) >= min_dates: per.append(f"{nm}:{iso(seg[0])}:{iso(seg[-1])}")
        else: skipped.append(f"{nm} ({len(seg)} date{'s' if len(seg) != 1 else ''})")
    if not vp and per: auto["VEL_PERIODS"] = " ".join(per)
    first_b = rows[0][2]; last_a = rows[-1][3]
    if not sq and first_b and last_a:
        end = [d for _, d in acq if d[:4] == last_a[1][:4] and d >= last_a[1]][-1]
        auto["IFG_SEQUENCE"] = f"{iso(first_b[1])}:{iso(end)}"
else:
    skipped = []

if mode == "shell":
    for k, v in auto.items(): print(f"{k}={shlex.quote(v)}")
    print(f"AUTO_KEYS={shlex.quote(' '.join(auto))}")
    print(f"EVENTS_SOURCE={shlex.quote(src)}")
    sys.exit(0)

# ---- report ----
if not events:
    print("EVENTS is empty - periods and pairs come from config.cfg"); sys.exit(0)
print(f"events (UTC) and the nearest images ({src}, {len(dates)} dates):")
if no_time:
    print(f"  WARNING: acquisition time unknown for {len(no_time)} dates (noon assumed): {' '.join(no_time[:8])}"
          + (" ..." if len(no_time) > 8 else ""))
f = lambda a: f"{a[0]:%Y-%m-%d %H:%M}" if a else "none"
for name, t, b, a in rows:
    gap = f"{(a[0] - b[0]).days} days" if (b and a) else "-"
    hb = f"{(t - b[0]).total_seconds() / 3600:.0f} h before" if b else ""
    ha = f"{(a[0] - t).total_seconds() / 3600:.0f} h after" if a else ""
    print(f"  {name:<12s} {t:%Y-%m-%d %H:%M} | before: {f(b)} ({hb}) | after: {f(a)} ({ha}) | pair "
          f"{(b[1] + '_' + a[1]) if (b and a) else 'none'} ({gap})")
given = {"VEL_PERIODS": vp, "QC_IFG_PAIRS": qc, "IFG_EXPORT_PAIRS": ex, "IFG_SEQUENCE": sq}
for k in given:
    if k in auto: print(f"  {k:<16s} = {auto[k]}   (automatic)")
    elif given[k]: print(f"  {k:<16s} = {given[k]}   (from config.cfg)")
    else: print(f"  {k:<16s} = (empty)")
if skipped: print(f"  periods left out (fewer than VEL_MIN_DATES={min_dates} dates): {', '.join(skipped)}")
