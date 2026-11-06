#!/bin/bash
set -euo pipefail

# ANATpipe.sh - fMRIPrep anatomical-only pipeline with optional Virtual Brain Grafting
# Usage:
#   Batch:    ./ANATpipe.sh <bids_dir> <out_dir>
#   Targeted: ./ANATpipe.sh <bids_dir> <out_dir> [sub-01 sub-02 ...]

# A config file is loaded automatically if it sits next to this script
# Override the config path with --config <file>:
#   ./ANATpipe.sh --config /path/to/my_cfg.txt <bids_dir> <out_dir>

# Any setting from the config can also be overridden inline:
#   SURFACE_RECON=1 ./ANATpipe.sh <bids_dir> <out_dir>

if [ -t 1 ]; then
    RED='\033[0;31m'; YEL='\033[0;33m'; GRN='\033[0;32m'
    BLU='\033[0;34m'; NC='\033[0m'; BOLD='\033[1m'
else
    RED=''; YEL=''; GRN=''; BLU=''; NC=''; BOLD=''
fi
 
log()      { echo -e "${BLU}[$(date '+%H:%M:%S')]${NC} $*"; }
log_ok()   { echo -e "${GRN}[$(date '+%H:%M:%S')]${NC} $*"; }
log_warn() { echo -e "${YEL}[$(date '+%H:%M:%S')]${NC} $*"; }
log_err()  { echo -e "${RED}[$(date '+%H:%M:%S')]${NC} $*" >&2; }
die()      { log_err "$*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${USER:=$(id -un)}"

USER_SURFACE_RECON="${SURFACE_RECON:-}"
USER_OUTPUT_SPACES="${OUTPUT_SPACES:-}"
USER_DRY_RUN="${DRY_RUN:-}"
USER_SKIP_EXISTING="${SKIP_EXISTING:-}"
USER_CLEAN_WORK="${CLEAN_WORK:-}"
USER_FS_LICENSE="${FS_LICENSE:-}"
USER_VBG_ENABLED="${VBG_ENABLED:-}"
USER_VBG_FALLBACK="${VBG_FALLBACK:-}"
USER_LESION_TYPE="${LESION_TYPE:-}"
USER_SIF_FMRI="${SIF_FMRI:-}"
USER_VBG_BIN="${VBG_BIN:-}"
USER_SIF_FASTSURFER="${SIF_FASTSURFER:-}"
USER_TEMPLATEFLOW_DIR="${TEMPLATEFLOW_DIR:-}"
USER_SESSIONS_FILTER="${SESSIONS_FILTER:-}"
    
VBG_OUTPUT_PATTERN="*T1_nat_filled.nii*"

CONFIG_FILE="${SCRIPT_DIR}/ANATpipe_cfg.txt"
if [ "${1:-}" = "--config" ]; then
    [ -n "${2:-}" ] || die "--config requires a path argument"
    CONFIG_FILE="$2"
    shift 2
fi

if [ -f "${CONFIG_FILE}" ]; then
    log "Loading config: ${CONFIG_FILE}"
    source "${CONFIG_FILE}"
else
    log_warn "No config file found at ${CONFIG_FILE} - using built-in defaults"
fi

[ -n "${USER_SURFACE_RECON}" ]       && SURFACE_RECON="${USER_SURFACE_RECON}"
[ -n "${USER_OUTPUT_SPACES}" ]       && OUTPUT_SPACES="${USER_OUTPUT_SPACES}"
[ -n "${USER_DRY_RUN}" ]             && DRY_RUN="${USER_DRY_RUN}"
[ -n "${USER_SKIP_EXISTING}" ]       && SKIP_EXISTING="${USER_SKIP_EXISTING}"
[ -n "${USER_CLEAN_WORK}" ]          && CLEAN_WORK="${USER_CLEAN_WORK}"
[ -n "${USER_FS_LICENSE}" ]          && FS_LICENSE="${USER_FS_LICENSE}"
[ -n "${USER_VBG_ENABLED}" ]         && VBG_ENABLED="${USER_VBG_ENABLED}"
[ -n "${USER_VBG_FALLBACK}" ]        && VBG_FALLBACK="${USER_VBG_FALLBACK}"
[ -n "${USER_LESION_TYPE}" ]         && LESION_TYPE="${USER_LESION_TYPE}"
[ -n "${USER_SIF_FMRI}" ]            && SIF_FMRI="${USER_SIF_FMRI}"
[ -n "${USER_VBG_BIN}" ]             && VBG_BIN="${USER_VBG_BIN}"
[ -n "${USER_SIF_FASTSURFER}" ]      && SIF_FASTSURFER="${USER_SIF_FASTSURFER}"
[ -n "${USER_TEMPLATEFLOW_DIR}" ]    && TEMPLATEFLOW_DIR="${USER_TEMPLATEFLOW_DIR}"
[ -n "${USER_SESSIONS_FILTER}" ]     && SESSIONS_FILTER="${USER_SESSIONS_FILTER}"

: "${SURFACE_RECON:=0}"
: "${OUTPUT_SPACES:=MNI152NLin6Asym:res-2}"
: "${DRY_RUN:=0}"
: "${SKIP_EXISTING:=1}"
: "${CLEAN_WORK:=0}"
: "${VBG_ENABLED:=0}"
: "${VBG_FALLBACK:=1}"
: "${FS_LICENSE:=${FREESURFER_HOME:-}/license.txt}"
: "${LESION_TYPE:=}"
: "${VBG_BIN:=$(command -v KUL_VBG.sh 2>/dev/null || true)}"
: "${SIF_FASTSURFER:=}"
: "${TEMPLATEFLOW_DIR:=}"
: "${SESSIONS_FILTER:=}"

if [ "$#" -lt 2 ]; then
    echo -e "${BOLD}Usage:${NC} $0 [--config <cfg>] <bids_dir> <out_dir> [sub-01 sub-02 ...]"
    echo
    echo "Settings are read from ANATpipe_cfg.txt (next to this script) or --config <file>"
    echo "Any setting can be overridden inline, e.g.: DRY_RUN=1 $0 ..."
    exit 1
fi

BIDS_DIR="$1"
OUT_DIR="$2"
VBG_LESION_DIR="$BIDS_DIR"

shift 2

if [ $# -eq 1 ] && [ -f "$1" ]; then
    log "Mode: Targeted - Reading subjects from file: $1"
    mapfile -t ONLY_THESE_SUBS < <(sed 's/^sub-//; s/[[:space:]]*//g; /^$/d' "$1")
else
    ONLY_THESE_SUBS=("${@#sub-}")
fi

[ -d "${BIDS_DIR}" ]                || die "BIDS directory not found: ${BIDS_DIR}"
[ -f "${FS_LICENSE}" ]              || die "FreeSurfer license not found: ${FS_LICENSE}"
command -v singularity &>/dev/null  || die "singularity not found in PATH"
command -v antsApplyTransforms &>/dev/null || die "antsApplyTransforms not found in PATH"
command -v python3 &>/dev/null || die "python3 not found in PATH"
python3 -c "import nibabel, numpy" 2>/dev/null || die "Python3 is missing nibabel or numpy"
[ -f "${SIF_FMRI}" ]                || die "fMRIPrep SIF image not found: ${SIF_FMRI}"

if [ "${VBG_ENABLED}" = "1" ]; then
    [ -n "${VBG_LESION_DIR}" ]  || die "VBG_ENABLED=1 but VBG_LESION_DIR is not set"
    [ -d "${VBG_LESION_DIR}" ]  || die "VBG lesion directory not found: ${VBG_LESION_DIR}"
    command -v "${VBG_BIN}" &>/dev/null || die "VBG binary not found in PATH: ${VBG_BIN}"
fi

if [ "${SURFACE_RECON}" = "1" ]; then
    [ -f "${SIF_FASTSURFER}" ] || die "FastSurfer SIF image not found: ${SIF_FASTSURFER}"
fi

mkdir -p "${OUT_DIR}/logs" "${OUT_DIR}/work"

if [ ${#ONLY_THESE_SUBS[@]} -eq 0 ]; then
    mapfile -t SUBJECTS < <(
    find "${BIDS_DIR}" -maxdepth 1 -mindepth 1 -type d -name 'sub-*' | sed 's|.*/sub-||' | sort
    )
    log "Mode: Batch - found ${#SUBJECTS[@]} subject(s)"
else
    SUBJECTS=("${ONLY_THESE_SUBS[@]}")
    log "Mode: Targeted - ${#SUBJECTS[@]} subject(s) specified"
fi

[ ${#SUBJECTS[@]} -gt 0 ] || die "No subjects found in ${BIDS_DIR}"

for sub in "${SUBJECTS[@]}"; do
    [ -d "${BIDS_DIR}/sub-${sub}" ] || log_warn "Subject folder missing: ${BIDS_DIR}/sub-${sub}"
done

read -ra SESSIONS_FILTER_ARR <<< "${SESSIONS_FILTER}"

declare -a SUBJECT_SESSIONS=()
for sub in "${SUBJECTS[@]}"; do
    mapfile -t sub_sessions < <(
        find "${BIDS_DIR}/sub-${sub}" -maxdepth 1 -mindepth 1 -type d -name 'ses-*' 2>/dev/null \
            | sed 's|.*/ses-||' | sort
    )

    if [ ${#sub_sessions[@]} -eq 0 ]; then
        SUBJECT_SESSIONS+=("${sub}:")
        continue
    fi

    for ses in "${sub_sessions[@]}"; do
        if [ ${#SESSIONS_FILTER_ARR[@]} -gt 0 ]; then
            keep=0
            for want in "${SESSIONS_FILTER_ARR[@]}"; do
                [ "${ses}" = "${want#ses-}" ] && keep=1 && break
            done
            [ "${keep}" -eq 1 ] || continue
        fi
        SUBJECT_SESSIONS+=("${sub}:${ses}")
    done
done

[ ${#SUBJECT_SESSIONS[@]} -gt 0 ] || die "No subject/session combinations to process (check SESSIONS_FILTER)"
log "Session discovery: ${#SUBJECT_SESSIONS[@]} subject/session run(s) queued"

echo
cat << 'EOF'
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀  ⠀⠀⠀⠀⠀⠀⠀⠀⣠⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀  ⠀⠄⢀⠀⠀⢀⣄⣷⣄⣀⠀⠀⠀⠀⠀⠲⡶⠂⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀  ⠀⠀⠀⠀⠀⠰⣖⣶⣷⣗⡲⠀⠀⠀⠀⠀⢀⡀⣀⣾⣄⣠⠀⠀⠀⠰⣖⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀  ⠀⠀⠀⠁⢀⡀⠀⣿⣿⣿⣟⠀⠀⠀⡀⠀⠀⠀⠀⠈⢻⣿⣿⠀⠀⠀⠀⢐⢐⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀  ⠀⠀⠀⠀⠀⠈⡃⣒⡛⣛⣿⣳⣒⡂⠀⠀⠀⠀⠀⡂⠀⣸⣿⣟⡂⢐⣒⣞⡋⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀  ⠀⠀⠀⠀⠀⢀⡃⠛⣗⣛⣛⣛⣿⣧⣖⠀⠀⠀⠘⣗⣚⣻⣟⣛⡇⢸⣿⠚⠓⠒⠊⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀  ⠀⠀⠀⠀⠀⠀⡀⠛⡃⡛⣗⣻⡟⠛⣻⣿⣿⣷⣾⣶⣿⣿⣿⣛⣛⣻⣗⢚⣗⣙⠁⠀⠀⠀⢀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀  ⠀⠈⠀⠂⣖⡗⣟⠇⠀⠁⢺⣿⣿⡇⠀⠛⠛⢿⣿⣿⣿⠿⡟⠋⠉⣿⣿⣷⢺⣟⣻⣿⣿⣖⣚⡘⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀  ⠀⠀⠀⠀⠂⢶⡆⣯⡆⣒⠀⢰⡷⣿⠁⠀⠀⠀⠐⠆⠐⠂⠀⠀⠀⠀⢈⣿⡏⢸⣷⣾⡾⠾⠖⠂⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀  ⠀⠀⡀⠀⠀⠀⣀⡄⣢⣆⡆⠀⡀⣖⣾⣄⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⢀⣷⣿⠀⢸⣿⣷⡄⠀⠀⠀⣀⣀⢠⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀  ⠀⠀⠀⠃⢤⣀⡀⣤⡄⠄⠂⢀⡇⠤⣶⣿⣷⡀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣾⣿⣿⡀⢸⣿⣿⣤⣤⣴⣴⣴⡶⠄⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
  ⠀⠀⠀⠀⡀⣀⡇⠤⡀⠀⠀⠀⢀⡃⠀⣤⡮⣿⣧⠀⠀⠀⣄⣀⠀⠀⢠⣤⣿⣤⢴⠄⢸⡿⠨⠀⠀⠼⠀⠠⠤⢀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
 ______  __  __  ______  ______        __
/\  _  \/\ \/\ \/\  _  \/\__  _\_____ /\_\  _____      __
\ \ \L\ \ \ `\\ \ \ \L\ \/_/\ \/\ '__`\/\ \/\ '__`\  /'__`\
 \ \  __ \ \ , ` \ \  __ \ \ \ \ \ \L\ \ \ \ \ \L\ \/\  __/
  \ \ \/\ \ \ \`\ \ \ \/\ \ \ \ \ \ ,__/\ \_\ \ ,__/\ \____\
   \ \_\ \_\ \_\ \_\ \_\ \_\ \ \_\ \ \/  \/_/\ \ \/  \/____/
    \/_/\/_/\/_/\/_/\/_/\/_/  \/_/\ \_\       \ \_\
                                   \/_/        \/_/

⠀⠀⠀⠀⠀⠀⠒⠒⠓⠓⠀⠀⠀⠀⠀⠀⡏⢹⡇⠉⠀⠀⠐⣷⣿⣷⣾⣾⡒⠀⠀⠀⠉⠑⡇⠐⠂⠀⠀⠀⠀⠀⠰⠛⠘⠂⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠈⠙⠀⠉⠅⢩⡯⠿⠁⠀⢀⢴⣿⣿⣿⣿⣿⣿⡿⣷⡄⠀⠀⠀⠙⢿⡅⠀⠲⠛⠛⠛⠛⠛⠐⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠋⠁⠙⠛⡆⡄⡄⠞⢛⣾⠏⠀⠀⢠⣾⣿⣿⣿⠿⠟⠻⠿⣿⣿⣿⣷⡤⣀⠀⢸⡇⢀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠁⠁⠀⠈⣿⠀⣠⣾⣿⡿⠗⠋⡁⠀⠀⠀⢄⣨⡍⠙⢿⣿⣿⡤⢸⡇⠈⠃⠠⣤⣠⣠⠃⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⣴⣿⣼⣿⣿⡿⠁⠀⢤⠇⠀⠀⠀⡄⠉⠀⠀⠀⢿⣿⣯⣼⡃⢀⡤⢀⠀⠈⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠭⣿⣿⣿⡟⠁⠄⠀⠀⠅⠀⠀⢀⠀⠀⠀⠀⠀⣤⣿⣿⠭⢤⣸⠄⠀⠨⠤⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠠⠤⠀⡀⢹⣿⣿⣧⠀⠀⠀⠀⠀⠀⠀⠨⣯⢤⣄⣤⣴⣽⢿⡇⠀⢨⢹⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠄⠄⠁⠈⠭⣿⣿⣯⡥⠔⠭⠁⠀⠀⠀⠁⠈⠁⠽⠏⠀⠀⠀⠀⠨⢹⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠆⢀⡁⠠⠉⠯⠍⠀⠭⠁⠀⠀⠀⠀⠀⠀⠀⠀⠀⠠⠀⠀⠀⠈⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀
⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠀⠁⠈⠋⠉⠀⠈⡅⠉⠁⠁⠀
EOF
echo
echo -e "${BOLD}-------------------------------------------------------------${NC}"
echo -e "${BOLD} fMRIPrep - VBG anatomical pipeline${NC}"
echo -e "${BOLD}-------------------------------------------------------------${NC}"
echo -e "  Config          : ${CONFIG_FILE}"
echo -e "  BIDS dir        : ${BIDS_DIR}"
echo -e "  Output          : ${OUT_DIR}"
echo -e "  Subjects        : ${SUBJECTS[*]}"
echo -e "  Sessions filter : ${SESSIONS_FILTER:-(all discovered sessions)}"
echo -e "  Sub/ses runs    : ${#SUBJECT_SESSIONS[@]}"
echo -e "  Output spaces   : ${OUTPUT_SPACES}"
if [ "${SURFACE_RECON}" = "1" ]; then
echo -e "  Surface recon   : ${SURFACE_RECON} (per subject/session, gated on native T1w <=1.5mm resolution)"
else
echo -e "  Surface recon   : ${SURFACE_RECON}"
fi
echo -e "  Dry run         : ${DRY_RUN}"
echo -e "  Skip existing   : ${SKIP_EXISTING}"
echo -e "  Clean work      : ${CLEAN_WORK}"
echo -e "  Lesion type     : ${LESION_TYPE}"
echo -e "  VBG enabled     : ${VBG_ENABLED}"
if [ "${VBG_ENABLED}" = "1" ]; then
echo -e "  VBG lesion dir  : ${VBG_LESION_DIR}"
echo -e "  VBG fallback    : ${VBG_FALLBACK}"
echo -e "  TemplateFlow dir: ${TEMPLATEFLOW_DIR:-(unset - fMRIPrep will download as needed)}"
fi
echo -e "${BOLD}-------------------------------------------------------------${NC}"
echo

declare -a SUCCEEDED=()
declare -a FAILED=()
declare -a SKIPPED=()
declare -a VBG_GRAFTED=()     
declare -a VBG_NO_MASK=()     

# ------------------------------------------------------------------------------
# Helper: build_patched_bids
#   Creates a subject BIDS tree in which the T1w is replaced with
#   the VBG-grafted image and everything else is copied from the original
#   BIDS directory.
#
#   Arguments:
#     $1  ORIG_BIDS_DIR   - original BIDS root
#     $2  SUBJECT_LABEL   - e.g. sub-01
#     $3  GRAFTED_T1W     - path to the grafted NIfTI produced by VBG
#     $4  PATCHED_BIDS    - where to create the patched tree
# ------------------------------------------------------------------------------

build_patched_bids() {
    local ORIG_BIDS="$1" SUB="$2" GRAFTED="$3" DEST="$4" SES_SUBPATH="${5:-}"

    rm -rf "${DEST:?}/${SUB:?}"
    mkdir -p "${DEST}/${SUB}${SES_SUBPATH}/anat"

    for f in "${ORIG_BIDS}"/{dataset_description.json,README,CHANGES,participants.tsv,participants.json,.bidsignore}; do
        [ -e "$f" ] && cp -p "$f" "${DEST}/$(basename "$f")"
    done
    
    [ -n "${BIDS_FILTER_FILE:-}" ] && [ -e "${BIDS_FILTER_FILE}" ] && cp -p "${BIDS_FILTER_FILE}" "${DEST}/$(basename "${BIDS_FILTER_FILE}")"

    local ORIG_ANAT="${ORIG_BIDS}/${SUB}${SES_SUBPATH}/anat"

    local T1W_BASENAME
    T1W_BASENAME=$(find "${ORIG_ANAT}" -maxdepth 1 -name "*${SUB}*T1w.nii*" 2>/dev/null | head -n 1 | xargs basename 2>/dev/null || true)

    if [ -z "${T1W_BASENAME}" ]; then
        log_warn "build_patched_bids: no *_T1w.nii* found in ${ORIG_ANAT}"
        return 1
    fi

    for f in "${ORIG_ANAT}"/*; do
        [ -e "$f" ] || continue
        
        local FNAME
        FNAME=$(basename "$f")

        if [ "${FNAME}" = "${T1W_BASENAME}" ]; then
            continue
        fi
        
        if [[ "${FNAME}" == *"roi"* ]]; then
            continue
        fi
        
        cp -p "$f" "${DEST}/${SUB}${SES_SUBPATH}/anat/${FNAME}"
    done

    cp -p "${GRAFTED}" "${DEST}/${SUB}${SES_SUBPATH}/anat/${T1W_BASENAME}"

}

# ------------------------------------------------------------------------------
# Helper: res_ok
#   Checks whether a T1w image has resolution of 1.5mm or finer (i.e. every voxel dimension <= 1.5mm)
#
#   Arguments:
#     $1  T1W_PATH   - path to a NIfTI T1w image
#
#   Returns 0 (true) if the resolution qualifies, 1 (false) otherwise.
# ------------------------------------------------------------------------------

res_ok() {
    local T1W_PATH="$1"
    python3 - "${T1W_PATH}" << 'EOF_PYTHON'
import sys
import nibabel as nib

img = nib.load(sys.argv[1])
zooms = img.header.get_zooms()[:3]

MAX_RES = 1.5 + 1e-3          

within_res = all(z <= MAX_RES for z in zooms)

sys.exit(0 if (within_res) else 1)
EOF_PYTHON
}

# ------------------------------------------------------------------------------
# Helper: nan_mask
#   Writes a copy of a probseg map with NaN wherever the (registered) lesion
#   mask == 1. No temp script on disk, so it is safe with parallel jobs.
#
#   Arguments: $1 prob map   $2 registered lesion mask   $3 output path
# ------------------------------------------------------------------------------
nan_mask() {
    python3 - "$1" "$2" "$3" << 'EOF_PYTHON'
import sys
import nibabel as nib
import numpy as np

prob_img = nib.load(sys.argv[1])
mask_img = nib.load(sys.argv[2])

prob_data = prob_img.get_fdata(dtype=np.float32)
mask_data = np.asanyarray(mask_img.dataobj)

if prob_data.shape != mask_data.shape:
    sys.exit("shape mismatch: prob %s vs mask %s" % (prob_data.shape, mask_data.shape))

prob_data[mask_data == 1] = np.nan

out = nib.Nifti1Image(prob_data, prob_img.affine, prob_img.header)
out.set_data_dtype(np.float32)
nib.save(out, sys.argv[3])
EOF_PYTHON
}
echo

LESION_TYPE_REQUESTED="${LESION_TYPE}"

for PAIR in "${SUBJECT_SESSIONS[@]}"; do

    start_t=$(date +%s)

    SUBJECT_LABEL="${PAIR%%:*}"
    SUBJECT_LABEL="${SUBJECT_LABEL#sub-}"
    SESSION_LABEL="${PAIR#*:}"
    SESSION_LABEL="${SESSION_LABEL#ses-}"

    if [ -n "${SESSION_LABEL}" ]; then
        HAS_SESSION=1
        SES_PATH="/ses-${SESSION_LABEL}"          
        SES_TAG="_ses-${SESSION_LABEL}"           
        SUBSES_LABEL="${SUBJECT_LABEL}/ses-${SESSION_LABEL}"  
        SUBSES_FLAT="${SUBJECT_LABEL}_ses-${SESSION_LABEL}"   
    else
        HAS_SESSION=0
        SES_PATH=""
        SES_TAG=""
        SUBSES_LABEL="${SUBJECT_LABEL}"
        SUBSES_FLAT="${SUBJECT_LABEL}"
    fi

    SUB_LOG="${OUT_DIR}/logs/${SUBSES_FLAT}_$(date '+%Y%m%d_%H%M%S').log"

    VBG_OUT_DIR=""
    PATCHED_BIDS=""

    log "Subject: ${SUBSES_LABEL}"

    EFFECTIVE_SURFACE_RECON="${SURFACE_RECON}"
    if [ "${SURFACE_RECON}" = "1" ]; then
        NATIVE_T1W_CHECK=$(ls "${BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/"sub-${SUBJECT_LABEL}${SES_TAG}_T1w.nii* 2>/dev/null | head -n 1 || true)

        if [ -n "${NATIVE_T1W_CHECK}" ] && [ -f "${NATIVE_T1W_CHECK}" ]; then
            T1W_ZOOMS=$(python3 -c "import sys,nibabel as nib; print('x'.join(f'{z:.3f}' for z in nib.load(sys.argv[1]).header.get_zooms()[:3]))" "${NATIVE_T1W_CHECK}" 2>/dev/null || echo "?")
            log "Resolution check on $(basename "${NATIVE_T1W_CHECK}"): ${T1W_ZOOMS} mm"
            if res_ok "${NATIVE_T1W_CHECK}"; then
                log_ok "T1w resolution check passed (<=1.5mm) - surface reconstruction enabled for ${SUBSES_LABEL}"
                EFFECTIVE_SURFACE_RECON=1
            else
                log_warn "T1w resolution does not meet the <=1.5mm requirement - surface reconstruction disabled for ${SUBSES_LABEL} (SURFACE_RECON was requested)"
                EFFECTIVE_SURFACE_RECON=0
            fi
        else
            log_warn "Could not locate native T1w to check resolution for ${SUBSES_LABEL} - surface reconstruction disabled as a precaution"
            EFFECTIVE_SURFACE_RECON=0
        fi
    fi

    LESION_TYPE="${LESION_TYPE_REQUESTED}"
    if [ "${LESION_TYPE_REQUESTED}" = "edemacore" ]; then
        LESION_ANAT_DIR="${BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat"
        if ! compgen -G "${LESION_ANAT_DIR}/*edemacore*roi.nii.gz" > /dev/null; then
            if compgen -G "${LESION_ANAT_DIR}/*core*roi.nii.gz" > /dev/null; then
                log_warn "edemacoreroi lesion mask not found for ${SUBSES_LABEL} - falling back to coreroi"
                LESION_TYPE="core"
            fi
        fi
    fi

    log "Generating .bidsfilter.json for ${SUBSES_LABEL}..."
    BIDS_FILTER_FILE="${BIDS_DIR}/.bidsfilter_${USER}_${SUBSES_FLAT}.json"
    if [ "${HAS_SESSION}" = "1" ]; then
        cat << EOF > "${BIDS_FILTER_FILE}"
{
    "t1w": {
    "datatype": "anat",
    "session": "${SESSION_LABEL}",
    "ceagent": null,
    "suffix": "T1w"
  },
    "roi": {
    "datatype": "anat",
    "session": "${SESSION_LABEL}",
    "suffix": "${LESION_TYPE}roi"
  }
}
EOF
    else
        cat << EOF > "${BIDS_FILTER_FILE}"
{
    "t1w": {
    "datatype": "anat",
    "ceagent": null,
    "suffix": "T1w"
  },
    "roi": {
    "datatype": "anat",
    "suffix": "${LESION_TYPE}roi"
  }
}
EOF
    fi

    if [ -f "${BIDS_FILTER_FILE}" ]; then
        log_ok "Created .bidsfilter.json at ${BIDS_FILTER_FILE}"
    else
        log_err "Failed to create .bidsfilter.json at ${BIDS_FILTER_FILE}"
        FAILED+=("${SUBSES_LABEL}")
        continue
    fi
    BIDS_FILTER_BASENAME="$(basename "${BIDS_FILTER_FILE}")"

    DO_FMRIPREP=1
    if [ "${SKIP_EXISTING}" = "1" ] && [ -f "${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_TAG}.html" ]; then
        log_warn "Output exists - skipping (set SKIP_EXISTING=0 to rerun)"
        SKIPPED+=("${SUBSES_LABEL}")
        DO_FMRIPREP=0
    fi

    if [ "${DO_FMRIPREP}" = "1" ]; then

        EFFECTIVE_BIDS_DIR="${BIDS_DIR}"
        VBG_OUT_DIR="${OUT_DIR}/vbg/${SUBSES_FLAT}"
        GRAFTED_T1W=$(find "${VBG_OUT_DIR}" -maxdepth 3 -name "${VBG_OUTPUT_PATTERN}" 2>/dev/null | head -n 1 || true)   

        if [ "${VBG_ENABLED}" = "1" ]; then

            if [ -f "${GRAFTED_T1W}" ]; then
                log "Grafted T1w already exists for ${SUBSES_LABEL} at ${GRAFTED_T1W} - skipping VBG"

                PATCHED_BIDS="${OUT_DIR}/vbg/${SUBSES_FLAT}_patched_bids"
                if build_patched_bids "${BIDS_DIR}" "sub-${SUBJECT_LABEL}" "${GRAFTED_T1W}" "${PATCHED_BIDS}" "${SES_PATH}"; then
                    EFFECTIVE_BIDS_DIR="${PATCHED_BIDS}"
                    log "fMRIPrep will use patched BIDS: ${PATCHED_BIDS}"
                    VBG_GRAFTED+=("${SUBSES_LABEL}")
                else
                    log_warn "build_patched_bids failed - falling back to standard pipeline"
                    VBG_NO_MASK+=("${SUBSES_LABEL} (patch-failed)")
                fi
            else

                LESION_MASK=$(ls "${EFFECTIVE_BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/"*${LESION_TYPE}*roi.nii.gz 2>/dev/null | head -n 1 || true)

                if [ ! -f "${LESION_MASK}" ]; then
                    if [ "${VBG_FALLBACK}" = "1" ]; then
                        log_warn "VBG: no lesion mask for ${SUBSES_LABEL} - running standard pipeline"
                        VBG_NO_MASK+=("${SUBSES_LABEL}")
                    else
                        log_warn "VBG: no lesion mask for ${SUBSES_LABEL} and VBG_FALLBACK=0 - skipping"
                        SKIPPED+=("${SUBSES_LABEL}")
                        continue
                    fi
                else
                    log "VBG: lesion mask found - ${LESION_MASK}"

                    VBG_OUT_DIR="${OUT_DIR}/vbg/${SUBSES_FLAT}"
                    mkdir -p "${VBG_OUT_DIR}"
                    
                    VBG_RUN_CMD=(
                        "${VBG_BIN}"
                            -S "${SUBJECT_LABEL}"
                            -a "${BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/sub-${SUBJECT_LABEL}${SES_TAG}_T1w.nii.gz"
                            -l "${LESION_MASK}"
                            -z "T1"
                            -o "${VBG_OUT_DIR}"
                            -m "${VBG_OUT_DIR}"
                            -n "${SLURM_CPUS_PER_TASK:-1}"
                    )

                    if [[ ${EFFECTIVE_SURFACE_RECON} -eq 1 ]]; then
                        VBG_RUN_CMD+=(-P "2")
                    fi

                    if [ "${DRY_RUN}" = "1" ]; then
                        log "[DRY RUN] Would run VBG:"
                        printf '  %s \\\n' "${VBG_RUN_CMD[@]}"
                    else
                        log "Running VBG for ${SUBSES_LABEL}..."
                        rm -rf "${VBG_OUT_DIR}/proc_VBG/sub-${SUBJECT_LABEL}"
                        
                        set +e
                        "${VBG_RUN_CMD[@]}" 2>&1 | tee -a "${SUB_LOG}"
                        VBG_EXIT="${PIPESTATUS[0]}"
                        set -e

                        if [ "${VBG_EXIT}" -ne 0 ]; then
                            log_err "VBG exited ${VBG_EXIT} for ${SUBSES_LABEL}"
                            if [ "${VBG_FALLBACK}" = "1" ]; then
                                log_warn "VBG failed - falling back to standard (un-grafted) pipeline"
                                VBG_NO_MASK+=("${SUBSES_LABEL} (VBG-failed)")
                                EFFECTIVE_BIDS_DIR="${BIDS_DIR}"
                            else
                                log_err "VBG_FALLBACK=0 - marking ${SUBSES_LABEL} as failed"
                                FAILED+=("${SUBSES_LABEL}")
                                continue
                            fi
                        else

                            GRAFTED_T1W=$(find "${VBG_OUT_DIR}" -maxdepth 3 -name "${VBG_OUTPUT_PATTERN}" 2>/dev/null | head -n 1 || true)

                            if [ -z "${GRAFTED_T1W}" ]; then
                                log_warn "VBG succeeded but no file matching '${VBG_OUTPUT_PATTERN}' found in ${VBG_OUT_DIR}"
                                log_warn "Check VBG_OUTPUT_PATTERN. Falling back to standard pipeline."
                                VBG_NO_MASK+=("${SUBSES_LABEL} (grafted-not-found)")
                            else
                                log_ok "VBG complete! grafted image: ${GRAFTED_T1W}"
                                PATCHED_BIDS="${OUT_DIR}/vbg/${SUBSES_FLAT}_patched_bids"
                                if build_patched_bids "${BIDS_DIR}" "sub-${SUBJECT_LABEL}" "${GRAFTED_T1W}" "${PATCHED_BIDS}" "${SES_PATH}"; then
                                    EFFECTIVE_BIDS_DIR="${PATCHED_BIDS}"
                                    log "fMRIPrep will use newly patched BIDS: ${PATCHED_BIDS}"
                                    VBG_GRAFTED+=("${SUBSES_LABEL}")
                                else
                                    log_warn "build_patched_bids failed after VBG - falling back to standard pipeline"
                                    VBG_NO_MASK+=("${SUBSES_LABEL} (patch-failed)")
                                fi
                            fi
                        fi
                    fi 
                fi
            fi
        else
            log "VBG not enabled - skipping VBG"  
        fi

        VBG_FS_DIR="${VBG_OUT_DIR}/output_VBG/sub-${SUBJECT_LABEL}/sub-${SUBJECT_LABEL}fastsurfer"
        HAS_VBG_FS=0
        HAS_STANDALONE_FS=0

        if [ -f "${GRAFTED_T1W}" ] && [ -d "${VBG_FS_DIR}" ]; then
            HAS_VBG_FS=1
        elif [ -d "${VBG_FS_DIR}" ] && [ ! -f "${GRAFTED_T1W}" ]; then
            HAS_STANDALONE_FS=1
        fi

        STANDALONE_FS_DIR="${VBG_FS_DIR}"

        if [ "${EFFECTIVE_SURFACE_RECON}" = "1" ] && [ "${HAS_VBG_FS}" = "0" ] && [ "${HAS_STANDALONE_FS}" = "0" ] && [ "${VBG_ENABLED}" = "0" ]; then
            log "No VBG or standalone surfaces available. Running standalone FastSurfer for ${SUBSES_LABEL}..."
            NATIVE_T1W=$(ls "${EFFECTIVE_BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/"sub-${SUBJECT_LABEL}${SES_TAG}_T1w.nii* 2>/dev/null | head -n 1 || true)
            
            GEN_TMP="${TMPDIR:-/tmp}"

            if [ -n "${NATIVE_T1W}" ] && [ -f "${NATIVE_T1W}" ]; then
                mkdir -p "${STANDALONE_FS_DIR}"
                
                FS_CMD=(
                    singularity run
                    -B "${GEN_TMP}"
                    -B "${EFFECTIVE_BIDS_DIR}:/data"
                    -B "${STANDALONE_FS_DIR}:/output"
                    -B "$(dirname "${FS_LICENSE}"):/fs_license"
                    "${SIF_FASTSURFER}"
                    --fs_license "/fs_license/$(basename "${FS_LICENSE}")"
                    --sid "sub-${SUBJECT_LABEL}"
                    --sd "/output"
                    --t1 "/data/sub-${SUBJECT_LABEL}${SES_PATH}/anat/$(basename "${NATIVE_T1W}")"
                    --parallel --threads "${SLURM_CPUS_PER_TASK:-1}"
                )

                if [ "${DRY_RUN}" = "1" ]; then
                    log "[DRY RUN] Would run standalone FastSurfer:"
                    printf '  %s \\\n' "${FS_CMD[@]}"
                    HAS_STANDALONE_FS=1
                else
                    set +e
                    "${FS_CMD[@]}" 2>&1 | tee -a "${SUB_LOG}"
                    FS_EXIT="${PIPESTATUS[0]}"
                    set -e

                    if [ "${FS_EXIT}" -eq 0 ]; then
                        log_ok "Standalone FastSurfer complete for ${SUBSES_LABEL}"
                        HAS_STANDALONE_FS=1
                    else
                        log_err "Standalone FastSurfer failed with exit code ${FS_EXIT} for ${SUBSES_LABEL}"
                    fi
                fi
            else
                log_err "No T1w image found to run standalone FastSurfer for ${SUBSES_LABEL}"
            fi
        else
            log "Using existing FastSurfer surfaces for ${SUBSES_LABEL}"
        fi  

        read -ra OUTPUT_SPACES_ARR <<< "${OUTPUT_SPACES}"

        SINGULARITY_BINDS=(
        -B "${EFFECTIVE_BIDS_DIR}":/bids
        -B "${OUT_DIR}":/deriv
        -B "${OUT_DIR}/work":/work
        -B "$(dirname "${FS_LICENSE}")":/license
        )

        FMRIPREP_ENV_ARGS=()
        if [ -n "${TEMPLATEFLOW_DIR}" ]; then
            SINGULARITY_BINDS+=(-B "${TEMPLATEFLOW_DIR}":/templateflow)
            FMRIPREP_ENV_ARGS+=(--env TEMPLATEFLOW_HOME=/templateflow)
        fi

        FMRIPREP_ARGS=(
            /bids /deriv participant
            --participant-label "${SUBJECT_LABEL}"
            --fs-license-file /license/"$(basename "${FS_LICENSE}")"
            --bids-filter-file /bids/"${BIDS_FILTER_BASENAME}"
            --output-spaces "${OUTPUT_SPACES_ARR[@]}"
            --nthreads "${SLURM_CPUS_PER_TASK:-1}"
            --omp-nthreads "${SLURM_CPUS_PER_TASK:-1}"
            --work-dir /work
            --no-msm
            --anat-only
            --no-track-sessions
        )

        if [ "${HAS_VBG_FS}" = "1" ]; then
            log "Passing VBG-rescued FastSurfer surfaces to fMRIPrep..."
            SINGULARITY_BINDS+=(-B "${OUT_DIR}":"${OUT_DIR}")   
            FMRIPREP_ARGS+=(--fs-subjects-dir "${VBG_FS_DIR}")          
            FMRIPREP_ARGS+=(--fs-no-resume)
        elif [ "${HAS_STANDALONE_FS}" = "1" ]; then
            log "Passing standalone FastSurfer surfaces to fMRIPrep..."
            SINGULARITY_BINDS+=(-B "${STANDALONE_FS_DIR}":"${STANDALONE_FS_DIR}")   
            FMRIPREP_ARGS+=(--fs-subjects-dir "${STANDALONE_FS_DIR}")          
            FMRIPREP_ARGS+=(--fs-no-resume)
        else
            FMRIPREP_ARGS+=(--fs-no-reconall)
        fi

        FMRIPREP_CMD=(singularity run "${FMRIPREP_ENV_ARGS[@]}" "${SINGULARITY_BINDS[@]}" "${SIF_FMRI}" "${FMRIPREP_ARGS[@]}")

        if [ "${DRY_RUN}" = "1" ]; then
            log "[DRY RUN] Would run fMRIPrep:"
            printf '  %s \\\n' "${FMRIPREP_CMD[@]}"
            SUCCEEDED+=("${SUBSES_LABEL} (dry-run)")
            continue
        fi

        log "Log: ${SUB_LOG}"

        set +e
        "${FMRIPREP_CMD[@]}" 2>&1 | tee -a "${SUB_LOG}"
        EXIT_CODE="${PIPESTATUS[0]}"
        set -e

        if [ "${HAS_SESSION}" = "1" ] && [ -f "${OUT_DIR}/sub-${SUBJECT_LABEL}.html" ]; then
            mv -f "${OUT_DIR}/sub-${SUBJECT_LABEL}.html" "${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_TAG}.html"
        fi

        if [ "${EXIT_CODE}" -eq 0 ]; then
            log_ok "Finished: ${SUBSES_LABEL}"
            SUCCEEDED+=("${SUBSES_LABEL}")
        else
            log_err "fmriprep exited ${EXIT_CODE} for ${SUBSES_LABEL} - see ${SUB_LOG}"
            FAILED+=("${SUBSES_LABEL}")
        fi
    fi

    if [ -f "${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_TAG}.html" ]; then
        FEAT_DIR="${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/features"
        mkdir -p "${FEAT_DIR}"

        LESION_MASK=$(ls "${BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/"*${LESION_TYPE}*roi.nii.gz 2>/dev/null | head -n 1 || true)

        mapfile -t ALL_LESION_MASKS < <(ls "${BIDS_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/"*roi.nii.gz 2>/dev/null || true)

        if ! compgen -G "${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/anat/*space-*probseg.nii.gz" > /dev/null; then
            log_err "${SUBSES_LABEL}: no normalized (space-*) probseg maps in anat/ - tissue maps NOT written to features/ (fMRIPrep output incomplete?)"
        fi

        if [ ${#ALL_LESION_MASKS[@]} -gt 0 ]; then
            log "Found ${#ALL_LESION_MASKS[@]} lesion mask(s) in anat/ - registering all to ${OUTPUT_SPACES} and NaNing probabilistic maps with the selected mask (${LESION_TYPE:-none})..."

            for PROB_MAP in "${OUT_DIR}"/sub-"${SUBJECT_LABEL}${SES_PATH}"/anat/*space-*probseg.nii.gz; do
                [ -e "${PROB_MAP}" ] || continue
                
                PROB_MAP_NAME=$(basename "${PROB_MAP}")
                
                SPACE_TAG=$(echo "${PROB_MAP_NAME}" | grep -o 'space-[^_]*' || echo "")
                if [ -z "${SPACE_TAG}" ]; then
                    log "Skipping ${PROB_MAP_NAME} (no standard space tag found)..."
                    continue
                fi
                SPACE=${SPACE_TAG#space-}
                
                TRANSFORM=$(ls "${OUT_DIR}"/sub-"${SUBJECT_LABEL}${SES_PATH}"/anat/*from-T1w_to-${SPACE}_mode-image_xfm.h5 2>/dev/null | head -n 1 || true)
                
                if [ -z "${TRANSFORM}" ]; then
                    log_warn "No T1w-to-${SPACE} transform found. Skipping ${PROB_MAP_NAME}..."
                    continue
                fi

                declare -A NORM_MASK_PATHS=()

                for LMASK in "${ALL_LESION_MASKS[@]}"; do
                    LMASK_BASENAME=$(basename "${LMASK}")

                    LESION_DESC=$(echo "${LMASK_BASENAME}" | sed -E 's/.*[_-]([A-Za-z0-9]+)roi\.nii(\.gz)?$/\1/')
                    if [ "${LESION_DESC}" = "${LMASK_BASENAME}" ] || [ -z "${LESION_DESC}" ]; then
                        LESION_DESC=""
                    fi

                    NORM_MASK_NAME="sub-${SUBJECT_LABEL}_space-${SPACE}_res-2_desc-lesion_${LESION_DESC}roi.nii.gz"
                    NORM_MASK_PATH="${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_PATH}/features/${NORM_MASK_NAME}"

                    if [ ! -f "${NORM_MASK_PATH}" ]; then
                        log "Registering lesion mask ${LMASK_BASENAME} to space ${SPACE}..."
                        if ! antsApplyTransforms -d 3 \
                            -i "${LMASK}" \
                            -r "${PROB_MAP}" \
                            -t "${TRANSFORM}" \
                            -n NearestNeighbor \
                            -o "${NORM_MASK_PATH}"; then
                            log_err "Failed ANTs registration of ${LMASK_BASENAME} for space ${SPACE}"
                            continue
                        fi
                        log_ok "Saved registered lesion mask: features/${NORM_MASK_NAME}"
                    else
                        log "Lesion mask ${LMASK_BASENAME} already registered for space ${SPACE}. Skipping ANTs."
                    fi

                    NORM_MASK_PATHS["${LMASK_BASENAME}"]="${NORM_MASK_PATH}"
                done

                if [ -n "${LESION_MASK:-}" ] && [ -f "${LESION_MASK}" ]; then
                    SELECTED_NORM_MASK="${NORM_MASK_PATHS[$(basename "${LESION_MASK}")]:-}"

                    if [ -n "${SELECTED_NORM_MASK}" ] && [ -f "${SELECTED_NORM_MASK}" ]; then
                        log "Adding NaNs to ${PROB_MAP_NAME}..."
                        NAN_TMP="${FEAT_DIR}/.tmp_${PROB_MAP_NAME}"
                        if nan_mask "${PROB_MAP}" "${SELECTED_NORM_MASK}" "${NAN_TMP}" \
                           && mv -f "${NAN_TMP}" "${FEAT_DIR}/${PROB_MAP_NAME}"; then
                            log_ok "Saved NaN-masked map: features/${PROB_MAP_NAME}"
                        else
                            rm -f "${NAN_TMP}"
                            log_err "Failed NaN masking for ${PROB_MAP_NAME} (mask: ${SELECTED_NORM_MASK})"
                        fi
                    else
                        log_warn "Selected lesion mask was not registered to space ${SPACE} - skipping NaN masking for ${PROB_MAP_NAME}"
                    fi
                fi

                unset NORM_MASK_PATHS
            done
            
        else
            log "No lesion mask found. Copying registered tissue segmentation maps to features..."
            
            for PROB_MAP in "${OUT_DIR}"/sub-"${SUBJECT_LABEL}${SES_PATH}"/anat/*space-*probseg.nii.gz; do
                if [ -e "${PROB_MAP}" ]; then
                    PROB_MAP_NAME=$(basename "${PROB_MAP}")
                    
                    if echo "${PROB_MAP_NAME}" | grep -q 'space-'; then
                        cp -p "${PROB_MAP}" "${FEAT_DIR}/${PROB_MAP_NAME}"
                        log_ok "Copied registered map: features/${PROB_MAP_NAME}"
                    else
                        log "Skipping native/unregistered map: ${PROB_MAP_NAME}"
                    fi
                fi
            done
        fi
    fi

    FS_DIR="${OUT_DIR}/vbg/${SUBSES_FLAT}/output_VBG/sub-${SUBJECT_LABEL}/sub-${SUBJECT_LABEL}fastsurfer"

    if [ -f "${OUT_DIR}/sub-${SUBJECT_LABEL}${SES_TAG}.html" ] && [ -d "${FS_DIR}" ]; then
            log "Mapping native surface metrics to fsaverage for ${SUBSES_LABEL}..."
            
            SUBJ_ID="sub-${SUBJECT_LABEL}"
            FEAT_DIR="${OUT_DIR}/${SUBJ_ID}${SES_PATH}/features"
            mkdir -p "${FEAT_DIR}"

            export SUBJECTS_DIR="${FS_DIR}"

            declare -A hemi_label=([lh]=L [rh]=R)

            for hemi in lh rh; do
                for metric in thickness sulc area curv volume; do
                    
                    if [ ! -f "${FS_DIR}/${SUBJ_ID}/surf/${hemi}.${metric}" ]; then
                        log_warn "Native metric ${hemi}.${metric} not found. Skipping..."
                        continue
                    fi
                    
                    TMP_MGH="${FEAT_DIR}/tmp_${hemi}.${metric}.mgh"
                    OUT_TMP="${FEAT_DIR}/tmp_${hemi}_${metric}.gii"
                    OUT_GII="${FEAT_DIR}/${SUBJ_ID}${SES_TAG}_hemi-${hemi_label[$hemi]}_space-fsaverage_${metric}.shape.gii"

                    if [[ "$metric" == "area" || "$metric" == "volume" ]]; then
                        if ! mris_preproc \
                            --s "${SUBJ_ID}" \
                            --target fsaverage \
                            --hemi "${hemi}" \
                            --meas "${metric}" \
                            --out "${TMP_MGH}"; then
                            log_err "mris_preproc failed for ${hemi}.${metric}"
                            continue 
                        fi
                    else
                        if ! mri_surf2surf \
                            --srcsubject "${SUBJ_ID}" \
                            --trgsubject fsaverage \
                            --hemi "${hemi}" \
                            --sval "${FS_DIR}/${SUBJ_ID}/surf/${hemi}.${metric}" \
                            --tval "${TMP_MGH}"; then
                            log_err "mri_surf2surf failed for ${hemi}.${metric}"
                            continue
                        fi
                    fi

                    if [ -f "${TMP_MGH}" ]; then
                        GEN_TMP="${FEAT_DIR}/${hemi}.tmp_${hemi}_${metric}.gii"
                        mris_convert -c "${TMP_MGH}" "${FS_DIR}/fsaverage/surf/${hemi}.white" "${OUT_TMP}" || true
                        if   [ -f "${GEN_TMP}" ]; then mv "${GEN_TMP}" "${OUT_GII}"
                        elif [ -f "${OUT_TMP}" ]; then mv "${OUT_TMP}" "${OUT_GII}"
                        else log_err "mris_convert produced no GIFTI for ${hemi}.${metric}"
                        fi
                        rm -f "${TMP_MGH}" "${OUT_TMP}" "${GEN_TMP}"
                    else
                        log_err "Mapping failed for ${hemi}.${metric}"
                    fi

                done
            done
            rm -f "${FEAT_DIR}"/*.log
            log_ok "Surface metrics mapped and converted to GIFTI"

            if [ -n "${LESION_MASK:-}" ] && [ -f "${LESION_MASK}" ]; then

                T1W_TO_FSNATIVE_XFM=$(ls "${OUT_DIR}/${SUBJ_ID}${SES_PATH}/anat/"*from-T1w_to-fsnative_mode-image_xfm.txt 2>/dev/null | head -n 1 || true)

                if [ -z "${T1W_TO_FSNATIVE_XFM}" ]; then
                    log_warn "No T1w-to-fsnative transform found in anatomical derivatives - skipping lesion surface projection for ${SUBSES_LABEL}"
                else
                    log "Projecting selected lesion mask (${LESION_TYPE:-lesion}) to native surface and registering to fsaverage..."

                    LESION_WORK_DIR="${OUT_DIR}/work/lesion_surf_${SUBSES_FLAT}"
                    mkdir -p "${LESION_WORK_DIR}"

                    FSNATIVE_REF="${LESION_WORK_DIR}/${SUBJ_ID}_fsnative_ref.nii.gz"
                    if ! mri_convert "${FS_DIR}/${SUBJ_ID}/mri/orig.mgz" "${FSNATIVE_REF}" >/dev/null 2>&1; then
                        log_err "mri_convert failed to build fsnative reference for ${SUBSES_LABEL} - skipping lesion surface projection"
                    else
                        LESION_FSNATIVE="${LESION_WORK_DIR}/${SUBJ_ID}_lesion_fsnative.nii.gz"

                        if ! antsApplyTransforms -d 3 \
                            -i "${LESION_MASK}" \
                            -r "${FSNATIVE_REF}" \
                            -t "${T1W_TO_FSNATIVE_XFM}" \
                            -n NearestNeighbor \
                            -o "${LESION_FSNATIVE}"; then
                            log_err "Failed to bring lesion mask to fsnative space for ${SUBSES_LABEL}"
                        else
                            for hemi in lh rh; do
                                LESION_SURF_NATIVE="${LESION_WORK_DIR}/${hemi}.lesion.mgh"
                                LESION_SURF_FSAVG="${LESION_WORK_DIR}/${hemi}.lesion.fsaverage.mgh"
                                LESION_GII_TMP="${LESION_WORK_DIR}/${hemi}_lesion.gii"
                                LESION_GII_OUT="${FEAT_DIR}/${SUBJ_ID}${SES_TAG}_hemi-${hemi_label[$hemi]}_space-fsaverage_desc-lesion_${LESION_TYPE}roi.shape.gii"

                                if ! mri_vol2surf \
                                    --src "${LESION_FSNATIVE}" \
                                    --regheader "${SUBJ_ID}" \
                                    --hemi "${hemi}" \
                                    --projfrac-max 0 1 0.1 \
                                    --interp nearest \
                                    --o "${LESION_SURF_NATIVE}"; then
                                    log_err "mri_vol2surf failed for ${hemi} lesion mask (${SUBSES_LABEL})"
                                    continue
                                fi

                                if ! mri_surf2surf \
                                    --srcsubject "${SUBJ_ID}" \
                                    --trgsubject fsaverage \
                                    --hemi "${hemi}" \
                                    --sval "${LESION_SURF_NATIVE}" \
                                    --tval "${LESION_SURF_FSAVG}" \
                                    --mapmethod nnf; then
                                    log_err "mri_surf2surf failed for ${hemi} lesion mask (${SUBSES_LABEL})"
                                    continue
                                fi

                                GEN_LESION_TMP="${LESION_WORK_DIR}/${hemi}.${hemi}_lesion.gii"
                                mris_convert -c "${LESION_SURF_FSAVG}" "${FS_DIR}/fsaverage/surf/${hemi}.white" "${LESION_GII_TMP}" || true
                                if   [ -f "${GEN_LESION_TMP}" ]; then
                                    mv "${GEN_LESION_TMP}" "${LESION_GII_OUT}"
                                    log_ok "Saved lesion surface projection: features/$(basename "${LESION_GII_OUT}")"
                                elif [ -f "${LESION_GII_TMP}" ]; then
                                    mv "${LESION_GII_TMP}" "${LESION_GII_OUT}"
                                    log_ok "Saved lesion surface projection: features/$(basename "${LESION_GII_OUT}")"
                                else
                                    log_err "mris_convert produced no GIFTI for ${hemi} lesion mask (${SUBSES_LABEL})"
                                fi
                            done
                        fi
                    fi

                    rm -rf "${LESION_WORK_DIR}"
                fi
            fi
    fi

    if [ "${CLEAN_WORK}" = "1" ]; then
        log "Cleaning work directory for ${SUBSES_LABEL}..."
        rm -rf "${OUT_DIR}/work/fmriprep_"*"_wf/sub_${SUBJECT_LABEL}_wf"
	
        VBG_PROC_DIR="${OUT_DIR}/vbg/${SUBSES_FLAT}/proc_VBG"
        if [ -d "${VBG_PROC_DIR}" ]; then
            mkdir -p "${OUT_DIR}/logs/vbg"
            find "${VBG_PROC_DIR}" -maxdepth 2 -name "KUL_VBG_prep_log_*.txt" -print0 | while IFS= read -r -d '' log_file; do
                cp -p "${log_file}" "${OUT_DIR}/logs/vbg/${SUBSES_FLAT}_$(basename "${log_file}")"
            done
        fi

        rm -rf "${OUT_DIR}/vbg/${SUBSES_FLAT}/proc_VBG"
    fi

    if [ -d "${PATCHED_BIDS}" ]; then
        log "Cleaning temporary patched BIDS directory for ${SUBSES_LABEL}..."
        rm -rf "${PATCHED_BIDS}"
    fi

    end_t=$(date +%s)
    run_time_m=$(( (end_t - start_t) / 60 ))
    run_time_h=($(echo "scale=4; (${run_time_m}/60)" | bc ))
    echo
    echo -e "${BOLD}-----------------------------------------------------------${NC}"
    echo -e "${BOLD} ${SUBSES_LABEL} completed in ${run_time_h} hours ${NC}"
    echo -e "${BOLD}-----------------------------------------------------------${NC}"
    echo
done

echo
echo -e "${BOLD}-----------------------------------------------------------${NC}"
echo -e "${BOLD} Summary${NC}"
echo -e "${BOLD}-----------------------------------------------------------${NC}"

if [ ${#SUCCEEDED[@]} -gt 0 ]; then
    echo -e "${GRN}  Succeeded   (${#SUCCEEDED[@]}):   ${SUCCEEDED[*]}${NC}"
fi

if [ ${#SKIPPED[@]} -gt 0 ]; then
    echo -e "${YEL}  Skipped     (${#SKIPPED[@]}):    ${SKIPPED[*]}${NC}"
fi

if [ ${#FAILED[@]} -gt 0 ]; then
    echo -e "${RED}  Failed      (${#FAILED[@]}):     ${FAILED[*]}${NC}"
fi

if [ "${VBG_ENABLED}" = "1" ]; then
    if [ ${#VBG_GRAFTED[@]} -gt 0 ]; then
        echo -e "${GRN}  VBG grafted (${#VBG_GRAFTED[@]}): ${VBG_GRAFTED[*]}${NC}"
    fi
    if [ ${#VBG_NO_MASK[@]} -gt 0 ]; then
        echo -e "${YEL}  VBG no-mask (${#VBG_NO_MASK[@]}): ${VBG_NO_MASK[*]}${NC}"
    fi
fi

echo -e "  Logs: ${OUT_DIR}/logs/"
echo -e "${BOLD}-----------------------------------------------------------${NC}"

[ ${#FAILED[@]} -eq 0 ]