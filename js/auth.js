/* 登入狀態（HANDOFF 6.4）：取得 session、讀自己的 profiles、頁面守門、登入、登出、註冊、忘記密碼、改密碼。
 * 帳號密碼由 Supabase Auth 管理，系統不自己存密碼。 */
import { supabase } from './api/supabase.js';
import { canEnter, homeOf } from './permissions.js';

/* 我們的 8 個頁面；登入後要回去的 next 只接受這些頁面，避免被導到外部網站 */
const PAGES = ['login', 'dashboard', 'application', 'cases', 'documents', 'assessment', 'care-summary', 'settings'];

/* next 參數 → 安全的相對網址；不合格回傳 null */
export function safeNext(next){
  if (!next) return null;
  try {
    const u = new URL(next, location.href);
    if (u.origin !== location.origin) return null;
    const file = u.pathname.split('/').pop().replace(/\.html$/, '');
    if (!PAGES.includes(file) || file === 'login') return null;
    return `${file}.html${u.search}`;
  } catch { return null; }
}

/* 目前網址（給 login.html?next= 用） */
export const hereForNext = () => location.pathname.split('/').pop() + location.search;

export const loginUrl = (params = {}) => {
  const q = new URLSearchParams(Object.entries(params).filter(([, v]) => v));
  return 'login.html' + (q.toString() ? '?' + q : '');
};

export async function getSession(){
  const { data, error } = await supabase().auth.getSession();
  if (error) throw error;
  return data.session;
}

/* 讀自己的 profiles；RLS 保證只讀得到自己（或依角色允許的範圍），這裡用 id 指定自己 */
export async function loadProfile(userId){
  const { data, error } = await supabase().from('profiles').select('*').eq('id', userId).maybeSingle();
  if (error) throw error;
  return data;
}

/* 向伺服器確認這次登入還有效（2026/12/07 情境測試）：
 * 在其他裝置改了密碼、或管理員重設臨時密碼時，這台裝置的登入會被作廢；瀏覽器裡的登入資料不會自己知道，要問伺服器。
 * （資料 API 與檔案本身也會擋下作廢的登入，見 migrations/…000044；這裡是讓畫面直接回到登入頁並說明原因。）
 * getUser 會問伺服器，作廢的登入回 401／403 → 回傳 false。網路錯誤等其他情況回傳 true（交給後面讀資料時的錯誤處理，不因斷線就登出）。 */
async function sessionAlive(){
  const { error } = await supabase().auth.getUser();
  if (!error) return true;
  return !(error.status === 401 || error.status === 403 || /session_not_found|user_not_found|bad_jwt/.test(error.code || ''));
}

/* 頁面守門：未登入導回登入頁；登入已作廢導回登入頁並說明；帳號未啟用導到審核中畫面；臨時密碼導到改密碼；沒有權限回傳 denied。
 * 回傳 { me, denied } 或 null（已經導頁，呼叫端不用再畫）。 */
export async function guardPage(page, view){
  const session = await getSession();
  if (!session){ location.replace(loginUrl({ next: hereForNext() })); return null; }
  /* 和讀帳號資料同時進行，不增加等待時間 */
  /* 登入已作廢時，資料 API 會回 401（PT401，migrations/…000044），讀帳號資料會失敗；先看是不是作廢，再處理其他讀取錯誤 */
  const [pr, alive] = await Promise.all([loadProfile(session.user.id).then(me => ({ me }), e => ({ e })), sessionAlive()]);
  if (!alive || pr.e?.code === 'PT401'){
    await supabase().auth.signOut({ scope: 'local' }).catch(() => {});
    location.replace(loginUrl({ msg: 'revoked', next: hereForNext() })); return null;
  }
  if (pr.e) throw pr.e;               // 其他讀取錯誤（例如斷線）：交給 page.js 顯示「無法載入資料」與重試
  const me = pr.me;
  if (!me){ await supabase().auth.signOut({ scope: 'local' }); location.replace(loginUrl({ msg: 'noprofile' })); return null; }
  if (me.status !== '啟用'){ location.replace(loginUrl({ view: 'pending' })); return null; }
  if (me.must_change_password){ location.replace(loginUrl({ view: 'password' })); return null; }
  return { me, denied: !canEnter(me, page, view) };
}

/* 已登入的使用者登入後要去哪裡 */
export function afterLoginUrl(me, next){
  if (me.status !== '啟用') return loginUrl({ view: 'pending' });
  if (me.must_change_password) return loginUrl({ view: 'password' });
  return safeNext(next) || homeOf(me);
}

/* 登出：只登出這個瀏覽器（scope: 'local'）。Supabase 預設會登出這個帳號在所有裝置的登入，不符合原型行為。
 * 用 replace 離開，瀏覽器「上一頁」不會回到受保護的頁面。
 * 自己按登出時回到入口選擇（不帶 next）；leaving 讓下面的 SIGNED_OUT 監聽不要再導一次。 */
let leaving = false;
export async function logout(){
  leaving = true;
  try { await supabase().auth.signOut({ scope: 'local' }); }
  finally { location.replace('login.html'); }
}

/* 受保護頁面的持續檢查：
 * 1. 其他分頁登出（或 session 失效）時，這一頁也回到登入頁
 * 2. 從瀏覽器快取（上一頁）回來時重新確認 session，登出後不能看到舊畫面 */
export function watchSession(){
  supabase().auth.onAuthStateChange(event => {
    if (event === 'SIGNED_OUT' && !leaving) location.replace(loginUrl({ next: hereForNext() }));
  });
  window.addEventListener('pageshow', async e => {
    if (!e.persisted) return;
    document.body.hidden = true;     // 先藏起舊畫面，確認後再顯示
    const s = await getSession().catch(() => null);
    if (!s) location.replace(loginUrl({ next: hereForNext() })); else document.body.hidden = false;
  });
}
