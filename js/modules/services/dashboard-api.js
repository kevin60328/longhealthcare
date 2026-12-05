/* dashboard.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const markNoticesRead = (params) => supabase().rpc('mark_notices_read', params);
export const myCareResidents = (params) => supabase().rpc('my_care_residents', params);
export const resolveResidentConflict = (params) => supabase().rpc('resolve_resident_conflict', params);

/* 資料表查詢與 Edge Function */
export const myNotices = (userId) => supabase().from('notices').select('id, case_id, text, at, read_at').eq('to', userId).order('at', { ascending: false });
