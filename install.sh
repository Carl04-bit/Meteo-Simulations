#!/usr/bin/env bash
set -Eeuo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "${REPO_DIR}/config.env"

TARGETS=()
WITH_GEOG="no"
JOBS=""
SKIP_DOCTOR=0
INSTALL_OK=0

usage() {
    cat << 'EOF'
Usage: sudo ./install.sh [targets...] [options]

Targets:
  all      Install deps + WRF + WPS + CM1 + MPAS (software only; add --with-geog for map data)
  deps     Ubuntu system packages (compilers, OpenMPI, NetCDF, PnetCDF, whiptail, etc.)
  wrf      Clone and compile WRF (em_real, GNU dmpar)
  wps      Clone and compile full WPS (geogrid, ungrib, metgrid; requires WRF first)
  ungrib   Clone and compile standalone WPS ungrib.exe (software only, for future MPAS real-data runs)
  cm1      Download and compile CM1 (MPI + NetCDF, portable flags)
  mpas     Clone and compile MPAS-Atmosphere (init_atmosphere + atmosphere cores)
  geog     Download optional high-res WPS_GEOG static map data (~30 GB)

Options:
  --with-geog    Also download WPS_GEOG (~30 GB)
  --with-pio2    Build MPAS with ParallelIO (USE_PIO2=true; requires PIO env var)
  --jobs N       Parallel compile jobs (default: auto-sized from CPU & RAM)
  --prefix DIR   Override install location (default: /opt/Meteo-Simulations)
  --skip-doctor  Skip preflight health check
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --with-geog)   WITH_GEOG="yes" ;;
        --no-geog)     WITH_GEOG="no" ;;
        --with-pio2)   export MPAS_USE_PIO2="1" ;;
        --jobs)        JOBS="$2"; shift ;;
        --prefix)      export METEO_HOME="$2"; shift ;;
        --skip-doctor) SKIP_DOCTOR=1 ;;
        -h|--help)     usage; exit 0 ;;
        *)             TARGETS+=("$1") ;;
    esac
    shift
done

[[ ${#TARGETS[@]} -eq 0 ]] && TARGETS=("all")

# Re-evaluate derived paths in case --prefix was provided
export JASPER_DIR="${METEO_HOME}/grib2"
export GEOG_DIR="${METEO_HOME}/WPS_GEOG"
export WRF_DIR="${METEO_HOME}/WRF-${WRF_VERSION}"
export WPS_DIR="${METEO_HOME}/WPS-${WPS_VERSION}"
export CM1_DIR="${METEO_HOME}/cm1r${CM1_VERSION}"
export MPAS_DIR="${METEO_HOME}/MPAS-${MPAS_VERSION}"

# Estimate safe make -j from CPU count and available RAM (~2 GB/job)
if [[ -z "${JOBS}" ]]; then
    CPUS="$(nproc 2>/dev/null || echo 2)"
    MEM_GB="$(awk '/MemAvailable/ {print int($2/1024/1024)}' /proc/meminfo 2>/dev/null || echo 4)"
    MAX_MEM_JOBS=$(( MEM_GB / 2 ))
    [[ ${MAX_MEM_JOBS} -lt 1 ]] && MAX_MEM_JOBS=1
    JOBS=$(( CPUS < MAX_MEM_JOBS ? CPUS : MAX_MEM_JOBS ))
fi

on_exit() {
    local code=$1
    if [[ "${code}" -ne 0 && "${INSTALL_OK}" -eq 0 ]]; then
        chmod a+r "${METEO_HOME}/logs/"*.log 2>/dev/null || true
        echo ""
        echo "========================================================="
        echo "Something stopped the installation (exit code ${code})."
        echo "Checking the latest log for a plain-English explanation..."
        echo "========================================================="
        if [[ -x "${METEO_HOME}/bin/meteo-diagnose" ]]; then
            "${METEO_HOME}/bin/meteo-diagnose" 2>/dev/null || true
        fi
        echo ""
        echo "Need help? Run: meteo bundle"
        echo "Then email the generated .tar.gz file from your Home folder to:"
        echo "  carlbuenaflor09@gmail.com  or  clbuenaflor@iesm.upd.edu.ph"
    fi
}
trap 'on_exit $?' EXIT

copy_file() {
    local mode="$1" src="$2" dst="$3"
    if [[ "$(realpath -m "${src}")" != "$(realpath -m "${dst}")" ]]; then
        install -m "${mode}" "${src}" "${dst}"
    else
        chmod "${mode}" "${dst}"
    fi
}

mkdir -p "${METEO_HOME}/bin" "${METEO_HOME}/share" "${METEO_HOME}/logs"
copy_file 0644 "${REPO_DIR}/config.env" "${METEO_HOME}/config.env"
copy_file 0755 "${REPO_DIR}/env.sh" "${METEO_HOME}/env.sh"
copy_file 0755 "${REPO_DIR}/install.sh" "${METEO_HOME}/install.sh"
copy_file 0644 "${REPO_DIR}/share/error-rules.db" "${METEO_HOME}/share/error-rules.db"

for tool in meteo meteo-doctor meteo-diagnose; do
    copy_file 0755 "${REPO_DIR}/bin/${tool}" "${METEO_HOME}/bin/${tool}"
    ln -sf "${METEO_HOME}/bin/${tool}" "/usr/local/bin/${tool}"
done

# Auto-load Meteo-Simulations in future Bash terminals (guarded against /bin/sh desktop logins)
cat << EOF > /etc/profile.d/meteo-simulations.sh
if [ -n "\${BASH_VERSION:-}" ] && [ -r "${METEO_HOME}/env.sh" ]; then
    export METEO_HOME="${METEO_HOME}"
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
fi
EOF
chmod 0644 /etc/profile.d/meteo-simulations.sh

run_doctor() {
    [[ "${SKIP_DOCTOR}" -eq 1 ]] && return 0
    echo "==> Running preflight health check..."
    "${METEO_HOME}/bin/meteo-doctor" || {
        echo "Preflight check found [FAIL] items above. Fix them or re-run with --skip-doctor."
        exit 1
    }
}

install_deps() {
    echo "==> Installing Ubuntu system packages..."
    apt-get update
    apt-get install -y \
        gcc g++ gfortran build-essential csh tcsh m4 perl pkg-config \
        libopenmpi-dev openmpi-bin \
        libnetcdf-dev libnetcdff-dev netcdf-bin \
        libpnetcdf-dev libpng-dev zlib1g-dev \
        git wget curl whiptail
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
}

install_jasper_fallback() {
    if [[ -f "${JASPER_DIR}/lib/libjasper.a" || -f "${JASPER_DIR}/lib/libjasper.so" ]]; then
        return 0
    fi
    echo "==> Compiling legacy JasPer into ${JASPER_DIR}..."
    mkdir -p "${JASPER_DIR}"
    cd "${METEO_HOME}"
    if [[ ! -d "jasper-1.900.1" ]]; then
        wget -q "https://www2.mmm.ucar.edu/wrf/OnLineTutorial/compile_tutorial/tar_files/jasper-1.900.1.tar.gz"
        tar -xf jasper-1.900.1.tar.gz
        rm -f jasper-1.900.1.tar.gz
    fi
    cd jasper-1.900.1
    local gcc_ver
    gcc_ver="$(gcc -dumpversion | cut -d. -f1)"
    if [[ "${gcc_ver}" -ge 15 ]]; then
        CFLAGS="-O2 -std=gnu17 -Wno-implicit-function-declaration -Wno-implicit-int" ./configure --prefix="${JASPER_DIR}"
    else
        ./configure --prefix="${JASPER_DIR}"
    fi
    make -j"${JOBS}" > "${METEO_HOME}/logs/compile_jasper.log" 2>&1
    make install >> "${METEO_HOME}/logs/compile_jasper.log" 2>&1
    chmod a+r "${METEO_HOME}/logs/compile_jasper.log"
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
}

install_geog() {
    if [[ -d "${GEOG_DIR}/topo_30s" ]]; then
        echo "==> WPS_GEOG already installed at ${GEOG_DIR}. Skipping."
        return 0
    fi
    mkdir -p "${GEOG_DIR}"
    cd "${GEOG_DIR}"
    if [[ ! -f "geog_high_res_mandatory.tar.gz" ]]; then
        echo "==> Downloading optional WPS_GEOG static map data (~30 GB)..."
        wget "https://www2.mmm.ucar.edu/wrf/src/wps_files/geog_high_res_mandatory.tar.gz"
    fi
    tar -xf geog_high_res_mandatory.tar.gz
    if [[ -d "WPS_GEOG" ]]; then
        mv WPS_GEOG/* .
        rmdir WPS_GEOG
    fi
    rm -f geog_high_res_mandatory.tar.gz
    echo "==> WPS_GEOG installed in ${GEOG_DIR}"
}

clone_wps() {
    if [[ ! -d "${WPS_DIR}" ]]; then
        echo "==> Cloning WPS v${WPS_VERSION}..."
        git clone --branch "v${WPS_VERSION}" https://github.com/wrf-model/WPS.git "${WPS_DIR}"
    fi
}

configure_wps() {
    cd "${WPS_DIR}"
    ./clean -a >/dev/null 2>&1 || true
    local cfg_flags=()
    if ./configure --help 2>&1 | grep -q -- '--build-grib2-libs'; then
        cfg_flags+=("--build-grib2-libs")
    else
        install_jasper_fallback
    fi
    # Option 3 = Linux x86_64, gfortran (dmpar)
    printf "3\n" | ./configure "${cfg_flags[@]}"
    [[ -f configure.wps ]] || { echo "WPS configure failed (did not produce configure.wps)."; exit 1; }
    # Ubuntu split Fortran NetCDF library fix (idempotent)
    if ! grep -q -- '-lnetcdff' configure.wps; then
        sed -i 's/-lnetcdf\b/-lnetcdff -lnetcdf/g' configure.wps
    fi
}

install_wrf() {
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
    if [[ ! -d "${WRF_DIR}" ]]; then
        echo "==> Cloning WRF v${WRF_VERSION}..."
        git clone --branch "v${WRF_VERSION}" --recurse-submodules https://github.com/wrf-model/WRF.git "${WRF_DIR}"
    fi
    if [[ -x "${WRF_DIR}/main/wrf.exe" && -x "${WRF_DIR}/main/real.exe" ]]; then
        echo "==> WRF already installed. Skipping."
        return 0
    fi
    echo "==> Compiling WRF v${WRF_VERSION} (jobs=${JOBS}) — log: ${METEO_HOME}/logs/compile_wrf.log"
    cd "${WRF_DIR}"
    ./clean -a >/dev/null 2>&1 || true
    # Option 34 = GNU dmpar, Option 1 = basic nesting
    printf "34\n1\n" | ./configure
    ./compile -j "${JOBS}" em_real > "${METEO_HOME}/logs/compile_wrf.log" 2>&1
    chmod a+r "${METEO_HOME}/logs/compile_wrf.log"
    [[ -x main/wrf.exe && -x main/real.exe ]] || {
        echo "WRF build failed. See ${METEO_HOME}/logs/compile_wrf.log"
        exit 1
    }
    echo "==> WRF v${WRF_VERSION} installed."
}

install_wps() {
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
    clone_wps
    if [[ -x "${WPS_DIR}/geogrid.exe" && -x "${WPS_DIR}/metgrid.exe" && -x "${WPS_DIR}/ungrib.exe" ]]; then
        echo "==> Full WPS already installed. Skipping."
        return 0
    fi
    if [[ ! -f "${WRF_DIR}/configure.wrf" ]]; then
        echo "Error: Full WPS requires WRF to be built first (run 'wrf' before 'wps', or use 'ungrib')."
        exit 1
    fi
    echo "==> Compiling full WPS v${WPS_VERSION} — log: ${METEO_HOME}/logs/compile_wps.log"
    configure_wps
    ./compile > "${METEO_HOME}/logs/compile_wps.log" 2>&1
    chmod a+r "${METEO_HOME}/logs/compile_wps.log"
    [[ -x geogrid.exe && -x metgrid.exe && -x ungrib.exe ]] || {
        echo "WPS build failed. See ${METEO_HOME}/logs/compile_wps.log"
        exit 1
    }
    echo "==> WPS v${WPS_VERSION} installed."
}

install_ungrib() {
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
    clone_wps
    if [[ -x "${WPS_DIR}/ungrib.exe" ]]; then
        echo "==> WPS ungrib.exe already installed. Skipping."
        return 0
    fi
    echo "==> Compiling standalone WPS ungrib.exe — log: ${METEO_HOME}/logs/compile_ungrib.log"
    configure_wps
    ./compile ungrib > "${METEO_HOME}/logs/compile_ungrib.log" 2>&1
    chmod a+r "${METEO_HOME}/logs/compile_ungrib.log"
    [[ -x ungrib.exe ]] || {
        echo "ungrib build failed. See ${METEO_HOME}/logs/compile_ungrib.log"
        exit 1
    }
    echo "==> Standalone ungrib.exe installed."
}

install_cm1() {
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
    if [[ -x "${CM1_DIR}/run/cm1.exe" ]]; then
        echo "==> CM1 already installed. Skipping."
        return 0
    fi
    if [[ ! -d "${CM1_DIR}" ]]; then
        echo "==> Downloading CM1 r${CM1_VERSION}..."
        cd "${METEO_HOME}"
        wget "https://www2.mmm.ucar.edu/people/bryan/cm1/cm1r${CM1_VERSION}.tar.gz" -O cm1.tar.gz
        tar -xf cm1.tar.gz
        rm -f cm1.tar.gz
    fi
    cd "${CM1_DIR}/src"
    [[ -f Makefile.orig ]] || cp Makefile Makefile.orig
    cp Makefile.orig Makefile

    local nc_inc nc_flibs
    nc_inc="$(nf-config --includedir 2>/dev/null || nc-config --includedir 2>/dev/null || echo "${NETCDF}/include")"
    nc_flibs="$(nf-config --flibs 2>/dev/null || echo "-L${NETCDF}/lib -lnetcdff -lnetcdf")"

    cat << EOF >> Makefile

# --- Meteo-Simulations overrides (portable MPI + NetCDF) ---
FC = mpif90
OPTS = -ffree-form -ffree-line-length-none -O2 -march=x86-64 -mtune=generic
CPP = cpp -P -traditional -Wno-invalid-pp-token -ffreestanding
DM = -DMPI
OUTPUTINC = -I${nc_inc}
OUTPUTLIB = ${nc_flibs}
OUTPUTOPT = -DNETCDF
# -----------------------------------------------------------
EOF

    echo "==> Compiling CM1 r${CM1_VERSION} (jobs=${JOBS}) — log: ${METEO_HOME}/logs/compile_cm1.log"
    make -j"${JOBS}" > "${METEO_HOME}/logs/compile_cm1.log" 2>&1
    chmod a+r "${METEO_HOME}/logs/compile_cm1.log"
    [[ -x ../run/cm1.exe ]] || {
        echo "CM1 build failed. See ${METEO_HOME}/logs/compile_cm1.log"
        exit 1
    }
    echo "==> CM1 r${CM1_VERSION} installed."
}

install_mpas() {
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"
    if [[ ! -d "${MPAS_DIR}" ]]; then
        echo "==> Cloning MPAS-Model v${MPAS_VERSION}..."
        git clone --branch "v${MPAS_VERSION}" https://github.com/MPAS-Dev/MPAS-Model.git "${MPAS_DIR}"
    fi
    cd "${MPAS_DIR}"
    local pio_flag=()
    if [[ "${MPAS_USE_PIO2}" == "1" ]]; then
        [[ -n "${PIO:-}" ]] || { echo "Error: --with-pio2 requires PIO pointing to ParallelIO (built with -DPIO_ENABLE_TIMING=OFF)."; exit 1; }
        pio_flag=("USE_PIO2=true")
    else
        if [[ -n "${PIO:-}" ]]; then
            echo " -> Note: Unsetting PIO (${PIO}) so MPAS uses its built-in SMIOL layer."
            unset PIO
        fi
        [[ -n "${PNETCDF:-}" ]] || { echo "Error: MPAS SMIOL requires PnetCDF. Run target 'deps' or export PNETCDF."; exit 1; }
    fi

    if [[ ! -x init_atmosphere_model ]]; then
        echo "==> Compiling MPAS init_atmosphere v${MPAS_VERSION} (jobs=${JOBS}) — log: ${METEO_HOME}/logs/compile_mpas_init.log"
        make -j"${JOBS}" gnu CORE=init_atmosphere AUTOCLEAN=true "${pio_flag[@]}" > "${METEO_HOME}/logs/compile_mpas_init.log" 2>&1
        chmod a+r "${METEO_HOME}/logs/compile_mpas_init.log"
    fi
    if [[ ! -x atmosphere_model ]]; then
        echo "==> Compiling MPAS atmosphere v${MPAS_VERSION} (jobs=${JOBS}) — log: ${METEO_HOME}/logs/compile_mpas_atm.log"
        make -j"${JOBS}" gnu CORE=atmosphere AUTOCLEAN=true "${pio_flag[@]}" > "${METEO_HOME}/logs/compile_mpas_atm.log" 2>&1
        chmod a+r "${METEO_HOME}/logs/compile_mpas_atm.log"
    fi

    [[ -x init_atmosphere_model && -x atmosphere_model ]] || {
        echo "MPAS build incomplete. Check ${METEO_HOME}/logs/compile_mpas_*.log"
        exit 1
    }
    echo "==> MPAS v${MPAS_VERSION} installed."
}

# Expand 'all' (software only; WPS_GEOG requires --with-geog or target 'geog')
EXPANDED=()
for t in "${TARGETS[@]}"; do
    if [[ "$t" == "all" ]]; then
        EXPANDED+=("deps" "wrf" "wps" "cm1" "mpas")
    else
        EXPANDED+=("$t")
    fi
done

# Run deps first if requested, then run preflight once before compiling any model
HAS_MODEL=0
RAN_DEPS=0
for t in "${EXPANDED[@]}"; do
    case "$t" in
        wrf|wps|ungrib|cm1|mpas) HAS_MODEL=1 ;;
    esac
done

for t in "${EXPANDED[@]}"; do
    if [[ "$t" == "deps" ]]; then
        install_deps
        RAN_DEPS=1
    fi
done

if [[ "${HAS_MODEL}" -eq 1 ]]; then
    run_doctor
fi

for t in "${EXPANDED[@]}"; do
    case "$t" in
        deps)   ;; # already completed
        wrf)    install_wrf ;;
        wps)    install_wps ;;
        ungrib) install_ungrib ;;
        cm1)    install_cm1 ;;
        mpas)   install_mpas ;;
        geog)   install_geog ;;
        *)      echo "Unknown target: $t"; usage; exit 1 ;;
    esac
done

if [[ "${WITH_GEOG}" == "yes" ]]; then
    install_geog
fi

if [[ "${HAS_MODEL}" -eq 1 ]]; then
    echo ""
    echo "==> Verifying installed binaries..."
    "${METEO_HOME}/bin/meteo-doctor" --check-bins
elif [[ "${RAN_DEPS}" -eq 1 ]]; then
    "${METEO_HOME}/bin/meteo-doctor"
fi

INSTALL_OK=1
echo ""
echo "==> Done! Open a new terminal (or log out and back in once), then type: meteo"
