<h1 align="center">s1_burst_insar</h1>

<p align="center">
Sentinel-1 InSAR time series for one burst, from download to MintPy, with COMPASS and dolphin
</p>

<p align="center">
  <img alt="version 0.2" src="https://img.shields.io/badge/version-0.2-1f5fbf">
  <img alt="platform Linux" src="https://img.shields.io/badge/platform-Linux-59636e">
  <img alt="Bash and Python" src="https://img.shields.io/badge/code-Bash%20%2B%20Python-6a3fc1">
  <img alt="built on COMPASS, dolphin and MintPy" src="https://img.shields.io/badge/built%20on-COMPASS%20%C2%B7%20dolphin%20%C2%B7%20MintPy-0b7a70">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/img/pipeline-dark.svg">
    <img src="docs/img/pipeline-light.svg" width="100%" alt="The thirteen steps of s1_burst_insar in five stages: data, SLC stack, dates, dolphin and products">
  </picture>
</p>

**s1_burst_insar** builds a Sentinel-1 InSAR time series from a single IW burst. It downloads that burst for every date on ASF, geocodes the stack with COMPASS, keeps the snow-free dates, and runs phase linking, unwrapping and time-series inversion with dolphin. The last three steps export velocity maps per period, single interferograms with all their layers, and a MintPy folder.

The workflow started as the processing of Krasheninnikov volcano in Kamchatka and now works for any site, on ascending and descending tracks. It suits targets that fit inside one burst, such as a volcano: you download about 130 MB per date instead of a full SLC product of several gigabytes.

- **A new site needs a few keys.** You give a name, the area of interest, the summit, the track direction and the dates of events such as an earthquake. Step 1 picks the burst that covers the summit, and the event times set the interferogram pairs, the velocity periods and the interferogram sequence.
- **One small folder per project.** A project folder holds `config.cfg` and `run.sh`. The scripts stay in the package, so a fix in the package reaches every project.
- **A check after every step.** Each step prints a summary, saves quick-look figures and writes a log. The figure above marks the three places where you stop and look before you go on.
- **Safe to run again.** Downloads continue where they stopped, finished dates are skipped, and settings stamps stop a step before it mixes outputs made with different settings.
- **Shared burst data.** Several sites on one burst share the SAFE files, orbits, DEM and geocoded SLCs.
- **Everything in the foreground.** You run one step or a range of steps in your terminal (`bash run.sh 1-5`), and each step activates its own conda environment.
- **Results for Google Earth and MintPy.** Velocities and interferograms come as GeoTIFF, PNG and KMZ, and step 13 writes HDF5 files that MintPy tools such as `tsview.py` read.

## Contents

1. [Requirements](#requirements)
2. [Installation](#installation)
3. [Quick start](#quick-start)
4. [The configuration file](#the-configuration-file)
5. [Running steps](#running-steps)
6. [Step-by-step guide](#step-by-step-guide)
7. [Events: automatic pairs and periods](#events-automatic-pairs-and-periods)
8. [Several projects](#several-projects)
9. [Folders and files](#folders-and-files)
10. [Running again after a change](#running-again-after-a-change)
11. [Troubleshooting](#troubleshooting)
12. [Limitations](#limitations)
13. [Credits](#credits)

## Requirements

**System.** Linux with bash, and conda or mamba. Optional: a CUDA GPU for dolphin, `gedit` (used by `start.sh` and `run.sh edit`) and `/usr/bin/time` (prints the run time and peak memory in steps 4, 8 and 10).

**Accounts and files.**

- A NASA Earthdata login in `~/.netrc`, for the burst downloads (step 1) and the orbit files (step 3). Keep the file private with `chmod 600 ~/.netrc`.

  ```
  machine urs.earthdata.nasa.gov login <username> password <password>
  ```

- The OPERA burst database `opera-burst-bbox-only.sqlite3`, one file for every burst on Earth, from the [OPERA burst_db project](https://github.com/opera-adt/burst_db) (a direct download is on the [OPERA product resources page](https://www.earthdata.nasa.gov/data/tools/opera-product-resources)). COMPASS takes the projection and grid of the burst from it. Set its path in `BURST_DB`.
- Internet access in steps 1 (ASF), 2 (Copernicus DEM), 3 (orbits) and 6 (ESA WorldCover, only with `LANDMASK=worldcover`).

**Disk and memory.**

| Item | Size |
|---|---|
| SAFE file of one date (one burst) | about 130 MB |
| Geocoded SLC of one date, 5 × 10 m, whole burst | about 260 MB |
| COMPASS, one date (step 5 runs `NJOBS` dates at once) | about 6 GB RAM |
| Snow screening, one worker (step 6) | about 4 GB RAM |

For 300 dates, plan for about 40 GB of SAFE files and 75 GB of geocoded SLCs. A `CSLC_BBOX` around the site, or a coarser pixel spacing, makes the SLCs smaller.

**Conda environments.** Each group of steps runs in its own environment. You set the names once, in section 0 of the configuration.

| Key | Default name | Steps | Packages |
|---|---|---|---|
| `ENV_DOWNLOAD` | `burst2safe` | 1 | burst2safe, asf_search, shapely |
| `ENV_DEM` | `sardem` | 2 | sardem, GDAL ≥ 3.4.2 |
| `ENV_COMPASS` | `compass-s1cd` | 3 to 7 | COMPASS, sentineleof, GDAL, h5py, matplotlib, shapely, scipy |
| `ENV_DOLPHIN` | `dolphin-gpu` | 8, 10 | dolphin, snaphu, rasterio |
| `ENV_PLOT` | `compass-s1cd` | 9, 11, 12 and the summaries of 8 and 10 | GDAL, matplotlib, shapely, scipy |
| `ENV_MINTPY` | `mintpy` | 13 | MintPy ≥ 1.5, GDAL, h5py, shapely |

- For Sentinel-1C and 1D dates, COMPASS (with s1-reader) and sentineleof must be recent enough to know these satellites. The default name `compass-s1cd` stands for such an environment.
- The package installs nothing and changes no environment, with one exception. Steps 4 and 5 patch two files of the installed COMPASS (`s1_geocode_stack.py` and `utils/runconfig.py`) so that COMPASS reads the one-subswath SAFE files that burst2safe writes. The original files stay beside them as `.orig`, and full SAFE files work as before. The code is in [`lib/compass_patch.py`](lib/compass_patch.py).
- [`lib/events.py`](lib/events.py) runs with the base Python of `CONDA_BIN` (or `python3`) and uses the standard library only.

If you start from nothing, these commands are a starting point. For `DOLPHIN_GPU=yes`, follow the GPU instructions of the [dolphin documentation](https://dolphin-insar.readthedocs.io); with `DOLPHIN_GPU=no`, dolphin runs on the CPU.

```bash
mamba create -n burst2safe   -c conda-forge burst2safe asf_search shapely
mamba create -n sardem       -c conda-forge sardem "gdal>=3.4.2"
mamba create -n compass-s1cd -c conda-forge compass sentineleof scipy shapely matplotlib
mamba create -n dolphin-gpu  -c conda-forge dolphin snaphu rasterio
mamba create -n mintpy       -c conda-forge "mintpy>=1.5" shapely
```

The package was developed with dolphin 0.42 and MintPy 1.5 or newer.

## Installation

```bash
git clone https://github.com/mohammadnia11/s1_burst_insar.git
```

Keep the folder name `s1_burst_insar`. Then make two settings once:

1. **Your computer, in [`examples/default.cfg`](examples/default.cfg).** In section 0, set `CONDA_BIN` (the output of `which conda` in the base environment), the six `ENV_*` names and `BURST_DB`. Every new project starts from this file.
2. **The package path, in [`start.sh`](start.sh).** Line 12 holds the path of the package. Change it to your clone, or give the path when you call the script: `S1_PKG=$HOME/s1_burst_insar bash start.sh`. `new_project.sh` finds the package by itself.

The scripts run with `bash`, so they need no execute permission and no installation step.

## Quick start

**1. Make the project folder.** Go to the folder that will hold your projects and run `start.sh`:

```bash
cd /data/insar
bash ~/s1_burst_insar/start.sh
```

`start.sh` asks for a project name, such as `Krasheninnikov_DSC`, and whether the project is another track of a site you have processed before. It makes `<name>/` with `config.cfg` and `run.sh`, lists the keys you still have to fill in (empty ones in red), opens `config.cfg` in gedit, checks the keys again after you close gedit, and prints the next commands. If `<name>/config.cfg` exists already, `start.sh` keeps it and rewrites `run.sh` only.

Without the questions: `bash ~/s1_burst_insar/new_project.sh Krasheninnikov_DSC`

**2. Fill in section 1 of `config.cfg`.** The values below come from [`examples/default.cfg`](examples/default.cfg):

```bash
SITE=Krasheninnikov
AOI="POLYGON((-199.8834 54.504,-199.556 54.504,-199.556 54.6779,-199.8834 54.6779,-199.8834 54.504))"
SUMMIT_LON=160.273
SUMMIT_LAT=54.593
ORBIT=DSC
EVENTS="quake:2025-07-29T23:24 eruption:2025-08-03T00:00"
```

Copy the AOI polygon from [ASF Vertex](https://search.asf.alaska.edu); longitudes beyond ±180°, such as −199.88, work. Leave `BURST`, `START` and `END` empty: step 1 picks the burst, and the download covers the whole archive from October 2014 to today.

**3. Check sections 2 and 3** for your region: the switches, the snow-free months and the elevation bands ([details](#the-configuration-file)).

**4. Run the steps** inside the project folder:

```bash
cd Krasheninnikov_DSC
bash run.sh status     # what is done, the switches and the event table
bash run.sh 1-3        # bursts, DEM and orbit files
bash run.sh 4          # optional: COMPASS on two dates, with time and memory per date
bash run.sh 5          # geocoded SLCs of all dates
bash run.sh 6          # land mask and snow screening   -> look at snow_screening.png, set SEL_*
bash run.sh 7          # date selection                 -> look at date_selection.png
bash run.sh 8          # dolphin phase linking
bash run.sh 9          # quality check                  -> choose DOLPHIN_REF_POINT
bash run.sh 10-13      # time series, velocity per period, interferograms, MintPy
```

Step 2 needs only the burst list of step 1, so you can start it in a second terminal while step 1 downloads.

## The configuration file

`config.cfg` is a bash file of `KEY=value` lines with no spaces around `=`. Values with spaces go in double quotes. Sections 0 to 4 change from project to project; section 5 and below hold technical defaults. [`config_template.cfg`](config_template.cfg) explains every key in a comment.

**Section 0, computer.** `CONDA_BIN`, the `ENV_*` names and `BURST_DB`. You set them once, in `examples/default.cfg`.

**Section 1, project.**

| Key | Meaning |
|---|---|
| `SITE` | Short name, one word (letters, digits, `_` or `-`), used in titles and file names |
| `AOI` | WKT polygon of the area of interest, in double quotes |
| `SUMMIT_LON`, `SUMMIT_LAT` | Summit or any target point, in degrees; empty means the centre of the AOI |
| `ORBIT` | `ASC` or `DSC`; needed when `BURST` is empty |
| `EVENTS` | `name:YYYY-MM-DDTHH:MM` in UTC, space separated; empty means no events |
| `BURST` | Full burst ID such as `060_127476_IW1`; empty means step 1 chooses it |
| `POL` | `VV` (default), `VH`, `HH` or `HV` |
| `START`, `END` | Download window, `YYYY-MM-DD`; empty means October 2014 to today |
| `BURST_DIR` | Burst folder of another project, to reuse its data; empty means this folder |

**Section 2, switches.** Every later step works with either choice.

| Key | Values | Effect |
|---|---|---|
| `LANDMASK` | `worldcover` or `none` | Remove sea and lakes with ESA WorldCover 2021, or keep every pixel |
| `SNOW_SCREENING` | `yes` or `no` | Snow tests in steps 6 and 7; `no` for snow-free sites |
| `MAKE_KMZ` | `yes` or `no` | Google Earth files in steps 10 to 12 |
| `DOLPHIN_GPU` | `yes` or `no` | dolphin on the GPU or on the CPU |
| `MINTPY_IFGRAM` | `yes` or `no` | Write `inputs/ifgramStack.h5` in step 13 |
| `DERAMP` | `no`, `linear` or `quadratic` | Remove an orbital or long-wavelength ramp from each date after step 10 |

**Section 3, season and elevation.**

| Region | `SEL_MONTHS` | `SNOW_REF_MONTHS` |
|---|---|---|
| Northern high latitudes with snow (Kamchatka, Alaska) | `"6 7 8 9 10"` | `"8 9"` |
| Southern hemisphere with snow (Andes) | `"12 1 2 3 4"` | `"2 3"` |
| Tropics, no snow | empty, with `SNOW_SCREENING=no` | not used |

`SNOW_BANDS` divides the terrain into elevation bands, in metres of ellipsoid height. Choose them from the height of the site: `"0 500 1000 9000"` for a summit near 1900 m, `"0 1000 2000 9000"` near 3000 m. `SEL_MID_BAND` and `SEL_HIGH_BAND` name two of these bands, such as `500-1000m` and `1000-9000m`, for the tests of step 7. The winter shading in the figures follows the latitude of the AOI.

**Section 4, values you set after looking at the results.**

| After | Look at | Then set |
|---|---|---|
| step 6 | `snow_screening.png` | `SEL_WET_MID`, `SEL_WET_HIGH`, `SEL_COH_HIGH`: the snow thresholds of step 7 |
| step 7 | `date_selection.png` and `.csv` | `SEL_EXCLUDE_DATES`, `SEL_START`, `SEL_END`: dates removed by hand, date range |
| step 8 | the interferograms of the network | `QC_IFG_PAIRS`: interferograms drawn in step 9 |
| step 9 | `qc_*.png`, `reference_candidates.csv` | `DOLPHIN_REF_POINT`: `"row col"`, `"lat lon"` or `auto` |
| step 10 | the velocity map and the time series | `VEL_PERIODS`, `VEL_EXCLUDE_DATES`, `IFG_EXPORT_PAIRS`, `IFG_SEQUENCE` |

With `EVENTS` set, the package fills `QC_IFG_PAIRS`, `VEL_PERIODS`, `IFG_EXPORT_PAIRS` and `IFG_SEQUENCE` for you when you leave them empty ([details](#events-automatic-pairs-and-periods)).

**Sections 5 to 11, technical defaults.** They suit a 5 × 10 m SLC grid and a dolphin output of 20 × 20 m. The keys you are most likely to change:

| Key | Default | Meaning |
|---|---|---|
| `CSLC_DX`, `CSLC_DY` | `5`, `10` | Pixel spacing of the geocoded SLCs in metres (OPERA standard); names the folder `cslc_5x10m/` |
| `CSLC_BBOX` | empty | Crop the SLCs to `"W S E N"` in degrees |
| `NJOBS`, `NTHREADS` | `6`, `3` | COMPASS dates at once and threads per date: keep NJOBS × 6 GB below the free RAM and NJOBS × NTHREADS near the number of cores minus 2 |
| `DOLPHIN_STRIDE_X`, `DOLPHIN_STRIDE_Y` | `4`, `2` | dolphin pixel = SLC pixel × stride, here 20 × 20 m; names the folder `dolphin_5x10m_st4x2/` |
| `DOLPHIN_HALF_WINDOW_X`, `DOLPHIN_HALF_WINDOW_Y` | `11`, `5` | Phase-linking window of (2X+1) × (2Y+1) SLC pixels |
| `DOLPHIN_BANDWIDTH` | `3` | Interferogram network: each date with its 3 nearest dates |
| `DOLPHIN_BOUNDS_WKT` | `none` | Crop the dolphin output to `aoi` or to a WKT polygon |
| `DOLPHIN_UNWRAP_METHOD` | `snaphu` | `snaphu`, `spurt`, `whirlwind`, `icu` or `phass` |
| `DOLPHIN_SNAPHU_TILES` | `"2 4"` | SNAPHU tiles (rows, columns), followed by one pass over the whole burst |
| `REF_MIN_KM`, `REF_MAX_KM` | `5`, `15` | Distance of the reference candidates from the summit |
| `VEL_TCOH_MIN` | `0.5` | Pixels below this temporal coherence stay out of the maps, KMZ files and MintPy mask |
| `MINTPY_CRS` | `latlon` | `latlon` (WGS84 grid, works with every MintPy tool) or `utm` (exact dolphin pixels) |
| `MINTPY_AREA` | `aoi` | `aoi` (AOI plus `MINTPY_AOI_BUFFER_KM`) or `burst` |

Sections 8 and 10 hold every dolphin option with its default. An empty value means the default and `none` means no value; options marked `(speed)` never change the result. If your dolphin version lacks an option, the step prints a NOTE and goes on. The full list of what dolphin received is in `dolphin_config_stage1.yaml` and `dolphin_config_stage2.yaml`.

## Running steps

| Command, in the project folder | Effect |
|---|---|
| `bash run.sh status` | What is done, the switches and the event table |
| `bash run.sh edit` | Open `config.cfg` in gedit |
| `bash run.sh 7` | Run step 7 |
| `bash run.sh 1-5` | Run steps 1 to 5 and stop at the first error |
| `bash run.sh 6 7` | Run steps 6 and 7 |
| `bash run.sh 8 --summary` | Only the summary part of step 8 (also for step 10) |
| `bash run.sh 12 --sequence` | Step 12 for the consecutive pairs of `IFG_SEQUENCE` |
| `bash run.sh 13 --periods` | Only the per-period time series of step 13 |

`run.sh` holds the path of the package and passes the project's `config.cfg` to `run_steps.sh`. Each step runs in the foreground of your terminal, activates its own conda environment and appends its output to a log in `logs/`. You can also call a step script yourself, from the project folder or with the configuration file as argument:

```bash
bash ~/s1_burst_insar/step7_select_dates.sh /data/insar/Krasheninnikov_DSC/config.cfg
```

The scripts look for the configuration in this order: an argument ending in `.cfg`, the variable `S1_CONFIG`, then `config.cfg` in the current folder.

## Step-by-step guide

Steps 1 to 5 work in the burst folder (`BURST_DIR`, or the project folder when it is empty); steps 6 to 13 work in the project folder. Steps 9 to 13 only read the dolphin results and add their own files.

### Step 1: Burst download

`step1_download_bursts.sh` · environment `ENV_DOWNLOAD`

**Burst choice**, only when `BURST` is empty. The step searches ASF for bursts of the `ORBIT` direction that contain the summit. Among them it takes the one with the largest share of the AOI inside, and on a tie the one whose edge lies farthest from the summit. It writes the burst ID into `config.cfg` (the old file stays as `config.cfg.before_auto`), keeps the table of candidates in `inventory/burst_choice.txt` and goes on with that burst.

**1A, inventory.** The step lists every date of `BURST` and `POL` between `START` and `END`, one product per date, and downloads nothing. It prints the number of images per month and year, the longest gaps, the satellites, the track direction and the share of the AOI inside the burst, and estimates the download size. If the AOI lies outside the burst on every date, the step stops here.

**1B, download.** burst2safe fetches each date as one SAFE file that holds this burst only, with up to three attempts per date. The `--all-anns` option makes the files readable for s1-reader and COMPASS.

- **Needs:** the Earthdata login in `~/.netrc`.
- **Writes:** `burst_id.txt`; in `inventory/` the date list `burst_inventory_<BURST>.csv`, `burst_bbox_<BURST>.txt`, `aoi_<BURST>.wkt` and `burst_footprints_<BURST>.geojson` (open it in QGIS); `safe/*.SAFE`; `logs/step1_failed_dates.txt`.
- **Check:** "dates requested" equals "SAFE on disk", with "failed: 0" and "SAFE with a TIFF count other than 1: 0".
- **Run again** to retry failed dates or to add new acquisitions. If you stopped the step with Ctrl+C in the middle of a SAFE, delete that last SAFE first.

`burst_id.txt` ties the folder to one burst: a configuration that points another `BURST` at this folder stops with an error.

### Step 2: DEM

`step2_download_dem.sh` · environment `ENV_DEM`

sardem downloads the Copernicus GLO-30 DEM over the whole burst plus `DEM_PAD` degrees and converts it to heights above the WGS84 ellipsoid, as COMPASS expects. A burst footprint listed east of 180° goes back to the −180 to 180 range for sardem; a DEM box that crosses the antimeridian gives a warning. Because the DEM covers the whole burst, every site on this burst can use it.

- **Needs:** `inventory/burst_bbox_<BURST>.txt` from step 1A, so the step can run while step 1 still downloads.
- **Writes:** `dem/S1_<BURST>_COP_DEM.tif` and a hillshade quick-look, `dem/S1_<BURST>_COP_DEM_quicklook.png`.
- **Check:** "DEM covers the whole burst: True", and a height range that fits the highest mountain in the burst.

The step skips the download when the DEM exists; delete the file to download it again.

### Step 3: Orbit files

`step3_download_orbits.sh` · environment `ENV_COMPASS`

sentineleof downloads the precise orbit (POEORB) of each SAFE from ASF, or the restituted orbit (RESORB) for dates younger than about 20 days, when POEORB is not out yet. A check then confirms that every SAFE has an orbit file of the same satellite that covers its acquisition time.

- **Writes:** `orbits/*.EOF` and `logs/step3_missing_orbits.txt`.
- **Check:** "SAFE without orbit: 0". For recent dates, run the step again a few weeks later to get POEORB in place of RESORB.

### Step 4: COMPASS test on two dates (optional)

`step4_compass_test.sh` · environment `ENV_COMPASS`

The step tries COMPASS on two dates, with the same settings as step 5.

- **4A** copies `BURST_DB` into `SQLite/` and prints the row of this burst: the output EPSG code and the bounds.
- **4B** applies the single-burst patch to COMPASS (see [Requirements](#requirements)).
- **4C** picks two test dates inside `SEL_MONTHS`: the latest S1B, S1C or S1D date and the S1A date closest to it, so that two satellites are tested. `TEST_DATE1` and `TEST_DATE2` replace this choice.
- **4D** runs COMPASS and prints the time and peak memory of each date.
- **4E** checks that both SLCs share one grid and draws amplitude, interferometric phase and coherence at 8 × 4 looks.
- **Writes:** `compass_test/` with the two SLCs and `pair_<date1>_<date2>_check.png`.
- **Check:** the EPSG code is the UTM zone of the site (32657 near 160° E); "same geogrid: True"; high coherence on bare rock and lava; smooth phase in coherent areas. Messages about `SetSpatialRef`, the RFI annotation and "Output EPSG: 4326" are harmless.

Step 5 does not need this step. Run it for a new burst or a new pixel spacing: the memory of one date tells you how many dates step 5 can run at once.

### Step 5: Geocoded SLC stack

`step5_compass_stack.sh` · environment `ENV_COMPASS`

COMPASS geocodes every SAFE, `NJOBS` dates at a time with `NTHREADS` threads each.

- **5A** applies the patch and copies the burst database when needed, checks free disk and RAM, estimates the run time and compares the COMPASS settings with `compass_settings.txt` of the output folder.
- **5B** writes a runconfig and a run file per date with `s1_geocode_stack.py`, using absolute paths.
- **5C** runs the dates and prints one line for each: `OK`, `SKIP` (done before) or `FAIL` (see its log in `cslc_5x10m/logs/`). A date counts as done only when COMPASS finished and its `.h5` file exists.
- **5D** prints a summary and ends with an error when a date failed, so `run.sh` stops there.
- **Writes:** `cslc_5x10m/t<burst>/<date>/*.h5` (the dolphin input), the runconfigs, run files and logs, and `cslc_5x10m/logs/failed_dates.txt`.
- **Check:** "FAIL 0", and as many SLCs as run files.
- **If a date fails** a second time, read the end of its log (`tail -30 cslc_5x10m/logs/run_<date>_*.log`). A broken SAFE goes into `CSLC_EXCLUDE_DATES`.
- **If the step is slow,** with much more than about 90 s per date, the disk is the limit: stop with Ctrl+C, lower `NJOBS` and run again.

The folder name follows the pixel spacing, so a new `CSLC_DX` or `CSLC_DY` gets its own folder. A change of another COMPASS setting at the same spacing stops the step: restore the old value or delete the folder. As a guide, 301 dates took 1.5 to 3 hours with 6 jobs of 3 threads, and 236 dates of Great Sitkin took 2 hours.

### Step 6: Land mask and snow screening

`step6_mask_snow.sh` · environment `ENV_COMPASS`

**6A, mask.** The step always makes a mask on the exact SLC grid (1 = keep, 0 = ignore), because dolphin and the later steps use it. With `LANDMASK=worldcover`, it reads ESA WorldCover 2021 (10 m) for this area from ESA's public bucket, removes sea and lakes, trims `MASK_BUFFER` metres of coast and drops land patches smaller than `MASK_MINAREA` km². With `LANDMASK=none`, it keeps every valid pixel of the burst and needs no internet.

**6B, snow screening** (`SNOW_SCREENING=yes`). The step multilooks every SLC (`SNOW_LOOKS`, by default 8 × 4 pixels, or 40 × 40 m cells) and computes, per date and per elevation band on land:

- `dsig`, the backscatter change in dB against the median of the snow-free reference months (`SNOW_REF_MONTHS`);
- `wet`, the share of land cells with `dsig` below −3 dB, the wet-snow criterion of Nagler and Rott (2000);
- `coh`, the coherence with the previous and the next date, which dry snow and snowfall lower.

With `SNOW_AREA=aoi`, the statistics cover land inside the AOI plus `SNOW_AOI_BUFFER_KM`, so the date selection follows your volcano and not the other high mountains of the burst. The multilooked stack stays in `ml_stack.h5` in the burst folder. When you change only `SNOW_BANDS`, `SNOW_REF_MONTHS`, `SNOW_AREA`, the buffer or the AOI, the step reads no SLC again and finishes in seconds.

- **Writes:** `masks/landmask_5x10m.tif` and `.png` (burst folder); `screening_5x10m/snow_screening.csv` and `snow_screening.png`.
- **Look at** `snow_screening.png`. Winters (shaded: November to April in the north, May to October in the south) should show a high `wet` share or a low coherence. Set `SEL_WET_MID`, `SEL_WET_HIGH` and `SEL_COH_HIGH` from it.
- **Check:** a WARNING next to a band means fewer than 100 land cells; change `SNOW_BANDS` or `SNOW_AOI_BUFFER_KM`.
- **Time:** the first run reads all SLCs, which takes about 30 to 60 minutes with about 4 GB of RAM per worker (`SNOW_WORKERS`).

### Step 7: Date selection

`step7_select_dates.sh` · environment `ENV_COMPASS`

The step keeps a date when it lies between `SEL_START` and `SEL_END`, its month is in `SEL_MONTHS` and it is not in `SEL_EXCLUDE_DATES`. With snow screening on, the date must also pass three tests: `wet` of the middle band at most `SEL_WET_MID`, `wet` of the high band at most `SEL_WET_HIGH`, and the best coherence of the high band with a neighbouring date at least `SEL_COH_HIGH`. The step takes seconds, so change the values and run it again as often as you need.

- **Writes:** in `screening_5x10m/`, the dolphin input `cslc_selected.txt`, `date_selection.csv` with the reason for each excluded date, and `date_selection.png`.
- **Check:** the dates kept per year and the exclusions per test. The step warns when fewer than 10 dates remain.
- With `EVENTS` set, the step also prints the event table: the nearest images before and after each event, and the pairs and periods that follow from them.

### Step 8: dolphin phase linking

`step8_dolphin_wrapped.sh` · environments `ENV_DOLPHIN`, summary in `ENV_PLOT`

- **8A** writes the dolphin configuration from `config.cfg` and validates it with dolphin's own configuration class. With `DOLPHIN_BLOCK_SHAPE=auto`, it picks the largest processing block whose memory estimate stays below 25 % of the free GPU memory. Unwrapping and inversion stay off in this stage.
- **8B** runs `dolphin run`.
- **8C** counts the interferograms and closure-phase files, prints the temporal coherence on land for the burst and the AOI, and saves a quick-look.
- **Writes:** `dolphin_5x10m_st4x2/` with `dolphin_config_stage1.yaml`, `phase_linking_settings.txt` and `interferograms/` (wrapped interferograms, temporal coherence, phase similarity, amplitude dispersion, closure phase, CRLB).
- **Check:** the temporal coherence in the AOI and `temporal_coherence_*_quicklook.png`.

The settings stamp guards the folder. If you change a phase-linking option or the date list, step 8 stops and asks you to restore the old values or to delete the dolphin folder. `bash run.sh 8 --summary` repeats 8C on its own.

### Step 9: Quality check and reference point

`step9_qc_reference.sh` · environment `ENV_PLOT`

- **9A** prints the temporal coherence on land by elevation band, for the burst and the AOI, and the mean closure phase on coherent pixels of the AOI.
- **9B** finds up to six reference candidates, at least 700 m apart. A candidate lies `REF_MIN_KM` to `REF_MAX_KM` from the summit, has a 3 × 3 temporal coherence of at least `REF_TCOH_MIN`, lies at least `REF_EDGE_KM` from the edge of valid data (burst edge, sea, lakes), and connects to the volcano through pixels with a coherence of at least `REF_CONNECT_TCOH`. The last test keeps unwrapping errors from sitting between the reference and the volcano.
- **9C** draws `qc_tcoh_full.png` (whole burst), `qc_aoi_quality.png` (temporal coherence, phase similarity, closure phase and amplitude dispersion around the AOI), `qc_ifgs.png` (three short pairs on top, the three longest pairs below) and `qc_ifgs_selected.png` (the pairs of `QC_IFG_PAIRS`).
- **Writes:** `dolphin_5x10m_st4x2/qc/` with the figures and `reference_candidates.csv` (row, column, latitude, longitude, height, distance, coherence and more).
- **Then set** `DOLPHIN_REF_POINT`:
  - `"row col"` from the table, in the dolphin grid;
  - `"lat lon"` in degrees, such as `"54.5512 160.1987"`, which is the same ground point for an ascending and a descending project;
  - `auto` for candidate 1. Step 10 runs step 9 first if the table is missing. Look at the figures before you trust it.

### Step 10: Unwrapping and time series

`step10_dolphin_unwrap_ts.sh` · environments `ENV_DOLPHIN`, summary in `ENV_PLOT`

- **10A** builds the stage-2 configuration: the stage-1 configuration of step 8 plus the unwrapping and time-series options and the reference point. dolphin reuses the phase-linking results and does not repeat them. The step prints the coherence at the reference pixel and the size of the SNAPHU tiles.
- **10B** runs `dolphin run`. When the unwrapping or time-series settings differ from the last run, the step first moves the affected outputs to `old_outputs_<time>/` (it never deletes them) and then redoes that part. It also repairs a known stop of dolphin 0.42.x, a missing `*.unw.zeroed.tif` file when interpolation and masking are both on, and runs dolphin again.
- **10C** prints the velocity at the reference (close to 0) and in the AOI, and saves a velocity quick-look and KMZ named after the fit period.
- With `DERAMP=linear` or `quadratic`, the step then removes a ramp from every date and writes the result to `timeseries_deramped/`. The fit uses land pixels with a coherence of at least `DERAMP_TCOH_MIN` outside the AOI plus `DERAMP_EXCLUDE_KM`, so the signal of the volcano stays. `deramp_check.png` and `ramps.csv` show the result, and steps 11 to 13 then use the deramped series.
- **Writes:** `unwrapped/*.unw.tif`, `timeseries/<first date>_<date>.tif` (metres), `timeseries/velocity.tif` (m/yr), `dolphin_config_stage2.yaml`, and `settings.txt` stamps in `unwrapped/` and `timeseries/`.
- **Sign:** positive LOS values mean motion toward the satellite.

The velocity of step 10 is one straight line through all dates, a co-eruptive step included. Step 11 fits periods separately.

### Step 11: Velocity per period

`step11_velocity_periods.sh` · environment `ENV_PLOT`

For each period of `VEL_PERIODS` (`name:YYYY-MM-DD:YYYY-MM-DD`), the step fits a straight line per pixel to the dates inside the period and writes the LOS velocity and its standard error in mm/yr. Dates between two periods, such as the step of an eruption, belong to no fit. `VEL_EXCLUDE_DATES` leaves noisy dates out, as `mintpy.velocity.excludeDate` does, and a period with fewer than `VEL_MIN_DATES` dates is skipped. With `VEL_PERIODS` empty, the step fits one period with all dates.

- **Writes:** in `velocity_periods/`, `velocity_<name>_<first>_<last>_mm_yr.tif` and `velocity_std_<name>_<first>_<last>_mm_yr.tif` for each period, a KMZ for each, and quick-looks of all periods side by side.
- **Check:** the velocity at the reference (close to 0) and the AOI statistics of each period.

### Step 12: Interferogram export

`step12_export_ifg.sh` · environment `ENV_PLOT`

For each pair of `IFG_EXPORT_PAIRS`, the step exports six layers: wrapped phase, unwrapped phase (re-referenced), LOS displacement in mm, coherence, connected components, and the misfit between the interferogram and the time series. Each layer comes as GeoTIFF, as PNG (whole burst and AOI zoom) and as KMZ. An overview PNG shows all six layers, and `<pair>_info.txt` lists the input files, the reference, the sign and the AOI statistics. The share of AOI pixels whose misfit exceeds half a fringe (13.9 mm) points to unwrapping errors.

- With `IFG_EXPORT_PAIRS` empty and no `EVENTS`, the step exports the pair across each gap between the periods of `VEL_PERIODS`.
- `--sequence` exports every consecutive pair between the two dates of `IFG_SEQUENCE`, plus `sequence_overview_<first>_<last>.png` and `sequence_summary.txt`.
- A pair must exist in the dolphin network, where each date has its `DOLPHIN_BANDWIDTH` nearest dates. For a missing pair, the step lists the pairs it has with those dates.
- **Writes:** `ifg_<date1>_<date2>/` and `ifg_sequence_<first>_<last>/` in the dolphin folder.

The sign of the displacement comes from a regression against the time series over the same interval. One fringe equals 27.7 mm of LOS change (C band, wavelength 5.55 cm).

### Step 13: MintPy export

`step13_export_mintpy.sh` · environment `ENV_MINTPY`

- **13A** writes the MintPy files: `timeseries.h5` (metres, re-referenced to the 3 × 3 reference pixels), `temporalCoherence.h5`, `inputs/geometryGeo.h5` and, with `MINTPY_IFGRAM=yes`, `inputs/ifgramStack.h5`. The geometry (height, incidence and azimuth angles, slant range, water mask) comes from the orbit stored in an SLC file and from the DEM. Pixels with data on only some dates become NaN on all dates, as MintPy requires.
- **13B** runs MintPy: `generate_mask.py` makes `maskTempCoh.h5` (coherence of at least `VEL_TCOH_MIN`, land only), `temporal_average.py` makes `avgSpatialCoh.h5`, `timeseries2velocity.py` makes `velocity.h5` and one `velocity_<period>.h5` per period, leaving out `VEL_EXCLUDE_DATES`, and `view.py` draws quick-looks.
- **13C** writes `timeseries_<period>.h5` for each period, zero on the first date of the period. `--periods` repeats 13C on its own.
- **Writes:** `dolphin_5x10m_st4x2/mintpy_<MINTPY_AREA>_<MINTPY_CRS>/`, for example `mintpy_aoi_latlon/`.
- **Then** use MintPy as usual, for example `tsview.py timeseries.h5 -m maskTempCoh.h5`.

dolphin gives no perpendicular baselines, so `bperp` is zero in these files and the DEM-error correction of MintPy does not apply. With `DERAMP` on, the step also writes `timeseries_ramp.h5`, and the velocities come from it as `velocity_ramp*.h5`, following MintPy's naming of ramp-removed data.

## Events: automatic pairs and periods

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/img/events-dark.svg">
    <img src="docs/img/events-light.svg" width="100%" alt="Schematic time line: one interferogram pair spans each event, the velocity periods run before the quake and after the eruption, and the interferogram sequence runs from the last image before the quake to the last image of that year">
  </picture>
</p>

`EVENTS` lists earthquakes, eruptions or any other moments as `name:YYYY-MM-DDTHH:MM` in UTC. Seconds are optional, a date alone means 00:00, and each event needs its own name. The package compares the events with the acquisition times of the stack and fills each of these keys that you leave empty:

| Key | Value derived from the events |
|---|---|
| `QC_IFG_PAIRS`, `IFG_EXPORT_PAIRS` | For each event, the last image before it and the first image after it; two events in one gap share one pair |
| `VEL_PERIODS` | `pre-<first event>`, `<event>-to-<next event>` and `post-<last event>`, each from its first to its last image; a period with fewer than `VEL_MIN_DATES` dates is left out |
| `IFG_SEQUENCE` | From the last image before the first event to the last image of that year (the year of the first image after the last event) |

- The dates come from step 7 (`cslc_selected.txt`), or before step 7 from the inventory of step 1.
- The acquisition time of each date comes from the ASF file ID or the SAFE name, so an event and an image on the same day are ordered by the hour. A date without a known time counts as noon, with a warning.
- A key that you fill in yourself is used as written.
- Step 7 and `bash run.sh status` print the event table, and steps 8 to 13 write the values they use at the top of their logs.

The figure shows the case where a single image falls between the two events: that image is too few for a period of its own, so the two velocity periods are pre-quake and post-eruption.

## Several projects

| Case | Command |
|---|---|
| Other track of the same site | `bash ~/s1_burst_insar/new_project.sh Krasheninnikov_ASC --from /data/insar/Krasheninnikov_DSC` |
| Second site on the same burst | `bash ~/s1_burst_insar/new_project.sh Kronotsky_DSC --from /data/insar/Krasheninnikov_DSC --same-burst` |
| Start from the bare template | `bash ~/s1_burst_insar/new_project.sh NewSite --empty` |
| Package moved to another folder | `bash <new package path>/new_project.sh --launcher /data/insar/Krasheninnikov_DSC` |
| Configuration from an older version | `bash ~/s1_burst_insar/new_project.sh --upgrade /data/insar/Krasheninnikov_DSC/config.cfg` |

- **Other track.** The new project keeps the site, AOI, summit, events and all your settings, and clears the keys that belong to one burst and its dates: `BURST`, `ORBIT`, `BURST_DIR`, the test dates, the excluded dates, the reference point, the pairs, the periods and the sequence. Set `ORBIT` to the other direction; step 1 then finds the burst, and the pairs and periods follow from the dates of the new track. `start.sh` does the same when you answer yes to its question. A reference point given as `"lat lon"` keeps both tracks on the same ground point.
- **Same burst.** `BURST_DIR` points to the burst folder of the first project, so its SAFE files, DEM, SLCs and mask serve both. Fill in `SITE`, `AOI`, the summit and `EVENTS`, keep `LANDMASK` and the `MASK_*` keys as in the first project, and start at step 6.
- **Moved package.** `--launcher` rewrites `run.sh` and nothing else.
- **Older configuration.** `--upgrade` rewrites the file in the current layout, keeps every value, gives new keys their defaults, lists them, and leaves the old file as `config.cfg.bak_<time>`.
- `--from` also accepts a configuration file or the name of a file in `examples/`. Add `--no-edit` to skip gedit.

To change your usual settings for future projects, such as a conda environment or the path of the burst database, edit `examples/default.cfg`.

## Folders and files

The package:

```
s1_burst_insar/
├── start.sh                     interactive start of a project
├── new_project.sh               makes a project folder with config.cfg and run.sh
├── run_steps.sh                 runs the steps (the run.sh of each project calls it)
├── step1_download_bursts.sh     ... step13_export_mintpy.sh, the thirteen steps
├── config_template.cfg          every key, with comments
├── examples/default.cfg         your usual settings; new projects start from it
├── lib/                         common.sh (shared start of every step), events.py, dolphin_options.py,
│                                compass_patch.py, deramp.py, s1tools.py, kmz_tools.py
├── README_fa.txt                notes in Persian; step1_guide.txt to step6_guide.txt as well
└── docs/                        figures of this page (make_figures.py draws them)
```

A project after step 13, with the default settings:

```
Krasheninnikov_DSC/
├── config.cfg  run.sh
├── logs/                        one log per step
├── burst_id.txt  inventory/  safe/  orbits/  dem/  SQLite/  compass_test/
├── cslc_5x10m/                  geocoded SLCs, one folder per date
├── masks/                       landmask_5x10m.tif
├── screening_5x10m/             snow table, date list and figures (steps 6 and 7)
└── dolphin_5x10m_st4x2/
    ├── interferograms/          wrapped phase and quality layers (step 8)
    ├── qc/                      reference candidates and figures (step 9)
    ├── unwrapped/  timeseries/  step 10 (and timeseries_deramped/ with DERAMP)
    ├── velocity_periods/        step 11
    ├── ifg_<date1>_<date2>/     step 12
    └── mintpy_aoi_latlon/       step 13
```

With `BURST_DIR` set, the burst data (from `burst_id.txt` to `masks/`, and `ml_stack.h5` of step 6) live in that folder instead.

## Running again after a change

| You change | What happens |
|---|---|
| `CSLC_DX` or `CSLC_DY` | Step 5 writes a new folder `cslc_<DX>x<DY>m/`; the old one stays |
| Another `CSLC_*` key at the same spacing | Step 5 stops; restore the value or delete the SLC folder |
| `LANDMASK`, `MASK_BUFFER`, `MASK_MINAREA` | Step 6 makes a new mask; in a shared burst folder it stops instead |
| `SNOW_LOOKS`, the SLC dates or the mask | Step 6 reads the SLCs again |
| `SNOW_BANDS`, `SNOW_REF_MONTHS`, `SNOW_AREA`, `SNOW_AOI_BUFFER_KM`, `AOI` | Step 6 redraws the table and figure in seconds |
| `SEL_*` keys | Run step 7 again; it takes seconds |
| `DOLPHIN_STRIDE_X`, `DOLPHIN_STRIDE_Y` | Step 8 writes a new dolphin folder |
| Another phase-linking option, or the date list | Step 8 stops; restore the values or delete the dolphin folder |
| An unwrapping option | Step 10 moves the unwrapped files, the time series and later results to `old_outputs_<time>/` and redoes them |
| A time-series option or `DOLPHIN_REF_POINT` | Step 10 moves the time series and later results and redoes them |
| `DERAMP`, `DERAMP_TCOH_MIN`, `DERAMP_EXCLUDE_KM` | Steps 10 to 13 rebuild `timeseries_deramped/` in seconds; dolphin does not run again |
| `DOLPHIN_REF_POINT`, without running step 10 again | Steps 11 to 13 re-reference to the new point and warn; relative motion stays the same |

## Troubleshooting

| Message | What to do |
|---|---|
| `no config file found` | Run the step inside a project folder, or give the configuration file as argument |
| `has Windows line endings` | `sed -i 's/\r$//' config.cfg` |
| `BURST is empty and ORBIT is empty` | Set `ORBIT=ASC` or `ORBIT=DSC`, or give `BURST` |
| `holds the data of burst ..., but BURST=...` | A burst folder holds one burst; make a new project for the other one |
| `BURST_DB not found` | Download the burst database, or find a copy with `find / -name 'opera-burst-bbox-only.sqlite3' 2>/dev/null` |
| `patch anchor not found` | Your COMPASS version differs from the one the patch expects; compare `lib/compass_patch.py` with your COMPASS code |
| `was made with other COMPASS settings` | Restore the `CSLC_*` values, or delete the SLC folder to start it again |
| `the shared mask ... was made with other settings` | Use the same `LANDMASK` and `MASK_*` values as the other sites of the burst folder |
| `SEL_MID_BAND / SEL_HIGH_BAND do not match the bands of step 6` | Use a band name from the list in the message |
| `was made with other phase-linking settings` | Restore the values, or delete the dolphin folder to start it again |
| `this dolphin version has no single_tile_reoptimize` | Set `DOLPHIN_SNAPHU_REOPTIMIZE=no` and `DOLPHIN_SNAPHU_TILES="1 1"` |
| GPU out of memory in step 8 | Set a smaller `DOLPHIN_BLOCK_SHAPE`, such as `"128 128"`, or `DOLPHIN_GPU=no` |
| A pair of `QC_IFG_PAIRS` or `IFG_EXPORT_PAIRS` not found | Only pairs of the nearest-date network exist; pick one that step 12 lists, or raise `DOLPHIN_BANDWIDTH` before step 8 |
| `MintPy >= 1.5 is needed` | Use a MintPy environment of version 1.5 or newer |

## Limitations

- One burst per project. If the AOI reaches beyond the burst, the package processes the part inside it and does not merge neighbouring bursts.
- No tropospheric correction yet; the figures and KMZ files say "before tropospheric correction".
- No DEM-error correction, because dolphin gives no perpendicular baselines.
- A burst that crosses the antimeridian gets a warning only; sardem and COMPASS may fail on it.
- `DERAMP` removes real long-wavelength deformation as well, such as post-seismic motion.

## Credits

s1_burst_insar connects open-source tools and datasets. Please cite them when you publish results:

- [COMPASS](https://github.com/opera-adt/COMPASS) and [s1-reader](https://github.com/opera-adt/s1-reader), from the OPERA project: geocoded SLCs
- [dolphin](https://github.com/isce-framework/dolphin) ([Staniewicz et al., 2024, JOSS](https://doi.org/10.21105/joss.06997)) and [snaphu-py](https://github.com/isce-framework/snaphu-py): phase linking, unwrapping and time series
- [MintPy](https://github.com/insarlab/MintPy): time-series analysis and display
- [burst2safe](https://github.com/ASFHyP3/burst2safe) and [asf_search](https://github.com/asfadmin/Discovery-asf_search), from ASF: burst search and download
- [sardem](https://github.com/scottstanie/sardem) and [sentineleof](https://github.com/scottstanie/sentineleof): DEM and orbit files
- [OPERA burst database](https://github.com/opera-adt/burst_db), [ESA WorldCover 2021](https://esa-worldcover.org) and [Copernicus DEM GLO-30](https://doi.org/10.5270/ESA-c5d3d65)

Snow criterion of step 6: Nagler, T., and Rott, H. (2000). Retrieval of wet snow by means of multitemporal SAR data. *IEEE Transactions on Geoscience and Remote Sensing*, 38(2), 754–765. [doi:10.1109/36.842004](https://doi.org/10.1109/36.842004)

## Author

Mohammadhossein Mohammadnia ([ORCID 0009-0000-2193-2980](https://orcid.org/0009-0000-2193-2980))

Version 0.2. The changes since the previous version are in [CHANGELOG.md](CHANGELOG.md).
