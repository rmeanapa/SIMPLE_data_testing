#!/usr/bin/env bash
# Offline test of build_simple.sh with a made-up SIMPLE repository, Slurm and Pixi.
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
build=$script_dir/build_simple.sh
work=$(mktemp -d); trap 'rm -rf -- "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export MOCK=$work SIMPLE_URL="file://$work/origin" SBATCH_CONSTRAINT='x6342|x6740P' SIMPLE_PIXI_RETRY=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset GITHUB_STEP_SUMMARY SIMPLE_REF SIMPLE_PATH SIMPLE_BUILD_CONSTRAINT
git init --quiet "$work/origin"; git -C "$work/origin" symbolic-ref HEAD refs/heads/master
release() {   # a commit whose build says which one it is
    printf 'echo "options $*"\n%s\nmkdir -p build/bin; cp "$(type -P true)" build/bin/simple_exec; echo %s > build/version\n' \
        "${2:-}" "$1" > "$work/origin/compile_clean.sh"
    git -C "$work/origin" add compile_clean.sh; git -C "$work/origin" commit --quiet -m "$1"
}
# Shell-function mocks work on runners whose /tmp is mounted noexec
sbatch() {
    printf '%s\n' "$*" >> "$MOCK/sbatch"; echo 4242
    local log=''
    while [[ $1 == --* ]]; do [[ $1 != --output=* ]] || log=${1#*=}; shift; done
    bash "$@" > "$log" 2>&1
}
scancel() { printf '%s\n' "$*" >> "$MOCK/scancel"; }
# xargs runs programs, not functions
xargs() { local id; while read -r id; do scancel "$id"; done; }
pixi() { local n; n=$(cat "$MOCK/races" 2>/dev/null || echo 0); (( n == 0 )) || { echo $((n-1)) > "$MOCK/races"; return 1; }; }
export -f sbatch scancel xargs pixi

release one
echo 2 > "$work/races"
bash "$build" "$work/ci/a" --exclude-tests > "$work/out" 2>&1 || fail "a good build was refused: $(cat "$work/out")"
[[ $(cat "$work/ci/a/build/version") == one ]] || fail 'not the first commit'
grep -q -- 'options --exclude-mlx --jobs [0-9]* --exclude-tests' "$work/ci/a/ci_build/build.log" || fail 'the options are lost'
grep -q -- '--wait .*--partition=norm' "$work/sbatch" || fail 'the build is not waited for'
grep -q -- '--constraint=x6342 ' "$work/sbatch" || fail 'the build may run on a newer CPU than the login node'
release two
bash "$build" "$work/ci/b" > /dev/null
[[ $(cat "$work/ci/b/build/version") == two && $(cat "$work/ci/a/build/version") == one ]] || fail 'two runs share a build'
[[ $(git -C "$work/ci/b" rev-parse HEAD) == $(git -C "$work/origin" rev-parse HEAD) ]] || fail 'not the newest commit'
echo 'ok: every run builds the newest commit, and a later run leaves an earlier build alone'
! bash "$build" "$work/ci/b" 2> "$work/err" || fail 'an existing directory was accepted'
grep -q 'every run builds its own' "$work/err" || fail 'refused for another reason'
! (unset SBATCH_CONSTRAINT; bash "$build" "$work/ci/c") 2> "$work/err" || fail 'accepted without a node type'
grep -q SBATCH_CONSTRAINT "$work/err" || fail 'refused for another reason'
release three 'echo "broken source" >&2; exit 3'
! bash "$build" "$work/ci/d" > "$work/out" 2>&1 || fail 'a failed build passed'
grep -q 'broken source' "$work/out" || fail 'the reason of a failed build is not shown'
release four 'exit 0'
! bash "$build" "$work/ci/e" > /dev/null 2>&1 || fail 'a build without simple_exec passed'
echo 9 > "$work/races"
release five
! bash "$build" "$work/ci/f" > /dev/null 2>&1 || fail 'a lasting Pixi failure passed'
rm "$work/races"
echo 'ok: refusals and failed builds stop the run'
printf 'snr005 77\n' > "$work/jobs.txt"
bash "$build" --remove "$work/ci/a" "$work/jobs.txt" > /dev/null
[[ ! -e $work/ci/a && -d $work/ci/b ]] || fail 'the wrong build was removed'
[[ $(tr '\n' ' ' < "$work/scancel") == '4242 77 ' ]] || fail 'the jobs were not cancelled'
mkdir "$work/ci/mine"; bash "$build" --remove "$work/ci/mine" > /dev/null
[[ -d $work/ci/mine ]] || fail 'removed a directory it did not make'
touch -t 202001010000 "$work/ci/mine" "$work/ci/b"
bash "$build" "$work/ci/g" > /dev/null
[[ -d $work/ci/mine && ! -e $work/ci/b && -x $work/ci/g/build/bin/simple_exec ]] || fail 'the old builds were not cleared correctly'
echo 'ok: only builds of this script are removed'
