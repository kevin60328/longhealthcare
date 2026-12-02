-- 補外鍵索引（2026/12/02 使用者決定；PROGRESS「AI 寫資料庫常見問題」檢查結果）
-- 原因：PostgreSQL 不會自動替「參照別人的欄位」（外鍵欄位）建立索引。沒有索引時，
--   1. 依這個欄位查詢（例如查某案件的所有聯絡人、某份文件的所有補件要求）要整張表逐筆找；
--   2. 刪除或修改被參照的那一筆（例如刪除帳號、刪除文件版本）時，資料庫要逐筆檢查有沒有人參照它。
--   目前測試資料很少感覺不出來，正式上線、案件變多後會變慢。
-- 內容：只新增索引，不改資料、欄位、權限與函式；畫面與功能不變。若要撤回，刪除這些索引即可（drop index）。
-- 範圍：檢查時（2026/12/02）所有沒有索引的外鍵——單一欄位 63 個（habit_reviews.case_id 由下方 (case_id, rev) 的多欄位索引涵蓋，不另建）、多欄位 7 個。
-- 命名沿用既有 migration 的寫法（create index on …，由資料庫自動命名）；加上 if not exists 的同等效果不適用於自動命名，所以這個檔案只執行一次（db:push 會記錄已套用）。

-- assessment_items
create index on public.assessment_items (document_id);   -- 參照 documents

-- assessments
create index on public.assessments ("by");   -- 參照 profiles
create index on public.assessments (case_id);   -- 參照 cases
create index on public.assessments (coord_by);   -- 參照 profiles

-- care_card_caregivers
create index on public.care_card_caregivers (caregiver_id);   -- 參照 profiles

-- care_cards
create index on public.care_cards (opened_by);   -- 參照 profiles
create index on public.care_cards (updated_by);   -- 參照 profiles

-- case_assignments
create index on public.case_assignments ("by");   -- 參照 profiles
create index on public.case_assignments (case_id);   -- 參照 cases
create index on public.case_assignments (from_nurse_id);   -- 參照 profiles
create index on public.case_assignments (nurse_id);   -- 參照 profiles

-- case_deposits
create index on public.case_deposits (updated_by);   -- 參照 profiles

-- case_visits
create index on public.case_visits (updated_by);   -- 參照 profiles

-- cases
create index on public.cases (closed_by);   -- 參照 profiles
create index on public.cases (confirmed_by);   -- 參照 profiles
create index on public.cases (handover_by);   -- 參照 profiles
create index on public.cases (signed_by);   -- 參照 profiles

-- consents
create index on public.consents (signed_by);   -- 參照 profiles
create index on public.consents (verified_by);   -- 參照 profiles
create index on public.consents (withdrawn_by);   -- 參照 profiles
create index on public.consents (proof_document_id, case_id);   -- 多欄位外鍵 consents_proof_same_case

-- contacts
create index on public.contacts (case_id);   -- 參照 cases
create index on public.contacts (updated_by);   -- 參照 profiles

-- diagnoses
create index on public.diagnoses (added_by);   -- 參照 profiles
create index on public.diagnoses (case_id);   -- 參照 cases
create index on public.diagnoses (confirmed_by);   -- 參照 profiles
create index on public.diagnoses (source_document, source_version);   -- 多欄位外鍵 diagnoses_source_fk
create index on public.diagnoses (source_document, case_id);   -- 多欄位外鍵 diagnoses_source_same_case

-- diagnosis_changes
create index on public.diagnosis_changes ("by");   -- 參照 profiles
create index on public.diagnosis_changes (diagnosis_id);   -- 參照 diagnoses

-- document_need_asks
create index on public.document_need_asks (asked_by);   -- 參照 profiles
create index on public.document_need_asks (document_id);   -- 參照 documents
create index on public.document_need_asks (done_by);   -- 參照 profiles

-- document_need_changes
create index on public.document_need_changes ("by");   -- 參照 profiles
create index on public.document_need_changes (document_id);   -- 參照 documents

-- document_reminders
create index on public.document_reminders ("by");   -- 參照 profiles
create index on public.document_reminders (document_id);   -- 參照 documents

-- document_requests
create index on public.document_requests (closed_by);   -- 參照 profiles
create index on public.document_requests (closed_fix_by);   -- 參照 profiles
create index on public.document_requests (created_by);   -- 參照 profiles
create index on public.document_requests (superseded_by);   -- 參照 document_requests

-- document_returns
create index on public.document_returns ("by");   -- 參照 profiles
create index on public.document_returns (document_id, version_v);   -- 多欄位外鍵 document_returns_version_fk

-- document_versions
create index on public.document_versions (date_by);   -- 參照 profiles
create index on public.document_versions (id_checked_by);   -- 參照 profiles
create index on public.document_versions (nurse_by);   -- 參照 profiles
create index on public.document_versions (uploaded_by);   -- 參照 profiles
create index on public.document_versions (from_document_id, from_version);   -- 多欄位外鍵 version_from_fk

-- document_views
create index on public.document_views (viewer);   -- 參照 profiles

-- documents
create index on public.documents (catalog_key);   -- 參照 doc_catalog

-- habit_card_sections
create index on public.habit_card_sections (updated_by);   -- 參照 profiles

-- habit_cards
create index on public.habit_cards (draft_updated_by);   -- 參照 profiles

-- habit_reviews
create index on public.habit_reviews (reviewed_by);   -- 參照 profiles
create index on public.habit_reviews (case_id, rev);   -- 多欄位外鍵 habit_reviews_rev_fk

-- habit_submissions
create index on public.habit_submissions (submitted_by);   -- 參照 profiles

-- mail_attempts
create index on public.mail_attempts ("by");   -- 參照 profiles
create index on public.mail_attempts (job_id);   -- 參照 mail_jobs

-- mail_jobs
create index on public.mail_jobs (case_id);   -- 參照 cases
create index on public.mail_jobs (claim_by);   -- 參照 profiles

-- medical_facts
create index on public.medical_facts (confirmed_by);   -- 參照 profiles

-- notices
create index on public.notices (case_id);   -- 參照 cases

-- ocr_runs
create index on public.ocr_runs (created_by);   -- 參照 profiles
create index on public.ocr_runs (document_id, version_v);   -- 多欄位外鍵 ocr_runs_version_fk

-- org_settings
create index on public.org_settings (updated_by);   -- 參照 profiles

-- resident_conflicts
create index on public.resident_conflicts (resident_id);   -- 參照 residents
create index on public.resident_conflicts (resolved_by);   -- 參照 profiles

-- retention_holds
create index on public.retention_holds ("by");   -- 參照 profiles
create index on public.retention_holds (case_id);   -- 參照 cases

-- review_drafts
create index on public.review_drafts (updated_by);   -- 參照 profiles
