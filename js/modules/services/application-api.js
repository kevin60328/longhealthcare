/* application.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const createApplication = (params) => supabase().rpc('create_application', params);
export const declineConsent = (params) => supabase().rpc('decline_consent', params);
/* 不同意後改回同意：重新開啟案件（2026/12/12 報告 16，migrations/…000046） */
export const reopenDeclined = (params) => supabase().rpc('reopen_declined', params);
export const resendApplyMail = (params) => supabase().rpc('resend_apply_mail', params);
export const saveContacts = (params) => supabase().rpc('save_contacts', params);
export const saveHabitSection = (params) => supabase().rpc('save_habit_section', params);
export const signConsent = (params) => supabase().rpc('sign_consent', params);
export const submitHabit = (params) => supabase().rpc('submit_habit', params);
export const withdrawConsent = (params) => supabase().rpc('withdraw_consent', params);

/* 資料表查詢與 Edge Function */
export const unreadNoticeCount = (userId, caseId) => supabase().from('notices').select('id', { count: 'exact', head: true }).eq('to',
    userId).eq('case_id', caseId).is('read_at', null);
/* 撤回同意前再確認一次密碼（用登入 API 驗證，不另存密碼） */
export const checkPassword = (email, password) => supabase().auth.signInWithPassword({ email, password });
