# Changelog

## 0.2 (November 2026)

Changes since the previous version, translated from the Persian notes in `README_fa.txt`.

### All steps

- The scripts stay in the package. Each step reads `config.cfg` from the current folder or from an argument.
- `BURST_DIR` lets several projects share the data of one burst. `burst_id.txt` stops the data of two bursts from mixing in one folder.
- The steps report empty or wrong keys with a clear message before any work starts.
- Empty `SUMMIT_LON` and `SUMMIT_LAT` mean the centre of the AOI, for an area without a summit.

### Single steps

- **Step 1** stops before the download when the AOI lies outside the burst on every date.
- **Step 2** brings a burst footprint listed east of 180° back to the −180 to 180 range for sardem.
- **Step 4** is optional. It picks its test dates from `SEL_MONTHS` instead of July to September, which also suits the southern hemisphere and the tropics.
- **Step 5** prepares the single-burst patch and the burst database itself. It ends with an error when a date fails, so that `run_steps.sh` does not go on.
- **Step 6** has the `LANDMASK` and `SNOW_SCREENING` switches. `ml_stack.h5` stays in the burst folder, shared by the projects of that burst.
- **Step 7** works without the snow table, accepts `SEL_START` and `SEL_END`, and reports dates that have an SLC but no snow statistics (`not_screened`).
- **Step 9** draws `qc_ifgs.png` with short pairs on top and the longest pairs below, in place of the pairs longer than 200 days.
- **Step 10** accepts `DOLPHIN_REF_POINT=auto` and takes the coherence threshold of its map from `VEL_TCOH_MIN`. The text written for the 2025 dyke step is gone from the title and the KMZ.
- **Step 11** fits one period when `VEL_PERIODS` is empty. Its notes say "summer dates" only when month or snow tests selected the dates.
- **Steps 10 to 13** warn when the reference point in `config.cfg` differs from the one the time series was inverted with.
