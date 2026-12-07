/* login.js 用到的登入、註冊、重設密碼與資料庫呼叫。
 * 畫面模組只呼叫這裡的函式，不直接碰 supabase()（2026/12/05 程式碼審查 架構-2）。回傳 Supabase 的結果物件，畫面端的錯誤處理不變。 */
import { supabase } from '../../api/supabase.js';

export const signIn = (email, password) => supabase().auth.signInWithPassword({ email, password });
/* 只登出這個瀏覽器（登入檢查不通過時用，不影響其他裝置） */
export const signOutLocal = () => supabase().auth.signOut({ scope: 'local' });
export const signUp = (params) => supabase().auth.signUp(params);
export const sendResetMail = (email, options) => supabase().auth.resetPasswordForEmail(email, options);
/* 重設密碼信裡的連結：用 token_hash 換成登入狀態 */
export const verifyRecovery = (tokenHash) => supabase().auth.verifyOtp({ token_hash: tokenHash, type: 'recovery' });
export const updatePassword = (password) => supabase().auth.updateUser({ password });
/* 改密碼後登出這個帳號在其他裝置的登入，只留目前這台（2026/12/07 情境測試：原本改密碼後其他裝置仍可使用） */
export const signOutOthers = () => supabase().auth.signOut({ scope: 'others' });
export const recordLogin = () => supabase().rpc('record_login');
export const passwordChanged = () => supabase().rpc('password_changed');
