#!/usr/bin/env bash
set -euo pipefail

mkdir -p betagal_pose_cont; cd betagal_pose_cont
simple_exec prg=new_project projname=betagal dir=./ > LOG 2>&1
filetab_movs.pl /mnt/beegfs/elmlund/testing-datasets/betagal/movies >> LOG 2>&1
echo " >>> PROGRAM: import_movies" >> LOG 2>&1
simple_exec prg=import_movies cs=1.4 fraca=0.1 kv=200 smpd=0.885 filetab=movies.txt >> LOG 2>&1
echo " >>> PROGRAM: motion_correct" >> LOG 2>&1
simple_exec prg=motion_correct nparts=24 nthr=1 gainref=/mnt/beegfs/elmlund/testing-datasets/betagal/gain/gain.mrc total_dose=30.65 smpd_downscale=1.3 >> LOG 2>&1
echo " >>> PROGRAM: ctf_estimate" >> LOG 2>&1
simple_exec prg=ctf_estimate nparts=24 nthr=1 projfile=2_motion_correct/betagal.simple >> LOG 2>&1
filetab_mrc.pl 2_motion_correct/ >> LOG 2>&1
echo " >>> PROGRAM: pick" >> LOG 2>&1
simple_exec prg=pick picker=segdiam projfile=3_ctf_estimate/betagal.simple nparts=24 nthr=1 >> LOG 2>&1
echo " >>> PROGRAM: extract" >> LOG 2>&1
simple_exec prg=extract box=256 nparts=24 nthr=1 projfile=4_pick/betagal.simple >> LOG 2>&1
echo " >>> PROGRAM: solve2D" >> LOG 2>&1
simple_exec prg=solve2D ncls=90 mskdiam=180 nthr=20 nparts=4 >> LOG 2>&1
echo " >>> PROGRAM: model_cavgs_rejection" >> LOG 2>&1
simple_exec prg=model_cavgs_rejection mskdiam=180 nthr=20 >> LOG 2>&1
echo " >>> PROGRAM: solve3D_cavgs" >> LOG 2>&1
simple_exec prg=solve3D_cavgs pgrp=d2 mskdiam=180 nthr=40 >> LOG 2>&1
echo " >>> PROGRAM: solve3D" >> LOG 2>&1
simple_exec prg=solve3D pgrp=d2 mskdiam=180 nthr=8 nparts=10 cavg_ini_ext=yes >> LOG 2>&1
grep -q 'SIMPLE_SOLVE3D NORMAL STOP' LOG || {
    echo "ERROR: solve3D did not complete normally; inspect $PWD/LOG" >&2
    exit 1
}

# Copy the same native solve3D project into each arm.
source_root=$(pwd -P)
# SIMPLE stage numbers define the latest output, rather than modification time.
solve_dir=""
latest_stage=-1
for candidate in "$source_root"/*_solve3D; do
    [[ -d "$candidate" ]] || continue
    stage=${candidate##*/}
    stage=${stage%_solve3D}
    [[ "$stage" =~ ^[0-9]+$ ]] || continue
    if (( 10#$stage > latest_stage )); then
        latest_stage=$((10#$stage))
        solve_dir="$candidate"
    fi
done
[[ -n "$solve_dir" ]] || {
    echo "ERROR: no numbered solve3D output directory found" >&2
    exit 1
}
[[ -s "$solve_dir/betagal.simple" ]] || {
    echo "ERROR: latest solve3D output is missing its project: $solve_dir/betagal.simple" >&2
    exit 1
}
echo "Using solve3D output: $solve_dir"
arms_root="$source_root"
# Preserve these comparison-arm names because report history keys them by suffix.
printf -v arm_default '%02d_refine3D_auto_pose_cont_default' "$((latest_stage + 1))"
printf -v arm_yes '%02d_refine3D_auto_pose_cont_yes' "$((latest_stage + 2))"
printf -v arm_only '%02d_refine3D_auto_pose_cont_only' "$((latest_stage + 3))"
for arm in "$arm_default" "$arm_yes" "$arm_only"; do
    mkdir "$arms_root/$arm"
    cp -p "$solve_dir/betagal.simple" "$arms_root/$arm/betagal.simple"
    printf 'pending\n' > "$arms_root/$arm/ARM_STATUS"
done

run_refine3D_arm() (
    local arm="$1"
    local program="$2"
    local status=0
    shift 2

    cd "$arms_root/$arm" || return
    {
        printf '>>> PROGRAM: %s\n' "$program"
        printf 'Command:'
        printf ' %q' simple_exec "prg=$program" "$@"
        printf '\n'
    } > LOG || return
    simple_exec "prg=$program" "$@" >> LOG 2>&1 || status=$?
    {
        printf ' >>> PROGRAM: %s\n' "$program"
        printf ' >>> EXECUTION DIRECTORY: %s\n' "$arm"
        sed -E \
            "/^[[:space:]]*>>> PROGRAM:[[:space:]]*$program[[:space:]]*$/d; /^[[:space:]]*>>> EXECUTION DIRECTORY:/d" \
            LOG
    } >> "$arms_root/LOG" || return
    if (( status != 0 )); then
        echo "ERROR: $arm exited with status $status; inspect $PWD/LOG" >&2
    elif [[ ! -s rec_final_state01_fsc.tsv && ! -s RESOLUTION_FINAL_STATE01 ]]; then
        echo "ERROR: $arm produced no final FSC report; inspect $PWD/LOG" >&2
        status=1
    fi
    if (( status != 0 )); then
        printf 'error\n' > ARM_STATUS || return
    else
        printf 'complete\n' > ARM_STATUS || return
    fi
    return "$status"
)

# D2 symmetry, the dataset mask and compute settings are shared. Omitting
# vol1 selects native startup and uses the poses stored by solve3D.
common_args=(pgrp=d2 mskdiam=180 nparts=10 nthr=8 projfile=betagal.simple mkdir=no)
failed=0
run_refine3D_arm "$arm_default" refine3D_auto "${common_args[@]}" || failed=1
run_refine3D_arm "$arm_yes" refine3D_auto prob_neigh_mode=geom "${common_args[@]}" || failed=1
run_refine3D_arm "$arm_only" refine3D_auto refine=cont "${common_args[@]}" || failed=1
exit "$failed"
