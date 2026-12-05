/* cases.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const askNurseNeed = (params) => supabase().rpc('ask_nurse_need', params);
export const assignNurse = (params) => supabase().rpc('assign_nurse', params);
export const caseConflicts = (params) => supabase().rpc('case_conflicts', params);
export const confirmCase = (params) => supabase().rpc('confirm_case', params);
export const conflictNote = (params) => supabase().rpc('conflict_note', params);
export const coordinate = (params) => supabase().rpc('coordinate', params);
export const rejectApplication = (params) => supabase().rpc('reject_application', params);
export const saveVisit = (params) => supabase().rpc('save_visit', params);
export const setDocumentNeed = (params) => supabase().rpc('set_document_need', params);

/* 資料表查詢與 Edge Function */
export const closeCase = (params) => supabase().rpc('close_case', params);
export const recordSigning = (params) => supabase().rpc('record_signing', params);
export const updateAdmit = (params) => supabase().rpc('update_admit', params);
export const verifyProxy = (params) => supabase().rpc('verify_proxy', params);
export const recentLogs = (caseId) => supabase().from('audit_logs').select('action, actor_name, at').eq('case_id', caseId).order('at', { ascending:
    false }).limit(12);
export const casePhases = (ids) => supabase().functions.invoke('case-phases', { body: { case_ids: ids } });
