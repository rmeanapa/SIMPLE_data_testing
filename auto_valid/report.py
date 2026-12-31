#!/usr/bin/env python3
"""Report of a consensus benchmark: results.tsv, summary.tsv and index.html in CAMPAIGN/report.

Usage: report.py CAMPAIGN [HISTORY.json], or report.py --judge CAMPAIGN ID to print the status of one run. Exits with 1 when a planned run failed, is missing or missed a limit of
sets.tsv, when an ablation passes every limit on a dataset of its must_fail in ablations.tsv, when a run on a required platform found no free node before the deadline, and when the history shows a
dataset not run on a platform for the third time in a row (counted once a day).
Standard library only, Python 3.6 or newer (the cluster's system Python)."""
import csv
import html
import json
import math
from pathlib import Path
import re
import statistics
import sys

NO_RESULT = "no result (not started, still running, or the node was lost)"
NOT_RUN = "not run: no free node before the deadline"
MISSES = 3  # that many days in a row without a run fail the report
LIMITS = ("min_agreement", "max_fsc143", "max_median_deg")  # columns of sets.tsv
ANGLES = [x / 4 for x in range(0, 41)]  # the cumulative distribution's degrees, 0 to 10


def table(path):
    lines = path.read_text().splitlines()
    head = lines[0].lstrip("# ").split("\t")
    return [dict(zip(head, line.split("\t"))) for line in lines if line and not line.startswith("#")]


def keyvals(path):
    if not path.is_file():
        return {}
    return dict(line.split("=", 1) for line in path.read_text(errors="replace").splitlines() if "=" in line)


def number(text):
    try:
        value = float(text)
    except (TypeError, ValueError):
        return None
    return value if math.isfinite(value) else None


def read_fsc(path):
    """The corrected resolution at FSC 0.143 and the corrected curve [(1/A, FSC)] of a rec_final_state01_fsc.tsv."""
    res, curve = None, []
    for line in path.read_text(errors="replace").splitlines():
        match = re.match(r"# FSC0\.143=\S+\s+(\S+)", line)
        if match:
            res = number(match.group(1))
        fields = line.split("\t")
        if len(fields) == 6:
            freq, value = number(fields[0]), number(fields[5])
            if freq is not None and value is not None:
                curve.append((freq, value))
    return res, curve


def read_stages(run, program):
    """[(label, elapsed s)] at each stage's end, from SIMPLE's own benchmark record."""
    path = run / "BENCH" / (program.upper() + "_BENCH.txt")
    if not path.is_file():
        return []
    text = path.read_text(errors="replace")
    if program == "solve3D":
        head = [number(m) for m in re.findall(r"^solve3D (?:setup/preparation|starting state/frozen sets"
                                              r"|add-on registration pass)\s*:\s*(\S+)", text, re.M)]
        at, ends = sum(x or 0 for x in head), []
        for stage, secs in re.findall(r"^solve3D particle stage (\d+) : (\S+)", text, re.M):
            at += number(secs) or 0
            ends.append((stage, at))
        return ends
    ends = {}
    for record in text.split("*** BENCHMARK RECORD ***"):
        stage = re.search(r"^solve2D stage\s*: (\d+)", record, re.M)
        phase = re.search(r"^solve2D phase\s*: (\S+)", record, re.M)
        total = re.search(r"^solve2D total time\s*: *(\S+)", record, re.M)
        if stage and phase and total and phase.group(1) != "final_cavgs" and number(total.group(1)) is not None:
            ends["G" if phase.group(1) == "terminal_greedy" else stage.group(1)] = number(total.group(1))
    return sorted(ends.items(), key=lambda item: item[1])


def class_resolution(path):
    """The median over the particles of their class's FRC=0.143 resolution."""
    rows = []
    for line in path.read_text(errors="replace").splitlines():
        res, pop = (re.search(r"\b%s=\s*(\S+)" % key, line) for key in ("res", "pop"))
        if res and pop and number(res.group(1)) and number(pop.group(1)):
            rows.append((number(res.group(1)), number(pop.group(1))))
    half, seen = sum(pop for _, pop in rows) / 2, 0
    for res, pop in sorted(rows):
        seen += pop
        if seen >= half:
            return res
    return None


def column_max(path, index=0):
    if not path.is_file():
        return None
    values = [number(line.split(",")[index]) for line in path.read_text(errors="replace").splitlines()
              if len(line.split(",")) > index]
    return max((v for v in values if v is not None), default=None)


def task_ids(text):
    """The numbers in Slurm's list of waiting array tasks, such as [3,5-7%2]."""
    ids = []
    for part in text.strip("[]").split("%")[0].split(","):
        first, _, last = part.partition("-")
        ids += range(int(first), int(last or first) + 1)
    return {str(i) for i in ids}


def never_started(campaign):
    """The runs that Slurm removed at the deadline before they started. A run lost to a failed build is not one."""
    if not (campaign / "slurm.txt").is_file() or not (campaign / "jobs.txt").is_file():
        return set()
    jobs = {job: (kind, platform) for kind, platform, job in
            (line.split() for line in (campaign / "jobs.txt").read_text().splitlines())}
    builds, tasks = {}, []
    for line in (campaign / "slurm.txt").read_text().splitlines():
        job, state, start = line.split("|")
        job, _, index = job.partition("_")
        kind, platform = jobs[job]
        late = state.split()[0] == "DEADLINE" and start in ("None", "Unknown")
        if kind == "build":
            builds[platform] = "late" if late else state
        elif index:
            tasks.append((platform, index, late, state.split()[0] == "CANCELLED" and start in ("None", "Unknown")))
    lost = set()
    for platform, index, late, cancelled in tasks:
        build = builds.get(platform, "COMPLETED")
        if (late and build in ("late", "COMPLETED")) or (cancelled and build == "late"):
            lost |= task_ids(index)
    return lost


def remember(path, info, runs, rows):
    """Update the history with this campaign; give each row that was not run its last result and its misses."""
    history = json.loads(path.read_text()) if path.is_file() else {}
    date = info["submitted"][:10]
    for row in rows:
        entry = history.setdefault("{program} {set} {platform}".format(**row), {"ran": "", "missed": [], "last": None})
        states = [r["status"] for r in runs if all(r[k] == row[k] for k in ("program", "set", "platform"))]
        if any(s not in (NOT_RUN, NO_RESULT) for s in states):
            entry["ran"] = max(entry["ran"], date)
            entry["missed"] = [d for d in entry["missed"] if d > date]
        elif all(s == NOT_RUN for s in states) and date > entry["ran"]:
            entry["missed"] = sorted(set(entry["missed"] + [date]))
        if "ok" in states and (not entry["last"] or date >= entry["last"]["date"]):
            entry["last"] = dict(date=date, commit=info.get("commit", "?")[:9], row=dict(row))
        if row["not_run"]:
            row["last"], row["missed"] = entry["last"], len(entry["missed"])
    fresh = path.with_name(path.name + ".new")
    fresh.write_text(json.dumps(history, indent=1, sort_keys=True))
    fresh.replace(path)


def shown(row):
    """The row as the page shows it: a dataset that was not run keeps its last values, with their date and commit."""
    if not row["not_run"]:
        return row
    last = row.get("last")
    if not last:
        return dict(row, runs="not run")
    return dict(last["row"], label=row["label"], runs="not run; values of {} (SIMPLE {})".format(last["date"], last["commit"]))


def ablation(run):
    """The name of the ablation, of a run of solve3D-<name>."""
    return run["program"].partition("-")[2]


def read_run(campaign, plan, mlx):
    index, full_name, platform, name, seed = plan
    program = full_name.partition("-")[0]
    path = campaign / "runs" / full_name / platform / "{}_s{}".format(name, seed)
    notes = keyvals(path / "result.txt")
    run = dict(id=index, program=full_name, platform=platform, set=name, seed=seed,
               status=notes.get("status", NO_RESULT),
               host=notes.get("host", ""), cpu=notes.get("cpu", ""), cores=notes.get("cores", ""),
               gpu=notes.get("gpu", ""), load_before=notes.get("load_before", ""), command=notes.get("command", ""),
               kept=notes.get("kept", ""), wall_s=number(notes.get("wall_s")), stages=read_stages(path, program), curve=[], cdf=[])
    host, card = column_max(path / "memory.txt"), column_max(path / "nvidia.csv")
    run["host_GiB"] = host / 2**30 if host else None
    run["gpu_GiB"] = card / 1024 if card else None
    if program == "solve3D":
        needed = ["wall_s", "fsc143_A", "agreement", "median_deg"]
        if (path / "rec_final_state01_fsc.tsv").is_file():
            run["fsc143_A"], run["curve"] = read_fsc(path / "rec_final_state01_fsc.tsv")
        if (path / "consensus_agreement.csv").is_file():
            with (path / "consensus_agreement.csv").open() as handle:
                pooled = [row for row in csv.DictReader(handle) if row["state"].strip() == "0"]
            if pooled:
                run["agreement"] = number(pooled[0]["within_10_deg_fraction"])
                run["reference_n"] = number(pooled[0]["reference_n"])
                for key in ("mean_deg", "median_deg", "p95_deg"):
                    run[key] = number(pooled[0][key])
        if (path / "consensus_agreement_particles.csv").is_file() and run.get("reference_n"):
            with (path / "consensus_agreement_particles.csv").open() as handle:
                angles = [number(row["angle_deg"]) for row in csv.DictReader(handle) if row["outcome"].strip() == "scored"]
            angles = sorted(a for a in angles if a is not None)
            at = 0
            for limit in ANGLES:
                while at < len(angles) and angles[at] <= limit:
                    at += 1
                run["cdf"].append((limit, at / run["reference_n"]))
    else:
        needed = ["wall_s", "class_res_A"]
        if (path / "classdoc_ranked.txt").is_file():
            run["class_res_A"] = class_resolution(path / "classdoc_ranked.txt")
    if run["status"] == "ok":
        lost = [key for key in needed if run.get(key) is None]
        if lost:
            run["status"] = "no value for " + ", ".join(lost)
        elif mlx == "yes" and not column_max(path / "nvidia.csv", 1):
            run["status"] = "the card was never busy"
    return run


def judge(run, limits):
    if run["status"] != "ok" or not run["program"].startswith("solve3D"):
        return
    floor, ceiling, widest = (number(limits.get(key)) for key in LIMITS)
    if floor is not None and run["agreement"] < floor:
        run["status"] = "agreement {:.3f} below {:.3f}".format(run["agreement"], floor)
    elif ceiling is not None and run["fsc143_A"] > ceiling:
        run["status"] = "FSC 0.143 at {:.2f} A, limit {:.2f}".format(run["fsc143_A"], ceiling)
    elif widest is not None and run["median_deg"] > widest:
        run["status"] = "median angle {:.2f} above {:.2f} degrees".format(run["median_deg"], widest)


def one_run(campaign, index):
    """The status of one run, limits included: the run's own job asks for it before it deletes the working files.
    An ablation is expected to miss its limits, so they do not count for it."""
    plan = next(p for p in (line.split("\t") for line in (campaign / "runs.tsv").read_text().splitlines()) if p[0] == index)
    run = read_run(campaign, plan, next(p["mlx"] for p in table(campaign / "platforms.tsv") if p["name"] == plan[2]))
    if not ablation(run):
        judge(run, next(s for s in table(campaign / "sets.tsv") if s["name"] == run["set"]))
    return run["status"]


def mean(values):
    return sum(values) / len(values) if values else None


def summarize(runs, sets, platforms, program):
    """One row per set and platform. A speed-up uses the seeds that ran on both the CPU and that platform."""
    base = next((p["name"] for p in platforms if p["mlx"] == "no"), None)
    rows = []
    for one in sets:
        good = {p["name"]: {r["seed"]: r for r in runs if r["program"] == program and r["set"] == one["name"]
                            and r["platform"] == p["name"] and r["status"] == "ok"} for p in platforms}
        for p in platforms:
            mine = good[p["name"]]
            planned = [r for r in runs if (r["program"], r["set"], r["platform"]) == (program, one["name"], p["name"])]
            if not planned:
                continue
            row = dict(program=program, set=one["name"], platform=p["name"], label=p["label"],
                       runs="{}/{}".format(len(mine), len(planned)))
            row["not_run"] = all(r["status"] == NOT_RUN for r in planned)
            times = [r["wall_s"] for r in mine.values()]
            row["wall_s"], row["wall_sd"] = mean(times), statistics.stdev(times) if len(times) > 1 else None
            common = sorted(set(mine) & set(good.get(base, {})))
            if common and p["name"] != base:
                row["speedup"] = sum(good[base][s]["wall_s"] for s in common) / sum(mine[s]["wall_s"] for s in common)
            for key in ("fsc143_A", "agreement", "median_deg", "mean_deg", "p95_deg", "class_res_A"):
                values = [r[key] for r in mine.values() if r.get(key) is not None]
                row[key] = statistics.median(values) if values else None
            # Of all runs with poses, those below the limit too: a median hides one bad seed
            row["agreement_min"] = min((r["agreement"] for r in planned if r.get("agreement") is not None), default=None)
            for key in ("host_GiB", "gpu_GiB"):
                row[key] = max((r[key] for r in mine.values() if r.get(key)), default=None)
            rows.append(row)
    return rows


def write_tsv(path, rows, keys):
    with path.open("w") as handle:
        handle.write("\t".join(keys) + "\n")
        for row in rows:
            values = [row.get(key) for key in keys]
            handle.write("\t".join("" if v is None else "{:.6g}".format(v) if isinstance(v, float) else str(v)
                                   for v in values) + "\n")


def fmt(value, digits=2, unit=""):
    return "–" if value is None else "{:,.{}f}{}".format(value, digits, unit)


def html_table(head, rows):
    out = ['<div class="scroll"><table><thead><tr>'] + ["<th>{}</th>".format(h) for h in head] + ["</tr></thead><tbody>"]
    for row in rows:
        out.append("<tr>" + "".join("<td>{}</td>".format(html.escape(str(c))) for c in row) + "</tr>")
    return "".join(out + ["</tbody></table></div>"])


def nice_ticks(top, count=4):
    step = 10 ** math.floor(math.log10(top / count))
    step = next(step * m for m in (1, 2, 2.5, 5, 10) if step * m * count >= top)
    return [i * step for i in range(int(math.ceil(top / step - 1e-9)) + 1)]


def chart(title, lines, xticks, yticks, unit, xname="", dots=False):
    """A small line chart. lines: (css slot, name, [(x, y)]); xticks: (x, label); the script adds the crosshair."""
    w, h, left, right, top, bottom = 420, 240, 46, 14, 30, 40
    xs = [x for _, _, points in lines for x, _ in points] + [x for x, _ in xticks]
    x0, x1, y1 = min(xs), max(xs), yticks[-1]
    px = lambda x: left + (x - x0) / ((x1 - x0) or 1) * (w - left - right)
    py = lambda y: h - bottom - min(max(y, 0), y1) / y1 * (h - top - bottom)
    out = ['<svg class="chart" viewBox="0 0 {} {}" role="img" aria-label="{}">'.format(w, h, html.escape(title, True)),
           '<text class="name" x="0" y="14">{}</text>'.format(html.escape(title))]
    for y in yticks:
        out.append('<line class="grid" x1="{}" x2="{}" y1="{:.1f}" y2="{:.1f}"/><text x="{}" y="{:.1f}" text-anchor="end">'
                   "{:,g}</text>".format(left, w - right, py(y), py(y), left - 6, py(y) + 4, y))
    for x, label in xticks:
        out.append('<text x="{:.1f}" y="{}" text-anchor="middle">{}</text>'.format(px(x), h - bottom + 16, label))
    out.append('<text x="{:.1f}" y="{}" text-anchor="middle">{}</text>'.format((left + w - right) / 2, h - 6, xname))
    out.append('<line class="cross" y1="{}" y2="{}" visibility="hidden"/>'.format(top, h - bottom))
    data = []
    for slot, name, points in lines:
        if not points:
            continue
        path = " ".join("{:.1f},{:.1f}".format(px(x), py(y)) for x, y in points)
        out.append('<polyline class="line {}" points="{}"/>'.format(slot, path))
        if dots:
            out += ['<circle class="dot {}" cx="{:.1f}" cy="{:.1f}" r="4"/>'.format(slot, px(x), py(y)) for x, y in points]
        data.append([slot, name, [[round(px(x), 1), round(y, 3)] for x, y in points]])
    labels = {"{:.1f}".format(px(x)): label for x, label in xticks} if dots else {}
    scale = None if dots else [x0, x1, left, w - right]
    payload = html.escape(json.dumps(dict(lines=data, unit=unit, labels=labels, scale=scale, xname=xname)), True)
    return '<figure data-chart="{}">{}</svg></figure>'.format(payload, "".join(out))


def average(curves):
    """The mean of the seeds' curves over the x values they all have."""
    curves = [dict(c) for c in curves if c]
    if not curves:
        return []
    shared = set(curves[0]).intersection(*curves[1:])
    return [(x, mean([c[x] for c in curves])) for x in sorted(shared)]


def legend(items):
    return '<p class="legend">' + "".join('<span><i class="key {}"></i>{}</span>'.format(slot, html.escape(name))
                                          for slot, name in items) + "</p>"


CSS = """
:root{--surface:#ffffff;--text:#191919;--soft:#666666;--grid:#e6e6e6;--s1:#257de0;--s2:#f47230;--s3:#00b894;--s4:#f2a600;
--s5:#ee7fac;--s6:#008a17;--s7:#6a4ce2;--s8:#ec4647;color-scheme:light}
@media (prefers-color-scheme:dark){:root:not([data-theme="light"]){--surface:#191919;--text:#efefef;--soft:#9c9c9c;
--grid:#383838;--s1:#338ced;--s2:#e76624;--s3:#00a888;--s4:#d28e05;--s5:#e24d8b;--s6:#0aac23;--s7:#9887ef;--s8:#eb6263;color-scheme:dark}}
:root[data-theme="dark"]{--surface:#191919;--text:#efefef;--soft:#9c9c9c;--grid:#383838;--s1:#338ced;--s2:#e76624;--s3:#00a888;
--s4:#d28e05;--s5:#e24d8b;--s6:#0aac23;--s7:#9887ef;--s8:#eb6263;color-scheme:dark}
body{margin:0 auto;padding:24px 16px 64px;max-width:1360px;background:var(--surface);color:var(--text);font:15px/1.5 system-ui,sans-serif}
h1{font-size:24px;margin:0 0 4px}h2{font-size:19px;margin:40px 0 6px}p{max-width:80ch;margin:6px 0}.soft{color:var(--soft)}
.scroll{overflow-x:auto;margin:12px 0}table{border-collapse:collapse;font-variant-numeric:tabular-nums;font-size:14px}
th,td{padding:5px 12px 5px 0;text-align:right;white-space:nowrap;border-bottom:1px solid var(--grid)}
th{color:var(--soft);font-weight:500}th:first-child,td:first-child,th:nth-child(2),td:nth-child(2){text-align:left}
.charts{display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:20px}figure{margin:0;position:relative}
.chart{width:100%;height:auto;display:block}.chart text{fill:var(--soft);font-size:11px}.chart .name{fill:var(--text);font-size:14px;font-weight:600}
.grid{stroke:var(--grid)}.cross{stroke:var(--soft)}.line{fill:none;stroke:var(--c);stroke-width:2;stroke-linejoin:round;stroke-linecap:round}
.dot{fill:var(--c);stroke:var(--surface);stroke-width:2}.ref{--c:var(--soft)}.line.ref{stroke-width:1.5;stroke-dasharray:6 4}
.legend span{margin-right:18px;white-space:nowrap}.key{display:inline-block;width:18px;height:0;border-top:3px solid var(--c);margin-right:6px;vertical-align:middle}
.key.ref{border-top-style:dashed}.tip{position:absolute;pointer-events:none;background:var(--surface);color:var(--text);border:1px solid var(--grid);
border-radius:4px;padding:6px 9px;font-size:12px;box-shadow:0 2px 8px rgba(0,0,0,.18);white-space:nowrap;z-index:2}
""" + "".join(".s{0}{{--c:var(--s{0})}}".format(i) for i in range(1, 9))

SCRIPT = """
document.querySelectorAll('figure[data-chart]').forEach(function(f){
 var d=JSON.parse(f.dataset.chart),svg=f.querySelector('svg'),cross=f.querySelector('.cross'),tip=document.createElement('div');
 tip.className='tip';tip.hidden=true;f.appendChild(tip);
 svg.addEventListener('pointermove',function(e){
  var b=svg.getBoundingClientRect(),x=(e.clientX-b.left)*420/b.width,best=null;
  d.lines.forEach(function(l){l[2].forEach(function(p){if(best===null||Math.abs(p[0]-x)<Math.abs(best-x))best=p[0]})});
  if(best===null)return;
  cross.setAttribute('x1',best);cross.setAttribute('x2',best);cross.setAttribute('visibility','visible');
  tip.textContent='';var head=document.createElement('div');
  if(d.scale){var v=d.scale[0]+(best-d.scale[2])/(d.scale[3]-d.scale[2])*(d.scale[1]-d.scale[0]);
   head.textContent=d.unit==='FSC'?(v>0?(1/v).toFixed(2)+' \\u00c5':''):v.toFixed(2)+'\\u00b0'}
  else head.textContent=(d.labels[best.toFixed(1)]==='End'?'':'Stage ')+d.labels[best.toFixed(1)];
  tip.appendChild(head);
  d.lines.forEach(function(l){var p=l[2].find(function(q){return q[0]===best});if(!p)return;var r=document.createElement('div'),k=document.createElement('i');
   k.className='key '+l[0];r.appendChild(k);r.appendChild(document.createTextNode(l[1]+': '+p[1].toLocaleString()+' '+(d.unit==='FSC'?'':d.unit)));tip.appendChild(r)});
  tip.hidden=false;var left=best/420*b.width+12;if(left+tip.offsetWidth>b.width)left-=tip.offsetWidth+24;
  tip.style.left=Math.max(0,left)+'px';tip.style.top='36px'});
 svg.addEventListener('pointerleave',function(){tip.hidden=true;cross.setAttribute('visibility','hidden')})});
"""


def time_charts(runs, sets, platforms, program, slots):
    out = []
    for one in sets:
        chosen, labels = [], []
        for p in platforms:
            mine = [r for r in runs if (r["program"], r["set"], r["platform"], r["status"]) ==
                    (program, one["name"], p["name"], "ok") and r["stages"]]
            if mine:
                chosen.append((p, mine))
                labels += [label for label, _ in mine[0]["stages"] if label not in labels]
        if not chosen:
            continue
        labels.sort(key=lambda s: (not s.isdigit(), int(s) if s.isdigit() else 0))
        labels.append("End")
        lines = []
        for p, mine in chosen:
            curves = [[(labels.index(k), t) for k, t in r["stages"]] + [(len(labels) - 1, r["wall_s"])] for r in mine]
            lines.append((slots[p["name"]], p["label"], average(curves)))
        top = max(y for _, _, points in lines for _, y in points)
        out.append(chart(one["name"].replace("_valid", ""), lines, list(enumerate(labels)), nice_ticks(top), "s",
                         "stage end; elapsed time in s", dots=True))
    return '<div class="charts">' + "".join(out) + "</div>"


def pose_charts(runs, sets, platforms, slots, key, truth):
    out = []
    for one in sets:
        lines = []
        for p in platforms:
            points = average([r[key] for r in runs if (r["program"], r["set"], r["platform"], r["status"]) ==
                              ("solve3D", one["name"], p["name"], "ok")])
            if points:
                lines.append((slots[p["name"]], p["label"], points))
        if not lines:
            continue
        name = one["name"].replace("_valid", "")
        if key == "curve":
            if truth.get(one["name"]):
                lines.insert(0, ("ref", "Consensus poses", truth[one["name"]][1]))
            nyquist = max(x for _, _, points in lines for x, _ in points)
            ticks = [(i * nyquist / 4, "{:.1f}".format(4 / (i * nyquist)) if i else "∞") for i in range(5)]
            out.append(chart(name, lines, ticks, [0, 0.143, 0.5, 1], "FSC", "resolution in Å"))
        else:
            out.append(chart(name, lines, [(x, str(x)) for x in range(0, 11, 2)], [0, .25, .5, .75, 1], "",
                             "angle to the consensus in degrees"))
    return '<div class="charts">' + "".join(out) + "</div>"


def ablation_part(rows, runs, ablated, sets, labels):
    """The page's section for each ablation: the normal runs beside those without that part, on the same seeds."""
    out = []
    for row in rows:
        lines, noticed = [], 0
        for one in sets:
            mine = {r["seed"]: r for r in ablated if ablation(r) == row["name"] and r["set"] == one["name"]}
            if not mine:
                continue
            normal = {r["seed"]: r for r in runs if (r["program"], r["platform"], r["set"]) == ("solve3D", row["platform"], one["name"])}
            both = [s for s in sorted(mine) if mine[s].get("agreement") is not None and normal.get(s, {}).get("agreement") is not None]
            cells = []
            for key, digits in (("agreement", 3), ("median_deg", 2), ("fsc143_A", 2)):
                for group in (normal, mine):
                    values = [group[s][key] for s in both if group[s].get(key) is not None]
                    cells.append(fmt(statistics.median(values) if values else None, digits))
            missed = [s for s in mine if mine[s]["noticed"]]
            finished = [s for s in mine if mine[s]["status"] == "ok"]
            noticed += bool(finished) and len(missed) == len(finished)
            lines.append([one["name"].replace("_valid", ""), "{}/{}".format(len(both), len(mine))] + cells + [
                fmt(number(one.get("min_agreement")), 2), fmt(number(one.get("max_median_deg")), 2), "{} of {}".format(len(missed), len(finished)) if finished else "–"])
        if not lines:
            continue
        out += ["<h2>Ablation: {}</h2>".format(html.escape(row["label"])),
                "<p>The same runs on {} with <code>{}</code>. The limits notice it on <b>{} of {} datasets</b>.</p>".format(
                    html.escape(labels[row["platform"]]), html.escape(row["options"]), noticed, len(lines)),
                html_table(["Dataset", "Seeds", "Poses within 10°", "switched off", "Median angle (°)", "switched off", "FSC 0.143 (Å)", "switched off",
                            "Agreement limit", "Median limit (°)", "Switched-off runs that miss a limit"], lines),
                "<p class='soft'>Values are medians over the seeds that finished both ways. Missing a limit is the good outcome here: the test "
                "would notice if this part of SIMPLE stopped working. Where the ablated runs still pass, it would not. "
                "These runs do not count as failed.</p>"]
        silent = ["{} seed {}".format(r["set"].replace("_valid", ""), r["seed"]) for r in ablated if ablation(r) == row["name"] and r["unnoticed"]]
        if silent:
            out.append("<p><b>Failed: passes every limit although it must miss one:</b> {}</p>".format(html.escape(", ".join(silent))))
    return out


def main():
    if len(sys.argv) == 4 and sys.argv[1] == "--judge":
        print(one_run(Path(sys.argv[2]), sys.argv[3]))
        return 0
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    campaign = Path(sys.argv[1])
    info, sets, platforms = keyvals(campaign / "campaign.txt"), table(campaign / "sets.tsv"), table(campaign / "platforms.tsv")
    labels = {p["name"]: p["label"] for p in platforms}
    limits, mlx = {s["name"]: s for s in sets}, {p["name"]: p["mlx"] for p in platforms}
    slots = {p["name"]: "s{}".format(i + 1) for i, p in enumerate(platforms)}
    plans = [line.split("\t") for line in (campaign / "runs.tsv").read_text().splitlines()]
    runs = [read_run(campaign, plan, mlx[plan[2]]) for plan in plans]
    late = never_started(campaign)
    must_fail = {a["name"]: a["must_fail"].split(",") for a in table(campaign / "ablations.tsv")} if any(map(ablation, runs)) else {}
    for run in runs:
        if run["status"] == NO_RESULT and run["id"] in late:
            run["status"] = NOT_RUN
        if ablation(run):   # judged on a copy: its own status says only whether it ran
            copy = dict(run)
            judge(copy, limits[run["set"]])
            run["noticed"] = copy["status"] if run["status"] == "ok" and copy["status"] != "ok" else ""
            run["unnoticed"] = run["status"] == copy["status"] == "ok" and run["set"] in must_fail[ablation(run)]
        else:
            judge(run, limits[run["set"]])
    truth = {}
    for one in sets:
        path = Path(info["data"]) / one["name"] / "ground_truth" / "rec_final_state01_fsc.tsv"
        if path.is_file():
            truth[one["name"]] = read_fsc(path)
    report = campaign / "report"
    report.mkdir(exist_ok=True)
    write_tsv(report / "results.tsv", runs, ["id", "program", "set", "platform", "seed", "status", "wall_s", "agreement", "median_deg",
              "mean_deg", "p95_deg", "fsc143_A", "class_res_A", "host_GiB", "gpu_GiB", "load_before", "cores", "cpu", "gpu", "command", "kept", "noticed"])
    # The report may be published: the machines' names stay beside it, in the campaign
    write_tsv(campaign / "hosts.tsv", runs, ["id", "platform", "set", "seed", "status", "host"])
    everything, ablated = runs, [r for r in runs if ablation(r)]
    runs = [r for r in runs if not ablation(r)]
    rows3, rows2 = (summarize(runs, sets, platforms, program) for program in ("solve3D", "solve2D"))
    if len(sys.argv) == 3:
        remember(Path(sys.argv[2]), info, runs, rows3 + rows2)
    write_tsv(report / "summary.tsv", rows3 + rows2, ["program", "set", "platform", "runs", "wall_s", "wall_sd", "speedup", "agreement",
              "median_deg", "mean_deg", "p95_deg", "fsc143_A", "class_res_A", "host_GiB", "gpu_GiB", "agreement_min"])
    required = {p["name"] for p in platforms if p.get("required", "yes") == "yes"}
    failed = [r for r in runs if r["status"] != "ok"]
    lost_ablations = [r for r in ablated if r["status"] not in ("ok", NOT_RUN)]
    waiting = [r for r in failed if r["status"] == NOT_RUN]
    broken = [r for r in failed if r["status"] not in (NO_RESULT, NOT_RUN)]
    unknown = len(failed) - len(broken) - len(waiting)
    overdue = [r for r in rows3 + rows2 if r.get("missed", 0) >= MISSES]
    judged = any(number(s.get(k)) is not None for s in sets for k in LIMITS)
    keys = legend([(slots[p["name"]], p["label"]) for p in platforms])
    page = ["<!doctype html><html lang='en'><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'>"
            "<title>auto_valid: SIMPLE consensus-pose benchmark</title><style>", CSS, "</style><h1>auto_valid: SIMPLE consensus-pose benchmark</h1>",
            "<p class='soft'>SIMPLE {} · submitted {} · seeds {}{}</p>".format(*(html.escape(x) for x in (
                info.get("commit", "?")[:9], info.get("submitted", "?"), info.get("seeds", "?"),
                " · solve3D options for all datasets " + info["options"] if info.get("options") else ""))),
            "<p><b>{} of {} runs completed, {} failed{}{}.</b> {}</p>".format(
                len(runs) - len(failed), len(runs), len(broken),
                ", {} not run because no node was free in time".format(len(waiting)) if waiting else "",
                ", {} without a result".format(unknown) if unknown else "", "Limits of sets.tsv are applied." if judged
             else "No accuracy limits are set, so accuracy is reported and not judged.")]
    if waiting:
        page.append("<p>Where a dataset was not run, the table shows its last values with their date and SIMPLE commit, and "
                    "their speed-up is over the CPU run of that same campaign. The charts show this campaign only.</p>")
    if overdue:
        page.append("<p><b>Not run {} times in a row or more:</b> {}</p>".format(MISSES, html.escape(", ".join(
            "{} on {} ({})".format(r["set"].replace("_valid", ""), r["label"], r["missed"]) for r in overdue))))
    if rows3:
        page += ["<h2>solve3D against the consensus poses</h2>", html_table(
            ["Dataset", "Platform", "Runs", "Wall time (s)", "± SD", "Speed-up", "Poses within 10°", "Lowest seed", "Median angle (°)",
             "Mean (°)", "95 % (°)", "FSC 0.143 (Å)", "Consensus map (Å)", "Host (GiB)", "GPU (GiB)"],
            [[r["set"].replace("_valid", ""), r["label"], r["runs"], fmt(r["wall_s"], 0), fmt(r["wall_sd"], 0), fmt(r.get("speedup"), 2, "×"),
              fmt(r["agreement"], 3), fmt(r.get("agreement_min"), 3), fmt(r["median_deg"]), fmt(r["mean_deg"]), fmt(r["p95_deg"]), fmt(r["fsc143_A"]),
              fmt(truth.get(r["set"], (None,))[0]), fmt(r["host_GiB"], 1), fmt(r["gpu_GiB"], 1)] for r in map(shown, rows3)]),
            "<p class='soft'>Times are means over the seeds; accuracy values are medians over the runs that passed. "
            "Lowest seed is the worst run's share of poses within 10°, failed runs with poses included. Speed-up is the CPU node's time over the GPU node's, on the "
            "seeds completed on both; the host CPUs differ between node types (table Machines). FSC is the corrected half-map FSC of each run. "
            "Angles compare each particle's orientation with the consensus of SIMPLE's own runs on the same images: agreement shows that a run "
            "found the usual solution, not that the solution is true. Particles without a consensus pose are left out.</p>",
            "<h2>solve3D: angular error</h2><p class='soft'>Share of the consensus poses found within an angle.</p>", keys,
            pose_charts(runs, sets, platforms, slots, "cdf", truth),
            "<h2>solve3D: elapsed time</h2>", keys, time_charts(runs, sets, platforms, "solve3D", slots),
            "<h2>solve3D: FSC of the half maps</h2>",
            legend([(slots[p["name"]], p["label"]) for p in platforms] + [("ref", "Map of the consensus poses")]),
            pose_charts(runs, sets, platforms, slots, "curve", truth)]
    if ablated:
        page += ablation_part(table(campaign / "ablations.tsv"), runs, ablated, sets, labels)
    if rows2:
        page += ["<h2>solve2D: speed and class resolution</h2>", html_table(
            ["Dataset", "Platform", "Runs", "Wall time (s)", "± SD", "Speed-up", "Class resolution (Å)", "Host (GiB)", "GPU (GiB)"],
            [[r["set"].replace("_valid", ""), r["label"], r["runs"], fmt(r["wall_s"], 0), fmt(r["wall_sd"], 0), fmt(r.get("speedup"), 2, "×"),
              fmt(r["class_res_A"]), fmt(r["host_GiB"], 1), fmt(r["gpu_GiB"], 1)] for r in map(shown, rows2)]),
            "<p class='soft'>Class resolution is FRC = 0.143, the median over the particles of their class's value, then over the seeds.</p>",
            "<h2>solve2D: elapsed time</h2><p class='soft'>G is the final greedy pass, End the program's exit.</p>", keys, time_charts(runs, sets, platforms, "solve2D", slots)]
    if broken or lost_ablations:
        page += ["<h2>Failed runs</h2>", html_table(["Run", "Status", "Files on the cluster"], [
            ["{program} {platform} {set} seed {seed}".format(**r), r["status"], r["kept"] or "not kept"] for r in broken + lost_ablations]),
            "<p class='soft'>The folder has everything the run wrote, without its copy of the particles. The volumes of solve3D are in "
            "1_solve3D: recvol_state01_stage01_pproc.mrc to recvol_state01_stage08_pproc.mrc after each stage, "
            "rec_final_state01_pproc.mrc at the end; a run that stopped early has those of the stages it finished. "
            "The orthogonal_reprojs_state01_stage*.jpg are pictures of the same volumes.</p>"]
    for title, status in (("Not run, no node was free in time", NOT_RUN), ("Runs without a result", NO_RESULT)):
        if any(r["status"] == status for r in failed):
            page.append("<h2>{}</h2>".format(title))
        for p in platforms:
            lost = [r for r in failed if r["status"] == status and r["platform"] == p["name"]]
            if lost:
                page.append("<p><b>{}</b> ({}): {}</p>".format(html.escape(p["label"]), len(lost), html.escape(", ".join(
                    "{} seed {}".format(r["set"].replace("_valid", ""), r["seed"]) for r in lost))))
    kinds = {}
    for r in everything:
        if r["host"]:
            card = [part.strip() for part in r["gpu"].split(";")[0].split(",")]
            kinds.setdefault((labels[r["platform"]], r["cpu"], r["cores"], card[0], card[-1] if len(card) > 1 else ""), set()).add(r["host"])
    machines = [list(kind) + [len(hosts)] for kind, hosts in sorted(kinds.items())]
    page += ["<h2>Machines</h2>", html_table(["Platform", "CPU", "Cores used", "GPU", "GPU memory", "Nodes used"], machines),
             "<h2>Datasets</h2>", html_table(["Dataset", "Symmetry", "Particles", "Box (px)", "Pixel (Å)", "Mask (Å)", "Classes", "solve3D options"], [
                 [s["name"], s["pgrp"], "{:,}".format(int(s["particles"])), s["box"], s["smpd"], s["mskdiam"], s["ncls"], s.get("options") or "–"] for s in sets]),
             "<p>All values: <a href='summary.tsv'>summary.tsv</a>, one row per run: <a href='results.tsv'>results.tsv</a>.</p>",
             "<script>", SCRIPT, "</script></html>"]
    (report / "index.html").write_text("".join(page), encoding="utf-8")
    wrong = [r for r in failed if r["status"] != NOT_RUN or r["platform"] in required] + lost_ablations
    for run in failed + [r for r in ablated if r["status"] != "ok"]:
        print(("FAILED" if run in wrong else "NOT RUN") + " {program} {platform} {set} seed {seed}: {status}".format(**run))
    print("{} of {} runs completed; report: {}".format(len(runs) - len(failed), len(runs), report / "index.html"))
    for run in ablated:
        if run["status"] == "ok":
            print(("NOTICED" if run["noticed"] else "FAILED" if run["unnoticed"] else "NOT NOTICED") + " {program} {platform} {set} seed {seed}: {0}".format(
                run["noticed"] or "passes every limit" + (", but must miss one" if run["unnoticed"] else ""), **run))
    for row in overdue:
        print("FAILED {program} {platform} {set}: not run {missed} times in a row".format(**row))
    return 1 if wrong or overdue or any(r["unnoticed"] for r in ablated) else 0


if __name__ == "__main__":
    sys.exit(main())
