-- 文件版本、同意書改用「本身就唯一」的欄位當主鍵，刪除沒有被使用的 id（2026/12/04 使用者決定；docs/DATABASE.md 第 13 節）
-- 原因：document_versions 本來就由「文件＋第幾版」(document_id, v) 唯一決定，consents 由「案件＋第幾版」(case_id, ver) 唯一決定（HANDOFF 8.1 的設計）。
--   兩張表另外各有一個 uuid id，但沒有任何資料表的外鍵指向它（指向文件版本的 7 個外鍵全部用 (document_id, v)），前端與 Edge Function 也沒有使用，
--   同一筆資料有兩種識別方式，容易混淆。
-- 內容：
--   1. 主鍵改為 (document_id, v)／(case_id, ver)，刪除 id 欄位；原本的 UNIQUE 由主鍵取代（指向文件版本的外鍵先拆掉、換好主鍵後原樣加回）。
--   2. 有 17 個資料庫函式用到這兩個 id，改成用自然鍵（內容取自線上目前的定義，只改用到 id 的地方）：
--      「v.id is null」（判斷有沒有這份版本）→「v.v is null」；「where id = v.id」→「where dv.document_id = v.document_id and dv.v = v.v」
--      （變數 v 與欄位 v 同名，所以更新時替表加別名 dv）；同意書「k.id」→「k.ver」或「case_id = k.case_id and ver = k.ver」。
--   不改資料：每一筆版本、同意書都保留，只是少了 id 欄位。前端畫面與功能不變。

-- ===== 1. 文件版本 document_versions =====
alter table public.diagnoses drop constraint diagnoses_source_fk;
alter table public.document_returns drop constraint document_returns_version_fk;
alter table public.document_versions drop constraint version_from_fk;
alter table public.document_views drop constraint document_views_document_id_version_v_fkey;
alter table public.medical_facts drop constraint medical_facts_document_id_version_v_fkey;
alter table public.ocr_runs drop constraint ocr_runs_version_fk;
alter table public.review_drafts drop constraint review_drafts_version_fk;
alter table public.document_versions drop constraint document_versions_pkey;
alter table public.document_versions drop constraint document_versions_document_id_v_key;
alter table public.document_versions drop column id;
alter table public.document_versions add constraint document_versions_pkey primary key (document_id, v);
alter table public.diagnoses add constraint diagnoses_source_fk FOREIGN KEY (source_document, source_version) REFERENCES document_versions(document_id, v);
alter table public.document_returns add constraint document_returns_version_fk FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;
alter table public.document_versions add constraint version_from_fk FOREIGN KEY (from_document_id, from_version) REFERENCES document_versions(document_id, v);
alter table public.document_views add constraint document_views_document_id_version_v_fkey FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;
alter table public.medical_facts add constraint medical_facts_document_id_version_v_fkey FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;
alter table public.ocr_runs add constraint ocr_runs_version_fk FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;
alter table public.review_drafts add constraint review_drafts_version_fk FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;

-- ===== 2. 同意書 consents（沒有其他表指向它） =====
alter table public.consents drop constraint consents_pkey;
alter table public.consents drop constraint consents_case_id_ver_key;
alter table public.consents drop column id;
alter table public.consents add constraint consents_pkey primary key (case_id, ver);

-- ===== 3. 用到這兩個 id 的資料庫函式 =====
-- complete_review
CREATE OR REPLACE FUNCTION public.complete_review(p_doc uuid, p_v integer, p_fields jsonb, p_review jsonb, p_review_src text, p_labs jsonb, p_dx jsonb)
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
    review = p_review, review_src = nullif(btrim(coalesce(p_review_src, '')), ''), labs = nullif(p_labs, '{}'::jsonb), dx_rows = p_dx
    where dv.document_id = v.document_id and dv.v = v.v;
  perform public.sync_diagnoses(d.id, p_v);
  delete from public.review_drafts where document_id = d.id and version_v = p_v;
  perform public.log_action(c.id, d.name || ' 第 ' || p_v || ' 版護理核對完成（' || coalesce(nullif(btrim(p_review_src), ''), '人工核對') || '）');
  reqs := public.after_doc_change(d.id);
  return jsonb_build_object('status', public.doc_status(d.id), 'facts', n, 'requests', to_jsonb(reqs));
end $function$
;

-- staff_receipt
CREATE OR REPLACE FUNCTION public.staff_receipt(p_doc uuid, p_v integer, p_how text, p_detail jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; how text := btrim(coalesce(p_how, '')); reqs uuid[];
begin
  c := public.staff_doc_case(p_doc, p_v); select * into d from public.documents where id = p_doc for update; v := public.doc_cur(d.id);
  if v.phase not in ('received','idPending') or public.doc_status(d.id) not in ('待收件','身分待確認') then raise exception '這份文件已經被核對過了' using errcode = 'P0001'; end if;
  if how = '' then raise exception '請完成核對' using errcode = '22023'; end if;
  update public.document_versions dv set phase = 'checked', id_checked_by = auth.uid(), id_checked_at = now(), id_check_how = how,
    id_check_detail = nullif(p_detail, '{}'::jsonb), admin_ok = case when d.medical then admin_ok else true end
    where dv.document_id = v.document_id and dv.v = v.v;
  perform public.log_action(c.id, d.name || ' 第 ' || v.v || ' 版' || case when d.key = 'signerId' then how else '身分確認（' || how || '）' end);
  reqs := public.after_doc_change(d.id);
  return jsonb_build_object('status', public.doc_status(d.id), 'requests', to_jsonb(reqs));
end $function$
;

-- mark_id_pending
CREATE OR REPLACE FUNCTION public.mark_id_pending(p_doc uuid, p_v integer, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; n text := btrim(coalesce(p_note, ''));
begin
  c := public.staff_doc_case(p_doc, p_v); select * into d from public.documents where id = p_doc for update; v := public.doc_cur(d.id);
  if n = '' then raise exception '請填寫說明' using errcode = '22023'; end if;
  if v.phase not in ('received','idPending') then raise exception '這份文件已經核對過了' using errcode = 'P0001'; end if;
  update public.document_versions dv set phase = 'idPending', id_note = n where dv.document_id = v.document_id and dv.v = v.v;
  perform public.log_action(c.id, d.name || ' 標示身分待確認：' || n, false);
end $function$
;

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
  update public.document_versions dv set date_confirmed = p_date, date_by = auth.uid(), date_at = now() where dv.document_id = v.document_id and dv.v = v.v;
  perform public.log_action(c.id, d.name || ' 第 ' || v.v || ' 版日期由行政確認為 ' || to_char(p_date, 'YYYY/MM/DD')
    || case when prelim is not null and prelim <> p_date then '（初步日期 ' || to_char(prelim, 'YYYY/MM/DD') || ' 來自' || src || '，已更正）' else '' end);
  reqs := public.after_doc_change(d.id);
  return jsonb_build_object('status', public.doc_status(d.id), 'requests', to_jsonb(reqs));
end $function$
;

-- doc_status
CREATE OR REPLACE FUNCTION public.doc_status(p_doc uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; ret int;
begin
  select * into d from public.documents where id = p_doc;
  if not found then return null; end if;
  select * into c from public.cases where id = d.case_id;
  if public.doc_na(d) then return '不需要'; end if;
  v := public.doc_cur(d.id);
  if v.v is null then
    return case when d.key = 'contract' then case when c.signed_at is not null then '已登錄簽約' else '待簽約' end
                when public.doc_inst(d) then '機構尚未提供' else '未上傳' end;
  end if;
  /* 最近一次退回是這個版本 → 需補件（原型 it.returned.v === v.v） */
  select version_v into ret from public.document_returns where document_id = d.id order by at desc, id desc limit 1;
  if ret = v.v then return '需補件'; end if;
  if v.phase = 'received' then return '待收件'; end if;
  if v.phase = 'idPending' then return '身分待確認'; end if;
  if d.valid_days is not null and d.valid_days <> 0 then
    /* 行政尚未確認日期：系統初步判斷（AI 日期優先，其次家屬填寫的日期） */
    if v.date_confirmed is null then
      return case when public.date_in_valid(d.valid_days, c.planned_admit, coalesce(v.date_prelim, v.user_date)) then '初步符合' else '疑似過期' end;
    end if;
    if not public.date_in_valid(d.valid_days, c.planned_admit, v.date_confirmed) then return '確認過期'; end if;
  end if;
  if d.medical and not coalesce(v.nurse_ok, false) then return '待護理核對'; end if;
  if not d.medical and not coalesce(v.admin_ok, false) then return '待收件'; end if;
  /* 上傳契約檔案不等於完成簽約：以行政的簽約紀錄為準 */
  if d.key = 'contract' and c.signed_at is null then return '待登錄簽約'; end if;
  if d.valid_days is not null and d.valid_days <> 0 then
    return case when d.valid_days - (c.planned_admit - v.date_confirmed) <= 7 then '即將到期' else '確認符合' end;
  end if;
  return '確認符合';
end $function$
;

-- dx_resync
CREATE OR REPLACE FUNCTION public.dx_resync(p_case uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); v public.document_versions; n int;
begin
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  select x.* into v from public.document_versions x join public.documents d on d.id = x.document_id
    where d.case_id = c.id and d.key = 'summary' and x.nurse_ok order by x.v desc limit 1;
  if v.v is null then raise exception '沒有需要同步的病摘診斷' using errcode = 'P0001'; end if;
  n := public.sync_diagnoses(v.document_id, v.v);
  perform public.log_action(c.id, '診斷清單同步完成（補入 ' || n || ' 筆）', false);
  return n;
end $function$
;

-- dx_synced
CREATE OR REPLACE FUNCTION public.dx_synced(p_case uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v public.document_versions;
begin
  select x.* into v from public.document_versions x join public.documents d on d.id = x.document_id
    where d.case_id = p_case and d.key = 'summary' and x.nurse_ok order by x.v desc limit 1;
  if v.v is null or v.dx_rows is null or coalesce((v.dx_rows->>'absent')::boolean, false) then return true; end if;
  if exists (select 1 from jsonb_array_elements(coalesce(v.dx_rows->'rows', '[]')) r where r->>'state' = '已確認'
      and not exists (select 1 from public.diagnoses g where g.source_document = v.document_id and g.source_version = v.v and g.source_row = (r->>'n')::int)) then return false; end if;
  return not exists (select 1 from public.diagnoses g where g.source_document = v.document_id and g.source_version <> v.v and g.superseded_at is null);
end $function$
;

-- request_documents
CREATE OR REPLACE FUNCTION public.request_documents(p_case uuid, p_docs uuid[], p_other text, p_other_medical boolean, p_reason text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.staff_case_for_update(p_case); d public.documents; v public.document_versions; due date; names text[] := '{}'; blocked text;
  reqs uuid[] := '{}'; other text := btrim(coalesce(p_other, '')); note text := btrim(coalesce(p_note, '')); before text; nid uuid;
begin
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if p_reason not in ('文件不完整或缺頁','影本不清楚','資料與申請不符','需要補充其他文件') then raise exception '請選擇原因' using errcode = '22023'; end if;
  if coalesce(array_length(p_docs, 1), 0) = 0 and other = '' then raise exception '請至少選一份文件，或填寫其他資料' using errcode = '22023'; end if;
  if exists (select 1 from unnest(coalesce(p_docs, '{}')) x where not exists (select 1 from public.documents where id = x and case_id = c.id)) then
    raise exception '文件不屬於這個案件' using errcode = 'P0001'; end if;
  select string_agg(name, '、') into blocked from public.documents where id = any(p_docs) and nurse_decides and need = '條件式必備' and not public.doc_needed(documents);
  if blocked is not null then raise exception '%是否需要由負責護理師判斷，不能直接要求補件。請先按「請護理重新判斷」。沒有送出任何補件要求。', blocked using errcode = 'P0001'; end if;
  if exists (select 1 from public.documents where id = any(p_docs) and (not public.doc_stage_active(documents, c) or (public.doc_na(documents) and not nurse_decides))) then
    raise exception '有文件目前不需要繳交，不能要求補件' using errcode = 'P0001'; end if;
  due := public.today_tw() + public.req_days();
  for d in select * from public.documents where id = any(p_docs) order by sort for update loop
    v := public.doc_cur(d.id);
    if v.v is not null then insert into public.document_returns (document_id, version_v, by, reason, note_for_family) values (d.id, v.v, auth.uid(), p_reason, nullif(note, '')); end if;
    reqs := reqs || public.new_request(d.id, '行政', p_reason, note, due);
    if not public.doc_needed(d) then
      before := case when d.need = '選填' then '選填' else public.staff_need_text(d.cond_met) end;
      update public.documents set need = '必備', cond_met = null where id = d.id;
      insert into public.document_need_changes (document_id, from_text, to_text, by, role, note) values (d.id, before, '必備', auth.uid(), 'staff', '行政要求補件');
    end if;
    names := names || public.fam_doc_name(d);
  end loop;
  if other <> '' then
    if exists (select 1 from public.documents where case_id = c.id and name = other) then raise exception '這個案件已經有同名的文件' using errcode = 'P0001'; end if;
    insert into public.documents (case_id, key, cat, name, fam_name, stage, need, medical, sort, custom_why, custom_where)
      values (c.id, 'extra_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10), 'G', other, other, '評估前', '必備', coalesce(p_other_medical, false),
        50 + (select count(*) from public.documents where case_id = c.id), '機構需要這份資料：' || coalesce(nullif(note, ''), p_reason), '請洽機構承辦人')
      returning id into nid;
    reqs := reqs || public.new_request(nid, '行政', p_reason, note, due);
    names := names || other;
  end if;
  perform public.notify_family(c.id, '請在 ' || public.md_tw(due) || ' 前補件：' || array_to_string(names, '、'));
  perform public.log_action(c.id, '行政要求補件：' || array_to_string(names, '、') || '（' || p_reason || coalesce('：' || nullif(note, ''), '') || '，期限 ' || to_char(due, 'YYYY/MM/DD') || '）');
  return jsonb_build_object('due', due, 'requests', to_jsonb(reqs));
end $function$
;

-- return_document
CREATE OR REPLACE FUNCTION public.return_document(p_doc uuid, p_v integer, p_reason text, p_note text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; due date; rid uuid; note text := btrim(coalesce(p_note, ''));
begin
  select x.* into d from public.documents x where x.id = p_doc;
  if not found then raise exception '找不到這份文件' using errcode = 'P0002'; end if;
  c := public.nurse_case_for_update(d.case_id);
  select * into d from public.documents where id = p_doc for update;
  if not public.case_can_process(c) then raise exception '授權無效或案件已結案' using errcode = 'P0001'; end if;
  if p_reason not in ('文件模糊，看不清楚','缺少頁面','內容前後矛盾','疑似不是本人的資料') then raise exception '請選擇原因' using errcode = '22023'; end if;
  v := public.doc_cur(d.id);
  if v.v is null or v.v <> p_v or public.doc_status(d.id) <> '待護理核對' then raise exception '文件狀態已改變' using errcode = 'P0001'; end if;
  due := public.today_tw() + public.req_days();
  insert into public.document_returns (document_id, version_v, by, reason, note_for_family) values (d.id, v.v, auth.uid(), p_reason, nullif(note, ''));
  rid := public.new_request(d.id, '護理', p_reason, note, due);
  delete from public.review_drafts where document_id = d.id and version_v = p_v;
  perform public.log_action(c.id, d.name || ' 退回補件：' || p_reason || '（期限 ' || to_char(due, 'YYYY/MM/DD') || '）');
  perform public.notify_family(c.id, '請在 ' || public.md_tw(due) || ' 前重新上傳「' || public.fam_doc_name(d) || '」：' || p_reason);
  return jsonb_build_object('due', due, 'requests', to_jsonb(array[rid]));
end $function$
;

-- reuse_file
CREATE OR REPLACE FUNCTION public.reuse_file(p_doc uuid, p_from uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; s public.documents; sv public.document_versions; st text; nv int; ok boolean;
begin
  c := public.doc_case_for_update(p_doc); select * into d from public.documents where id = p_doc for update;
  if public.auth_role() is distinct from 'family' or c.family_id <> auth.uid() then raise exception '只有申請人可以上傳' using errcode = '42501'; end if;
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案，無法上傳' using errcode = 'P0001'; end if;
  select * into s from public.documents where id = p_from and case_id = c.id;
  sv := public.doc_cur(p_from);
  ok := s.id is not null and s.id <> d.id and sv.v is not null and sv.storage_path is not null and not sv.file_removed and (
    (d.cat = 'B' and s.key = 'exam')
    or (d.cat = 'D' and s.cat in ('C','D') and sv.from_document_id is null and public.doc_status(s.id) <> '需補件'));
  if not ok then raise exception '這份文件不能沿用' using errcode = 'P0001'; end if;
  if public.doc_na(d) then raise exception '這份文件不需要繳交' using errcode = 'P0001'; end if;
  st := public.doc_status(d.id);
  if st not in ('未上傳','確認過期','需補件') then raise exception '這份文件機構正在確認中，不需要重複上傳' using errcode = 'P0001'; end if;
  nv := coalesce((select max(v) from public.document_versions where document_id = d.id), 0) + 1;
  insert into public.document_versions (document_id, v, storage_path, file_name, mime, file_size, uploaded_by, user_date, phase, from_document_id, from_version)
    values (d.id, nv, sv.storage_path, sv.file_name, sv.mime, sv.file_size, auth.uid(), case when d.valid_days is not null then sv.user_date end, 'received', s.id, sv.v);
  update public.document_requests set uploaded_at = now() where id = (public.open_request(d.id)).id;
  perform public.log_action(c.id, '上傳 ' || d.name || '（第 ' || nv || ' 版，沿用「' || s.name || '」第 ' || sv.v || ' 版檔案）');
  return nv;
end $function$
;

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
      if v.v is not null then insert into public.document_returns (document_id, version_v, by, reason, note_for_family) values (d.id, v.v, auth.uid(), '護理師需要補充資料', reason); end if;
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
end $function$
;

-- save_review_draft
CREATE OR REPLACE FUNCTION public.save_review_draft(p_doc uuid, p_v integer, p_data jsonb)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; t timestamptz;
begin
  select x.* into d from public.documents x where x.id = p_doc;
  if not found then raise exception '找不到這份文件' using errcode = 'P0002'; end if;
  c := public.nurse_case_for_update(d.case_id);
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  v := public.doc_cur(d.id);
  if v.v is null or v.v <> p_v then raise exception '文件已有新版本或已被移除，請重新開啟' using errcode = 'P0001'; end if;
  if coalesce(v.nurse_ok, false) then raise exception '這個版本已完成核對' using errcode = 'P0001'; end if;
  insert into public.review_drafts (document_id, version_v, data, updated_by) values (d.id, p_v, coalesce(p_data, '{}'), auth.uid())
    on conflict (document_id, version_v) do update set data = excluded.data, updated_by = excluded.updated_by, updated_at = now()
    returning updated_at into t;
  return t;
end $function$
;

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
  accepted := v.v is not null and public.doc_status(d.id) not in ('需補件','確認過期');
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
  elsif not public.doc_needed(d) and q.id is not null and v.v is null then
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
end $function$
;

-- staff_doc_case
CREATE OR REPLACE FUNCTION public.staff_doc_case(p_doc uuid, p_v integer)
 RETURNS cases
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases; d public.documents; v public.document_versions;
begin
  if public.auth_role() is distinct from 'staff' then raise exception '只有行政可以收件核對' using errcode = '42501'; end if;
  c := public.doc_case_for_update(p_doc);
  select * into d from public.documents where id = p_doc;
  if not public.doc_can_process(d, c) then raise exception '資料授權無效或案件已結案，不能收件' using errcode = 'P0001'; end if;
  v := public.doc_cur(d.id);
  if v.v is null or v.v <> p_v then raise exception '文件已有新版本，請重新開啟' using errcode = 'P0001'; end if;
  return c;
end $function$
;

-- consent_state
CREATE OR REPLACE FUNCTION public.consent_state(p_case uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select case when k.ver is null then '未簽署' when k.withdrawn_at is not null then '已撤回' else k.state end
  from (select 1) x left join lateral (select * from public.consents where case_id = p_case order by ver desc limit 1) k on true
$function$
;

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
  if c.closed_at is not null or k.ver is null or k.withdrawn_at is not null or k.state <> '有效' then raise exception '授權已經不是有效狀態' using errcode = 'P0001'; end if;
  update public.consents set withdrawn_at = now(), withdrawn_by = auth.uid() where case_id = k.case_id and ver = k.ver;
  update public.cases set closed_at = now(), closed_by = auth.uid(), closed_title = '您已撤回資料授權同意', closed_reason = '家屬撤回同意', closed_type = '撤回', updated_at = now() where id = c.id;
  perform public.log_action(c.id, '申請人撤回資料授權同意（第 ' || k.form_ver || ' 版，' || k.signer_type || ' 於 ' || to_char(k.signed_at at time zone 'Asia/Taipei', 'YYYY/MM/DD HH24:MI') || ' 簽署），停止新的資料處理，案件結案交保存規則處理');
end $function$
;

-- verify_proxy
CREATE OR REPLACE FUNCTION public.verify_proxy(p_case uuid, p_ok boolean, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.staff_case_for_update(p_case); k public.consents; n text := btrim(coalesce(p_note, '')); done boolean;
begin
  if n = '' then raise exception '請填寫核實說明' using errcode = '22023'; end if;
  if c.family_id = auth.uid() then raise exception '不能核實自己提出的案件' using errcode = '42501'; end if;
  select * into k from public.consents where case_id = c.id order by ver desc limit 1 for update;
  if k.ver is null or k.state <> '待代理權核實' or k.withdrawn_at is not null then raise exception '同意狀態已變更，請重新整理' using errcode = 'P0001'; end if;
  if p_ok then
    select exists (select 1 from public.document_versions v where v.document_id = k.proof_document_id
        and v.v = (select max(v2.v) from public.document_versions v2 where v2.document_id = k.proof_document_id)
        and v.phase = 'checked' and v.admin_ok
        and not exists (select 1 from public.document_returns r where r.document_id = v.document_id and r.version_v = v.v)) into done;
    if not done then raise exception '請先完成證明文件收件核對' using errcode = 'P0001'; end if;
  end if;
  update public.consents set state = case when p_ok then '有效' else '代理權未通過' end, verified_at = now(), verified_by = auth.uid(), verify_note = n where case_id = k.case_id and ver = k.ver;
  perform public.log_action(c.id, case when p_ok then '代理權已確認，資料授權生效（' || n || '）' else '代理權無法核實，需要重新簽署（' || n || '）' end);
end $function$
;
