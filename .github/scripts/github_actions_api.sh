#!/usr/bin/env bash
# Shared read-only GitHub Actions REST API calls.
actions_repository=${GH_REPO:-${GITHUB_REPOSITORY:-}}
actions_token=${GH_TOKEN:-${GITHUB_TOKEN:-}}
: "${actions_repository:?Set GITHUB_REPOSITORY or GH_REPO to owner/repository}"
: "${actions_token:?Set GITHUB_TOKEN or GH_TOKEN to read Actions artifacts and history}"
api_base=${GITHUB_API_URL:-https://api.github.com}
api_root="${api_base%/}/repos/$actions_repository"

api_get() {
    local url=$1
    shift
    if [[ $url != "${api_base%/}/"* ]]; then
        echo "Unexpected GitHub API origin: $url" >&2
        return 1
    fi
    # curl drops Authorization when redirected to the signed ZIP URL on
    # a different host. Keep --location-trusted disabled.
    curl --fail --silent --show-error --location \
        --header 'Accept: application/vnd.github+json' \
        --header @- --header 'X-GitHub-Api-Version: 2022-11-28' \
        "$@" "$url" <<< "Authorization: Bearer $actions_token"
}

# Print a JSON array containing the response object from each page.
api_pages() (
    local url="$api_root/$1" work headers body separator=''
    work=$(mktemp -d) || return
    trap 'rm -rf -- "$work"' EXIT
    headers="$work/headers"
    body="$work/page.json"
    printf '['
    while [[ -n $url ]]; do
        api_get "$url" --dump-header "$headers" > "$body" || return
        jq -e 'type == "object"' "$body" > /dev/null || return
        printf '%s' "$separator"
        cat "$body" || return
        separator=,
        url=$(awk '
            tolower($1) == "link:" {
                sub(/^[^:]*:[[:space:]]*/, "")
                count = split($0, links, ",")
                for (i = 1; i <= count; i++) {
                    if (links[i] ~ /rel="next"/) {
                        sub(/^[[:space:]]*</, "", links[i])
                        sub(/>.*/, "", links[i])
                        print links[i]
                        exit
                    }
                }
            }
        ' "$headers") || return
    done
    printf ']\n'
)
