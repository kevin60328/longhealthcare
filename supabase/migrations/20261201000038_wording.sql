-- 畫面用詞統一：資料庫產生的訊息文字（2026/12/01 同事確認版；使用者決定資料庫訊息一起改、操作紀錄保留原文、內部值不改）
-- 家屬→申請人（指系統的申請人帳號時；指實際親屬時保留）、承辦護理師→主責護理師（護理分配語境；「機構承辦人」指行政，保留）、照服員→照顧服務員。
-- 只改錯誤訊息、新的操作紀錄與通知的文字；判斷邏輯、狀態值與內部值都不變：
--   保留：結案類型「家屬放棄或逾期未簽」、結案原因「家屬撤回同意」、資料來源選項「與家屬會談」、習慣卡區段標題「健康與近期狀況（家屬補充）」、「記錄家屬已簽約」。
-- 已經寫入的操作紀錄、通知維持原文（操作紀錄只能新增）。函式內容取自線上目前的定義，CREATE OR REPLACE 保留原本的執行權限。

-- role_name
CREATE OR REPLACE FUNCTION public.role_name(r text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case r when 'family' then '申請人' when 'staff' then '行政／社工' when 'nurse' then '護理人員'
    when 'care' then '照顧服務員' when 'admin' then '系統管理員' else coalesce(r, '') end
$function$;

-- role_word
CREATE OR REPLACE FUNCTION public.role_word(r text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case r when 'family' then '申請人' when 'staff' then '行政／社工' when 'nurse' then '護理人員' when 'care' then '照顧服務員' when 'admin' then '系統管理員' else coalesce(r, '') end
$function$;

-- decline_consent
CREATE OR REPLACE FUNCTION public.decline_consent(p_case uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case);
begin
  if c.closed_at is not null or exists (select 1 from public.consents where case_id = c.id) then raise exception '案件狀態已改變' using errcode = 'P0001'; end if;
  update public.cases set closed_at = now(), closed_by = auth.uid(), closed_title = '您選擇了不同意', closed_reason = '不同意', closed_type = '不同意', updated_at = now() where id = c.id;
  perform public.log_action(c.id, '申請人不同意轉介資料授權，案件結案');
end $function$;

-- withdraw_consent
CREATE OR REPLACE FUNCTION public.withdraw_consent(p_case uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); k public.consents;
begin
  select * into k from public.consents where case_id = c.id order by ver desc limit 1 for update;
  if c.closed_at is not null or k.id is null or k.withdrawn_at is not null or k.state <> '有效' then raise exception '授權已經不是有效狀態' using errcode = 'P0001'; end if;
  update public.consents set withdrawn_at = now(), withdrawn_by = auth.uid() where id = k.id;
  update public.cases set closed_at = now(), closed_by = auth.uid(), closed_title = '您已撤回資料授權同意', closed_reason = '家屬撤回同意', closed_type = '撤回', updated_at = now() where id = c.id;
  perform public.log_action(c.id, '申請人撤回資料授權同意（第 ' || k.form_ver || ' 版，' || k.signer_type || ' 於 ' || to_char(k.signed_at at time zone 'Asia/Taipei', 'YYYY/MM/DD HH24:MI') || ' 簽署），停止新的資料處理，案件結案交保存規則處理');
end $function$;

-- save_contacts
CREATE OR REPLACE FUNCTION public.save_contacts(p_case uuid, p_contacts jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); x jsonb; n int := 0;
begin
  if c.closed_at is not null then raise exception '案件已結案' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_contacts) <> 'array' or jsonb_array_length(p_contacts) > 2 then raise exception '聯絡人資料格式不正確' using errcode = '22023'; end if;
  if coalesce(btrim(p_contacts->0->>'name'), '') = '' or coalesce(btrim(p_contacts->0->>'phone'), '') = '' then raise exception '請填寫主要聯絡人的姓名和電話' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(p_contacts) loop
    if coalesce(btrim(x->>'phone'), '') <> '' and btrim(x->>'phone') !~ '^[\d\-+\s()#]{8,}$' then raise exception '電話號碼格式不正確' using errcode = '22023'; end if;
    if coalesce(btrim(x->>'name'), '') <> '' and coalesce(btrim(x->>'phone'), '') = '' then raise exception '請填寫第二聯絡人的電話' using errcode = '22023'; end if;
  end loop;
  delete from public.contacts where case_id = c.id;
  for x in select * from jsonb_array_elements(p_contacts) loop
    if coalesce(btrim(x->>'name'), '') = '' then continue; end if;
    insert into public.contacts (case_id, name, rel, phone, sort, updated_by) values (c.id, btrim(x->>'name'), btrim(coalesce(x->>'rel', '')), btrim(x->>'phone'), n, auth.uid());
    n := n + 1;
  end loop;
  perform public.log_action(c.id, '申請人更新緊急聯絡人');
end $function$;

-- save_habit_section
CREATE OR REPLACE FUNCTION public.save_habit_section(p_case uuid, p_sec text, p_vals jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); keys text[] := public.habit_sec_keys(p_sec); bad text; rev int;
  title text := case p_sec when 'A' then '基本稱呼與溝通' when 'B' then '健康與近期狀況（家屬補充）' when 'C' then '日常活動協助' when 'D' then '生活作息' when 'E' then '個人喜好與禁忌' when 'F' then '情緒與安撫方式' when 'G' then '聯絡資訊' end;
begin
  if c.closed_at is not null or public.consent_state(c.id) <> '有效' then raise exception '案件已結案或授權已撤回' using errcode = 'P0001'; end if;
  if keys is null then raise exception '習慣卡分區不正確' using errcode = '22023'; end if;
  select k into bad from jsonb_object_keys(p_vals) k where k <> all(keys) limit 1;
  if bad is not null then raise exception '習慣卡欄位不正確：%', bad using errcode = '22023'; end if;
  insert into public.habit_cards (case_id, draft, draft_rev, draft_updated_at, draft_updated_by) values (c.id, p_vals, 1, now(), auth.uid())
  on conflict (case_id) do update set draft = public.habit_cards.draft || excluded.draft, draft_rev = public.habit_cards.draft_rev + 1, draft_updated_at = now(), draft_updated_by = auth.uid()
  returning draft_rev into rev;
  insert into public.habit_card_sections (case_id, sec, updated_at, updated_by) values (c.id, p_sec, now(), auth.uid())
  on conflict (case_id, sec) do update set updated_at = now(), updated_by = auth.uid();
  perform public.log_action(c.id, '申請人更新生活與照護習慣卡：' || p_sec || '. ' || title || '（第 ' || rev || ' 次修改）');
  return rev;
end $function$;

-- submit_habit
CREATE OR REPLACE FUNCTION public.submit_habit(p_case uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); h public.habit_cards; d jsonb; prev public.habit_submissions; n int; miss text[];
begin
  if c.closed_at is not null or public.consent_state(c.id) <> '有效' then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  select * into h from public.habit_cards where case_id = c.id for update;
  d := public.habit_filled(h.draft);
  if h.case_id is null or d = '{}'::jsonb then raise exception '習慣卡還是空白的，請先填寫再提交' using errcode = 'P0001'; end if;
  select array_agg(lbl) into miss from (values ('call','稱呼'), ('lang','慣用語言'), ('hearing','聽力狀況'), ('famAllergy','過敏'),
      ('adl_walk','日常活動：行走'), ('adl_transfer','日常活動：移位'), ('adl_toilet','日常活動：如廁'), ('adl_bath','日常活動：洗澡'), ('adl_eat','日常活動：進食'), ('adl_swallow','日常活動：吞嚥')) r(k, lbl)
    where not (d ? r.k or (r.k = 'lang' and d ? 'langOther'));
  if miss is not null then raise exception '還有必填欄位未填：%。不確定可以選「不清楚」或填「無」。', array_to_string(miss, '、') using errcode = 'P0001'; end if;
  select * into prev from public.habit_submissions where case_id = c.id order by rev desc limit 1;
  if prev.case_id is not null and public.habit_filled(prev.data) = d then raise exception '內容和上次提交相同，不需要重新提交' using errcode = 'P0001'; end if;
  n := coalesce(prev.n, 0) + 1;
  insert into public.habit_submissions (case_id, rev, n, data, submitted_by, submitted_at) values (c.id, h.draft_rev, n, h.draft, auth.uid(), now());
  perform public.log_action(c.id, '申請人正式提交生活與照護習慣卡（第 ' || n || ' 次提交）');
  return n;
end $function$;

-- coordinate
CREATE OR REPLACE FUNCTION public.coordinate(p_case uuid, p_result text, p_note text, p_date date, p_close_type text, p_expired uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.staff_case_for_update(p_case); a public.assessments := public.current_assessment(p_case);
  n text := btrim(coalesce(p_note, '')); not_adm boolean; pass text; phone text; ref boolean;
begin
  if c.closed_at is not null or public.consent_state(c.id) <> '有效' or a.id is null or a.result not in ('待協調','不符合收治條件') then
    raise exception '案件目前不是待協調狀態' using errcode = 'P0001'; end if;
  not_adm := a.result = '不符合收治條件';
  pass := case c.flow_mode when '先審後簽' then '收治' else '可入住' end;
  if n = '' then raise exception '%', case when p_result = '取消' then '請填寫結果說明' when p_result = '延期' then '請填寫原因' else '請填寫協調內容' end using errcode = '22023'; end if;
  if p_result = '可入住' then
    if not_adm then raise exception '「不符合收治條件」需交回護理重新評估，行政不能直接改為可入住' using errcode = 'P0001'; end if;
    /* 新增一筆通過的評估（沿用原評估內容與評估人），原評估留在歷程 */
    insert into public.assessments (case_id, mode, result, move, behav, iso, reason, coord_from, coord_note, coord_by, coord_at, by, at)
      values (c.id, a.mode, pass, a.move, a.behav, a.iso, a.reason, '待協調', n, auth.uid(), now(), a."by", now());
    perform public.log_action(c.id, '協調完成，' || pass || '：' || n);
    perform public.notify_family(c.id, case when pass = '收治' then '好消息：協調完成，住民已通過評估，請來電預約參訪與簽約' else '入住安排已協調完成，照顧團隊正在準備' end);
  elsif p_result = '重評' then
    update public.assessments set outcome = '重新評估', coord_note = n, coord_by = auth.uid(), coord_at = now() where id = a.id;
    perform public.log_action(c.id, '協調結果：交回護理重新評估（' || n || '）');
  elsif p_result = '延期' then
    if p_date is null or p_date < public.today_tw() then raise exception '請選擇新的日期' using errcode = '22023'; end if;
    update public.cases set planned_admit = p_date, updated_at = now() where id = c.id;
    update public.assessments set outcome = '延期', coord_note = '延期：' || n, coord_by = auth.uid(), coord_at = now() where id = a.id;
    perform public.log_action(c.id, '協調結果：延後入住至 ' || to_char(p_date, 'YYYY/MM/DD') || '（' || n || '）');
    perform public.notify_family(c.id, '入住日已調整為 ' || to_char(p_date, 'YYYY/MM/DD') || '，請留意系統通知');
    perform public.notify_expired(c.id, p_expired, p_date);
  elsif p_result = '取消' then
    if p_close_type is null or p_close_type not in ('不符合收治條件，解除契約','轉介其他機構','取消入住') then raise exception '請選擇結果' using errcode = '22023'; end if;
    ref := p_close_type = '轉介其他機構';
    select org.phone into phone from public.org_settings org where id = 1;
    update public.cases set closed_at = now(), closed_by = auth.uid(),
      closed_title = case when ref then '已協助轉介其他機構' when not_adm then '經評估，本中心無法提供合適的照顧' else '入住申請已結案' end,
      closed_text = n || case when ref then '' else '　如有疑問請來電：' || coalesce(phone, '') end,
      closed_reason = p_close_type || '：' || n, closed_type = case when ref then '轉介' when not_adm then '不符合收治條件' else '取消' end, updated_at = now() where id = c.id;
    perform public.notify_family(c.id, '機構已通知您入住評估結果，請登入查看');
    perform public.log_action(c.id, '協調結果：' || p_close_type || '（' || n || '），已通知申請人並結案');
  else
    raise exception '協調結果不正確' using errcode = '22023';
  end if;
end $function$;

-- confirm_doc_date
CREATE OR REPLACE FUNCTION public.confirm_doc_date(p_doc uuid, p_v integer, p_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; prelim date; src text; reqs uuid[];
begin
  c := public.staff_doc_case(p_doc, p_v); select * into d from public.documents where id = p_doc for update; v := public.doc_cur(d.id);
  if not public.case_can_process(c) then raise exception '授權無效或案件已結案' using errcode = 'P0001'; end if;
  if p_date is null then raise exception '請輸入文件上的日期' using errcode = '22023'; end if;
  if p_date > public.today_tw() then raise exception '日期不能晚於今天' using errcode = '22023'; end if;
  if public.doc_status(d.id) not in ('初步符合','疑似過期') then raise exception '這份文件目前不在日期確認步驟（%）', public.doc_status(d.id) using errcode = 'P0001'; end if;
  prelim := coalesce(v.date_prelim, v.user_date);
  src := case when v.date_prelim is not null then 'AI 辨識' else '申請人填寫' end;
  update public.document_versions set date_confirmed = p_date, date_by = auth.uid(), date_at = now() where id = v.id;
  perform public.log_action(c.id, d.name || ' 第 ' || v.v || ' 版日期由行政確認為 ' || to_char(p_date, 'YYYY/MM/DD')
    || case when prelim is not null and prelim <> p_date then '（初步日期 ' || to_char(prelim, 'YYYY/MM/DD') || ' 來自' || src || '，已更正）' else '' end);
  reqs := public.after_doc_change(d.id);
  return jsonb_build_object('status', public.doc_status(d.id), 'requests', to_jsonb(reqs));
end $function$;

-- remind_document
CREATE OR REPLACE FUNCTION public.remind_document(p_doc uuid)
 RETURNS date
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; due date; od boolean; new_due date; q public.document_requests;
begin
  if public.auth_role() is distinct from 'staff' then raise exception '只有行政可以提醒申請人' using errcode = '42501'; end if;
  c := public.doc_case_for_update(p_doc); select * into d from public.documents where id = p_doc for update;
  if not public.case_can_process(c) or not public.doc_family_todo(d) then raise exception '申請人已上傳，不需要再提醒' using errcode = 'P0001'; end if;
  due := public.doc_due_date(d, c);
  od := due is not null and due < public.today_tw();
  new_due := case when od then public.today_tw() + public.req_days() else due end;
  insert into public.document_reminders (document_id, by, due)
    values (d.id, auth.uid(), case when od then new_due else (select r.due from public.document_reminders r where r.document_id = d.id order by r.at desc, r.id desc limit 1) end);
  q := public.open_request(d.id);
  if od and q.id is not null then update public.document_requests set due = new_due where id = q.id; end if;
  perform public.notify_family(c.id, '提醒：請在 ' || public.md_tw(new_due) || ' 前上傳「' || public.fam_doc_name(d) || '」。有困難請來電 ' || coalesce((select phone from public.org_settings where id = 1), ''));
  perform public.log_action(c.id, '再次提醒申請人上傳 ' || d.name || case when od then '（已逾期，期限延至 ' || to_char(new_due, 'YYYY/MM/DD') || '）' else '' end, false);
  return new_due;
end $function$;

-- add_case_document
CREATE OR REPLACE FUNCTION public.add_case_document(p_case uuid, p_name text, p_cat text, p_need text, p_medical boolean, p_stage text, p_why text, p_where text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.staff_case_for_update(p_case); n text := btrim(coalesce(p_name, '')); why text := btrim(coalesce(p_why, '')); nid uuid; d public.documents;
begin
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if n = '' then raise exception '請填寫文件名稱' using errcode = '22023'; end if;
  if why = '' then raise exception '請填寫為什麼需要，申請人才知道要準備什麼' using errcode = '22023'; end if;
  if p_cat not in ('A','B','C','D','E','F','G') or p_need not in ('必備','選填') or p_stage not in ('評估前','入住前') then raise exception '請選擇類別、是否需要繳交與時機' using errcode = '22023'; end if;
  if exists (select 1 from public.documents where case_id = c.id and name = n) then raise exception '這個案件已經有同名的文件' using errcode = 'P0001'; end if;
  insert into public.documents (case_id, key, cat, name, fam_name, stage, need, medical, sort, custom_why, custom_where)
    values (c.id, 'custom_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10), p_cat, n, n, p_stage, p_need, coalesce(p_medical, false),
      60 + (select count(*) from public.documents where case_id = c.id), why, coalesce(nullif(btrim(coalesce(p_where, '')), ''), '請洽機構承辦人'))
    returning * into d;
  insert into public.document_need_changes (document_id, from_text, to_text, by, role, note) values (d.id, '', case when p_need = '必備' then '需要繳交' else '選填' end, auth.uid(), 'staff', '個案新增');
  perform public.log_action(c.id, '新增個案指定文件：' || n || '（' || case when p_need = '必備' then '需要繳交' else '選填' end || '，' || (select x from (values ('A','身分與聯絡資料'),('B','入住前健康檢查資料'),('C','醫療資料'),('D','特殊照護資料'),('E','授權與法律文件'),('F','契約與費用'),('G','其他補充文件')) t(k, x) where k = p_cat) || '）');
  if p_need = '必備' and public.doc_stage_active(d, c) then perform public.notify_family(c.id, '機構請您補充「' || n || '」：' || why); end if;
  return d.id;
end $function$;

-- open_document_file
CREATE OR REPLACE FUNCTION public.open_document_file(p_doc uuid, p_v integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; ver public.document_versions; n int;
begin
  if not public.can_read_document(p_doc) then raise exception '沒有權限查看這份文件' using errcode = '42501'; end if;
  select * into d from public.documents where id = p_doc;
  select * into c from public.cases where id = d.case_id;
  if public.consent_state(c.id) = '已撤回' then raise exception '申請人已撤回資料授權，不能再開啟文件' using errcode = 'P0001'; end if;
  select x.* into ver from public.document_versions x where x.document_id = d.id and x.v = p_v;
  if not found then raise exception '找不到這個版本' using errcode = 'P0002'; end if;
  if ver.storage_path is null or ver.file_removed then return jsonb_build_object('path', null, 'removed', ver.file_removed); end if;
  if public.auth_role() = 'staff' and (d.cat in ('B','C','D') or d.medical) then
    insert into public.document_views (document_id, version_v, viewer) values (d.id, ver.v, auth.uid()) on conflict do nothing;
    get diagnostics n = row_count;
    if n > 0 then perform public.log_action(c.id, '行政查看醫療文件：' || d.name || '（第 ' || ver.v || ' 版，僅查看）', false); end if;
  end if;
  return jsonb_build_object('path', ver.storage_path, 'name', ver.file_name, 'mime', ver.mime, 'removed', false);
end $function$;

-- set_nurse_need
CREATE OR REPLACE FUNCTION public.set_nurse_need(p_doc uuid, p_met boolean, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; n text := btrim(coalesce(p_note, '')); before text; after text; v public.document_versions;
  q public.document_requests; due date; reqs uuid[] := '{}'; msg text := ''; accepted boolean; ask_open boolean; why text; wh text;
begin
  select x.* into d from public.documents x where x.id = p_doc;
  if not found then raise exception '找不到這份文件' using errcode = 'P0002'; end if;
  c := public.nurse_case_for_update(d.case_id);
  select * into d from public.documents where id = p_doc for update;
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if not d.nurse_decides or d.need <> '條件式必備' then raise exception '這份文件不是由護理判斷的「視情況繳交」文件' using errcode = 'P0001'; end if;
  if p_met is false and n = '' then raise exception '選「本案不需要」時請寫簡短原因' using errcode = '22023'; end if;
  before := case when d.cond_met is true then '護理已確認：需要' when d.cond_met is false then '護理已確認：不需要' else '待護理確認' end;
  after := case when p_met is true then '護理已確認：需要' when p_met is false then '護理已確認：不需要' else '待護理確認' end;
  ask_open := exists (select 1 from public.document_need_asks where document_id = d.id and done_at is null);
  if d.cond_met is not distinct from p_met and (n = '' or n = coalesce((select note from public.document_need_changes where document_id = d.id order by at desc, id desc limit 1), '')) then
    raise exception '%', case when ask_open then '判斷沒有變更：要維持原判斷，請在備註寫下回覆行政的原因' else '判斷沒有變更' end using errcode = 'P0001';
  end if;
  update public.documents set cond_met = p_met where id = d.id;
  insert into public.document_need_changes (document_id, from_text, to_text, by, role, note) values (d.id, before, after, auth.uid(), 'nurse', n);
  update public.document_need_asks set done_at = now(), done_by = auth.uid() where document_id = d.id and done_at is null;
  perform public.log_action(c.id, d.name || '：' || before || ' → ' || after || coalesce('（' || nullif(n, '') || '）', ''));
  select * into d from public.documents where id = d.id;
  v := public.doc_cur(d.id);
  accepted := v.id is not null and public.doc_status(d.id) not in ('需補件','確認過期');
  q := public.open_request(d.id);
  if public.doc_needed(d) and public.doc_stage_active(d, c) and not accepted then
    /* 判斷需要、目前階段、家屬還沒有可用的文件 → 自動建立正式補件（已有開啟中的就不重複） */
    if q.id is null then
      due := public.today_tw() + public.req_days();
      reqs := array[public.new_request(d.id, '護理判斷', '護理師確認需要提供', null, due, true)];
      wh := coalesce(nullif((select "where" from public.doc_catalog where key = d.catalog_key), ''), d.custom_where, '請洽本中心');
      perform public.notify_family(c.id, '護理師確認需要提供「' || public.fam_doc_name(d) || '」，請在 ' || public.md_tw(due) || ' 前上傳。準備方式：' || replace(wh, '長輩', '住民'));
      perform public.log_action(c.id, '系統依護理判斷自動建立補件要求：' || d.name || '（期限 ' || to_char(due, 'YYYY/MM/DD') || '），已通知申請人');
      msg := '系統已自動建立補件要求並通知申請人';
    end if;
  elsif not public.doc_needed(d) and q.id is not null and v.id is null then
    /* 改判不需要或尚待確認：關閉尚未完成的補件 */
    why := case when public.doc_na(d) then '護理改判為本案不需要' else '護理改為尚待確認' end;
    update public.document_requests set closed_at = now(), closed_by = auth.uid(), closed_reason = why where id = q.id;
    perform public.notify_family(c.id, case when public.doc_na(d) then '「' || public.fam_doc_name(d) || '」經護理師確認目前不需要提供，您不用再上傳。'
      else '「' || public.fam_doc_name(d) || '」護理師還在確認是否需要，目前先不用上傳，確認後會再通知您。' end);
    perform public.log_action(c.id, d.name || '：' || why || '，關閉尚未完成的補件要求並通知申請人');
    msg := '已關閉尚未完成的補件要求並通知申請人';
  end if;
  perform public.after_doc_change(d.id);
  return jsonb_build_object('requests', to_jsonb(reqs), 'message', msg);
end $function$;

-- review_habit
CREATE OR REPLACE FUNCTION public.review_habit(p_case uuid, p_state text, p_note text, p_rev integer, p_diff_res jsonb, p_med jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); note text := btrim(coalesce(p_note, '')); latest int; sub jsonb; st text;
begin
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if p_state not in ('審核完成','有疑義','護理已閱') then raise exception '請選擇審核結果' using errcode = '22023'; end if;
  select max(rev) into latest from public.habit_submissions where case_id = c.id;
  if latest is null then raise exception '申請人尚未正式提交習慣卡' using errcode = 'P0001'; end if;
  if latest <> p_rev then raise exception '申請人剛重新提交了習慣卡，請重新查看後再審核' using errcode = 'P0001'; end if;
  if p_state = '有疑義' and note = '' then raise exception '請說明疑義內容' using errcode = '22023'; end if;
  if p_state = '審核完成' then
    if exists (select 1 from jsonb_array_elements(coalesce(p_diff_res, '[]')) r where btrim(coalesce(r->>'res', '')) = '') then
      raise exception '還有與已確認醫療資料不一致的項目沒有處理說明，不能完成審核' using errcode = '22023'; end if;
    select h.state into st from public.habit_reviews h where h.case_id = c.id and h.state <> '護理已閱' order by h.reviewed_at desc, h.id desc limit 1;
    if st = '有疑義／待確認' and note = '' then raise exception '目前標示有疑義，請說明疑義如何處理後再完成審核' using errcode = '22023'; end if;
    select data into sub from public.habit_submissions where case_id = c.id and rev = latest;
  end if;
  insert into public.habit_reviews (case_id, rev, state, diff_res, note, med_snapshot, snap, reviewed_by)
    values (c.id, latest, case when p_state = '有疑義' then '有疑義／待確認' else p_state end,
      case when p_state = '審核完成' then coalesce(p_diff_res, '[]') end, nullif(note, ''),
      case when p_state = '審核完成' then public.med_snapshot(c.id) end, case when p_state = '審核完成' then sub end, auth.uid());
  perform public.log_action(c.id, case when p_state = '審核完成' then '習慣卡審核完成（申請人第 ' || latest || ' 次修改）' || coalesce('（' || nullif(note, '') || '）', '')
    when p_state = '有疑義' then '習慣卡標示有疑義／待確認：' || note else '習慣卡護理已閱（閱讀紀錄）' || coalesce('：' || nullif(note, ''), '') end);
end $function$;

-- save_assessment
CREATE OR REPLACE FUNCTION public.save_assessment(p_case uuid, p_result text, p_move text, p_behav text, p_iso text, p_dnr_state text, p_dnr_src text, p_reason text, p_docs uuid[], p_other text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); a public.assessments := public.current_assessment(p_case); cf text := public.self_conflict(p_case, auth.uid());
  reason text := btrim(coalesce(p_reason, '')); other text := btrim(coalesce(p_other, '')); pass text; mode text; aid bigint; d public.documents; v public.document_versions;
  due date; reqs uuid[] := '{}'; nid uuid; before text; names text[] := '{}';
begin
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案，不能評估' using errcode = 'P0001'; end if;
  if cf <> '' then raise exception '請由其他護理師評估：%。%', cf, public.conflict_note() using errcode = '42501'; end if;
  pass := case when c.flow_mode = '先審後簽' then '收治' else '可入住' end;
  mode := case when c.flow_mode = '先審後簽' then '收治評估' else '入住前確認' end;
  if (c.flow_mode = '先審後簽' and p_result not in ('收治','需補充','待協調','不收治'))
     or (c.flow_mode = '先簽後審' and p_result not in ('可入住','需補充','待協調','不符合收治條件')) then
    raise exception '「%」流程不能選「%」', c.flow_mode, coalesce(p_result, '') using errcode = '22023'; end if;
  if not public.docs_ready(c.id) then raise exception '必要文件尚未全部確認符合，不能評估' using errcode = 'P0001'; end if;
  if a.id is null and not public.habit_gate(c.id) then raise exception '生活與照護習慣卡尚未完成必要初審（申請人正式提交、護理初審完成），不能開始收治評估' using errcode = 'P0001'; end if;
  if c.flow_mode = '先簽後審' and c.signed_at is null then raise exception '先簽後審的案件尚未記錄入住契約，不能做入住前確認' using errcode = 'P0001'; end if;
  if a.id is not null and a.result <> '需補充' then raise exception '案件目前不在評估階段（已有評估結果：%）', a.result using errcode = 'P0001'; end if;
  if p_result <> pass and reason = '' then raise exception '請填寫說明' using errcode = '22023'; end if;
  if p_dnr_state like '已確認%' and btrim(coalesce(p_dnr_src, '')) = '' then raise exception '選擇 DNR「已確認」時，請填寫確認來源' using errcode = '22023'; end if;
  if p_result = '需補充' and coalesce(array_length(p_docs, 1), 0) = 0 and other = '' then raise exception '請勾選要補充的文件，或填寫其他資料名稱' using errcode = '22023'; end if;
  if p_result = '需補充' and exists (select 1 from unnest(p_docs) x where not exists (select 1 from public.documents y where y.id = x and y.case_id = c.id and y.cat in ('B','C','D'))) then
    raise exception '只能指定這位住民的健康檢查、醫療或照護文件' using errcode = 'P0001'; end if;

  insert into public.assessments (case_id, mode, result, move, behav, iso, reason, dnr_state, dnr_src, by)
    values (c.id, mode, p_result, p_move, p_behav, p_iso, nullif(reason, ''), coalesce(p_dnr_state, '尚未另行確認'), nullif(btrim(coalesce(p_dnr_src, '')), ''), auth.uid())
    returning id into aid;
  if p_result = '需補充' then
    due := public.today_tw() + public.req_days();
    for d in select * from public.documents where id = any(p_docs) order by sort for update loop
      v := public.doc_cur(d.id);
      if v.id is not null then insert into public.document_returns (document_id, version_v, by, reason, note_for_family) values (d.id, v.v, auth.uid(), '護理師需要補充資料', reason); end if;
      reqs := reqs || public.new_request(d.id, '護理', '護理師需要補充資料', reason, due);
      if d.nurse_decides and d.need = '條件式必備' and d.cond_met is not true then
        before := case when d.cond_met is false then '護理已確認：不需要' else '待護理確認' end;
        update public.documents set cond_met = true where id = d.id;
        insert into public.document_need_changes (document_id, from_text, to_text, by, role, note) values (d.id, before, '護理已確認：需要', auth.uid(), 'nurse', '收治評估要求補充：' || reason);
      end if;
      insert into public.assessment_items (assessment_id, document_id) values (aid, d.id);
      names := names || d.name;
    end loop;
    if other <> '' then
      insert into public.documents (case_id, key, cat, name, fam_name, stage, need, medical, sort, custom_why, custom_where)
        values (c.id, 'extra_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10), 'G', other, other, '評估前', '必備', true,
          50 + (select count(*) from public.documents where case_id = c.id), '護理師評估時需要這份資料：' || reason, '請向住民就醫的醫院或診所索取')
        returning id into nid;
      reqs := reqs || public.new_request(nid, '護理', '護理師需要補充資料', reason, due);
      insert into public.assessment_items (assessment_id, document_id) values (aid, nid);
      names := names || other;
    end if;
  end if;
  if p_result = '不收治' then
    update public.cases set closed_at = now(), closed_by = auth.uid(), closed_title = '很抱歉，本中心目前無法提供合適的照顧',
      closed_text = '原因：' || reason || '。承辦人會協助您了解其他長照資源，也可以撥打長照專線 1966。', closed_reason = '不收治：' || reason, closed_type = '不收治', updated_at = now()
      where id = c.id;
  end if;
  perform public.log_action(c.id, '評估結果：' || p_result || coalesce('（' || nullif(reason, '') || '）', '') || case when p_result = '需補充' then '，指定補件：' || array_to_string(names, '、') else '' end);
  perform public.notify_family(c.id, case p_result
    when '收治' then '好消息：住民已通過評估，請來電預約參訪與簽約'
    when '不收治' then '機構已完成評估，請登入查看結果'
    when '需補充' then '護理師需要補充資料，請在 ' || public.md_tw(due) || ' 前登入上傳'
    when '可入住' then '入住前確認完成，照顧團隊正在準備'
    else '機構需要和您討論入住安排，承辦人會與您聯絡' end);
  return jsonb_build_object('id', aid, 'requests', to_jsonb(reqs));
end $function$;

-- set_account_role
CREATE OR REPLACE FUNCTION public.set_account_role(p_id uuid, p_role text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a public.profiles := public.account_for_update(p_id); n int;
begin
  if a.status <> '啟用' then raise exception '帳號目前不是啟用狀態' using errcode = 'P0001'; end if;
  if a.role is null or a.role = 'family' then raise exception '申請人帳號不能變更為機構角色' using errcode = 'P0001'; end if;
  if p_role not in ('staff','nurse','care','admin') then raise exception '請選擇角色' using errcode = '22023'; end if;
  if p_role = a.role then return 0; end if;
  update public.profiles set role = p_role, want = p_role, can_assign_nurse = case when p_role = 'nurse' then can_assign_nurse else false end where id = a.id;
  perform public.log_action(null, a.name || ' 角色由 ' || public.role_word(a.role) || ' 變更為 ' || public.role_word(p_role), false);
  select count(*) into n from public.cases where nurse_id = a.id and closed_at is null and archived_at is null;
  return case when a.role = 'nurse' then n else 0 end;
end $function$;

-- case_assignment_sync
CREATE OR REPLACE FUNCTION public.case_assignment_sync()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not exists (select 1 from public.profiles where id = new.nurse_id and role = 'nurse' and status = '啟用') then
    raise exception '主責護理師必須是啟用中的護理人員' using errcode = 'check_violation';
  end if;
  perform set_config('app.assign_sync', 'on', true);
  update public.cases set nurse_id = new.nurse_id where id = new.case_id and nurse_id is distinct from new.nurse_id;
  perform set_config('app.assign_sync', 'off', true);
  return new;
end $function$;

-- case_nurse_guard
CREATE OR REPLACE FUNCTION public.case_nurse_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' and new.nurse_id is not null then
    raise exception '新案件不能直接指定主責護理師，請新增分配紀錄' using errcode = 'check_violation';
  end if;
  if tg_op = 'UPDATE' and new.nurse_id is distinct from old.nurse_id and coalesce(current_setting('app.assign_sync', true), 'off') <> 'on' then
    raise exception '主責護理師只能透過分配功能變更（會留下分配歷程）' using errcode = 'check_violation';
  end if;
  return new;
end $function$;

-- assign_nurse
CREATE OR REPLACE FUNCTION public.assign_nurse(p_case uuid, p_nurse uuid, p_prev uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare me public.profiles; c public.cases; t public.profiles; r text := btrim(coalesce(p_reason, '')); cf text;
begin
  select * into me from public.profiles where id = auth.uid();
  if not (me.role = 'nurse' and me.status = '啟用' and me.can_assign_nurse) then raise exception '您沒有案件分配權限' using errcode = '42501'; end if;
  select * into c from public.cases where id = p_case for update;
  if not found or c.closed_at is not null or c.archived_at is not null or c.link_status <> '已確認' then raise exception '案件目前不能分配' using errcode = 'P0001'; end if;
  if c.nurse_id is distinct from p_prev then raise exception '主責護理師已被其他人更改，請重新整理' using errcode = 'P0001'; end if;
  cf := public.self_conflict(c.id, me.id);
  if cf <> '' then raise exception '請由其他同仁分配：%。%', cf, public.conflict_note() using errcode = '42501'; end if;
  select * into t from public.profiles where id = p_nurse;
  if t.id is null or t.role <> 'nurse' or t.status <> '啟用' then raise exception '選擇的帳號不是啟用中的護理人員' using errcode = '22023'; end if;
  if t.id = c.nurse_id then raise exception '這位護理師已經是主責護理師' using errcode = '22023'; end if;
  cf := public.self_conflict(c.id, t.id);
  if cf <> '' then raise exception '這位護理師不能擔任此案件的主責護理師：%', cf using errcode = '22023'; end if;
  if p_prev is not null and r = '' then raise exception '請填寫更換原因' using errcode = '22023'; end if;
  insert into public.case_assignments (case_id, nurse_id, from_nurse_id, by, at, reason) values (c.id, t.id, p_prev, me.id, now(), nullif(r, ''));
  perform public.log_action(c.id, case when p_prev is null then '指定主責護理師：' || t.name || case when r <> '' then '（' || r || '）' else '' end
    else '主責護理師由 ' || (select name from public.profiles where id = p_prev) || ' 更換為 ' || t.name || '（' || r || '）' end, false);
end $function$;

-- nurse_case_for_update
CREATE OR REPLACE FUNCTION public.nurse_case_for_update(p_case uuid)
 RETURNS cases
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases;
begin
  if public.auth_role() is distinct from 'nurse' then raise exception '只有主責護理師可以執行這項專業工作' using errcode = '42501'; end if;
  select * into c from public.cases where id = p_case for update;
  if not found then raise exception '找不到這個案件' using errcode = 'P0002'; end if;
  if c.nurse_id is distinct from auth.uid() then raise exception '您不是這位住民的負責護理師' using errcode = '42501'; end if;
  return c;
end $function$;

-- dx_save
CREATE OR REPLACE FUNCTION public.dx_save(p_case uuid, p_id uuid, p_expect_text text, p_raw text, p_std text, p_icd text, p_icd_name text, p_ok boolean)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); g public.diagnoses; raw text := btrim(coalesce(p_raw, '')); icd text := nullif(upper(btrim(coalesce(p_icd, ''))), ''); nid uuid;
begin
  if not public.case_can_process(c) then raise exception '您不是主責護理師或案件已結案' using errcode = 'P0001'; end if;
  if icd is not null and icd !~ '^[A-TV-Z][0-9][0-9A-Z](\.[0-9A-Z]{1,4})?$' then raise exception 'ICD-10-CM 代碼格式不正確（例：I69.354、E11.9）' using errcode = '22023'; end if;
  if icd is not null and btrim(coalesce(p_icd_name, '')) = '' then raise exception '填寫代碼時請一併填寫 ICD-10-CM 名稱，方便核對' using errcode = '22023'; end if;
  if p_id is null then
    if raw = '' then raise exception '請填寫原始診斷文字' using errcode = '22023'; end if;
    insert into public.diagnoses (case_id, text, std, icd_code, icd_name, status, confirmed_by, confirmed_at, added_by)
      values (c.id, raw, nullif(btrim(coalesce(p_std, '')), ''), icd, nullif(btrim(coalesce(p_icd_name, '')), ''), case when p_ok then '已確認' else '待確認' end,
        case when p_ok then auth.uid() end, case when p_ok then now() end, auth.uid()) returning id into nid;
    insert into public.diagnosis_changes (diagnosis_id, to_status, text_after, reason, by) values (nid, case when p_ok then '已確認' else '待確認' end, raw, '人工新增', auth.uid());
  else
    select * into g from public.diagnoses where id = p_id and case_id = c.id for update;
    if not found or g.text is distinct from p_expect_text then raise exception '診斷清單已被修改，請重新整理' using errcode = 'P0001'; end if;
    update public.diagnoses set text = case when g.source_document is null and raw <> '' then raw else g.text end,
      std = nullif(btrim(coalesce(p_std, '')), ''), icd_code = icd, icd_name = nullif(btrim(coalesce(p_icd_name, '')), ''),
      status = case when p_ok then '已確認' else '待確認' end, confirmed_by = case when p_ok then auth.uid() end, confirmed_at = case when p_ok then now() end, updated_at = now()
      where id = g.id;
    insert into public.diagnosis_changes (diagnosis_id, from_status, to_status, text_before, text_after, reason, by)
      values (g.id, g.status, case when p_ok then '已確認' else '待確認' end, coalesce(g.std, g.text), coalesce(nullif(btrim(coalesce(p_std, '')), ''), g.text), case when p_ok then '人工確認' else '修改（待確認）' end, auth.uid());
    nid := g.id;
  end if;
  perform public.log_action(c.id, '診斷' || case when p_id is null then '新增' else '更新' end || '：' || coalesce(nullif(raw, ''), (select text from public.diagnoses where id = nid))
    || coalesce('（' || icd || '）', '') || '，' || case when p_ok then '已確認' else '待確認' end, false);
  return nid;
end $function$;

-- case_cards
CREATE OR REPLACE FUNCTION public.case_cards(p_case uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not public.is_case_nurse(p_case) then raise exception '只有主責護理師可以查看摘要卡內容' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'v', k.v, 'status', k.status, 'content', k.content, 'opened_by', k.opened_by, 'opened_at', k.opened_at,
      'end_at', k.end_at, 'end_note', k.end_note, 'caregivers', (select coalesce(jsonb_agg(g.caregiver_id), '[]') from public.care_card_caregivers g where g.card_id = k.id)) order by k.v), '[]')
    from public.care_cards k where k.case_id = p_case);
end $function$;

-- check_caregivers
CREATE OR REPLACE FUNCTION public.check_caregivers(p_ids uuid[])
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if coalesce(array_length(p_ids, 1), 0) = 0 then raise exception '請至少選一位照顧服務員' using errcode = '22023'; end if;
  if exists (select 1 from unnest(p_ids) x where not exists (select 1 from public.profiles p where p.id = x and p.role = 'care' and p.status = '啟用')) then
    raise exception '只能開放給啟用中的照顧服務員' using errcode = '22023'; end if;
end $function$;
