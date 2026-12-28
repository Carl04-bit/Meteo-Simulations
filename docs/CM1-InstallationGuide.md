# Quick Start: CM1-Only Installation & Custom Setups (`base.F`)

**Audience:** Researchers and students with individual Linux accounts (VM or shared server).  
**Software:** CM1 r22.0 (MPI + NetCDF, portable GNU flags).  
**Central installation:** `/opt/Meteo-Simulations/cm1r22.0/`  
**Working space:** `$HOME/meteo_workspace/<case>` (or `/scratch/METEO/$USER/cases/<case>` on shared servers).

> **Important:** Installing **CM1 only** skips WRF, WPS, `ungrib`, MPAS, JasPer/GRIB2, and the ~30 GB `WPS_GEOG` map dataset. It keeps the download and compile fast and lightweight.

---

## Step 1 — Install CM1 Only

### Option A: Guided Menu (Recommended for Beginners)

```bash
sudo apt update && sudo apt install -y git
git clone https://github.com/Carl04-bit/Meteo-Simulations.git
cd Meteo-Simulations
bash setup.sh
```

In the menu:
1. Select **1** — *Install or update software (WRF, WPS, CM1, MPAS)*
2. Select **3** — *CM1 only (idealized storm model)*
3. Pick **auto** (or **1** — *Low-memory safe mode* if your VM has limited RAM)
4. Confirm **Yes** to begin (type your `sudo` password if prompted; characters stay hidden while typing)

### Option B: Direct CLI Command

```bash
git clone https://github.com/Carl04-bit/Meteo-Simulations.git
cd Meteo-Simulations
sudo bash install.sh deps cm1
```

On a low-RAM VM, add `--jobs 1` or `--jobs 2` to limit parallel compile memory:

```bash
sudo bash install.sh deps cm1 --jobs 1
```

**Gate:** Confirm the output ends with `==> CM1 r22.0 installed.` and `==> Done!`. The build log is saved at `/opt/Meteo-Simulations/logs/compile_cm1.log`.

---

## Step 2 — Verify the Installation

Open a **new terminal** (so `/etc/profile.d/meteo-simulations.sh` auto-loads `CM1_DIR`, `NETCDF`, and `ulimit -s unlimited`), then run:

```bash
meteo status
meteo doctor --check-bins
```

**Gate:** Confirm `CM1 (cm1.exe)` shows **`[INSTALLED]`** and `[OK] bin:cm1.exe ready (all libraries resolved)`. Seeing `[NOT YET]` or `[INFO] not installed` for WRF, WPS, MPAS, and `WPS_GEOG` is completely normal.

---

## Step 3 — Run a Quick Default Test Case (`supercell`)

Never run simulations inside `/opt/Meteo-Simulations/`. Create a separate case directory:

```bash
CASE_ROOT="$HOME/meteo_workspace"
CASE="$CASE_ROOT/cm1-supercell"

mkdir -p "$CASE"
cd "$CASE"
ln -sf "$CM1_DIR/run/cm1.exe" .

shopt -s nullglob
cm1_tables=( "$CM1_DIR/run/"*DATA* "$CM1_DIR/run/"*.TBL* "$CM1_DIR/run/RRTMG"* )
shopt -u nullglob
(( ${#cm1_tables[@]} > 0 )) && ln -sf -- "${cm1_tables[@]}" .

cp -n "$CM1_DIR/run/config_files/supercell/"* .
```

Open `namelist.input` and verify that **`nodex * nodey` equals the number of processes you pass to `mpirun -np`** (for example, `nodex = 2` and `nodey = 2` for `-np 4`). Then run:

```bash
mpirun -np 4 ./cm1.exe 2>&1 | tee cm1.log
ls -lh cm1out_*.nc
```

**Gate:** Confirm `cm1.log` runs cleanly to `timax` without segmentation faults or CFL blow-ups, and that `cm1out_*.nc` files are created.

---

### Step 4 — Choose CM1 Parameters (`isnd`, `init3d`, `iwnd`) Before `make`

Right after CM1 finishes downloading and extracting (and **before** `make` runs), the installer displays numbered options parsed directly from the downloaded `run/README.namelist` and source files:

```text
isnd values
  Source: base.F | run/README.namelist
  [0] ---- Keep default (do not edit)
  [1] ---- ...
  [7] ---- ...
Select isnd value (0 = do not edit, m = open editor) [0]:
```

It repeats the same prompt for **`init3d`** (`src/init3d.F`) and **`iwnd`** (`src/base.F`).
* Press **`0`** (or **Enter**) on any parameter to leave it untouched.
* If CM1 itself defines value `0` (such as `iwnd = 0` or `init3d = 0`), type **`=0`** to apply `0` explicitly.
* Type **`m`** to open the `.F` file directly in `nano`/`vi` before compiling.
* If the downloaded CM1 release reads the parameter from `namelist.input` at runtime (no commented `! param = N` line exists to uncomment), the installer lets you update `run/namelist.input` safely (backing up `namelist.input.orig`) instead of risking a Fortran compile error.

> **Direct CLI equivalents (non-interactive):**
> ```bash
> sudo bash install.sh deps cm1 --cm1-isnd 7 --cm1-init3d 1 --cm1-iwnd 2
> sudo bash install.sh deps cm1 --cm1-skip-prompt   # keep all defaults
> meteo install cm1 --cm1-base default              # restore .orig files & rebuild
> ```

### Run with Your `input_sounding` File

Place your `input_sounding` file inside your case directory, link your **custom** `$CUSTOM_CM1/run/cm1.exe` (instead of `$CM1_DIR/run/cm1.exe`), verify `nodex * nodey` matches `mpirun -np`, and run:

```bash
CASE="$HOME/meteo_workspace/cm1-my-sounding-run"
mkdir -p "$CASE"
cd "$CASE"
ln -sf "$CUSTOM_CM1/run/cm1.exe" .
cp /path/to/your/input_sounding .
# Also copy your namelist.input and link *DATA* / *.TBL* / RRTMG* files as in Step 3

mpirun -np 4 ./cm1.exe 2>&1 | tee cm1.log
```

**Note on keeping `src/` intact:** Always keep `$CM1_DIR/src/` untouched as a clean baseline so you can clone it quickly for new experiments whenever you need a different `base.F` configuration.

---

## Troubleshooting

* **Diagnose a failed CM1 install log:**
  ```bash
  meteo fix /opt/Meteo-Simulations/logs/compile_cm1.log
  ```
* **Package logs and environment info for email support:**
  ```bash
  meteo bundle
  ```
  Then email the `.tar.gz` created in your Home folder to `carlbuenaflor09@gmail.com` or `clbuenaflor@iesm.upd.edu.ph`.
