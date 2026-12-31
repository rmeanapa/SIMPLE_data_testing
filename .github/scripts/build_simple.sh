#!/usr/bin/env bash
# Build the newest SIMPLE for one workflow run, in a directory that only this run uses.
# Usage: build_simple.sh NEW_DIRECTORY [compile_clean.sh options]    clone, build in a Slurm job, wait
#        build_simple.sh --remove DIRECTORY [JOBS_FILE]              cancel what still runs, delete the build
# The build is NEW_DIRECTORY/build: give that to the tests as SIMPLE_PATH, and NEW_DIRECTORY to make_report.sh as
# SIMPLE_SOURCE_DIR, which puts this build's commit on the page. ~/SIMPLE is neither read nor changed.
# SIMPLE is compiled for the CPU it is built on: Xeon 6342, which is also the login node's, where the reports run it.
# The build runs on that and on the newer 6740P, not on the older 6150 nodes of norm. SBATCH_CONSTRAINT must therefore
# name the node types of the test jobs: sbatch applies it to every job that has no --constraint of its own.
# Optional environment: SIMPLE_REF (master), SIMPLE_URL, SIMPLE_BUILD_CONSTRAINT (x6342), SIMPLE_BUILD_PARTITION (norm),
# SIMPLE_BUILD_TIME (1:00:00).
set -euo pipefail
script=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/$(basename -- "${BASH_SOURCE[0]}")
die() { echo "build_simple.sh: $*" >&2; exit 2; }

compile() {   # in the Slurm job
    cd -- "$1"; shift
    export PATH="$HOME/.pixi/bin:$PATH" SIMPLE_PIXI_ENV=default
    unset SIMPLE_PATH
    # Builds that start together race to unpack a package into the shared Pixi cache. The loser stops, and goes on from
    # the winner's package at the next attempt.
    for attempt in 1 2 3 4 5 6 7 8; do
        pixi install --frozen --environment "$SIMPLE_PIXI_ENV" && break
        (( attempt < 8 )) || { echo 'pixi install failed 8 times' >&2; exit 1; }
        sleep "${SIMPLE_PIXI_RETRY:-$(( RANDOM % 10 + 5 ))}"
    done
    bash ./compile_clean.sh --exclude-mlx --jobs "${SLURM_CPUS_PER_TASK:-8}" "$@"
}

remove() {
    local dir=$1 jobs=${2:-}
    # Only a directory this script made
    [[ -f $dir/ci_build/made_by_build_simple ]] || { echo "No build to remove in $dir"; return 0; }
    for file in "$dir/ci_build/jobs.txt" "$jobs"; do   # a cancelled workflow leaves its jobs running
        [[ -n $file && -f $file ]] || continue
        awk '{print $NF}' "$file" | xargs -r scancel || true
    done
    rm -rf -- "$dir"
    echo "Removed $dir"
}

case ${1:-} in
    --compile) shift; compile "$@"; exit ;;
    --remove) [[ $# == 2 || $# == 3 ]] || die '--remove DIRECTORY [JOBS_FILE]'; shift; remove "$@"; exit ;;
    ''|-*) sed -n '2,12p' "$script" >&2; exit 2 ;;
esac
[[ ! -e $1 ]] || die "$1 exists: every run builds its own"
[[ -n ${SBATCH_CONSTRAINT:-} ]] || die 'set SBATCH_CONSTRAINT to the node types of the test jobs'
mkdir -p -- "$(dirname -- "$1")"
dir=$(cd -- "$(dirname -- "$1")" && pwd -P)/$(basename -- "$1"); shift
# What a runner that died left behind. A workflow run ends within a day
for old in $(find "$(dirname -- "$dir")" -mindepth 1 -maxdepth 1 -type d -mtime +3); do remove "$old"; done
git clone --quiet --depth 1 --branch "${SIMPLE_REF:-master}" "${SIMPLE_URL:-https://github.com/hael/SIMPLE-Cryo.git}" "$dir"
mkdir "$dir/ci_build"
touch "$dir/ci_build/made_by_build_simple"
commit=$(git -C "$dir" log -1 --format='%H %cd')
echo "Building SIMPLE $commit in $dir"
[[ -z ${GITHUB_STEP_SUMMARY:-} ]] || echo "SIMPLE \`${commit%% *}\`, built for this run" >> "$GITHUB_STEP_SUMMARY"
# sbatch --wait prints the job's number at once and returns the job's exit status; pipefail passes it on
if ! sbatch --wait --parsable --partition="${SIMPLE_BUILD_PARTITION:-norm}" --constraint="${SIMPLE_BUILD_CONSTRAINT:-x6342}" --nodes=1 --ntasks=1 --cpus-per-task=16 \
        --mem=64G --time="${SIMPLE_BUILD_TIME:-1:00:00}" --job-name=simple-build --output="$dir/ci_build/build.log" \
        "$script" --compile "$dir" "$@" | tee "$dir/ci_build/jobs.txt" || [[ ! -x $dir/build/bin/simple_exec ]]; then
    echo "The build failed. The end of $dir/ci_build/build.log:" >&2
    tail -n 60 "$dir/ci_build/build.log" >&2 || true
    exit 1
fi
echo "Built $dir/build"
