# Quick Start: Running WRF, MPAS, and CM1 with Meteo-Simulations

**Audience:** Researchers and students with individual Linux accounts (VM or shared server).  
**Software:** WRF 4.8.1 (`dmpar`), WPS 4.6.0 (`dmpar` or standalone `ungrib`), MPAS-Atmosphere 8.4.2 (default SMIOL), CM1 r22.0 (MPI + NetCDF).  
**Central installation:** `/opt/Meteo-Simulations/` (read-only for standard users).  
**Working space:** `$HOME/meteo_workspace/<case>` (or `/scratch/METEO/$USER/cases/<case>` on shared servers).  
**Input data:** User-provided GRIB/FNL/ERA5 files (for WRF/MPAS real-data runs) and MPAS mesh files.  

> **Important:** Work **one stage at a time**. Inspect logs, dimensions, and namelists at every **Gate** before advancing. A clean exit code is not proof of scientifically valid output.  
> **New to Linux?** You can type `meteo` anytime to check what is installed, verify libraries, diagnose a failed log in plain English, or create a help bundle.

---

## Prerequisites

Your account must be able to read/execute `/opt/Meteo-Simulations/` and write to your workspace directory (`$HOME/meteo_workspace/` or your assigned `/scratch` path). For real-data **WRF** domains or **MPAS** static terrain generation, optional static map data (`/opt/Meteo-Simulations/WPS_GEOG/`) must also be installed (`meteo install geog` by an administrator).

In a new terminal session, load the environment and initialize your helper variables (new Bash logins auto-load `env.sh`, but sourcing explicitly confirms everything is active):

```bash
source /opt/Meteo-Simulations/env.sh

# Single VM default (on a shared server, change to e.g. /scratch/METEO/$USER/cases)
CASE_ROOT="$HOME/meteo_workspace"
mkdir -p "$CASE_ROOT"

# Verify the shared installation, libraries, and MPI launch
meteo status
meteo doctor --check-bins
```

Set `CASE_ROOT` and `CASE` again whenever you open a new terminal session. Coordinate CPU and memory usage with other users on shared servers—this toolkit is **not a job scheduler**.

---

## Workflow A — WRF + WPS (Real-Data Run)

### Step A1 — Create a separate case directory

Never overwrite an existing case or run simulations inside `/opt/Meteo-Simulations/`.

```bash
CASE_NAME=wrf-example
CASE="$CASE_ROOT/$CASE_NAME"

if [[ -e "$CASE" ]]; then
  echo "ERROR: $CASE already exists. Pick a new CASE_NAME." >&2
else
  mkdir -p "$CASE"/{wps,wrf,inputs/grib}
  echo "Created $CASE"
fi
```

Set up `wps/` with linked executables and **copied** editable files:

```bash
cd "$CASE/wps"
ln -sf "$WPS_DIR"/*.exe "$WPS_DIR/link_grib.csh" .
ln -sf "$WPS_DIR/geogrid" "$WPS_DIR/ungrib" "$WPS_DIR/metgrid" .
ln -sf "$WPS_DIR/ungrib/Variable_Tables/Vtable.GFS" Vtable   # Change for non-GFS/FNL data

# Copy namelist.wps so edits stay inside your case
[[ -f namelist.wps ]] || cp "$WPS_DIR/namelist.wps" .

# Point to the shared WPS_GEOG directory and WPS tables (prevents symlink lookup issues)
if [[ -d "$GEOG_DIR/topo_30s" ]]; then
  sed -i "s|geog_data_path.*|geog_data_path = '${GEOG_DIR}/',|" namelist.wps
fi
grep -q 'opt_geogrid_tbl_path' namelist.wps || \
  sed -i "/geog_data_path/a \ opt_geogrid_tbl_path = '${WPS_DIR}/geogrid/'," namelist.wps
grep -q 'opt_metgrid_tbl_path' namelist.wps || \
  sed -i "/fg_name/a \ opt_metgrid_tbl_path = '${WPS_DIR}/metgrid/'," namelist.wps
```

Set up `wrf/` with linked executables/physics tables and a writable copy of `namelist.input`:

```bash
cd "$CASE/wrf"
ln -sf "$WRF_DIR/run/"* .
if [[ -L namelist.input || ! -f namelist.input ]]; then
  rm -f namelist.input
  cp "$WRF_DIR/test/em_real/namelist.input" .
fi
```

**Review before proceeding:** Edit `$CASE/wps/namelist.wps` to set your intended dates, `interval_seconds`, projection, `e_we`/`e_sn`, `dx`/`dy`, nesting settings, and `geog_data_res`. Default namelists are **not** guaranteed to fit your experiment. For nested runs (`max_dom > 1`), verify every domain's start/end dates carefully.

### Step A2 — Run geogrid and review domains

```bash
cd "$CASE/wps"
./geogrid.exe 2>&1 | tee geogrid.log
ls -lh geo_em.d0*.nc
```

**Gate:** Confirm clean completion in `geogrid.log`, the expected number of `geo_em.d0*.nc` files (e.g., `d01`–`d03` for a three-domain case), and sensible domain extent, terrain, and land-use fields.

### Step A3 — Place GRIB files, link, and run ungrib

Copy or symlink your GRIB/FNL/ERA5 files into `$CASE/inputs/grib/` first (Meteo-Simulations does not download weather forcing automatically), confirm `$CASE/wps/Vtable` matches your dataset (e.g., `Vtable.GFS` for GFS/FNL), then run `ungrib`:

```bash
cd "$CASE/wps"
rm -f GRIBFILE.*

shopt -s nullglob
grib_files=( "$CASE"/inputs/grib/* )
shopt -u nullglob

if (( ${#grib_files[@]} == 0 )); then
  echo "ERROR: No GRIB files found in $CASE/inputs/grib/." >&2
else
  ./link_grib.csh "${grib_files[@]}"
  ls -l GRIBFILE.*
  ./ungrib.exe 2>&1 | tee ungrib.log
  ls -lh FILE:*
fi
```

**Gate:** Confirm clean completion and that `FILE:*` records cover your entire simulation window at the expected interval. **Run `ungrib` only once per forcing dataset**, including for nested WRF runs—and you can reuse these same `FILE:*` files for MPAS.

*(Tip: For ERA5 split into separate pressure-level and surface GRIBs, run `ungrib.exe` separately with `prefix = 'PRES'` and `prefix = 'SFC'`, then either pass `fg_name = 'PRES','SFC'` in `namelist.wps` or concatenate matching timestamps into `FILE:<timestamp>`.)*

### Step A4 — Run metgrid and inspect dimensions

```bash
cd "$CASE/wps"
./metgrid.exe 2>&1 | tee metgrid.log
ls -lh met_em.d0*.nc

FIRST_MET=$(find . -maxdepth 1 -name 'met_em.d01.*.nc' | sort | head -n 1)
if [[ -n "$FIRST_MET" ]]; then
  ncdump -h "$FIRST_MET" | grep -Ei 'num_metgrid_levels|soil|NUM_LAND_CAT|MMINLU'
fi
```

**Gate:** Confirm timestamps cover every domain and match `namelist.input` for `num_metgrid_levels`, `num_metgrid_soil_levels`, `num_land_cat`, and land-use source (`MMINLU`). Check your actual forcing dataset—levels vary by source and year. Metgrid may print floating-point flags after announcing success; investigate missing or corrupted fields rather than treating those flags alone as failure.

### Step A5 — Link metgrid files and run `real.exe`

Guard against empty globs so Bash never creates a literal broken symlink named `met_em.d0*.nc`:

```bash
cd "$CASE/wrf"

shopt -s nullglob
met_files=( "$CASE"/wps/met_em.d0*.nc )
shopt -u nullglob

if (( ${#met_files[@]} == 0 )); then
  echo "ERROR: No met_em files found; check $CASE/wps/metgrid.log." >&2
else
  ln -s -- "${met_files[@]}" .
fi

# Verify links and ensure NO broken symlinks (the find command should print nothing)
ls -lh met_em.d0*.nc
find -L . -maxdepth 1 -name 'met_em.d0*.nc' -type l
```

If links already exist, skip the `ln -s` command instead of overwriting them blindly.

**Filename (`nocolons`) caveat:** WPS writes `met_em` filenames with colons (e.g., `met_em.d01.2025-08-28_18:00:00.nc`). Keep **`nocolons = .false.`** in `namelist.input` while running `real.exe` unless you deliberately created underscore-named links.

Review dates, domain sizes, `num_metgrid_levels`, `num_metgrid_soil_levels`, `num_land_cat`, physics schemes, and conservative `time_step` (typically ~3 × `dx` in km, with `w_damping = 1` for intense convection). Then run:

```bash
cd "$CASE/wrf"
mpirun -np 4 ./real.exe
grep -H 'SUCCESS EM_REAL INIT' rsl.out.* rsl.error.*
ls -lh wrfinput_d0* wrfbdy_d01
```

**Gate:** Confirm `SUCCESS EM_REAL INIT` in the `rsl` logs and all expected `wrfinput_d0*` files plus `wrfbdy_d01`. If it fails, check `rsl.error.0000` or run `meteo fix rsl.error.0000`.

### Step A6 — Run `wrf.exe`

If you need Windows-compatible `wrfout` filenames without colons, switch `nocolons = .true.` **only after** `real.exe` succeeds, and preserve both namelist copies:

```bash
cd "$CASE/wrf"
cp namelist.input namelist.input.real
# Optional: nano namelist.input  (set nocolons = .true.)
cp namelist.input namelist.input.wrf
```

Use `screen` (or `tmux`) so long runs survive SSH disconnects (adjust `-np` to your available cores):

```bash
screen -S wrf-example
cd "$CASE/wrf"
mpirun -np 8 ./wrf.exe
```

Detach with **Ctrl+A**, then **D**; reconnect with `screen -r wrf-example`. After completion:

```bash
cd "$CASE/wrf"
grep -H 'SUCCESS COMPLETE WRF' rsl.out.* rsl.error.*
ls -lh wrfout_d0*
df -h .
```

**Gate:** Confirm `SUCCESS COMPLETE WRF`, full time coverage, acceptable runtime, and no CFL/numerical blow-up warnings in `rsl.error.*`. Note that output timestamps can shift slightly when `time_step` does not divide evenly into `history_interval`.

---

## Workflow B — MPAS-Atmosphere (Real-Data Run)

For real-data MPAS runs, `init_atmosphere_model` reads WPS intermediate `FILE:*` records **directly**—you do **not** need `geogrid.exe`, `metgrid.exe`, `real.exe`, or `wrf.exe`.

### Step B1 — Create an MPAS case directory

```bash
CASE_NAME=mpas-example
CASE="$CASE_ROOT/$CASE_NAME"

if [[ -e "$CASE" ]]; then
  echo "ERROR: $CASE already exists. Pick a new CASE_NAME." >&2
else
  mkdir -p "$CASE"/{ungrib_prep,run}
  echo "Created $CASE"
fi
```

Link MPAS binaries and lookup tables, and copy editable namelist/stream templates:

```bash
cd "$CASE/run"
ln -sf "$MPAS_DIR/init_atmosphere_model" "$MPAS_DIR/atmosphere_model" .

shopt -s nullglob
mpas_tables=(
  "$MPAS_DIR/"*DATA* "$MPAS_DIR/"*.TBL "$MPAS_DIR/"*.DBL
  "$MPAS_DIR/RRTMG"* "$MPAS_DIR/CAM"* "$MPAS_DIR/OZONE"* "$MPAS_DIR/stream_list."*
)
shopt -u nullglob
(( ${#mpas_tables[@]} > 0 )) && ln -sf -- "${mpas_tables[@]}" .

for f in namelist.init_atmosphere streams.init_atmosphere namelist.atmosphere streams.atmosphere; do
  [[ -f "$MPAS_DIR/$f" && ! -f "$f" ]] && cp "$MPAS_DIR/$f" .
done
```

### Step B2 — Prepare `FILE:*` intermediate records (once)

If you already ran `ungrib` for the same event in Workflow A, **skip running `ungrib.exe` again** and link those `FILE:*` records straight into `$CASE/run/` in Step B4.

Otherwise, prepare a minimal standalone `ungrib` folder (no `&geogrid` or `&metgrid` sections required):

```bash
cd "$CASE/ungrib_prep"
ln -sf "$WPS_DIR/ungrib.exe" "$WPS_DIR/link_grib.csh" "$WPS_DIR/ungrib" .
ln -sf "$WPS_DIR/ungrib/Variable_Tables/Vtable.GFS" Vtable   # Match your forcing source

cat << 'EOF' > namelist.wps
&share
 wrf_core = 'ARW',
 max_dom = 1,
 start_date = 'YYYY-MM-DD_HH:MM:SS',
 end_date   = 'YYYY-MM-DD_HH:MM:SS',
 interval_seconds = 21600,
/
&ungrib
 out_format = 'WPS',
 prefix = 'FILE',
/
EOF
```

Edit the dates and `interval_seconds` in `namelist.wps`, place your GRIB files into `/path/to/gribs`, link, and run:

```bash
rm -f GRIBFILE.*
shopt -s nullglob
grib_files=( /path/to/gribs/* )
shopt -u nullglob

if (( ${#grib_files[@]} == 0 )); then
  echo "ERROR: No GRIB files found." >&2
else
  ./link_grib.csh "${grib_files[@]}"
  ./ungrib.exe 2>&1 | tee ungrib.log
  ls -lh FILE:*
fi
```

**Gate:** Confirm clean completion and complete timestamp coverage in `FILE:*`.

### Step B3 — Generate static fields (1 MPI task)

Place your MPAS horizontal mesh (e.g., `x1.*.grid.nc`) into `$CASE/run/`. Edit `namelist.init_atmosphere` and `streams.init_atmosphere` for **static field generation** (pointing `config_geog_data_path` to `/opt/Meteo-Simulations/WPS_GEOG/` if installed), then run on **a single MPI task**:

```bash
cd "$CASE/run"
mpirun -np 1 ./init_atmosphere_model
ls -lh *.static.nc
tail -n 20 log.init_atmosphere.0000.out
```

**Gate:** Confirm no `*.err` failures, clean completion in `log.init_atmosphere.0000.out`, and creation of your static NetCDF file.

### Step B4 — Link `FILE:*` records and generate initial conditions

```bash
cd "$CASE/run"
shopt -s nullglob
int_files=( "$CASE"/ungrib_prep/FILE:* )   # Or point to "$CASE_ROOT/wrf-example/wps/FILE:*"
shopt -u nullglob

if (( ${#int_files[@]} == 0 )); then
  echo "ERROR: No FILE:* records found." >&2
else
  ln -s -- "${int_files[@]}" .
fi
find -L . -maxdepth 1 -name 'FILE:*' -type l   # Should print nothing
```

Update `namelist.init_atmosphere` and `streams.init_atmosphere` to disable static interpolation and enable vertical grid + meteorological interpolation from your `FILE` prefix (plus matching `graph.info.part.<N>` if running with multiple tasks). Then run:

```bash
mpirun -np 1 ./init_atmosphere_model      # Or -np <N> with matching graph.info.part.<N>
tail -n 20 log.init_atmosphere.0000.out
ls -lh *.init.nc
```

**Gate:** Confirm clean completion, no `log.init_atmosphere.*.err` errors, and creation of your `*.init.nc` (and LBC files if running a regional domain).

### Step B5 — Run `atmosphere_model`

Place the mesh partition file matching your core count (e.g., `graph.info.part.8` for `-np 8`) in `$CASE/run/`, review `namelist.atmosphere` and `streams.atmosphere`, and launch inside `screen`:

```bash
screen -S mpas-example
cd "$CASE/run"
mpirun -np 8 ./atmosphere_model
```

Detach with **Ctrl+A**, then **D**; reconnect with `screen -r mpas-example`. After completion:

```bash
cd "$CASE/run"
tail -n 30 log.atmosphere.0000.out
ls -lh log.atmosphere.*.err 2>/dev/null || echo "No error logs found."
ls -lh history.*.nc diag.*.nc 2>/dev/null
df -h .
```

**Gate:** Confirm clean completion, expected output timestamps, and no error logs or I/O crashes.

---

## Workflow C — CM1 (Idealized Simulation)

CM1 needs no GRIB preprocessing or `WPS_GEOG` data.

### Step C1 — Create a CM1 case from a built-in template

```bash
CASE_NAME=cm1-supercell
CASE="$CASE_ROOT/$CASE_NAME"

if [[ -e "$CASE" ]]; then
  echo "ERROR: $CASE already exists. Pick a new CASE_NAME." >&2
else
  mkdir -p "$CASE"
  cd "$CASE"
  ln -sf "$CM1_DIR/run/cm1.exe" .
  shopt -s nullglob
  cm1_tables=( "$CM1_DIR/run/"*DATA* "$CM1_DIR/run/"*.TBL* "$CM1_DIR/run/RRTMG"* )
  shopt -u nullglob
  (( ${#cm1_tables[@]} > 0 )) && ln -sf -- "${cm1_tables[@]}" .
  cp -n "$CM1_DIR/run/config_files/supercell/"* .
  ls -la
fi
```

### Step C2 — Configure decomposition and run

Edit `namelist.input` and verify grid dimensions (`nx`, `ny`, `nz`), spacing (`dx`, `dy`, `dz`), time step (`dtl`), duration (`timax`), and MPI decomposition: **`nodex * nodey` must equal the number passed to `mpirun -np`**.

```bash
cd "$CASE"
mpirun -np 4 ./cm1.exe 2>&1 | tee cm1.log
ls -lh cm1out_*.nc
```

**Gate:** Confirm `cm1.log` reaches `timax` cleanly with no segmentation faults or CFL blow-ups, and that the expected `cm1out_*.nc` files are written.

---

## Troubleshooting & Help

* **Check installed software and shared libraries:** `meteo doctor --check-bins`
* **Explain a failed log in plain English:**
  ```bash
  meteo fix "$CASE/wrf/rsl.error.0000"
  meteo fix "$CASE/ungrib_prep/ungrib.log"
  meteo fix "$CASE/run/log.atmosphere.0000.out"
  ```
* **Package logs + redacted environment for support:** Run `meteo bundle`, then email the `.tar.gz` created in your Home folder to `carlbuenaflor09@gmail.com` or `clbuenaflor@iesm.upd.edu.ph`.

---

## Notes for Repeat Runs and Maintenance

* For physics experiments, new nests, mesh changes, or MPI scaling tests, create **new case directories** rather than overwriting prior model output.
* Linux `ext4` allows colons in filenames; standard Windows paths do not. Keep `nocolons = .false.` for WRF `real.exe` when reading colon-named `met_em` files.
* Commit scripts, documentation, and approved template namelists to Git. **Do not commit** GRIB files, `FILE:*`, `met_em`, `wrfout`, MPAS history/init NetCDFs, `cm1out_*.nc`, or `rsl`/`log.*` files.
* Administrators maintain the central build in `/opt/Meteo-Simulations/` and edit error signatures in `/opt/Meteo-Simulations/share/error-rules.db`.
