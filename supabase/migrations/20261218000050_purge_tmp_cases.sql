/* 20261218000050：測試資料清除也刪掉暫時案件（2026/12/18，資料表合併方案 B 的補正）
 * 用途：合併前，RLS 測試的暫時案件（編號 TMP- 開頭，tests/rls/basic.test.js 的 tempCase）測完直接刪除，
 *       分配紀錄 case_assignments 會跟著刪。000048 把分配紀錄併進 audit_logs 後，操作紀錄不能刪也不能改，
 *       案件就刪不掉，留下來會讓「有分配權限的護理師」多看到幾件已確認案件，造成測試失敗。
 *       這裡讓 purge_test_data（測試結束時自動執行）把 TMP- 開頭的案件連同操作紀錄一併清掉。
 *       正式資料的案件編號是 C- 開頭（種子與情境測試是 C-／T-），不會被誤刪。
 * 用法：npm run db:push。 */
CREATE OR REPLACE FUNCTION public.purge_test_data()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n_cases int; n_logs int; n_res int; n_conf int; ids jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception '只有後端程式可以清除測試資料' using errcode = '42501'; end if;
  perform set_config('app.purge_tests', 'on', true);
  create temp table purge_cases on commit drop as
    select c.id from public.cases c join public.profiles p on p.id = c.family_id where public.is_test_email(p.email)
    union select c.id from public.cases c where c.no like 'TMP-%';  -- 2026/12/18：RLS 測試的暫時案件
  select coalesce(jsonb_agg(id), '[]') into ids from purge_cases;
  delete from public.audit_logs where case_id in (select id from purge_cases)
    or (case_id is null and actor in (select id from public.profiles where public.is_test_email(email)));
  get diagnostics n_logs = row_count;
  delete from public.resident_conflicts where family_id in (select id from public.profiles where public.is_test_email(email));
  get diagnostics n_conf = row_count;
  delete from public.cases where id in (select id from purge_cases);
  get diagnostics n_cases = row_count;
  delete from public.residents r where not exists (select 1 from public.cases c where c.resident_id = r.id)
    and not exists (select 1 from public.resident_conflicts x where x.resident_id = r.id);
  get diagnostics n_res = row_count;
  perform set_config('app.purge_tests', 'off', true);
  return jsonb_build_object('cases', n_cases, 'logs', n_logs, 'residents', n_res, 'conflicts', n_conf, 'case_ids', ids);
end $function$
;
