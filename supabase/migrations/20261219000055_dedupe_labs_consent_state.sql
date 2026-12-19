/* 20261219000055：拿掉重複的檢驗值、同意書撤回狀態一致（2026/12/19 使用者決定）
 * 1. document_versions.labs（檢驗值 JSON）和 medical_facts 的 p_*_r（同一份檢驗值的文字）重複存兩份。
 *    畫面與規則都只讀 medical_facts（需要逐項時用 js/modules/rules/review.js parseLabRows 從文字拆），labs 沒有人讀。
 *    → 刪除 labs 欄位；complete_review 拿掉 p_labs 參數（前端 assessment.js 跟著改）。
 * 2. 撤回同意時原本只寫 withdrawn_at，state 仍是「有效」，由 consent_state() 看撤回時間才當成「已撤回」，兩個欄位意思打架。
 *    → 撤回時 state 一起改成「已撤回」，加限制 consents_withdrawn_state：state＝已撤回 ⇔ 有撤回時間；
 *      從來沒有寫入過的「已取代」從允許值拿掉。
 * 用法：npm run db:push。 */

-- 1. 檢驗值只留 medical_facts
drop function public.complete_review(uuid, integer, jsonb, jsonb, text, jsonb, jsonb);
CREATE OR REPLACE FUNCTION public.complete_review(p_doc uuid, p_v integer, p_fields jsonb, p_review jsonb, p_review_src text, p_dx jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; k text; val text; n int := 0; reqs uuid[];
begin
  select x.* into d from public.documents x where x.id = p_doc;
  if not found then raise exception '找不到這份文件' using errcode = 'P0002'; end if;
  c := public.nurse_case_for_update(d.case_id);
  select * into d from public.documents where id = p_doc for update;
  if not public.case_can_process(c) then raise exception '授權無效或案件已結案，不能完成核對' using errcode = 'P0001'; end if;
  v := public.doc_cur(d.id);
  if v.v is null or v.v <> p_v or public.doc_status(d.id) <> '待護理核對' then raise exception '文件狀態已改變（可能有新版本），請重新開啟' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_fields) <> 'object' or p_fields = '{}'::jsonb then raise exception '沒有核對內容' using errcode = '22023'; end if;
  if p_dx is not null and not coalesce((p_dx->>'absent')::boolean, false)
     and exists (select 1 from jsonb_array_elements(coalesce(p_dx->'rows', '[]')) r where r->>'state' not in ('已確認','不採用')) then
    raise exception '還有診斷尚未確認' using errcode = 'P0001';
  end if;
  for k, val in select key, value from jsonb_each_text(p_fields) loop
    insert into public.medical_facts (document_id, version_v, field, value, confirmed_by) values (d.id, p_v, k, coalesce(val, ''), auth.uid());
    n := n + 1;
  end loop;
  update public.document_versions dv set nurse_ok = true, nurse_by = auth.uid(), nurse_at = now(),
    review = p_review, review_src = nullif(btrim(coalesce(p_review_src, '')), ''), dx_rows = p_dx
    where dv.document_id = v.document_id and dv.v = v.v;
  perform public.sync_diagnoses(d.id, p_v);
  update public.document_versions x set draft = null where x.document_id = d.id and x.v = p_v;
  perform public.log_action(c.id, d.name || ' 第 ' || p_v || ' 版護理核對完成（' || coalesce(nullif(btrim(p_review_src), ''), '人工核對') || '）');
  reqs := public.after_doc_change(d.id);
  return jsonb_build_object('status', public.doc_status(d.id), 'facts', n, 'requests', to_jsonb(reqs));
end $function$;
revoke execute on function public.complete_review(uuid, integer, jsonb, jsonb, text, jsonb) from public, anon;
grant execute on function public.complete_review(uuid, integer, jsonb, jsonb, text, jsonb) to authenticated, service_role;
alter table public.document_versions drop column labs;

-- 2. 同意書：撤回狀態只有一種寫法
update public.consents set state = '已撤回' where withdrawn_at is not null and state <> '已撤回';
alter table public.consents drop constraint consents_state_check,
  add constraint consents_state_check check (state in ('有效','待代理權核實','代理權未通過','已撤回')),
  add constraint consents_withdrawn_state check ((state = '已撤回') = (withdrawn_at is not null));
CREATE OR REPLACE FUNCTION public.withdraw_consent(p_case uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); k public.consents;
begin
  select * into k from public.consents where case_id = c.id order by ver desc limit 1 for update;
  if c.closed_at is not null or k.ver is null or k.withdrawn_at is not null or k.state <> '有效' then raise exception '授權已經不是有效狀態' using errcode = 'P0001'; end if;
  update public.consents set state = '已撤回', withdrawn_at = now(), withdrawn_by = auth.uid() where   -- 2026/12/19：狀態一起改，不再只靠撤回時間判斷
    case_id = k.case_id and ver = k.ver;
  update public.cases set closed_at = now(), closed_by = auth.uid(), closed_title = '您已撤回資料授權同意', closed_reason = '家屬撤回同意', closed_type = '撤回', updated_at = now() where id = c.id;
  perform public.log_action(c.id, '申請人撤回資料授權同意（第 ' || k.form_ver || ' 版，' || k.signer_type || ' 於 ' || to_char(k.signed_at at time zone 'Asia/Taipei', 'YYYY/MM/DD HH24:MI') || ' 簽署），停止新的資料處理，案件結案交保存規則處理');
end $function$;

CREATE OR REPLACE FUNCTION public.consent_state(p_case uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select case when k.ver is null then '未簽署' else k.state end   -- 2026/12/19：撤回時狀態已是「已撤回」（consents_withdrawn_state 保證和撤回時間一致）
  from (select 1) x left join lateral (select * from public.consents where case_id = p_case order by ver desc limit 1) k on true
$function$;
