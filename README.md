<figure style="margin-left: 0; text-align: left;">
  <img src="logo.png" style="width: 80%;" alt="">
</figure>

# **ANATpipe - Documentation & Tutorial**

**fMRIPrep anatomical pipeline with Virtual Brain Grafting (VBG) and optional FastSurfer surface reconstruction**
Version 0.2 · July 2026

---

## **Table of Contents**

1. [Overview](#1-overview)
2. [How the pipeline works](#2-how-the-pipeline-works)
3. [Prerequisites](#3-prerequisites)
4. [Installation](#4-installation)
5. [Configuration reference](#5-configuration-reference)
6. [Usage](#6-usage)
7. [Tutorial: first run step by step](#7-tutorial-first-run-step-by-step)
8. [Running as a Singularity container](#8-running-as-a-singularity-container)
9. [Output structure](#9-output-structure)
10. [Lesion NaN-masking](#10-lesion-nan-masking)
11. [Surface metric mapping to fsaverage](#11-surface-metric-mapping-to-fsaverage)
12. [Frequently asked questions](#12-frequently-asked-questions)

---

## **1. Overview**

`ANATpipe.sh` is a Bash orchestration script that runs the **fMRIPrep anatomical-only pipeline** on one or more BIDS subjects, with two optional add-ons:

- **Virtual Brain Grafting (VBG)** lesion inpainting for patients with focal damage (gliomas, stroke, etc.), via `KUL_VBG.sh`.
- **FastSurfer surface reconstruction**, either produced by VBG itself (on the grafted image) or run standalone by `ANATpipe.sh` directly (on the original image, when VBG isn't used or doesn't produce usable surfaces for a given subject).

Alternatives for lesion inpainting will be included in future versions of this pipeline (e.g. neuroLIT).

**Why lesion inpainting?** Surface reconstruction and MNI normalisation are both sensitive to large lesions: missing or abnormal tissue misleads the algorithms and produces poor segmentations. VBG "heals" the T1w image by grafting healthy tissue into the lesion before running fMRIPrep. The original T1w in the BIDS directory is never modified - a copy with the grafted image substituted in is built in a separate, temporary BIDS tree instead.

The usage of fMRIPrep, KUL_VBG, and FastSurfer **does not imply that the respective authors endorse or support this code**.

**What the script does, in order:**

1. Loads settings from a config file (overridable via environment variables).
2. Validates all required tools and paths.
3. Writes a `.bidsfilter_<user>.json` so fMRIPrep picks up the correct T1w and lesion ROI.
4. For each subject:
   - Optionally runs VBG to produce a grafted T1w, and builds a patched BIDS tree with the grafted image in place of the original.
   - If `SURFACE_RECON=1` and no usable FreeSurfer/FastSurfer surfaces exist yet for the subject (from VBG or a previous run), runs standalone FastSurfer on the (un-grafted) T1w.
   - Runs fMRIPrep (Singularity) against the patched tree (or the original tree if VBG wasn't used), reusing any FastSurfer surfaces found.
   - If the run produced an `.html` report: maps the lesion mask (if any) to each output space and NaN-masks the lesion from the tissue probability maps - or, if no lesion mask exists, copies the registered tissue probability maps to `features/` unmasked.
   - If FastSurfer/VBG surfaces exist for the subject: maps native surface metrics (thickness, sulc, area, curv, volume) to fsaverage and saves them as GIFTI files in `features/`.
   - Cleans up temporary/work files.
5. Prints a run summary.

---

## **2. How the pipeline works**

```
BIDS directory
    └── sub-XX/anat/
            ├── sub-XX_T1w.nii.gz          ← original, never touched
            └── sub-XX_space-T1w_lesion_edemacoreroi.nii.gz   (optional)

          ▼  (if VBG_ENABLED=1 and lesion mask found)*

KUL_VBG.sh
    └── output_VBG/sub-XX/
            └── *T1_nat_filled.nii.gz      ← grafted T1w

          ▼

build_patched_bids()
    └── <out>/vbg/sub-XX_patched_bids/
            └── sub-XX/anat/
                    ├── sub-XX_T1w.nii.gz  ← grafted image (replaces original)
                    └── (all other anat files copied, not symlinked)

          ▼  (if SURFACE_RECON=1 and no usable surfaces exist yet)**

FastSurfer
    ├── via KUL_VBG.sh (-P 2), on the grafted image        [if VBG ran]
    └── via standalone singularity call in ANATpipe.sh,    [if VBG didn't run / produced
        on the original T1w                                 no usable surfaces for this subject]

          ▼

fMRIPrep (Singularity)
    ├── input  : patched BIDS (or original if VBG skipped/unavailable)
    ├── surfaces : reused via --fs-subjects-dir if FastSurfer/VBG output exists,
    │              otherwise --fs-no-reconall
    └── output : <out>/sub-XX/

          ▼  (if fMRIPrep produced sub-XX.html)

Lesion mask found?
    ├── Yes → antsApplyTransforms + NaN-masking → features/*probseg.nii.gz (NaN at lesion)
    └── No  → registered probseg maps copied as-is → features/*probseg.nii.gz (unmasked)

          ▼  (if FastSurfer/VBG surfaces exist for the subject)

mris_preproc / mri_surf2surf / mris_convert
    → features/sub-XX_hemi-{L,R}_space-fsaverage_{thickness,sulc,area,curv,volume}.shape.gii
```

\* Applies only to lesion cohorts running with `VBG_ENABLED=1`.
\*\* `SURFACE_RECON=1` triggers FastSurfer *somewhere* in the pipeline - via VBG if VBG produced a grafted image, or via the standalone call otherwise. It does not run twice.

### **VBG fallback behaviour**

| Situation | `VBG_FALLBACK=1` | `VBG_FALLBACK=0` |
|---|---|---|
| No lesion mask found | Run standard fMRIPrep | Skip subject |
| VBG exits with error | Run standard fMRIPrep | Mark as failed, skip |
| Grafted file not found after VBG | Run standard fMRIPrep | Mark as failed, skip |
| Patched BIDS tree fails to build | Run standard fMRIPrep | (same, treated as a build failure) |

---

## **3. Prerequisites**

### **Required on the host**

| Tool | Purpose | Always required? |
|---|---|---|
| `singularity` | Run fMRIPrep (and standalone FastSurfer) containers | Yes |
| `antsApplyTransforms` | Warp lesion mask to output spaces | Yes |
| `python3` + `nibabel` + `numpy` | NaN-mask tissue probability maps | Yes |
| `KUL_VBG.sh` | Virtual Brain Grafting | Only if `VBG_ENABLED=1` |
| A FastSurfer Singularity image (`SIF_FASTSURFER`) | Standalone surface reconstruction | Only if `SURFACE_RECON=1` |
| FreeSurfer binaries on `PATH` (`mris_preproc`, `mri_surf2surf`, `mris_convert`) | Mapping native surface metrics to fsaverage GIFTI | Only if FastSurfer/VBG surfaces exist for a subject |

### **BIDS layout expected**

```
bids_dir/
├── dataset_description.json
├── participants.tsv
└── sub-<label>/
    └── anat/
        ├── sub-<label>_T1w.nii.gz
        └── sub-<label>_space-T1w_lesion_<LESION_TYPE>roi.nii.gz   ← only for VBG/cost function masking
```

The lesion mask must be in T1w space and follow the naming pattern
`*<LESION_TYPE>roi.nii.gz` (e.g. `*edemacoreroi.nii.gz` for `LESION_TYPE=edemacore`).

---

## **4. Installation**

```bash
# 1. Clone or copy the two files to a directory on your system
mkdir -p /opt/pipeline
cp ANATpipe.sh     /opt/pipeline/
cp ANATpipe_cfg.txt /opt/pipeline/
chmod +x /opt/pipeline/ANATpipe.sh

# 2. Install Python dependencies (if not already present)
pip install nibabel numpy --break-system-packages

# 3. Verify ANTs is in PATH
antsApplyTransforms --version

# 4. Verify Singularity is available
singularity --version

# 5. If SURFACE_RECON will be used, verify FreeSurfer is on PATH
mris_preproc --version
```

The config file is loaded automatically when it sits **next to the script**. You can also place it anywhere and point to it with `--config`.

---

## **5. Configuration reference**

All settings live in `ANATpipe_cfg.txt`. Every setting can be overridden at call-time by exporting an environment variable with the same name before calling the script.

**Priority order (highest → lowest):** inline env var → config file → built-in default.

```bash
SURFACE_RECON=1 ./ANATpipe.sh /bids /out    # inline override wins
```

### **Free/FastSurfer**

| Key | Default | Description |
|---|---|---|
| `FS_LICENSE` | `$FREESURFER_HOME/license.txt` | Path to the FreeSurfer license file |
| `SURFACE_RECON` | `0` | Set to `1` to run FastSurfer surface reconstruction. If VBG runs and produces a grafted image, this passes `-P 2` to `KUL_VBG.sh` so it reconstructs on the grafted T1w. Otherwise (VBG disabled, or VBG fell back for a given subject), `ANATpipe.sh` runs FastSurfer standalone on the original T1w via `SIF_FASTSURFER`. |
| `SIF_FASTSURFER` | *(empty)* | Path to the FastSurfer Singularity image. Required when `SURFACE_RECON=1`. |

### **fMRIPrep**

| Key | Default | Description |
|---|---|---|
| `SIF_FMRI` | *(empty, required)* | Path to the fMRIPrep Singularity image. Update this when upgrading fMRIPrep versions |

### **Lesion**

| Key | Default | Description |
|---|---|---|
| `LESION_TYPE` | *(empty)* | Lesion mask type suffix. Available for glioma: `core`, `edema`, `edemacore`, `necrosis`. Leave empty for stroke patients or healthy controls; `edemacore` is recommended for both VBG and cost-function masking |

### **TemplateFlow**

| Key | Default | Description |
|---|---|---|
| `TEMPLATEFLOW_DIR` | *(empty)* | Path to the TemplateFlow folder. Leave empty to let fMRIPrep handle the download |

### **Output**

| Key | Default | Description |
|---|---|---|
| `OUTPUT_SPACES` | `MNI152NLin6Asym:res-2` | Space-separated list passed to fMRIPrep `--output-spaces`. Add `anat` to also produce native-space outputs |

### **Pipeline behaviour**

| Key | Default | Description |
|---|---|---|
| `DRY_RUN` | `0` | Set to `1` to print all commands without executing them |
| `SKIP_EXISTING` | `1` | Set to `0` to re-run subjects whose `.html` summary report already exists in the output directory |
| `CLEAN_WORK` | `0` | Set to `1` to delete the per-subject fMRIPrep/VBG work directories after each subject, saving disk space |

### **Virtual Brain Grafting**

| Key | Default | Description |
|---|---|---|
| `VBG_BIN` | *(empty)* | Path to the `KUL_VBG.sh` binary. If left empty, the script auto-discovers it from `PATH` |
| `VBG_ENABLED` | `0` | Set to `1` to enable VBG. Only applies to subjects that have a matching lesion mask; subjects without one are handled according to `VBG_FALLBACK` |
| `VBG_FALLBACK` | `0` | `1` = run standard (un-grafted) fMRIPrep when VBG cannot be applied (no mask, VBG failure, or patch-build failure); `0` = skip the subject entirely in those cases |

> **Note:** `VBG_ENABLED` defaults to `0` - VBG is opt-in, not opt-out. For healthy controls or cohorts with no lesions, leave it unset.

---

## **6. Usage**

### **Basic syntax**

```bash
./ANATpipe.sh [--config <cfg>] <bids_dir> <out_dir> [subjects...]
```

### **Batch mode - process all subjects in the BIDS directory**

```bash
./ANATpipe.sh /data/bids /data/derivatives
```

### **Targeted mode - one or more specific subjects**

Pass subject labels as additional arguments. The `sub-` prefix is optional.

```bash
# Without prefix
./ANATpipe.sh /data/bids /data/derivatives 01 02 03

# With prefix (both forms accepted)
./ANATpipe.sh /data/bids /data/derivatives sub-01 sub-02
```

### **Targeted mode - from a text file**

Create a plain text file with one label per line (the `sub-` prefix is optional):

```
sub-01
sub-02
sub-05
```

Then pass the file as the only subject argument:

```bash
./ANATpipe.sh /data/bids /data/derivatives /path/to/subject_list.txt
```

### **Custom config file**

```bash
./ANATpipe.sh --config /path/to/my_cfg.txt /data/bids /data/derivatives
```

### **Inline overrides**

```bash
# Dry run to check what would execute
DRY_RUN=1 ./ANATpipe.sh /data/bids /data/derivatives

# Enable VBG for a lesion cohort
VBG_ENABLED=1 ./ANATpipe.sh /data/bids /data/derivatives sub-01

# Enable surface reconstruction
SURFACE_RECON=1 ./ANATpipe.sh /data/bids /data/derivatives
```

### **SLURM integration**

The script reads `$SLURM_CPUS_PER_TASK` automatically and passes it to fMRIPrep `--nthreads`/`--omp-nthreads`, to VBG `-n`, and to standalone FastSurfer `--threads`. A minimal SLURM job script:

```bash
#!/bin/bash
#SBATCH --job-name=anat_vbg
#SBATCH --cpus-per-task=16
#SBATCH --mem=64G
#SBATCH --time=12:00:00
#SBATCH --output=logs/%x_%j.out

/opt/pipeline/ANATpipe.sh \
    /data/bids \
    /data/derivatives \
    sub-01 sub-02
```

---

## **7. Tutorial: first run step by step**

This tutorial walks through processing a single glioma patient (`sub-XX`) with VBG enabled.

### **Step 1 - Verify your BIDS layout**

```bash
ls /data/bids/sub-XX/anat/
# Expected:
# sub-XX_T1w.nii.gz
# sub-XX_space-T1w_lesion_edemacoreroi.nii.gz
```

### **Step 2 - Edit the config file**

Open `ANATpipe_cfg.txt` and set:

```ini
FS_LICENSE="/path/to/freesurfer/license.txt"
LESION_TYPE="edemacore"
VBG_ENABLED=1
VBG_FALLBACK=0
SURFACE_RECON=0
SKIP_EXISTING=1
CLEAN_WORK=1
```

### **Step 3 - Do a dry run**

```bash
DRY_RUN=1 ./ANATpipe.sh /data/bids /data/derivatives sub-XX
```

You will see every command the script would execute, prefixed with `[DRY RUN]`. Check that the paths look correct before committing to the real run.

### **Step 4 - Run for real**

```bash
./ANATpipe.sh /data/bids /data/derivatives sub-XX
```

Typical runtime on a 32-core node: **~4 hours** (dominated by VBG registration and fMRIPrep).

### **Step 5 - Check the summary**

At the end of the run the script prints a colour-coded summary:

```
-------------------------------------------------------------
 Summary
-------------------------------------------------------------
  Succeeded   (1):   XX
  VBG grafted (1):   XX
  Logs: /data/derivatives/logs/
-------------------------------------------------------------
```

A subject appearing in both **Succeeded** and **VBG grafted** means VBG ran cleanly and fMRIPrep used the grafted image. A subject in **VBG no-mask** ran the standard pipeline (or VBG failed/patch-building failed with fallback enabled).

### **Step 6 - Inspect outputs**

```bash
# fMRIPrep HTML report
open /data/derivatives/sub-XX.html

# NaN-masked tissue probability maps
ls /data/derivatives/sub-XX/features/
# sub-XX_space-MNI152NLin6Asym_res-2_label-GM_probseg.nii.gz
# sub-XX_space-MNI152NLin6Asym_res-2_label-WM_probseg.nii.gz
# ...

# Per-subject log
cat /data/derivatives/logs/XX_*.log
```

---

## **8. Running as a Singularity container**

**Status: not yet implemented.** `ANATpipe.sh` currently runs as a plain Bash script on the host and calls out to `singularity` itself for fMRIPrep and FastSurfer - it is not packaged as a container. The example below describes the **planned** interface for a future `ANATpipe.sif`, so the entire pipeline (ANTs, Python, and the script itself) can travel together and run on any system with Singularity. Do not attempt to run these commands until this section is updated to confirm the image exists.

### **Planned: running the container**

The container will need to reach several resources that live outside it: the host's `singularity` binary (for the nested fMRIPrep/FastSurfer calls), KUL_VBG, all subject data, and the fMRIPrep/FastSurfer `.sif` images. These would be bind-mounted in, for example:

```bash
singularity run \
    --bind /usr/bin/singularity:/usr/bin/singularity \
    --bind /data:/data \
    ANATpipe.sif \
    /data/bids \
    /data/derivatives \
    sub-GMUNIPD0099
```

### **Planned: inline config overrides**

```bash
DRY_RUN=1 singularity run \
    --bind /usr/bin/singularity:/usr/bin/singularity \
    --bind /data:/data \
    ANATpipe.sif \
    /data/bids /data/derivatives sub-01
```

### **Planned: custom config from outside the container**

```bash
singularity run \
    --bind /usr/bin/singularity:/usr/bin/singularity \
    --bind /data:/data \
    --bind /home/user/my_cfg.txt:/opt/pipeline/ANATpipe_cfg.txt \
    ANATpipe.sif \
    /data/bids /data/derivatives
```

---

## **9. Output structure**

```
<out_dir>/
├── sub-<label>.html                         ← fMRIPrep QC report
├── sub-<label>/
│   ├── anat/
│   │   ├── *T1w_brain.nii.gz
│   │   ├── *MNI152NLin6Asym*T1w.nii.gz
│   │   ├── *probseg.nii.gz                  ← tissue probability maps (original)
│   │   └── *xfm.h5                          ← T1w→MNI transforms
│   └── features/
│       ├── *probseg.nii.gz                  ← NaN-masked (if lesion mask found) or
│       │                                        unmasked-but-registered (if not) probability maps
│       └── *_hemi-{L,R}_space-fsaverage_{thickness,sulc,area,curv,volume}.shape.gii
│                                             ← surface metrics on fsaverage, only if
│                                               FastSurfer/VBG surfaces exist for this subject
├── logs/
│   └── <label>_YYYYMMDD_HHMMSS.log
├── vbg/
│   ├── <label>/                             ← VBG proc and output (only if VBG ran)
│   │   ├── proc_VBG/
│   │   └── output_VBG/
│   └── <label>_patched_bids/                ← temporary (deleted after each subject)
└── work/                                    ← fMRIPrep working directory
```

> `features/` always exists once a subject has an `.html` report - its exact contents (NaN-masked vs. unmasked probseg maps, plus GIFTI surface files) depend on whether a lesion mask and/or FastSurfer surfaces are available for that subject. See §10 and §11.

---

## **10. Lesion NaN-masking**

Once a subject has produced `sub-<label>.html` (this run or a previous one), the script always processes its tissue probability maps into `features/` - what it does depends on whether a lesion mask is available:

**If a lesion mask matching `*<LESION_TYPE>roi.nii.gz` exists** in the subject's original anat directory:

1. Finds every `*probseg.nii.gz` in `sub-<label>/anat/` that has a `space-` tag.
2. Looks for the corresponding `from-T1w_to-<space>_mode-image_xfm.h5` transform.
3. Warps the lesion mask to that space with `antsApplyTransforms` (NearestNeighbor interpolation).
4. Runs a small Python script that sets all voxels inside the lesion to `NaN` in the probability map.
5. Saves the result to `sub-<label>/features/`.

Maps where no matching transform is found are skipped with a warning.

**If no lesion mask exists** (healthy controls, `LESION_TYPE` empty, or a lesion cohort subject with no mask on disk): the registered (`space-` tagged) probability maps are copied as-is into `sub-<label>/features/`, with **no** NaN-masking. Native/unregistered maps are skipped. This means `features/` is populated for every subject with a completed run, not only lesion-cohort subjects.

The original files in `anat/` are never modified in either case.

---

## **11. Surface metric mapping to fsaverage**

If FastSurfer/VBG surfaces exist for a subject (`output_VBG/sub-<label>/sub-<label>fastsurfer/sub-<label>/surf/`) and the subject has an `.html` report, the script maps native surface metrics to fsaverage:

1. For `thickness`, `sulc`, and `curv`: `mri_surf2surf` resamples the native metric directly to fsaverage.
2. For `area` and `volume`: `mris_preproc` is used instead (these metrics require areal, not point-wise, resampling).
3. `mris_convert` converts the resampled `.mgh` output to GIFTI, using the fsaverage white surface as the geometry reference.
4. Output: `sub-<label>/features/sub-<label>_hemi-{L,R}_space-fsaverage_<metric>.shape.gii`, for each hemisphere and metric where the native file was found.

Metrics whose native file is missing are skipped with a warning; a failed conversion for one hemisphere/metric does not stop the others from being processed, and does not block later subjects.

---

## **12. Frequently asked questions**

**Can I run this without VBG (healthy subjects)?**
Yes - this is the default. `VBG_ENABLED` defaults to `0`, so unless you explicitly set `VBG_ENABLED=1`, the script runs standard fMRIPrep with no grafting. Leave `LESION_TYPE` empty. Note that `features/` will still be populated with unmasked, registered tissue probability maps (see §10) - there just won't be any NaN-masking.

**Will the original T1w be modified?**
Never. The grafted image is written to `<out_dir>/vbg/<label>/` and placed into a temporary patched BIDS tree (built with copies, not symlinks). The original BIDS directory is only written to once: when `.bidsfilter_<user>.json` is created at its root. Subject data itself is never touched.

**What if only some of my subjects have lesion masks?**
Leave `VBG_FALLBACK=1` (the default). Subjects with a lesion mask go through VBG; subjects without one fall back to the standard pipeline automatically. Set it to `0` only if you want subjects without a mask to be skipped entirely instead.

**Can I run multiple subjects in parallel?**
The script itself is serial - it processes subjects one after another. For parallelism, submit one SLURM job per subject, each calling the script in targeted mode with a single subject label.

**How do I update the fMRIPrep version?**
Change the `SIF_FMRI` path (config or inline override) to point to the new `.sif` file. Nothing else needs to change.

**The VBG grafted T1w from a previous run already exists. Will VBG run again?**
No. At the start of each subject loop the script checks for an existing grafted file matching `VBG_OUTPUT_PATTERN`. If found, it skips VBG and goes straight to building the patched BIDS tree and running fMRIPrep.

**What does `CLEAN_WORK=1` delete exactly?**
It deletes only the per-subject sub-workflow directories:
`<out_dir>/work/fmriprep_*_wf/sub_<label>_wf`
`<out_dir>/vbg/<label>/proc_VBG`
The top-level work directories, and everything under `<out_dir>/vbg/<label>/output_VBG`, are left intact.
