#!/usr/bin/env bash
# Keep the files of a failed workflow run and show their folder at the top of its report page.
# Usage: JOB_STATUS=success|failure|cancelled keep_failed_run.sh WORKFLOW SITE PATH...
# A run whose job succeeded has failed too where SITE/fsc_summary.tsv does not say PASS; then the datasets that
# passed are left out. Motion-corrected micrographs and movies are never copied: tens of GB, and no volumes.
#   WORKFLOW  the folder below $FAILED_RUNS; each run gets a folder <run id>_<attempt> in it
#   SITE      the report's directory; without an index.html there, a page with only this note is made
#   PATH...   what the run wrote; a path that does not exist is skipped, and nothing is done when none exists
# The next checkout empties the runner's workspace, so what is not copied here is lost. Nothing deletes the copies.
set -euo pipefail
[[ $# -ge 3 ]] || { sed -n '2,10p' "$0" >&2; exit 2; }
name=$1 site=$2; shift 2
paths=()
result() { awk -F'\t' -v d="$1" 'NR>1 && (d=="" || $1==d) {print $4}' "$site/fsc_summary.tsv" 2>/dev/null || true; }
if [[ ${JOB_STATUS:?} == success ]] && ! result '' | grep -qv '^PASS$'; then echo 'Nothing failed: nothing to keep'; exit 0; fi
for path in "$@"; do
    [[ -e $path ]] || continue
    [[ $JOB_STATUS != success || $(result "${path##*/}") != PASS ]] || continue
    paths+=("$path")
done
(( ${#paths[@]} )) || { echo 'The run wrote nothing: nothing to keep'; exit 0; }
keep=${FAILED_RUNS:-/mnt/beegfs/elmlund/ruben/simple_failed_runs}/$name/${GITHUB_RUN_ID:?}_${GITHUB_RUN_ATTEMPT:?}
[[ ! -e $keep ]] || { echo "$keep exists: kept runs are never overwritten" >&2; exit 1; }
state=complete
mkdir -p "$keep" "$site"
for path in "${paths[@]}"; do
    tar -C "$(dirname -- "$path")" --exclude='*motion_correct*/*.mrc' --exclude='*motion_correct*/*.mrcs' -cf - "./${path##*/}" |
        tar -C "$keep" -xf - || state=incomplete
done
chmod -R g+rX "$keep" || state=incomplete
python3 -I - "$keep" "$site/index.html" "$state" <<'PY'
import html, os, re, sys
from pathlib import Path
keep, page, state = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
folders = {}
for folder, dirs, files in os.walk(str(keep)):
    dirs[:] = sorted(d for d in dirs if d != "site")
    count = sum(bool(re.match(r"rec\w*_state\d+\w*\.mrc$", f)) for f in files)
    if count:
        folders[os.path.relpath(folder, str(keep))] = count
note = ["<section class='failed-files'><h2>Failed: the files are kept</h2>",
        "<p>Folder on the cluster: <code>{}</code></p>".format(html.escape(str(keep)))]
if state != "complete":
    note.append("<p><b>The copy is incomplete: copying failed.</b></p>")
if folders:
    note.append("<p>Volumes by stage or iteration: <code>recvol_state*_stage*_pproc.mrc</code> of solve3D, <code>recvol_state*_stage*_lp.mrc</code> "
                "of solve3D_cavgs, <code>recvol_state*_iter*_pproc.mrc</code> of refine3D. Final volume: <code>rec_final_state*_pproc.mrc</code>.</p>"
                "<details><summary>{} folders with volumes</summary><ul>{}</ul></details>".format(len(folders), "".join(
                    "<li><code>{}</code> ({} volumes)</li>".format(html.escape(f), n) for f, n in sorted(folders.items()))))
else:
    note.append("<p>There are no volumes: it failed before the first one.</p>")
note = "".join(note + ["</section>\n"])
if page.is_file():
    text = page.read_text(encoding="utf-8")
else:
    text = ("<!doctype html><html lang='en'><meta charset='utf-8'><title>Failed run</title><body><h1>Failed run</h1>"
            "<p>The report could not be made.</p></body></html>\n")
at = text.find("</h1>")
if at < 0:
    sys.exit("no heading in {}".format(page))
at += len("</h1>")
page.write_text(text[:at] + "\n" + note + text[at:], encoding="utf-8")
PY
echo "Files of the failed run ($state): $keep"
[[ $state == complete ]]
