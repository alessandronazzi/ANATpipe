<figure style="margin-left: 0; text-align: left;">
  <img src="logo.png" style="width: 80%;" alt="">
</figure>

# **ANATpipe - Documentation & Tutorial**

**fMRIPrep anatomical pipeline with Virtual Brain Grafting (VBG), resolution-gated FastSurfer surface reconstruction, longitudinal session support, and lesion mask registration/surface projection**
Version 0.4.1 · October 2026

---

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.ZENODO_ID.svg)](https://doi.org/10.5281/zenodo.ZENODO_ID)
[![License](https://img.shields.io/github/license/alessandronazzi/ANATpipe)](https://github.com/alessandronazzi/ANATpipe/blob/main/LICENSE)
[![Release](https://img.shields.io/github/v/release/alessandronazzi/ANATpipe?include_prereleases)](https://github.com/alessandronazzi/ANATpipe/releases)
[![ORCID](https://img.shields.io/badge/ORCID-0009--0008--1286--9092-A6CE39?logo=orcid&logoColor=white)](https://orcid.org/0009-0008-1286-9092)


## Citation

If you use ANATpipe, please cite it as:

> Nazzi, A. (2026). *ANATpipe* (Version 0.4.1) [Computer software]. Zenodo. https://doi.org/10.5281/zenodo.ZENODO_ID

GitHub's "Cite this repository" button (generated from `CITATION.cff`) provides BibTeX and APA formats.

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
10. [Lesion mask registration & NaN-masking](#10-lesion-mask-registration--nan-masking)
11. [Surface metric mapping & lesion surface projection](#11-surface-metric-mapping--lesion-surface-projection)
12. [Frequently asked questions](#12-frequently-asked-questions)
13. [Design notes](#13-design-notes)

---

## **1. Overview**

`ANATpipe.sh` is a Bash orchestration script that runs the **fMRIPrep anatomical-only pipeline** on one or more BIDS subjects (optionally restricted to specific sessions for longitudinal data), with three optional add-ons:

- **Virtual Brain Grafting (VBG)** lesion inpainting for patients with focal damage (gliomas, stroke, etc.), via `KUL_VBG.sh`.
- **Resolution-gated FastSurfer surface reconstruction**, either produced by VBG itself (on the grafted image) or run standalone by `ANATpipe.sh` directly (on the original image, when VBG isn't used). Surface reconstruction only runs for a given subject/session if its native T1w resolution meets a maximum-voxel-size check (see §11).
- **Lesion mask registration and surface projection**: every lesion mask found in a subject's anat folder is registered to each requested output space (not just the one selected for inpainting/masking), and the selected mask is additionally projected onto the cortical surface in fsnative and fsaverage space.

Alternatives for lesion inpainting will be included in future versions of this pipeline (e.g. neuroLIT).

**Why lesion inpainting?** Surface reconstruction and MNI normalisation are both sensitive to large lesions: missing or abnormal tissue misleads the algorithms and produces poor segmentations. VBG "heals" the T1w image by grafting healthy tissue into the lesion before running fMRIPrep. The original T1w in the BIDS directory is never modified - a copy with the grafted image substituted in is built in a separate, temporary BIDS tree instead.

The usage of fMRIPrep, KUL_VBG, and FastSurfer **does not imply that the respective authors endorse or support this code**.

**What the script does, in order:**

1. Loads settings from a config file (overridable via environment variables).
2. Validates all required tools and paths.
3. Discovers every subject/session combination to process (see §2, Session discovery).
4. For each subject/session:
   - Writes a `.bidsfilter_<user>_<sub>[_ses-<ses>].json` so fMRIPrep picks up the correct T1w and lesion ROI for that session.
   - Checks whether the native T1w meets the resolution requirement (every voxel dimension ≤1.5mm); if `SURFACE_RECON=1` but the check fails (or the T1w can't be found), surface reconstruction is disabled for that subject/session only.
   - Optionally runs VBG to produce a grafted T1w, and builds a patched BIDS tree with the grafted image in place of the original.
   - If surface reconstruction is effectively enabled and no usable FastSurfer surfaces exist yet **and VBG is disabled for the run**, runs standalone FastSurfer on the (un-grafted) T1w.
   - Runs fMRIPrep (Singularity) against the patched tree (or the original tree if VBG wasn't used), reusing any FastSurfer surfaces found.
   - If the run produced an `.html` report: registers every lesion mask found in the subject's anat folder to each output space, NaN-masks the tissue probability maps using only the selected `LESION_TYPE` mask, and (if no lesion mask exists at all) copies the registered tissue probability maps to `features/` unmasked.
   - If FastSurfer/VBG surfaces exist for the subject: maps native surface metrics (thickness, sulc, area, curv, volume) to fsaverage and saves them as GIFTI files in `features/`; if a lesion mask matching `LESION_TYPE` exists and a T1w-to-fsnative transform is available, also projects that lesion mask onto fsnative and fsaverage surfaces.
   - Cleans up temporary/work files.
5. Prints a run summary.

---

## **2. How the pipeline works**

```
BIDS directory
    └── sub-XX[/ses-YY]/anat/
            ├── sub-XX[_ses-YY]_T1w.nii.gz                          ← original, never touched
            └── sub-XX[_ses-YY]_space-T1w_lesion_<type>roi.nii.gz   (optional, any number of types)

          ▼  Session discovery

For each subject: if ses-* subfolders exist, one run is queued per session
(filtered by SESSIONS_FILTER if set). Subjects with no ses-* subfolders are
queued as a single session-less run.

          ▼  Resolution gate (if SURFACE_RECON=1)

res_ok() checks the native T1w with nibabel: every voxel dimension
must be ≤1.5mm. If the check fails, or the native T1w can't be
located, surface reconstruction is disabled for that subject/session only
(EFFECTIVE_SURFACE_RECON=0) - the rest of the run proceeds as normal.

          ▼  (if VBG_ENABLED=1 and lesion mask found)*

KUL_VBG.sh
    └── <out>/vbg/XX[_ses-YY]/output_VBG/sub-XX/
            └── *T1_nat_filled.nii.gz      ← grafted T1w

          ▼

build_patched_bids()
    └── <out>/vbg/sub-XX[_ses-YY]_patched_bids/
            └── sub-XX[/ses-YY]/anat/
                    ├── sub-XX[_ses-YY]_T1w.nii.gz  ← grafted image (replaces original)
                    └── (all other anat files copied, not symlinked; files with
                         "roi" in the name are excluded from the patched tree)

          ▼  (if EFFECTIVE_SURFACE_RECON=1 and no usable surfaces exist yet)**

FastSurfer
    ├── via KUL_VBG.sh (-P 2), on the grafted image        [if VBG ran]
    └── via standalone singularity call in ANATpipe.sh,    [only if VBG_ENABLED=0 for
        on the original T1w                                  the whole run - see §13, Design notes]

          ▼

fMRIPrep (Singularity)
    ├── input  : patched BIDS (or original if VBG skipped/unavailable)
    ├── surfaces : reused via --fs-subjects-dir if FastSurfer/VBG output exists,
    │              otherwise --fs-no-reconall
    └── output : <out>/sub-XX[_ses-YY].html + <out>/sub-XX[/ses-YY]/anat/

          ▼  (if fMRIPrep produced the .html report)

Lesion mask registration (ALL masks found) → features/*desc-lesion_<type>roi.nii.gz
Selected-mask NaN-masking                  → features/*probseg.nii.gz (NaN at lesion)
No mask at all                             → features/*probseg.nii.gz (unmasked, registered as-is)

          ▼  (if FastSurfer/VBG surfaces exist for the subject)

mri_surf2surf / mris_preproc / mris_convert
    → features/sub-XX[_ses-YY]_hemi-{L,R}_space-fsaverage_{thickness,sulc,area,curv,volume}.shape.gii

          ▼  (if a LESION_TYPE mask exists AND a T1w→fsnative transform exists)

mri_vol2surf / mri_surf2surf / mris_convert
    → features/sub-XX[_ses-YY]_hemi-{L,R}_space-fsaverage_desc-lesion_<type>roi.shape.gii
```

\* Applies only to lesion cohorts running with `VBG_ENABLED=1`, and only to subjects/sessions where a matching lesion mask is found.
\*\* `SURFACE_RECON=1` triggers FastSurfer *somewhere* in the pipeline for a given subject/session only if the resolution gate passes. Whether it runs via VBG or standalone depends on VBG state - see §13 for why the standalone path is gated on the batch-level `VBG_ENABLED` flag rather than per-subject fallback state.

### **VBG fallback behaviour**

| Situation | `VBG_FALLBACK=1` | `VBG_FALLBACK=0` |
|---|---|---|
| No lesion mask found | Run standard fMRIPrep | Skip subject/session |
| VBG exits with error | Run standard fMRIPrep | Mark as failed, skip |
| Grafted file not found after VBG | Run standard fMRIPrep | Mark as failed, skip |
| Patched BIDS tree fails to build | Run standard fMRIPrep | (same, treated as a build failure) |

---

## **3. Prerequisites**

### **Required on the host**

| Tool | Purpose | Always required? |
|---|---|---|
| `singularity` | Run fMRIPrep (and standalone FastSurfer) containers | Yes |
| `antsApplyTransforms` | Warp lesion mask(s) to output spaces and to fsnative | Yes |
| `python3` + `nibabel` + `numpy` | NaN-mask tissue probability maps; check T1w voxel resolution | Yes |
| `KUL_VBG.sh` | Virtual Brain Grafting | Only if `VBG_ENABLED=1` |
| A FastSurfer Singularity image (`SIF_FASTSURFER`) | Standalone surface reconstruction | Only if `SURFACE_RECON=1` and `VBG_ENABLED=0` |
| FreeSurfer binaries on `PATH` (`mris_preproc`, `mri_surf2surf`, `mris_convert`, `mri_vol2surf`, `mri_convert`) | Mapping native surface metrics and lesion masks to fsaverage GIFTI | Only if FastSurfer/VBG surfaces exist for a subject |

### **BIDS layout expected**

```
bids_dir/
├── dataset_description.json
├── participants.tsv
└── sub-<label>/
    ├── anat/                                                          ← session-less subject
    │   ├── sub-<label>_T1w.nii.gz
    │   └── sub-<label>_space-T1w_lesion_<type>roi.nii.gz              ← optional, repeatable
    └── ses-<session>/anat/                                            ← longitudinal subject
        ├── sub-<label>_ses-<session>_T1w.nii.gz
        └── sub-<label>_ses-<session>_space-T1w_lesion_<type>roi.nii.gz
```

Any number of lesion masks may be present per subject/session, each following the pattern
`*<type>roi.nii.gz` (e.g. `*edemacoreroi.nii.gz`). All of them are registered to every output space
(§10); only the one matching the configured `LESION_TYPE` is used for VBG, cost-function masking,
NaN-masking, and surface projection.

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
mri_vol2surf --version
```

The config file is loaded automatically when it sits **next to the script**. You can also place it anywhere and point to it with `--config`.

---

## **5. Configuration reference**

All settings live in `ANATpipe_cfg.txt`. Every setting can be overridden at call-time by exporting an environment variable with the same name before calling the script.

**Priority order (highest → lowest):** inline env var → config file → built-in default.

```bash
SURFACE_RECON=1 ./ANATpipe.sh /bids /out    # inline override wins
```

### **FreeSurfer license & FastSurfer**

| Key | Default | Description |
|---|---|---|
| `FS_LICENSE` | `$FREESURFER_HOME/license.txt` | Path to the FreeSurfer license file. **Always required** (fMRIPrep needs it, even with `SURFACE_RECON=0`): the script exits at start-up if the file is not found |
| `SURFACE_RECON` | `0` | Set to `1` to *request* FastSurfer surface reconstruction. Per subject/session, this is only effective if every voxel dimension of the native T1w is ≤1.5mm (see §11). If VBG runs and produces a grafted image for that subject/session, the resolution check being passed also passes `-P 2` to `KUL_VBG.sh` so it reconstructs on the grafted T1w. Otherwise, `ANATpipe.sh` runs FastSurfer standalone on the original T1w via `SIF_FASTSURFER` - **but only when `VBG_ENABLED=0` for the whole run** (see §13). |
| `SIF_FASTSURFER` | *(empty)* | Path to the FastSurfer Singularity image. Required when `SURFACE_RECON=1`. |

### **fMRIPrep**

| Key | Default | Description |
|---|---|---|
| `SIF_FMRI` | *(empty, required)* | Path to the fMRIPrep Singularity image. Update this when upgrading fMRIPrep versions |

> fMRIPrep is always called with `--anat-only --no-msm --no-track-sessions`; these flags are fixed in the script and not configurable. `--nthreads`/`--omp-nthreads` come from `$SLURM_CPUS_PER_TASK` (default 1).

### **Session**

| Key | Default | Description |
|---|---|---|
| `SESSIONS_FILTER` | *(empty)* | Space-separated list of session labels to process (e.g. `T0 T1`), with or without the `ses-` prefix. Leave empty to process all discovered sessions for every subject. |

### **Lesion**

| Key | Default | Description |
|---|---|---|
| `LESION_TYPE` | *(empty)* | Lesion mask type suffix used for VBG, cost-function masking, NaN-masking, and surface projection. Available for glioma: `core`, `edema`, `edemacore`, `necrosis`. Leave empty for stroke patients or healthy controls; `edemacore` is recommended for both VBG and cost-function masking. If `LESION_TYPE=edemacore` but a subject/session has no `*edemacore*roi` mask while a `*core*roi` mask exists, the script falls back to `core` for that subject/session only and logs a warning. Any *other* lesion masks present in the subject's anat folder are still registered to output space (§10), they're just not used for masking/inpainting. |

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
| `VBG_ENABLED` | `0` | Set to `1` to enable VBG. Only applies to subjects/sessions that have a matching lesion mask; those without one are handled according to `VBG_FALLBACK`. Also gates whether standalone FastSurfer can run at all for the whole batch - by design, see §13 |
| `VBG_FALLBACK` | `1` | `1` = run standard (un-grafted) fMRIPrep when VBG cannot be applied (no mask, VBG failure, or patch-build failure); `0` = skip the subject/session entirely in those cases |

> **Note:** `VBG_ENABLED` defaults to `0` - VBG is opt-in, not opt-out. For healthy controls or cohorts with no lesions, leave it unset.

---

## **6. Usage**

### **Basic syntax**

```bash
./ANATpipe.sh [--config <cfg>] <bids_dir> <out_dir> [subjects...]
```

### **Batch mode - process all subjects (and all their sessions) in the BIDS directory**

```bash
./ANATpipe.sh /data/bids /data/derivatives
```

### **Targeted mode - one or more specific subjects**

Pass subject labels as additional arguments. The `sub-` prefix is optional. All of a subject's sessions (filtered by `SESSIONS_FILTER` if set) are queued.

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

# Enable surface reconstruction (still gated per-subject by resolution)
SURFACE_RECON=1 ./ANATpipe.sh /data/bids /data/derivatives

# Restrict to specific sessions
SESSIONS_FILTER="T0 T1" ./ANATpipe.sh /data/bids /data/derivatives sub-01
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

> The directory used in `--output` (here `logs/`) must exist **before** you submit the job. If it doesn't, SLURM silently discards the job output.

### **Logs**

ANATpipe produces three kinds of logs:

| Stream | Where | What it contains |
|---|---|---|
| **Script messages** | Terminal (stdout/stderr) only - **not saved by the script** | Progress, warnings, errors and the final summary. `log`, `log_ok` and `log_warn` print to stdout; `log_err` and `die` print to stderr |
| **Per-subject tool log** | `<out_dir>/logs/<label>[_ses-<session>]_YYYYMMDD_HHMMSS.log` | Merged stdout+stderr of VBG, standalone FastSurfer and fMRIPrep for that subject/session (appended with `tee -a`). The timestamp means reruns never overwrite earlier logs |
| **VBG's own logs** | `<out_dir>/logs/vbg/<label>[_ses-<session>]_KUL_VBG_prep_log_*.txt` | Copied from `proc_VBG` before it is deleted, **only if `CLEAN_WORK=1`**. Otherwise they stay in `<out_dir>/vbg/<label>[_ses-<session>]/proc_VBG/` |

**Capturing the script messages.** Because they are not written to a file, save them yourself:

- **SLURM job:** the SLURM output file (`--output`, plus `--error` if you set it separately) contains them.
- **Terminal run:** redirect both streams, otherwise errors (stderr) are missing from the file:

```bash
./ANATpipe.sh /data/bids /data/derivatives > output_log.txt 2>&1
# or, to watch it live as well:
./ANATpipe.sh /data/bids /data/derivatives 2>&1 | tee output_log.txt
```

Colours are only used when stdout is a terminal, so redirected output is plain text (apart from a few escape codes in the ASCII banner at the top).

**What is not in the per-subject log.** The post-processing stage (lesion registration, NaN-masking, surface metric mapping and lesion surface projection) is not tee'd into it; its messages and errors appear only in the terminal/SLURM output. Temporary `*.log` files left in `features/` by FreeSurfer tools are deleted.

**When asking for help with a failed run**, you will usually need the terminal/SLURM output plus, if a tool failed, the per-subject log.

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
-----------------------------------------------------------
 Summary
-----------------------------------------------------------
  Succeeded   (1):   XX
  VBG grafted (1):   XX
  Logs: /data/derivatives/logs/
-----------------------------------------------------------
```

A subject appearing in both **Succeeded** and **VBG grafted** means VBG ran cleanly and fMRIPrep used the grafted image. A subject in **VBG no-mask** ran the standard pipeline (or VBG failed/patch-building failed with fallback enabled).

### **Step 6 - Inspect outputs**

```bash
# fMRIPrep HTML report
open /data/derivatives/sub-XX.html

# Registered lesion masks and NaN-masked tissue probability maps
ls /data/derivatives/sub-XX/features/
# sub-XX_space-MNI152NLin6Asym_res-2_desc-lesion_edemacoreroi.nii.gz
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
├── sub-<label>[_ses-<session>].html         ← fMRIPrep QC report
├── sub-<label>[/ses-<session>]/
│   ├── anat/
│   │   ├── *T1w_brain.nii.gz
│   │   ├── *MNI152NLin6Asym*T1w.nii.gz
│   │   ├── *probseg.nii.gz                  ← tissue probability maps (original)
│   │   └── *xfm.h5 / *xfm.txt               ← T1w→MNI and T1w→fsnative transforms
│   └── features/
│       ├── *desc-lesion_<type>roi.nii.gz    ← every lesion mask found, registered per output space
│       ├── *probseg.nii.gz                  ← NaN-masked (selected LESION_TYPE) or
│       │                                        unmasked-but-registered (no mask found) probability maps
│       ├── *_hemi-{L,R}_space-fsaverage_{thickness,sulc,area,curv,volume}.shape.gii
│       │                                     ← surface metrics on fsaverage, only if
│       │                                        FastSurfer/VBG surfaces exist for this subject
│       └── *_hemi-{L,R}_space-fsaverage_desc-lesion_<type>roi.shape.gii
│                                             ← selected lesion mask projected to fsaverage surface,
│                                                only if surfaces exist AND a T1w→fsnative transform
│                                                is available AND a LESION_TYPE mask exists
├── logs/
│   ├── <label>[_ses-<session>]_YYYYMMDD_HHMMSS.log   ← VBG / FastSurfer / fMRIPrep output
│   └── vbg/                                          ← KUL_VBG_prep_log_*.txt (only if CLEAN_WORK=1)
├── vbg/
│   ├── <label>[_ses-<session>]/             ← VBG proc and output; also holds standalone
│   │   │                                        FastSurfer surfaces (SURFACE_RECON=1, VBG_ENABLED=0)
│   │   ├── proc_VBG/                        ← only if VBG ran
│   │   └── output_VBG/sub-<label>/sub-<label>fastsurfer/   ← FastSurfer surfaces (VBG or standalone)
│   └── <label>[_ses-<session>]_patched_bids/  ← temporary (deleted after each subject/session)
└── work/                                    ← fMRIPrep working directory
```

> `features/` always exists once a subject has an `.html` report - its exact contents depend on whether lesion masks and/or FastSurfer surfaces are available for that subject/session. See §10 and §11.

---

## **10. Lesion mask registration & NaN-masking**

Once a subject/session has produced its `.html` report (this run or a previous one), the script always processes its tissue probability maps into `features/` - what it does depends on whether lesion masks are available.

**Registering every lesion mask found (new in this version):** the script first lists **all** files matching `*roi.nii.gz` in the subject's original anat directory - not just the one matching `LESION_TYPE`. For each `*probseg.nii.gz` with a `space-` tag in `sub-<label>/anat/`:

1. Looks for the corresponding `from-T1w_to-<space>_mode-image_xfm.h5` transform.
2. If found, warps **every** discovered lesion mask to that space with `antsApplyTransforms` (NearestNeighbor interpolation), skipping any mask that's already been registered for that space in a previous run.
3. Saves each registered mask to `features/` as `sub-<label>_space-<space>_res-2_desc-lesion_<descriptor>roi.nii.gz`, where `<descriptor>` is extracted from that mask's own filename (e.g. `edemacore`, `core`) - so masks of different types don't overwrite each other.

Maps where no matching transform is found are skipped with a warning.

**Selected mask fallback:** with `LESION_TYPE=edemacore`, a subject/session that has no `*edemacore*roi` mask but does have a `*core*roi` mask uses `core` instead (a warning is logged). This is decided per subject/session and applies to VBG, cost-function masking, NaN-masking and surface projection alike.

**NaN-masking (uses only the selected mask):** of all the registered masks produced above, only the one matching the configured `LESION_TYPE` is used to NaN-mask the tissue probability maps:

4. Runs a small Python script that sets all voxels inside that lesion to `NaN` in each registered probability map.
5. Saves the result to `sub-<label>/features/`, overwriting the unmasked copy with the same filename.

**If no lesion mask exists at all** (healthy controls, `LESION_TYPE` empty with no masks on disk): the registered (`space-` tagged) probability maps are copied as-is into `sub-<label>/features/`, with **no** NaN-masking and no lesion-mask registration step. Native/unregistered maps are skipped. This means `features/` is populated for every subject with a completed run, not only lesion-cohort subjects.

The original files in `anat/` are never modified in any case.

---

## **11. Surface metric mapping & lesion surface projection**

### **Resolution gating**

Before any surface reconstruction happens, the script checks the subject/session's native T1w resolution with `res_ok()` (nibabel): every voxel dimension must be ≤1.5mm. Unlike earlier versions, there is no isotropy requirement - an anisotropic acquisition (e.g. thicker slices in one axis) still passes as long as no axis exceeds 1.5mm. If the check fails, or the native T1w can't be located, `EFFECTIVE_SURFACE_RECON` is set to `0` for that subject/session only - the rest of the pipeline (VBG, fMRIPrep, lesion masking) proceeds normally, just without surface reconstruction.

### **Native metric mapping to fsaverage**

If FastSurfer/VBG surfaces exist for a subject (`<out_dir>/vbg/<label>[_ses-<session>]/output_VBG/sub-<label>/sub-<label>fastsurfer/sub-<label>/surf/`) and the subject has an `.html` report, the script maps native surface metrics to fsaverage:

1. For `thickness`, `sulc`, and `curv`: `mri_surf2surf` resamples the native metric directly to fsaverage.
2. For `area` and `volume`: `mris_preproc` is used instead (these metrics require areal, not point-wise, resampling).
3. `mris_convert` converts the resampled `.mgh` output to GIFTI, using the fsaverage white surface as the geometry reference.
4. Output: `sub-<label>[_ses-<session>]_hemi-{L,R}_space-fsaverage_<metric>.shape.gii`, for each hemisphere and metric where the native file was found.

Metrics whose native file is missing are skipped with a warning; a failed conversion for one hemisphere/metric does not stop the others from being processed, and does not block later subjects.

### **Lesion mask surface projection (new in this version)**

If a `LESION_TYPE` lesion mask exists for the subject/session **and** a `from-T1w_to-fsnative_mode-image_xfm.txt` transform is present in the anatomical derivatives, the script also projects that lesion mask onto the cortical surface:

1. `mri_convert` builds an fsnative reference volume from the subject's `orig.mgz`.
2. `antsApplyTransforms` (NearestNeighbor) warps the lesion mask into fsnative space using the existing T1w-to-fsnative transform.
3. `mri_vol2surf` (with `--projfrac-max 0 1 0.1` and nearest-neighbor interpolation) samples the fsnative lesion volume onto each hemisphere's native surface.
4. `mri_surf2surf` (nearest-neighbor mapping) resamples the native-surface lesion projection to fsaverage.
5. `mris_convert` converts the result to GIFTI, using the fsaverage white surface as geometry reference.
6. Output: `sub-<label>[_ses-<session>]_hemi-{L,R}_space-fsaverage_desc-lesion_<LESION_TYPE>roi.shape.gii`.

If `LESION_TYPE` is empty, the output descriptor is `desc-lesion_roi` (no type suffix). If no transform is found, or the mask doesn't exist, this step is skipped entirely with a warning - it does not block native metric mapping or later subjects. All intermediate files are written to a per-subject/session scratch directory under `work/` and removed once the projection completes.

---

## **12. Frequently asked questions**

**Can I run this without VBG (healthy subjects)?**
Yes - this is the default. `VBG_ENABLED` defaults to `0`, so unless you explicitly set `VBG_ENABLED=1`, the script runs standard fMRIPrep with no grafting. Leave `LESION_TYPE` empty. Note that `features/` will still be populated with unmasked, registered tissue probability maps (see §10) - there just won't be any NaN-masking.

**Will the original T1w be modified?**
Never. The grafted image is written to `<out_dir>/vbg/<label>[_ses-<session>]/` and placed into a temporary patched BIDS tree (built with copies, not symlinks). The original BIDS directory is only written to once: when `.bidsfilter_<user>_<label>[_ses-<session>].json` is created at its root. Subject data itself is never touched.

**What if only some of my subjects have lesion masks?**
Leave `VBG_FALLBACK=1` if you want subjects without a mask to fall back to the standard pipeline automatically. Set it to `0` if you want subjects without a mask to be skipped entirely instead.

**Can I run multiple subjects (or sessions) in parallel?**
The script itself is serial - it processes each subject/session pair one after another. For parallelism, submit one SLURM job per subject (or per subject/session), each calling the script in targeted mode with a single subject label and, if needed, `SESSIONS_FILTER` set to one session.

**How do I update the fMRIPrep version?**
Change the `SIF_FMRI` path (config or inline override) to point to the new `.sif` file. Nothing else needs to change.

**The VBG grafted T1w from a previous run already exists. Will VBG run again?**
No. At the start of each subject/session loop the script checks for an existing grafted file matching `VBG_OUTPUT_PATTERN`. If found, it skips VBG and goes straight to building the patched BIDS tree and running fMRIPrep.

**What does `CLEAN_WORK=1` delete exactly?**
It deletes the per-subject sub-workflow directories (`<out_dir>/work/fmriprep_*_wf/sub_<label>_wf`) and `<out_dir>/vbg/<label>[_ses-<session>]/proc_VBG` (after copying any `KUL_VBG_prep_log_*.txt` files to `<out_dir>/logs/vbg/`). The top-level work directories, and everything under `<out_dir>/vbg/<label>[_ses-<session>]/output_VBG`, are left intact.

**Why would a subject with `SURFACE_RECON=1` end up with no surface outputs at all?**
Two possibilities: either the native T1w failed the resolution check (see §11), or - if `VBG_ENABLED=1` for the run and this particular subject/session fell back to standard fMRIPrep (no lesion mask) - standalone FastSurfer won't run for it either, because that branch requires `VBG_ENABLED=0` for the whole run by design. See §13.

---

## **13. Design notes**

**Standalone FastSurfer is gated on the batch-level `VBG_ENABLED` flag, not per-subject fallback state.** The standalone-FastSurfer branch only runs when `VBG_ENABLED=0` for the entire run - it does not fire for individual subjects/sessions that fell back to standard fMRIPrep (even with `VBG_FALLBACK=1` and `SURFACE_RECON=1`). This is intentional: standalone FastSurfer is intended for non-lesioned brains (e.g. Parkinson's and healthy controls), surface reconstruction in lesioned brain should be performed only after lesion inpainting.
