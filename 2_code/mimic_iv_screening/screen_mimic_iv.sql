-- MIMIC-IV v3.1 | PostgreSQL | read-only screening for clinical review
-- Reconstructed from the source-based branch of the study screen.
-- No study-specific case lists, adjudications, model inputs or outcome labels.
WITH hbv_entry AS (
    -- Search the full release. This gate retrieves histories for review only.
    SELECT DISTINCT d.subject_id, d.hadm_id
    FROM mimiciv_hosp.diagnoses_icd AS d
    LEFT JOIN mimiciv_hosp.d_icd_diagnoses AS x USING (icd_code, icd_version)
    WHERE (d.icd_version = 9 AND replace(trim(d.icd_code), '.', '') ~ '^(0702|0703|V0261)')
       OR (d.icd_version = 10 AND replace(trim(d.icd_code), '.', '') ~ '^(B16|B180|B181|B1910|B1911|Z2251)')
       OR lower(x.long_title) LIKE '%hepatitis b%'
), subjects AS (
    SELECT DISTINCT subject_id FROM hbv_entry
), codes AS (
    SELECT d.subject_id, d.hadm_id, d.icd_version AS v,
           upper(replace(trim(d.icd_code), '.', '')) AS c
    FROM mimiciv_hosp.diagnoses_icd AS d
    JOIN subjects USING (subject_id)
), dx AS (
    -- Broad historical codes and admission-specific review signals.
    -- The B18 prefix intentionally includes non-HBV diagnoses.
    SELECT subject_id, hadm_id,
           bool_or((v = 9 AND c ~ '^(0702|0703|V0261)') OR
                   (v = 10 AND c ~ '^(B16|B18|B191|Z2251)')) AS hepatitis_screen,
           bool_or((v = 9 AND c IN ('07022','07023','07032','07033','V0261')) OR
                   (v = 10 AND c IN ('B180','B181','Z2251'))) AS chronic_hbv_or_carrier,
           bool_or((v = 9 AND c IN ('5712','5715','5716')) OR
                   (v = 10 AND c IN ('K717','K743','K744','K745','K7460','K7469','K7030','K7031'))) AS cirrhosis,
           bool_or((v = 9 AND c = '5723') OR (v = 10 AND c = 'K766')) AS portal_htn,
           bool_or((v = 9 AND c IN ('4560','45620')) OR (v = 10 AND c IN ('I8501','I8511'))) AS bleeding_varices,
           bool_or((v = 9 AND c ~ '^7895') OR (v = 10 AND (c ~ '^R18' OR c = 'K7031'))) AS ascites,
           bool_or((v = 9 AND c = '5722') OR (v = 10 AND c = 'K7682')) AS hepatic_encephalopathy,
           bool_or((v = 9 AND c IN ('0700','07020','07021','07022','07023','07041','07042','07043','07044','07049','0706','07071')) OR
                   (v = 10 AND c IN ('B150','B160','B162','B1711','B190','B1911','B1921','K7041','K7201','K7211','K7291'))) AS hepatic_coma_proxy,
           bool_or((v = 9 AND c ~ '^3483') OR (v = 10 AND c ~ '^(G934|G92)')) AS nonspecific_encephalopathy,
           bool_or((v = 9 AND c = '5724') OR (v = 10 AND c = 'K767')) AS hepatorenal_syndrome,
           bool_or((v = 9 AND c ~ '^584') OR (v = 10 AND c ~ '^N17')) AS acute_kidney_injury,
           bool_or((v = 9 AND c = '56723') OR (v = 10 AND c = 'K652')) AS spontaneous_bacterial_peritonitis
    FROM codes
    GROUP BY subject_id, hadm_id
), procedures AS (
    SELECT DISTINCT p.subject_id, p.hadm_id
    FROM mimiciv_hosp.procedures_icd AS p
    JOIN subjects USING (subject_id)
    WHERE upper(replace(trim(p.icd_code), '.', '')) ~ '^(5491$|0W9G)'
), ascites_samples AS (
    -- A valid pair from one ascites specimen only indicates that PMN can be calculated.
    SELECT l.subject_id, l.hadm_id, l.specimen_id
    FROM mimiciv_hosp.labevents AS l
    JOIN subjects USING (subject_id)
    JOIN mimiciv_hosp.d_labitems AS d USING (itemid)
    WHERE l.itemid IN (52065, 51125) AND lower(d.fluid) = 'ascites'
      AND l.hadm_id IS NOT NULL AND l.specimen_id IS NOT NULL
      AND l.valuenum IS NOT NULL AND l.valuenum <> 'NaN'::double precision
    GROUP BY l.subject_id, l.hadm_id, l.specimen_id
    HAVING bool_or(l.itemid = 52065 AND l.valueuom = '#/uL' AND l.valuenum >= 0)
       AND bool_or(l.itemid = 51125 AND l.valueuom = '%' AND l.valuenum BETWEEN 0 AND 100)
), paired_labs AS (
    SELECT DISTINCT subject_id, hadm_id FROM ascites_samples
), stays AS (
    -- Keep all admission types, including observation stays and stays without diagnoses.
    SELECT a.subject_id, a.hadm_id, a.admittime, a.dischtime, a.admission_type,
           a.hospital_expire_flag, a.deathtime,
           bool_or(e.hadm_id IS NOT NULL) OVER history AS entry_clue_by_index,
           bool_or(coalesce(d.hepatitis_screen, false)) OVER history AS hepatitis_by_index,
           bool_or(coalesce(d.chronic_hbv_or_carrier, false)) OVER history AS chronic_hbv_or_carrier_by_index,
           bool_or(coalesce(d.cirrhosis, false)) OVER history AS cirrhosis_by_index,
           coalesce(d.portal_htn, false) AS current_portal_htn,
           array_remove(ARRAY[
               CASE WHEN d.bleeding_varices THEN 'bleeding_varices' END,
               CASE WHEN d.ascites THEN 'ascites' END,
               CASE WHEN d.hepatic_encephalopathy THEN 'hepatic_encephalopathy' END,
               CASE WHEN d.hepatic_coma_proxy THEN 'hepatic_coma_proxy' END,
               CASE WHEN d.nonspecific_encephalopathy THEN 'nonspecific_encephalopathy' END,
               CASE WHEN d.hepatorenal_syndrome THEN 'hepatorenal_syndrome' END,
               CASE WHEN d.acute_kidney_injury THEN 'acute_kidney_injury' END,
               CASE WHEN d.spontaneous_bacterial_peritonitis THEN 'spontaneous_bacterial_peritonitis' END,
               CASE WHEN p.hadm_id IS NOT NULL THEN 'peritoneal_procedure' END,
               CASE WHEN l.hadm_id IS NOT NULL THEN 'ascites_pmn_pair' END
           ], NULL) AS signals
    FROM mimiciv_hosp.admissions AS a
    JOIN subjects USING (subject_id)
    LEFT JOIN hbv_entry AS e USING (subject_id, hadm_id)
    LEFT JOIN dx AS d USING (subject_id, hadm_id)
    LEFT JOIN procedures AS p USING (subject_id, hadm_id)
    LEFT JOIN paired_labs AS l USING (subject_id, hadm_id)
    WHERE a.admittime IS NOT NULL
    WINDOW history AS (PARTITION BY a.subject_id ORDER BY a.admittime
                       RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
), potential_indices AS (
    SELECT s.*,
           CASE WHEN hospital_expire_flag = 1 OR deathtime IS NOT NULL THEN 'in_hospital_death'
                WHEN dischtime IS NULL OR dischtime < admittime THEN 'invalid_discharge'
                ELSE 'searchable' END AS window_status
    FROM stays AS s
    WHERE hepatitis_by_index AND (cirrhosis_by_index OR current_portal_htn)
      AND cardinality(signals) > 0
)
-- Retain every matching later stay, even when it has no screening signals.
-- A null candidate preserves the index. No event label is inferred.
SELECT i.subject_id, i.hadm_id AS index_hadm_id, i.admittime AS index_admittime,
       i.dischtime AS index_dischtime, i.admission_type AS index_admission_type,
       i.entry_clue_by_index, i.chronic_hbv_or_carrier_by_index,
       i.cirrhosis_by_index, i.current_portal_htn, i.signals AS index_signals,
       i.window_status,
       CASE WHEN i.window_status = 'searchable' THEN
           count(f.hadm_id) OVER (PARTITION BY i.subject_id, i.hadm_id)
       END AS candidate_count,
       f.hadm_id AS candidate_hadm_id, f.admittime AS candidate_admittime,
       f.admittime - i.dischtime AS time_after_discharge,
       f.admission_type AS candidate_admission_type, f.signals AS candidate_signals
FROM potential_indices AS i
LEFT JOIN stays AS f ON i.window_status = 'searchable'
                    AND f.subject_id = i.subject_id AND f.hadm_id <> i.hadm_id
                    AND f.admittime > i.dischtime
                    AND f.admittime <= i.dischtime + INTERVAL '365 days'
ORDER BY i.subject_id, i.admittime, i.hadm_id, f.admittime, f.hadm_id;
