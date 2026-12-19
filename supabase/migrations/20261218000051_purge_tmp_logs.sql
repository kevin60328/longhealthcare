/* 20261218000051：允許清除程式刪掉暫時案件的操作紀錄（2026/12/18，接續 000050）
 * 用途：操作紀錄平常只能新增（audit_logs_immutable）。清除測試資料時（app.purge_tests = on）原本只放行
 *       測試帳號的案件與 T-A～T-D；這裡在「測試環境」（org_settings.is_test）多放行 TMP- 開頭的暫時案件，
 *       讓 000050 的 purge_test_data 能把它們連同操作紀錄一起刪掉。正式環境 is_test_env() 為 false，不受影響。
 * 用法：npm run db:push。 */
CREATE OR REPLACE FUNCTION public.audit_logs_immutable()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'DELETE' and coalesce(current_setting('app.purge_tests', true), '') = 'on' and (
       exists (select 1 from public.cases c join public.profiles p on p.id = c.family_id where c.id = old.case_id and public.is_test_email(p.email))
       or (old.case_id is null and exists (select 1 from public.profiles p where p.id = old.actor and public.is_test_email(p.email)))
       or (public.is_test_env() and exists (select 1 from public.cases c where c.id = old.case_id and (c.no in ('T-A','T-B','T-C','T-D') or c.no like 'TMP-%')))) then  -- 2026/12/18：加上 TMP- 暫時案件
    return old;
  end if;
  raise exception '操作紀錄只能新增，不能修改或刪除';
end $function$
;
