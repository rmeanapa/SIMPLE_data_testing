# SIMPLE Data Testing

- [Streptavidin report](https://rmeanapa.github.io/SIMPLE_data_testing/streptavidin/)
- [Betagal pose-continuous report](https://rmeanapa.github.io/SIMPLE_data_testing/betagal_pose_cont/)
- [Streptavidin pose-continous report](https://rmeanapa.github.io/SIMPLE_data_testing/streptavidin_pose_errors/)
- [Top-k reconstruction comparison](https://rmeanapa.github.io/SIMPLE_data_testing/topk_comparison/)
- [Three-state SNR 0.05 nightly benchmark](https://rmeanapa.github.io/SIMPLE_data_testing/snr005_nightly/)
- [auto_valid consensus-pose nightly benchmark, CPU and GPU](https://rmeanapa.github.io/SIMPLE_data_testing/auto_valid/)
- [Dataset reports](https://rmeanapa.github.io/SIMPLE_data_testing/)
- [Selected 100-micrograph movie inputs](selections/README.md)

## Files of failed runs

When a run fails, its report page shows where its files are on the cluster:
`/mnt/beegfs/elmlund/ruben/simple_failed_runs/<workflow>/<run id>_<attempt>`, for auto_valid
`.../auto_valid/run_<run id>_<attempt>/<program>/<platform>/<dataset>_s<seed>`. They include the volumes that
solve3D writes after every stage and refine3D during its iterations. A dataset that the page calls failed because of its resolution is kept as well.
The particle copies of auto_valid and the motion-corrected micrographs are left out. No workflow deletes these folders.
