#!/usr/bin/env bash
#
# Usage:
#   ./make_report.sh <system_dir> [system_dir ...]
#
# By default this writes build/index.html plus per-system reports in
# build/reports/. Set REPORT_SITE_DIR to choose a different output directory.
# Pass streptavidin to compare all 100 solve3D restarts against truth.
# A streptavidin_pose_errors campaign compares its refined maps against truth.

set -euo pipefail

# Used when backfilling historical Actions logs; share the report's FSC parser.
# Reuse the exact final-map comparison for retained iteration maps.
recover_history_only=0
if [[ ${1:-} == --recover-fsc-history ]]; then
  [[ $# == 2 ]] || { echo 'Usage: make_report.sh --recover-fsc-history REPORT_SITE' >&2; exit 2; }
  recover_history_only=1
  shift
fi
compare_volume_only=0
if [[ ${1:-} == --compare-volume ]]; then
  [[ $# == 4 ]] || { echo 'Usage: make_report.sh --compare-volume MAP REFERENCE OUTPUT_DIR' >&2; exit 2; }
  compare_volume_only=1
  compare_volume=$(realpath -- "$2")
  compare_truth=$(realpath -- "$3")
  mkdir -p -- "$4"
  compare_work=$(cd -- "$4" && pwd -P)
  set -- "$(dirname -- "$compare_volume")"
fi
final_metrics_only=0
if [[ ${1:-} == --final-metrics ]]; then
  final_metrics_only=1
  shift
fi
pose_metrics_only=0
if [[ ${1:-} == --pose-cont-metrics ]]; then
  pose_metrics_only=1
  shift
fi

PAGES_OUTPUT_DIR="${REPORT_SITE_DIR:-build}"
SIMPLE_SOURCE_DIR="${SIMPLE_SOURCE_DIR:-/home/meanapanedar2/SIMPLE}"

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <system_dir> [system_dir ...]" >&2
  exit 1
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=""
MOVIE_IMAGE_SAMPLE_LIMIT=10
MOVIE_IMAGE_SAMPLE_THRESHOLD=100
FINAL_RESOLUTION_THRESHOLD_ANGSTROM="${REPORT_FINAL_RESOLUTION_MAX_ANGSTROM:-6.0}"
SINGLE_WORKFLOW_RESOLUTION_THRESHOLD_ANGSTROM="${REPORT_SINGLE_WORKFLOW_RESOLUTION_MAX_ANGSTROM:-5.0}"

if ! awk -v value="$FINAL_RESOLUTION_THRESHOLD_ANGSTROM" 'BEGIN {
  exit !(value ~ /^[0-9]+([.][0-9]+)?$/ && value > 0)
}'; then
  echo "REPORT_FINAL_RESOLUTION_MAX_ANGSTROM must be a positive number" >&2
  exit 1
fi

if ! awk -v value="$SINGLE_WORKFLOW_RESOLUTION_THRESHOLD_ANGSTROM" 'BEGIN {
  exit !(value ~ /^[0-9]+([.][0-9]+)?$/ && value > 0)
}'; then
  echo "REPORT_SINGLE_WORKFLOW_RESOLUTION_MAX_ANGSTROM must be a positive number" >&2
  exit 1
fi

SYSTEM_ROOTS=()
for root_arg in "$@"; do
  if [[ -d "$root_arg" ]]; then
    SYSTEM_ROOTS+=("$(cd "$root_arg" && pwd -P)")
  elif [[ -d "$SCRIPT_DIR/$root_arg" ]]; then
    SYSTEM_ROOTS+=("$(cd "$SCRIPT_DIR/$root_arg" && pwd -P)")
  else
    case "$root_arg" in
      snr005|snr05|snr005_nightly)
        snr005_root="${REPORT_SNR005_PACKAGE:-${SNR005_PACKAGE:-/mnt/beegfs/elmlund/snr005_nightly_package}}"
        [[ -d "$snr005_root" ]] || { echo "Missing SNR005 package: $snr005_root" >&2; exit 1; }
        SYSTEM_ROOTS+=("$(cd "$snr005_root" && pwd -P)")
        continue
        ;;
      streptavidin|streptav4|streptavin)
        streptavidin_root="${REPORT_STREPTAVIDIN_ROOT:-/mnt/beegfs/elmlund/datasets_for_nightly_tests/streptavidin}"
        if [[ -d "$streptavidin_root" ]]; then
          SYSTEM_ROOTS+=("$(cd "$streptavidin_root" && pwd -P)")
          continue
        fi
        ;;
    esac
    echo "Input directory does not exist: $root_arg" >&2
    exit 1
  fi
done

report_name_part=""
for system_root in "${SYSTEM_ROOTS[@]}"; do
  system_name="$(basename "$system_root")"
  system_name="${system_name//[^A-Za-z0-9._-]/_}"
  if [[ -z "$report_name_part" ]]; then
    report_name_part="$system_name"
  else
    report_name_part="${report_name_part}_${system_name}"
  fi
done
OUTPUT="${REPORT_OUTPUT:-$(pwd)/report_${report_name_part}.html}"

html_escape() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

display_name_for_root() {
  case "$(basename "$1")" in
    snr005)
      printf '%s\n' 'Three-state SNR 0.05 benchmark'
      ;;
    test_single_workflow_fcc)
      printf '%s\n' 'SINGLE workflow — FCC Pt'
      ;;
    test_single_workflow_alloy)
      printf '%s\n' 'SINGLE workflow — random-site FCC Pt/Ni'
      ;;
    test_single_workflow_wurtzite)
      printf '%s\n' 'SINGLE workflow — wurtzite CdSe'
      ;;
    *)
      basename "$1"
      ;;
  esac
}

is_streptavidin_pose_errors_root() {
  case "$(basename "$1")" in
    streptavidin_pose_errors|streptavidin_pose_errors_*) return 0 ;;
    *) return 1 ;;
  esac
}

is_streptavidin_root() {
  if is_streptavidin_pose_errors_root "$1"; then return 0; fi
  case "$(basename "$1")" in
    streptavidin|streptav4|streptavin) return 0 ;;
  esac
  [[ -f "$1/8_select_particles/streptav4.simple" ]]
}

# Retained reference packages can be rendered without running SIMPLE.
is_snr005_report_root() {
  [[ -f "$1/results/summary.tsv" && -f "$1/data/labels_f05.txt" ]]
}

write_snr005_report() (
  local root=$1 destination=$2 staging
  staging=$(mktemp -d)
  trap 'rm -rf -- "$staging"' EXIT
  python3 "$SCRIPT_DIR/.github/scripts/snr005_report.py" "$root" "$staging/site"
  mkdir -p -- "$destination"
  cp -R -- "$staging/site/." "$destination/"
)

is_snr005_root() {
  [[ $(basename "$1") == snr005 ]]
}

snr005_comparison_dir() {
  printf '%s/comparisons/snr005\n' "$PAGES_OUTPUT_DIR"
}

snr005_score() {
  local package="$1" labels="$2"

  # The packaged scorer uses math.comb (Python 3.8). Supply it before loading
  # the unchanged scorer on SIMPLE's supported Python 3.7 runtime.
  python3 -I - "$package/tools/acc3.py" "$labels" \
    --truth "$package/data/labels_f05.txt" --tsv <<'PY'
import math
import runpy
import sys

if not hasattr(math, 'comb'):
    def comb(n, k):
        if n < 0 or k < 0:
            raise ValueError('n and k must be nonnegative')
        if k > n:
            return 0
        k = min(k, n - k)
        value = 1
        for i in range(1, k + 1):
            value = value * (n - k + i) // i
        return value
    math.comb = comb

scorer = sys.argv[1]
sys.argv = [scorer] + sys.argv[2:]
runpy.run_path(scorer, run_name='__main__')
PY
}

write_snr005_comparison() {
  local root="$1" package out errors solve_dir final_state score state_file stage
  local accuracy ari recall populations inactive verdict file
  local complete=0 wall_time=unavailable wall_seconds
  local solve_dirs=() final_states=()

  package=${REPORT_SNR005_PACKAGE:-${SNR005_PACKAGE:-/mnt/beegfs/elmlund/snr005_nightly_package}}
  out=$(snr005_comparison_dir)
  mkdir -p "$out"
  errors="$out/score_errors.log"
  : > "$errors"
  printf 'scope\taccuracy\tari\trecall\tpopulations\tinactive\tverdict\tfile\n' > "$out/results.tsv"
  if [[ -f "$root/LOG" ]] && grep -q 'SIMPLE_SOLVE3D NORMAL STOP' "$root/LOG" &&
      ! grep -qE '^ERROR!|ERROR STOP|FINAL ALL-PARTICLE RECONSTRUCTION SKIPPED' "$root/LOG"; then
    complete=1
  else
    printf 'Run did not complete final reconstruction normally; retained stage scores are provisional.\n' >> "$errors"
  fi
  if [[ -f "$root/runtime.tsv" ]]; then
    cp -- "$root/runtime.tsv" "$out/runtime.tsv"
    wall_seconds=$(awk -F '\t' '$1=="solve3d_seconds" {print $2; exit}' "$root/runtime.tsv")
    if [[ $wall_seconds =~ ^[0-9]+$ ]]; then wall_time=$(format_duration "$wall_seconds"); fi
  fi

  while IFS= read -r solve_dir; do solve_dirs+=("$solve_dir"); done < <(
    find "$root" -mindepth 1 -maxdepth 1 -type d -name '*_solve3D' -print | sort -V
  )
  if [[ ${#solve_dirs[@]} -gt 0 && -r "$package/tools/acc3.py" && -r "$package/data/labels_f05.txt" ]]; then
    solve_dir=${solve_dirs[${#solve_dirs[@]}-1]}
    while IFS= read -r final_state; do final_states+=("$final_state"); done < <(
      find "$solve_dir" -type f -name 'states_iter*.txt' -print | sort -V
    )
    if [[ ${#final_states[@]} -gt 0 && $complete -eq 1 ]]; then
      final_state=${final_states[${#final_states[@]}-1]}
      if score=$(snr005_score "$package" "$final_state" 2>> "$errors"); then
        printf 'final\t%s\t%s\n' "$score" "${final_state#"$root"/}" >> "$out/results.tsv"
      fi
    else
      printf 'No completed final assignment is available under %s\n' "$solve_dir" >> "$errors"
    fi
    while IFS= read -r state_file; do
      stage=${state_file##*/states_stage}; stage=${stage%.txt}
      [[ $stage != 0 ]] || continue
      if score=$(snr005_score "$package" "$state_file" 2>> "$errors"); then
        printf 'stage %s\t%s\t%s\n' "$stage" "$score" "${state_file#"$root"/}" >> "$out/results.tsv"
      fi
    done < <(find "$solve_dir" -type f -name 'states_stage*.txt' -print | sort -V)
  elif [[ ${#solve_dirs[@]} -eq 0 ]]; then
    printf 'No solve3D output directory found under %s\n' "$root" >> "$errors"
  else
    printf 'SNR005 scorer or truth labels are not readable under %s\n' "$package" >> "$errors"
  fi

  {
    printf '<section><h2>Three-state recovery against simulation truth</h2>\n'
    printf '<p>Found states are matched one-to-one to the three true states. Separated requires accuracy ≥ 0.90 and recall ≥ 0.75 for every state; partial requires accuracy ≥ 0.75 or two recovered states.</p>\n'
    printf '<p>This verdict measures particle-label recovery only. Nightly map correctness has not been evaluated against the truth maps; reference map comparisons below are historical.</p>\n'
    printf '<p>solve3D wall time: %s</p>\n' "$(printf '%s' "$wall_time" | html_escape)"
    if [[ -f "$out/runtime.tsv" ]]; then
      printf '<p><a href="../comparisons/snr005/runtime.tsv">Runtime identity, seed and timing</a></p>\n'
    fi
    if [[ $complete -eq 0 ]]; then
      printf '<p>INCOMPLETE: stage scores are provisional; no final verdict is available.</p>\n'
    fi
    printf '<table><thead><tr><th>Result</th><th>Accuracy</th><th>ARI</th><th>Recall (states 1/2/3)</th><th>Found populations</th><th>Inactive</th><th>Verdict</th></tr></thead><tbody>\n'
    if [[ $(wc -l < "$out/results.tsv") -eq 1 ]]; then
      printf '<tr><td colspan="7">No score is available. Inspect the <a href="../comparisons/snr005/score_errors.log">scorer diagnostic</a> and workflow logs.</td></tr>\n'
    else
      while IFS=$'\t' read -r scope accuracy ari recall populations inactive verdict file; do
        [[ $scope != scope ]] || continue
        printf '<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td><strong>%s</strong></td></tr>\n' \
          "$(printf '%s' "$scope" | html_escape)" "$(printf '%s' "$accuracy" | html_escape)" \
          "$(printf '%s' "$ari" | html_escape)" "$(printf '%s' "$recall" | html_escape)" \
          "$(printf '%s' "$populations" | html_escape)" "$(printf '%s' "$inactive" | html_escape)" \
          "$(printf '%s' "$verdict" | html_escape)"
      done < "$out/results.tsv"
    fi
    printf '</tbody></table><p><a href="../comparisons/snr005/results.tsv">Download metrics TSV</a> · <a href="../comparisons/snr005/score_errors.log">Scorer diagnostic</a></p></section>\n'
  } > "$out/table.html"
  python3 "$SCRIPT_DIR/.github/scripts/snr005_report.py" --reference-tables \
    "$package" "$out" | sed 's|href="reference_|href="../comparisons/snr005/reference_|g' >> "$out/table.html"
}

streptavidin_comparison_dir() {
  local name
  name="$(basename "$1")"
  name="${name//[^A-Za-z0-9._-]/_}"
  printf '%s/comparisons/%s\n' "$PAGES_OUTPUT_DIR" "$name"
}

# SIMPLE supplies header inspection, docking and FSC; the existing report owns HTML.
streptavidin_simple() {
  local label="$1"
  shift
  local status=0
  env OMP_NUM_THREADS=1 OMP_THREAD_LIMIT=1 OPENBLAS_NUM_THREADS=1 \
    SIMPLE_QSYS=local SIMPLE_SEED=20260923 "$STREPTAVIDIN_EXEC" "$@" mkdir=no nthr=1 \
    > "$label.log" 2>&1 || status=$?
  if (( status )); then
    printf '%s failed (exit %s); see %s.log\n' "$label" "$status" "$label" > error.txt
    return 1
  fi
}

streptavidin_compare() (
  local volume="$1" truth="$2" work="$3"
  local box pixel truth_box truth_pixel metrics hand cc direct mirrored truth_fsc
  cd "$work" || return 1
  rm -f direct.txt mirrored.txt mirrored_input.mrc docked_direct.mrc docked_mirrored.mrc truth_fsc.csv comparison_grid.tsv error.txt
  metrics=$(volume_header_metrics "$volume" 1) || { echo 'Cannot read output volume grid' > error.txt; return 1; }
  IFS='|' read -r box pixel <<< "$metrics"
  metrics=$(volume_header_metrics "$truth" 1) || { echo 'Cannot read ground-truth volume grid' > error.txt; return 1; }
  IFS='|' read -r truth_box truth_pixel <<< "$metrics"
  if ! awk -v b="$box" -v p="$pixel" -v tb="$truth_box" -v tp="$truth_pixel" \
      'BEGIN { d=p-tp; if(d<0)d=-d; exit !(b==tb && d<=tp*0.0001) }'; then
    if (( ! compare_volume_only )) || ! awk -v b="$box" -v p="$pixel" -v tb="$truth_box" -v tp="$truth_pixel" \
        'BEGIN {d=b*p-tb*tp; if(d<0)d=-d; exit !(d<=tb*tp*0.0001)}'; then
      echo 'Truth/output physical boxes differ; cannot compare without a defined grid transform' > error.txt
      return 1
    fi
    # Fourier downsample the finer map; never invent extra sampled frequencies.
    printf 'volume_box\t%s\nvolume_pixel\t%s\nreference_box\t%s\nreference_pixel\t%s\n' \
      "$box" "$pixel" "$truth_box" "$truth_pixel" > comparison_grid.tsv
    if (( box < truth_box )); then
      streptavidin_simple scale_reference prg=scale vol1="$truth" \
        outvol="$work/reference_common_grid.mrc" "smpd=$truth_pixel" "newbox=$box" || return 1
      truth="$work/reference_common_grid.mrc"
    else
      streptavidin_simple scale_volume prg=scale vol1="$volume" \
        outvol="$work/volume_common_grid.mrc" "smpd=$pixel" "newbox=$truth_box" || return 1
      volume="$work/volume_common_grid.mrc"
    fi
    metrics=$(volume_header_metrics "$volume" 1) || return 1
    IFS='|' read -r box pixel <<< "$metrics"
    metrics=$(volume_header_metrics "$truth" 1) || return 1
    IFS='|' read -r truth_box truth_pixel <<< "$metrics"
    if ! awk -v b="$box" -v p="$pixel" -v tb="$truth_box" -v tp="$truth_pixel" \
        'BEGIN {d=p-tp; if(d<0)d=-d; exit !(b==tb && d<=tp*0.0001)}'; then
      echo 'Native resampling did not produce the expected common grid' > error.txt
      return 1
    fi
  fi
  if ! awk -v b="$box" -v p="$pixel" 'BEGIN { exit !(b*p>80) }'; then
    echo 'Comparison mask must fit inside the volume' > error.txt
    return 1
  fi
  streptavidin_simple mirror prg=volops vol1="$volume" outvol="$work/mirrored_input.mrc" \
    mirr=x smpd="$pixel" stats=no || return 1
  for hand in direct mirrored; do
    local input="$volume"
    [[ "$hand" != mirrored ]] || input="$work/mirrored_input.mrc"
    streptavidin_simple "dock_$hand" prg=dock_volpair vol1="$truth" vol2="$input" \
      outvol="$work/docked_$hand.mrc" outfile="$work/$hand.txt" smpd="$pixel" \
      hp=100 lp=20 mskdiam=80 || return 1
    cc=$(awk -F= '/^cc=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$hand.txt")
    if ! awk -v cc="$cc" 'BEGIN {exit !(cc ~ /^[-+]?[0-9]*[.]?[0-9]+([Ee][-+]?[0-9]+)?$/ && cc>=-1 && cc<=1)}'; then
      echo "Invalid docking correlation for $hand" > error.txt
      return 1
    fi
    if [[ "$hand" == direct ]]; then direct="$cc"; else mirrored="$cc"; fi
  done
  hand=direct
  if awk -v d="$direct" -v m="$mirrored" 'BEGIN {exit !(m>d)}'; then hand=mirrored; fi
  streptavidin_simple truth_fsc prg=fsc vol1="$truth" vol2="$work/docked_$hand.mrc" \
    smpd="$pixel" mskdiam=80 automsk=no || return 1
  if ! truth_fsc=$(LC_ALL=C awk -v csv=truth_fsc.csv \
      -f "$SCRIPT_DIR/.github/scripts/streptavidin_truth_fsc.awk" truth_fsc.log); then
    rm -f truth_fsc.csv
    echo 'Missing or invalid truth FSC samples or summary; see truth_fsc.log' > error.txt
    return 1
  fi
  printf 'comparison_box\t%s\ncomparison_pixel\t%s\n' "$box" "$pixel" >> comparison_grid.tsv || return 1
  printf '%s|%s|%s|%s\n' "$direct" "$mirrored" "$hand" "$truth_fsc"
)

streptavidin_fsc_endpoint_detail() {
  LC_ALL=C awk -v threshold="$1" -v endpoint="$2" -v pixel="$3" '
    BEGIN {
      nyquist = sprintf("%.2f", 2 * pixel)
      if (sprintf("%.2f", endpoint) == nyquist) {
        printf "FSC %s stayed above threshold through the Nyquist limit of %s Å (%.12g Å pixel size).", threshold, nyquist, pixel
      } else {
        printf "FSC %s stayed above threshold through the last sampled shell at %s Å (%.12g Å pixel size).", threshold, endpoint, pixel
      }
      print " No downward crossing was measured."
    }'
}

resolution_above_limit() {
  [[ -n "$1" ]] && awk -v value="$1" -v limit="$FINAL_RESOLUTION_THRESHOLD_ANGSTROM" \
    'BEGIN { exit !(value > limit) }'
}

write_streptavidin_comparisons() {
  local root="$1" out truth campaign task log directory volume error status metrics work index count=0
  local direct mirrored hand fsc05 fsc0143 crossing05 crossing0143 endpoint pixel threshold crossing details name row_class metric_class
  local file_heading='Output volume' file_index
  local file_labels=('Initial volume' 'Initial project' 'Initial poses' 'Final project' 'Iteration volumes' 'Final poses' 'Worker benchmark logs' 'Reference-comparison maps' 'Original estimated poses' 'Refinement log' 'Reconstruction log' 'Run metadata')
  local file_paths=()
  local directories=() candidates=() tasks=("$1"/restart_[0-9]*)
  local indices=({1..100}) expected=100 case_label=restart first_heading=Restart row_label
  local volume_names=(rec_final_state01.mrc recvol_state01.mrc)
  local pose_errors=0 manifest_status expected_label=restarts shift_max shift_mode angle prior_10=0
  local -A pose_shifts=([0]=0 [5]=1 [10]=3 [15]=5 [20]=7 [25]=9)
  if is_streptavidin_pose_errors_root "$root"; then
    pose_errors=1; indices=(5 10 15 20 25); case_label='pose-error case'
    if grep -Fxq $'pose_prior_10\tyes' "$root/inputs.tsv" 2>/dev/null; then
      indices=(5 10 10_prior 15 20 25)
      prior_10=1
    fi
    if grep -Fxq $'unperturbed_control\tyes' "$root/inputs.tsv" 2>/dev/null; then
      indices=(0 "${indices[@]}")
    fi
    expected=${#indices[@]}
    volume_names=(rec_final_state01.mrc); expected_label=cases
    shift_mode=$(awk -F '\t' '$1=="shift_error_mode" {print $2;exit}' "$root/inputs.tsv" 2>/dev/null || true)
    first_heading='Euler-coordinate bounds / per-axis x,y shift bounds'
    file_heading='Output files'
  fi
  out=$(streptavidin_comparison_dir "$root")
  mkdir -p "$out"
  out=$(cd "$out" && pwd -P)
  rm -f "$out/results.json" "$out/results.csv" # Superseded by the table and TSV.
  truth="${REPORT_STREPTAVIDIN_TRUTH:-/mnt/beegfs/elmlund/datasets_for_nightly_tests/streptavidin/ground_truth.mrc}"
  truth=$(realpath -m -- "$truth")
  STREPTAVIDIN_EXEC="${REPORT_SIMPLE_EXEC:-${SIMPLE_PATH:+$SIMPLE_PATH/bin/}simple_exec}"
  # Commands execute under comparisons/, so resolve any relative executable first.
  if [[ "$STREPTAVIDIN_EXEC" == */* ]]; then STREPTAVIDIN_EXEC=$(realpath -m -- "$STREPTAVIDIN_EXEC"); fi
  campaign="$root"
  if ! compgen -G "$root/SOLVE3D_OUTPUT_RESTART*" > /dev/null && \
      ! compgen -G "$root/*_solve3D" > /dev/null && [[ -d "$root/8_select_particles" ]]; then
    campaign="$root/8_select_particles"
  fi
  if (( pose_errors )); then printf 'angle_max_deg\tshift_max_px\tcase_id'; else printf 'restart'; fi > "$out/results.tsv"
  printf '\tvolume\tstatus\tdirect_cc\tmirrored_cc\thand\tfsc05\tfsc0143\terror\tcrossing_05\tcrossing_0143\tendpoint_A\n' >> "$out/results.tsv"
  {
    if (( pose_errors )); then
      printf '<h2>Streptavidin: pose perturbations against ground truth</h2>\n'
      if [[ ! -f "$root/inputs.tsv" ]]; then
        printf '<p>Campaign input metadata is missing; the bounds below describe the expected cases, not verified completed runs.</p>\n'
      fi
      printf '<p>Independent bounded errors per Euler coordinate and per x/y axis: '
      for index in "${indices[@]}"; do
        if [[ "$index" != 0 && "$index" != 10_prior ]]; then printf '±%s° / ±%s px; ' "$index" "${pose_shifts[$index]}"; fi
      done
      if [[ "${indices[0]}" == 0 ]]; then
        printf 'The unperturbed control (0° / 0 px) uses the same reconstruction and refinement settings. '
      fi
      if (( prior_10 )); then
        printf 'The two 10° / 3 px arms share one starting project and one reconstruction. '
      fi
      printf 'Each case starts from the same original project. The polar Euler angle remains in [0,180]. The reference is used only for evaluation.</p>\n'
    else
      printf '<h2>Streptavidin: all restart volumes against ground truth</h2>\n'
    fi
    printf '<p>Ground truth: <code>%s</code>. Both hands docked at 100–20 Å; truth FSC uses an 80 Å spherical soft mask.</p>\n' "$(printf '%s' "$truth" | html_escape)"
    printf '<p>Red FSC values exceed the resolution limit of <strong>%s Å</strong>. Red rows also identify failed or missing runs. These highlights do not change the run status.</p>\n' "$FINAL_RESOLUTION_THRESHOLD_ANGSTROM"
    printf '<table><thead><tr><th>%s</th><th>%s</th><th>Status</th><th>Direct docking CC</th><th>Mirrored docking CC</th><th>Selected hand</th><th>Truth FSC=0.5 (Å)</th><th>Truth FSC=0.143 (Å)</th><th>Details</th></tr></thead><tbody>\n' "$first_heading" "$file_heading"
  } > "$out/table.html"
  for index in "${indices[@]}"; do
    task="$campaign"; log="$task/SOLVE3D_OUTPUT_RESTART$index"
    error=""; volume=""; directory=""; status=missing; details=""
    direct=""; mirrored=""; hand=""; fsc05=""; fsc0143=""; crossing05=""; crossing0143=""; endpoint=""
    row_label="$index"
    if (( pose_errors )); then
      angle=${index%_prior}
      shift_max=${pose_shifts[$angle]}
      row_label="±$angle° / ±$shift_max px"
      case "$index" in
        0) row_label='Unperturbed control (0° / 0 px)' ;;
        10) if (( prior_10 )); then row_label+=' (no prior)'; fi ;;
        10_prior) row_label+=' (pose prior)' ;;
      esac
      mapfile -t candidates < <(compgen -G "$root/*_refine3D_auto_pose_error_$index" | sort)
      if [[ ${#candidates[@]} != 1 || ! -d ${candidates[0]} ]]; then
        error='Missing or ambiguous refinement directory'
      else
        directory=${candidates[0]}; log="$directory/LOG"
        if [[ ! -f "$log" ]]; then
          error='Missing refinement log'
        elif grep -qE '^ERROR!|ERROR STOP' "$log"; then
          error='Refinement log reports an error'; status=failed
        elif ! grep -q 'SIMPLE_REFINE3D NORMAL STOP' "$log"; then
          error='No successful refinement completion marker'
        fi
        manifest_status=$(awk -F '\t' -v level="$angle" -v shift="$shift_max" -v mode="$shift_mode" -v id="$index" \
          '$1==level && $2==shift && ($8==-shift || mode=="symmetric") && ($9==id || (NF<9 && id==level)) {print $4; exit}' "$root/runs.tsv" 2>/dev/null || true)
        if [[ $manifest_status != PASS && -z $error ]]; then
          error="Refinement manifest status: ${manifest_status:-missing}"; status=failed
        fi
      fi
    elif [[ -d "${tasks[0]}" ]]; then
      printf -v task '%s/restart_%02d' "$root" "$index"
      log="$task/SOLVE3D_OUTPUT_RESTART1"
      [[ -d "$task" ]] || error='Slurm restart output directory missing'
    fi
    if (( ! pose_errors )); then
      if [[ -f "$log" ]]; then
        mapfile -t candidates < <(awk '/^[[:space:]]*>>> EXECUTION DIRECTORY:/ {
          sub(/^[[:space:]]*>>> EXECUTION DIRECTORY:[[:space:]]*/, ""); sub(/[[:space:]]+$/, "")
          name=$0; sub(/^.*\//, "", name); if(name ~ /^[0-9]+_solve3D$/) print
        }' "$log" | sort -u)
        if [[ ${#candidates[@]} -eq 1 ]]; then
          directory="${candidates[0]}"
          [[ "$directory" == /* ]] || directory="$task/$directory"
          directory=$(realpath -m -- "$directory")
          [[ "${directory%/*}" == "$task" ]] || error='Restart log points outside this dataset directory'
        else
          error='Restart log has no unique outer solve3D directory'
        fi
        if grep -qE '^ERROR!|ERROR STOP' "$log"; then
          error=$(awk '/^ERROR!/ {print; exit}' "$log")
          error="${error:-Restart log reports ERROR STOP}"; status=failed
        elif ! grep -q 'SIMPLE_SOLVE3D NORMAL STOP' "$log"; then
          error='Restart has no successful solve3D completion marker'
        fi
      elif compgen -G "$task/SOLVE3D_OUTPUT_RESTART*" > /dev/null || [[ -d "${tasks[0]}" ]]; then
        error="${error:-Missing restart log}"
      else
        mapfile -t directories < <(find "$task" -mindepth 1 -maxdepth 1 -type d \
          -regextype posix-extended -regex '.*/[0-9]+_solve3D' | sort -V)
        if [[ ${#directories[@]} -gt 100 ]]; then
          error='More than 100 output directories; restart logs are required to identify the campaign'
        elif [[ ${#directories[@]} -ge $index ]]; then
          directory="${directories[index-1]}"
        fi
      fi
    fi
    if [[ -z "$error" ]]; then
      for name in "${volume_names[@]}"; do
        if [[ -n "$directory" && -f "$directory/$name" ]]; then volume="$directory/$name"; break; fi
      done
      if [[ -z "$volume" ]]; then error='Final volume not found'; fi
    fi
    if (( pose_errors )); then
      printf -v work '%s/pose_error_%02d%s' "$out" "$angle" "${index#"$angle"}"
    else
      printf -v work '%s/restart_%02d' "$out" "$index"
    fi
    if [[ -z "$error" ]]; then
      mkdir -p "$work"
      printf 'Streptavidin %s %s: comparing against ground truth...\n' "$case_label" "$index"
      if metrics=$(streptavidin_compare "$volume" "$truth" "$work"); then
        IFS='|' read -r direct mirrored hand fsc05 fsc0143 crossing05 crossing0143 endpoint <<< "$metrics"
        status=compared; count=$((count+1))
        details="<a href=\"../comparisons/$(basename "$out")/$(basename "$work")/truth_fsc.csv\">FSC curve CSV</a>"
        pixel=$(awk -F '\t' '$1=="comparison_pixel" {print $2; exit}' "$work/comparison_grid.tsv")
        for threshold in 0.5 0.143; do
          if [[ $threshold == 0.5 ]]; then crossing=$crossing05; else crossing=$crossing0143; fi
          case "$crossing" in
            above_threshold_through_endpoint)
              details+="; $(streptavidin_fsc_endpoint_detail "$threshold" "$endpoint" "$pixel")" ;;
            no_downward_crossing_in_sampled_range)
              details+="; FSC $threshold has no measured downward crossing" ;;
            unverified_native_resolution)
              details+="; FSC $threshold native resolution has no matching bracket in the sampled curve" ;;
          esac
        done
      else
        error=$(cat "$work/error.txt"); status=error
      fi
    fi
    if (( pose_errors )); then
      printf '%s\t%s\t%s' "$angle" "$shift_max" "$index" >> "$out/results.tsv"
    else
      printf '%s' "$index" >> "$out/results.tsv"
    fi
    printf '\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$volume" "$status" \
      "$direct" "$mirrored" "$hand" "$fsc05" "$fsc0143" "${error//$'\t'/ }" \
      "$crossing05" "$crossing0143" "$endpoint" >> "$out/results.tsv"
    printf 'Streptavidin %s %s: %s\n' "$case_label" "$index" "$status"
    row_class=""
    if [[ "$status" != compared ]]; then
      row_class=comparison-failed
    elif resolution_above_limit "$fsc05" || resolution_above_limit "$fsc0143"; then
      row_class=comparison-outlier
    fi
    {
      printf '<tr class="%s"><td>%s</td><td>' "$row_class" "$row_label"
      if [[ -n "$volume" ]]; then
        printf '<details class="volume-path"><summary>Final volume — Show path</summary><code>%s</code></details>' \
          "$(printf '%s' "$volume" | html_escape)"
      else
        html_metric_value ""
      fi
      if (( pose_errors )) && [[ -n "$directory" ]]; then
        file_paths=("$directory/initial/recvol_state01.mrc" "$directory/initial/streptav4.simple"
                    "$directory/initial/poses.txt" "$directory/streptav4.simple"
                    "$directory/recvol_state01_iter*.mrc" "$directory/final_poses.txt"
                    "$directory/BENCH/" "$work/*.mrc" "$root/preparation/original_poses.txt" "$directory/LOG" "$directory/reconstruct.log" "$root/RUN_METADATA.tsv")
        printf '<details class="volume-path"><summary>Other useful files — Show paths</summary><p>Optional files retained on the run server; directory paths and filename patterns are shown below.</p><dl>'
        for file_index in "${!file_labels[@]}"; do
          printf '<dt>%s</dt><dd><code>%s</code></dd>' "${file_labels[$file_index]}" \
            "$(printf '%s' "${file_paths[$file_index]}" | html_escape)"
        done
        printf '</dl></details>'
      fi
      printf '</td><td>%s' "$status"
      if [[ "$row_class" == comparison-outlier ]]; then
        printf ' <strong class="comparison-flag">Above limit</strong>'
      fi
      printf '</td>'
      for metrics in "$direct" "$mirrored" "$hand"; do
        printf '<td>%s</td>' "$(html_metric_value "$metrics")"
      done
      for metrics in "$fsc05" "$fsc0143"; do
        metric_class=""
        if resolution_above_limit "$metrics"; then metric_class=comparison-flag; fi
        printf '<td class="%s">%s</td>' "$metric_class" "$(html_metric_value "$metrics")"
      done
      printf '<td>%s%s</td></tr>\n' "$(printf '%s' "$error" | html_escape)" "$details"
    } >> "$out/table.html"
  done
  printf '</tbody></table><p>%s/%s expected %s compared.</p>\n' "$count" "$expected" "$expected_label" >> "$out/table.html"
  printf '%s/%s\n' "$count" "$expected" > "$out/count.txt"
  if (( pose_errors )); then
    mkdir -p "$out/diagnostics"
    printf 'unavailable\n' > "$out/diagnostics/status.txt"
    if bash "$SCRIPT_DIR/.github/scripts/streptavidin_pose_diagnostics.sh" \
      "$root" "$out/diagnostics" "$SCRIPT_DIR/make_report.sh" "$truth" \
      > "$out/diagnostics/diagnostics.log" 2>&1 && [[ -s "$out/diagnostics/fragment.html" ]]; then
      cat "$out/diagnostics/diagnostics.log"
      cat "$out/diagnostics/fragment.html" >> "$out/table.html"
      : # The diagnostics script records complete or partial availability.
    else
      cat "$out/diagnostics/diagnostics.log" >&2
      printf '<p>Recovery metrics unavailable: diagnostic inputs are missing or processing failed. <a href="../comparisons/%s/diagnostics/diagnostics.log">Diagnostic log</a>. The final-map comparison table above remains available.</p>\n' \
        "$(basename "$out" | html_escape)" >> "$out/table.html"
    fi
  fi
}

has_ground_truth_for_root() {
  case "$(basename "$1")" in
    test_simulated_workflow_*|test_single_workflow|test_single_workflow_*)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

html_metric_value() {
  local value="$1"
  local suffix="${2:-}"
  local escaped

  if [[ -n "$value" ]]; then
    escaped=$(printf '%s' "$value" | html_escape)
    printf '<strong>%s%s</strong>' "$escaped" "$suffix"
  else
    printf '<strong class="metric-missing">not found</strong>'
  fi
}

relative_to_root() {
  local path="$1"
  local root="${ROOT%/}"

  case "$path" in
    "$root")
      printf '.\n'
      ;;
    "$root"/*)
      printf '%s\n' "${path#$root/}"
      ;;
    *)
      printf '%s\n' "$path"
      ;;
  esac
}

log_file_for_root() {
  local direct_log="$ROOT/LOG"
  local root_name
  local workflow_log

  if [[ -f "$direct_log" ]]; then
    printf '%s\n' "$direct_log"
    return 0
  fi

  root_name=$(basename "$ROOT")
  case "$root_name" in
    test_simulated_workflow_*)
      workflow_log="$(dirname "$ROOT")/LOG_${root_name#test_simulated_workflow_}"
      ;;
    test_single_workflow)
      workflow_log="$(dirname "$ROOT")/LOG_single"
      ;;
    test_single_workflow_*)
      workflow_log="$(dirname "$ROOT")/LOG_single_${root_name#test_single_workflow_}"
      ;;
  esac

  if [[ -n "${workflow_log:-}" && -f "$workflow_log" ]]; then
    printf '%s\n' "$workflow_log"
    return 0
  fi

  printf '%s\n' "$direct_log"
}

log_lookup_section() {
  local section="$1"
  local base
  local log_file

  log_file=$(log_file_for_root)

  if [[ "$section" == */* && -f "$log_file" ]]; then
    base=${section##*/}
    if grep -q "^[[:space:]]*>>> EXECUTION DIRECTORY:[[:space:]]*$base[[:space:]]*$" "$log_file"; then
      printf '%s\n' "$base"
      return 0
    fi
  fi

  printf '%s\n' "$section"
}

resolve_report_section() {
  local section="$1"
  local match=""
  local tracking_root="$ROOT/4_tseries_track_particles"

  if [[ "$section" != */* && -d "$ROOT/simulated_workflow/$section" ]]; then
    relative_to_root "$ROOT/simulated_workflow/$section"
    return 0
  fi

  # Keep resolving reports produced before the commander was renamed.
  if [[ ! -d "$tracking_root" ]]; then
    tracking_root="$ROOT/4_track_particles"
  fi

  if [[ "$section" != */* && -d "$tracking_root" ]]; then
    while IFS= read -r match; do
      [[ -n "$match" ]] || continue
      relative_to_root "$match"
      return 0
    done < <(find "$tracking_root" -type d -name "$section" | sort)
  fi

  printf '%s\n' "$section"
}

base64_one_line() {
  local file="$1"

  if base64 --help 2>&1 | grep -q -- '-w'; then
    base64 -w 0 "$file"
  else
    base64 -i "$file" | tr -d '\n'
  fi
}

index_volume_preview_for_root() {
  local system_root="$1"
  local candidate
  local relative
  local component
  local component_lc
  local priority
  local rank
  local best=""
  local best_priority=-1
  local best_rank=-1
  local parts=()

  while IFS= read -r candidate; do
    relative=${candidate#"$system_root"/}
    priority=1
    rank=0
    IFS='/' read -r -a parts <<< "$relative"
    for component in "${parts[@]}"; do
      component_lc=$(printf '%s' "$component" | tr '[:upper:]' '[:lower:]')
      if [[ "$component_lc" == *autorefine3d* || "$component_lc" == *refine3d_auto* ]]; then
        priority=3
      elif [[ $priority -lt 3 && "$component_lc" == *solve3d* ]]; then
        priority=2
      fi
      if [[ "$component" =~ ^([0-9]+)_ && $((10#${BASH_REMATCH[1]})) -gt $rank ]]; then
        rank=$((10#${BASH_REMATCH[1]}))
      fi
    done

    if [[ $priority -gt $best_priority || \
          ( $priority -eq $best_priority && $rank -gt $best_rank ) || \
          ( $priority -eq $best_priority && $rank -eq $best_rank && "$candidate" > "$best" ) ]]; then
      best=$candidate
      best_priority=$priority
      best_rank=$rank
    fi
  done < <(find "$system_root" -type f -iname '*ortho*reproj*.jpg' ! -path '*/Trash/*' | sort)

  if [[ -n "$best" ]]; then
    printf '%s\n' "$best"
  fi
}

final_volume_for_root() {
  local system_root="$1"
  local preview
  local preview_dir
  local candidate
  local relative
  local component
  local component_lc
  local priority
  local rank
  local best=""
  local best_priority=-1
  local best_rank=-1
  local parts=()

  preview=$(index_volume_preview_for_root "$system_root" || true)
  if [[ -n "$preview" ]]; then
    preview_dir=${preview%/*}
    if [[ -f "$preview_dir/rec_final_state01.mrc" ]]; then
      printf '%s\n' "$preview_dir/rec_final_state01.mrc"
      return 0
    fi
  fi

  while IFS= read -r candidate; do
    relative=${candidate#"$system_root"/}
    priority=1
    rank=0
    IFS='/' read -r -a parts <<< "$relative"
    for component in "${parts[@]}"; do
      component_lc=$(printf '%s' "$component" | tr '[:upper:]' '[:lower:]')
      if [[ "$component_lc" == *autorefine3d* || "$component_lc" == *refine3d_auto* ]]; then
        priority=3
      elif [[ $priority -lt 3 && "$component_lc" == *solve3d* ]]; then
        priority=2
      fi
      if [[ "$component" =~ ^([0-9]+)_ && $((10#${BASH_REMATCH[1]})) -gt $rank ]]; then
        rank=$((10#${BASH_REMATCH[1]}))
      fi
    done

    if [[ $priority -gt $best_priority || \
          ( $priority -eq $best_priority && $rank -gt $best_rank ) || \
          ( $priority -eq $best_priority && $rank -eq $best_rank && "$candidate" > "$best" ) ]]; then
      best=$candidate
      best_priority=$priority
      best_rank=$rank
    fi
  done < <(find "$system_root" -type f -name 'rec_final_state01.mrc' ! -path '*/Trash/*' | sort)

  [[ -z "$best" ]] || printf '%s\n' "$best"
}

volume_header_metrics() {
  local volume="$1"
  local info_exec=""
  local strict="${2:-0}"
  local info_output

  if [[ -n "${STREPTAVIDIN_EXEC:-}" ]]; then
    info_exec="$STREPTAVIDIN_EXEC"
  elif [[ -n "${REPORT_SIMPLE_EXEC:-}" ]]; then
    info_exec="$REPORT_SIMPLE_EXEC"
  elif [[ -n "${SIMPLE_PATH:-}" && -x "$SIMPLE_PATH/bin/simple_exec" ]]; then
    info_exec="$SIMPLE_PATH/bin/simple_exec"
  elif command -v simple_exec >/dev/null 2>&1; then
    info_exec=$(command -v simple_exec)
  else
    return 1
  fi

  info_output=$(env OMP_NUM_THREADS=1 OMP_THREAD_LIMIT=1 OPENBLAS_NUM_THREADS=1 \
    "$info_exec" prg=info_image fname="$volume" stats=no vis=no mkdir=no nthr=1 2>&1) || return 1
  printf '%s\n' "$info_output" | awk -v strict="$strict" '
    BEGIN { valid=1 }
    /Number of columns, rows, sections:/ {
      value = $0
      sub(/^.*Number of columns, rows, sections:[[:space:]]*/, "", value)
      split(value, dims, /[[:space:]]+/)
      box = dims[1]
      if (strict && (dims[2]!=box || dims[3]!=box)) valid=0
    }
    /Pixel size[[:space:]]*:/ {
      value = $0
      sub(/^.*Pixel size[[:space:]]*:[[:space:]]*/, "", value)
      split(value, fields, /[[:space:]]+/)
      smpd = fields[1]
      if (strict && ((fields[2]!="" && fields[2]!=smpd) || (fields[3]!="" && fields[3]!=smpd))) valid=0
    }
    END {
      if (valid && box + 0 > 0 && smpd + 0 > 0) {
        printf "%s|%s\n", box, smpd
      } else {
        exit 1
      }
    }
  '
}

symmetry_for_root() {
  local system_root="$1"
  local system_name
  local workflow_script
  local symmetry=""

  system_name=$(basename "$system_root")
  workflow_script="$SCRIPT_DIR/$system_name.sh"
  if [[ -f "$workflow_script" ]]; then
    symmetry=$(awk '
      /^[[:space:]]*#/ { next }
      /prg=(solve3D|refine3D_auto|autorefine3D_nano)/ {
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^pgrp=/) {
            value = $i
            sub(/^pgrp=/, "", value)
            gsub(/["'\"']/, "", value)
            pgrp = value
          }
        }
      }
      END {
        if (pgrp != "") print pgrp
      }
    ' "$workflow_script")
  fi

  if [[ -z "$symmetry" ]]; then
    case "$system_name" in
      test_simulated_workflow_6vxx) symmetry="c3" ;;
      test_simulated_workflow_1jxy) symmetry="d2" ;;
      test_single_workflow|test_single_workflow_*) symmetry="c1" ;;
    esac
  fi

  [[ -z "$symmetry" ]] || printf '%s\n' "$symmetry"
}

original_sampling_for_root() {
  local system_root="$1"
  local system_name
  local workflow_script
  local smpd=""

  system_name=$(basename "$system_root")
  workflow_script="$SCRIPT_DIR/$system_name.sh"
  if [[ -f "$workflow_script" ]]; then
    smpd=$(awk '
      /^[[:space:]]*#/ { next }
      /prg=(import_movies|tseries_import)/ {
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^smpd=/) {
            value = $i
            sub(/^smpd=/, "", value)
            import_smpd = value
          }
        }
      }
      END {
        if (import_smpd != "") print import_smpd
      }
    ' "$workflow_script")
  fi

  if [[ -z "$smpd" ]]; then
    case "$system_name" in
      test_simulated_workflow_6vxx|test_simulated_workflow_1jxy)
        smpd="1.3"
        ;;
      test_single_workflow|test_single_workflow_*)
        smpd="0.358"
        ;;
    esac
  fi

  [[ -z "$smpd" ]] || printf '%s\n' "$smpd"
}

input_sampling_label_for_root() {
  case "$(basename "$1")" in
    test_single_workflow|test_single_workflow_*)
      printf '%s\n' 'Particle sampling'
      ;;
    *)
      printf '%s\n' 'Movie import sampling'
      ;;
  esac
}

resolution_threshold_for_root() {
  local system_name

  system_name=$(basename "$1")
  if [[ "$system_name" == "test_single_workflow" || "$system_name" == test_single_workflow_* ]]; then
    printf '%s\n' "$SINGLE_WORKFLOW_RESOLUTION_THRESHOLD_ANGSTROM"
  else
    printf '%s\n' "$FINAL_RESOLUTION_THRESHOLD_ANGSTROM"
  fi
}

max_iter_for_dir() {
  local dir="$1"
  local mode="$2"
  local candidate
  local base
  local iter
  local max=""

  while IFS= read -r candidate; do
    base=$(basename "$candidate")
    if [[ "$base" =~ iter([0-9]+) ]]; then
      iter=$((10#${BASH_REMATCH[1]}))
      if [[ "$mode" == "ranked" && "$base" == *ranked*.jpg ]]; then
        if [[ -z "$max" || $iter -gt $max ]]; then
          max=$iter
        fi
      elif [[ "$mode" == "regular" && "$base" != *ranked*.jpg ]]; then
        if [[ -z "$max" || $iter -gt $max ]]; then
          max=$iter
        fi
      fi
    fi
  done < <(find "$dir" -maxdepth 1 -name "*.jpg" | sort)

  if [[ -n "$max" ]]; then
    printf '%s\n' "$max"
  fi
}

log_program_for_section() {
  local section="$1"
  local log_file

  log_file=$(log_file_for_root)

  [[ -f "$log_file" ]] || return 1
  section=$(log_lookup_section "$section")

  awk -v section="$section" '
    /^[[:space:]]*>>> PROGRAM[[:space:]]*:/ {
      program = $0
      sub(/^[[:space:]]*>>> PROGRAM[[:space:]]*:[[:space:]]*/, "", program)
    }
    /^[[:space:]]*>>> EXECUTION DIRECTORY:/ {
      dir = $0
      sub(/^[[:space:]]*>>> EXECUTION DIRECTORY:[[:space:]]*/, "", dir)
      if (dir == section) {
        print program
        found = 1
        exit
      }
    }
    END {
      if (!found) {
        exit 1
      }
    }
  ' "$log_file"
}

log_block_for_section() {
  local section="$1"
  local log_file

  log_file=$(log_file_for_root)

  [[ -f "$log_file" ]] || return 1
  section=$(log_lookup_section "$section")

  awk -v section="$section" '
    BEGIN {
      section_program = section
      sub(/\/.*/, "", section_program)
      sub(/^[0-9]+_/, "", section_program)
    }

    function reset_block() {
      delete lines
      n = 0
      block_section = ""
      block_program = ""
    }

    function flush_block() {
      if (block_section == section || (block_section == "" && block_program == section_program)) {
        for (i = 1; i <= n; i++) {
          print lines[i]
        }
        found = 1
      }
      reset_block()
    }

    /^[[:space:]]*>>> PROGRAM[[:space:]]*:/ {
      if (n > 0) {
        flush_block()
        if (found) {
          exit
        }
      }
    }

    /^[[:space:]]*>>> EXECUTION DIRECTORY:/ {
      new_section = $0
      sub(/^[[:space:]]*>>> EXECUTION DIRECTORY:[[:space:]]*/, "", new_section)
      if (n > 0 && block_section != "" && new_section != block_section) {
        flush_block()
        if (found) {
          exit
        }
      }
    }

    {
      lines[++n] = $0
      if ($0 ~ /^[[:space:]]*>>> PROGRAM[[:space:]]*:/) {
        block_program = $0
        sub(/^[[:space:]]*>>> PROGRAM[[:space:]]*:[[:space:]]*/, "", block_program)
      }
      if ($0 ~ /^[[:space:]]*>>> EXECUTION DIRECTORY:/) {
        block_section = $0
        sub(/^[[:space:]]*>>> EXECUTION DIRECTORY:[[:space:]]*/, "", block_section)
      }
    }

    END {
      if (!found && n > 0) {
        flush_block()
      }
      if (!found) {
        exit 1
      }
    }
  ' "$log_file"
}

execution_time_for_section() {
  local section="$1"

  log_block_for_section "$section" | awk '
    /Execution[[:space:]]+time:[[:space:]]*[0-9]+([.][0-9]+)?[[:space:]]*seconds/ {
      value = $0
      sub(/^.*Execution[[:space:]]+time:[[:space:]]*/, "", value)
      sub(/[[:space:]]*seconds.*$/, "", value)
      if (value ~ /^[0-9]+([.][0-9]+)?$/) {
        elapsed = value
        found = 1
      }
    }
    END {
      if (found) {
        print elapsed
      } else {
        exit 1
      }
    }
  '
}

format_duration() {
  local seconds="$1"

  awk -v total="$seconds" 'BEGIN {
    hours = int(total / 3600)
    minutes = int((total - (hours * 3600)) / 60)
    secs = total - (hours * 3600) - (minutes * 60)

    if (hours > 0) {
      printf "%dh %02dm %04.1fs", hours, minutes, secs
    } else if (minutes > 0) {
      printf "%dm %04.1fs", minutes, secs
    } else {
      printf "%.1fs", secs
    }
  }'
}

format_timed_step_count() {
  local count="$1"

  if [[ $count -eq 1 ]]; then
    printf '1 timed test step'
  else
    printf '%s timed test steps' "$count"
  fi
}

timing_stats_for_sections() {
  local section
  local seconds
  local count=0
  local total=0

  for section in "$@"; do
    seconds=$(execution_time_for_section "$section" || true)
    [[ -n "$seconds" ]] || continue
    count=$((count + 1))
    total=$(awk -v total="$total" -v seconds="$seconds" 'BEGIN { printf "%.10g", total + seconds }')
  done

  printf '%s|%s\n' "$count" "$total"
}

final_volume_metrics_for_root() {
  local log_file

  log_file=$(log_file_for_root)
  [[ -f "$log_file" ]] || return 1

  awk '
    function reset_parameters() {
      smpd = ""
      box = ""
      pgrp = ""
      nptcls = ""
    }

    function numeric(value) {
      return value ~ /^[-+]?[0-9]+([.][0-9]*)?([EeDd][-+]?[0-9]+)?$/
    }

    function trim(value) {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
      return value
    }

    /^[[:space:]]*>>> PROGRAM[[:space:]]*:/ {
      block++
      program = $0
      sub(/^[[:space:]]*>>> PROGRAM[[:space:]]*:[[:space:]]*/, "", program)
      section = ""
      reset_parameters()
      next
    }

    /^[[:space:]]*>>> EXECUTION DIRECTORY[[:space:]]*:/ {
      section = $0
      sub(/^[[:space:]]*>>> EXECUTION DIRECTORY[[:space:]]*:[[:space:]]*/, "", section)
      next
    }

    /^[[:space:]]*>>>[[:space:]]+[[:alnum:]_]+[[:space:]]+/ {
      key = tolower($2)
      sub(/:$/, "", key)
      if (key == "smpd") smpd = $3
      else if (key == "box") box = $3
      else if (key == "pgrp") pgrp = $3
      else if (key == "nptcls") nptcls = $3
    }

    /(PROJECT VOLUME|CURRENT RUN|INPUT VOLUME) BOX\/SMPD:/ {
      value = $0
      sub(/^.*BOX\/SMPD:[[:space:]]*/, "", value)
      gsub(/[[:space:]]/, "", value)
      split(value, pair, "/")
      if (numeric(pair[1]) && numeric(pair[2])) {
        box = pair[1]
        smpd = pair[2]
      }
    }

    /POINT GROUP:/ {
      value = $0
      sub(/^.*POINT GROUP:[[:space:]]*/, "", value)
      split(value, fields, /[[:space:]]+/)
      if (fields[1] != "") pgrp = fields[1]
    }

    /% PARTICLES SAMPLED THIS ITERATION/ {
      value = $0
      sub(/^.*\(/, "", value)
      sub(/\).*$/, "", value)
      gsub(/[[:space:]]/, "", value)
      split(value, pair, "/")
      if (numeric(pair[2]) && pair[2] + 0 > 0) nptcls = pair[2]
    }

    # Preserve truth FSC when later continuation/polishing reports half-map FSC.
    /RESOLUTION @ FSC=0[.]143[[:space:]]+AVG\/SDEV\/MIN\/MAX:?[[:space:]]/ {
      if (truth_found) next
      values = $0
      sub(/^.*AVG\/SDEV\/MIN\/MAX:?[[:space:]]*/, "", values)
      count = split(values, field, /[[:space:]]+/)
      if (count >= 1 && numeric(field[1])) {
        pending_fsc0143 = field[1]
      }
      next
    }

    /RESOLUTION @ FSC=0[.]5[[:space:]]+AVG\/SDEV\/MIN\/MAX:?[[:space:]]/ {
      if (truth_found) next
      values = $0
      sub(/^.*AVG\/SDEV\/MIN\/MAX:?[[:space:]]*/, "", values)
      count = split(values, field, /[[:space:]]+/)
      if (count >= 1 && numeric(field[1])) {
        final_avg = field[1]
        final_fsc0143 = pending_fsc0143
        pending_fsc0143 = ""
        final_program = program
        final_section = section
        final_smpd = smpd
        final_box = box
        final_pgrp = pgrp
        final_nptcls = nptcls
        metric_block = block
        found = 1
      }
      next
    }

    /RESOLUTION AT FSC=0[.]500 DETERMINED TO:/ {
      if (truth_found) next
      value = $0
      sub(/^.*DETERMINED TO:[[:space:]]*/, "", value)
      split(value, field, /[[:space:]]+/)
      if (numeric(field[1])) {
        final_avg = field[1]
        final_fsc0143 = ""
        final_program = program
        final_section = section
        final_smpd = smpd
        final_box = box
        final_pgrp = pgrp
        final_nptcls = nptcls
        metric_block = block
        awaiting_direct_fsc0143 = 1
        found = 1
      }
      next
    }

    /RESOLUTION AT FSC=0[.]143 DETERMINED TO:/ {
      if (truth_found) next
      value = $0
      sub(/^.*DETERMINED TO:[[:space:]]*/, "", value)
      split(value, field, /[[:space:]]+/)
      if (awaiting_direct_fsc0143 && block == metric_block && numeric(field[1])) {
        final_fsc0143 = field[1]
        awaiting_direct_fsc0143 = 0
      }
      next
    }

    /workflow_reconstruction docking correlation: direct=/ {
      value = $0
      sub(/^.*direct=[[:space:]]*/, "", value)
      split(value, pair, /,[[:space:]]*mirrored=[[:space:]]*/)
      dock_direct = pair[1]
      dock_mirrored = pair[2]
      if (numeric(dock_direct) && numeric(dock_mirrored)) {
        if (dock_direct >= dock_mirrored) {
          dock_selected = dock_direct
          dock_hand = "direct"
        } else {
          dock_selected = dock_mirrored
          dock_hand = "mirrored"
        }
      }
      next
    }

    /Selected docking correlation:/ && /; band/ {
      value = $0
      sub(/^.*correlation:[[:space:]]*/, "", value)
      split(value, fields, /;[[:space:]]*band[[:space:]]*/)
      if (numeric(fields[1])) dock_selected = fields[1]
      split(fields[2], band, /-/)
      dock_hp = trim(band[1])
      dock_lp = trim(band[2])
      sub(/[[:space:]]+A.*$/, "", dock_lp)
      next
    }

    /Registered whole-volume Pearson correlation:/ {
      value = $0
      sub(/^.*correlation:[[:space:]]*/, "", value)
      split(value, fields, /;[[:space:]]*minimum[[:space:]]*/)
      if (numeric(fields[1])) final_corr = fields[1]
      if (numeric(fields[2])) final_corr_min = fields[2]
      corr_basis = "whole volume"
      next
    }

    /Registered soft-masked band correlation to/ {
      value = $0
      sub(/^.*correlation to[[:space:]]*/, "", value)
      split(value, lp_fields, /[[:space:]]+A:[[:space:]]*/)
      split(lp_fields[2], fields, /;[[:space:]]*minimum[[:space:]]*/)
      if (numeric(fields[1])) final_corr = fields[1]
      if (numeric(fields[2])) final_corr_min = fields[2]
      corr_basis = "soft mask; low-pass " lp_fields[1] " A"
      next
    }

    /Masked truth FSC: 0[.]500 at/ && /0[.]143 at/ {
      value = $0
      sub(/^.*0[.]500 at[[:space:]]*/, "", value)
      split(value, fsc_fields, /[[:space:]]+A;[[:space:]]*0[.]143 at[[:space:]]*/)
      split(fsc_fields[2], fsc0143_fields, /[[:space:]]+A;/)
      final_avg = fsc_fields[1]
      final_fsc0143 = fsc0143_fields[1]
      if (numeric(final_avg) && numeric(final_fsc0143)) {
        final_section = "final-volume validation"
        final_smpd = smpd
        final_box = box
        final_pgrp = pgrp
        final_nptcls = nptcls
        metric_block = block
        found = 1
        truth_found = 1
      }
      next
    }

    /NORMAL STOP/ {
      normal_stop[block] = 1
    }

    /ERROR STOP/ {
      error_stop[block] = 1
      error_seen = 1
    }

    END {
      if (!found) exit 1
      normal = normal_stop[metric_block] && !error_stop[metric_block] && (!truth_found || !error_seen) ? 1 : 0
      printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%d\n", \
        final_avg, final_fsc0143, final_program, final_section, final_smpd, \
        final_box, final_pgrp, final_nptcls, \
        final_corr, final_corr_min, corr_basis, dock_direct, dock_mirrored, \
        dock_selected, dock_hand, dock_hp, dock_lp, normal
    }
  ' "$log_file"
}

append_timing_summary() {
  local section
  local section_label
  local program
  local program_label
  local seconds
  local formatted
  local stats
  local count
  local total

  stats=$(timing_stats_for_sections "$@")
  count=${stats%%|*}
  total=${stats#*|}
  [[ $count -gt 0 ]] || return 0

  {
    printf '<section class="timing-summary">\n'
    printf '<div class="timing-heading"><h2>Execution times</h2><div class="timing-total"><strong>%s</strong><span>Total across %s</span></div></div>\n' \
      "$(format_duration "$total")" "$(format_timed_step_count "$count")"
    printf '<div class="timing-table-wrap"><table class="timing-table">\n'
    printf '<thead><tr><th scope="col">Test step</th><th scope="col">Program</th><th scope="col">Duration</th></tr></thead><tbody>\n'
  } >> "$OUTPUT"

  for section in "$@"; do
    seconds=$(execution_time_for_section "$section" || true)
    [[ -n "$seconds" ]] || continue

    program=$(log_program_for_section "$section" || true)
    if [[ -z "$program" ]]; then
      program="${section%%/*}"
      program="${program#*_}"
    fi
    section_label=$(printf '%s' "$section" | html_escape)
    program_label=$(printf '%s' "$program" | html_escape)
    formatted=$(format_duration "$seconds")
    printf '<tr><td>%s</td><td>%s</td><td><strong>%s</strong><span class="raw-seconds">%s seconds</span></td></tr>\n' \
      "$section_label" "$program_label" "$formatted" "$seconds" >> "$OUTPUT"
  done

  {
    printf '</tbody></table></div>\n'
    printf '<p class="timing-note">Total is the sum of execution times recorded by SIMPLE in this test LOG.</p>\n'
    printf '</section>\n'
  } >> "$OUTPUT"
}

log_summary_for_section() {
  local section="$1"
  local program="$2"

  case "$program" in
    import_movies)
      log_block_for_section "$section" | awk '
        /IMPORTED/ || /TOTAL NUMBER/ || /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/
      '
      ;;
    motion_correct)
      log_block_for_section "$section" | awk '
        /100\.[[:space:]]*percent of .* processed/ {
          seen_100 = 1
          delete after_lines
          after_n = 0
          next
        }

        seen_100 {
          after_lines[++after_n] = $0
        }

        /QSYS/ || /qsys/ || /job partitions/ || /dispatch slots/ || /max concurrent jobs/ ||
        /threads per job/ || /effective thread-slot demand/ || /OpenMP detected processors/ ||
        /WARNING/ || /suggested ncunits/ || /PROCESSING MOVIE/ ||
        /AVERAGE PATCH & FRAMES CORRELATION/ || /percent of the movies processed/ ||
        /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
          fallback_lines[++fallback_n] = $0
        }

        END {
          if (seen_100) {
            print "Lines after final 100. percent processed marker:"
            start = after_n > 40 ? after_n - 39 : 1
            for (i = start; i <= after_n; i++) {
              print after_lines[i]
            }
          } else {
            print "100. percent marker not found; recent motion-correction diagnostics:"
            start = fallback_n > 40 ? fallback_n - 39 : 1
            for (i = start; i <= fallback_n; i++) {
              print fallback_lines[i]
            }
          }
        }
      '
      ;;
    ctf_estimate)
      log_block_for_section "$section" | awk '
        /100\.[[:space:]]*percent of .* processed/ {
          seen_100 = 1
          delete after_lines
          after_n = 0
          next
        }

        seen_100 {
          after_lines[++after_n] = $0
        }

        /CTF/ || /percent of .* processed/ || /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
          fallback_lines[++fallback_n] = $0
        }

        END {
          if (seen_100) {
            print "Lines after final 100. percent processed marker:"
            start = after_n > 40 ? after_n - 39 : 1
            for (i = start; i <= after_n; i++) {
              print after_lines[i]
            }
          } else {
            print "100. percent marker not found; recent CTF diagnostics:"
            start = fallback_n > 40 ? fallback_n - 39 : 1
            for (i = start; i <= fallback_n; i++) {
              print fallback_lines[i]
            }
          }
        }
      '
      ;;
    mini_stream|selection)
      {
        printf 'Final class ranking and status:\n'
        log_block_for_section "$section" | awk '
          /CLASS:[[:space:]]+/ && /RANK:[[:space:]]+/ {
            if ($0 ~ /RANK:[[:space:]]+1[[:space:]]/) {
              delete class_lines
              class_n = 0
            }
            class_lines[++class_n] = $0
          }
          /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
            status_lines[++status_n] = $0
          }
          END {
            for (i = 1; i <= class_n; i++) {
              print class_lines[i]
            }
            print ""
            status_start = status_n > 10 ? status_n - 9 : 1
            for (i = status_start; i <= status_n; i++) {
              print status_lines[i]
            }
          }
        '
      }
      ;;
    pick)
      log_block_for_section "$section" | awk '
        /100\.[[:space:]]*percent of the micrographs processed/ {
          seen_100 = 1
          delete after_lines
          after_n = 0
          next
        }

        seen_100 {
          after_lines[++after_n] = $0
        }

        /PICK/ || /percent of the micrographs processed/ || /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
          fallback_lines[++fallback_n] = $0
        }

        END {
          if (seen_100) {
            print "Lines after the last 100. percent of the micrographs processed:"
            for (i = 1; i <= after_n; i++) {
              print after_lines[i]
            }
          } else {
            print "100. percent micrographs marker not found; recent pick diagnostics:"
            start = fallback_n > 40 ? fallback_n - 39 : 1
            for (i = start; i <= fallback_n; i++) {
              print fallback_lines[i]
            }
          }
        }
      '
      ;;
    extract)
      log_block_for_section "$section" | awk '
        /100\.[[:space:]]*percent of the micrographs processed/ {
          seen_100 = 1
          delete after_lines
          after_n = 0
          next
        }

        seen_100 {
          after_lines[++after_n] = $0
        }

        /EXTRACT/ || /percent of the micrographs processed/ || /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
          fallback_lines[++fallback_n] = $0
        }

        END {
          if (seen_100) {
            print "Lines after the last 100. percent of the micrographs processed:"
            for (i = 1; i <= after_n; i++) {
              print after_lines[i]
            }
          } else {
            print "100. percent micrographs marker not found; recent extract diagnostics:"
            start = fallback_n > 40 ? fallback_n - 39 : 1
            for (i = start; i <= fallback_n; i++) {
              print fallback_lines[i]
            }
          }
        }
      '
      ;;
    solve2D)
      {
        printf 'Final class ranking and status:\n'
        log_block_for_section "$section" | awk '
          /CLASS:[[:space:]]+/ && /RANK:[[:space:]]+/ {
            if ($0 ~ /RANK:[[:space:]]+1[[:space:]]/) {
              delete class_lines
              class_n = 0
            }
            class_lines[++class_n] = $0
          }
          END {
            for (i = 1; i <= class_n; i++) {
              print class_lines[i]
            }
          }
        '
        printf '\nStatus:\n'
        log_block_for_section "$section" | awk '
          /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
            lines[++n] = $0
          }
          END {
            start = n > 12 ? n - 11 : 1
            for (i = start; i <= n; i++) {
              print lines[i]
            }
          }
        '
      }
      ;;
    solve3D)
      {
        printf 'Recent FSC resolution estimates:\n'
        log_block_for_section "$section" | awk '
          /RESOLUTION @ FSC=0.143|RESOLUTION @ FSC=0.5/ {
            criterion = $0 ~ /FSC=0.143/ ? "0.143" : "0.5"
            value = $0
            sub(/^.*AVG\/SDEV\/MIN\/MAX:?[[:space:]]*/, "", value)
            split(value, fields, /[[:space:]]+/)
            if (fields[1] != "") {
              lines[++n] = "FSC=" criterion " resolution: " fields[1] " A"
            }
          }
          END {
            start = n > 20 ? n - 19 : 1
            for (i = start; i <= n; i++) {
              print lines[i]
            }
          }
        '
        printf '\nStatus:\n'
        log_block_for_section "$section" | awk '
          /NORMAL STOP/ || /SIMPLE Git Commit/ || /Execution time/ {
            lines[++n] = $0
          }
          END {
            start = n > 16 ? n - 15 : 1
            for (i = start; i <= n; i++) {
              print lines[i]
            }
          }
        '
      }
      ;;
    *)
      log_block_for_section "$section" | awk '
        {
          lines[++n] = $0
        }
        END {
          start = n > 40 ? n - 39 : 1
          for (i = start; i <= n; i++) {
            print lines[i]
          }
        }
      '
      ;;
  esac
}

append_log_tail() {
  local section="$1"
  local program=""
  local section_program=""
  local log_summary=""

  program=$(log_program_for_section "$section" || true)
  section_program="${section%%/*}"
  section_program="${section_program#*_}"
  if [[ -z "$program" || "$program" != "$section_program" ]]; then
    program="$section_program"
  fi
  log_summary=$(log_summary_for_section "$section" "$program" || true)

  [[ -n "$log_summary" ]] || return 0

  {
    printf '<section class="log-tail">\n'
    if [[ -n "$program" ]]; then
      printf '<h3>LOG summary: PROGRAM %s</h3>\n' "$(printf '%s' "$program" | html_escape)"
    else
      printf '<h3>LOG summary</h3>\n'
    fi
    printf '<pre>'
    printf '%s\n' "$log_summary" | html_escape
    printf '</pre>\n'
    printf '</section>\n'
  } >> "$OUTPUT"
}

is_movie_image_section() {
  local section="$1"
  local section_program

  section_program="${section%%/*}"
  section_program="${section_program#*_}"

  [[ "$section_program" == "motion_correct" || "$section_program" == *_motion_correct || "$section_program" == "movies" || "$section" == *movie* || "$section" == *movies* ]]
}

selected_jpgs_for_root() {
  local jpg
  local dir
  local base
  local iter
  local ranked_max
  local regular_max
  local keep
  local section
  local candidate_section
  local top_section
  local rank
  local all_jpgs=()
  local jpgs=()
  local selected_jpgs=()
  local movie_sections=()
  local movie_section_jpgs=()
  local sampled_jpgs=()

  while IFS= read -r jpg; do
    all_jpgs+=("$jpg")
  done < <(find "$ROOT" -name "*.jpg" | sort)

  if [[ ${#all_jpgs[@]} -eq 0 ]]; then
    return 0
  fi

  for jpg in "${all_jpgs[@]}"; do
    dir=${jpg%/*}
    base=${jpg##*/}
    keep=1

    if [[ -f "$dir/shaped_ranked_cavgs.jpg" && "$base" == cavgs_iter*.jpg ]]; then
      keep=0
    fi

    if [[ "$base" =~ iter([0-9]+) ]]; then
      iter=$((10#${BASH_REMATCH[1]}))
      ranked_max=$(max_iter_for_dir "$dir" ranked)
      regular_max=$(max_iter_for_dir "$dir" regular)
      if [[ -n "$ranked_max" ]]; then
        if [[ "$base" != *ranked*.jpg || $iter -ne $ranked_max ]]; then
          keep=0
        fi
      else
        if [[ "$base" == *ranked*.jpg || -z "$regular_max" || $iter -ne $regular_max ]]; then
          keep=0
        fi
      fi
    fi

    if [[ $keep -eq 1 ]]; then
      jpgs+=("$jpg")
    fi
  done

  if [[ ${#jpgs[@]} -eq 0 ]]; then
    return 0
  fi

  for jpg in "${jpgs[@]}"; do
    dir=${jpg%/*}
    section=${dir#"$ROOT"/}
    if is_movie_image_section "$section"; then
      if [[ ${#movie_sections[@]} -eq 0 ]]; then
        movie_sections+=("$section")
      else
        keep=1
        for candidate_section in "${movie_sections[@]}"; do
          if [[ "$candidate_section" == "$section" ]]; then
            keep=0
            break
          fi
        done
        if [[ $keep -eq 1 ]]; then
          movie_sections+=("$section")
        fi
      fi
    else
      selected_jpgs+=("$jpg")
    fi
  done

  if [[ ${#movie_sections[@]} -gt 0 ]]; then
    for section in "${movie_sections[@]}"; do
      movie_section_jpgs=()
      for jpg in "${jpgs[@]}"; do
        dir=${jpg%/*}
        if [[ "${dir#"$ROOT"/}" == "$section" ]]; then
          movie_section_jpgs+=("$jpg")
        fi
      done

      if [[ ${#movie_section_jpgs[@]} -gt $MOVIE_IMAGE_SAMPLE_THRESHOLD ]]; then
        sampled_jpgs=()
        while IFS= read -r jpg; do
          sampled_jpgs+=("$jpg")
        done < <(printf '%s\n' "${movie_section_jpgs[@]}" | sample_images)
        if [[ ${#sampled_jpgs[@]} -gt 0 ]]; then
          selected_jpgs+=("${sampled_jpgs[@]}")
        fi
      else
        selected_jpgs+=("${movie_section_jpgs[@]}")
      fi
    done

    jpgs=("${selected_jpgs[@]}")
  fi

  {
    for jpg in "${jpgs[@]}"; do
      dir=${jpg%/*}
      section=${dir#"$ROOT"/}
      top_section="${section%%/*}"
      rank=0
      if [[ "$top_section" =~ ^([0-9]+) ]]; then
        rank="${BASH_REMATCH[1]}"
      fi
      printf '%09d|%s|%s\n' "$rank" "$section" "$jpg"
    done
  } | sort -t'|' -k1,1nr -k2,2 -k3,3 | awk -F'|' '{print $3}'
}

log_sections_for_root() {
  local log_file

  log_file=$(log_file_for_root)

  [[ -f "$log_file" ]] || return 0

  awk '
    /^[[:space:]]*>>> EXECUTION DIRECTORY:/ {
      section = $0
      sub(/^[[:space:]]*>>> EXECUTION DIRECTORY:[[:space:]]*/, "", section)
      if (section != "" && !seen[section]++) {
        print section
      }
    }
  ' "$log_file"
}

filesystem_sections_for_root() {
  local dir
  local name

  while IFS= read -r dir; do
    name=$(basename "$dir")
    if [[ "$name" =~ ^[0-9]+_ ]]; then
      printf '%s\n' "$name"
    fi
  done < <(find "$ROOT" -mindepth 1 -maxdepth 1 -type d | sort)
}

sort_sections() {
  awk '
    function numeric_sort_key(section, parts, n, i, base, rank, rank_count, key, max_levels) {
      max_levels = 8
      n = split(section, parts, "/")
      rank_count = 0
      key = ""

      for (i = 1; i <= n && rank_count < max_levels; i++) {
        base = parts[i]
        if (match(base, /^[0-9]+_/)) {
          rank = substr(base, RSTART, RLENGTH - 1) + 0
          key = key sprintf("%09d", 999999999 - rank)
          rank_count++
        }
      }

      for (i = rank_count + 1; i <= max_levels; i++) {
        key = key "999999999"
      }

      return key
    }

    !seen[$0]++ {
      section = $0
      printf "%s|%s\n", numeric_sort_key(section), section
    }
  ' | sort -t'|' -k1,1 -k2,2 | awk -F'|' '{print $2}'
}

should_sample_movie_images() {
  local section="$1"
  local image_count="$2"

  [[ $image_count -gt $MOVIE_IMAGE_SAMPLE_THRESHOLD ]] || return 1
  is_movie_image_section "$section"
}

sample_images() {
  awk 'BEGIN { srand() } { printf "%.12f\t%s\n", rand(), $0 }' |
    sort -n |
    head -n "$MOVIE_IMAGE_SAMPLE_LIMIT" |
    cut -f2-
}

append_system_report() {
  local system_root="$1"
  local system_name
  local system_label
  local jpg
  local dir
  local section
  local b64
  local fname
  local fname_lc
  local safe_fname
  local card_class
  local jpgs=()
  local sections=()
  local sorted_sections=()
  local section_images=()
  local sampled_images=()
  local has_images
  local original_image_count
  local sampled_movie_images
  local section_seconds
  local candidate
  local existing

  ROOT="$system_root"
  system_name=$(basename "$ROOT")
  system_label=$(display_name_for_root "$ROOT")

  if is_streptavidin_root "$system_root"; then
    printf '<section class="system-report"><h1>Streptavidin ground-truth comparisons</h1>\n' >> "$OUTPUT"
    cat "$(streptavidin_comparison_dir "$system_root")/table.html" >> "$OUTPUT"
    printf '</section>\n' >> "$OUTPUT"
    return 0
  fi

  while IFS= read -r jpg; do
    jpgs+=("$jpg")
  done < <(selected_jpgs_for_root)

  add_section_once() {
    local candidate_section="$1"
    local existing_section

    candidate_section=$(resolve_report_section "$candidate_section")

    if [[ ${#sections[@]} -gt 0 ]]; then
      for existing_section in "${sections[@]}"; do
        if [[ "$existing_section" == "$candidate_section" ]]; then
          return 0
        fi
      done
    fi

    sections+=("$candidate_section")
  }

  if [[ ${#jpgs[@]} -gt 0 ]]; then
    for jpg in "${jpgs[@]}"; do
      dir=${jpg%/*}
      add_section_once "${dir#"$ROOT"/}"
    done
  fi

  while IFS= read -r candidate; do
    add_section_once "$candidate"
  done < <(filesystem_sections_for_root)

  while IFS= read -r candidate; do
    add_section_once "$candidate"
  done < <(log_sections_for_root)

  if [[ ${#sections[@]} -eq 0 ]]; then
    # One dataset without output must not cost the others their report
    echo "No reportable .jpg files or LOG sections found under $ROOT" >&2
    printf '<section class="system-report"><h1>SIMPLE Test Report - %s</h1><p>This dataset wrote nothing.</p></section>\n' \
      "$(printf '%s' "$system_label" | html_escape)" >> "$OUTPUT"
    return 0
  fi

  while IFS= read -r candidate; do
    sorted_sections+=("$candidate")
  done < <(printf '%s\n' "${sections[@]}" | sort_sections)

  {
    printf '<section class="system-report">\n'
    printf '<h1>SIMPLE Test Report - %s</h1>\n' "$(printf '%s' "$system_label" | html_escape)"
    printf '<p>SIMPLE test run</p>\n'
  } >> "$OUTPUT"

  if is_snr005_root "$system_root"; then
    cat "$(snr005_comparison_dir)/table.html" >> "$OUTPUT"
    printf '<section class="snr005-run-details"><h2>Nightly run details</h2>\n' >> "$OUTPUT"
  fi

  append_timing_summary "${sorted_sections[@]}"

  for section in "${sorted_sections[@]}"; do
    section_images=()
    if [[ ${#jpgs[@]} -gt 0 ]]; then
      for jpg in "${jpgs[@]}"; do
        dir=${jpg%/*}
        if [[ "${dir#"$ROOT"/}" == "$section" ]]; then
          section_images+=("$jpg")
        fi
      done
    fi

    original_image_count=${#section_images[@]}
    sampled_movie_images=0
    if should_sample_movie_images "$section" "$original_image_count"; then
      sampled_images=()
      while IFS= read -r jpg; do
        sampled_images+=("$jpg")
      done < <(printf '%s\n' "${section_images[@]}" | sample_images)
      section_images=("${sampled_images[@]}")
      sampled_movie_images=1
    fi

    printf '<h2 class="section-heading"><span>%s</span>' "$(printf '%s' "$section" | html_escape)" >> "$OUTPUT"
    if section_seconds=$(execution_time_for_section "$section" || true); [[ -n "$section_seconds" ]]; then
      printf '<span class="duration-badge">%s</span>' "$(format_duration "$section_seconds")" >> "$OUTPUT"
    fi
    printf '</h2>\n' >> "$OUTPUT"

    if [[ $sampled_movie_images -eq 1 ]]; then
      printf '<p class="image-note">Showing %s random movie JPEGs out of %s.</p>\n' \
        "$MOVIE_IMAGE_SAMPLE_LIMIT" "$original_image_count" >> "$OUTPUT"
    fi

    has_images=0
    if [[ ${#section_images[@]} -gt 0 ]]; then
      has_images=1
      printf '<div class="grid">\n' >> "$OUTPUT"
    fi

    if [[ ${#section_images[@]} -gt 0 ]]; then
      for jpg in "${section_images[@]}"; do
        b64=$(base64_one_line "$jpg")
        fname=${jpg##*/}
        safe_fname=$(printf '%s' "$fname" | html_escape)

        card_class="card"
        fname_lc=$(printf '%s' "$fname" | tr '[:upper:]' '[:lower:]')
        if [[ "$fname" == *cavgs*.jpg ]]; then
          card_class="card cavgs"
        fi
        if [[ "$fname_lc" == *reproj*.jpg ]]; then
          card_class="card reproj-fullscreen"
        fi

        cat >> "$OUTPUT" <<HTML_CARD
  <div class="${card_class}">
    <img src="data:image/jpeg;base64,${b64}" alt="${safe_fname}">
    <span>${safe_fname}</span>
  </div>
HTML_CARD
      done
    fi

    if [[ $has_images -eq 1 ]]; then
      printf '</div>\n' >> "$OUTPUT"
    fi

    append_log_tail "$section"
  done

  if is_snr005_root "$system_root"; then
    printf '</section>\n' >> "$OUTPUT"
  fi
  printf '</section>\n' >> "$OUTPUT"
}

write_report_html() {
  cat > "$OUTPUT" <<'HTML_HEAD'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>SIMPLE Test Report</title>
  <style>
    body { font-family: sans-serif; background: #f4f4f4; margin: 0; padding: 8px; }
    h1   { color: #333; }
    h2   { color: #555; border-bottom: 1px solid #ccc; padding-bottom: 4px; margin-top: 32px; }
    .section-heading {
      align-items: baseline;
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
      justify-content: space-between;
    }
    .duration-badge {
      background: #d1fae5;
      border: 1px solid #a7f3d0;
      border-radius: 999px;
      color: #065f46;
      font-size: 13px;
      font-weight: 700;
      padding: 3px 9px;
      white-space: nowrap;
    }
    .timing-summary {
      background: #fff;
      border: 1px solid #d1d5db;
      border-radius: 8px;
      margin: 24px 0 32px;
      padding: 16px;
    }
    .timing-heading {
      align-items: center;
      display: flex;
      gap: 16px;
      justify-content: space-between;
    }
    .timing-heading h2 {
      border: 0;
      margin: 0;
      padding: 0;
    }
    .timing-total {
      text-align: right;
    }
    .timing-total strong {
      color: #065f46;
      display: block;
      font-size: 1.35rem;
    }
    .timing-total span,
    .timing-note,
    .raw-seconds {
      color: #6b7280;
      font-size: 12px;
    }
    .timing-table-wrap {
      margin-top: 14px;
      overflow-x: auto;
    }
    .timing-table {
      border-collapse: collapse;
      width: 100%;
    }
    .timing-table th,
    .timing-table td {
      border-top: 1px solid #e5e7eb;
      padding: 8px;
      text-align: left;
      vertical-align: top;
    }
    .timing-table th {
      color: #4b5563;
      font-size: 12px;
      text-transform: uppercase;
    }
    .timing-table td:last-child,
    .timing-table th:last-child {
      text-align: right;
      white-space: nowrap;
    }
    .raw-seconds {
      display: block;
    }
    .timing-note {
      margin: 10px 0 0;
    }
    .image-note { color: #555; font-size: 13px; margin: 8px 0 0; }
    .system-report {
      margin-bottom: 48px;
    }
    .grid {
      display: flex;
      flex-wrap: wrap;
      gap: 10px;
      margin-top: 12px;
    }
    .card {
      background: #fff;
      border: 1px solid #ddd;
      border-radius: 6px;
      padding: 6px;
      text-align: center;
      max-width: 240px;
      box-sizing: border-box;
    }
    .card img  { width: 200px; height: 200px; object-fit: contain; display: block; }
    .card.cavgs {
      width: 100%;
      max-width: 100%;
      flex: 0 0 100%;
      padding: 0;
      border: none;
      background: transparent;
      margin: 0;
    }
    .card.cavgs img {
      width: 100vw;
      max-width: 100vw;
      height: auto;
      max-height: 95vh;
      margin-left: calc(-8px);
    }
    .card.reproj-fullscreen {
      width: 100%;
      max-width: 100%;
      flex: 0 0 100%;
      padding: 0;
      border: none;
      background: #000;
      margin: 0;
      position: relative;
    }
    .card.reproj-fullscreen img {
      width: 100vw;
      max-width: 100vw;
      height: 100vh;
      max-height: 100vh;
      object-fit: contain;
      display: block;
      margin-left: calc(-8px);
      background: #000;
    }
    .card.reproj-fullscreen span {
      position: absolute;
      left: 8px;
      bottom: 8px;
      max-width: calc(100% - 16px);
      background: rgba(0, 0, 0, 0.65);
      color: #f9fafb;
      border-radius: 4px;
      padding: 4px 6px;
    }
    table { border-collapse: collapse; width: 100%; font-size: 13px; }
    th, td { border: 1px solid #ddd; padding: 6px; text-align: left; overflow-wrap: anywhere; }
    .comparison-outlier, .comparison-failed { background: #fff1f2; }
    .comparison-flag, .comparison-failed td:nth-child(3) { color: #b91c1c; font-weight: 700; }
    .volume-path summary { cursor: pointer; color: #2563eb; white-space: nowrap; }
    .volume-path[open] code { display: block; max-width: 32rem; margin-top: 6px; overflow-wrap: anywhere; }
    .card span { font-size: 12px; color: #666; word-break: break-all; }
    .log-tail {
      background: #111827;
      color: #e5e7eb;
      border-radius: 6px;
      margin-top: 14px;
      padding: 10px 12px;
    }
    .log-tail h3 {
      color: #f9fafb;
      font-size: 14px;
      margin: 0 0 8px;
    }
    .log-tail pre {
      font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace;
      font-size: 12px;
      line-height: 1.35;
      margin: 0;
      overflow-x: auto;
      white-space: pre-wrap;
    }
  </style>
</head>
<body>
HTML_HEAD

  for system_root in "${SYSTEM_ROOTS[@]}"; do
    append_system_report "$system_root"
  done

  cat >> "$OUTPUT" <<'HTML_FOOT'
</body>
</html>
HTML_FOOT

  echo "Report written to: $OUTPUT"
}

# Machine-readable snapshot for comparisons between report generations.
# '-' keeps missing values explicit when shell readers split TSV fields.
fsc_snapshot_header() {
  printf 'dataset\tfsc05\tfsc0143\tstatus\tgenerated_at\tsimple_commit\n'
}

valid_fsc_snapshot() {
  [[ -s "$1" ]] && awk -F '\t' '
    NR==1 { if($0!="dataset\tfsc05\tfsc0143\tstatus\tgenerated_at\tsimple_commit") exit 1; next }
    {
      if(NF!=6 || $1!~/^[A-Za-z0-9_.-]+$/ || seen[$1]++) bad=1
      for(i=2;i<=3;i++) if($i!="-" && ($i!~/^[+]?[0-9]+([.][0-9]*)?([Ee][-+]?[0-9]+)?$/ || $i<=0)) bad=1
      if($4!~/^(PASS|FAIL|NOT EVALUATED|UNKNOWN)$/) bad=1
    }
    END { if(NR<1 || bad)exit 1 }
  ' "$1"
}

# Bootstrap from the index format published before snapshots were available.
fsc_snapshot_from_index() {
  fsc_snapshot_header
  awk '
    BEGIN { RS="</li>"; OFS="\t"; timestamp="unavailable"; commit="unavailable" }
    function metric(row, criterion, value) {
      value=row
      if(!match(value,"FSC=" criterion " resolution:[^<]*<strong[^>]*>[^<]+"))return "-"
      value=substr(value,RSTART,RLENGTH); sub(/^.*>/,"",value); sub(/[[:space:]].*$/,"",value)
      return (value~/^[+]?[0-9]+([.][0-9]*)?([Ee][-+]?[0-9]+)?$/ && value>0) ? value : "-"
    }
    {
      if(match($0,/Generated [0-9-]+ [0-9:]+ UTC/)) {
        timestamp=substr($0,RSTART,RLENGTH); sub(/^Generated /,"",timestamp)
      }
      if(match($0,/SIMPLE commit <code>[a-f0-9]+/)) {
        commit=substr($0,RSTART,RLENGTH); sub(/^.*>/,"",commit)
      }
      if($0!~/<li class="report-row">/)next
      row=$0; sub(/^.*<li class="report-row">/,"",row)
      if(!match(row,/href="reports\/report_[A-Za-z0-9_.-]+[.]html"/))next
      dataset=substr(row,RSTART,RLENGTH); sub(/^href="reports\/report_/,"",dataset); sub(/[.]html"$/,"",dataset)
      a=metric(row,"0[.]5"); b=metric(row,"0[.]143")
      if(a=="-" && b=="-")next
      status="UNKNOWN"
      if(row~/>PASS<\//)status="PASS"
      else if(row~/>FAIL<\//)status="FAIL"
      else if(row~/>NOT EVALUATED<\//)status="NOT EVALUATED"
      if(!seen[dataset]++)print dataset,a,b,status,timestamp,commit
    }
  ' "$1"
}

prepare_previous_fsc_snapshot() {
  local output_dir="$1" target="$1/fsc_previous.tsv" scratch url="${REPORT_PREVIOUS_FSC_URL:-}" source=""
  scratch=$(mktemp "$output_dir/.previous-fsc.XXXXXXXX")
  if [[ -n ${REPORT_PREVIOUS_FSC_FILE:-} ]]; then
    if ! valid_fsc_snapshot "$REPORT_PREVIOUS_FSC_FILE"; then
      rm -f "$scratch"
      echo "Invalid previous FSC snapshot: $REPORT_PREVIOUS_FSC_FILE" >&2
      return 1
    fi
    cp -- "$REPORT_PREVIOUS_FSC_FILE" "$scratch"; source='explicit snapshot'
  elif valid_fsc_snapshot "$output_dir/fsc_summary.tsv"; then
    cp -- "$output_dir/fsc_summary.tsv" "$scratch"; source='previous local report'
  elif [[ -f "$output_dir/index.html" ]]; then
    fsc_snapshot_from_index "$output_dir/index.html" > "$scratch"
    [[ $(wc -l < "$scratch") -le 1 ]] || source='previous local report (HTML)'
  fi
  if [[ -z $source ]]; then
    if [[ -z $url && ${GITHUB_ACTIONS:-} == true && -n ${GITHUB_REPOSITORY:-} ]]; then
      url="https://${GITHUB_REPOSITORY%%/*}.github.io/${GITHUB_REPOSITORY#*/}/fsc_summary.tsv"
    fi
    if [[ -n $url ]] && command -v curl >/dev/null; then
      if curl -fsSL --connect-timeout 5 --max-time 15 "$url" -o "$scratch" 2>/dev/null && valid_fsc_snapshot "$scratch"; then
        source='previous published report'
      elif [[ $url == */fsc_summary.tsv ]] && \
          curl -fsSL --connect-timeout 5 --max-time 15 "${url%fsc_summary.tsv}index.html" -o "$scratch.html" 2>/dev/null; then
        fsc_snapshot_from_index "$scratch.html" > "$scratch"
        [[ $(wc -l < "$scratch") -le 1 ]] || source='previous published report (HTML)'
      fi
    fi
  fi
  if [[ -z $source ]]; then
    fsc_snapshot_header > "$scratch"
    source='unavailable; this report will establish a baseline'
  fi
  mv -- "$scratch" "$target"
  rm -f -- "$scratch.html"
  FSC_PREVIOUS_SOURCE=$source
}

fsc_history_header() {
  printf 'run_id\t'; fsc_snapshot_header
}

valid_fsc_history() {
  [[ -s "$1" ]] && awk -F '\t' '
    NR==1 {if($0!="run_id\tdataset\tfsc05\tfsc0143\tstatus\tgenerated_at\tsimple_commit")exit 1;next}
    {
      if(NF!=7 || $1!~/^[A-Za-z0-9_.:-]+$/ || $2!~/^[A-Za-z0-9_.-]+$/ || seen[$1,$2]++)bad=1
      for(i=3;i<=4;i++)if($i!="-" && ($i!~/^[+]?[0-9]+([.][0-9]*)?([Ee][-+]?[0-9]+)?$/ || $i<=0))bad=1
      if($5!~/^(PASS|FAIL|NOT EVALUATED|UNKNOWN)$/)bad=1
    }
    END {if(NR<1 || bad)exit 1}
  ' "$1"
}

append_fsc_snapshot() {
  local snapshot="$1" history="$2" identity
  valid_fsc_snapshot "$snapshot" || return 0
  identity="snapshot-$(sha256sum < "$snapshot" | awk '{print $1}')"
  awk -F '\t' -v id="$identity" 'NR>1 {print id "\t" $0}' "$snapshot" >> "$history"
}

# Merge recovered report snapshots with live history. A snapshot can have a
# content-hash ID in an old report and an Actions ID in the recovered archive;
# timestamp/commit/dataset identify the same measurement in both. Live data wins.
merge_fsc_history() {
  local recovered="$1" live="$2" output="$3"
  valid_fsc_history "$recovered" || { echo "Invalid recovered FSC history: $recovered" >&2; return 1; }
  valid_fsc_history "$live" || { echo "Invalid live FSC history: $live" >&2; return 1; }
  {
    fsc_history_header
    awk -F '\t' 'BEGIN {OFS="\t"}
      FNR==1 {next}
      {
        snapshot=$6 SUBSEP $7
        key=snapshot SUBSEP $2
        run[snapshot]=$1
        row[key]=$0
        group[key]=snapshot
      }
      END {
        for(key in row) {
          split(row[key], fields, "\t")
          print run[group[key]],fields[2],fields[3],fields[4],fields[5],fields[6],fields[7]
        }
      }
    ' "$recovered" "$live" | LC_ALL=C sort -t $'\t' -k6,6 -k7,7 -k2,2
  } > "$output"
}

# Keep the complete history in oldest-to-newest run order. Older reports can
# supply their two snapshots until a published history file becomes available.
prepare_fsc_history() {
  local output_dir="$1" scratch url="${REPORT_FSC_HISTORY_URL:-}" base="${REPORT_PREVIOUS_FSC_URL:-}"
  local history="$1/fsc_history.tsv"
  [[ ${REPORT_FSC_HISTORY_LIMIT:-10} =~ ^[0-9]+$ ]] || {
    echo 'REPORT_FSC_HISTORY_LIMIT must be nonnegative (0 shows all runs).' >&2; return 1;
  }
  scratch=$(mktemp "$output_dir/.fsc-history.XXXXXXXX")
  fsc_history_header > "$scratch"
  FSC_HISTORY_FULL=0
  if [[ -n ${REPORT_FSC_HISTORY_FILE:-} ]]; then
    if ! valid_fsc_history "$REPORT_FSC_HISTORY_FILE"; then
      rm -f "$scratch"; echo "Invalid FSC history: $REPORT_FSC_HISTORY_FILE" >&2; return 1
    fi
    cp -- "$REPORT_FSC_HISTORY_FILE" "$scratch"; FSC_HISTORY_FULL=1
  elif valid_fsc_history "$history" && [[ $(wc -l < "$history") -gt 1 ]]; then
    cp -- "$history" "$scratch"; FSC_HISTORY_FULL=1
  elif valid_fsc_snapshot "$output_dir/fsc_summary.tsv"; then
    append_fsc_snapshot "$output_dir/fsc_previous.tsv" "$scratch"
    append_fsc_snapshot "$output_dir/fsc_summary.tsv" "$scratch"
  else
    if [[ -z $base && ${GITHUB_ACTIONS:-} == true && -n ${GITHUB_REPOSITORY:-} ]]; then
      base="https://${GITHUB_REPOSITORY%%/*}.github.io/${GITHUB_REPOSITORY#*/}/fsc_summary.tsv"
    fi
    if [[ -z $url && $base == */fsc_summary.tsv ]]; then url="${base%fsc_summary.tsv}fsc_history.tsv"; fi
    if [[ -n $url ]] && command -v curl >/dev/null; then
      if curl -fsSL --connect-timeout 5 --max-time 10 "$url" -o "$scratch.download" 2>/dev/null && valid_fsc_history "$scratch.download"; then
        cp -- "$scratch.download" "$scratch"; FSC_HISTORY_FULL=1
      elif [[ $base == */fsc_summary.tsv ]] && \
          curl -fsSL --connect-timeout 5 --max-time 10 "${base%fsc_summary.tsv}fsc_previous.tsv" -o "$scratch.download" 2>/dev/null; then
        append_fsc_snapshot "$scratch.download" "$scratch"
      fi
    fi
  fi
  local recovered
  recovered="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/.github/data/fsc_history.tsv"
  if [[ -f "$recovered" ]]; then
    merge_fsc_history "$recovered" "$scratch" "$scratch.merged"
    mv -- "$scratch.merged" "$scratch"
    FSC_HISTORY_FULL=1
  fi
  mv -- "$scratch" "$history"
  rm -f -- "$scratch.download"
}

update_fsc_history() {
  local current="$1" previous="$2" history="$3" scratch run_id
  scratch=$(mktemp "${history%/*}/.fsc-history.XXXXXXXX")
  if [[ -n ${GITHUB_RUN_ID:-} ]]; then
    run_id="gha-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT:-1}"
  else
    run_id="local-$(date -u +%s%N)-$$"
  fi
  if [[ $FSC_HISTORY_FULL != 1 ]]; then append_fsc_snapshot "$previous" "$history"; fi
  # Re-generating one Actions attempt replaces its entries instead of duplicating it.
  awk -F '\t' -v run="$run_id" 'NR==1 || ($1!=run && !seen[$1,$2]++)' "$history" > "$scratch"
  awk -F '\t' -v run="$run_id" 'NR>1 {print run "\t" $0}' "$current" >> "$scratch"
  mv -- "$scratch" "$history"
}

write_fsc_comparison_table() {
  local current="$1" history="$2" limit="${REPORT_FSC_HISTORY_LIMIT:-10}"
  [[ $limit =~ ^[0-9]+$ ]] || { echo 'REPORT_FSC_HISTORY_LIMIT must be nonnegative (0 shows all runs).' >&2; return 1; }
  printf '<section class="fsc-summary" aria-labelledby="fsc-summary-title"><h2 id="fsc-summary-title">Dataset FSC history</h2>\n'
  printf '<p>Recent runs, oldest to newest from left to right. Column headers show the report date (UTC) and SIMPLE commit. Resolution in Å: <span class="fsc-improved">green = improved</span>, <span class="fsc-worse">red = worse</span>; unchanged values stay uncolored. — = unavailable; * = failed run.</p>\n'
  awk -F '\t' -v limit="$limit" '
    function html(s) {gsub(/&/,"\\&amp;",s);gsub(/</,"\\&lt;",s);gsub(/>/,"\\&gt;",s);gsub(/"/,"\\&quot;",s);return s}
    function cell(value,older,status,d,cls,hint) {
      if(value=="-" || value=="")return "<td class=\"fsc-missing\">—</td>"
      cls=""; hint=""
      if(older!="-" && older!="") {
        d=value-older
        if(d<=-0.0005)cls="fsc-improved"
        else if(d>=0.0005)cls="fsc-worse"
        hint=sprintf("Change vs preceding run: %+.3f Å",d)
      }
      return "<td class=\""cls"\" title=\""hint"\">"html(value)(status=="FAIL"?"*":"")"</td>"
    }
    FILENAME==ARGV[1] {
      if(FNR==1)next
      if(!known[$1]++){runs[++n]=$1}
      a[$1,$2]=$3; b[$1,$2]=$4; status[$1,$2]=$5
      dates[$1]=$6; commits[$1]=$7
      next
    }
    FNR>1 {datasets[++nd]=$1}
    END {
      shown=(limit==0 || limit>n) ? n : limit
      empty=(limit==0) ? 0 : limit-shown
      for(metric=1;metric<=2;metric++) {
        printf "<h3>FSC=%s (Å)</h3><div class=\"fsc-table-scroll\"><table><thead><tr><th>Dataset</th>",(metric==1?"0.5":"0.143")
        for(j=1;j<=empty;j++)printf "<th scope=\"col\"></th>"
        for(j=n-shown+1;j<=n;j++) {
          run=runs[j]
          date=dates[run]; commit=commits[run]
          if(date=="" || date=="unavailable" || date=="-")date="Date unavailable"
          else sub(/[ T].*$/, "", date)
          if(commit=="" || commit=="unavailable" || commit=="-")commit="Commit unavailable"
          else commit=substr(commit,1,8)
          printf "<th scope=\"col\">%s<br><code>%s</code></th>",html(date),html(commit)
        }
        print "</tr></thead><tbody>"
        for(i=1;i<=nd;i++) {
          dataset=datasets[i];label=dataset;gsub(/_/," ",label)
          printf "<tr><th scope=\"row\"><a href=\"reports/report_%s.html\">%s</a></th>",html(dataset),html(label)
          for(j=1;j<=empty;j++)printf "<td></td>"
          for(j=n-shown+1;j<=n;j++) {
            run=runs[j];older=(j>n-shown+1)?runs[j-1]:""
            value=metric==1?a[run,dataset]:b[run,dataset]
            previous=metric==1?a[older,dataset]:b[older,dataset]
            printf "%s",cell(value,previous,status[run,dataset])
          }
          print "</tr>"
        }
        print "</tbody></table></div>"
      }
    }
  ' "$history" "$current"
  printf '</section>\n'
}

# Refresh an existing report without running SIMPLE or changing its measurements.
recover_fsc_history_site() (
  local site="$1" scratch seed
  for name in index.html fsc_summary.tsv fsc_history.tsv; do
    [[ -f "$site/$name" ]] || { echo "Missing report file: $site/$name" >&2; return 1; }
  done
  valid_fsc_snapshot "$site/fsc_summary.tsv" || { echo 'Invalid current FSC snapshot' >&2; return 1; }
  seed="$SCRIPT_DIR/.github/data/fsc_history.tsv"
  scratch=$(mktemp -d "$site/.recover-history.XXXXXXXX")
  trap 'rm -rf -- "$scratch"' EXIT
  merge_fsc_history "$seed" "$site/fsc_history.tsv" "$scratch/fsc_history.tsv"
  write_fsc_comparison_table "$site/fsc_summary.tsv" "$scratch/fsc_history.tsv" > "$scratch/table.html"
  awk -v fragment="$scratch/table.html" '
    /^[[:space:]]*<section class="fsc-summary"/ {
      while((getline line < fragment)>0)print line
      close(fragment); replacing=1; count++; next
    }
    replacing {if($0 ~ /<\/section>/)replacing=0; next}
    {print}
    END {if(count!=1 || replacing)exit 1}
  ' "$site/index.html" > "$scratch/index.html" || { echo 'Expected one complete FSC history section' >&2; return 1; }
  chmod 644 "$scratch/index.html" "$scratch/fsc_history.tsv"
  mv -- "$scratch/fsc_history.tsv" "$site/fsc_history.tsv"
  mv -- "$scratch/index.html" "$site/index.html"
  echo "Recovered FSC history written to: $site/fsc_history.tsv"
)

write_pages_site() {
  local output_dir="$1"
  local reports_dir="$output_dir/reports"
  local generated_at
  local summary_current summary_fragment summary_index FSC_PREVIOUS_SOURCE FSC_HISTORY_FULL
  local simple_commit="unavailable"
  local system_root
  local system_name
  local system_label
  local report_file
  local preview
  local preview_name
  local preview_name_safe
  local preview_b64
  local preview_count
  local sections
  local timing_stats
  local timing_count
  local timing_total
  local timing_label
  local final_metrics
  local final_resolution
  local final_resolution_0143
  local resolution_threshold
  local final_program
  local final_section
  local final_smpd
  local final_box
  local final_pgrp
  local final_nptcls
  local final_normal_stop
  local final_volume
  local volume_metrics
  local volume_box
  local volume_smpd
  local fallback_symmetry
  local original_smpd
  local original_smpd_label
  local result_status
  local result_class
  local has_ground_truth
  local original_output="$OUTPUT"
  local original_roots=("${SYSTEM_ROOTS[@]}")

  mkdir -p "$reports_dir"

  # Keep comparisons and SIMPLE command products in the report, never in the dataset.
  for system_root in "${original_roots[@]}"; do
    if is_snr005_report_root "$system_root"; then
      continue
    elif is_streptavidin_root "$system_root"; then
      write_streptavidin_comparisons "$system_root"
    elif is_snr005_root "$system_root"; then
      write_snr005_comparison "$system_root"
    fi
  done

  for system_root in "${original_roots[@]}"; do
    system_name="$(basename "$system_root")"
    system_name="${system_name//[^A-Za-z0-9._-]/_}"
    report_file="$reports_dir/report_${system_name}.html"
    if is_snr005_report_root "$system_root"; then
      write_snr005_report "$system_root" "$output_dir/snr005_nightly"
      continue
    fi
    SYSTEM_ROOTS=("$system_root")
    OUTPUT="$report_file"
    write_report_html
  done

  SYSTEM_ROOTS=("${original_roots[@]}")
  OUTPUT="$original_output"
  # Standalone comparison URLs open directly on the full results page.
  if [[ ${#original_roots[@]} -eq 1 ]]; then
    if is_snr005_report_root "${original_roots[0]}"; then
      sed 's|href="reference_|href="snr005_nightly/reference_|g; s|href="logs/|href="snr005_nightly/logs/|g' \
        "$output_dir/snr005_nightly/index.html" > "$output_dir/index.html"
      echo "SNR005 results written to: $output_dir/index.html"
      return 0
    fi
    if is_streptavidin_root "${original_roots[0]}" || \
        [[ "$(basename "${original_roots[0]}")" == betagal_pose_cont ]] || \
        is_snr005_root "${original_roots[0]}"; then
      sed 's|href="../comparisons/|href="comparisons/|g' "$report_file" > "$output_dir/index.html"
      echo "Pages results written to: $output_dir/index.html"
      return 0
    fi
  fi
  generated_at="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
  if git -C "$SIMPLE_SOURCE_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    simple_commit="$(git -C "$SIMPLE_SOURCE_DIR" rev-parse HEAD)"
  fi

  prepare_fsc_history "$output_dir"
  prepare_previous_fsc_snapshot "$output_dir"
  summary_current=$(mktemp "$output_dir/.current-fsc.XXXXXXXX")
  fsc_snapshot_header > "$summary_current"

  cat > "$output_dir/index.html" <<HTML_INDEX_HEAD
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>SIMPLE data testing reports</title>
  <style>
    body {
      color: #111827;
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      line-height: 1.5;
      margin: 0;
      padding: 2rem;
    }
    main {
      margin: 0 auto;
      max-width: 960px;
    }
    h1 {
      font-size: 2rem;
      margin-bottom: 0.25rem;
    }
    .timestamp {
      color: #4b5563;
      margin-bottom: 2rem;
    }
    ul {
      list-style: none;
      padding: 0;
    }
    li + li {
      border-top: 1px solid #e5e7eb;
    }
    .report-row {
      align-items: center;
      display: flex;
      gap: 1rem;
      justify-content: space-between;
      min-height: 120px;
      padding: 0.75rem 0;
    }
    .report-info {
      display: flex;
      flex: 0 0 auto;
      flex-direction: column;
      gap: 0.2rem;
    }
    .report-timing {
      color: #4b5563;
      font-size: 0.9rem;
    }
    .result-line {
      align-items: center;
      display: flex;
      flex-wrap: wrap;
      gap: 0.35rem 0.6rem;
      margin-top: 0.35rem;
    }
    .result-badge {
      border-radius: 999px;
      display: inline-block;
      font-size: 0.78rem;
      font-weight: 750;
      padding: 0.15rem 0.55rem;
    }
    .result-pass {
      background: #dcfce7;
      color: #166534;
    }
    .result-fail {
      background: #fee2e2;
      color: #991b1b;
    }
    .result-missing {
      background: #fef3c7;
      color: #92400e;
    }
    .final-metrics {
      color: #374151;
      display: flex;
      flex-wrap: wrap;
      font-size: 0.82rem;
      gap: 0.2rem 0.75rem;
      margin-top: 0.3rem;
      max-width: 440px;
    }
    .final-metrics strong {
      color: #111827;
    }
    .final-metrics .metric-missing {
      color: #9a3412;
      font-weight: 650;
    }
    a {
      color: #0f766e;
      font-size: 1.1rem;
      font-weight: 650;
      text-decoration: none;
    }
    a:hover {
      text-decoration: underline;
    }
    .fsc-summary { background: #fff; border: 1px solid #d1d5db; border-radius: 8px; padding: 1rem; margin: 1.25rem 0; }
    .fsc-summary h2 { margin-top: 0; }
    .fsc-summary p { color: #4b5563; font-size: 0.9rem; }
    .fsc-table-scroll { overflow-x: auto; }
    .fsc-summary table { border-collapse: collapse; width: 100%; font-size: 0.9rem; font-variant-numeric: tabular-nums; }
    .fsc-summary th, .fsc-summary td { border: 1px solid #d1d5db; padding: 0.55rem; text-align: right; white-space: nowrap; }
    .fsc-summary th:first-child { text-align: left; }
    .fsc-summary thead { background: #f3f4f6; }
    .fsc-improved { color: #166534; background: #dcfce7; font-weight: 700; }
    .fsc-worse { color: #991b1b; background: #fee2e2; font-weight: 700; }
    .fsc-missing { color: #6b7280; }
    .volume-previews {
      align-items: center;
      display: flex;
      flex: 1;
      gap: 0.5rem;
      justify-content: flex-end;
      min-width: 0;
    }
    .volume-previews img {
      background: #000;
      border: 1px solid #d1d5db;
      height: 108px;
      max-width: 260px;
      object-fit: contain;
      width: min(32vw, 260px);
    }
    .no-preview {
      color: #6b7280;
      font-size: 0.9rem;
    }
    @media (max-width: 640px) {
      .report-row {
        align-items: flex-start;
        flex-direction: column;
      }
      .volume-previews {
        justify-content: flex-start;
        width: 100%;
      }
      .volume-previews img {
        width: 100%;
      }
    }
  </style>
</head>
<body>
  <main>
    <h1>SIMPLE data testing reports</h1>
    <p><a href="topk_comparison/">Nightly top-k reconstruction comparison</a> · <a href="snr005_nightly/">SNR 0.05 state recovery</a> · <a href="auto_valid/">auto_valid consensus-pose benchmark, CPU and GPU</a></p>
    <p class="timestamp">Generated ${generated_at} · SIMPLE commit <code>${simple_commit}</code></p>
    <!-- DATASET_FSC_SUMMARY -->
    <ul>
HTML_INDEX_HEAD

  for system_root in "${original_roots[@]}"; do
    system_name="$(basename "$system_root")"
    system_name="${system_name//[^A-Za-z0-9._-]/_}"
    system_label="$(display_name_for_root "$system_root" | html_escape)"
    if is_snr005_report_root "$system_root"; then
      printf '<li class="report-row"><a href="snr005_nightly/">SNR 0.05 — accuracy, recall, ARI, verdict, timing and reference tables</a></li>\n' >> "$output_dir/index.html"
      continue
    fi
    if is_streptavidin_root "$system_root"; then
      comparison_counts=$(cat "$(streptavidin_comparison_dir "$system_root")/count.txt")
      if is_streptavidin_pose_errors_root "$system_root"; then
        printf '<li class="report-row"><div class="report-info"><a href="reports/report_%s.html">Streptavidin — pose-error cases</a><span>%s volumes compared against ground truth</span></div></li>\n' \
          "$system_name" "$comparison_counts" >> "$output_dir/index.html"
        continue
      fi
      printf '<li class="report-row"><div class="report-info"><a href="reports/report_%s.html">Streptavidin — 100 solve3D restarts</a><span>%s volumes compared against ground truth; per-restart docking and truth FSC in report</span></div></li>\n' \
        "$system_name" "$comparison_counts" >> "$output_dir/index.html"
      continue
    fi

    has_ground_truth=0
    if has_ground_truth_for_root "$system_root"; then
      has_ground_truth=1
    fi

    ROOT="$system_root"
    resolution_threshold=$(resolution_threshold_for_root "$system_root")
    sections=()
    while IFS= read -r section; do
      sections+=("$section")
    done < <(log_sections_for_root | sort_sections)
    if ((${#sections[@]})); then
      timing_stats=$(timing_stats_for_sections "${sections[@]}")
    else
      timing_stats="0|0"
    fi
    timing_count=${timing_stats%%|*}
    timing_total=${timing_stats#*|}
    if [[ $timing_count -gt 0 ]]; then
      timing_label="$(format_duration "$timing_total") total · $(format_timed_step_count "$timing_count")"
    else
      timing_label="No execution times recorded"
    fi

    final_metrics=$(final_volume_metrics_for_root || true)
    final_resolution=""
    final_resolution_0143=""
    final_program=""
    final_section=""
    final_smpd=""
    final_box=""
    final_pgrp=""
    final_nptcls=""
    final_corr=""
    final_corr_min=""
    final_corr_basis=""
    final_dock_direct=""
    final_dock_mirrored=""
    final_dock_selected=""
    final_dock_hand=""
    final_dock_hp=""
    final_dock_lp=""
    final_normal_stop=0
    if [[ -n "$final_metrics" ]]; then
      IFS='|' read -r final_resolution final_resolution_0143 final_program final_section \
        final_smpd final_box final_pgrp final_nptcls final_corr \
        final_corr_min final_corr_basis final_dock_direct final_dock_mirrored \
        final_dock_selected final_dock_hand final_dock_hp final_dock_lp \
        final_normal_stop <<< "$final_metrics"
    fi

    if [[ -z "$final_box" || -z "$final_smpd" ]]; then
      final_volume=$(final_volume_for_root "$system_root" || true)
      if [[ -n "$final_volume" ]]; then
        volume_metrics=$(volume_header_metrics "$final_volume" || true)
        volume_box=""
        volume_smpd=""
        if [[ -n "$volume_metrics" ]]; then
          IFS='|' read -r volume_box volume_smpd <<< "$volume_metrics"
          [[ -n "$final_box" ]] || final_box="$volume_box"
          [[ -n "$final_smpd" ]] || final_smpd="$volume_smpd"
        fi
      fi
    fi

    if [[ -z "$final_pgrp" ]]; then
      fallback_symmetry=$(symmetry_for_root "$system_root" || true)
      [[ -z "$fallback_symmetry" ]] || final_pgrp="$fallback_symmetry"
    fi

    original_smpd=$(original_sampling_for_root "$system_root" || true)
    original_smpd_label=$(input_sampling_label_for_root "$system_root")

    if [[ -z "$final_resolution" ]]; then
      result_status="NOT EVALUATED"
      result_class="result-missing"
    elif [[ "$final_normal_stop" != 1 ]]; then
      result_status="FAIL"
      result_class="result-fail"
    elif awk -v resolution="$final_resolution" \
      -v limit="$resolution_threshold" \
      'BEGIN { exit !(resolution <= limit) }'; then
      result_status="PASS"
      result_class="result-pass"
    else
      result_status="FAIL"
      result_class="result-fail"
    fi

    # Use the same parsed final measurements and status as the dataset card.
    awk -v dataset="$system_name" -v a="$final_resolution" -v b="$final_resolution_0143" \
      -v status="$result_status" -v timestamp="$generated_at" -v commit="$simple_commit" '
      function number(s) {
        gsub(/[Dd]/,"e",s)
        return (s~/^[+]?[0-9]+([.][0-9]*)?([Ee][-+]?[0-9]+)?$/ && s>0) ? s : "-"
      }
      BEGIN {OFS="\t"; print dataset,number(a),number(b),status,timestamp,commit}
    ' >> "$summary_current"

    printf '      <li class="report-row"><div class="report-info"><a href="reports/report_%s.html">%s</a><span class="report-timing">%s</span>' \
      "$system_name" "$system_label" "$(printf '%s' "$timing_label" | html_escape)" >> "$output_dir/index.html"
    printf '<div class="result-line"><span class="result-badge %s">%s</span>' \
      "$result_class" "$result_status" >> "$output_dir/index.html"
    if [[ -n "$final_resolution" ]]; then
      printf '<span>Final resolution <strong>%s Å</strong> at FSC=0.5; required ≤ %s Å</span>' \
        "$(printf '%s' "$final_resolution" | html_escape)" \
        "$(printf '%s' "$resolution_threshold" | html_escape)" >> "$output_dir/index.html"
    else
      printf '<span>No final FSC=0.5 resolution was found</span>' >> "$output_dir/index.html"
    fi
    printf '</div>' >> "$output_dir/index.html"

    printf '<div class="final-metrics">' >> "$output_dir/index.html"
    printf '<span>FSC criterion: <strong>0.5</strong></span>' >> "$output_dir/index.html"
    printf '<span>Resolution limit: %s</span>' \
      "$(html_metric_value "$resolution_threshold" ' Å')" >> "$output_dir/index.html"
    if [[ -n "$final_resolution" || $has_ground_truth -eq 1 ]]; then
      printf '<span>FSC=0.5 resolution: %s</span>' \
        "$(html_metric_value "$final_resolution" ' Å')" >> "$output_dir/index.html"
    fi
    if [[ -n "$final_resolution_0143" || $has_ground_truth -eq 1 ]]; then
      printf '<span>FSC=0.143 resolution: %s</span>' \
        "$(html_metric_value "$final_resolution_0143" ' Å')" >> "$output_dir/index.html"
    fi
    if [[ $has_ground_truth -eq 1 ]]; then
      printf '<span>Map correlation: %s</span>' \
        "$(html_metric_value "$final_corr")" >> "$output_dir/index.html"
      printf '<span>Correlation minimum: %s</span>' \
        "$(html_metric_value "$final_corr_min")" >> "$output_dir/index.html"
      printf '<span>Correlation basis: %s</span>' \
        "$(html_metric_value "$final_corr_basis")" >> "$output_dir/index.html"
      printf '<span>Selected docking correlation: %s (%s)</span>' \
        "$(html_metric_value "$final_dock_selected")" \
        "$(printf '%s' "${final_dock_hand:-not found}" | html_escape)" >> "$output_dir/index.html"
      printf '<span>Docking correlation, direct: %s</span>' \
        "$(html_metric_value "$final_dock_direct")" >> "$output_dir/index.html"
      printf '<span>Docking correlation, mirrored: %s</span>' \
        "$(html_metric_value "$final_dock_mirrored")" >> "$output_dir/index.html"
      if [[ -n "$final_dock_hp" && -n "$final_dock_lp" ]]; then
        printf '<span>Docking band: <strong>%s–%s Å</strong></span>' \
          "$(printf '%s' "$final_dock_hp" | html_escape)" \
          "$(printf '%s' "$final_dock_lp" | html_escape)" >> "$output_dir/index.html"
      else
        printf '<span>Docking band: %s</span>' "$(html_metric_value '')" >> "$output_dir/index.html"
      fi
    fi
    if [[ -n "$final_program" || $has_ground_truth -eq 1 ]]; then
      printf '<span>Program: %s</span>' \
        "$(html_metric_value "$final_program")" >> "$output_dir/index.html"
    fi
    if [[ -n "$final_section" || $has_ground_truth -eq 1 ]]; then
      printf '<span>Stage: %s</span>' \
        "$(html_metric_value "$final_section")" >> "$output_dir/index.html"
    fi
    if [[ -n "$original_smpd" || $has_ground_truth -eq 1 ]]; then
      printf '<span>%s: %s</span>' \
        "$(printf '%s' "$original_smpd_label" | html_escape)" \
        "$(html_metric_value "$original_smpd" ' Å/px')" >> "$output_dir/index.html"
    fi
    if [[ -n "$final_smpd" || $has_ground_truth -eq 1 ]]; then
      printf '<span>Final map sampling: %s</span>' \
        "$(html_metric_value "$final_smpd" ' Å/px')" >> "$output_dir/index.html"
    fi
    if [[ -n "$final_box" || $has_ground_truth -eq 1 ]]; then
      printf '<span>Box: %s</span>' \
        "$(html_metric_value "$final_box" ' px')" >> "$output_dir/index.html"
    fi
    if [[ -n "$final_pgrp" || $has_ground_truth -eq 1 ]]; then
      printf '<span>Symmetry: %s</span>' \
        "$(html_metric_value "$final_pgrp")" >> "$output_dir/index.html"
    fi
    if [[ -n "$final_nptcls" || $has_ground_truth -eq 1 ]]; then
      printf '<span>Final active particles: %s</span>' \
        "$(html_metric_value "$final_nptcls")" >> "$output_dir/index.html"
    fi
    printf '</div>' >> "$output_dir/index.html"
    printf '</div><div class="volume-previews">' >> "$output_dir/index.html"

    preview_count=0
    while IFS= read -r preview; do
      preview_count=$((preview_count + 1))
      preview_name="$(basename "$preview")"
      preview_name_safe="$(printf '%s' "$preview_name" | html_escape)"
      preview_b64="$(base64_one_line "$preview")"
      printf '<img src="data:image/jpeg;base64,%s" alt="%s %s">' \
        "$preview_b64" "$system_label" "$preview_name_safe" >> "$output_dir/index.html"
    done < <(index_volume_preview_for_root "$system_root")

    if [[ $preview_count -eq 0 ]]; then
      printf '<span class="no-preview">No volume preview</span>' >> "$output_dir/index.html"
    fi

    printf '</div></li>\n' >> "$output_dir/index.html"
  done

  cat >> "$output_dir/index.html" <<'HTML_INDEX_FOOT'
    </ul>
  </main>
</body>
</html>
HTML_INDEX_FOOT

  mv -- "$summary_current" "$output_dir/fsc_summary.tsv"
  summary_fragment=$(mktemp "$output_dir/.fsc-table.XXXXXXXX")
  update_fsc_history "$output_dir/fsc_summary.tsv" "$output_dir/fsc_previous.tsv" "$output_dir/fsc_history.tsv"
  write_fsc_comparison_table "$output_dir/fsc_summary.tsv" "$output_dir/fsc_history.tsv" > "$summary_fragment"
  summary_index=$(mktemp "$output_dir/.fsc-index.XXXXXXXX")
  awk -v fragment="$summary_fragment" '
    /<!-- DATASET_FSC_SUMMARY -->/ {while((getline line < fragment)>0)print line; close(fragment); next}
    {print}
  ' "$output_dir/index.html" > "$summary_index"
  mv -- "$summary_index" "$output_dir/index.html"
  rm -f -- "$summary_fragment"
  chmod 644 "$output_dir/index.html" "$output_dir/fsc_summary.tsv" "$output_dir/fsc_previous.tsv" "$output_dir/fsc_history.tsv"

  echo "Pages index written to: $output_dir/index.html"
}

# Prefer the native FSC crossing states. Older builds publish a rounded curve
# and resolution summary; only accept a summary value with a measured bracket.
pose_cont_final_fsc() {
  local arm="$1"
  if [[ -s "$arm/rec_final_state01_fsc.tsv" ]]; then
    awk '
      /^# (automsk_)?FSC0[.]500=crossed[[:space:]]/ && $NF + 0 > 0 { fsc05 = $NF }
      /^# (automsk_)?FSC0[.]143=crossed[[:space:]]/ && $NF + 0 > 0 { fsc0143 = $NF }
      END { printf "%s|%s\n", fsc05, fsc0143 }
    ' "$arm/rec_final_state01_fsc.tsv"
  elif [[ -s "$arm/RESOLUTION_FINAL_STATE01" ]]; then
    awk '
      function numeric(value) {
        return value ~ /^[-+]?[0-9]+([.][0-9]+)?([Ee][-+]?[0-9]+)?$/
      }
      # The legacy summary reports the above-threshold side of the bracket.
      function measured(t, value, i) {
        if (!numeric(value) || value + 0 <= 0) return ""
        for (i = 2; i <= n; i++) {
          if (resolution[i-1] == value && fsc[i-1] >= t && fsc[i] < t) return value
        }
        return ""
      }
      /RESOLUTION:/ && /CORRELATION:/ {
        if (!numeric($3) || !numeric($NF)) invalid = 1
        resolution[++n] = $3
        fsc[n] = $NF + 0
      }
      /RESOLUTION AT FSC=0[.]500 DETERMINED TO:/ { fsc05 = $NF }
      /RESOLUTION AT FSC=0[.]143 DETERMINED TO:/ { fsc0143 = $NF }
      END {
        printf "%s|%s\n", (invalid ? "" : measured(0.5,fsc05)), (invalid ? "" : measured(0.143,fsc0143))
      }
    ' "$arm/RESOLUTION_FINAL_STATE01"
  else
    printf '|\n'
  fi
}

write_pose_cont_metrics() {
  local arm metrics fsc05 fsc0143 source status
  printf 'arm\tfsc05\tfsc0143\tsource\n'
  for arm in default yes only; do
    local roots=("${SYSTEM_ROOTS[0]}"/*_refine3D_auto_pose_cont_"$arm")
    fsc05=
    fsc0143=
    source=
    if [[ ${#roots[@]} -eq 1 ]]; then
      status=complete
      if [[ -f "${roots[0]}/ARM_STATUS" ]]; then
        status=$(<"${roots[0]}/ARM_STATUS")
      fi
      if [[ "$status" == error ]]; then
        source=error
      elif [[ "$status" == complete ]]; then
        metrics=$(pose_cont_final_fsc "${roots[0]}")
        IFS='|' read -r fsc05 fsc0143 <<< "$metrics"
        source=final
      fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$arm" "$fsc05" "$fsc0143" "$source"
  done
}

if (( recover_history_only )); then
  recover_fsc_history_site "${SYSTEM_ROOTS[0]}"
  exit $?
fi
if (( compare_volume_only )); then
  STREPTAVIDIN_EXEC="${REPORT_SIMPLE_EXEC:-${SIMPLE_PATH:+$SIMPLE_PATH/bin/}simple_exec}"
  STREPTAVIDIN_EXEC=$(command -v "$STREPTAVIDIN_EXEC")
  STREPTAVIDIN_EXEC=$(realpath -- "$STREPTAVIDIN_EXEC")
  streptavidin_compare "$compare_volume" "$compare_truth" "$compare_work"
  exit $?
fi
if (( final_metrics_only )); then
  [[ ${#SYSTEM_ROOTS[@]} == 1 ]] || { echo "--final-metrics requires one run directory" >&2; exit 2; }
  ROOT="${SYSTEM_ROOTS[0]}" final_volume_metrics_for_root
  exit $?
fi
if [[ $pose_metrics_only -eq 1 ]]; then
  write_pose_cont_metrics
  exit 0
fi
write_pages_site "$PAGES_OUTPUT_DIR"
if [[ ${#SYSTEM_ROOTS[@]} -eq 1 && $(basename "${SYSTEM_ROOTS[0]}") == betagal_pose_cont ]]; then
  write_pose_cont_metrics > "$PAGES_OUTPUT_DIR/pose_cont_metrics.tsv"
fi
if [[ ${#SYSTEM_ROOTS[@]} -eq 1 ]] && ! is_snr005_report_root "${SYSTEM_ROOTS[0]}" && is_snr005_root "${SYSTEM_ROOTS[0]}"; then
  snr005_verdict=$(awk -F '\t' '$1=="final" {print $7; exit}' \
    "$(snr005_comparison_dir)/results.tsv")
  [[ $snr005_verdict == separated || $snr005_verdict == partial ]]
fi
