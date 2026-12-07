#!/usr/bin/env bash
# Small deterministic fixtures: no SIMPLE jobs or real volumes are needed.
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/math.awk" <<'AWK'
function check(ok,message) {if(!ok){print "FAIL: " message > "/dev/stderr";exit 1}}
BEGIN {
    rotation(0,0,0,a);rotation(0,0,45,b);check((angle(a,b)-45)^2<1e-12,"known 45 degree rotation")
    rotation(31,77,13,a)
    for(s=1;s<=4;s++){for(j=1;j<=9;j++)b[j]=a[j]*sym[s,(j-1)%3+1];check(angle(a,b)<0.00001,"D2 equivalent rotation")}
    for(j=1;j<=4;j++)data["test",j]=10*(j-1)
    stats("test","initial",data,4);check(med["test","initial"]==15 && pctl["test","initial"]==30,"median and nearest rank P90")
}
AWK
gawk -f "$script_dir/streptavidin_pose_diagnostics.awk" -f "$work/math.awk" </dev/null
mkdir -p "$work/run/preparation"
printf 'e1=0 e2=0 e3=0 x=0 y=0 state=1 eo=1 indstk=1\n' > "$work/run/preparation/original_poses.txt"
printf 'testing_commit\tabc123\nstatus\tCOMPLETED\nexit_code\t0\n' > "$work/run/RUN_METADATA.tsv"
printf 'requested_maxits\tautomatic\n' > "$work/run/inputs.tsv"
for angle in 5 10 15 20 25; do
    dir="$work/run/01_refine3D_auto_pose_error_$angle"
    mkdir -p "$dir/initial" "$dir/BENCH"
    printf 'e1=0 e2=0 e3=20 x=3 y=0 state=1 eo=1 indstk=1\n' > "$dir/initial/poses.txt"
    printf 'e1=0 e2=0 e3=10 x=1 y=0 state=1 eo=1 indstk=1\n' > "$dir/final_poses.txt"
    cat > "$dir/LOG" <<'LOG'
SIMPLE Git Commit: abcdef123
>>> REFINE3D_AUTO MAXITS: 2
>>> ITERATION 1
RESOLUTION @ FSC=0.5 AVG/SDEV/MIN/MAX: 4.0 0 0 0
RESOLUTION @ FSC=0.143 AVG/SDEV/MIN/MAX: 3.2D0 0 0 0
(cFAR) STATE 1: 0.8
>>> CONVERGED: yes, continuing until minimum iteration count (1/2)
>>> CONVERGED: no
>>> ITERATION 2
RESOLUTION @ FSC=0.5 AVG/SDEV/MIN/MAX: 3.8 0 0 0
RESOLUTION @ FSC=0.143 AVG/SDEV/MIN/MAX: 3.0 0 0 0
(cFAR) STATE 1: 0.9
>>> CONVERGED: yes
RESOLUTION @ FSC=0.5 AVG/SDEV/MIN/MAX: 99 0 0 0
SIMPLE_REFINE3D NORMAL STOP
Execution time: 4.2D0 seconds
LOG
    case $angle in
        10|20) sed 's/CONVERGED:/CONVERGED/' "$dir/LOG" > "$dir/current.log" ;;
        25) sed '/continuing until minimum iteration count/d; s/CONVERGED: yes$/CONVERGED no/; s/CONVERGED:/CONVERGED/' "$dir/LOG" > "$dir/current.log" ;;
    esac
    if [[ -f "$dir/current.log" ]]; then
        sed -e 's@AVG/SDEV/MIN/MAX:@AVG/SDEV/MIN/MAX@' \
            -e 's/(cFAR) STATE 1: />>> FSC (STATE 1)    gridding, sphere support, density mask, phase randomization, cFAR /' \
            "$dir/current.log" > "$dir/LOG"
    fi
    printf 'phase\tstarted_epoch\tfinished_epoch\telapsed_seconds\texit_code\nreconstruct\t0\t2\t2\t0\nrefine\t2\t7\t5\t0\n' > "$dir/STEP_TIMING.tsv"
    printf '*** BENCHMARK RECORD ***\nmatch3D refine mode : cont\nmatch3D cont calls : 12\n' > "$dir/BENCH/REFINE3D_BENCH_PART1.txt"
    printf '0\n' > "$dir/EXIT_CODE_JOB_1"
    touch "$dir/initial/recvol_state01.mrc" "$dir/rec_final_state01.mrc" "$dir/recvol_state01_iter01_lp.mrc" "$dir/recvol_state01_iter02_lp.mrc"
done
cat > "$work/compare.sh" <<'MOCK'
#!/usr/bin/env bash
printf 'resolution_angstrom,fsc\n10,0.9\n5,0.4\n2,0.1\n' > "$4/truth_fsc.csv"
printf '0.8|0.9|mirrored|10|5|crossed|crossed|2\n'
MOCK
touch "$work/truth.mrc"
# Retain a current display alongside an old map for iteration 1 and a NU
# display for iteration 2. A different case retains only legacy maps.
touch "$work/run/01_refine3D_auto_pose_error_10/recvol_state01_iter001_pproc.mrc"
touch "$work/run/01_refine3D_auto_pose_error_10/recvol_state01_iter002_pproc_nu.mrc"
bash "$script_dir/streptavidin_pose_diagnostics.sh" "$work/run" "$work/report" "$work/compare.sh" "$work/truth.mrc" > "$work/collector.log"
[[ $(cat "$work/report/status.txt") == complete ]]
grep -Fq '"pose_error_10","1","iteration_pproc",' "$work/report/reference_iterations.csv"
grep -Fq '"pose_error_10","2","iteration_pproc_nu",' "$work/report/reference_iterations.csv"
grep -Fq '"pose_error_5","1","iteration_lp",' "$work/report/reference_iterations.csv"
! grep -Fq '"pose_error_10","1","iteration_lp",' "$work/report/reference_iterations.csv"
[[ $(grep -c '<polyline ' "$work/report/reference_fsc.svg") == 10 ]]
[[ $(wc -l < "$work/report/summary.csv") -eq 6 ]]
gawk -F, '
    NR == 1 { next }
    $2 != 2 || $8 != 5 || $9 != 2 { exit 1 }
    $1 == "\"pose_error_25\"" {
        if ($5 != "" || $6 != "\"no\"" || $7 != "\"iteration budget\"") exit 1
        next
    }
    $5 != 1 || $6 != "\"yes\"" || $7 != "\"converged\"" { exit 1 }
' "$work/report/summary.csv"
gawk -F, 'NR>1 {if(($4-20)^2>1e-10 || ($5-10)^2>1e-10 || $9!=100)exit 1}' "$work/report/pose_summary.csv"
gawk -F, '
    NR == 1 { next }
    $2 == 1 { if ($3 != 4.0 || $4 != 3.2 || $5 != 0.8) exit 1 }
    $2 == 2 { if ($3 != 3.8 || $4 != 3.0 || $5 != 0.9) exit 1 }
    $2 != 1 && $2 != 2 { exit 1 }
    END { if (NR != 11) exit 1 }
' "$work/report/internal_iterations.csv"
for plot in internal_fsc cfar; do
    grep -q '<polyline ' "$work/report/$plot.svg"
done
[[ $(find "$work/report" -maxdepth 1 -name '*.svg' | wc -l) -eq 11 ]]
[[ $(grep -c '<polyline ' "$work/report/final_reference_fsc.svg") == 5 ]]
grep -q '>0.5</text>' "$work/report/final_reference_fsc.svg"
grep -q '>0.143</text>' "$work/report/final_reference_fsc.svg"
awk -F, '
    NR>1 && ($2!=1 || $3!=3 || $4!=1 || $5!=3 || $6!=1 || $7!=1 || $8!=100) { exit 1 }
    END { if (NR!=6) exit 1 }
' "$work/report/shift_summary.csv"
awk -F, 'NR>1 && ($2!=1 || $3!=1 || $4!=0 || $5!=0 || $6!=0) {exit 1} END {if (NR!=6) exit 1}' "$work/report/joint_improvement.csv"
# Scatter points preserve paired values and original particle rows; no sorting/decimation.
cat > "$work/scatter.awk" <<'AWK'
BEGIN {
    compared["paired"]=3; recovery["paired"]=100/3
    ai["paired",1]=20; af["paired",1]=10; pose_row["paired",1]=2
    ai["paired",2]=5; af["paired",2]=25; pose_row["paired",2]=7
    ai["paired",3]=15; af["paired",3]=15; pose_row["paired",3]=9
    draw_pose_scatter("paired", scatter, 30)
    draw_pose_scatter("missing", missing, 30)
}
AWK
gawk -v scatter="$work/scatter.svg" -v missing="$work/no_pairs.svg" -f "$script_dir/streptavidin_pose_diagnostics.awk" -f "$work/scatter.awk" </dev/null
[[ $(grep -c 'class="pose-particle"' "$work/scatter.svg") == 3 ]]
grep -q 'data-particle-row="2" cx="315.000" cy="310.000".*fill="#0072b2"' "$work/scatter.svg"
grep -q 'data-particle-row="7" cx="135.000" cy="130.000".*fill="#d55e00"' "$work/scatter.svg"
grep -q 'data-particle-row="9" cx="255.000" cy="250.000".*fill="#777777"' "$work/scatter.svg"
grep -q 'no valid particle pairs' "$work/no_pairs.svg"
for angle in 5 10 15 20 25; do
    grep -q 'pose_angle_scatter_pose_error_'"$angle"'.svg' "$work/report/fragment.html"
    [[ $(grep -c 'class="pose-particle"' "$work/report/pose_angle_scatter_pose_error_$angle.svg") == 1 ]]
done
# Exercise native pose loading, active-row filtering and shared limits end to end.
# The independently ordered pairs would expose accidental percentile sorting.
printf 'e1=0 e2=0 e3=0 x=0 y=0 state=0\ne1=0 e2=0 e3=0 x=0 y=0 state=1\ne1=0 e2=0 e3=0 x=0 y=0 state=1\ne1=0 e2=0 e3=0 x=0 y=0 state=1\n' > "$work/run/preparation/original_poses.txt"
for angle in 5 10 15 20 25; do
    dir="$work/run/01_refine3D_auto_pose_error_$angle"
    initial=20
    [[ $angle != 25 ]] || initial=40
    printf 'e1=0 e2=0 e3=0 x=0 y=0 state=0\ne1=0 e2=0 e3=%s x=0 y=0 state=1\ne1=0 e2=0 e3=5 x=0 y=0 state=1\ne1=0 e2=0 e3=15 x=0 y=0 state=1\n' "$initial" > "$dir/initial/poses.txt"
    printf 'e1=0 e2=0 e3=0 x=0 y=0 state=0\ne1=0 e2=0 e3=10 x=0 y=0 state=1\ne1=0 e2=0 e3=25 x=0 y=0 state=1\ne1=0 e2=0 e3=15 x=0 y=0 state=1\n' > "$dir/final_poses.txt"
done
bash "$script_dir/streptavidin_pose_diagnostics.sh" "$work/run" "$work/paired" "$work/compare.sh" "$work/truth.mrc" > "$work/paired.log"
[[ $(wc -l < "$work/paired/pose_disagreements.csv") -eq 16 ]]
awk -F, 'NR>1 && ($2!=3 || $3!=0 || $4!=1 || $5!=0 || $6!=2) {exit 1} END {if (NR!=6) exit 1}' "$work/paired/joint_improvement.csv"
# One paired row worsens in every case; the inactive row is excluded.
awk -F, '
    NR>1 && ($1!=NR || $2!=5 || $3!=($1==3 ? 5 : 0)) {exit 1}
    END {if (NR!=4) exit 1}
' "$work/paired/particle_worsening.csv"
awk -F, '
    NR>1 && $2==0 && ($3!=1 || $4!=3 || $5!=1) {exit 1}
    NR>1 && $2>0 && ($4!=0 || $5!=0 || $6!="") {exit 1}
    END {if (NR!=36) exit 1}
' "$work/paired/starting_shift_recovery.csv"
grep -Fq '<td>5 / 5</td><td>1</td><td>33.3%</td>' "$work/paired/fragment.html"
grep -Fq 'href="../comparisons/run/diagnostics/particle_worsening.csv"' "$work/paired/fragment.html"
for angle in 5 10 15 20 25; do
    svg="$work/paired/pose_angle_scatter_pose_error_$angle.svg"
    [[ $(grep -c 'class="pose-particle"' "$svg") == 3 ]]
    # A 45-degree shared range gives eight SVG units per degree on both axes.
    cx=235
    initial=20
    if [[ $angle == 25 ]]; then cx=395; initial=40; fi
    grep -q 'data-particle-row="2" cx="'"$cx"'.000" cy="350.000".*fill="#0072b2".*Particle row 2: initial '"$initial"' deg, final 10 deg; closer' "$svg"
    grep -q 'data-particle-row="3" cx="115.000" cy="230.000".*fill="#d55e00".*Particle row 3: initial 5 deg, final 25 deg; farther' "$svg"
    grep -q 'data-particle-row="4" cx="195.000" cy="310.000".*fill="#777777".*Particle row 4: initial 15 deg, final 15 deg; unchanged' "$svg"
    grep -q 'text-anchor="end">45</text>' "$svg"
    grep -q 'text-anchor="middle">45</text>' "$svg"
done
gawk -F, 'NR>1 {expected=($1=="\"pose_error_25\"" ? 40 : 20); if(($2==2 && (($3-expected)^2>1e-10 || ($4-10)^2>1e-10)) || ($2==3 && (($3-5)^2>1e-10 || ($4-25)^2>1e-10)) || ($2==4 && (($3-15)^2>1e-10 || ($4-15)^2>1e-10)) || $2<2 || $2>4)exit 1}' "$work/paired/pose_disagreements.csv"
# A declared control participates in diagnostics and plots, while the
# matched-particle recovery cohort continues to cover only perturbed cases.
cp -R "$work/run" "$work/run_with_control"
printf 'unperturbed_control\tyes\n' >> "$work/run_with_control/inputs.tsv"
cp -R "$work/run_with_control/01_refine3D_auto_pose_error_5" \
    "$work/run_with_control/00_refine3D_auto_pose_error_0"
cp "$work/run_with_control/preparation/original_poses.txt" \
    "$work/run_with_control/00_refine3D_auto_pose_error_0/initial/poses.txt"
bash "$script_dir/streptavidin_pose_diagnostics.sh" "$work/run_with_control" "$work/control" "$work/compare.sh" "$work/truth.mrc" > "$work/control.log"
grep -Fq '"unperturbed_control",3,0,' "$work/control/shift_summary.csv"
grep -Fq '<td>unperturbed_control</td>' "$work/control/fragment.html"
[[ $(grep -c '<polyline ' "$work/control/internal_fsc.svg") == 12 ]]
[[ $(grep -c '<polyline ' "$work/control/final_reference_fsc.svg") == 6 ]]
cmp "$work/paired/particle_worsening.csv" "$work/control/particle_worsening.csv"
# The matched prior appears in the report and plots as a distinct arm.
printf 'pose_prior_10\tyes\n' >> "$work/run_with_control/inputs.tsv"
cp -R "$work/run_with_control/01_refine3D_auto_pose_error_10" \
    "$work/run_with_control/06_refine3D_auto_pose_error_10_prior"
printf '10\t3\t1\tPASS\t-\t-\t-\t-3\t10\n10\t3\t1\tFAIL\t-\t-\t-\t-3\t10_prior\n' > "$work/run_with_control/runs.tsv"
bash "$script_dir/streptavidin_pose_diagnostics.sh" "$work/run_with_control" "$work/prior" "$work/compare.sh" "$work/truth.mrc" > "$work/prior.log"
grep -Fq '<th>No prior</th><th>Pose prior</th>' "$work/prior/fragment.html"
grep -Fq 'Refinement status</th><td>PASS</td><td>FAIL</td>' "$work/prior/fragment.html"
grep -Fq 'Particles compared</th><td>3</td><td>Unavailable</td>' "$work/prior/fragment.html"
[[ $(grep -c '<polyline ' "$work/prior/final_reference_fsc.svg") == 7 ]]
cmp "$work/paired/particle_worsening.csv" "$work/prior/particle_worsening.csv"
# Native log fixtures cover measured, absent, endpoint, and inconsistent summaries.
truth_fsc_parser="$script_dir/streptavidin_truth_fsc.awk"
check_fsc() {
    local expected="$1" f05="$2" f143="$3" result
    shift 3
    {
        printf '>>> RESOLUTION AT FSC=0.500 DETERMINED TO: %s\n' "$f05"
        printf '>>> RESOLUTION AT FSC=0.143 DETERMINED TO: %s\n' "$f143"
        printf '>>> RESOLUTION: %s >>> CORRELATION: %s\n' "$@"
    } > "$work/truth_fsc.log"
    result=$(awk -v csv="$work/curve.csv" -f "$truth_fsc_parser" "$work/truth_fsc.log")
    [[ $result == "$expected" ]]
    [[ $(wc -l < "$work/curve.csv") -eq $(($#/2+1)) ]]
}
check_fsc '10|5|crossed|crossed|2' 10 5 10 0.9 5 0.4 2 0.10
check_fsc '|10|no_downward_crossing_in_sampled_range|crossed|2' 0 10 10 0.4 2 0.10
check_fsc '10||crossed|above_threshold_through_endpoint|2' 10 2 10 0.9 2 0.20
check_fsc '||no_downward_crossing_in_sampled_range|no_downward_crossing_in_sampled_range|2' 0 0 10 0.1 2 0.08
check_fsc '||above_threshold_through_endpoint|above_threshold_through_endpoint|2' 2 2 10 0.9 2 0.80
check_fsc '|5|unverified_native_resolution|crossed|2' 2 5 10 0.9 5 0.4 2 0.10
if printf '>>> RESOLUTION: ** >>> CORRELATION: 0.5\n' |
    awk -v csv="$work/invalid.csv" -f "$truth_fsc_parser"; then
    echo 'Malformed FSC output was accepted' >&2
    exit 1
fi
# One case loses optional diagnostics; independent pose/reference evidence survives.
log="$work/run/01_refine3D_auto_pose_error_5/LOG"
sed '/cFAR/d' "$log" > "$work/without-cfar.log"
mv "$work/without-cfar.log" "$log"
rm "$work/run/01_refine3D_auto_pose_error_5/BENCH/REFINE3D_BENCH_PART1.txt" "$work/run/01_refine3D_auto_pose_error_5/EXIT_CODE_JOB_1"
bash "$script_dir/streptavidin_pose_diagnostics.sh" "$work/run" "$work/partial" "$work/compare.sh" "$work/truth.mrc" > "$work/partial.log"
[[ $(cat "$work/partial/status.txt") == partial ]]
[[ $(wc -l < "$work/partial/pose_summary.csv") -eq 6 ]]
rg -q 'cFAR unavailable' "$work/partial/diagnostic_notices.csv"
# Missing evidence still produces identity, five case rows and placeholder figures.
mkdir -p "$work/streptavidin_pose_errors_fixture"
bash "$script_dir/streptavidin_pose_diagnostics.sh" "$work/streptavidin_pose_errors_fixture" "$work/missing" "$work/compare.sh" "$work/truth.mrc"
[[ $(cat "$work/missing/status.txt") == partial ]]
[[ $(wc -l < "$work/missing/particle_worsening.csv") -eq 1 ]]
grep -Fq 'Unavailable: no matched active particles across all perturbation cases.' "$work/missing/fragment.html"
[[ $(wc -l < "$work/missing/summary.csv") -eq 6 ]]
for angle in 5 10 15 20 25; do
    svg="$work/missing/pose_angle_scatter_pose_error_$angle.svg"
    grep -q 'no valid particle pairs' "$svg"
    ! grep -q 'class="pose-particle"' "$svg"
done
rg -q 'Run identity and timing' "$work/missing/fragment.html"
grep -Fq 'href="../comparisons/streptavidin_pose_errors_fixture/diagnostics/shift_summary.csv"' "$work/missing/fragment.html"
grep -Fq 'href="../comparisons/streptavidin_pose_errors_fixture/diagnostics/final_reference_fsc.svg"' "$work/missing/fragment.html"
echo 'Pose diagnostics shell/awk checks passed.'
