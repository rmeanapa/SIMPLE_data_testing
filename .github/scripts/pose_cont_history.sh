#!/usr/bin/env bash
# Read published Actions metrics and add the FSC history report.
set -euo pipefail
[[ $# == 1 ]] || { echo "Usage: $0 REPORT_SITE_DIRECTORY" >&2; exit 2; }
: "${GH_REPO:?Set GH_REPO to owner/repository}"
export GH_TOKEN=${GH_TOKEN:-${GITHUB_TOKEN:-}}
: "${GH_TOKEN:?Set GH_TOKEN or GITHUB_TOKEN to read Actions history}"
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
site=$(realpath -- "$1")
[[ -f $site/index.html ]] || { echo 'Current report is missing' >&2; exit 1; }
for target in "$site/index.html" "$site/reports/report_betagal_pose_cont.html"; do
    [[ ! -f $target ]] || grep -qF '<p>SIMPLE test run</p>' "$target" || {
        echo "Report insertion point missing: $target" >&2; exit 1;
    }
done
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
api_root="${GITHUB_API_URL:-https://api.github.com}/repos/$GH_REPO"
api_get() {
    # curl drops Authorization when GitHub redirects archive downloads to its
    # signed object-storage URL. Do not add --location-trusted here.
    curl --fail --silent --show-error --location \
        --header 'Accept: application/vnd.github+json' \
        --header "Authorization: Bearer $GH_TOKEN" \
        --header 'X-GitHub-Api-Version: 2022-11-28' "$@"
}
pages() {
    local url="$api_root/$1" headers body separator=''
    printf '['
    while [[ -n $url ]]; do
        headers=$(mktemp "$work/api-headers.XXXXXXXX") || return
        body=$(mktemp "$work/api-page.XXXXXXXX") || return
        api_get --dump-header "$headers" "$url" > "$body" || return
        jq -e 'type=="object"' "$body" >/dev/null || return
        printf '%s' "$separator"
        cat "$body"
        separator=,
        url=$(tr -d '\r' < "$headers" | awk '
            tolower($1)=="link:" {
                sub(/^[^:]*:[[:space:]]*/, "")
                count=split($0, links, ",")
                for (i=1; i<=count; i++) {
                    if (links[i] ~ /rel="next"/) {
                        sub(/^[[:space:]]*</, "", links[i])
                        sub(/>.*/, "", links[i])
                        print links[i]
                        exit
                    }
                }
            }
        ')
    done
    printf ']\n'
}
metrics_json() {
    jq -Rn '
        def positive: try (tonumber | isfinite and .>0) catch false;
        [inputs | split("\t") | select(.[0]=="default" or .[0]=="yes" or .[0]=="only") |
         select((.[1]|positive) or (.[2]|positive) or .[3]=="error") |
         {key:.[0],value:{fsc05:(.[1]|if positive then . else null end),
                         fsc0143:(.[2]|if positive then . else null end),
                         source:(.[3] // "log")}}] | from_entries' "$1"
}
# Stream only known members; never extract archive paths into the filesystem.
member() {
    local archive=$1 name=$2
    [[ $name != *[\\\*\?\[\]]* && $name != *[[:cntrl:]]* ]] || return 1
    unzip -p "$archive" "$name"
}
# Merge only measurements for the same attempt. An explicit error takes precedence.
merge_history() {
    jq --slurpfile updates "$1" '
        def positive: try (tonumber | isfinite and .>0) catch false;
        def metric($old; $new):
            if $new.source=="error" then $new
            elif $old.source=="error" then $old
            elif $old==null then $new
            elif $new==null then $old
            elif ($old.source // "log") != ($new.source // "log") then
                if $new.source=="final" then $new else $old end
            else ($old+$new) + {
                fsc05:(if $new.fsc05|positive then $new.fsc05 else $old.fsc05 end),
                fsc0143:(if $new.fsc0143|positive then $new.fsc0143 else $old.fsc0143 end)}
            end;
        reduce $updates[0][] as $row (.;
            ($row | "\(.id):\(.run_attempt)") as $key |
            .[$key] as $old |
            .[$key] = (($old // {}) + $row + {metrics:(
                reduce ["default","yes","only"][] as $arm ({};
                    metric($old.metrics[$arm]; $row.metrics[$arm]) as $m |
                    if $m==null then . else .[$arm]=$m end)
            )}))' "$work/records.json" > "$work/merged.json"
    mv -- "$work/merged.json" "$work/records.json"
}

pages 'actions/workflows/betagal_pose_cont_test.yml/runs?per_page=100' > "$work/run-pages.json"
jq '[.[].workflow_runs[]]' "$work/run-pages.json" > "$work/listed-runs.json"
# The run list includes active retries but only carries the latest attempt.
# Fetch earlier outcomes even when the latest attempt is still running.
jq -r '.[] | select(.run_attempt>1) | [.id,.run_attempt] | @tsv' "$work/listed-runs.json" > "$work/retried-runs"
: > "$work/earlier-attempts.jsonl"
while IFS=$'\t' read -r id latest; do
    for (( attempt=1; attempt<latest; attempt++ )); do
        if api_get "$api_root/actions/runs/$id/attempts/$attempt" > "$work/attempt.json" &&
           jq -ce --argjson id "$id" --argjson attempt "$attempt" \
               'select(.id==$id and .run_attempt==$attempt and .status=="completed")' \
               "$work/attempt.json" >> "$work/earlier-attempts.jsonl"; then
            continue
        fi
        echo "::warning::Cannot read Betagal workflow run $id attempt $attempt" >&2
    done
done < "$work/retried-runs"
jq --slurpfile earlier "$work/earlier-attempts.jsonl" '
    ([.[] | select(.status=="completed")] + $earlier) |
    map({id,run_number,run_attempt,created_at:(.run_started_at // .created_at),
                         head_sha,html_url,conclusion})' "$work/listed-runs.json" > "$work/runs.json"
printf '{}\n' > "$work/records.json"
jq -c '.[]' "$work/runs.json" > "$work/run-rows.jsonl"
while IFS= read -r row; do
    id=$(jq -r '.id' <<< "$row")
    attempt=$(jq -r '.run_attempt' <<< "$row")
    key="$id:$attempt"
    if ! jq -e --arg key "$key" '
        def positive: try (tonumber | isfinite and .>0) catch false;
        .[$key].metrics as $m |
        all(["default","yes","only"][]; . as $arm |
            $m[$arm].source=="error" or (($m[$arm].fsc05|positive) and ($m[$arm].fsc0143|positive)))
    ' "$work/records.json" >/dev/null; then
        if pages "actions/runs/$id/artifacts?per_page=100" > "$work/artifact-pages.json"; then
            jq -r '.[].artifacts[] | select(.expired==false and .name=="betagal_pose_cont-report-site") | .id' \
                "$work/artifact-pages.json" > "$work/report-ids"
            while IFS= read -r report; do
                if ! api_get "$api_root/actions/artifacts/$report/zip" > "$work/report.zip" ||
                   ! unzip -Z -1 "$work/report.zip" > "$work/members"; then
                    echo "::warning::Cannot read Betagal report archive for run $id attempt $attempt" >&2
                    continue
                fi
                if ! grep -qxF pose_cont_history.json "$work/members" ||
                   ! member "$work/report.zip" pose_cont_history.json > "$work/previous.json" ||
                   ! jq -e 'type=="object"' "$work/previous.json" >/dev/null; then
                    echo "::warning::Betagal report archive $report has no valid attempt identity" >&2
                    continue
                fi
                jq --slurpfile runs "$work/runs.json" '
                    . as $history |
                    [($history.successful_runs[]? | .conclusion //= "success"),
                     $history.other_completed_runs[]?,
                     ($history.current_run | select(.!=null) | . as $old |
                      ($runs[0][] | select(.id==$old.id and .run_attempt==$old.run_attempt)) as $run |
                      $old + $run)] |
                    map(select((.id|type)=="number" and (.run_attempt|type)=="number" and
                               (.created_at|type)=="string" and (.html_url|type)=="string"))
                ' "$work/previous.json" > "$work/updates.json"
                merge_history "$work/updates.json"
                if ! jq -e --argjson id "$id" --argjson attempt "$attempt" \
                    '.current_run | .id==$id and .run_attempt==$attempt' "$work/previous.json" >/dev/null; then
                    echo "::warning::Ignoring Betagal metrics from archive $report for a different attempt" >&2
                    continue
                fi
                if grep -qxF pose_cont_metrics.tsv "$work/members"; then
                    member "$work/report.zip" pose_cont_metrics.tsv > "$work/metrics.tsv"
                    metrics=$(metrics_json "$work/metrics.tsv")
                    row=$(jq -c --argjson metrics "$metrics" '.metrics=$metrics' <<< "$row")
                fi
                break
            done < "$work/report-ids"
        else echo "::warning::Cannot list Betagal artifacts for run $id attempt $attempt" >&2; fi
    fi
    jq '[.]' <<< "$row" > "$work/updates.json"
    merge_history "$work/updates.json"
done < "$work/run-rows.jsonl"

printf 'null\n' > "$work/current.json"
if [[ -n ${GITHUB_RUN_ID:-} ]]; then
    endpoint="actions/runs/$GITHUB_RUN_ID"
    if [[ -n ${GITHUB_RUN_ATTEMPT:-} ]]; then endpoint+="/attempts/$GITHUB_RUN_ATTEMPT"; fi
    api_get "$api_root/$endpoint" > "$work/current-run.json"
    current_metrics='{}'
    [[ ! -f $site/pose_cont_metrics.tsv ]] || current_metrics=$(metrics_json "$site/pose_cont_metrics.tsv")
    jq --argjson metrics "$current_metrics" \
        '{id,run_number,run_attempt,created_at:(.run_started_at // .created_at),head_sha,html_url,conclusion,metrics:$metrics}' \
        "$work/current-run.json" > "$work/current.json"
fi
jq -n --slurpfile records "$work/records.json" --slurpfile current "$work/current.json" '
    ($records[0] | [.[]]) as $runs |
    {successful_runs:[$runs[] | select(.conclusion=="success")],
     other_completed_runs:[$runs[] | select(.conclusion!="success")],
     current_run:$current[0]}' > "$site/pose_cont_history.json"
# Numeric graph input is sanitized here; text/URLs are escaped for HTML/SVG.
jq -r '
    def positive: try (tonumber | if isfinite and .>0 then . else null end) catch null;
    .current_run as $current |
    [ (.successful_runs[], .other_completed_runs[]) |
      select($current==null or .id!=$current.id or .run_attempt!=$current.run_attempt)] +
        (if $current==null then [] else [$current] end) |
    sort_by(.created_at,.run_number,.run_attempt)[-20:][] |
    [.run_number,.run_attempt,(.created_at|@html),(.head_sha[0:8]|@html),(.html_url|@html),
      (.created_at|fromdateiso8601),
      (.metrics.default.fsc05|positive),(.metrics.yes.fsc05|positive),(.metrics.only.fsc05|positive),
      (.metrics.default.fsc0143|positive),(.metrics.yes.fsc0143|positive),(.metrics.only.fsc0143|positive)] | @tsv' \
    "$site/pose_cont_history.json" > "$work/graph.tsv"
TZ=UTC LC_ALL=C awk -f "$script_dir/pose_cont_history.awk" "$work/graph.tsv" > "$site/pose_cont_fsc_history.svg"
{
    printf '%s\n' '<section id="pose-cont-history"><h2>Actions history</h2>' \
        '<p>This snapshot shows completed runs and the run that generated this page. Failed arms show an error when recorded. Missing FSC values appear as unavailable. The table shows the latest 10 runs and the plot shows the latest 20.</p>'
    jq -nr --arg repo "$GH_REPO" '"<p>See <a href=\"https://github.com/\($repo|@html)/actions/workflows/betagal_pose_cont_test.yml\">live workflow status in GitHub Actions</a> for later runs.</p>"'
    printf '%s\n' '<p>Resolution in Å (lower is better). The table identifies final-map FSC and older log estimates.</p>'
    printf '%s\n' '<p>Current comparison starts all arms from the same native solve3D project. Default uses refine3D_auto as shipped. Yes adds a Cartesian pass after each discrete iteration. Only uses refine3D_local refine=cont. Earlier runs passed an explicit starting volume and may use different SIMPLE defaults.</p>'
    cat "$site/pose_cont_fsc_history.svg"
    printf '%s\n' '<p><a href="pose_cont_fsc_history.svg" download>Download graph (SVG)</a> · <a href="pose_cont_history.json" download>Download full history (JSON)</a></p>' \
        '<div style="overflow-x:auto"><table><thead><tr><th>Run / attempt</th><th>Started (UTC)</th><th>Commit</th><th>Run outcome</th><th>Comparison</th><th>FSC=0.5 (Å)</th><th>FSC=0.143 (Å)</th><th>FSC source</th></tr></thead><tbody>'
    jq -r '
        def esc:tostring|@html;
        def show:if .==null or .=="" then "unavailable" else tostring end|@html;
        def source: if .source=="error" then "Arm failed"
                    elif .fsc05==null and .fsc0143==null then "—"
                    elif .source=="final" then "Final map" else "Run log" end;
        .current_run as $current |
        ([ (.successful_runs[], .other_completed_runs[]) |
          select($current==null or .id!=$current.id or .run_attempt!=$current.run_attempt)] +
          (if $current==null then [] else [$current] end) | sort_by(.created_at,.run_number,.run_attempt)|reverse|.[0:10]) as $rows |
        if ($rows|length)==0 then "<tr><td colspan=\"8\">No FSC results found.</td></tr>" else
        $rows[] as $row | ["default","yes","only"][] as $arm |
        $row.metrics[$arm] as $metrics |
        "<tr><td><a href=\"\($row.html_url|esc)\">#\($row.run_number|esc) / \($row.run_attempt|esc)</a></td><td>\($row.created_at|esc)</td><td>\($row.head_sha[0:8]|esc)</td><td>\(($row.conclusion // "report run")|esc)</td><td>\($arm)</td><td>\(if $metrics.source=="error" then "error" else ($metrics.fsc05|show) end)</td><td>\(if $metrics.source=="error" then "error" else ($metrics.fsc0143|show) end)</td><td>\($metrics|source)</td></tr>" end' "$site/pose_cont_history.json"
    printf '%s\n' '</tbody></table></div></section>'
} > "$work/fragment.html"
for target in "$site/index.html" "$site/reports/report_betagal_pose_cont.html"; do
    [[ -f $target ]] || continue
    fragment="$work/fragment.html"
    if [[ $target == */reports/* ]]; then
        sed -e 's|href="pose_cont_fsc_history.svg"|href="../pose_cont_fsc_history.svg"|g' \
            -e 's|href="pose_cont_history.json"|href="../pose_cont_history.json"|g' \
            "$fragment" > "$work/nested.html"
        fragment="$work/nested.html"
    fi
    awk -v fragment="$fragment" '
        /<section id="pose-cont-history">/ {skip=1}
        skip {if(/<\/section>/)skip=0;next}
        {marker="<p>SIMPLE test run</p>";position=index($0,marker);
         if(position && !inserted){print substr($0,1,position+length(marker)-1);
           while((getline line < fragment)>0)print line;close(fragment);inserted=1;
           print substr($0,position+length(marker));}else print}
    ' "$target" > "$work/document.html"
    cat "$work/document.html" > "$target"
done
printf 'Reported FSC history for %s completed Actions attempts\n' "$(jq 'length' "$work/records.json")"
