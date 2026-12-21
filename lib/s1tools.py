"""s1tools.py - small helpers shared by the step scripts (numpy only)."""
import numpy as np


def ramp_terms(XX, YY, kind, centre, scale):
    """design matrix columns of a plane (linear) or quadratic surface in normalised map coordinates"""
    x = (XX - centre[0]) / scale
    y = (YY - centre[1]) / scale
    cols = [np.ones_like(x), x, y]
    if kind == "quadratic":
        cols += [x * x, x * y, y * y]
    return np.stack(cols, -1)


def ramp_fit(arr, use, XX, YY, kind, max_points=300000):
    """fit a linear or quadratic surface to arr on the pixels 'use' (finite only); returns (surface, coefficients, n)
    XX, YY: map coordinates of every pixel (same shape as arr)."""
    ok = use & np.isfinite(arr)
    n = int(ok.sum())
    need = 3 if kind == "linear" else 6
    if n < 10 * need:
        return np.zeros_like(arr), None, n
    r, c = np.nonzero(ok)
    if n > max_points:                                   # regular subsample: same result, much faster
        k = np.linspace(0, n - 1, max_points).astype(int); r, c = r[k], c[k]
    centre = (float(XX.mean()), float(YY.mean())); scale = float(max(np.ptp(XX), np.ptp(YY), 1.0)) / 2
    A = ramp_terms(XX[r, c], YY[r, c], kind, centre, scale)
    coef = np.linalg.lstsq(A, arr[r, c], rcond=None)[0]
    x = (XX - centre[0]) / scale; y = (YY - centre[1]) / scale      # full grid, term by term (low memory)
    surf = coef[0] + coef[1] * x + coef[2] * y
    if kind == "quadratic":
        surf += coef[3] * x * x + coef[4] * x * y + coef[5] * y * y
    return surf.astype(arr.dtype), coef, n
