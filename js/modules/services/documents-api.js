/* documents.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const addCaseDocument = (params) => supabase().rpc('add_case_document', params);
export const confirmDocDate = (params) => supabase().rpc('confirm_doc_date', params);
export const markIdPending = (params) => supabase().rpc('mark_id_pending', params);
export const remindDocument = (params) => supabase().rpc('remind_document', params);
export const requestDocuments = (params) => supabase().rpc('request_documents', params);
export const reuseFile = (params) => supabase().rpc('reuse_file', params);
export const staffReceipt = (params) => supabase().rpc('staff_receipt', params);
export const submitInstVersion = (params) => supabase().rpc('submit_inst_version', params);
export const submitVersion = (params) => supabase().rpc('submit_version', params);

/* 資料表查詢與 Edge Function */
export const caseOfDocument = (docId) => supabase().from('documents').select('case_id').eq('id', docId).maybeSingle();
export const regularCatalog = () =>
    supabase().from('doc_catalog').select('key, cat, name, fam_name, need, cond, stage, valid_days, why, "where", on_demand').eq('on_demand',
    false).order('sort');
export const ocrRuns = (docId, v) => supabase().from('ocr_runs').select('id, mode, run, status, result, error, created_at').eq('document_id',
    docId).eq('version_v', v).order('created_at');
export const runOcr = (body) => supabase().functions.invoke('ocr', { body });
