-- ==================================================================================================
-- Project: MIMIC-IV Cohort Extraction for Sepsis-Associated Delirium (SAD) and Statin Exposure
-- File: sad_statin_cohort_github_core.sql
-- Purpose:
--   This script generates a research-ready cohort for analyses of statin exposure patterns and
--   sepsis-associated delirium (SAD) in adult ICU patients with sepsis.
--
-- Scope of this public version:
--   1. Base sepsis cohort (first ICU stay, adults, ICU LOS >= 24 h)
--   2. Sepsis timing from sepsis3
--   3. CAM-ICU feature extraction and SAD ascertainment
--   4. Core mortality outcomes
--   5. Core statin exposure variables
--   6. Statin exposure pattern variables
--   7. Pure lipophilic / pure hydrophilic subcohort indicators
--
-- Notes:
--   - This public version intentionally omits non-essential downstream feature engineering,
--     supplemental treatment extraction, and other project-specific extensions.
--   - Time window for statin exposure: pre-ICU + during ICU.
--   - Adapt itemids and source views if your local MIMIC-IV build differs.
-- ==================================================================================================

SET search_path TO mimiciv_derived, mimiciv_icu, mimiciv_hosp, public;

-- ==================================================================================================
-- 1. Base cohort: adult patients with sepsis, first ICU stay only, ICU LOS >= 24 h
-- Output: sad_cohort_base
-- ==================================================================================================

DROP TABLE IF EXISTS sad_cohort_base;

CREATE TABLE sad_cohort_base AS
WITH first_icu AS (
    SELECT
        subject_id,
        hadm_id,
        stay_id,
        intime,
        outtime,
        los,
        ROW_NUMBER() OVER (PARTITION BY subject_id ORDER BY intime) AS icu_order
    FROM mimiciv_icu.icustays
),
sepsis_patients AS (
    SELECT DISTINCT stay_id
    FROM mimiciv_derived.sepsis3
)
SELECT
    fi.subject_id,
    fi.hadm_id,
    fi.stay_id,
    fi.intime AS icu_intime,
    fi.outtime AS icu_outtime,
    fi.los AS icu_los,
    pat.anchor_age AS age,
    pat.gender,
    adm.race AS ethnicity,
    adm.marital_status,
    adm.insurance,
    adm.admission_type,
    adm.admission_location,
    adm.discharge_location,
    adm.hospital_expire_flag,
    adm.deathtime,
    pat.dod AS death_time
FROM first_icu fi
JOIN mimiciv_hosp.patients pat
    ON fi.subject_id = pat.subject_id
JOIN mimiciv_hosp.admissions adm
    ON fi.hadm_id = adm.hadm_id
WHERE fi.icu_order = 1
  AND fi.los >= 1
  AND pat.anchor_age >= 18
  AND fi.stay_id IN (SELECT stay_id FROM sepsis_patients);

CREATE INDEX idx_sad_cohort_base_stay ON sad_cohort_base(stay_id);

-- ==================================================================================================
-- 2. Sepsis timing and severity
-- Output: sad_sepsis_info
-- ==================================================================================================

DROP TABLE IF EXISTS sad_sepsis_info;

CREATE TABLE sad_sepsis_info AS
SELECT
    s3.stay_id,
    MIN(s3.sofa_time) AS sepsis_time,
    MIN(s3.suspected_infection_time) AS suspicion_time,
    MAX(s3.sofa_score) AS sofa_score
FROM mimiciv_derived.sepsis3 s3
JOIN sad_cohort_base cb
    ON s3.stay_id = cb.stay_id
GROUP BY s3.stay_id;

CREATE INDEX idx_sad_sepsis_info_stay ON sad_sepsis_info(stay_id);

-- ==================================================================================================
-- 3. CAM-ICU feature extraction
-- Output: sad_delirium_features
-- ==================================================================================================

DROP TABLE IF EXISTS sad_delirium_features;

CREATE TABLE sad_delirium_features AS
SELECT DISTINCT
    cb.stay_id,
    ce.charttime,
    ce.itemid,
    ce.valuenum,
    CASE WHEN ce.itemid IN (228337, 228300, 229326) THEN 1 ELSE 0 END AS feat1,
    CASE WHEN ce.itemid IN (228336, 228301, 229325) THEN 1 ELSE 0 END AS feat2,
    CASE WHEN ce.itemid IN (228335, 228303, 229324) THEN 1 ELSE 0 END AS feat3,
    CASE WHEN ce.itemid IN (228302, 228334) THEN 1 ELSE 0 END AS feat4
FROM sad_cohort_base cb
JOIN mimiciv_icu.chartevents ce
    ON cb.hadm_id = ce.hadm_id
WHERE ce.itemid IN (
    228337, 228300, 229326,
    228336, 228301, 229325,
    228335, 228303, 229324,
    228302, 228334
)
  AND ce.charttime >= cb.icu_intime
  AND ce.charttime < cb.icu_outtime
  AND ce.value NOT ILIKE '%Unable to Assess%'
  AND ce.valuenum IS NOT NULL;

CREATE INDEX idx_delirium_features_stay_time ON sad_delirium_features(stay_id, charttime);

-- ==================================================================================================
-- 4. First delirium time and SAD ascertainment
-- Outputs: sad_delirium_first, sad_cohort_final
-- ==================================================================================================

DROP TABLE IF EXISTS sad_delirium_first;

CREATE TABLE sad_delirium_first AS
WITH delirium_assessment AS (
    SELECT
        stay_id,
        charttime,
        COALESCE(MAX(feat1), 0) AS feat1,
        COALESCE(MAX(feat2), 0) AS feat2,
        COALESCE(MAX(feat3), 0) AS feat3,
        COALESCE(MAX(feat4), 0) AS feat4
    FROM sad_delirium_features
    GROUP BY stay_id, charttime
),
cam_evaluation AS (
    SELECT
        stay_id,
        charttime,
        CASE
            WHEN (feat1 + feat2 + feat3 >= 3)
              OR (feat1 + feat2 + feat4 >= 3)
            THEN 1 ELSE 0
        END AS cam_positive
    FROM delirium_assessment
)
SELECT
    stay_id,
    MIN(CASE WHEN cam_positive = 1 THEN charttime END) AS delirium_time,
    MAX(cam_positive) AS delirium_positive
FROM cam_evaluation
GROUP BY stay_id;

CREATE INDEX idx_delirium_first_stay ON sad_delirium_first(stay_id);

DROP TABLE IF EXISTS sad_cohort_final;

CREATE TABLE sad_cohort_final AS
WITH sad_status AS (
    SELECT
        cb.stay_id,
        cb.subject_id,
        cb.hadm_id,
        cb.icu_intime,
        cb.icu_outtime,
        cb.icu_los,
        cb.age,
        cb.gender,
        cb.ethnicity,
        cb.marital_status,
        cb.insurance,
        cb.admission_type,
        cb.admission_location,
        cb.discharge_location,
        cb.hospital_expire_flag,
        cb.deathtime,
        cb.death_time,
        si.sepsis_time,
        si.suspicion_time,
        si.sofa_score,
        df.delirium_time,
        df.delirium_positive,
        CASE
            WHEN df.delirium_positive = 1 AND df.delirium_time < si.sepsis_time THEN 1
            ELSE 0
        END AS delirium_before_sepsis,
        CASE
            WHEN df.delirium_positive = 1 AND df.delirium_time > si.sepsis_time THEN 1
            WHEN df.delirium_positive = 0 THEN 0
            ELSE NULL
        END AS sad,
        CASE
            WHEN df.delirium_time IS NOT NULL AND si.sepsis_time IS NOT NULL
            THEN EXTRACT(EPOCH FROM (df.delirium_time - si.sepsis_time)) / 3600.0
            ELSE NULL
        END AS sepsis_to_delirium_hours
    FROM sad_cohort_base cb
    JOIN sad_sepsis_info si
        ON cb.stay_id = si.stay_id
    LEFT JOIN sad_delirium_first df
        ON cb.stay_id = df.stay_id
)
SELECT *
FROM sad_status
WHERE delirium_before_sepsis = 0;

CREATE INDEX idx_sad_final_cohort_stay ON sad_cohort_final(stay_id);
CREATE INDEX idx_sad_final_cohort_sad ON sad_cohort_final(sad);

-- ==================================================================================================
-- 5. Core mortality outcomes
-- Adds mortality endpoints directly to sad_final_cohort
-- ==================================================================================================

ALTER TABLE sad_final_cohort
    ADD COLUMN IF NOT EXISTS icu_death SMALLINT,
    ADD COLUMN IF NOT EXISTS death_30d SMALLINT,
    ADD COLUMN IF NOT EXISTS death_60d SMALLINT,
    ADD COLUMN IF NOT EXISTS death_90d SMALLINT,
    ADD COLUMN IF NOT EXISTS sad_death_30d SMALLINT,
    ADD COLUMN IF NOT EXISTS sad_death_60d SMALLINT,
    ADD COLUMN IF NOT EXISTS sad_death_90d SMALLINT,
    ADD COLUMN IF NOT EXISTS survival_time_days NUMERIC,
    ADD COLUMN IF NOT EXISTS sad_survival_time_days NUMERIC,
    ADD COLUMN IF NOT EXISTS sadtime_fromicu NUMERIC(10,2),
    ADD COLUMN IF NOT EXISTS sad_during24h SMALLINT;

UPDATE sad_final_cohort
SET
    icu_death = CASE
        WHEN deathtime BETWEEN icu_intime AND icu_outtime THEN 1 ELSE 0
    END,
    death_30d = CASE
        WHEN death_time IS NOT NULL AND death_time <= icu_intime + INTERVAL '30 days' THEN 1 ELSE 0
    END,
    death_60d = CASE
        WHEN death_time IS NOT NULL AND death_time <= icu_intime + INTERVAL '60 days' THEN 1 ELSE 0
    END,
    death_90d = CASE
        WHEN death_time IS NOT NULL AND death_time <= icu_intime + INTERVAL '90 days' THEN 1 ELSE 0
    END,
    sad_death_30d = CASE
        WHEN sad = 1 AND death_time IS NOT NULL AND death_time > delirium_time
         AND death_time <= delirium_time + INTERVAL '30 days' THEN 1 ELSE 0
    END,
    sad_death_60d = CASE
        WHEN sad = 1 AND death_time IS NOT NULL AND death_time > delirium_time
         AND death_time <= delirium_time + INTERVAL '60 days' THEN 1 ELSE 0
    END,
    sad_death_90d = CASE
        WHEN sad = 1 AND death_time IS NOT NULL AND death_time > delirium_time
         AND death_time <= delirium_time + INTERVAL '90 days' THEN 1 ELSE 0
    END,
    survival_time_days = CASE
        WHEN death_time IS NOT NULL THEN LEAST(EXTRACT(EPOCH FROM (death_time - icu_intime)) / 86400.0, 90)
        ELSE 90
    END,
    sad_survival_time_days = CASE
        WHEN sad = 1 AND death_time IS NOT NULL THEN LEAST(EXTRACT(EPOCH FROM (death_time - delirium_time)) / 86400.0, 90)
        WHEN sad = 1 THEN 90
        ELSE NULL
    END,
    sadtime_fromicu = CASE
        WHEN sad = 1 AND delirium_time IS NOT NULL AND icu_intime IS NOT NULL AND delirium_time >= icu_intime
        THEN ROUND((EXTRACT(EPOCH FROM (delirium_time - icu_intime)) / 3600.0)::numeric, 2)
        ELSE NULL
    END,
    sad_during24h = CASE
        WHEN sad = 1 AND delirium_time IS NOT NULL AND icu_intime IS NOT NULL
         AND delirium_time >= icu_intime
         AND delirium_time <= icu_intime + INTERVAL '24 hour' THEN 1
        ELSE 0
    END;

-- ==================================================================================================
-- 6. Statin prescriptions and classification
-- Output: sad_all_statins
-- ==================================================================================================

DROP TABLE IF EXISTS sad_all_statins;

CREATE TABLE sad_all_statins AS
SELECT DISTINCT
    p.subject_id,
    p.hadm_id,
    a.stay_id,
    p.drug AS drug_name_original,
    CASE
        WHEN LOWER(p.drug) LIKE '%atorvastatin%' OR LOWER(p.drug) LIKE '%lipitor%' OR LOWER(p.drug) LIKE '%atorvaliq%' THEN 'atorvastatin'
        WHEN LOWER(p.drug) LIKE '%pravastatin%' OR LOWER(p.drug) LIKE '%pravachol%' OR LOWER(p.drug) LIKE '%lipostat%' OR LOWER(p.drug) LIKE '%mevalotin%' THEN 'pravastatin'
        WHEN LOWER(p.drug) LIKE '%rosuvastatin%' OR LOWER(p.drug) LIKE '%crestor%' OR LOWER(p.drug) LIKE '%vivacor%' OR LOWER(p.drug) LIKE '%roszet%' THEN 'rosuvastatin'
        WHEN LOWER(p.drug) LIKE '%simvastatin%' OR LOWER(p.drug) LIKE '%zocor%' OR LOWER(p.drug) LIKE '%flolipid%' OR LOWER(p.drug) LIKE '%vytorin%' THEN 'simvastatin'
        WHEN LOWER(p.drug) LIKE '%lovastatin%' OR LOWER(p.drug) LIKE '%mevacor%' OR LOWER(p.drug) LIKE '%altoprev%' THEN 'lovastatin'
        WHEN LOWER(p.drug) LIKE '%pitavastatin%' OR LOWER(p.drug) LIKE '%livalo%' OR LOWER(p.drug) LIKE '%zypitamag%' THEN 'pitavastatin'
        WHEN LOWER(p.drug) LIKE '%fluvastatin%' OR LOWER(p.drug) LIKE '%lescol%' THEN 'fluvastatin'
    END AS statin_type,
    CASE
        WHEN LOWER(p.drug) LIKE '%atorvastatin%' OR LOWER(p.drug) LIKE '%lipitor%' OR LOWER(p.drug) LIKE '%atorvaliq%'
          OR LOWER(p.drug) LIKE '%simvastatin%' OR LOWER(p.drug) LIKE '%zocor%' OR LOWER(p.drug) LIKE '%flolipid%' OR LOWER(p.drug) LIKE '%vytorin%'
          OR LOWER(p.drug) LIKE '%lovastatin%' OR LOWER(p.drug) LIKE '%mevacor%' OR LOWER(p.drug) LIKE '%altoprev%'
          OR LOWER(p.drug) LIKE '%pitavastatin%' OR LOWER(p.drug) LIKE '%livalo%' OR LOWER(p.drug) LIKE '%zypitamag%'
          OR LOWER(p.drug) LIKE '%fluvastatin%' OR LOWER(p.drug) LIKE '%lescol%'
        THEN 'lipophilic'
        WHEN LOWER(p.drug) LIKE '%pravastatin%' OR LOWER(p.drug) LIKE '%pravachol%' OR LOWER(p.drug) LIKE '%lipostat%' OR LOWER(p.drug) LIKE '%mevalotin%'
          OR LOWER(p.drug) LIKE '%rosuvastatin%' OR LOWER(p.drug) LIKE '%crestor%' OR LOWER(p.drug) LIKE '%vivacor%' OR LOWER(p.drug) LIKE '%roszet%'
        THEN 'hydrophilic'
    END AS statin_class,
    p.starttime,
    p.stoptime
FROM mimiciv_hosp.prescriptions p
JOIN sad_final_cohort a
    ON p.hadm_id = a.hadm_id
WHERE (
    LOWER(p.drug) LIKE '%atorvastatin%' OR LOWER(p.drug) LIKE '%lipitor%' OR LOWER(p.drug) LIKE '%atorvaliq%' OR
    LOWER(p.drug) LIKE '%pravastatin%' OR LOWER(p.drug) LIKE '%pravachol%' OR LOWER(p.drug) LIKE '%lipostat%' OR LOWER(p.drug) LIKE '%mevalotin%' OR
    LOWER(p.drug) LIKE '%rosuvastatin%' OR LOWER(p.drug) LIKE '%crestor%' OR LOWER(p.drug) LIKE '%vivacor%' OR LOWER(p.drug) LIKE '%roszet%' OR
    LOWER(p.drug) LIKE '%simvastatin%' OR LOWER(p.drug) LIKE '%zocor%' OR LOWER(p.drug) LIKE '%flolipid%' OR LOWER(p.drug) LIKE '%vytorin%' OR
    LOWER(p.drug) LIKE '%lovastatin%' OR LOWER(p.drug) LIKE '%mevacor%' OR LOWER(p.drug) LIKE '%altoprev%' OR
    LOWER(p.drug) LIKE '%pitavastatin%' OR LOWER(p.drug) LIKE '%livalo%' OR LOWER(p.drug) LIKE '%zypitamag%' OR
    LOWER(p.drug) LIKE '%fluvastatin%' OR LOWER(p.drug) LIKE '%lescol%'
);

CREATE INDEX idx_sad_all_statins_stay ON sad_all_statins(stay_id);
CREATE INDEX idx_sad_all_statins_time ON sad_all_statins(starttime);

-- ==================================================================================================
-- 7. Statin exposure indicators: pre-ICU + during ICU
-- Adds exposure variables directly to sad_final_cohort
-- ==================================================================================================

ALTER TABLE sad_final_cohort
    ADD COLUMN IF NOT EXISTS statin_before_ICU_ALL SMALLINT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS statin_ICU_ALL SMALLINT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS statin_qinshui2_before_ICU_ALL SMALLINT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS statin_qinshui2_ICU_ALL SMALLINT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS statin_qinzhi5_before_ICU_ALL SMALLINT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS statin_qinzhi5_ICU_ALL SMALLINT DEFAULT 0,
    ADD COLUMN IF NOT EXISTS statin_4groupV1 SMALLINT,
    ADD COLUMN IF NOT EXISTS statin_typeqinshuiqinzhi SMALLINT,
    ADD COLUMN IF NOT EXISTS sad_cohort_lipo_pure_v1 SMALLINT,
    ADD COLUMN IF NOT EXISTS sad_cohort_hydro_pure_v1 SMALLINT,
    ADD COLUMN IF NOT EXISTS statin_4group_lipo_pure_v1 SMALLINT,
    ADD COLUMN IF NOT EXISTS statin_4group_hydro_pure_v1 SMALLINT;

WITH statin_flags AS (
    SELECT
        c.stay_id,
        MAX(CASE WHEN s.starttime < c.icu_intime THEN 1 ELSE 0 END) AS statin_before_ICU_ALL,
        MAX(CASE WHEN s.starttime >= c.icu_intime AND s.starttime <= c.icu_outtime THEN 1 ELSE 0 END) AS statin_ICU_ALL,
        MAX(CASE WHEN s.starttime < c.icu_intime AND s.statin_class = 'hydrophilic' THEN 1 ELSE 0 END) AS statin_qinshui2_before_ICU_ALL,
        MAX(CASE WHEN s.starttime >= c.icu_intime AND s.starttime <= c.icu_outtime AND s.statin_class = 'hydrophilic' THEN 1 ELSE 0 END) AS statin_qinshui2_ICU_ALL,
        MAX(CASE WHEN s.starttime < c.icu_intime AND s.statin_class = 'lipophilic' THEN 1 ELSE 0 END) AS statin_qinzhi5_before_ICU_ALL,
        MAX(CASE WHEN s.starttime >= c.icu_intime AND s.starttime <= c.icu_outtime AND s.statin_class = 'lipophilic' THEN 1 ELSE 0 END) AS statin_qinzhi5_ICU_ALL
    FROM sad_final_cohort c
    LEFT JOIN sad_all_statins s
        ON c.hadm_id = s.hadm_id
    GROUP BY c.stay_id
)
UPDATE sad_final_cohort t
SET
    statin_before_ICU_ALL = COALESCE(f.statin_before_ICU_ALL, 0),
    statin_ICU_ALL = COALESCE(f.statin_ICU_ALL, 0),
    statin_qinshui2_before_ICU_ALL = COALESCE(f.statin_qinshui2_before_ICU_ALL, 0),
    statin_qinshui2_ICU_ALL = COALESCE(f.statin_qinshui2_ICU_ALL, 0),
    statin_qinzhi5_before_ICU_ALL = COALESCE(f.statin_qinzhi5_before_ICU_ALL, 0),
    statin_qinzhi5_ICU_ALL = COALESCE(f.statin_qinzhi5_ICU_ALL, 0)
FROM statin_flags f
WHERE t.stay_id = f.stay_id;

UPDATE sad_final_cohort
SET statin_4groupV1 = CASE
    WHEN statin_ICU_ALL = 0 AND statin_before_ICU_ALL = 0 THEN 1
    WHEN statin_ICU_ALL = 1 AND statin_before_ICU_ALL = 0 THEN 2
    WHEN statin_ICU_ALL = 1 AND statin_before_ICU_ALL = 1 THEN 3
    WHEN statin_ICU_ALL = 0 AND statin_before_ICU_ALL = 1 THEN 4
    ELSE NULL
END;

UPDATE sad_final_cohort
SET statin_typeqinshuiqinzhi = CASE
    WHEN (statin_qinzhi5_before_ICU_ALL = 1 OR statin_qinzhi5_ICU_ALL = 1)
     AND (statin_qinshui2_before_ICU_ALL = 0 AND statin_qinshui2_ICU_ALL = 0) THEN 1
    WHEN (statin_qinshui2_before_ICU_ALL = 1 OR statin_qinshui2_ICU_ALL = 1)
     AND (statin_qinzhi5_before_ICU_ALL = 0 AND statin_qinzhi5_ICU_ALL = 0) THEN 2
    WHEN (statin_qinshui2_before_ICU_ALL = 1 OR statin_qinshui2_ICU_ALL = 1)
     AND (statin_qinzhi5_before_ICU_ALL = 1 OR statin_qinzhi5_ICU_ALL = 1) THEN 3
    ELSE NULL
END;

-- ==================================================================================================
-- 8. Pure lipophilic / pure hydrophilic subcohorts and type-specific pattern variables
-- ==================================================================================================

UPDATE sad_final_cohort
SET
    sad_cohort_lipo_pure_v1 = 0,
    sad_cohort_hydro_pure_v1 = 0,
    statin_4group_lipo_pure_v1 = NULL,
    statin_4group_hydro_pure_v1 = NULL;

UPDATE sad_final_cohort
SET statin_4group_lipo_pure_v1 = CASE
    WHEN COALESCE(statin_before_ICU_ALL, 0) = 0 AND COALESCE(statin_ICU_ALL, 0) = 0 THEN 1
    WHEN COALESCE(statin_qinshui2_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_ICU_ALL, 0) = 1 THEN 2
    WHEN COALESCE(statin_qinshui2_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_before_ICU_ALL, 0) = 1
     AND COALESCE(statin_qinzhi5_ICU_ALL, 0) = 1 THEN 3
    WHEN COALESCE(statin_qinshui2_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_before_ICU_ALL, 0) = 1
     AND COALESCE(statin_qinzhi5_ICU_ALL, 0) = 0 THEN 4
    ELSE NULL
END;

UPDATE sad_final_cohort
SET statin_4group_hydro_pure_v1 = CASE
    WHEN COALESCE(statin_before_ICU_ALL, 0) = 0 AND COALESCE(statin_ICU_ALL, 0) = 0 THEN 1
    WHEN COALESCE(statin_qinzhi5_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_ICU_ALL, 0) = 1 THEN 2
    WHEN COALESCE(statin_qinzhi5_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_before_ICU_ALL, 0) = 1
     AND COALESCE(statin_qinshui2_ICU_ALL, 0) = 1 THEN 3
    WHEN COALESCE(statin_qinzhi5_before_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinzhi5_ICU_ALL, 0) = 0
     AND COALESCE(statin_qinshui2_before_ICU_ALL, 0) = 1
     AND COALESCE(statin_qinshui2_ICU_ALL, 0) = 0 THEN 4
    ELSE NULL
END;

UPDATE sad_final_cohort
SET sad_cohort_lipo_pure_v1 = CASE WHEN statin_4group_lipo_pure_v1 IS NOT NULL THEN 1 ELSE 0 END,
    sad_cohort_hydro_pure_v1 = CASE WHEN statin_4group_hydro_pure_v1 IS NOT NULL THEN 1 ELSE 0 END;

-- ==================================================================================================
-- 9. Minimal QC queries
-- ==================================================================================================

SELECT
    COUNT(*) AS total_patients,
    SUM(CASE WHEN sad = 1 THEN 1 ELSE 0 END) AS sad_patients,
    SUM(CASE WHEN sad = 0 THEN 1 ELSE 0 END) AS non_sad_patients,
    SUM(CASE WHEN sad IS NULL THEN 1 ELSE 0 END) AS undiagnosed_patients
FROM sad_final_cohort;

SELECT statin_4groupV1, COUNT(*) AS n
FROM sad_final_cohort
GROUP BY statin_4groupV1
ORDER BY statin_4groupV1;

SELECT statin_typeqinshuiqinzhi, COUNT(*) AS n
FROM sad_final_cohort
GROUP BY statin_typeqinshuiqinzhi
ORDER BY statin_typeqinshuiqinzhi;

SELECT statin_4group_lipo_pure_v1, COUNT(*) AS n
FROM sad_final_cohort
WHERE sad_cohort_lipo_pure_v1 = 1
GROUP BY statin_4group_lipo_pure_v1
ORDER BY statin_4group_lipo_pure_v1;

SELECT statin_4group_hydro_pure_v1, COUNT(*) AS n
FROM sad_final_cohort
WHERE sad_cohort_hydro_pure_v1 = 1
GROUP BY statin_4group_hydro_pure_v1
ORDER BY statin_4group_hydro_pure_v1;

-- ==================================================================================================
-- End of public core script
-- ==================================================================================================
