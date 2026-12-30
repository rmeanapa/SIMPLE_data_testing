#!/usr/bin/env bash
# Restore the newest independent reports before a serialized Pages deployment.
set -euo pipefail
[[ $# -ge 1 && $# -le 2 ]] || { echo "Usage: $0 SITE [SKIP_SLUG|--main-only]" >&2; exit 2; }
site=$1
skip=${2:-}
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
. "$script_dir/github_actions_api.sh"
peers=(streptavidin betagal_pose_cont streptavidin_pose_errors topk_comparison snr005_nightly auto_valid)
slugs=(main "${peers[@]}")
if [[ $skip == --main-only ]]; then slugs=(main); fi
mkdir -p "$site"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# Search all pages: a retained report may be older than the first 100 artifacts.
api_pages 'actions/artifacts?per_page=100' > "$work/artifacts.json"
for slug in "${slugs[@]}"; do
    [[ $slug != "$skip" ]] || continue
    artifact_ids=$(jq -r --arg slug "$slug" '
        [.[].artifacts[] | select(.expired == false) |
         select(if $slug == "main" then (.name | startswith("simple-data-sets-report-"))
                else .name == ($slug + "-report-site") end)] |
        sort_by([.created_at, .id]) | reverse | .[].id' "$work/artifacts.json")
    if [[ -z $artifact_ids ]]; then
        echo "No retained report artifact for $slug" >&2
        if [[ $skip == --main-only ]]; then exit 1; fi
        continue
    fi
    downloaded=false
    while IFS= read -r artifact; do
        echo "Restoring $slug report from artifact $artifact"
        if http_code=$(api_get "$api_root/actions/artifacts/$artifact/zip" \
            --output "$work/report.zip" --write-out '%{http_code}'); then
            downloaded=true
            break
        fi
        case $http_code in
            404|410) echo "::warning::Report artifact $artifact for $slug is unavailable (HTTP $http_code)" >&2 ;;
            *) echo "Could not download $slug report artifact $artifact (HTTP $http_code)" >&2; exit 1 ;;
        esac
    done <<< "$artifact_ids"
    if [[ $downloaded == false ]]; then
        echo "No downloadable report artifact for $slug" >&2
        exit 1
    fi
    target="$site/$slug"
    if [[ $slug == main ]]; then
        target=$site
    else
        rm -rf "$target"
    fi
    bash "$script_dir/package_report_site.sh" "$work/report.zip" "$target"
done
if [[ ! -f "$site/index.html" ]]; then
    # First deployment may have independent reports before a main report exists.
    printf '%s\n' '<!doctype html><html lang="en"><meta charset="utf-8"><title>SIMPLE reports</title><h1>SIMPLE reports</h1><ul>' > "$site/index.html"
    for slug in "${peers[@]}"; do
        if [[ -f "$site/$slug/index.html" || $slug == "$skip" ]]; then
            printf '<li><a href="%s/">%s</a></li>\n' "$slug" "$slug" >> "$site/index.html"
        fi
    done
    printf '%s\n' '</ul></html>' >> "$site/index.html"
fi
