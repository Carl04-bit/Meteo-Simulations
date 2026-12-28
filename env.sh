#!/usr/bin/env bash
SELF_ENV="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${SELF_ENV}")" && pwd)"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/config.env"

# Detect NetCDF only if not already set (preserves conflicting env vars for meteo-doctor)
if [[ -z "${NETCDF:-}" ]] && command -v nc-config >/dev/null 2>&1; then
    NETCDF="$(nc-config --prefix)"
    export NETCDF
fi

# Detect PnetCDF for MPAS SMIOL
if [[ -z "${PNETCDF:-}" ]]; then
    if [[ -d "${METEO_HOME}/pnetcdf" ]]; then
        export PNETCDF="${METEO_HOME}/pnetcdf"
    elif command -v pnetcdf-config >/dev/null 2>&1; then
        PNETCDF="$(pnetcdf-config --prefix)"
        export PNETCDF
    elif [[ -f "/usr/include/pnetcdf.h" ]]; then
        export PNETCDF="/usr"
    fi
fi

# Custom JasPer (used only if WPS does not build its own internal GRIB2 libs)
if [[ -d "${JASPER_DIR}/lib" ]]; then
    export JASPERLIB="${JASPER_DIR}/lib"
    export JASPERINC="${JASPER_DIR}/include"
    export LD_LIBRARY_PATH="${JASPERLIB}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi

if [[ -n "${PNETCDF:-}" && "${PNETCDF}" != "/usr" && -d "${PNETCDF}/lib" ]]; then
    export LD_LIBRARY_PATH="${PNETCDF}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi

# WRF & GNU compiler defaults
export WRFIO_NCD_LARGE_FILE_SUPPORT=1
export WRF_EM_CORE=1
export CC=gcc
export CXX=g++
export FC=gfortran
export F77=gfortran

# Prevent stack-overflow segfaults across WRF, CM1, and MPAS
ulimit -s unlimited 2>/dev/null || true

if [[ "${METEO_QUIET:-0}" != "1" ]]; then
    echo "Meteo-Simulations environment loaded (${METEO_HOME}):"
    echo "  WRF:  ${WRF_DIR}"
    echo "  WPS:  ${WPS_DIR}"
    echo "  CM1:  ${CM1_DIR}"
    echo "  MPAS: ${MPAS_DIR} (I/O: $([[ "${MPAS_USE_PIO2}" == "1" ]] && echo PIO2 || echo SMIOL))"
    echo "  NETCDF: ${NETCDF:-missing} | PNETCDF: ${PNETCDF:-missing}"
fi
