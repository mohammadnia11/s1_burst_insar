"""
dolphin_options.py - every dolphin setting of config.cfg, in one table (used by steps 8 and 10).

Each row: config key, dolphin option path, type, group, package default.
  group  "pl"  = phase linking / wrapped phase (step 8; a change needs a new dolphin folder)
         "unw" = unwrapping (step 10; a change redoes unwrapping and the time series)
         "ts"  = time series (step 10; a change redoes the time series)
         "run" = speed / memory only, never changes the result
  An empty value in config.cfg means the package default. "none" means no value (dolphin's None).
  Options that the installed dolphin version does not have are skipped with a message.

Command line (plain Python, no dolphin needed):
  python dolphin_options.py stamp pl|unw|ts   -> the non-default settings of a group (for the settings stamps)
"""
import os
import sys

O = [
    # ---------------- phase linking and wrapped phase (step 8) ----------------
    ("DOLPHIN_STRIDE_X", "output_options.strides.x", "int", "pl", "4"),
    ("DOLPHIN_STRIDE_Y", "output_options.strides.y", "int", "pl", "2"),
    ("DOLPHIN_HALF_WINDOW_X", "phase_linking.half_window.x", "int", "pl", "11"),
    ("DOLPHIN_HALF_WINDOW_Y", "phase_linking.half_window.y", "int", "pl", "5"),
    ("DOLPHIN_SHP_METHOD", "phase_linking.shp_method", "str", "pl", "glrt"),
    ("DOLPHIN_SHP_ALPHA", "phase_linking.shp_alpha", "float", "pl", "0.001"),
    ("DOLPHIN_MINISTACK", "phase_linking.ministack_size", "int", "pl", "0"),
    ("DOLPHIN_MAX_NUM_COMPRESSED", "phase_linking.max_num_compressed", "int", "pl", "10"),
    ("DOLPHIN_COMPRESSED_SLC_PLAN", "phase_linking.compressed_slc_plan", "str", "pl", "always_first"),
    ("DOLPHIN_OUTPUT_REFERENCE_IDX", "phase_linking.output_reference_idx", "optint", "pl", "none"),
    ("DOLPHIN_USE_EVD", "phase_linking.use_evd", "bool", "pl", "no"),
    ("DOLPHIN_BETA", "phase_linking.beta", "float", "pl", "0.0"),
    ("DOLPHIN_ZERO_CORRELATION_THRESHOLD", "phase_linking.zero_correlation_threshold", "float", "pl", "0.0"),
    ("DOLPHIN_MASK_INPUT_PS", "phase_linking.mask_input_ps", "bool", "pl", "no"),
    ("DOLPHIN_BASELINE_LAG", "phase_linking.baseline_lag", "optint", "pl", "none"),
    ("DOLPHIN_PS_AMP_DISPERSION_THRESHOLD", "ps_options.amp_dispersion_threshold", "float", "pl", "0.25"),
    ("DOLPHIN_BANDWIDTH", "interferogram_network.max_bandwidth", "optint", "pl", "3"),
    ("DOLPHIN_MAX_TEMPORAL_BASELINE", "interferogram_network.max_temporal_baseline", "optint", "pl", "none"),
    ("DOLPHIN_NETWORK_REFERENCE_IDX", "interferogram_network.reference_idx", "optint", "pl", "none"),
    ("DOLPHIN_OUTPUT_EPSG", "output_options.epsg", "optint", "pl", "none"),
    ("DOLPHIN_BOUNDS_WKT", "output_options.bounds_wkt", "optstr", "pl", "none"),
    ("DOLPHIN_EXTRA_REFERENCE_DATE", "output_options.extra_reference_date", "optstr", "pl", "none"),
    ("DOLPHIN_WRITE_CRLB", "phase_linking.write_crlb", "bool", "run", "yes"),
    ("DOLPHIN_WRITE_CLOSURE_PHASE", "phase_linking.write_closure_phase", "bool", "run", "yes"),
    ("DOLPHIN_ADD_OVERVIEWS", "output_options.add_overviews", "bool", "run", "yes"),
    ("DOLPHIN_GPU", "worker_settings.gpu_enabled", "bool", "run", "yes"),
    ("DOLPHIN_THREADS", "worker_settings.threads_per_worker", "int", "run", "4"),
    # DOLPHIN_BLOCK_SHAPE (worker_settings.block_shape) is set by step 8 itself (auto or "rows cols")

    # ---------------- unwrapping (step 10) ----------------
    ("DOLPHIN_UNWRAP_METHOD", "unwrap_options.unwrap_method", "str", "unw", "snaphu"),
    ("DOLPHIN_UNWRAP_JOBS", "unwrap_options.n_parallel_jobs", "int", "run", "4"),
    ("DOLPHIN_ZERO_MASKED", "unwrap_options.zero_where_masked", "bool", "unw", "yes"),
    ("DOLPHIN_GOLDSTEIN", "unwrap_options.run_goldstein", "bool", "unw", "no"),
    ("DOLPHIN_GOLDSTEIN_ALPHA", "unwrap_options.preprocess_options.alpha", "float", "unw", "0.5"),
    ("DOLPHIN_INTERPOLATE", "unwrap_options.run_interpolation", "bool", "unw", "yes"),
    ("DOLPHIN_INTERP_MAX_RADIUS", "unwrap_options.preprocess_options.max_radius", "int", "unw", "51"),
    ("DOLPHIN_INTERP_COR_THRESHOLD", "unwrap_options.preprocess_options.interpolation_cor_threshold", "float", "unw", "0.25"),
    ("DOLPHIN_INTERP_SIMILARITY_THRESHOLD", "unwrap_options.preprocess_options.interpolation_similarity_threshold", "float", "unw", "0.3"),
    ("DOLPHIN_INTERP_ZERO_CORRELATION", "unwrap_options.preprocess_options.zero_correlation_where_interpolating", "bool", "unw", "no"),
    ("DOLPHIN_SNAPHU_TILES", "unwrap_options.snaphu_options.ntiles", "pair", "unw", "2 4"),
    ("DOLPHIN_SNAPHU_OVERLAP", "unwrap_options.snaphu_options.tile_overlap", "pair", "unw", "250"),
    ("DOLPHIN_TILES_PARALLEL", "unwrap_options.snaphu_options.n_parallel_tiles", "int", "run", "4"),
    ("DOLPHIN_SNAPHU_INIT", "unwrap_options.snaphu_options.init_method", "str", "unw", "mcf"),
    ("DOLPHIN_SNAPHU_COST", "unwrap_options.snaphu_options.cost", "str", "unw", "smooth"),
    ("DOLPHIN_SNAPHU_REOPTIMIZE", "unwrap_options.snaphu_options.single_tile_reoptimize", "bool", "unw", "yes"),
    ("DOLPHIN_TOPHU_TILES", "unwrap_options.tophu_options.ntiles", "pair", "unw", "1 1"),
    ("DOLPHIN_TOPHU_DOWNSAMPLE", "unwrap_options.tophu_options.downsample_factor", "pair", "unw", "1 1"),
    ("DOLPHIN_TOPHU_INIT", "unwrap_options.tophu_options.init_method", "str", "unw", "mcf"),
    ("DOLPHIN_TOPHU_COST", "unwrap_options.tophu_options.cost", "str", "unw", "smooth"),
    ("DOLPHIN_SPURT_TCOH_THRESHOLD", "unwrap_options.spurt_options.temporal_coherence_threshold", "float", "unw", "0.7"),
    ("DOLPHIN_SPURT_SIMILARITY_THRESHOLD", "unwrap_options.spurt_options.similarity_threshold", "float", "unw", "0.5"),
    ("DOLPHIN_SPURT_AMBIGUITY_INTERPOLATION", "unwrap_options.spurt_options.run_ambiguity_interpolation", "bool", "unw", "yes"),
    ("DOLPHIN_SPURT_USE_TILES", "unwrap_options.spurt_options.general_settings.use_tiles", "bool", "unw", "yes"),
    ("DOLPHIN_SPURT_MAX_TILES", "unwrap_options.spurt_options.tiler_settings.max_tiles", "int", "unw", "64"),
    ("DOLPHIN_SPURT_POINTS_FOR_TILING", "unwrap_options.spurt_options.tiler_settings.target_points_for_generation", "int", "unw", "120000"),
    ("DOLPHIN_SPURT_POINTS_PER_TILE", "unwrap_options.spurt_options.tiler_settings.target_points_per_tile", "int", "unw", "900000"),
    ("DOLPHIN_SPURT_TILE_DILATION", "unwrap_options.spurt_options.tiler_settings.dilation_factor", "float", "unw", "0.05"),
    ("DOLPHIN_SPURT_T_WORKERS", "unwrap_options.spurt_options.solver_settings.t_worker_count", "int", "run", "1"),
    ("DOLPHIN_SPURT_S_WORKERS", "unwrap_options.spurt_options.solver_settings.s_worker_count", "int", "run", "1"),
    ("DOLPHIN_SPURT_LINKS_PER_BATCH", "unwrap_options.spurt_options.solver_settings.links_per_batch", "int", "run", "150000"),
    ("DOLPHIN_SPURT_T_COST_TYPE", "unwrap_options.spurt_options.solver_settings.t_cost_type", "str", "unw", "constant"),
    ("DOLPHIN_SPURT_T_COST_SCALE", "unwrap_options.spurt_options.solver_settings.t_cost_scale", "float", "unw", "100.0"),
    ("DOLPHIN_SPURT_S_COST_TYPE", "unwrap_options.spurt_options.solver_settings.s_cost_type", "str", "unw", "constant"),
    ("DOLPHIN_SPURT_S_COST_SCALE", "unwrap_options.spurt_options.solver_settings.s_cost_scale", "float", "unw", "100.0"),
    ("DOLPHIN_SPURT_PARALLEL_TILES", "unwrap_options.spurt_options.solver_settings.num_parallel_tiles", "int", "run", "1"),
    ("DOLPHIN_SPURT_MIN_OVERLAP_POINTS", "unwrap_options.spurt_options.merger_settings.min_overlap_points", "int", "unw", "25"),
    ("DOLPHIN_SPURT_BULK_METHOD", "unwrap_options.spurt_options.merger_settings.bulk_method", "str", "unw", "L2"),
    ("DOLPHIN_SPURT_PARALLEL_IFGS", "unwrap_options.spurt_options.merger_settings.num_parallel_ifgs", "int", "run", "3"),
    ("DOLPHIN_WW_THREADS", "unwrap_options.whirlwind_options.num_threads", "optint", "run", "none"),
    ("DOLPHIN_WW_INTERPOLATE", "unwrap_options.whirlwind_options.interpolate", "bool", "unw", "no"),
    ("DOLPHIN_WW_INTERP_CUTOFF", "unwrap_options.whirlwind_options.interp_cutoff", "float", "unw", "0.5"),
    ("DOLPHIN_WW_INTERP_NEIGHBORS", "unwrap_options.whirlwind_options.interp_num_neighbors", "int", "unw", "20"),
    ("DOLPHIN_WW_INTERP_MAX_RADIUS", "unwrap_options.whirlwind_options.interp_max_radius", "int", "unw", "51"),
    ("DOLPHIN_WW_INTERP_MIN_RADIUS", "unwrap_options.whirlwind_options.interp_min_radius", "int", "unw", "0"),
    ("DOLPHIN_WW_INTERP_ALPHA", "unwrap_options.whirlwind_options.interp_alpha", "float", "unw", "0.75"),
    ("DOLPHIN_WW_CONNCOMP_MIN_COHERENCE", "unwrap_options.whirlwind_options.conncomp_min_coherence", "optstrnum", "unw", "none"),
    ("DOLPHIN_WW_CONNCOMP_RELIABILITY", "unwrap_options.whirlwind_options.conncomp_reliability", "float", "unw", "0.5"),
    ("DOLPHIN_WW_MIN_SIZE_PX", "unwrap_options.whirlwind_options.min_size_px", "int", "unw", "100"),
    ("DOLPHIN_WW_MAX_NCOMPS", "unwrap_options.whirlwind_options.max_ncomps", "int", "unw", "1024"),
    ("DOLPHIN_WW_BRIDGE", "unwrap_options.whirlwind_options.bridge", "bool", "unw", "yes"),
    ("DOLPHIN_WW_CONNECT_GAPS", "unwrap_options.whirlwind_options.connect_gaps", "bool", "unw", "no"),
    ("DOLPHIN_WW_CONNECT_GAPS_MAX_PX", "unwrap_options.whirlwind_options.connect_gaps_max_px", "int", "unw", "300"),
    ("DOLPHIN_WW_GOLDSTEIN_ALPHA", "unwrap_options.whirlwind_options.goldstein_alpha", "float", "unw", "0.0"),
    ("DOLPHIN_WW_GOLDSTEIN_PSIZE", "unwrap_options.whirlwind_options.goldstein_psize", "int", "unw", "64"),

    # ---------------- time series (step 10) ----------------
    ("DOLPHIN_TS_METHOD", "timeseries_options.method", "str", "ts", "L1"),
    ("DOLPHIN_CORR_THRESHOLD", "timeseries_options.correlation_threshold", "float", "ts", "0.2"),
    ("DOLPHIN_TS_APPLY_MASK", "timeseries_options.apply_mask_to_timeseries", "bool", "ts", "yes"),
    ("DOLPHIN_TS_BLOCK_SHAPE", "timeseries_options.block_shape", "pair", "run", "256 256"),
    ("DOLPHIN_TS_PARALLEL_BLOCKS", "timeseries_options.num_parallel_blocks", "int", "run", "4"),
]
STAGE = {1: ("pl", "run1"), 2: ("unw", "ts", "run2")}
RUN1 = ("output_options.", "phase_linking.", "worker_settings.")      # "run" rows that belong to step 8


def raw(key, default):
    v = os.environ.get(key, "").strip()
    return v if v != "" else default


def convert(key, v, typ):
    """config text -> Python value; exits with a clear message on a bad value."""
    bad = lambda what: sys.exit(f"ERROR: {key}='{v}' in config.cfg must be {what}")
    low = v.lower()
    if typ.startswith("opt") and low == "none":
        return None
    try:
        if typ in ("int", "optint"):
            return int(v)
        if typ == "float":
            return float(v)
        if typ == "bool":
            if low not in ("yes", "no"): bad("yes or no")
            return low == "yes"
        if typ == "pair":
            p = [int(x) for x in v.replace(",", " ").split()]
            if len(p) == 1: p = p * 2
            if len(p) != 2: bad("one or two whole numbers")
            return tuple(p)
        if typ == "optstrnum":
            try: return float(v)
            except ValueError: return v
        return v                                                     # str, optstr
    except ValueError:
        bad({"int": "a whole number", "optint": "a whole number or none", "float": "a number"}.get(typ, "valid"))


def special(key, v):
    if key == "DOLPHIN_BOUNDS_WKT" and isinstance(v, str) and v.lower() == "aoi":
        from shapely import wkt
        from shapely.geometry import Polygon
        p = wkt.loads(os.environ["AOI"])
        return Polygon([((x + 540) % 360 - 180, y) for x, y in p.exterior.coords]).wkt
    return v


def rows_of(stage):
    groups = STAGE[stage]
    out = []
    for r in O:
        g = r[3]
        if g == "run":
            g = "run1" if r[1].startswith(RUN1) else "run2"
        if g in groups:
            out.append(r)
    return out


def collect(stage):
    """nested dict of dolphin options for step 8 (stage 1) or step 10 (stage 2)"""
    d = {}
    for key, path, typ, group, default in rows_of(stage):
        v = special(key, convert(key, raw(key, default), typ))
        node = d
        parts = path.split(".")
        for p in parts[:-1]:
            node = node.setdefault(p, {})
        node[parts[-1]] = v
    return d


def prune(model, d, prefix=""):
    """drop options the installed dolphin version does not know (with a message)"""
    from pydantic import BaseModel
    import typing
    for k in list(d):
        f = model.model_fields.get(k)
        if f is None:
            print(f"  NOTE: dolphin of this computer has no option {prefix}{k} - ignored")
            d.pop(k); continue
        if isinstance(d[k], dict):
            sub = [t for t in [f.annotation, *typing.get_args(f.annotation)] if isinstance(t, type) and issubclass(t, BaseModel)]
            if sub: prune(sub[0], d[k], prefix + k + ".")
    return d


# keys already written by name in the settings stamps of steps 8 and 10 (kept for older project folders)
CORE = {"DOLPHIN_STRIDE_X", "DOLPHIN_STRIDE_Y", "DOLPHIN_HALF_WINDOW_X", "DOLPHIN_HALF_WINDOW_Y", "DOLPHIN_SHP_METHOD",
        "DOLPHIN_MINISTACK", "DOLPHIN_BANDWIDTH", "DOLPHIN_UNWRAP_METHOD", "DOLPHIN_SNAPHU_TILES", "DOLPHIN_SNAPHU_OVERLAP",
        "DOLPHIN_SNAPHU_REOPTIMIZE", "DOLPHIN_INTERPOLATE", "DOLPHIN_ZERO_MASKED", "DOLPHIN_TS_METHOD", "DOLPHIN_CORR_THRESHOLD"}


def stamp(group):
    """non-default settings of a group, e.g. 'DOLPHIN_BETA=0.1 DOLPHIN_USE_EVD=yes' (empty when all are default)"""
    out = []
    for key, path, typ, g, default in O:
        if g != group or key in CORE: continue
        v = raw(key, default)
        if convert(key, v, typ) != convert(key, default, typ):
            out.append(f"{key}={v}")
    return " ".join(out)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "stamp":
        print(stamp(sys.argv[2]))
    else:
        sys.exit(__doc__)
