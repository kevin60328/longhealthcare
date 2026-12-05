/* care-summary.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const caseCards = (params) => supabase().rpc('case_cards', params);
export const discardCareCard = (params) => supabase().rpc('discard_care_card', params);
export const openCareCard = (params) => supabase().rpc('open_care_card', params);
export const reviseCareCard = (params) => supabase().rpc('revise_care_card', params);
export const stopCareCard = (params) => supabase().rpc('stop_care_card', params);

/* 資料表查詢與 Edge Function */
export const careCard = (body) => supabase().functions.invoke('care-card', { body });
