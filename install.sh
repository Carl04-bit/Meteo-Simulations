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

# CM1 pre-make configuration options
CM1_ISND=""
CM1_INIT3D=""
CM1_IWND=""
CM1_SKIP_PROMPT=0
CM1_RESET_DEFAULT=0
CM1_EDIT_BASE=0
CM1_REBUILD=0
CM1_CLI_CONFIGURED=0

usage() {
    cat << 'EOF'
Usage: sudo ./install.sh [targets...] [options]

Targets:
  all      Install deps + WRF + WPS + CM1 + MPAS (software only; add --with-geog for map data)
  deps     Ubuntu system packages (compilers, OpenMPI, NetCDF, PnetCDF, whiptail, nano, etc.)
  wrf      Clone and compile WRF (em_real, GNU dmpar)
  wps      Clone and compile full WPS (geogrid, ungrib, metgrid; requires WRF first)
  ungrib   Clone and compile standalone WPS ungrib.exe (software only, for future MPAS real-data runs)
  cm1      Download and compile CM1 (MPI + NetCDF, portable flags)
  mpas     Clone and compile MPAS-Atmosphere (init_atmosphere + atmosphere cores)
  geog     Download optional high-res WPS_GEOG static map data (~30 GB)

General Options:
  --with-geog          Also download WPS_GEOG (~30 GB)
  --with-pio2          Build MPAS with ParallelIO (USE_PIO2=true; requires PIO env var)
  --jobs N             Parallel compile jobs (default: auto-sized from CPU & RAM)
  --prefix DIR         Override install location (default: /opt/Meteo-Simulations)
  --skip-doctor        Skip preflight health check

CM1 Pre-Compile Configuration Options (applied after untar, before make):
  --cm1-isnd N         Non-interactively select isnd value (src/base.F / namelist.input)
  --cm1-init3d N       Non-interactively select init3d value (src/init3d.F / namelist.input)
  --cm1-iwnd N         Non-interactively select iwnd value (src/base.F / namelist.input)
  --cm1-base MODE      default (restore originals, skip prompt) | isnd7 (alias for --cm1-isnd 7)
  --cm1-skip-prompt    Skip the interactive isnd / init3d / iwnd prompt (keep defaults)
  --cm1-edit-base      Open src/base.F in nano/vi before compiling CM1
  --cm1-rebuild        Force recompiling cm1.exe even if already installed

  -h, --help           Show this help message
EOF
}

require_value() {
    if [[ "$1" -lt 2 ]]; then
        echo "Error: Option '$2' requires a value."
        exit 1
    fi
}

require_uint() {
    if [[ ! "$2" =~ ^[0-9]+$ ]]; then
        echo "Error: Option '$1' expects a non-negative integer, got '$2'."
        exit 1
    fi
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --with-geog)       WITH_GEOG="yes" ;;
        --no-geog)         WITH_GEOG="no" ;;
        --with-pio2)       export MPAS_USE_PIO2="1" ;;
        --jobs)            require_value "$#" "$1"; JOBS="$2"; shift ;;
        --prefix)          require_value "$#" "$1"; export METEO_HOME="$2"; shift ;;
        --skip-doctor)     SKIP_DOCTOR=1 ;;
        --cm1-isnd)
            require_value "$#" "$1"
            require_uint "$1" "$2"
            CM1_ISND="$2"
            CM1_CLI_CONFIGURED=1
            shift ;;
        --cm1-init3d)
            require_value "$#" "$1"
            require_uint "$1" "$2"
            CM1_INIT3D="$2"
            CM1_CLI_CONFIGURED=1
            shift ;;
        --cm1-iwnd)
            require_value "$#" "$1"
            require_uint "$1" "$2"
            CM1_IWND="$2"
            CM1_CLI_CONFIGURED=1
            shift ;;
        --cm1-base)
            require_value "$#" "$1"
            case "$2" in
                default)
                    CM1_RESET_DEFAULT=1
                    CM1_SKIP_PROMPT=1
                    CM1_CLI_CONFIGURED=1
                    ;;
                isnd7)
                    CM1_ISND="7"
                    CM1_CLI_CONFIGURED=1
                    ;;
                *)
                    echo "Error: Unknown --cm1-base value '$2' (expected 'default' or 'isnd7')."
                    exit 1
                    ;;
            esac
            shift ;;
        --cm1-skip-prompt) CM1_SKIP_PROMPT=1 ;;
        --cm1-edit-base)
            CM1_EDIT_BASE=1
            CM1_CLI_CONFIGURED=1 ;;
        --cm1-rebuild)     CM1_REBUILD=1 ;;
        -h|--help)         usage; exit 0 ;;
        *)                 TARGETS+=("$1") ;;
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
        git wget curl whiptail nano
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

# ---------------------------------------------------------------------------
# CM1 pre-make configuration helpers (isnd, init3d, iwnd)
# ---------------------------------------------------------------------------

find_cm1_src_file() {
    local stem="$1"
    if [[ -f "${CM1_DIR}/src/${stem}.F" ]]; then
        echo "${CM1_DIR}/src/${stem}.F"
    elif [[ -f "${CM1_DIR}/src/${stem}.f" ]]; then
        echo "${CM1_DIR}/src/${stem}.f"
    fi
}

open_cm1_editor() {
    local target_file="$1"
    local editor_bin="${EDITOR:-}"
    if [[ -z "${editor_bin}" ]]; then
        if command -v nano >/dev/null 2>&1; then
            editor_bin="nano"
        elif command -v vi >/dev/null 2>&1; then
            editor_bin="vi"
        fi
    fi
    if [[ -n "${editor_bin}" && -t 0 && -t 1 ]]; then
        echo "==> Opening ${target_file} with ${editor_bin} (save & exit when finished)..."
        "${editor_bin}" "${target_file}"
    else
        echo "  [WARN] No interactive terminal/editor available to edit ${target_file}."
    fi
}

# Parse option descriptions straight from CM1's run/README.namelist, then fall back to the .F file.
# Output lines: "<int>\t<description>" sorted numerically (mawk-compatible POSIX awk).
extract_cm1_options() {
    local param="$1"
    local src_file="$2"
    local readme_file="${CM1_DIR}/run/README.namelist"
    local raw_opts=""

    if [[ -f "${readme_file}" ]]; then
        raw_opts="$(PARAM="${param}" awk '
            BEGIN {
                p = tolower(ENVIRON["PARAM"])
                in_block = 0
                lines = 0
                found = 0
            }
            {
                raw = $0
                sub(/\r$/, "", raw)
                low = tolower(raw)
                match(raw, /^[[:space:]]*/)
                lead_len = RLENGTH
                trimmed = substr(raw, lead_len + 1)

                if (in_block) {
                    lines++
                    if (lines > 65) exit
                    if (trimmed ~ /^-----+$/ || trimmed ~ /^=====+$/ || trimmed ~ /^_____+$/) {
                        if (found > 0) exit
                        next
                    }
                    if (found > 0 && lead_len <= 3 && trimmed ~ /^[A-Za-z_][A-Za-z0-9_]*[[:space:]]*[:=]/) {
                        exit
                    }
                    if (match(trimmed, /^[0-9]+[[:space:]]*([=:)]|-[[:space:]])[[:space:]]*/)) {
                        head = substr(trimmed, 1, RLENGTH)
                        desc = substr(trimmed, RLENGTH + 1)
                        num = head
                        sub(/[^0-9].*$/, "", num)
                        gsub(/^[[:space:]]+|[[:space:]]+$/, "", desc)
                        if (desc != "" && !(num in seen)) {
                            seen[num] = 1
                            found++
                            printf "%d\t%s\n", num + 0, desc
                        }
                    }
                    next
                }

                if (lead_len <= 6 && (low ~ ("^[[:space:]]*" p "[[:space:]]*[:=(]") || low ~ ("^[[:space:]]*" p "[[:space:]]+\\("))) {
                    in_block = 1
                    lines = 0
                }
            }
        ' "${readme_file}" || true)"
    fi

    # Fallback 1: look for commented "! param = N" lines in the .F file
    if [[ -z "${raw_opts}" && -n "${src_file}" && -f "${src_file}" ]]; then
        raw_opts="$(PARAM="${param}" FNAME="$(basename "${src_file}")" awk '
            BEGIN {
                p = tolower(ENVIRON["PARAM"])
                fname = ENVIRON["FNAME"]
            }
            {
                raw = $0
                sub(/\r$/, "", raw)
                if (match(raw, /^[[:space:]]*!+[[:space:]]*/)) {
                    rest = substr(raw, RLENGTH + 1)
                    bang = index(rest, "!")
                    code = (bang > 0) ? substr(rest, 1, bang - 1) : rest
                    note = (bang > 0) ? substr(rest, bang + 1) : ""
                    eq = index(code, "=")
                    if (eq > 0) {
                        lhs = substr(code, 1, eq - 1)
                        rhs = substr(code, eq + 1)
                        gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                        gsub(/^[[:space:]]+|[[:space:]]+$/, "", rhs)
                        gsub(/^[[:space:]]+|[[:space:]]+$/, "", note)
                        if (tolower(lhs) == p && rhs ~ /^[0-9]+$/) {
                            if (!(rhs in seen)) {
                                seen[rhs] = 1
                                if (note == "") note = "Defined in " fname " (line " NR ")"
                                printf "%d\t%s\n", rhs + 0, note
                            }
                        }
                    }
                }
            }
        ' "${src_file}" || true)"
    fi

    # Fallback 2: look for if/elseif (param == N) branches in the .F file
    if [[ -z "${raw_opts}" && -n "${src_file}" && -f "${src_file}" ]]; then
        raw_opts="$(PARAM="${param}" FNAME="$(basename "${src_file}")" awk '
            BEGIN {
                p = tolower(ENVIRON["PARAM"])
                fname = ENVIRON["FNAME"]
                last_note = ""
            }
            {
                raw = $0
                sub(/\r$/, "", raw)
                low = tolower(raw)
                trimmed = raw
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", trimmed)
                if (trimmed ~ /^!/) {
                    c = trimmed
                    sub(/^!+[[:space:]]*/, "", c)
                    if (c !~ /^[-=_*]{4,}$/ && c != "") last_note = c
                    next
                }
                if (low ~ ("(if|elseif)[[:space:]]*\\([[:space:]]*" p "[[:space:]]*(==|\\.eq\\.)[[:space:]]*[0-9]+")) {
                    match(low, ("(" p "[[:space:]]*(==|\\.eq\\.)[[:space:]]*[0-9]+)"))
                    frag = substr(low, RSTART, RLENGTH)
                    sub(/^.*[^0-9]/, "", frag)
                    if (!(frag in seen)) {
                        seen[frag] = 1
                        bang = index(raw, "!")
                        note = ""
                        if (bang > 0) {
                            note = substr(raw, bang + 1)
                            gsub(/^[[:space:]]+|[[:space:]]+$/, "", note)
                        }
                        if (note == "") note = (last_note != "") ? last_note : ("Branch in " fname " (line " NR ")")
                        printf "%d\t%s\n", frag + 0, note
                    }
                }
                if (trimmed != "") last_note = ""
            }
        ' "${src_file}" || true)"
    fi

    if [[ -n "${raw_opts}" ]]; then
        printf '%s\n' "${raw_opts}" | sort -n -k1,1 | awk -F'\t' '!seen[$1]++'
    fi
}

# Uncomment a single "! param = val" line in a CM1 .F file.
# Return codes: 0 = uncommented, 2 = not found, 3 = already active, 4 = multiple matches
uncomment_cm1_param() {
    local src_file="$1"
    local key="$2"
    local val="$3"

    local match_out summary_line match_count active_count
    match_out="$(TKEY="${key}" TVAL="${val}" awk '
        BEGIN {
            tkey = tolower(ENVIRON["TKEY"])
            tval = tolower(ENVIRON["TVAL"])
            count = 0
            active = 0
        }
        {
            raw = $0
            sub(/\r$/, "", raw)
            if (match(raw, /^[[:space:]]*!+[[:space:]]*/)) {
                rest = substr(raw, RLENGTH + 1)
                bang = index(rest, "!")
                code = (bang > 0) ? substr(rest, 1, bang - 1) : rest
                eq = index(code, "=")
                if (eq > 0) {
                    lhs = substr(code, 1, eq - 1)
                    rhs = substr(code, eq + 1)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", rhs)
                    if (tolower(lhs) == tkey && tolower(rhs) == tval) {
                        count++
                        printf "  line %d: %s\n", NR, raw
                    }
                }
            } else {
                bang = index(raw, "!")
                code = (bang > 0) ? substr(raw, 1, bang - 1) : raw
                eq = index(code, "=")
                if (eq > 0) {
                    lhs = substr(code, 1, eq - 1)
                    rhs = substr(code, eq + 1)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", rhs)
                    if (tolower(lhs) == tkey && tolower(rhs) == tval) {
                        active++
                        printf "  ACTIVE line %d: %s\n", NR, raw
                    }
                }
            }
        }
        END {
            printf "SUMMARY:%d:%d\n", count, active
        }
    ' "${src_file}")"

    summary_line="$(grep '^SUMMARY:' <<< "${match_out}" | tail -n 1)"
    match_count="$(cut -d: -f2 <<< "${summary_line}")"
    active_count="$(cut -d: -f3 <<< "${summary_line}")"

    if [[ "${match_count}" -eq 1 ]]; then
        local tmp_file
        tmp_file="$(mktemp)"
        TKEY="${key}" TVAL="${val}" awk '
            BEGIN {
                tkey = tolower(ENVIRON["TKEY"])
                tval = tolower(ENVIRON["TVAL"])
            }
            {
                raw = $0
                sub(/\r$/, "", raw)
                if (match(raw, /^[[:space:]]*!+[[:space:]]*/)) {
                    lead = substr(raw, 1, RLENGTH)
                    rest = substr(raw, RLENGTH + 1)
                    bang = index(rest, "!")
                    code = (bang > 0) ? substr(rest, 1, bang - 1) : rest
                    eq = index(code, "=")
                    if (eq > 0) {
                        lhs = substr(code, 1, eq - 1)
                        rhs = substr(code, eq + 1)
                        gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                        gsub(/^[[:space:]]+|[[:space:]]+$/, "", rhs)
                        if (tolower(lhs) == tkey && tolower(rhs) == tval) {
                            indent = lead
                            sub(/!+[[:space:]]*$/, "", indent)
                            print indent rest
                            next
                        }
                    }
                }
                print raw
            }
        ' "${src_file}" > "${tmp_file}"
        mv "${tmp_file}" "${src_file}"
        echo "  [OK] Uncommented '${key} = ${val}' in $(basename "${src_file}"):"
        grep -v '^SUMMARY:' <<< "${match_out}" || true
        return 0
    elif [[ "${match_count}" -gt 1 ]]; then
        echo "  [WARN] Found ${match_count} commented matches for '${key} = ${val}' in $(basename "${src_file}") — skipping automatic edit:"
        grep -v '^SUMMARY:' <<< "${match_out}" || true
        return 4
    elif [[ "${active_count}" -ge 1 ]]; then
        echo "  [INFO] '${key} = ${val}' is already uncommented in $(basename "${src_file}"):"
        grep -v '^SUMMARY:' <<< "${match_out}" || true
        return 3
    else
        return 2
    fi
}

# Safely update a runtime parameter in run/namelist.input (with .orig backup)
set_cm1_namelist_param() {
    local key="$1"
    local val="$2"
    local nml="${CM1_DIR}/run/namelist.input"

    if [[ ! -f "${nml}" ]]; then
        echo "  [INFO] No default run/namelist.input found; set '${key} = ${val},' in your case's namelist.input when running."
        return 1
    fi

    [[ -f "${nml}.orig" ]] || cp "${nml}" "${nml}.orig"

    local match_count
    match_count="$(TKEY="${key}" awk '
        BEGIN { tkey = tolower(ENVIRON["TKEY"]); c = 0 }
        {
            raw = $0
            sub(/\r$/, "", raw)
            if (match(raw, /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/)) {
                lhs = substr(raw, 1, RLENGTH - 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                if (tolower(lhs) == tkey) c++
            }
        }
        END { print c }
    ' "${nml}")"

    if [[ "${match_count}" -ne 1 ]]; then
        echo "  [INFO] Could not uniquely update '${key}' in run/namelist.input (matches=${match_count}); set '${key} = ${val},' in your case namelist."
        return 1
    fi

    local tmp_file
    tmp_file="$(mktemp)"
    TKEY="${key}" TVAL="${val}" awk '
        BEGIN { tkey = tolower(ENVIRON["TKEY"]); tval = ENVIRON["TVAL"] }
        {
            raw = $0
            sub(/\r$/, "", raw)
            if (match(raw, /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/)) {
                lhs = substr(raw, 1, RLENGTH - 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", lhs)
                if (tolower(lhs) == tkey) {
                    indent = raw
                    sub(/[^[:space:]].*$/, "", indent)
                    rest = substr(raw, RLENGTH + 1)
                    comment = ""
                    bang = index(rest, "!")
                    if (bang > 0) comment = "  " substr(rest, bang)
                    printf "%s%-12s= %s,%s\n", indent, lhs, tval, comment
                    next
                }
            }
            print raw
        }
    ' "${nml}" > "${tmp_file}"
    mv "${tmp_file}" "${nml}"
    echo "  [OK] Updated '${key} = ${val},' in ${nml} (backup: namelist.input.orig)."
    return 0
}

apply_cm1_param_choice() {
    local param="$1"
    local val="$2"
    local src_file="$3"
    local interactive="$4"

    if [[ -n "${src_file}" && -f "${src_file}" ]]; then
        local rc=0
        uncomment_cm1_param "${src_file}" "${param}" "${val}" || rc=$?
        if [[ "${rc}" -eq 0 || "${rc}" -eq 3 ]]; then
            return 0
        fi
        if [[ "${rc}" -eq 4 ]]; then
            if [[ "${interactive}" -eq 1 && -t 0 && -t 1 ]]; then
                local ans=""
                read -r -p "  Open $(basename "${src_file}") in editor to pick manually? [y/N]: " ans || true
                [[ "${ans}" =~ ^[Yy]$ ]] && open_cm1_editor "${src_file}"
            fi
            return 0
        fi
    fi

    # Standard CM1 releases read isnd/init3d/iwnd at runtime from namelist.input
    echo ""
    echo "  [INFO] No commented '! ${param} = ${val}' line found in $(basename "${src_file:-src/*.F}")."
    echo "         Standard CM1 reads '${param}' from namelist.input at runtime (instead of"
    echo "         uncommenting a line in the .F file), so editing Fortran directly may lock"
    echo "         the binary or hit INTENT(IN) compile errors."

    if [[ "${interactive}" -eq 1 && -t 0 && -t 1 ]]; then
        local choice=""
        echo "    [1] ---- Keep .F unmodified & set '${param} = ${val},' in run/namelist.input (recommended)"
        echo "    [2] ---- Open $(basename "${src_file:-src/*.F}") manually in nano before compiling"
        echo "    [0] ---- Skip (leave everything unchanged)"
        read -r -p "  Choose how to apply ${param}=${val} [1]: " choice || choice="1"
        choice="${choice:-1}"
        case "${choice}" in
            1) set_cm1_namelist_param "${param}" "${val}" || true ;;
            2) [[ -n "${src_file}" && -f "${src_file}" ]] && open_cm1_editor "${src_file}" ;;
            *) echo "  [INFO] Skipped '${param} = ${val}'." ;;
        esac
    else
        set_cm1_namelist_param "${param}" "${val}" || true
    fi
}

prompt_cm1_param() {
    local param="$1"
    local src_file="$2"
    local note=""
    if [[ "${param}" == "init3d" ]]; then
        note=" (note: CM1 spells this 'init3d', not 'init.3d')"
    elif [[ "${param}" == "iwnd" ]]; then
        note=" (note: CM1 spells this 'iwnd', not 'iwind')"
    fi

    local opts_raw=""
    opts_raw="$(extract_cm1_options "${param}" "${src_file}")"

    local has_zero_opt=0
    local zero_desc=""
    local num desc
    echo ""
    echo "---------------------------------------------------------"
    echo "${param} values${note}"
    echo "  Source: $(basename "${src_file:-unknown}") | run/README.namelist"
    echo "---------------------------------------------------------"
    echo "  [0] ---- Keep default (do not edit)"
    if [[ -n "${opts_raw}" ]]; then
        while IFS=$'\t' read -r num desc; do
            [[ -z "${num}" ]] && continue
            if [[ "${num}" == "0" ]]; then
                has_zero_opt=1
                zero_desc="${desc}"
                continue
            fi
            printf "  [%s] ---- %s\n" "${num}" "${desc}"
        done <<< "${opts_raw}"
    else
        echo "  (No option table parsed automatically; check ${CM1_DIR}/run/README.namelist"
        echo "   or enter an integer directly, or 'm' to inspect $(basename "${src_file:-src/*.F}").)"
    fi

    if [[ "${has_zero_opt}" -eq 1 ]]; then
        echo ""
        echo "  Tip: CM1 also defines value 0 (${zero_desc})."
        echo "       Enter '0' to skip editing, or '=0' to explicitly apply 0."
    fi

    local pick=""
    while true; do
        read -r -p "Select ${param} value (0 = do not edit, m = open editor) [0]: " pick || pick="0"
        pick="${pick:-0}"
        if [[ "${pick}" == "0" ]]; then
            echo "  [INFO] Keeping default for ${param} (no edit)."
            return 0
        elif [[ "${pick}" == "=0" ]]; then
            apply_cm1_param_choice "${param}" "0" "${src_file}" 1
            return 0
        elif [[ "${pick}" == "m" || "${pick}" == "M" ]]; then
            if [[ -n "${src_file}" && -f "${src_file}" ]]; then
                open_cm1_editor "${src_file}"
            fi
            return 0
        elif [[ "${pick}" =~ ^[0-9]+$ ]]; then
            apply_cm1_param_choice "${param}" "${pick}" "${src_file}" 1
            return 0
        else
            echo "  Please enter a number (0 to skip), '=0', or 'm' to open the editor."
        fi
    done
}

configure_cm1_params() {
    local base_file init3d_file
    base_file="$(find_cm1_src_file "base")"
    init3d_file="$(find_cm1_src_file "init3d")"

    [[ -n "${base_file}" && ! -f "${base_file}.orig" ]] && cp "${base_file}" "${base_file}.orig"
    [[ -n "${init3d_file}" && ! -f "${init3d_file}.orig" ]] && cp "${init3d_file}" "${init3d_file}.orig"

    if [[ "${CM1_RESET_DEFAULT}" -eq 1 ]]; then
        [[ -n "${base_file}" && -f "${base_file}.orig" ]] && cp "${base_file}.orig" "${base_file}"
        [[ -n "${init3d_file}" && -f "${init3d_file}.orig" ]] && cp "${init3d_file}.orig" "${init3d_file}"
        if [[ -f "${CM1_DIR}/run/namelist.input.orig" ]]; then
            cp "${CM1_DIR}/run/namelist.input.orig" "${CM1_DIR}/run/namelist.input"
        fi
        echo "==> Restored default CM1 source files (src/base.F, src/init3d.F)."
        return 0
    fi

    # Non-interactive CLI selections take priority
    if [[ -n "${CM1_ISND}" || -n "${CM1_INIT3D}" || -n "${CM1_IWND}" ]]; then
        [[ -n "${CM1_ISND}" ]]   && apply_cm1_param_choice "isnd"   "${CM1_ISND}"   "${base_file}"   0
        [[ -n "${CM1_INIT3D}" ]] && apply_cm1_param_choice "init3d" "${CM1_INIT3D}" "${init3d_file}" 0
        [[ -n "${CM1_IWND}" ]]   && apply_cm1_param_choice "iwnd"   "${CM1_IWND}"   "${base_file}"   0
    elif [[ "${CM1_EDIT_BASE}" -eq 1 ]]; then
        [[ -n "${base_file}" ]] && open_cm1_editor "${base_file}"
    elif [[ "${CM1_SKIP_PROMPT}" -eq 0 && -t 0 && -t 1 ]]; then
        echo ""
        echo "========================================================="
        echo "CM1 Pre-Compile Configuration (before running make)"
        echo "Choose values for isnd, init3d, and iwnd — or choose [0]"
        echo "on any item to keep CM1's default without editing."
        echo "========================================================="
        prompt_cm1_param "isnd"   "${base_file}"
        prompt_cm1_param "init3d" "${init3d_file}"
        prompt_cm1_param "iwnd"   "${base_file}"
    elif [[ "${CM1_SKIP_PROMPT}" -eq 0 ]]; then
        echo "==> Non-interactive terminal detected; keeping default CM1 settings."
    fi

    # Print any active source diffs before compiling
    local f
    for f in "${base_file}" "${init3d_file}"; do
        if [[ -n "${f}" && -f "${f}.orig" ]] && ! cmp -s "${f}.orig" "${f}"; then
            echo ""
            echo "==> Active changes in $(basename "${f}") (vs $(basename "${f}").orig):"
            diff -u "${f}.orig" "${f}" | head -n 40 || true
        fi
    done
}

install_cm1() {
    METEO_QUIET=1 source "${METEO_HOME}/env.sh"

    if [[ -x "${CM1_DIR}/run/cm1.exe" && "${CM1_CLI_CONFIGURED}" -eq 0 && "${CM1_REBUILD}" -eq 0 ]]; then
        echo "==> CM1 already installed. Skipping."
        echo "    (Tip: re-run with --cm1-isnd N, --cm1-init3d N, --cm1-iwnd N, --cm1-base default, or --cm1-rebuild.)"
        return 0
    fi

    if [[ ! -d "${CM1_DIR}" ]]; then
        echo "==> Downloading CM1 r${CM1_VERSION}..."
        cd "${METEO_HOME}"
        wget "https://www2.mmm.ucar.edu/people/bryan/cm1/cm1r${CM1_VERSION}.tar.gz" -O cm1.tar.gz
        echo "==> Extracting CM1 r${CM1_VERSION}..."
        tar -xf cm1.tar.gz
        rm -f cm1.tar.gz
    fi

    # Pre-make step: ask user for isnd, init3d, and iwnd (0 = keep default)
    configure_cm1_params

    local base_file init3d_file config_sig="none" prev_sig=""
    local sig_file="${CM1_DIR}/src/.meteo_cm1_config_sig"
    local sig_inputs=()
    base_file="$(find_cm1_src_file "base")"
    init3d_file="$(find_cm1_src_file "init3d")"
    [[ -n "${base_file}" && -f "${base_file}" ]] && sig_inputs+=("${base_file}")
    [[ -n "${init3d_file}" && -f "${init3d_file}" ]] && sig_inputs+=("${init3d_file}")
    if [[ ${#sig_inputs[@]} -gt 0 ]]; then
        config_sig="$(sha256sum "${sig_inputs[@]}" | sha256sum | awk '{print $1}')"
    fi
    [[ -f "${sig_file}" ]] && prev_sig="$(cat "${sig_file}")"

    if [[ -x "${CM1_DIR}/run/cm1.exe" && "${CM1_REBUILD}" -eq 0 && "${config_sig}" == "${prev_sig}" ]]; then
        echo "==> CM1 already compiled with these source settings. Skipping make."
        return 0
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

    if [[ -x ../run/cm1.exe || "${CM1_REBUILD}" -eq 1 ]]; then
        echo "==> Cleaning previous CM1 build artifacts..."
        make clean >/dev/null 2>&1 || true
    fi

    echo "==> Compiling CM1 r${CM1_VERSION} (jobs=${JOBS}) — log: ${METEO_HOME}/logs/compile_cm1.log"
    make -j"${JOBS}" > "${METEO_HOME}/logs/compile_cm1.log" 2>&1
    chmod a+r "${METEO_HOME}/logs/compile_cm1.log"
    [[ -x ../run/cm1.exe ]] || {
        echo "CM1 build failed. See ${METEO_HOME}/logs/compile_cm1.log"
        exit 1
    }
    printf '%s\n' "${config_sig}" > "${sig_file}"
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
