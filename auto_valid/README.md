# Consensus benchmark on Slurm

Runs `solve3D` on the seven `auto_valid` packages, on CPU nodes and on each GPU type of csb, and
scores every run against the package's consensus poses: the share of poses within 10°, the angular error of every
particle, the FSC and the speed-up. A run that cannot be registered to the consensus fails.

```bash
# on a csb login node, in a checkout of this repository; the campaign directory must be new
auto_valid/submit.sh /scratch/cluster_scratch/$USER/av_2026-12-30 --source ~/SIMPLE
```

`submit.sh` without arguments lists the options. To try a change quickly:
`--sets "streptav_valid bgal_valid" --seeds 1`. To run more seeds of the same code: `--builds OLD_CAMPAIGN`.
`--programs "solve3D solve2D"` adds `solve2D`, which has no 3D poses and is only timed.

The last job writes `report/index.html`, `report/summary.tsv` (one row per dataset and platform) and
`report/results.tsv` (one row per run), and fails if any run failed. `python3 -I scripts/report.py CAMPAIGN` makes
the report again at any time; runs without a result are listed as failed.

### Options of solve3D

The column `options` of `sets.tsv` has each dataset's own `solve3D` keys; the page shows them in the table *Datasets*:

- `embb`: `automsk=nu envfsc=yes nsample_auto=yes`, the options SIMPLE's developers run it with. With the defaults one CPU seed of
  eight ended in a wrong solution (12 % of the poses within 10°); with these options that seed finds the usual one.
  `nsample_auto` needs SIMPLE `e23ae71ed` or later; an older one stops at once.
- the other six: `automsk=nu envfsc=yes`, which the developers' validation ran beside the defaults
  (`AI_notes/notes/data/solve3D_validation_dell_supplement.md` in SIMPLE). `PfCRT` gains most: 87 to 89 % of the poses within
  10° on every seed, about 84 % with the defaults. The median angle of `bgal` rises from below 0.15° to 0.16°; its limit is 0.25°.

So the nightly does not test the default options.

`submit.sh --options "k=v ..."` replaces the same keys for every dataset. For the defaults:
`--options "automsk=no envfsc=no nsample_auto=no"`.

### Files of a failed run

A run's files are on the node's own disk and deleted at its end, unless the run failed or missed its limit. Then
everything it wrote but its copy of the particles goes to `CAMPAIGN/failed`, or below `submit.sh --keep-failed DIR`, and
the page's table *Failed runs* shows the folder. The volumes are in `1_solve3D`: `recvol_state01_stage01_pproc.mrc` to
`recvol_state01_stage08_pproc.mrc` after each stage and `rec_final_state01_pproc.mrc` at the end. A run lost with its
node, or killed by Slurm for its memory, cannot bring its files back.

## Nightly

`.github/workflows/auto_valid_nightly.yml` runs the seven sets with seed 1 on every platform, on the head of SIMPLE's
`master`, from the self-hosted runner `CSB_HPC_auto_valid` on a csb login node. *Run workflow* on GitHub takes other
sets, seeds, platforms or a branch. Campaigns are in `/scratch/cluster_scratch/$USER/auto_valid_nightly`; their
builds are deleted after the run and the campaigns after 14 days. The files of failed runs are in
`/mnt/beegfs/elmlund/failed_runs/auto_valid/run_<id>_<attempt>` and are never deleted by a workflow. Only the report is uploaded, without
machine names, because this repository is public; the logs and `hosts.tsv` stay in the campaign. A failed build, run or registration fails the night,
as does a run that misses a limit of its dataset in `sets.tsv`.

### When the GPUs are busy

- Slurm removes a run that has not started once its time limit no longer fits into the 20 hours: after 19 hours for a
  GPU run, 14 for a CPU run. The report lists it as **not run**, apart from the failed ones.
- `required` in `platforms.tsv` says whether that fails the night: it does for the CPU and the L40S, not for the A100
  and the H200, of which the cluster has few.
- A dataset not run on a platform for the third time in a row fails the night on any platform. Misses count once a day.
- The page's table keeps the last values of what was not run, with their date and SIMPLE commit. Their speed-up is over
  the CPU run of that same night. The charts show the last night only.
- GPU builds and runs have a limit of 1 hour, so that Slurm can fit them into gaps; the longest took 25 minutes.

The last values and the misses are in `auto_valid_nightly/history.json` (`submit.sh --history`), for SIMPLE's `master` only.
Delete the file to start anew.

## Ablations

An ablation runs `solve3D` again with one part switched off, on the same datasets and seeds, to see whether the limits
would notice that this part is broken. `ablations.tsv` lists them; `submit.sh --ablations NAME` adds them to a campaign.
The nightly runs `no_nu_filter` on the L40S: `filt_mode=none automsk=no envfsc=no`, because `automsk=nu` needs the filter and
`envfsc=yes` needs a mask.

The page shows the normal and the ablated runs side by side. An ablated run that **misses** a limit is the good outcome: the
test noticed. It neither fails the night nor enters the main tables, and its files are not kept. An ablated run that
crashes does fail the night, and so does one that passes every limit on a dataset of `must_fail` in `ablations.tsv`: `PfCRT_valid`
for the filter. Where the ablated runs pass every limit, the test cannot vouch for that part of SIMPLE.

## What is compared

- **One platform is one row of `platforms.tsv`.** Every platform builds the same SIMPLE commit on its own node type
  and gets 16 cores. Speed-up is the CPU node's wall time over the GPU node's, seed by seed. The node types have
  different CPUs, so it compares node types, not the card alone.
- **P100 and V100 nodes are left out.** SIMPLE's GPU library needs compute capability 7.5; they have 6.0 and 7.0.
- **One card per run.** SIMPLE uses one GPU on a node.
- **The reference is a consensus of SIMPLE's own runs** on the same images. Agreement shows that a run found the usual
  solution, not that the solution is true.
- **A run fails below `min_agreement`** of `sets.tsv`, its dataset's lowest share of poses within 10°. The limits come
  from three seeds on each platform. The FSC is reported, not judged (`max_fsc143` is `-`): a run with 12 % of the
  poses right still reached 3.76 Å instead of 3.51 Å.
- **A run also fails above `max_median_deg`**, its dataset's largest median angle to the consensus. It is set between the normal
  runs and those without the nonuniform filter. `exp_gate` and `ApoF` have none, because there the two overlap.
- Particles are copied to the node's disk before the clock starts. Nodes are shared, so other jobs can affect the
  times: `load_before` is in `results.tsv`.
- mlx-fortran follows its main branch; `builds/<platform>/mlxf_commit.txt` records what a build took.

`test_report.sh` tests the report on made-up runs, with planted failures.
