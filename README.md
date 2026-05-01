# MIMIC-IV Sepsis-Associated Delirium (SAD) Cohort with Statin Exposure

## Overview
This repository provides a reproducible SQL pipeline for constructing a research-ready cohort of critically ill patients with sepsis from the MIMIC-IV database. The focus is on investigating the association between statin exposure patterns and sepsis-associated delirium (SAD).

## Data Source
- MIMIC-IV (Medical Information Mart for Intensive Care IV)
- Requires credentialed access via PhysioNet: https://physionet.org/

## Study Population
- Adult patients (age ≥ 18 years)
- First ICU admission only
- ICU length of stay ≥ 24 hours
- Sepsis defined according to Sepsis-3 criteria (mimiciv_derived.sepsis3)

## Outcome Definition
**Sepsis-Associated Delirium (SAD):**
- Identified using CAM-ICU assessments
- Defined as delirium occurring *after* sepsis onset
- Patients with delirium before sepsis are excluded

## Exposure Definition

### 1. Statin Exposure (Primary)
Statin use is defined within:
- Pre-ICU period
- ICU stay

### 2. Statin Use Pattern (4-group classification)
- 1: Never use
- 2: Newly initiated in ICU
- 3: Continued use (pre-ICU + ICU)
- 4: Discontinued (pre-ICU only)

### 3. Statin Type Classification
- Lipophilic statins
- Hydrophilic statins
- Mixed exposure (excluded in subtype analyses)

### 4. Subcohort Definitions
Two subtype cohorts are defined:
- **Pure lipophilic statin cohort**
- **Pure hydrophilic statin cohort**

Each includes:
- Patients exclusively exposed to that statin type
- Patients with no statin exposure (reference group)

## Outputs
Main output table:
- `sad_final_cohort`

Key variables:
- `sad`: Sepsis-associated delirium
- `statin_4groupV1`: Overall statin exposure pattern
- `statin_typeqinshuiqinzhi`: Statin type classification
- `statin_4group_lipo_pure_v1`: Lipophilic statin pattern
- `statin_4group_hydro_pure_v1`: Hydrophilic statin pattern
- `sad_cohort_lipo_pure_v1`: Lipophilic subcohort indicator
- `sad_cohort_hydro_pure_v1`: Hydrophilic subcohort indicator

## File Structure
---- 01_build_sad_statin_cohort.sql # Main SQL pipeline
---- README.md # Project documentation

## Notes
- This is a **public core version** of the extraction pipeline.
- Non-essential feature engineering and project-specific extensions are intentionally omitted.
- Item IDs and variable definitions may require adaptation depending on local database builds.

## Reproducibility
- PostgreSQL recommended
- Compatible with Navicat / pgAdmin
- Ensure correct schema mapping:
  - `mimiciv_icu`
  - `mimiciv_hosp`
  - `mimiciv_derived`

## License
This project is provided for academic research purposes only.
Users must comply with MIMIC-IV data use agreements.

## Contact
For academic collaboration or questions, please contact the repository owner.