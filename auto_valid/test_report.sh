#!/usr/bin/env bash
# Test of report.py on made-up runs: known values come out, and every kind of failure makes it fail.
# Usage: test_report.sh [DIRECTORY_TO_KEEP]
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
work=$(mktemp -d); trap 'rm -rf -- "$work"' EXIT
python3 -I - "$here" "$work" <<'PY'
import subprocess, sys, shutil
from pathlib import Path
here, work = Path(sys.argv[1]), Path(sys.argv[2])
c = work / "campaign"; c.mkdir()
names = ["cpu", "l40s", "a100", "h200"]; times = dict(cpu=1000., l40s=500., a100=400., h200=250.)
sets = ["streptav_valid", "bgal_valid"]
for t, keep in (("sets.tsv", sets), ("platforms.tsv", names)):
    (c / t).write_text("".join(l for l in (here / t).open() if l.startswith("#") or l.split("\t")[0] in keep))
# The made-up runs are judged by limits of the test's own
(c / "sets.tsv").write_text("".join(l if l.startswith("#") else "\t".join(l.split("\t")[:9] + ["-", "-", "-", "automsk=nu envfsc=yes\n"]) for l in (c / "sets.tsv").open()))
(c / "campaign.txt").write_text("commit=0123456789\ndata=%s\nseeds=1 2\nsubmitted=made up\noptions=\n" % (work / "data"))
def fsc(path, res):
    path.parent.mkdir(parents=True, exist_ok=True)
    rows = ["%.5f\t%.5f\t0\t0\t0\t%.5f" % (k / 137.2, 137.2 / k, 1 / (1 + 6 * (k * res / 137.2) ** 8)) for k in range(1, 65)]
    path.write_text("# FSC0.143=crossed %.6E\nfrequency_A^-1\tresolution_A\tunmasked\tmasked\trandomized\tcorrected\n%s\n" % (res, "\n".join(rows)))
plan, i = [], 0
for p in names:
    for seed in (1, 2):
        for s in sets:
            fsc(work / "data" / s / "ground_truth/rec_final_state01_fsc.tsv", 2.69)
            for g in ("solve3D", "solve2D"):
                i += 1; plan.append("\t".join(map(str, (i, g, p, s, seed))))
                d = c / "runs" / g / p / ("%s_s%d" % (s, seed)); (d / "BENCH").mkdir(parents=True)
                wall = times[p] + 10 * seed
                (d / "result.txt").write_text("host=secret-node\ncpu=X\ncores=16\nwall_s=%s\nrc=0\nstatus=ok\n" % wall)
                (d / "memory.txt").write_text("%d\n" % (8 * 2**30)); (d / "nvidia.csv").write_text("4096, 90, 200\n2048, 10, 100\n40")
                if g == "solve3D":
                    fsc(d / "rec_final_state01_fsc.tsv", 2.74)
                    (d / "BENCH/SOLVE3D_BENCH.txt").write_text("solve3D setup/preparation           : 10.00\n" +
                        "".join("solve3D particle stage %d : %.2f\n" % (k, wall / 10) for k in range(1, 9)))
                    (d / "consensus_agreement.csv").write_text("state,candidate_state,hand,reference_n,unmeasured_n,relabelled_n,rejected_n,within_10_deg_n,"
                        "within_10_deg_fraction,n,mean_deg,median_deg,rms_deg,p95_deg,max_deg,n_gt_10_deg\n1,1,0,100,0,0,0,90,.9,100,2.5,.67,4,12,40,10\n"
                        "0,,,100,0,0,0,90,.9,100,2.5,.67,4,12,40,10\n")
                    (d / "consensus_agreement_particles.csv").write_text("particle,half,state,candidate_state,outcome,angle_deg\n" +
                        "".join("%d,0,1,1,scored,%s\n" % (n, n / 9. if n < 90 else 30) for n in range(100)))
                else:
                    (d / "BENCH/SOLVE2D_BENCH.txt").write_text("".join("*** BENCHMARK RECORD ***\nsolve2D phase                   : stage\n"
                        "solve2D stage                   : %d\nsolve2D total time               : %.2f\n" % (k, wall * k / 8) for k in range(1, 7)))
                    (d / "classdoc_ranked.txt").write_text("class=1 rank=1 pop=60 res=8.5\nclass=2 rank=2 pop=40 res=12.0\n")
(c / "runs.tsv").write_text("\n".join(plan) + "\n")
def report(extra):
    r = subprocess.run([sys.executable, "-I", str(here / "report.py"), str(c)] + extra, stdout=subprocess.PIPE, universal_newlines=True)
    return r.returncode, r.stdout
def expect(what, code, text="", extra=[]):
    rc, out = report(extra); assert rc == code and text in out, (what, rc, out); print("ok:", what)
expect("a complete campaign passes", 0)
rows = [l.split("\t") for l in (c / "report/summary.tsv").read_text().splitlines()]
got = {(r[0], r[1], r[2]): dict(zip(rows[0], r)) for r in rows[1:]}
row = got["solve3D", "streptav_valid", "l40s"]
assert abs(float(row["speedup"]) - 2030 / 1030.) < 1e-4 and row["agreement"] == "0.9" and row["median_deg"] == "0.67" \
    and row["fsc143_A"] == "2.74" and row["host_GiB"] == "8" and row["gpu_GiB"] == "4", row
assert got["solve2D", "bgal_valid", "h200"]["class_res_A"] == "8.5" and not got["solve3D", "bgal_valid", "cpu"]["speedup"]
print("ok: the values are the ones put in")
assert "<td>automsk=nu envfsc=yes</td>" in (c / "report/index.html").read_text(); print("ok: the page shows each dataset's options")
assert not [f for f in (c / "report").iterdir() if "secret-node" in f.read_text()] and "secret-node" in (c / "hosts.tsv").read_text()
print("ok: no machine name in the report")
run = c / "runs/solve3D/l40s/bgal_valid_s1"
def planted(what, name, old, new, text):
    f = run / name; was = f.read_text(); assert old in was
    f.write_text(was.replace(old, new)); expect(what, 1, text); f.write_text(was)
planted("a failed run fails", "result.txt", "status=ok", "status=solve3D exited with 1", "exited with 1")
planted("the page shows where a failed run's files are", "result.txt", "status=ok", "status=solve3D exited with 1\nkept=/keep/<here>", "exited with 1")
page = (c / "report/index.html").read_text(); assert "/keep/&lt;here&gt;" in page and "recvol_state01_stage01_pproc.mrc" in page, page[-3000:]
planted("a missing FSC crossing fails", "rec_final_state01_fsc.tsv", "crossed 2.740000E+00", "absent NA", "no value for fsc143_A")
planted("an idle card fails", "nvidia.csv", "4096, 90, 200\n2048, 10", "4096, 0, 200\n2048, 0", "never busy")
shutil.move(str(run), str(work / "aside")); expect("a run without a result fails", 1, "no result"); shutil.move(str(work / "aside"), str(run))
t = (c / "sets.tsv").read_text()
def lowest(): return [l.split("\t")[-1] for l in (c / "report/summary.tsv").read_text().splitlines() if l.startswith("solve3D\tbgal_valid\tl40s")]
(c / "sets.tsv").write_text(t.replace("1.275\t-\t-", "1.275\t0.85\t-"))
def asked(status):   # as the run's job asks, before it deletes its files
    index = next(l.split("\t")[0] for l in plan if l.split("\t")[1:] == ["solve3D", "l40s", "bgal_valid", "1"])
    out = subprocess.run([sys.executable, "-I", str(here / "report.py"), "--judge", str(c), index], stdout=subprocess.PIPE, universal_newlines=True)
    assert out.returncode == 0 and out.stdout.strip() == status, out; print("ok: a run's own job is told", status)
asked("ok"); f = run / "consensus_agreement.csv"; was = f.read_text(); f.write_text(was.replace("0,,,100,0,0,0,90,.9", "0,,,100,0,0,0,12,.12"))
asked("agreement 0.120 below 0.850"); f.write_text(was)
planted("one bad seed fails", "consensus_agreement.csv", "0,,,100,0,0,0,90,.9", "0,,,100,0,0,0,12,.12", "agreement 0.120 below 0.850")
assert lowest() == ["0.12"], lowest(); print("ok: the lowest seed shows it")
(c / "sets.tsv").write_text(t.replace("1.275\t-\t-", "1.275\t0.95\t-")); expect("a missed agreement limit fails", 1, "below 0.950")
(c / "sets.tsv").write_text(t.replace("1.275\t-\t-", "1.275\t-\t2.7")); expect("a missed resolution limit fails", 1, "limit 2.70")
(c / "sets.tsv").write_text(t.replace("1.275\t-\t-\t-", "1.275\t-\t-\t0.6")); expect("a missed median-angle limit fails", 1, "median angle 0.67 above 0.60")
(c / "sets.tsv").write_text(t); expect("the restored campaign passes", 0)
# Runs that found no node. The states are written as sacct of Slurm 24.11 gave them for such jobs
(c / "jobs.txt").write_text("".join("build %s %d\nruns %s %d\n" % (p, 10 + k, p, 20 + k) for k, p in enumerate(names)))
ids = {p: [l.split("\t")[0] for l in plan if l.split("\t")[2] == p] for p in names}
def slurm(platform, state, build="COMPLETED|2026-12-30T01:00:00", listed=None):
    k = names.index(platform)
    (c / "slurm.txt").write_text("%d|%s\n%d_%s|%s\n" % (10 + k, build, 20 + k, listed or "[%s-%s%%2]" % (ids[platform][0], ids[platform][-1]), state))
def lose(platform): shutil.move(str(c / "runs/solve3D" / platform), str(work / "3")); shutil.move(str(c / "runs/solve2D" / platform), str(work / "2"))
def back(platform): shutil.move(str(work / "3"), str(c / "runs/solve3D" / platform)); shutil.move(str(work / "2"), str(c / "runs/solve2D" / platform))
history = work / "history.json"
def night(date, commit="0123456789"):
    (c / "campaign.txt").write_text("commit=%s\ndata=%s\nseeds=1 2\nsubmitted=%s 00:30:00 EST\noptions=\n" % (commit, work / "data", date))
night("2026-01-01", "aaaaaaaaaaaa"); expect("a first night starts the history", 0, extra=[str(history)])
lose("a100"); late = "DEADLINE|None"
night("2026-01-02", "bbbbbbbbbbbb"); slurm("a100", late); expect("a busy best-effort GPU passes", 0, "NOT RUN solve3D a100", [str(history)])
page = (c / "report/index.html").read_text()
assert "not run; values of 2026-01-01 (SIMPLE aaaaaaaaa)" in page and "8 not run because" in page and "0 failed" in page
print("ok: the page keeps the last values with their date and commit")
expect("a second report of the same night is no second miss", 0, extra=[str(history)])
slurm("a100", late, late); expect("a build that never started passes too", 0, "NOT RUN")
slurm("a100", "CANCELLED|None", "FAILED|2026-01-02T01:00:00"); expect("runs lost to a failed build fail", 1, "no result")
slurm("a100", "NODE_FAIL|2026-01-02T01:00:00"); expect("runs lost with their node fail", 1, "no result")
slurm("a100", "CANCELLED by 1000|None"); expect("cancelled runs fail", 1, "no result")
slurm("a100", late, listed=ids["a100"][0]); expect("a run missing from the late ones fails", 1, "FAILED solve2D a100")
slurm("a100", late); night("2026-01-03"); expect("the second miss passes", 0, extra=[str(history)])
night("2026-01-04"); expect("the third miss in a row fails", 1, "not run 3 times in a row", [str(history)])
back("a100"); night("2026-01-05"); expect("a night with all runs passes again", 0, extra=[str(history)])
lose("a100"); night("2026-01-06"); expect("and the count starts anew", 0, "NOT RUN", [str(history)]); back("a100")
lose("l40s"); slurm("l40s", late); expect("a required platform that was not run fails", 1, "FAILED solve3D l40s"); back("l40s")
# An ablation: the same runs with a part switched off. It misses a limit on one dataset, and passes on the other
(c / "slurm.txt").unlink(); shutil.copy(str(here / "ablations.tsv"), str(c / "ablations.tsv")); base = (c / "runs.tsv").read_text()
(c / "sets.tsv").write_text(t.replace("1.275\t-\t-", "1.275\t0.85\t-")); more = []
for s in sets:
    shutil.copytree(str(c / "runs/solve3D/l40s" / (s + "_s1")), str(c / "runs/solve3D-no_nu_filter/l40s" / (s + "_s1")))
    more.append("%d\tsolve3D-no_nu_filter\tl40s\t%s\t1" % (len(plan) + 1 + len(more), s))
(c / "runs.tsv").write_text(base + "\n".join(more) + "\n"); run = c / "runs/solve3D-no_nu_filter/l40s/bgal_valid_s1"
expect("an ablation that no limit notices is said so", 0, "NOT NOTICED solve3D-no_nu_filter l40s bgal_valid")
summary = (c / "report/summary.tsv").read_text()
f = run / "consensus_agreement.csv"; f.write_text(f.read_text().replace("0,,,100,0,0,0,90,.9", "0,,,100,0,0,0,40,.4"))
expect("an ablation that misses a limit does not fail the night", 0, "\nNOTICED solve3D-no_nu_filter l40s bgal_valid seed 1: agreement 0.400 below 0.850")
page = (c / "report/index.html").read_text()
assert "<td>bgal</td><td>1/1</td><td>0.900</td><td>0.400</td>" in page and "<b>1 of 2 datasets</b>" in page and "0 failed" in page, page[-6000:]
assert (c / "report/summary.tsv").read_text() == summary; print("ok: the page shows both, and the normal values do not change")
out = subprocess.run([sys.executable, "-I", str(here / "report.py"), "--judge", str(c), more[1].split("\t")[0]], stdout=subprocess.PIPE, universal_newlines=True).stdout
assert out == "ok\n", out; print("ok: the files of an ablation that misses a limit are not kept")
table_ = (c / "ablations.tsv").read_text(); assert "\tPfCRT_valid" in table_; (c / "ablations.tsv").write_text(table_.replace("\tPfCRT_valid", "\tbgal_valid"))
expect("an ablation that must miss a limit and does passes", 0, "NOTICED solve3D-no_nu_filter l40s bgal_valid")
planted("an ablation that must miss a limit and does not fails", "consensus_agreement.csv", "0,,,100,0,0,0,40,.4", "0,,,100,0,0,0,90,.9", "but must miss one")
assert "although it must miss one:</b> bgal seed 1" in (c / "report/index.html").read_text(); (c / "ablations.tsv").write_text(table_)
planted("an ablation that crashes fails", "result.txt", "status=ok", "status=solve3D exited with 1", "FAILED solve3D-no_nu_filter l40s bgal_valid")
assert "solve3D-no_nu_filter l40s bgal_valid seed 1" in (c / "report/index.html").read_text()
shutil.rmtree(str(run)); expect("an ablation without a result fails", 1, "FAILED solve3D-no_nu_filter l40s bgal_valid seed 1: no result")
PY
[[ $# == 0 ]] || cp -R "$work/campaign" "$1"
