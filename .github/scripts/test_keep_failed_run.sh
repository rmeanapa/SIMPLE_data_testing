#!/usr/bin/env bash
# Offline test of keep_failed_run.sh on made-up runs.
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
work=$(mktemp -d); trap 'rm -rf -- "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export FAILED_RUNS=$work/kept GITHUB_RUN_ID=7 GITHUB_RUN_ATTEMPT=1 JOB_STATUS=failure
keep() { bash "$script_dir/keep_failed_run.sh" "$@"; }
run=$work/run; site=$run/strep/site; solve=$run/strep/restart_01/1_solve3D
mkdir -p "$solve" "$site/maps"
for f in recvol_state01_stage01_pproc.mrc recvol_state01_stage02_pproc.mrc rec_final_state01.mrc ptcls_from_a.mrc notes.txt; do echo "$f" > "$solve/$f"; done
echo compared > "$site/maps/rec_final_state01.mrc"
echo '<!doctype html><title>t</title><h1>Streptavidin & co</h1><p>values</p>' > "$site/index.html"
keep strep "$site" "$run"/* "$run/missing" > "$work/out"
diff -r "$solve" "$work/kept/strep/7_1/strep/restart_01/1_solve3D" || fail 'files lost'
grep -q "co</h1>" "$site/index.html" && grep -q '<p>values</p>' "$site/index.html" || fail 'the report was damaged'
grep -q "<code>$work/kept/strep/7_1</code>" "$site/index.html" || fail 'the page does not show the folder'
grep -q '<code>strep/restart_01/1_solve3D</code> (3 volumes)' "$site/index.html" || fail 'the volumes are not listed'
grep -q '1 folders with volumes' "$site/index.html" || fail 'the maps of the report count as volumes of the run'
if keep strep "$site" "$run"/* > "$work/out" 2>&1; then fail 'kept files were overwritten'; fi
# No report: a page of its own. No volume: said so
GITHUB_RUN_ID=8; mkdir "$work/early"; echo ERROR > "$work/early/LOG"
keep strep "$work/new_site" "$work/early/LOG" > "$work/out"
grep -q '8_1</code>' "$work/new_site/index.html" && grep -q 'no volumes' "$work/new_site/index.html" || fail 'no page without a report'
# Nothing written: nothing done
GITHUB_RUN_ID=9; keep strep "$work/none" "$work/nothing"/* > "$work/out"
[[ ! -e $work/none && ! -e $work/kept/strep/9_1 ]] || fail 'something was kept of a run that wrote nothing'
# A job that succeeded keeps only the datasets that the page does not call passed, without their micrographs
GITHUB_RUN_ID=11 JOB_STATUS=success; data=$work/data
mkdir -p "$data/good" "$data/bad/2_motion_correct" "$data/bad/9_solve3D" "$work/two"; echo '<h1>Two</h1>' > "$work/two/index.html"
echo x | tee "$data/good/LOG" "$data/bad/LOG" "$data/bad/2_motion_correct/a_intg.mrc" "$data/bad/2_motion_correct/a.log" > "$data/bad/9_solve3D/recvol_state01.mrc"
printf 'dataset\tfsc05\tfsc0143\tstatus\ngood\t3\t3\tPASS\nbad\t9\t8\tFAIL\n' > "$work/two/fsc_summary.tsv"
keep two "$work/two" "$data"/* > "$work/out"
[[ ! -e $work/kept/two/11_1/good && -f $work/kept/two/11_1/bad/9_solve3D/recvol_state01.mrc && -f $work/kept/two/11_1/bad/2_motion_correct/a.log &&
   ! -e $work/kept/two/11_1/bad/2_motion_correct/a_intg.mrc ]] || fail "not the files of the failed dataset: $(cd "$work/kept/two/11_1"; find .)"
GITHUB_RUN_ID=12; sed 's/FAIL/PASS/' "$work/two/fsc_summary.tsv" > "$work/s"; mv "$work/s" "$work/two/fsc_summary.tsv"
keep two "$work/two" "$data"/* > "$work/out"; keep strep "$site" "$run"/* >> "$work/out"
[[ ! -e $work/kept/two/12_1 && ! -e $work/kept/strep/12_1 ]] || fail 'a good run was kept'
JOB_STATUS=failure
# A copy that fails is shown, and fails the step
GITHUB_RUN_ID=10
if [[ $(id -u) != 0 ]]; then
    chmod 000 "$solve/notes.txt"
    if keep strep "$work/part" "$run"/* > "$work/out" 2>&1; then fail 'an incomplete copy passed'; fi
    chmod 644 "$solve/notes.txt"
    grep -q 'copy is incomplete' "$work/part/index.html" || fail 'the page hides an incomplete copy'
fi
echo 'Keeping the files of a failed run: all checks passed.'
