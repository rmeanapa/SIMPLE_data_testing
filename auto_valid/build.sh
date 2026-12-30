#!/usr/bin/env bash
# Job: build SIMPLE for one platform on a node of that platform (submit.sh starts it).
set -euo pipefail
campaign=$1 platform=$2 mlx=$3
tree=$campaign/builds/$platform
mkdir "$tree"
tar -xzf "$campaign/source.tar.gz" -C "$tree"
cd "$tree"
args=(--exclude-tests --exclude-gtk --jobs "${SLURM_CPUS_PER_TASK:-8}")
if [[ $mlx == yes ]]; then
    nvidia-smi
    export SIMPLE_PIXI_ENV=cuda
else
    args+=(--exclude-mlx)
    export SIMPLE_PIXI_ENV=default
fi
# The build takes temporary files of many GB with MLX: the node's disk, not a small /tmp
export PATH="$HOME/.pixi/bin:$PATH"
# Builds that start together race to unpack a package into the shared Pixi cache, and the loser stops. The winner's
# package is complete, so the loser goes on from it at the next attempt.
for attempt in 1 2 3 4 5 6 7 8; do
    pixi install --frozen --environment "$SIMPLE_PIXI_ENV" && break
    (( attempt < 8 )) || { echo 'pixi install failed 8 times' >&2; exit 1; }
    sleep $(( RANDOM % 10 + 5 ))
done
bash ./compile_clean.sh "${args[@]}"
export SIMPLE_PATH=$tree/build PATH="$tree/build/bin:$PATH"
simple_exec prg=info_machine | tee info_machine.txt
# The binaries hold this CPU's instructions (-march=native): run_one.sh compares a node's with these.
grep -m1 '^flags' /proc/cpuinfo | cut -d: -f2 | tr ' ' '\n' | grep -E '^(avx|amx|fma|bmi|vaes|vpclmul|gfni|sha_ni|f16c|movdir)' | sort > cpu_flags.txt || true
# mlx-fortran follows its main branch: record what this build took
git -C .deps/mlx/src --no-optional-locks rev-parse HEAD > mlxf_commit.txt 2>/dev/null || echo none > mlxf_commit.txt
touch BUILD_OK
