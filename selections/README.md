# Selected micrographs for movie workflows

`*.micrographs.txt` contains 100 absolute integrated-micrograph paths written by
SIMPLE's `select_micrographs` commander. `*.movies.txt` records the corresponding
100 absolute raw EER movie paths used for the first validation runs. The recipes
regenerate `movies.txt` from the micrograph list with
`selected_micrographs_to_movies.py`, which checks uniqueness and that every raw
movie exists.

Selections use `subset_mode=quality_coverage`, `subset_score=corr`, `nspace=64`,
`subset_max_nodes=100000`, and `nmics=100`. The search reports a best incumbent,
not a proved optimum, for all three lists.

| Recipe | Symmetry | Selection source on lb | Preparation |
| --- | --- | --- | --- |
| `apof.sh` | `o` | `/home/meanapanedar2/programming/mic-benchmark-b410ae5.eaBKhj/apoferritin.qVHIhZ/input.simple` | Prepared for the ApoF benchmark by verifying acquisition micrograph and particle mapping, with consensus poses from the auto_valid ground truth. |
| `clc.sh` | `c2` | `/mnt/beegfs/elmlund/selected-micrograph-workflows-20261230/clc_pilot/run/clc/9_solve3D/clc.simple` | A 200-movie pilot using the same processing settings through solve3D. Its source has 200 micrographs, 199 physical particle stacks, and 15,565 eligible scored particles across 197 micrographs (7,799 even; 7,766 odd). Movie names, image counts, half labels, poses and scores were verified before selection. |
| `trpm4.sh` | `c4` | `/mnt/beegfs/elmlund/processing-testing-datasets/TRPM4/TRPM4_20231113/20231113_161724_83_hsTRPM4_BA_5mgml_2s_m10/17_refine3D/workspace.simple` | A copy at `/home/meanapanedar2/programming/mic-recipe-100-trpm4-updated/source_selectable.simple` records legacy per-particle half provenance, adds physical stack counts from `nptcls`, and fills absent `indstk` from contiguous stack row order. Existing half labels were kept. All 100 selected stack counts were checked against their MRC headers. |

The original processed projects were not modified. The apoferritin command output
is under `/home/meanapanedar2/programming/mic-recipe-100-apof-packed/`; the TRPM4
output is under `/home/meanapanedar2/programming/mic-recipe-100-trpm4-updated/`.
Both selections were rerun with the current selector changes built on lb's
`ac1c0ea6` SIMPLE revision. The new absolute micrograph lists matched these
files byte for byte (SHA-256 `f145043f7e34c3f41fb7d06a5a37166cf4169e9dc56547c3d1737a21f17f7188`
for apoferritin and `d6c71e439432d9964f0d852763dac527e97e5e0ff8e3ac8adb6f9559c065bd4a`
for TRPM4). Their selected projects contain 5,603 and 5,216 eligible particles,
respectively.
CLC7 was selected by that same `ac1c0ea6` build from the verified pilot source;
its 100 paths have SHA-256 `c820f57968eb6bd0481700d7d016968a3f7990846a02545ff22e89a4baa890f0`
and retain 10,133 eligible source particles. Its complete pilot, selection
reports and 100-movie workflow are under
`/mnt/beegfs/elmlund/selected-micrograph-workflows-20261230/clc_pilot/`.

All three 100-movie workflows completed normally on lb with SIMPLE `ac1c0ea6`
and produced final maps. The last reconstruction log reports these FSC 0.143
crossings in Å:

| Recipe | Direct half-map FSC | Corrected FSC |
| --- | ---: | ---: |
| `apof.sh` | 2.60 | 2.60 |
| `clc.sh` | 5.20 | 4.38 |
| `trpm4.sh` | 8.32 | 8.12 |

These completed runs validate the selected-movie recipes. They do not compare
the 100-movie results with matched 50-movie baselines or rank the selector
against another method.
