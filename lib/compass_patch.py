"""Single-burst patch for COMPASS (used by steps 4 and 5; safe to run many times).

COMPASS opens all three subswaths of a SAFE, but a burst2safe SAFE holds only one.
The patch makes COMPASS loop only over subswaths that have measurement TIFFs
(full SAFEs behave as before). Each changed file gets a .orig backup. Nothing is installed.
Run inside the COMPASS env:   python compass_patch.py          (patch if needed)
                              python compass_patch.py --check  (only report, exit 1 if missing)
"""
import os
import shutil
import sys

import compass

HELPER = '''

def _available_subswaths(safe_path):
    """Subswaths (1-3) that have measurement TIFFs; full list for zips/unknown."""
    import glob as _g, os as _o
    if _o.path.isdir(safe_path):
        found = [n for n in (1, 2, 3)
                 if _g.glob(_o.path.join(safe_path, "measurement", f"*-iw{n}-*"))]
        if found:
            return found
    return [1, 2, 3]
'''
root = os.path.dirname(compass.__file__)
jobs = [
    (os.path.join(root, "s1_geocode_stack.py"),
     "from s1reader.s1_orbit import get_orbit_file_from_dir, _parse_safe_filename\n",
     "        for subswath in i_subswath:\n",
     "        for subswath in _available_subswaths(zip_file):\n"),
    (os.path.join(root, "utils", "runconfig.py"),
     "from s1reader.s1_reader import load_bursts\n",
     "        i_subswaths = [1, 2, 3]\n",
     "        i_subswaths = _available_subswaths(safe_file)\n"),
]
check_only = "--check" in sys.argv
missing = 0
for path, anchor, old, new in jobs:
    txt = open(path).read()
    if "_available_subswaths" in txt:
        print("  single-burst patch: already applied in", path)
        continue
    if check_only:
        print("  single-burst patch: MISSING in", path)
        missing += 1
        continue
    if txt.count(anchor) != 1 or txt.count(old) != 1:
        sys.exit(f"ERROR: COMPASS code differs from the expected version - patch anchor not found in {path}")
    shutil.copy2(path, path + ".orig")
    open(path, "w").write(txt.replace(anchor, anchor + HELPER, 1).replace(old, new, 1))
    print("  single-burst patch: applied in", path, "(backup: .orig)")
sys.exit(1 if missing else 0)
