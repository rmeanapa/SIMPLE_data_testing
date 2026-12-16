#!/usr/bin/env bash
# Offline Actions fixtures: pagination, published metrics, reruns, SVG gaps.
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$work/site/reports" "$work/report"
printf '%s\n' '<html><p>SIMPLE test run</p></html>' > "$work/site/index.html"
cp "$work/site/index.html" "$work/site/reports/report_betagal_pose_cont.html"
row() {
    jq -cn --argjson id "$1" --argjson attempt "$2" --arg date "$3" \
        '{id:$id,run_number:$id,run_attempt:$attempt,created_at:$date,head_sha:"abcdef123456",
          conclusion:"success",status:"completed",html_url:("https://example.test/runs/"+($id|tostring)+"?a=1&b=2")}'
}
row 101 1 2026-10-27T00:00:00Z > "$work/run101.json"
row 102 2 2026-10-28T00:00:00Z > "$work/run102.json"
row 102 1 2026-10-27T12:00:00Z | jq '.conclusion="failure"' > "$work/run102-attempt1.json"
row 104 1 2026-10-28T08:00:00Z | jq '.conclusion="failure"' > "$work/run104.json"
row 103 1 2026-10-28T12:00:00Z > "$work/run103.json"
row 200 1 2026-10-29T00:00:00Z | jq ' .conclusion=null ' > "$work/current.json"
jq -n --slurpfile a "$work/run101.json" '{workflow_runs:$a}' > "$work/runs-1.json"
jq -n --slurpfile b "$work/run102.json" --slurpfile c "$work/run103.json" \
    --slurpfile d "$work/run104.json" '{workflow_runs:($b+$d+$c)}' > "$work/runs-2.json"
jq -n --slurpfile candidate "$work/run101.json" \
    '{successful_runs:[{id:90,run_number:90,run_attempt:1,created_at:"2026-10-26T00:00:00Z",
       head_sha:"old12345",html_url:"https://example.test/90",metrics:{default:{fsc05:"6",fsc0143:"5"}}},
      {id:104,run_number:104,run_attempt:1,created_at:"2026-10-28T08:00:00Z",head_sha:"abcdef123456",
        html_url:"https://example.test/runs/104",metrics:{default:{fsc05:"4"},yes:{fsc05:"5"},only:{fsc05:"6"}}}],
      current_run:($candidate[0]+{metrics:{default:{fsc05:"9",fsc0143:"3"}}})}' > "$work/report/pose_cont_history.json"
printf 'arm\tfsc05\tfsc0143\ndefault\t4\t\nyes\t5\t4\nonly\t6\t5\n' > "$work/report/pose_cont_metrics.tsv"
(cd "$work/report" && zip -q "$work/11.zip" pose_cont_history.json pose_cont_metrics.tsv)
mkdir "$work/stale" "$work/failed"
jq '{current_run:.}' "$work/run102-attempt1.json" > "$work/stale/pose_cont_history.json"
printf 'arm\tfsc05\tfsc0143\tsource\ndefault\t99\t98\tfinal\n' > "$work/stale/pose_cont_metrics.tsv"
(cd "$work/stale" && zip -q "$work/14.zip" pose_cont_history.json pose_cont_metrics.tsv)
jq '{current_run:(.conclusion=null)}' "$work/run104.json" > "$work/failed/pose_cont_history.json"
printf 'arm\tfsc05\tfsc0143\tsource\ndefault\t\t3\nyes\t\t\terror\nonly\t\t5\n' > "$work/failed/pose_cont_metrics.tsv"
(cd "$work/failed" && zip -q "$work/15.zip" pose_cont_history.json pose_cont_metrics.tsv)
printf corrupt > "$work/13.zip"
printf 'arm\tfsc05\tfsc0143\tsource\ndefault\t3\t2.5\tfinal\nyes\t\t\terror\nonly\t4\t3.5\tfinal\n' > "$work/site/pose_cont_metrics.tsv"
export MOCK_GITHUB="$work" GH_REPO=example/testing GH_TOKEN=fixture GITHUB_RUN_ID=200 GITHUB_RUN_ATTEMPT=1
# Exported functions work even when /tmp is mounted noexec. The gh stub makes
# this test fail if the history helper regains a GitHub CLI dependency.
gh() { echo 'gh must not be called' >&2; return 127; }
curl() {
    local headers='' endpoint=${!#}
    while [[ $# -gt 0 ]]; do
        if [[ $1 == --dump-header ]]; then headers=$2; shift 2; else shift; fi
    done
    [[ -z $headers ]] || : > "$headers"
    case $endpoint in
        */actions/workflows/*/runs\?*)
            if [[ $endpoint == *page=2* ]]; then
                cat "$MOCK_GITHUB/runs-2.json"
            else
                printf 'Link: <%s/actions/workflows/betagal_pose_cont_test.yml/runs?per_page=100&page=2>; rel="next"\r\n' \
                    'https://api.github.com/repos/example/testing' > "$headers"
                cat "$MOCK_GITHUB/runs-1.json"
            fi;;
        */actions/runs/101/artifacts\?*) printf '{"artifacts":[{"id":11,"name":"betagal_pose_cont-report-site","expired":false}]}\n';;
        */actions/runs/102/artifacts\?*)
            if [[ $endpoint == *page=2* ]]; then
                printf '{"artifacts":[{"id":14,"name":"betagal_pose_cont-report-site","expired":false},{"id":12,"name":"betagal_pose_cont-legacy","expired":false}]}\n'
            else
                printf 'Link: <%s/actions/runs/102/artifacts?per_page=100&page=2>; rel="next"\r\n' \
                    'https://api.github.com/repos/example/testing' > "$headers"
                printf '{"artifacts":[]}\n'
            fi;;
        */actions/runs/102/attempts/1) cat "$MOCK_GITHUB/run102-attempt1.json";;
        */actions/runs/104/artifacts\?*) printf '{"artifacts":[{"id":15,"name":"betagal_pose_cont-report-site","expired":false}]}\n';;
        */actions/runs/103/artifacts\?*) printf '{"artifacts":[{"id":13,"name":"betagal_pose_cont-report-site","expired":false}]}\n';;
        */actions/artifacts/11/zip) cat "$MOCK_GITHUB/11.zip";;
        */actions/artifacts/12/zip) echo "Raw artifact must not be downloaded" >> "$MOCK_GITHUB/raw-downloads"; return 1;;
        */actions/artifacts/15/zip) cat "$MOCK_GITHUB/15.zip";;
        */actions/artifacts/14/zip) cat "$MOCK_GITHUB/14.zip";;
        */actions/artifacts/13/zip) cat "$MOCK_GITHUB/13.zip";;
        */actions/runs/200/attempts/1) cat "$MOCK_GITHUB/current.json";;
        *) echo "Unexpected API request: $*" >&2; return 1;;
    esac
}
export -f gh curl
bash "$script_dir/pose_cont_history.sh" "$work/site" > "$work/history.log" 2>&1 || { cat "$work/history.log"; fail 'History helper failed'; }
jq -e '(.successful_runs|length)==4 and .current_run.id==200 and .current_run.metrics.yes=={fsc05:null,fsc0143:null,source:"error"} and
    ([.successful_runs[]|select(.id==101)][0].metrics.default | .fsc05=="4" and .fsc0143=="3") and
    ([.other_completed_runs[]|select(.id==102)][0] | .run_attempt==1 and .metrics.default.fsc05=="99") and
    ([.other_completed_runs[]|select(.id==104)][0] |
      .conclusion=="failure" and .metrics.yes.source=="error" and
      .metrics.default.fsc05=="4" and .metrics.default.fsc0143=="3") and
    ([.successful_runs[]|select(.id==102)][0] | .run_attempt==2 and .metrics=={}) and
    ([.successful_runs[]|select(.id==90)]|length)==1' "$work/site/pose_cont_history.json" >/dev/null
grep -q '::warning::Cannot read Betagal report archive for run 103 attempt 1' "$work/history.log"
grep -q '<td>Final map</td>' "$work/site/index.html"
grep -q '<td>error</td><td>error</td><td>Arm failed</td>' "$work/site/index.html"
grep -q 'live workflow status in GitHub Actions' "$work/site/index.html"
[[ ! -e "$work/raw-downloads" ]] || fail 'History tried to backfill from a raw artifact'
grep -q '&amp;b=2' "$work/site/pose_cont_fsc_history.svg"
grep -q 'href="../pose_cont_fsc_history.svg"' "$work/site/reports/report_betagal_pose_cont.html"
grep -q 'Ignoring Betagal metrics from archive 14 for a different attempt' "$work/history.log"
grep -q '<td>failure</td><td>yes</td><td>error</td>' "$work/site/index.html"
grep -q '<td>success</td><td>default</td><td>unavailable</td>' "$work/site/index.html"
[[ $(grep -c '<tr><td>' "$work/site/index.html") == 21 ]] || fail 'History table lost runs'
# Adding history again must replace the section, rather than duplicate it.
bash "$script_dir/pose_cont_history.sh" "$work/site" > "$work/repeat.log" 2>&1
[[ $(grep -c '<section id="pose-cont-history">' "$work/site/index.html") == 1 ]] || fail 'Repeated history duplicated'
# An in-progress retry exposes earlier completed attempts, even on another run's page.
jq '.status="in_progress" | .conclusion=null' "$work/run102.json" > "$work/run102-active.json"
jq --slurpfile a "$work/run102-active.json" '.workflow_runs[0]=$a[0]' \
    "$work/runs-2.json" > "$work/runs-active.json"
mv "$work/runs-active.json" "$work/runs-2.json"
bash "$script_dir/pose_cont_history.sh" "$work/site" > "$work/active.log" 2>&1 || { cat "$work/active.log"; fail 'Active retry history failed'; }
jq -e '
    [.other_completed_runs[] | select(.id==102)] as $attempts |
    ($attempts|length)==1 and
    ($attempts[0] | .run_attempt==1 and .conclusion=="failure" and .metrics.default.fsc05=="99") and
    ([.successful_runs[] | select(.id==102)]|length)==0 and .current_run.id==200
' "$work/site/pose_cont_history.json" >/dev/null
grep -q '/runs/102?a=1\&amp;b=2">#102 / 1</a>.*<td>failure</td>' "$work/site/index.html"
! grep -q '>#102 / 2</a>' "$work/site/index.html"
# No successful runs and no current Actions ID still produce a valid empty graph.
printf '{"workflow_runs":[]}\n' > "$work/runs-1.json"
printf '{"workflow_runs":[]}\n' > "$work/runs-2.json"
mkdir "$work/empty"
printf '<html><p>SIMPLE test run</p></html>\n' > "$work/empty/index.html"
env -u GITHUB_RUN_ID bash -c 'bash "$1" "$2"' fixture "$script_dir/pose_cont_history.sh" "$work/empty" > "$work/empty.log" 2>&1
jq -e '.successful_runs==[] and .current_run==null' "$work/empty/pose_cont_history.json" >/dev/null
grep -q 'No FSC values available' "$work/empty/pose_cont_fsc_history.svg"
grep -q 'No FSC results found' "$work/empty/index.html"
# Check native cutoff states, legacy measured crossings, and Nyquist placeholders.
metrics_root="$work/betagal_pose_cont"
for arm in default yes only; do mkdir -p "$metrics_root/01_refine3D_auto_pose_cont_$arm"; done
cat > "$metrics_root/01_refine3D_auto_pose_cont_default/rec_final_state01_fsc.tsv" <<'FSC'
# automsk_FSC0.500=absent NA
# automsk_FSC0.143=crossed 3.250000000E+00
FSC
cat > "$metrics_root/01_refine3D_auto_pose_cont_yes/RESOLUTION_FINAL_STATE01" <<'FSC'
>>> RESOLUTION: 4.00 >>> CORRELATION: 0.700
>>> RESOLUTION: 3.00 >>> CORRELATION: 0.400
>>> RESOLUTION: 2.00 >>> CORRELATION: 0.200
>>> RESOLUTION AT FSC=0.500 DETERMINED TO: 4.00
>>> RESOLUTION AT FSC=0.143 DETERMINED TO: 2.00
FSC
: > "$metrics_root/01_refine3D_auto_pose_cont_yes/rec_final_state01_fsc.tsv"
cat > "$metrics_root/01_refine3D_auto_pose_cont_only/rec_final_state01_fsc.tsv" <<'FSC'
# automsk_FSC0.500=through_nyquist 2.000000000E+00
# automsk_FSC0.143=absent NA
FSC
printf 'arm\tfsc05\tfsc0143\tsource\ndefault\t\t3.250000000E+00\tfinal\nyes\t4.00\t\tfinal\nonly\t\t\tfinal\n' > "$work/expected.tsv"
bash "$script_dir/../../make_report.sh" --pose-cont-metrics "$metrics_root" > "$work/actual.tsv"
diff -u "$work/expected.tsv" "$work/actual.tsv"

# Current final half-map delivery uses FSC headers without the automsk_ prefix.
cat > "$metrics_root/01_refine3D_auto_pose_cont_default/rec_final_state01_fsc.tsv" <<'FSC'
# FSC0.500=crossed   3.869767189E+00
# FSC0.143=crossed   3.361616135E+00
FSC
cat > "$metrics_root/01_refine3D_auto_pose_cont_only/rec_final_state01_fsc.tsv" <<'FSC'
# FSC0.500=through_nyquist 2.000000000E+00
# FSC0.143=absent NA
FSC
printf 'arm\tfsc05\tfsc0143\tsource\ndefault\t3.869767189E+00\t3.361616135E+00\tfinal\nyes\t4.00\t\tfinal\nonly\t\t\tfinal\n' > "$work/expected.tsv"
bash "$script_dir/../../make_report.sh" --pose-cont-metrics "$metrics_root" > "$work/actual.tsv"
diff -u "$work/expected.tsv" "$work/actual.tsv"

# Exercise the actual campaign guard with native, legacy and empty FSC files.
filetab_movs.pl() { :; }
simple_exec() {
    case $1 in
        prg=solve3D)
            mkdir 9_solve3D
            printf 'project\n' > 9_solve3D/betagal.simple
            printf 'SIMPLE_SOLVE3D NORMAL STOP\n' ;;
        prg=refine3D_local) return 1 ;;
        prg=refine3D_auto)
            [[ " $* " != *' pose_cont=yes '* ]] || return 1
            case $PWD in
                *_default) printf '# automsk_FSC0.143=crossed 3.25\n' > rec_final_state01_fsc.tsv ;;
                *_yes)
                    [[ " $* " == *' prob_neigh_mode=geom '* ]] || return 1
                    printf 'RESOLUTION AT FSC=0.143 DETERMINED TO: 3.25\n' > RESOLUTION_FINAL_STATE01 ;;
                *_only)
                    [[ " $* " == *' refine=cont '* ]] || return 1
                    if [[ ${MOCK_EMPTY_FSC:-no} == yes ]]; then
                        : > rec_final_state01_fsc.tsv
                    else
                        printf '# automsk_FSC0.143=absent NA\n' > rec_final_state01_fsc.tsv
                    fi ;;
            esac ;;
    esac
}
filetab_mrc.pl() { :; }
export -f simple_exec filetab_movs.pl filetab_mrc.pl
mkdir "$work/valid-campaign" "$work/missing-fsc"
(cd "$work/valid-campaign" && bash "$script_dir/../../betagal_pose_cont.sh")
for status in "$work/valid-campaign"/betagal_pose_cont/*_pose_cont_*/ARM_STATUS; do
    [[ $(<"$status") == complete ]] || fail 'An arm with an FSC file failed'
done
if (cd "$work/missing-fsc" && MOCK_EMPTY_FSC=yes bash "$script_dir/../../betagal_pose_cont.sh") > "$work/campaign.log" 2>&1; then
    fail 'Campaign accepted an empty FSC file'
fi
grep -q 'produced no final FSC report' "$work/campaign.log"
[[ $(<"$work/missing-fsc/betagal_pose_cont/12_refine3D_auto_pose_cont_only/ARM_STATUS") == error ]] || fail 'Missing FSC arm was not marked as failed'
echo 'Pose history and campaign FSC checks passed.'
