# Meteo-Simulations: Simple Installer for WRF, WPS, CM1 & MPAS

**Meteo-Simulations** installs and verifies **WRF**, **WPS** (full or standalone `ungrib`), **CM1**, and **MPAS-Atmosphere** in a single centralized location (`/opt/Meteo-Simulations`) on Ubuntu/Debian Linux.

It is built so users who are **new to Linux** can install everything through a simple guided menu, while power users still get direct one-line commands. *(Weather-data downloads and simulation run helpers are kept separate so this setup stays focused strictly on installing the software cleanly.)*

---

## New to Linux? Start Here (3 Steps)

1. **Open the Terminal** inside the downloaded `Meteo-Simulations` folder and run:
   ```bash
   bash setup.sh
   ```
2. **Use the arrow keys and Enter** to choose:
   * **Install or update software** (Everything, WRF+WPS, CM1, MPAS, MPAS+ungrib, or optional map data)
   * **Show what is installed** (status checkmarks and folder locations)
   * **Check computer health & verify libraries** (confirms binaries and shared libraries work)
   * **Fix a problem or create a help file to email**
3. **Anytime later**, just open a new terminal and type:
   ```bash
   meteo
   ```
   *(If asked for your password during installation, nothing appears on screen as you type—just type it and press Enter.)*

---

## What Gets Installed Where

* **Central Hub:** `/opt/Meteo-Simulations/` — compiled models (`WRF`, `WPS`, `CM1`, `MPAS`), optional `WPS_GEOG/` (~30 GB), `config.env`, `env.sh`, `share/error-rules.db`, and build logs under `/opt/Meteo-Simulations/logs/`.
* **System Commands:** `/usr/local/bin/meteo`, `meteo-doctor`, `meteo-diagnose` (usable by any user).
* **Auto-Loaded Environment:** `/etc/profile.d/meteo-simulations.sh` loads paths, `NETCDF`, `PNETCDF`, and `ulimit -s unlimited` automatically in every new Bash terminal.

---

## Quick CLI Commands (Power Users)

```bash
# Full software stack (WRF + WPS + CM1 + MPAS; omits ~30 GB map data)
meteo install all

# Targeted installs
meteo install deps mpas ungrib             # Lean MPAS + standalone ungrib (no WRF)
meteo install deps wrf wps --jobs 2        # Cap compile parallelism on small VMs
meteo install geog                         # Optional static map data (~30 GB)
meteo install mpas --with-pio2             # Use ParallelIO instead of default SMIOL

# Check & troubleshoot
meteo status                               # Show installed models & paths
meteo doctor --check-bins                  # Audit toolchain, MPI, env, RAM/disk, ldd & mpirun
meteo fix                                  # Plain-English explanation of latest build log
meteo bundle                               # Save redacted help archive to your Home folder
```

---

## Pinned Versions (`config.env`)

Edit `config.env` before installing to change versions without touching any script logic:

| Variable | Default | Notes |
| :--- | :--- | :--- |
| `METEO_HOME` | `/opt/Meteo-Simulations` | Central install directory |
| `WRF_VERSION` | `4.8.1` | Includes GCC 15 C23 fixes |
| `WPS_VERSION` | `4.6.0` | Supports `--build-grib2-libs`; falls back to legacy JasPer if needed |
| `CM1_VERSION` | `22.0` | Downloads `cm1r22.0.tar.gz` (MPI + NetCDF, portable flags) |
| `MPAS_VERSION` | `8.4.2` | Builds `init_atmosphere` and `atmosphere` cores (`AUTOCLEAN=true`) |
| `MPAS_USE_PIO2` | `0` | `0` = built-in **SMIOL** (`MPI + PnetCDF` only); `1` = ParallelIO |

---

## Common Issues

* **Out-of-memory kill (`Killed` / `f951`) inside a VM:** Re-run and pick **Low-memory safe mode** in the menu (or pass `--jobs 1` / `--jobs 2`).
* **Missing shared libraries after install:** Open a new terminal (or run `source /opt/Meteo-Simulations/env.sh`), then run `meteo doctor --check-bins`.
* **MPAS `PIO` / `GPTL` errors:** Leave `MPAS_USE_PIO2=0` so MPAS uses SMIOL; only use `--with-pio2` if ParallelIO was built with `-DPIO_ENABLE_TIMING=OFF`.
* **Adding new error explanations:** Append a line to `/opt/Meteo-Simulations/share/error-rules.db` using `ID|||MODEL|||GNU_ERE_REGEX|||CAUSE|||FIX`.

---

## Support Contact

If installation fails, run `meteo bundle` (or pick menu option **4 → Create a help file**) and email the `.tar.gz` saved in your Home folder to:
* `carlbuenaflor09@gmail.com`
* `clbuenaflor@iesm.upd.edu.ph`
