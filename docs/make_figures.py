#!/usr/bin/env python3
"""Draw the two README figures of s1_burst_insar, each in a light and a dark version.

    python3 docs/make_figures.py

Writes docs/img/pipeline-light.svg, pipeline-dark.svg, events-light.svg and events-dark.svg.
Standard library only. To change the step overview, edit the STAGES table below.
"""
from pathlib import Path

OUT = Path(__file__).resolve().parent / "img"
SANS = "-apple-system, BlinkMacSystemFont, 'Segoe UI', 'Noto Sans', Helvetica, Arial, sans-serif"
MONO = "ui-monospace, SFMono-Regular, 'SF Mono', Menlo, Consolas, 'Liberation Mono', monospace"

# stage colours: (light theme, dark theme)
HUE = {
    "blue": ("#1f5fbf", "#79a8ff"),
    "violet": ("#6a3fc1", "#b49cff"),
    "teal": ("#0b7a70", "#4fd1c0"),
    "amber": ("#9a5a00", "#f0b04a"),
    "rose": ("#b0306a", "#ff8fbf"),
}
THEME = {
    "light": dict(bg="#ffffff", fg="#1f2328", muted="#59636e", line="#d0d7de", card="#ffffff",
                  dot="#57606a", event="#cf222e", focal="#0969da", badge_text="#ffffff"),
    "dark": dict(bg="#0d1117", fg="#e6edf3", muted="#9198a1", line="#3d444d", card="#161b22",
                 dot="#9198a1", event="#ff7b72", focal="#58a6ff", badge_text="#0d1117"),
}

# step overview: stage name, step range, colour, [(step, title, subtitle, flag)]
# flag: "look" = stop and check the figures, "opt" = optional step
STAGES = [
    ("DATA", "steps 1–3", "blue", [
        (1, "Burst download", "all dates, one burst · ASF", ""),
        (2, "DEM", "GLO-30, ellipsoid heights", ""),
        (3, "Precise orbits", "POEORB or RESORB per date", "")]),
    ("SLC STACK", "steps 4–5", "violet", [
        (4, "COMPASS test", "two dates · time and RAM", "opt"),
        (5, "Geocoded SLC stack", "all dates · COMPASS", "")]),
    ("DATES", "steps 6–7", "teal", [
        (6, "Land mask + snow", "WorldCover · snow tests", "look"),
        (7, "Date selection", "thresholds → dolphin list", "look")]),
    ("DOLPHIN", "steps 8–10", "amber", [
        (8, "Phase linking", "wrapped interferograms", ""),
        (9, "QC + reference point", "reference candidates · QC", "look"),
        (10, "Unwrap + time series", "SNAPHU · LOS velocity", "")]),
    ("PRODUCTS", "steps 11–13", "rose", [
        (11, "Velocity per period", "GeoTIFF · PNG · KMZ", ""),
        (12, "Interferogram export", "six layers per pair", ""),
        (13, "MintPy export", "HDF5 for all MintPy tools", "")]),
]


def esc(s):
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def mix(c1, c2, t):
    """colour with share t of c1 and 1 - t of c2"""
    a = [int(c1[i:i + 2], 16) for i in (1, 3, 5)]
    b = [int(c2[i:i + 2], 16) for i in (1, 3, 5)]
    return "#" + "".join(f"{round(x * t + y * (1 - t)):02x}" for x, y in zip(a, b))


def text(x, y, s, size, fill, weight=400, anchor="start", family=SANS, ls=None):
    extra = f' letter-spacing="{ls}"' if ls else ""
    return (f'<text x="{x:.1f}" y="{y:.1f}" font-family="{family}" font-size="{size}" font-weight="{weight}" '
            f'fill="{fill}" text-anchor="{anchor}"{extra}>{esc(s)}</text>')


def svg(w, h, title, desc, body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}" width="{w}" height="{h}" '
            f'role="img" aria-labelledby="t d">\n<title id="t">{esc(title)}</title>\n<desc id="d">{esc(desc)}</desc>\n'
            + "\n".join(body) + "\n</svg>\n")


def eye(cx, cy, color):
    return (f'<g transform="translate({cx:.1f},{cy:.1f})" fill="none" stroke="{color}" stroke-width="1.6" '
            f'stroke-linejoin="round"><path d="M-9 0 C-5.5 -6.2 5.5 -6.2 9 0 C5.5 6.2 -5.5 6.2 -9 0 Z"/>'
            f'<circle r="2.7" fill="{color}" stroke="none"/></g>')


def pipeline(theme):
    T, k = THEME[theme], (0 if theme == "light" else 1)
    W, x_rail, x_lab, x0, cw, gap, ch, pitch, top = 960, 26, 44, 146, 258, 12, 56, 72, 12
    n = len(STAGES)
    H = top + pitch * (n - 1) + ch + 50
    b = [f'<line x1="{x_rail}" y1="{top + ch / 2}" x2="{x_rail}" y2="{top + pitch * (n - 1) + ch / 2}" '
         f'stroke="{T["line"]}" stroke-width="2"/>']
    for i, (name, steps, hue, chips) in enumerate(STAGES):
        c = HUE[hue][k]
        y = top + i * pitch
        cy = y + ch / 2
        b.append(f'<circle cx="{x_rail}" cy="{cy}" r="7" fill="{c}" stroke="{T["bg"]}" stroke-width="3"/>')
        b.append(text(x_lab, cy - 3, name, 13, c, weight=700, ls=0.6))
        b.append(text(x_lab, cy + 14, steps, 12.5, T["muted"]))
        for j, (num, title, sub, flag) in enumerate(chips):
            x = x0 + j * (cw + gap)
            fill = mix(c, T["card"], 0.06 if theme == "light" else 0.10)
            stroke = mix(c, T["card"], 0.38 if theme == "light" else 0.50)
            dash = ' stroke-dasharray="5 4"' if flag == "opt" else ""
            b.append(f'<rect x="{x}" y="{y}" width="{cw}" height="{ch}" rx="10" fill="{fill}" '
                     f'stroke="{stroke}" stroke-width="1.3"{dash}/>')
            b.append(f'<circle cx="{x + 24}" cy="{cy}" r="13" fill="{c}"/>')
            b.append(text(x + 24, cy + 4.6, num, 13, T["badge_text"], weight=700, anchor="middle"))
            b.append(text(x + 46, y + 24, title, 14.5, T["fg"], weight=600))
            b.append(text(x + 46, y + 43.5, sub, 13, T["muted"]))
            if flag == "look":
                b.append(eye(x + cw - 20, y + 19, c))
            if flag == "opt":
                b.append(f'<rect x="{x + cw - 72}" y="{y + 9}" width="60" height="18" rx="9" fill="none" '
                         f'stroke="{c}" stroke-width="1"/>')
                b.append(text(x + cw - 42, y + 22, "optional", 11, c, weight=600, anchor="middle"))
    yl = top + pitch * (n - 1) + ch + 32
    b.append(eye(30, yl - 4, T["muted"]))
    b.append(text(46, yl, "stop and look at the figures", 13, T["muted"]))
    b.append(f'<rect x="250" y="{yl - 12}" width="22" height="14" rx="4" fill="none" stroke="{T["muted"]}" '
             f'stroke-width="1.2" stroke-dasharray="4 3"/>')
    b.append(text(280, yl, "optional step", 13, T["muted"]))
    b.append(f'<text x="400" y="{yl}" font-family="{SANS}" font-size="13" fill="{T["muted"]}">every step: '
             f'<tspan font-family="{MONO}">bash run.sh N</tspan> · reads <tspan font-family="{MONO}">config.cfg</tspan>'
             f' · log in <tspan font-family="{MONO}">logs/</tspan></text>')
    desc = ("Thirteen numbered steps in five stages. Data: burst download, DEM, precise orbits. SLC stack: optional "
            "COMPASS test, geocoded SLC stack. Dates: land mask and snow screening, date selection. Dolphin: phase "
            "linking, quality check and reference point, unwrapping and time series. Products: velocity per period, "
            "interferogram export, MintPy export.")
    return svg(W, H, "s1_burst_insar: the thirteen processing steps", desc, b)


def events(theme):
    T = THEME[theme]
    teal, amber = HUE["teal"][0 if theme == "light" else 1], HUE["amber"][0 if theme == "light" else 1]
    W, H, ya = 960, 334, 172                   # ya: time axis
    nd, xa, xb = 26, 60, 900                   # images, first and last image x
    X = [xa + i * (xb - xa) / (nd - 1) for i in range(nd)]
    sp = X[1] - X[0]
    k_before, k_mid, k_after, k_yend = 12, 13, 14, 21   # last before quake, between events, first after, last of year
    xq, xe = X[k_before] + 0.70 * sp, X[k_mid] + 0.35 * sp
    xy = (X[k_yend] + X[k_yend + 1]) / 2       # year boundary
    b = []
    # year boundary
    b.append(f'<line x1="{xy:.1f}" y1="118" x2="{xy:.1f}" y2="270" stroke="{T["line"]}" stroke-width="1.5" stroke-dasharray="2 4"/>')
    b.append(text(xy, 110, "new year", 12, T["muted"], anchor="middle"))
    # time axis and images
    b.append(f'<line x1="40" y1="{ya}" x2="926" y2="{ya}" stroke="{T["dot"]}" stroke-width="1.5"/>')
    b.append(f'<path d="M926 {ya - 5} L936 {ya} L926 {ya + 5} Z" fill="{T["dot"]}"/>')
    b.append(text(936, ya - 12, "time", 12.5, T["muted"], anchor="end"))
    # periods (VEL_PERIODS)
    yb, hb = ya + 22, 26
    for k0, k1, label in ((0, k_before, "pre-quake"), (k_after, nd - 1, "post-eruption")):
        x0, x1 = X[k0] - 10, X[k1] + 10
        b.append(f'<rect x="{x0:.1f}" y="{yb}" width="{x1 - x0:.1f}" height="{hb}" rx="7" '
                 f'fill="{mix(teal, T["bg"], 0.12)}" stroke="{teal}" stroke-width="1.2"/>')
        b.append(f'<text x="{(x0 + x1) / 2:.1f}" y="{yb + 17.5}" font-family="{SANS}" font-size="13" fill="{T["fg"]}" '
                 f'text-anchor="middle"><tspan font-family="{MONO}" fill="{teal}" font-weight="700">VEL_PERIODS</tspan>'
                 f'  {esc(label)}: {k1 - k0 + 1} dates</text>')
    xm = X[k_mid]
    b.append(f'<rect x="{xm - 9:.1f}" y="{yb}" width="18" height="{hb}" rx="5" fill="none" stroke="{T["muted"]}" '
             f'stroke-width="1.2" stroke-dasharray="3 3"/>')
    b.append(f'<line x1="{xm:.1f}" y1="{yb + hb}" x2="{xm:.1f}" y2="{yb + hb + 14}" stroke="{T["muted"]}" stroke-width="1"/>')
    b.append(text(xm, yb + hb + 28, "quake-to-eruption: 1 date, fewer than VEL_MIN_DATES, left out", 12.5, T["muted"], anchor="middle"))
    # IFG_SEQUENCE
    ys = 286
    b.append(f'<path d="M{X[k_before]:.1f} {ys - 7} V{ys} H{X[k_yend]:.1f} V{ys - 7}" fill="none" stroke="{amber}" stroke-width="1.8"/>')
    b.append(f'<text x="{(X[k_before] + X[k_yend]) / 2:.1f}" y="{ys + 20}" font-family="{SANS}" font-size="13" fill="{T["fg"]}" '
             f'text-anchor="middle"><tspan font-family="{MONO}" fill="{amber}" font-weight="700">IFG_SEQUENCE</tspan>'
             f'  last image before the first event → last image of that year</text>')
    # events
    b.append(text(40, 18, "EVENTS=\"quake:2025-07-29T23:24 eruption:2025-08-03T00:00\"   (UTC; schematic image dates)",
                  12.5, T["muted"], family=MONO))
    for xev, name, side in ((xq, "quake", "end"), (xe, "eruption", "start")):
        b.append(f'<line x1="{xev:.1f}" y1="44" x2="{xev:.1f}" y2="{ya + 14}" stroke="{T["event"]}" stroke-width="1.6" stroke-dasharray="5 3"/>')
        b.append(text(xev + (-7 if side == "end" else 7), 50, name, 13.5, T["event"], weight=700, anchor=side))
    # event pairs (QC_IFG_PAIRS, IFG_EXPORT_PAIRS)
    for k0, k1 in ((k_before, k_mid), (k_mid, k_after)):
        xm2 = (X[k0] + X[k1]) / 2
        b.append(f'<path d="M{X[k0]:.1f} {ya - 7} Q{xm2:.1f} {ya - 62} {X[k1]:.1f} {ya - 7}" fill="none" '
                 f'stroke="{T["focal"]}" stroke-width="2.2"/>')
    b.append(f'<text x="{X[k_before] - 16:.1f}" y="{ya - 44}" font-family="{MONO}" font-size="13" font-weight="700" '
             f'fill="{T["focal"]}" text-anchor="end">QC_IFG_PAIRS  IFG_EXPORT_PAIRS</text>')
    b.append(text(X[k_before] - 16, ya - 25, "one pair per event: last image before → first image after", 13, T["fg"], anchor="end"))
    for i, x in enumerate(X):
        used = i in (k_before, k_mid, k_after)
        b.append(f'<circle cx="{x:.1f}" cy="{ya}" r="{6 if used else 5}" fill="{T["focal"] if used else T["dot"]}" '
                 f'stroke="{T["bg"]}" stroke-width="2"/>')
    desc = ("Schematic time line of 26 images with a quake and an eruption. One pair spans each event, from the last "
            "image before it to the first image after it. The velocity periods are pre-quake and post-eruption; the one "
            "image between the two events is too few for a period and is left out. The interferogram sequence runs "
            "from the last image before the first event to the last image of that year.")
    return svg(W, H, "How EVENTS sets the event pairs, velocity periods and interferogram sequence", desc, b)


def luminance(c):
    v = [int(c[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    v = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in v]
    return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]


def contrast(a, b):
    la, lb = sorted((luminance(a), luminance(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for theme in THEME:
        for name, fn in (("pipeline", pipeline), ("events", events)):
            p = OUT / f"{name}-{theme}.svg"
            p.write_text(fn(theme), encoding="utf-8")
            print("written:", p.relative_to(OUT.parent.parent))
    if "--check" in __import__("sys").argv:            # text contrast, WCAG 4.5:1 for normal text
        L, D = THEME["light"], THEME["dark"]
        pairs = [(f"{h} label/light", HUE[h][0], L["bg"]) for h in HUE] + \
                [(f"{h} label/dark", HUE[h][1], D["bg"]) for h in HUE] + \
                [(f"{h} badge/light", L["badge_text"], HUE[h][0]) for h in HUE] + \
                [(f"{h} badge/dark", D["badge_text"], HUE[h][1]) for h in HUE] + \
                [("muted/light card", L["muted"], mix(HUE["blue"][0], L["card"], 0.06)),
                 ("muted/dark card", D["muted"], mix(HUE["amber"][1], D["card"], 0.10)),
                 ("event/light", L["event"], L["bg"]), ("event/dark", D["event"], D["bg"]),
                 ("focal/light", L["focal"], L["bg"]), ("focal/dark", D["focal"], D["bg"])]
        for label, f, bgc in pairs:
            r = contrast(f, bgc)
            print(f"  {label:<22s} {r:4.1f}:1 {'ok' if r >= 4.5 else 'LOW'}")
