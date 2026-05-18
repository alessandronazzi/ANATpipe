<style>
  h1, h2 {
    color: #01796F !important;
  }
</style>

<figure style="margin-left: 0; text-align: left;">
  <img src="ascii-art-text (1).png" style="width: 80%;" alt="">
</figure>

# **ANATpipe - Documentation & Tutorial**

**fMRIPrep anatomical pipeline with Virtual Brain Grafting (VBG)**  
Version 0.1 · May 2026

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
11. [Frequently asked questions](#11-frequently-asked-questions)

---

## **1. Overview**

`ANATpipe.sh` is a Bash orchestration script that runs the **fMRIPrep anatomical-only pipeline** on one or more BIDS subjects, with optional **Virtual Brain Grafting (VBG)** lesion inpainting for patients with focal damage (gliomas, stroke, etc.). Alternative for lesion inpainting will be included in future versions of this pipeline (e.g. neuroLIT). 

**Why lesion inpainting?** Surface reconstruction and MNI normalisation are both sensitive to large lesions: missing or abnormal tissue misleads the algorithms and produces poor segmentations. VBG "heals" the T1w image by grafting healthy template tissue into the lesion before running fMRIPrep, then discards the grafted image afterwards. The original T1w in the BIDS directory is never modified.

The usage of fMRIPrep and KUL_VBG **does not imply that the respective authors endorse or support this code**. 

**What the script does, in order:**

1. Loads settings from a config file (overridable via environment variables).
2. Validates all required tools and paths.
3. Writes a `.bidsfilter.json` so fMRIPrep picks up the correct T1w and lesion ROI.
4. For each subject:
   - Optionally runs VBG to produce a grafted T1w.
   - Builds a lightweight patched BIDS tree (symlinks + swapped T1w).
   - Runs fMRIPrep (Singularity) against the patched tree.
   - Maps the lesion mask to each output space and NaN-masks the tissue probability maps.
   - Cleans up temporary files.
5. Prints a run summary.

---

## **2. How the pipeline works**

```
BIDS directory
    └── sub-XX/anat/
            ├── sub-XX_T1w.nii.gz          ← original, never touched
            └── sub-XX_space-T1w_lesion_edemacoreroi.nii.gz

          ▼  (if VBG_ENABLED=1 and lesion mask found)

KUL_VBG.sh
    └── output_VBG/sub-XX/
            └── *T1_nat_filled.nii.gz      ← grafted T1w

          ▼

build_patched_bids()
    └── <out>/vbg/sub-XX_patched_bids/
            └── sub-XX/anat/
                    ├── sub-XX_T1w.nii.gz  ← grafted image (replaces original)
                    └── (all other anat files symlinked)

          ▼

fMRIPrep (Singularity)
    ├── input  : patched BIDS (or original if VBG skipped)
    └── output : <out>/sub-XX/

          ▼  (if fMRIPrep succeeded and lesion mask exists)

antsApplyTransforms  → lesion mask warped to each output space
python3 nan_masking  → NaN inserted into tissue probability maps at lesion voxels

          ▼

<out>/sub-XX/features/*probseg.nii.gz   ← NaN-masked probability maps
```

### **VBG fallback behaviour**

| Situation | `VBG_FALLBACK=1` | `VBG_FALLBACK=0` |
|---|---|---|
| No lesion mask found | Run standard fMRIPrep | Skip subject |
| VBG exits with error | Run standard fMRIPrep | Mark as failed, skip |
| Grafted file not found after VBG | Run standard fMRIPrep | Mark as failed, skip |

---

## **3. Prerequisites**

### **Required on the host**

| Tool | Purpose | Minimum version |
|---|---|---|
| `singularity` | Run fMRIPrep container | 3.x |
| `antsApplyTransforms` | Warp lesion mask to output spaces | ANTs 2.3+ |
| `python3` + `nibabel` + `numpy` | NaN-mask tissue probability maps | Python 3.8+ |
| `KUL_VBG.sh` | Virtual Brain Grafting | v0.61+ |


### **BIDS layout expected**

```
bids_dir/
├── dataset_description.json
├── participants.tsv
└── sub-<label>/
    └── anat/
        ├── sub-<label>_T1w.nii.gz
        └── sub-<label>_space-T1w_lesion_<LESION_TYPE>roi.nii.gz   ← only for VBG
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
```

The config file is loaded automatically when it sits **next to the script**. You can also place it anywhere and point to it with `--config`.

---

## **5. Configuration reference**

All settings live in `ANATpipe_cfg.txt`. Every setting can be overridden at call-time by exporting an environment variable with the same name before calling the script.

**Priority order (highest → lowest):** inline env var → config file → built-in default.

```bash
SURFACE_RECON=1 ./ANATpipe.sh /bids /out    # inline override wins
```

### **FreeSurfer**

| Key | Default | Description |
|---|---|---|
| `FS_LICENSE` | `$FREESURFER_HOME/license.txt` | Path to the FreeSurfer license file. |
| `SURFACE_RECON` | `0` | Set to `1` to pass `-P 2` to VBG and run FastSurfer surface reconstruction on the grafted T1w before fMRIPrep. |

### **fMRIPrep**

| Key | Default | Description |
|---|---|---|
| `SIF_FMRI` | `-` | Path to the fMRIPrep Singularity image. Update this when upgrading fMRIPrep versions. |

### **Lesion**

| Key | Default | Description |
|---|---|---|
| `LESION_TYPE` | *(empty)* | Lesion mask type suffix. Available for glioma: `core`, `edema`, `edemacore`, `necrosis`. Leave empty for stroke patients. `edemacore` is recommended for both VBG and cost-function masking. |

### **Output**

| Key | Default | Description |
|---|---|---|
| `OUTPUT_SPACES` | `MNI152NLin6Asym:res-2` | Space-separated list passed to fMRIPrep `--output-spaces`. Add `anat` to also produce native-space outputs (brain mask, tissue probability maps). |

### **Pipeline behaviour**

| Key | Default | Description |
|---|---|---|
| `DRY_RUN` | `0` | Set to `1` to print all commands without executing them. Useful for verifying the setup before committing to a full run. |
| `SKIP_EXISTING` | `1` | Set to `0` to re-run subjects whose `.html` summary report already exists in the output directory. |
| `CLEAN_WORK` | `1` | Set to `1` to delete the per-subject fMRIPrep work directory after each successful run, saving disk space. |

### **Virtual Brain Grafting**

| Key | Default | Description |
|---|---|---|
| `VBG_BIN` | `-` | Path to the `KUL_VBG.sh` binary. If left empty the script auto-discovers it from `PATH`. |
| `VBG_ENABLED` | `1` | Set to `1` to enable VBG for all subjects. Subjects without a lesion mask are handled according to `VBG_FALLBACK`. |
| `VBG_FALLBACK` | `0` | `1` = run standard (un-grafted) fMRIPrep when VBG cannot be applied. `0` = skip the subject entirely. |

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

# Disable VBG for a quick test
VBG_ENABLED=0 ./ANATpipe.sh /data/bids /data/derivatives sub-01

# Enable surface reconstruction
SURFACE_RECON=1 ./ANATpipe.sh /data/bids /data/derivatives
```

### **SLURM integration**

The script reads `$SLURM_CPUS_PER_TASK` automatically and passes it to fMRIPrep `--nthreads` and `--omp-nthreads`, and to VBG `-n`. A minimal SLURM job script:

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
VBG_FALLBACK=0       # fail loudly if VBG cannot run
SURFACE_RECON=0      # skip FastSurfer for now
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

Typical runtime on a 16-core node: **2–4 hours** (dominated by VBG registration and fMRIPrep).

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

A subject appearing in both **Succeeded** and **VBG grafted** means VBG ran cleanly and fMRIPrep used the grafted image. A subject in **VBG no-mask** ran the standard pipeline (or VBG failed with fallback enabled).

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

**In a future version**, the entire pipeline will be packaged into a single `.sif` image so that ANTs, Python, and the script itself travel together and run on any system with Singularity.

### **Run the container**

The container needs to reach several resources that live outside it - the host's `singularity` binary (for the nested fMRIPrep call), KUL_VBG, all subject data, and the fMRIPrep `.sif`. Bind-mount them all:

```bash
singularity run \
    --bind /usr/bin/singularity:/usr/bin/singularity \
    --bind /data:/data \
    ANATpipe.sif \
    /data/bids \
    /data/derivatives \
    sub-GMUNIPD0099
```

The single `--bind /data:/data` covers the BIDS directory, output directory, fMRIPrep `.sif`, VBG binary, and subject data - since they all live under `/data` in this exemplar setup.

### **Inline config overrides still work**

```bash
DRY_RUN=1 singularity run \
    --bind /usr/bin/singularity:/usr/bin/singularity \
    --bind /data:/data \
    ANATpipe.sif \
    /data/bids /data/derivatives sub-01
```

### **Custom config from outside the container**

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
│       └── *probseg.nii.gz                  ← NaN-masked probability maps
├── logs/
│   └── <label>_YYYYMMDD_HHMMSS.log
├── vbg/
│   ├── <label>/                             ← VBG proc and output
│   │   ├── proc_VBG/
│   │   └── output_VBG/
│   └── <label>_patched_bids/               ← temporary (deleted after run)
└── work/                                    ← fMRIPrep working directory
```

> `features/` contains the same files as `anat/` but with NaN voxels at the lesion site.

---

## **10. Lesion NaN-masking**

After fMRIPrep finishes, the script automatically:

1. Finds every `*probseg.nii.gz` in `sub-<label>/anat/` that has a `space-` tag.
2. Looks for the corresponding `from-T1w_to-<space>_mode-image_xfm.h5` transform.
3. Warps the lesion mask to that space with `antsApplyTransforms` (NearestNeighbor interpolation).
4. Runs a small Python script that sets all voxels inside the lesion to `NaN` in the probability map.
5. Saves the result to `sub-<label>/features/`.

Maps where no matching transform is found are skipped with a warning. The original files in `anat/` are never modified.

This step is **only triggered when all of the following are true:**

- fMRIPrep exited successfully.
- `LESION_TYPE` is set (non-empty).
- A lesion mask matching `*<LESION_TYPE>roi.nii.gz` exists in the subject's anat directory.

---

## **11. Frequently asked questions**

**Can I run this without VBG (healthy subjects)?**  
Yes. Set `VBG_ENABLED=0` in the config and leave `LESION_TYPE` empty. The script will run standard fMRIPrep with no grafting and no NaN-masking.

**Will the original T1w be modified?**  
Never. The grafted image is written to `<out_dir>/vbg/<label>/` and placed into a temporary patched BIDS tree. The original BIDS directory is only written to once: when the `.bidsfilter.json` is created at its root. Subject data is never touched.

**What if only some of my subjects have lesion masks?**  
Set `VBG_FALLBACK=1`. Subjects with a lesion mask go through VBG; subjects without one fall back to the standard pipeline automatically.

**Can I run multiple subjects in parallel?**  
The script itself is serial - it processes subjects one after another. For parallelism, submit one SLURM job per subject, each calling the script in targeted mode with a single subject label.

**How do I update the fMRIPrep version?**  
Change the `SIF_FMRI` path at the top of the script to point to the new `.sif` file. Nothing else needs to change.

**The VBG grafted T1w from a previous run already exists. Will VBG run again?**  
No. At the start of each subject loop the script checks for an existing grafted file matching `VBG_OUTPUT_PATTERN`. If found, it skips VBG and goes straight to building the patched BIDS tree and running fMRIPrep.

**What does `CLEAN_WORK=1` delete exactly?**  
It deletes only the per-subject sub-workflow directory inside the fMRIPrep work folder:  
`<out_dir>/work/fmriprep_*_wf/sub_<label>_wf`  
The top-level work directory and other subjects' work directories are left intact.
