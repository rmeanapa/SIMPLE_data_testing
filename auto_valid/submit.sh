#!/usr/bin/env bash
# Submit a consensus benchmark of SIMPLE to Slurm: CPU nodes against each GPU type, on the auto_valid datasets.
# Usage: submit.sh NEW_CAMPAIGN_DIRECTORY --source GIT_CHECKOUT_OR_GIT_ARCHIVE [options]
#   --source PATH       a Git checkout (its HEAD is exported; uncommitted work is not) or a `git archive` .tar[.gz]
#   --platforms "a b"   rows of platforms.tsv (default: all)
#   --sets "a b"        rows of sets.tsv (default: all)
#   --seeds "1 2 3"     random seeds, the same on every platform (default: 1 2 3)
#   --programs "a b"    solve3D (default: scored against the consensus poses) and/or solve2D (timing only)
#   --options "k=v ..." further solve3D keys for every run; they replace the same keys of sets.tsv
#   --ablations "a b"   rows of ablations.tsv (default: none): solve3D also without that part, on the same sets and seeds
#   --builds DIR        reuse the finished builds of another campaign (same platforms)
#   --data DIR          the packages (default: ~/elmlund/testing-datasets/auto_valid)
#   --time H:MM:SS      limit of one run (default: 12:00:00)
#   --gpu-time H:MM:SS  limit of one run, and of the build, on a GPU platform (default: --time; build 4:00:00)
#   --deadline HOURS    Slurm removes what cannot finish within HOURS from now; the report lists it as not run
#   --history FILE      results of earlier campaigns, read and updated: the page shows a dataset's last result where
#                       it was not run, and three days in a row without a run fail the report
#   --keep-failed DIR   where a failed run's files go, volumes of every stage included (default: CAMPAIGN/failed);
#                       below DIR each campaign has a folder of its own name
#   --wait              stay until the report is written; the exit status is the report's
#   --dry-run           write the campaign directory and print the jobs, submit nothing
# Returns at once without --wait. A last job writes CAMPAIGN/report/index.html; it fails if a run failed, or was not
# run on a platform that platforms.tsv requires.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
die() { echo "submit.sh: $*" >&2; exit 2; }
[[ $# -ge 1 && $1 != -* ]] || { sed -n '2,24p' "$0"; exit 2; }
campaign=$(realpath -m -- "$1"); shift
source='' platforms='' sets='' seeds='1 2 3' programs='solve3D' ablations='' options='' builds='' deadline='' history='' keep='' gpu_limit='' wait=no dry=no
data=$HOME/elmlund/testing-datasets/auto_valid limit=12:00:00
while (( $# )); do
    case $1 in --dry-run) dry=yes; shift; continue ;; --wait) wait=yes; shift; continue ;; esac
    [[ $# -ge 2 ]] || die "$1 needs a value"
    case $1 in
        --source) source=$2 ;; --platforms) platforms=$2 ;; --sets) sets=$2 ;; --seeds) seeds=$2 ;;
        --programs) programs=$2 ;; --options) options=$2 ;; --ablations) ablations=$2 ;; --builds) builds=$(realpath -- "$2") ;;
        --data) data=$2 ;; --time) limit=$2 ;; --deadline) deadline=$2 ;;
        --gpu-time) gpu_limit=$2 ;; --keep-failed) keep=$(realpath -m -- "$2") ;; --history) history=$(realpath -m -- "$2") ;; *) die "unknown option $1" ;;
    esac
    shift 2
done
[[ -z $deadline || $deadline =~ ^[1-9][0-9]*$ ]] || die '--deadline takes whole hours'
[[ ! -e $campaign ]] || die "$campaign exists: a campaign is never overwritten"
if [[ -n $keep ]]; then keep=$keep/${campaign##*/}; else keep=$campaign/failed; fi
[[ ! -e $keep ]] || die "$keep exists: kept runs are never overwritten"
[[ -n $source || -n $builds ]] || die 'give --source or --builds'
[[ $dry == yes ]] || command -v sbatch >/dev/null || die 'no sbatch here'
data=$(cd -- "$data" && pwd -P) || die 'no data directory'
row() { awk -F'\t' -v n="$2" '$1==n' "$here/$1"; }
names() { awk -F'\t' '!/^#/ && NF {print $1}' "$here/$1"; }
[[ -n $platforms ]] || platforms=$(names platforms.tsv)
[[ -n $sets ]] || sets=$(names sets.tsv)
for p in $platforms; do
    [[ -n $(row platforms.tsv "$p") ]] || die "no platform $p"
    [[ -z $builds || -f $builds/builds/$p/BUILD_OK ]] || die "no finished build of $p in $builds"
done
for s in $sets; do
    [[ -n $(row sets.tsv "$s") ]] || die "no set $s"
    IFS=$'\t' read -r _ project _ < <(row sets.tsv "$s")
    for f in "$project" particles.mrcs consensus_reference.txt ground_truth/rec_final_state01_fsc.tsv; do
        [[ -r $data/$s/$f ]] || die "cannot read $data/$s/$f"
    done
done
for s in $seeds; do [[ $s =~ ^[0-9]+$ ]] || die "bad seed $s"; done
for g in $programs; do [[ $g == solve3D || $g == solve2D ]] || die "bad program $g"; done
for a in $ablations; do
    [[ -n $(row ablations.tsv "$a") ]] || die "no ablation $a"
    [[ " $programs " == *' solve3D '* ]] || die 'an ablation needs the program solve3D to compare with'
done

mkdir -p "$campaign"/{logs,runs,report,scripts}
cp "$here"/{build.sh,run_one.sh,report.py} "$campaign/scripts/"
{ grep '^#' "$here/sets.tsv" || true; for s in $sets; do row sets.tsv "$s"; done; } > "$campaign/sets.tsv"
{ grep '^#' "$here/platforms.tsv" || true; for p in $platforms; do row platforms.tsv "$p"; done; } > "$campaign/platforms.tsv"
if [[ -n $builds ]]; then
    ln -s "$builds/builds" "$campaign/builds"
    commit=$(sed -n 's/^commit=//p' "$builds/campaign.txt")
else
    mkdir "$campaign/builds"
    if [[ -d $source ]]; then
        commit=$(git -C "$source" --no-optional-locks rev-parse HEAD)
        git -C "$source" --no-optional-locks archive HEAD | gzip > "$campaign/source.tar.gz"
    else
        cp -- "$source" "$campaign/source.tar.gz"
        # git archive records its commit in the tar header
        commit=$( { gzip -dcf "$campaign/source.tar.gz" || true; } | git get-tar-commit-id) || die "$source is no git archive"
    fi
fi
printf '%s\n' "commit=$commit" "data=$data" "options=$options" "seeds=$seeds" "keep=$keep" "submitted=$(date '+%F %T %Z')" > "$campaign/campaign.txt"
{ grep '^#' "$here/ablations.tsv"; for a in $ablations; do row ablations.tsv "$a"; done; } > "$campaign/ablations.tsv"
# runs.tsv: the planned runs; the program of an ablation is solve3D-<its name>.
# The report counts a planned run without a result as failed.
i=0
for p in $platforms; do for seed in $seeds; do for s in $sets; do for g in $programs; do
    i=$((i+1)); printf '%s\t%s\t%s\t%s\t%s\n' "$i" "$g" "$p" "$s" "$seed"
done; done
    for a in $ablations; do
        [[ $(row ablations.tsv "$a" | cut -f4) == "$p" ]] || continue
        for s in $sets; do i=$((i+1)); printf '%s\tsolve3D-%s\t%s\t%s\t%s\n' "$i" "$a" "$p" "$s" "$seed"; done
    done
done; done > "$campaign/runs.tsv"

submit() {
    if [[ $dry == yes ]]; then printf 'sbatch' >&2; printf ' %q' "$@" >&2; echo >&2; echo DRY
    else sbatch --parsable "$@"; fi
}
runs=()
jobs=()
until=()
[[ -z $deadline ]] || until=(--deadline="now+${deadline}hours")
for p in $platforms; do
    IFS=$'\t' read -r _ mlx partition constraint gres cpus mem max_jobs _ < <(row platforms.tsv "$p")
    where=(--partition="$partition" --nodes=1 --ntasks=1 --cpus-per-task="$cpus" --chdir="$campaign" ${until[@]+"${until[@]}"})
    [[ $constraint == - ]] || where+=(--constraint="$constraint")
    [[ $gres == - ]] || where+=(--gres="$gres")
    time=$limit build_time=4:00:00
    [[ $mlx == no || -z $gpu_limit ]] || time=$gpu_limit build_time=$gpu_limit
    after=()
    if [[ -z $builds ]]; then
        b=$(submit "${where[@]}" --mem=64G --time="$build_time" --job-name="av-build-$p" --output="$campaign/logs/build-$p-%j.log" \
            "$campaign/scripts/build.sh" "$campaign" "$p" "$mlx")
        echo "build $p $b" | tee -a "$campaign/jobs.txt"
        jobs+=("$b")
        after=(--dependency="afterok:$b" --kill-on-invalid-dep=yes)
    fi
    index=$(awk -F'\t' -v p="$p" '$3==p {printf "%s%s", c, $1; c=","}' "$campaign/runs.tsv")
    # --signal: a run at its limit gets 5 minutes to bring its logs back
    a=$(submit "${where[@]}" ${after[@]+"${after[@]}"} --mem="$mem" --time="$time" --signal=B:TERM@300 --job-name="av-$p" \
        --array="$index%$max_jobs" --output="$campaign/logs/run-$p-%A_%a.log" "$campaign/scripts/run_one.sh" "$campaign")
    echo "runs $p $a" | tee -a "$campaign/jobs.txt"
    runs+=("$a"); jobs+=("$a")
done
# slurm.txt tells the report which jobs never started.
# The wait: files a run has just written can take a while to show on another node
report=(--partition=norm --ntasks=1 --cpus-per-task=1 --mem=4G --time=0:30:00 --job-name=av-report --chdir="$campaign"
    --dependency="afterany:$(IFS=:; echo "${runs[*]}")" --output="$campaign/logs/report-%j.log"
    --wrap="sleep 120; sacct -X -n -P --array -j $(IFS=,; echo "${jobs[*]}") -o JobID,State,Start > slurm.txt; python3 -I scripts/report.py '$campaign' ${history:+'$history'}")
echo "$i runs of ${commit:0:9} in $campaign"
[[ $wait == no ]] || report=(--wait "${report[@]}")
# sbatch --wait prints the job's number at once and returns the job's exit status; pipefail passes it on
submit "${report[@]}" | while IFS= read -r r; do echo "report - $r" | tee -a "$campaign/jobs.txt"; done
