# MIMIC-IV screening and 365-day admission search

[screen_mimic_iv.sql](screen_mimic_iv.sql) reconstructs the broad screening step using MIMIC-IV v3.1 source tables. It identifies records for clinical review. It omits historical case lists, case-specific decisions and final cohort reconciliation.

## Run

Run the entire read-only query in an authorized PostgreSQL environment. It reads six tables in `mimiciv_hosp` — `admissions`, `diagnoses_icd`, `d_icd_diagnoses`, `procedures_icd`, `labevents` and `d_labitems`. Adjust the schema name if needed. Keep all patient-level output in that environment.

## Interpret the screen

1. Search the full release for patients with an HBV-related diagnosis code or description. This retrieval step can use a later admission. Check `entry_clue_by_index` to see whether a clue was already present by the potential index admission.
2. Require a broad hepatitis code by that admission and either a cirrhosis code by then or portal hypertension on that admission. The broad B18 prefix includes non-HBV diagnoses. A separate flag identifies chronic HBV or carrier codes. Clinical review establishes etiology.
3. Require at least one current signal. The arrays list diagnostic clues, including nonspecific proxies, peritoneal procedures or paired measurements from one ascites specimen. A pair allows a neutrophil count calculation. It does not establish infection.

## Read the output

Count distinct `(subject_id, index_hadm_id)` pairs for potential indices. In-hospital deaths and invalid discharges retain a `window_status` with a null count. For each searchable index, the query returns all other admissions of the same patient that start **after discharge and no later than 365 days after discharge**. Each match occupies one row. Observation and elective stays remain visible. Overlapping windows may share a later admission.

A zero `candidate_count` leaves one row with a null `candidate_hadm_id`. It means no matching admission was recorded. The query cannot verify complete follow-up or capture care outside the database.

Clinical review determines eligibility, episode continuity, planned care, qualifying decompensation and timing relative to death. The query does not assign outcomes, select the first eligible stay, extract model predictors or reproduce the final analytic cohort.
