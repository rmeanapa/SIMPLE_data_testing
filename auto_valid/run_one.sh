#!/usr/bin/env bash
# Array job: one run of runs.tsv on the node's own disk; its logs and results come back to the campaign.
# result.txt holds key=value lines. It is written on every exit, so a failed run is reported as one.
set -uo pipefail
campaign=$1
id=${SLURM_ARRAY_TASK_ID:?}
IFS=$'\t' read -r _ program platform set seed < <(awk -F'\t' -v i="$id" '$1==i' "$campaign/runs.tsv")
IFS=$'\t' read -r _ mlx _ _ _ cpus _ < <(awk -F'\t' -v n="$platform" '$1==n' "$campaign/platforms.tsv")
IFS=$'\t' read -r _ project old_root pgrp mskdiam ncls _ < <(awk -F'\t' -v n="$set" '$1==n' "$campaign/sets.tsv")
data=$(sed -n 's/^data=//p' "$campaign/campaign.txt")
options="$(awk -F'\t' -v n="$set" '$1==n && $13!="-" {print $13}' "$campaign/sets.tsv") $(sed -n 's/^options=//p' "$campaign/campaign.txt")"
name=$program program=${program%%-*}          # solve3D-<ablation> is solve3D with that ablation's options
[[ $name == "$program" ]] || options+=" $(awk -F'\t' -v n="${name#*-}" '$1==n {print $3}' "$campaign/ablations.tsv")"
# The dataset's options, then the campaign's, then the ablation's: the last value of a key counts, and each key is given once
options=$(tr -s ' ' '\n' <<< "$options" | awk -F= 'NF {if (!($1 in v)) k[++n]=$1; v[$1]=$0} END {for (i=1; i<=n; i++) printf "%s ", v[k[i]]}')
out=$campaign/runs/$name/$platform/${set}_s$seed
keep=$(sed -n 's/^keep=//p' "$campaign/campaign.txt")/$name/$platform/${set}_s$seed
rm -rf -- "$out" "$keep"; mkdir -p "$out"          # a requeued task starts afresh
work='' watch='' smi='' child='' status=setup
note() { printf '%s=%s\n' "$1" "$2" >> "$out/result.txt"; }
finish() {
    trap - EXIT TERM INT
    [[ -z $child ]] || { kill "$child"; wait "$child"; } 2>/dev/null
    [[ -z $watch ]] || { kill "$watch"; wait "$watch"; } 2>/dev/null
    [[ -z $smi ]] || { kill "$smi"; wait "$smi"; } 2>/dev/null
    if [[ -n $work ]]; then
        cd "$work" || true
        cp -f ./*.log memory.txt nvidia.csv "$out/" 2>/dev/null
        local d; d=$(ls -d ./*_"$program" 2>/dev/null | head -1)
        if [[ -n $d ]]; then
            cp -rf "$d/BENCH" "$out/" 2>/dev/null
            cp -f "$d"/{rec_final_state01_fsc.tsv,rec_final_state01.mrc,rec_final_state01_mask.mrc,classdoc_ranked.txt,frcs.bin,stage1_starts.txt} "$out/" 2>/dev/null
        fi
        find . -maxdepth 2 -name 'consensus_agreement*.csv' -exec cp -f {} "$out/" \;
        if [[ $status != ok ]]; then   # the workers' own logs say why; the end of each is enough
            find . -path ./data -prune -o -type f \( -name '*.log' -o -name 'RESIDENT*' -o -name '*OUTPUT*' -o -name 'SIMPLE_SUBPROC*' \) \
                -print | head -200 | while IFS= read -r f; do
                mkdir -p "$out/failed_logs/$(dirname "$f")"; tail -c 200000 "$f" > "$out/failed_logs/$f"
            done
        fi
    fi
    note status "$status"
    if [[ -n $work ]]; then
        # What the report will call failed, a missed limit too, keeps all its files but the copy of the package.
        # No answer from the report counts as failed.
        if [[ $(python3 -I "$campaign/scripts/report.py" --judge "$campaign" "$id") != ok ]]; then
            if mkdir -p "$keep" && find "$work" -mindepth 1 -maxdepth 1 ! -name data -exec cp -a -t "$keep" {} + && chmod -R g+rX "$keep"; then
                note kept "$keep"
            else
                note kept "incomplete, copying failed: $keep"
            fi
        fi
        cd /; rm -rf -- "$work"
    fi
    [[ $status == ok ]] || { echo "run $id ($name $platform $set seed $seed): $status" >&2; exit 1; }
    exit 0
}
fail() { status=$1; finish; }
trap finish EXIT
trap 'status="killed in $status (time limit or cancelled)"; finish' TERM INT

build=$campaign/builds/$platform
note host "$(hostname)"; note job "${SLURM_JOB_ID:-}"
note cpu "$(sed -n 's/^model name[^:]*: *//p' /proc/cpuinfo | head -1)"; note cores "$(nproc)"
missing=$(comm -23 "$build/cpu_flags.txt" <(grep -m1 '^flags' /proc/cpuinfo | tr ' ' '\n' | sort) | tr '\n' ' ')
[[ -z $missing ]] || fail "this node lacks the build's CPU instructions: $missing"
[[ $(nproc) == "$cpus" ]] || fail "the job has $(nproc) cores, the platform says $cpus"
if [[ $mlx == yes ]]; then
    note gpu "$(nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader | paste -sd';')"
fi
# The first local disk with room for the particles and a run; never a RAM disk, which would count as the job's memory
need=$(( 2 * $(stat -Lc %s "$data/$set/particles.mrcs") / 1024 + 60 * 1024 * 1024 ))
for disk in /scratch/local /tmp; do
    [[ -d $disk && -w $disk && $(stat -fc %T $disk) != tmpfs ]] || continue
    (( $(df -Pk $disk | awk 'NR==2 {print $4}') > need )) || continue
    work=$(mktemp -d "$disk/av_${USER}_XXXXXX") && break
done
[[ -n $work ]] || fail 'no local disk with enough room'
cd "$work" || fail 'cannot enter the work directory'
export SIMPLE_PATH=$build/build PATH="$build/build/bin:$PATH" SIMPLE_QSYS=local
unset OMP_NUM_THREADS
mkdir data
for f in particles.mrcs frcs.bin consensus_reference.txt "$project"; do
    cp -- "$data/$set/$f" data/ || fail "copying $f failed"
done
simple_exec prg=update_project projfile="$work/data/$project" old_root="$old_root" new_root="$work/data" \
    projfile_out="$work/$project" > update_project.log 2>&1 || fail 'update_project failed'
[[ -s $project ]] || fail 'update_project wrote no project'

# Peak memory of the job (resident, without the page cache) every 5 s, and the card's every 2 s
cg=/sys/fs/cgroup/memory$(sed -n 's/^[0-9]*:memory://p' /proc/self/cgroup | sed 's#/task_[0-9]*$##; s#/step_[^/]*$##')
( while sleep 5; do awk '$1=="total_rss" {print $2}' "$cg/memory.stat"; done > memory.txt 2>/dev/null ) & watch=$!
if [[ $mlx == yes ]]; then
    nvidia-smi --query-gpu=memory.used,utilization.gpu,power.draw --format=csv,noheader,nounits -l 2 > nvidia.csv 2>&1 & smi=$!
fi
if [[ $program == solve3D ]]; then keys=(pgrp="$pgrp" $options); else keys=(ncls="$ncls"); fi
cmd=(simple_exec prg="$program" projfile="$project" mskdiam="$mskdiam" "${keys[@]}" nparts=0 mlx="$mlx")
note command "SIMPLE_SEED=$seed ${cmd[*]}"
note load_before "$(cut -d' ' -f1 /proc/loadavg)"
status=$program
t0=$(date +%s.%N)
SIMPLE_SEED=$seed "${cmd[@]}" > "$program.log" 2>&1 & child=$!
wait "$child"; rc=$?; child=''
note wall_s "$(awk -v a="$t0" -v b="$(date +%s.%N)" 'BEGIN {printf "%.1f", b-a}')"
note load_after "$(cut -d' ' -f1 /proc/loadavg)"; note rc "$rc"
(( rc == 0 )) || fail "$program exited with $rc"
grep -aq "SIMPLE_${program^^} NORMAL STOP" "$program.log" || fail "$program did not reach its normal stop"
if [[ $program == solve3D ]]; then
    status=report
    simple_exec prg=ptcl_consensus_report projfile="1_solve3D/$project" infile="$work/data/consensus_reference.txt" \
        > consensus_report.log 2>&1 || fail 'the consensus report could not register the run'
fi
status=ok
