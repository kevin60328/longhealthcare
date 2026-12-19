/* settings.js 用到的資料庫呼叫（RPC）。畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。
 * 每個函式只是把參數原樣交給同名的資料庫函式，回傳 Supabase 的 { data, error }，畫面端的錯誤處理不變。
 * 權限檢查與業務規則都在資料庫函式本身（見 supabase/migrations），這裡不做判斷。 */
import { supabase } from '../../api/supabase.js';

export const addRetentionHold = (params) => supabase().rpc('add_retention_hold', params);
export const adminArchiveList = (params) => supabase().rpc('admin_archive_list', params);
export const adminMailIssues = (params) => supabase().rpc('admin_mail_issues', params);
export const approveAccount = (params) => supabase().rpc('approve_account', params);
export const rejectAccount = (params) => supabase().rpc('reject_account', params);
export const setAccountRole = (params) => supabase().rpc('set_account_role', params);
export const setAccountStatus = (params) => supabase().rpc('set_account_status', params);
export const setAssignPermission = (params) => supabase().rpc('set_assign_permission', params);
export const updateOrgSettings = (params) => supabase().rpc('update_org_settings', params);

/* 資料表查詢與 Edge Function */
export const allAccounts = () => supabase().from('profiles').select('id, email, name, role, want, status, phone, can_assign_nurse, created_at, last_login_at');
export const adminUsers = (body) => supabase().functions.invoke('admin-users', { body });
export const orgSettings = () => supabase().from('org_settings').select('*').eq('id', 1).single();
/* 2026/12/18 資料表合併（migration 000048）：合作醫院改存 org_settings.partners、核對項目改存 doc_catalog.parts，改由資料庫函式讀取（回傳欄位相同） */
export const activeHospitals = () => supabase().rpc('active_hospitals');
export const regularCatalog = () => supabase().from('doc_catalog').select('*').eq('on_demand', false).order('sort');
export const catalogParts = () => supabase().rpc('catalog_parts');
export const retentionDays = () => supabase().from('org_settings').select('retention_days').eq('id', 1).single();
export const archiveCase = (caseId) => supabase().functions.invoke('admin-archive', { body: { case_id: caseId } });
/* 操作紀錄分頁：總筆數用估計值（效能-2） */
export const auditLogs = (page, size) => supabase().from('audit_logs').select('id, at, actor_name, role, action, cases(no)', { count:
    'estimated' }).order('id', { ascending: false }).range(page * size, page * size + size - 1);
export const testData = (body) => supabase().functions.invoke('admin-testdata', { body });
