"""
kmz_tools.py - write a georeferenced raster (any projected CRS) as a Google Earth KMZ.
Used by steps 10, 11 and 12 (lib/ folder of the package; MAKE_KMZ=yes).

The KMZ holds:
  doc.kml       title, description, ground overlay, colour bar, optional point markers
  overlay.png   the map resampled to a regular lon/lat grid (nearest neighbour), transparent where NaN
  legend.png    colour bar
Only numpy, matplotlib and osgeo.osr are needed.
"""
import os, zipfile, io
from xml.sax.saxutils import escape
import numpy as np
from osgeo import osr
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


def _srs(prj_or_epsg):
    s = osr.SpatialReference()
    if isinstance(prj_or_epsg, int):
        s.ImportFromEPSG(prj_or_epsg)
    else:
        s.SetFromUserInput(prj_or_epsg)
    s.SetAxisMappingStrategy(osr.OAMS_TRADITIONAL_GIS_ORDER)
    return s


def _poly_terms(u, v, order=3):
    return np.stack([u ** i * v ** j for i in range(order + 1) for j in range(order + 1 - i)], axis=-1)


def write_kmz(path, arr, gt, prj, title, label, cmap="RdBu_r", vmin=None, vmax=None,
              description="", points=()):
    """arr: 2-D float array (NaN = no data) on the grid gt/prj.
    points: iterable of (name, lon, lat) shown as markers."""
    ok = np.isfinite(arr)
    if not ok.any():
        raise ValueError(f"{os.path.basename(path)}: no valid pixels")
    rows, cols = np.where(ok.any(1))[0], np.where(ok.any(0))[0]
    r0, r1, c0, c1 = rows[0], rows[-1] + 1, cols[0], cols[-1] + 1
    a = arr[r0:r1, c0:c1]
    g = (gt[0] + c0 * gt[1], gt[1], 0, gt[3] + r0 * gt[5], 0, gt[5])
    ny, nx = a.shape
    utm, ll = _srs(prj), _srs(4326)
    to_ll, to_xy = osr.CoordinateTransformation(utm, ll), osr.CoordinateTransformation(ll, utm)

    # lon/lat bounds from points along the edges and inside the cropped grid
    xs = g[0] + np.linspace(0, nx, 25) * g[1]; ys = g[3] + np.linspace(0, ny, 25) * g[5]
    pll = np.array([to_ll.TransformPoint(float(x), float(y))[:2] for x in xs for y in ys])
    W, E, S, N = pll[:, 0].min(), pll[:, 0].max(), pll[:, 1].min(), pll[:, 1].max()

    # lon/lat -> x/y: cubic polynomial fitted to exact transforms (sub-metre over a burst)
    lo, la = np.meshgrid(np.linspace(W, E, 25), np.linspace(S, N, 25))
    pxy = np.array([to_xy.TransformPoint(float(x), float(y))[:2] for x, y in zip(lo.ravel(), la.ravel())])
    u0, v0, su, sv = (W + E) / 2, (S + N) / 2, max(E - W, 1e-9), max(N - S, 1e-9)
    A = _poly_terms((lo.ravel() - u0) / su, (la.ravel() - v0) / sv)
    cx = np.linalg.lstsq(A, pxy[:, 0], rcond=None)[0]; cy = np.linalg.lstsq(A, pxy[:, 1], rcond=None)[0]
    err = np.hypot(A @ cx - pxy[:, 0], A @ cy - pxy[:, 1]).max()
    if err > abs(g[1]) / 4:
        raise ValueError(f"lon/lat fit error {err:.1f} m is too large for {os.path.basename(path)}")

    # regular lon/lat grid with about the same pixel size as the input
    latc = np.deg2rad((S + N) / 2)
    dlat = abs(g[5]) / 111320.0; dlon = abs(g[1]) / (111320.0 * np.cos(latc))
    nlon, nlat = max(int(np.ceil((E - W) / dlon)), 1), max(int(np.ceil((N - S) / dlat)), 1)
    out = np.full((nlat, nlon), np.nan, "f4")
    lon_c = W + (np.arange(nlon) + 0.5) * (E - W) / nlon
    for i in range(nlat):                                  # row by row: small memory
        lat_c = N - (i + 0.5) * (N - S) / nlat
        T = _poly_terms((lon_c - u0) / su, np.full(nlon, (lat_c - v0) / sv))
        c = np.floor((T @ cx - g[0]) / g[1]).astype(int); r = np.floor((T @ cy - g[3]) / g[5]).astype(int)
        m = (c >= 0) & (c < nx) & (r >= 0) & (r < ny)
        out[i, m] = a[r[m], c[m]]

    if vmin is None or vmax is None:
        lim = float(np.nanpercentile(np.abs(a), 98)); vmin, vmax = -lim, lim
    rgba = plt.get_cmap(cmap)(np.clip((out - vmin) / (vmax - vmin), 0, 1))
    rgba[..., 3] = np.isfinite(out)
    buf_o = io.BytesIO(); plt.imsave(buf_o, (rgba * 255).astype("u1"), format="png")

    fig = plt.figure(figsize=(4.6, 1.15), dpi=150); fig.patch.set_facecolor("white"); fig.patch.set_alpha(0.85)
    cax = fig.add_axes([0.06, 0.55, 0.88, 0.22])
    cb = matplotlib.colorbar.ColorbarBase(cax, cmap=plt.get_cmap(cmap), orientation="horizontal",
                                          norm=matplotlib.colors.Normalize(vmin, vmax))
    cb.set_label(label, fontsize=7); cax.tick_params(labelsize=7)
    fig.text(0.5, 0.93, title, ha="center", va="top", fontsize=6.5)
    buf_l = io.BytesIO(); fig.savefig(buf_l, format="png", facecolor=fig.get_facecolor()); plt.close(fig)

    pm = "".join(f"""
  <Placemark><name>{escape(n)}</name><Point><coordinates>{x:.6f},{y:.6f},0</coordinates></Point></Placemark>"""
                 for n, x, y in points)
    kml = f"""<?xml version="1.0" encoding="UTF-8"?>
<kml xmlns="http://www.opengis.net/kml/2.2">
<Document>
  <name>{escape(title)}</name>
  <description>{escape(description)}</description>
  <GroundOverlay>
    <name>{escape(title)}</name>
    <color>e6ffffff</color>
    <Icon><href>overlay.png</href></Icon>
    <LatLonBox><north>{N:.8f}</north><south>{S:.8f}</south><east>{E:.8f}</east><west>{W:.8f}</west></LatLonBox>
  </GroundOverlay>
  <ScreenOverlay>
    <name>colour bar</name>
    <Icon><href>legend.png</href></Icon>
    <overlayXY x="0" y="0" xunits="fraction" yunits="fraction"/>
    <screenXY x="0.01" y="0.04" xunits="fraction" yunits="fraction"/>
    <size x="0" y="0" xunits="pixels" yunits="pixels"/>
  </ScreenOverlay>{pm}
</Document>
</kml>
"""
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("doc.kml", kml); z.writestr("overlay.png", buf_o.getvalue()); z.writestr("legend.png", buf_l.getvalue())
    return path
