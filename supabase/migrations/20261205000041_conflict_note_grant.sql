-- 2026/12/05 程式碼審查 QA-2 補測時發現：conflict_note()（同一住民資料不一致時的說明文字）原本只打算給登入的人用
-- （migration 000014 有 grant to authenticated），但漏了先收回 PostgreSQL 預設給所有人的執行權限，未登入也能呼叫。
-- 回傳的只是固定說明文字、沒有個資，風險低；仍改成和其他函式一致：只有登入的人可以呼叫。
revoke execute on function public.conflict_note() from public, anon;
grant execute on function public.conflict_note() to authenticated;
