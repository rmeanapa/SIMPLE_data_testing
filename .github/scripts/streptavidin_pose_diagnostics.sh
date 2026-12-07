#!/usr/bin/env bash
# Collect native SIMPLE evidence; GNU awk calculates statistics and renders HTML/SVG.
set -euo pipefail
if (( $# != 4 )); then
    echo "Usage: $0 RUN_ROOT OUTPUT_DIR MAKE_REPORT REFERENCE" >&2
    exit 2
fi
command -v gawk >/dev/null || { echo 'Pose diagnostics require GNU awk (gawk).' >&2; exit 1; }
root=$(realpath "$1")
mkdir -p "$2"
out=$(realpath "$2")
report=$(realpath "$3")
truth=$(realpath "$4")
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
awk_script="$script_dir/streptavidin_pose_diagnostics.awk"
: > "$out/case_index.tsv"
: > "$out/worker_files.tsv"
: > "$out/collector_notices.tsv"
: > "$out/references.tsv"
shopt -s nullglob

notice() { printf '%s\t%s\n' "$case_name" "$1" >> "$out/collector_notices.tsv"; }

compare_map() {
    local iteration=$1 kind=$2 volume=$3 work result direct mirrored hand f05 f143 crossing05 crossing0143 endpoint
    if [[ ! -f $volume ]]; then
        notice "Reference FSC unavailable: missing $volume"
        return
    fi
    work="$out/$case_name/${iteration}_${kind}"
    mkdir -p "$work"
    echo "Reference FSC: $case_name $kind iteration $iteration"
    if ! bash "$report" --compare-volume "$volume" "$truth" "$work" > "$work/comparison.log" 2>&1; then
        notice "Reference comparison failed; see $work/comparison.log"
        return
    fi
    result=$(tail -n 1 "$work/comparison.log")
    IFS='|' read -r direct mirrored hand f05 f143 crossing05 crossing0143 endpoint <<< "$result"
    if [[ -z $crossing05 || -z $crossing0143 || -z $endpoint ]]; then
        notice "Incomplete reference comparison; see $work/comparison.log"
        return
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$case_name" "$iteration" "$kind" "$volume" "$direct" "$mirrored" "$hand" "$f05" "$f143" \
        "$crossing05" "$crossing0143" "$endpoint" >> "$out/references.tsv"
}

cases=(5 10 15 20 25)
if grep -Fxq $'pose_prior_10\tyes' "$root/inputs.tsv" 2>/dev/null; then
    cases=(5 10 10_prior 15 20 25)
fi
if grep -Fxq $'unperturbed_control\tyes' "$root/inputs.tsv" 2>/dev/null; then
    cases=(0 "${cases[@]}")
fi
for case_id in "${cases[@]}"; do
    candidates=("$root/"*_refine3D_auto_pose_error_"$case_id")
    case_name="pose_error_$case_id"
    if [[ "$case_id" == 0 ]]; then case_name=unperturbed_control; fi
    if (( ${#candidates[@]} != 1 )) || [[ ! -d ${candidates[0]} ]]; then
        printf '%s\t-\n' "$case_name" >> "$out/case_index.tsv"
        continue
    fi
    dir=${candidates[0]}
    printf '%s\t%s\n' "$case_name" "$dir" >> "$out/case_index.tsv"
    for path in "$dir"/EXIT_CODE_JOB_*; do
        [[ ${path##*/} =~ ^EXIT_CODE_JOB_[0-9]+$ ]] || continue
        printf '%s\texit\t%s\n' "$case_name" "$path" >> "$out/worker_files.tsv"
    done
    for path in "$dir"/BENCH/REFINE3D_BENCH_PART*.txt; do
        printf '%s\tbench\t%s\n' "$case_name" "$path" >> "$out/worker_files.tsv"
    done
    last_iteration=0
    if [[ -f $dir/LOG ]]; then
        last_iteration=$(gawk '/>>> ITERATION +[0-9]+ *$/ {n=$NF} END {print n+0}' "$dir/LOG")
    fi
    compare_map 0 initial_raw "$dir/initial/recvol_state01.mrc"
    declare -A iteration_maps=() iteration_types=()
    # A current display takes precedence when both current and legacy files survive.
    for suffix in lp pproc pproc_nu; do
        for path in "$dir"/recvol_state01_iter*_"$suffix".mrc; do
            name=${path##*/}
            [[ $name =~ ^recvol_state01_iter([0-9]+)_${suffix}\.mrc$ ]] || continue
            iteration=$((10#${BASH_REMATCH[1]}))
            iteration_maps[$iteration]=$path
            iteration_types[$iteration]="iteration_$suffix"
        done
    done
    if (( ${#iteration_maps[@]} )); then
        while IFS= read -r iteration; do
            compare_map "$iteration" "${iteration_types[$iteration]}" "${iteration_maps[$iteration]}"
        done < <(printf '%s\n' "${!iteration_maps[@]}" | sort -n)
    fi
    compare_map "$last_iteration" final_raw "$dir/rec_final_state01.mrc"
done

gawk -v root="$root" -v out="$out" -v reporttime="$(date -u +%Y-%m-%dT%H:%M:%SZ)" -f "$awk_script"
