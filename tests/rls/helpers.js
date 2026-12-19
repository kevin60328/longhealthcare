/* RLS 測試共用：從 .env、.env.secrets 讀取測試專案連線資訊，以各角色實際登入後直接查詢資料庫。
 * 只能對本機或標示為測試專案（SEED_ALLOW_REMOTE=1）的 Supabase 執行，因為測試會暫時改動案件資料。 */
import { createClient } from '@supabase/supabase-js';
import { loadEnv, assertTestTarget } from '../../scripts/load-env.mjs';

const env = loadEnv();
assertTestTarget(env);

export const URL = env.SUPABASE_URL;
export const ANON = env.SUPABASE_ANON_KEY;
export const PASSWORD = env.SEED_PASSWORD;
if (!URL || !ANON || !env.SUPABASE_SERVICE_ROLE_KEY || !PASSWORD) throw new Error('缺少連線設定：請確認 .env 與 .env.secrets 已填寫');

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
export const anon = () => createClient(URL, ANON, opts);
export const service = () => createClient(URL, env.SUPABASE_SERVICE_ROLE_KEY, opts);

/* 以某個帳號登入。同一次測試裡每個帳號只登入一次、重複使用：
 * Supabase Auth 對登入次數有頻率限制（短時間太多次會回「Request rate limit reached」）。 */
const sessions = new Map();
export function as(email){
  if (!sessions.has(email)) sessions.set(email, (async () => {
    const c = anon();
    const { error } = await c.auth.signInWithPassword({ email, password: PASSWORD });
    if (error){ sessions.delete(email); throw new Error(`${email} 登入失敗：${error.message}`); }
    return c;
  })());
  return sessions.get(email);
}

/* 今天之後 N 天的日期（YYYY-MM-DD，台灣時間）。2026/12/07 起入住申請的預計入住日不能早於今天（migrations/…000043），
 * 建立申請時不能再寫死日期，否則過了那天測試就會失敗 */
export const futureDate = (days = 30) => new Date(Date.now() + 8 * 3600e3 + days * 86400e3).toISOString().slice(0, 10);

/* 指定主責護理師（測試用，配合 service role 寫入 audit_logs）。
 * 2026/12/18 資料表合併（migration 000048）：分配歷程改成 detail.type＝'分配' 的操作紀錄，資料庫觸發器會檢查護理師並同步 cases.nurse_id。
 * 用法：await service().from('audit_logs').insert(assignRow({ case_id, nurse_id, by, at, from_nurse_id, reason })) */
export const assignRow = ({ case_id, nurse_id, by = null, at, from_nurse_id, reason }) => ({ case_id, actor: by, actor_name: '', action: '主責護理師分配紀錄（測試）',
  family_visible: false, ...(at ? { at } : {}), detail: { type: '分配', nurse_id, ...(from_nurse_id ? { from_nurse_id } : {}), ...(reason ? { reason } : {}) } });
