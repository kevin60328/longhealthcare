/* assessment.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const completeReview = (params) => supabase().rpc('complete_review', params);
export const dxImport = (params) => supabase().rpc('dx_import', params);
export const dxResync = (params) => supabase().rpc('dx_resync', params);
export const dxSave = (params) => supabase().rpc('dx_save', params);
export const returnDocument = (params) => supabase().rpc('return_document', params);
export const reviewHabit = (params) => supabase().rpc('review_habit', params);
export const saveAssessment = (params) => supabase().rpc('save_assessment', params);
export const saveReviewDraft = (params) => supabase().rpc('save_review_draft', params);
export const saveSupp = (params) => supabase().rpc('save_supp', params);
export const setNurseNeed = (params) => supabase().rpc('set_nurse_need', params);

/* 資料表查詢與 Edge Function */
export const caseOfDocument = (docId) => supabase().from('documents').select('case_id').eq('id', docId).maybeSingle();
export const diagnosisChanges = (ids) =>
    supabase().from('diagnosis_changes').select('diagnosis_id, from_status, to_status, text_before, text_after, reason, by, at').in('diagnosis_id',
    ids).order('at');
export const reviewDraft = (docId, v) => supabase().from('review_drafts').select('data, updated_at').eq('document_id', docId).eq('version_v', v).maybeSingle();
export const ocrRuns = (docId, v) => supabase().from('ocr_runs').select('mode, run, status, result, error, created_at').eq('document_id',
    docId).eq('version_v', v).order('created_at');
export const runOcr = (body) => supabase().functions.invoke('ocr', { body });
