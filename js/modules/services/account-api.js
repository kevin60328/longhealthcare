/* 共用頁面外框（js/page.js）用到的帳號資料庫呼叫（2026/12/05 程式碼審查 架構-2）。回傳 Supabase 的 { data, error }。 */
import { supabase } from '../../api/supabase.js';

/* 修改自己的手機（格式由資料庫函式再檢查一次） */
export const updateMyPhone = (phone) => supabase().rpc('update_my_phone', { p_phone: phone });
