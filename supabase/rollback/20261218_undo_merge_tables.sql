/* 退回 migration 000048～000055 的資料表合併、自然鍵與去重複（2026/12/18 產生；平常不要執行）
 * 用途：客戶驗收不通過、或合併後發現問題要改回 41 張表時使用。合併後才新增、修改的資料會一併轉回舊表，不會遺失。
 * 用法：
 *   1. 前端也要一起退回到合併前的版本（git revert 合併那個 commit），兩邊要一致。
 *   2. 把這個檔案複製到 supabase/migrations/，檔名改成下一個編號（例如 20261219000056_undo_merge_tables.sql），再 npm run db:push。
 *      db:push 會把整個檔案放在同一個交易裡執行，中途任何一步失敗都會整個取消，資料庫維持原狀。
 *   3. 跑 npm run test:rls、test:e2e 確認（測試要一起退回到合併前的版本）。
 * 內容：舊表從 archive 移回 public → 用合併後欄位的現有資料重建舊表內容 → 還原外鍵、讀取規則、權限、觸發器 →
 *       還原 50 個函式為合併前版本 → 刪掉合併新增的欄位、document_events、輔助函式、診斷修改操作紀錄。
 * 來源：外鍵與讀取規則取自合併前備份（桌面 longhealthcare-資料庫備份/20261218-合併前），函式取自合併前雲端版本。
 * 注意：這個檔案沒有在雲端實際執行過（見 docs/DATABASE.md 第 15 節）。
 *       合併後 JSONB 裡的使用者 id 沒有外鍵；若某個帳號在合併後被刪掉、又留在聯絡人、草稿等紀錄裡，第 3 步加外鍵會失敗並整個取消，
 *       這時要先把那些紀錄的使用者 id 清掉或改掉再執行。 */

-- 1. 舊表移回 public
alter table archive.system_env set schema public;
alter table archive.partner_hospitals set schema public;
alter table archive.doc_catalog_parts set schema public;
alter table archive.document_parts set schema public;
alter table archive.case_visits set schema public;
alter table archive.case_deposits set schema public;
alter table archive.review_drafts set schema public;
alter table archive.assessment_items set schema public;
alter table archive.habit_card_sections set schema public;
alter table archive.habit_reviews set schema public;
alter table archive.document_need_changes set schema public;
alter table archive.document_need_asks set schema public;
alter table archive.document_reminders set schema public;
alter table archive.document_returns set schema public;
alter table archive.case_assignments set schema public;
alter table archive.diagnosis_changes set schema public;
alter table archive.mail_attempts set schema public;
alter table archive.contacts set schema public;
alter table archive.habit_cards set schema public;

-- 1-0. 退回 000055：檢驗值 labs 欄位加回（內容以 medical_facts 為準，舊的 JSON 不還原；畫面不讀這個欄位）、同意書撤回改回只記時間
drop function public.complete_review(uuid, integer, jsonb, jsonb, text, jsonb);
alter table public.document_versions add column labs jsonb;
alter table public.consents drop constraint consents_withdrawn_state, drop constraint consents_state_check;
update public.consents set state = '有效' where state = '已撤回';
alter table public.consents add constraint consents_state_check check (state in ('有效','待代理權核實','代理權未通過','已撤回','已取代'));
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
end $function$;
CREATE OR REPLACE FUNCTION public.consent_state(p_case uuid)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select case when k.ver is null then '未簽署' when k.withdrawn_at is not null then '已撤回' else k.state end
  from (select 1) x left join lateral (select * from public.consents where case_id = p_case order by ver desc limit 1) k on true
$function$;

-- 1-1. 退回 000054：照顧摘要卡、住民身分待確認改回流水號 id（之後還原的函式要用到 id，所以先做）
drop policy care_cards_read on public.care_cards;
drop policy care_card_caregivers_read on public.care_card_caregivers;
drop function public.is_caregiver_of(uuid, int);
alter table public.care_cards add column id uuid not null default gen_random_uuid();
alter table public.care_card_caregivers add column card_id uuid;
update public.care_card_caregivers g set card_id = k.id from public.care_cards k where k.case_id = g.case_id and k.v = g.v;
alter table public.care_card_caregivers drop constraint care_card_caregivers_card_fk, drop constraint care_card_caregivers_pkey;
alter table public.care_cards drop constraint care_cards_pkey, add constraint care_cards_pkey primary key (id), add constraint care_cards_case_id_v_key unique (case_id, v);
alter table public.care_card_caregivers alter column card_id set not null, add constraint care_card_caregivers_pkey primary key (card_id, caregiver_id),
  add constraint care_card_caregivers_card_id_fkey foreign key (card_id) references public.care_cards(id) on delete cascade, drop column case_id, drop column v;
CREATE OR REPLACE FUNCTION public.is_caregiver_of(p_card uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select public.auth_role() = 'care' and exists (
    select 1 from public.care_cards k join public.care_card_caregivers g on g.card_id = k.id
    where k.id = p_card and k.status = '已開放' and g.caregiver_id = auth.uid())
$function$;
create policy care_cards_read on public.care_cards for select using ((is_case_nurse(case_id) OR (auth_role() = 'staff'::text) OR is_caregiver_of(id)));
create policy care_card_caregivers_read on public.care_card_caregivers for select using ((((caregiver_id = auth.uid()) AND (auth_role() = 'care'::text)) OR (EXISTS ( SELECT 1
   FROM care_cards k
  WHERE ((k.id = care_card_caregivers.card_id) AND (is_case_nurse(k.case_id) OR (auth_role() = 'staff'::text)))))));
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

CREATE OR REPLACE FUNCTION public.my_care_card(p_user uuid, p_case uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select jsonb_build_object('card_id', k.id, 'v', k.v, 'status', k.status, 'content', case when k.status = '已開放' then k.content end,
      'opened_at', k.opened_at, 'opened_by_name', (select name from public.profiles where id = k.opened_by), 'end_at', k.end_at, 'end_note', k.end_note,
      'patient_name', rs.name, 'planned_admit', c.planned_admit)
  from public.care_cards k join public.cases c on c.id = k.case_id join public.residents rs on rs.id = c.resident_id
  where k.case_id = p_case and k.status in ('已開放','已停用') and c.closed_at is null and c.archived_at is null
    and exists (select 1 from public.care_card_caregivers g where g.card_id = k.id and g.caregiver_id = p_user)
    and exists (select 1 from public.profiles p where p.id = p_user and p.role = 'care' and p.status = '啟用')
  order by k.v desc limit 1
$function$;

CREATE OR REPLACE FUNCTION public.my_care_residents()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('case_id', c.id, 'patient_name', rs.name, 'planned_admit', c.planned_admit,
      'card_v', k.v, 'card_status', k.status, 'call', k.content->>'call') order by c.planned_admit), '[]'::jsonb)
  from public.care_cards k
  join public.care_card_caregivers g on g.card_id = k.id and g.caregiver_id = auth.uid()
  join public.cases c on c.id = k.case_id and c.closed_at is null
  join public.residents rs on rs.id = c.resident_id
  where public.auth_role() = 'care' and k.status in ('已開放', '已停用')
    and k.v = (select max(k2.v) from public.care_cards k2 where k2.case_id = k.case_id and k2.status in ('已開放', '已停用'))
$function$;

CREATE OR REPLACE FUNCTION public.open_care_card(p_case uuid, p_draft_v integer, p_content jsonb, p_basis jsonb, p_caregivers uuid[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); dr public.care_cards; cur public.care_cards; nv int; cid uuid; names text;
begin
  if not public.card_allowed(c) then raise exception '案件尚未符合開放條件（需已簽約、評估通過、必要文件確認符合、診斷已同步、習慣卡初審完成，且授權有效）' using errcode = 'P0001'; end if;
  perform public.check_caregivers(p_caregivers);
  if jsonb_typeof(p_content) <> 'object' or jsonb_typeof(p_basis) <> 'object' then raise exception '摘要卡內容不完整' using errcode = '22023'; end if;
  select * into cur from public.care_cards where case_id = c.id and status in ('已開放','已停用') order by v desc limit 1;
  select * into dr from public.care_cards where case_id = c.id and status = '草稿' order by v desc limit 1;
  if p_draft_v is null then
    /* 第一次開放：不能已經有開放或停用中的卡（那要用修訂） */
    if cur.id is not null or dr.id is not null then raise exception '摘要卡已被其他人修改，請重新開啟' using errcode = 'P0001'; end if;
    nv := coalesce((select max(v) from public.care_cards where case_id = c.id), 0) + 1;
    insert into public.care_cards (case_id, v, status, content, basis, review, opened_by, opened_at, updated_by)
      values (c.id, nv, '已開放', p_content, p_basis, jsonb_build_object('state', '有效', 'fields', '[]'::jsonb), auth.uid(), now(), auth.uid()) returning id into cid;
  else
    if dr.id is null or dr.v <> p_draft_v then raise exception '摘要卡已被其他人修改，請重新開啟' using errcode = 'P0001'; end if;
    nv := dr.v;
    /* 新版開放與舊版取代在同一個交易內完成 */
    if cur.id is not null then
      update public.care_cards set status = '已取代', end_at = now(), end_note = '由第 ' || nv || ' 版取代', updated_by = auth.uid(), updated_at = now() where id = cur.id;
    end if;
    update public.care_cards set status = '已開放', content = p_content, basis = p_basis, review = jsonb_build_object('state', '有效', 'fields', '[]'::jsonb),
      opened_by = auth.uid(), opened_at = now(), updated_by = auth.uid(), updated_at = now() where id = dr.id;
    cid := dr.id;
    delete from public.care_card_caregivers where card_id = cid;
  end if;
  insert into public.care_card_caregivers (card_id, caregiver_id) select cid, x from unnest(p_caregivers) x;
  select string_agg(p.name, '、') into names from public.profiles p where p.id = any(p_caregivers);
  perform public.log_action(c.id, '照顧摘要卡第 ' || nv || ' 版開放給 ' || names, false);
  return nv;
end $function$;

CREATE OR REPLACE FUNCTION public.revise_care_card(p_case uuid, p_expect_v integer, p_content jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); cur public.care_cards; nv int; cid uuid;
begin
  if not public.case_can_process(c) then raise exception '目前不能建立新版本' using errcode = 'P0001'; end if;
  select * into cur from public.care_cards where case_id = c.id and status in ('已開放','已停用') order by v desc limit 1;
  if cur.id is null or cur.v <> p_expect_v or exists (select 1 from public.care_cards where case_id = c.id and status = '草稿') then
    raise exception '摘要卡已被其他人修改，請重新整理' using errcode = 'P0001'; end if;
  nv := cur.v + 1;
  insert into public.care_cards (case_id, v, status, content, basis, updated_by) values (c.id, nv, '草稿', coalesce(p_content, '{}'), '{}', auth.uid()) returning id into cid;
  insert into public.care_card_caregivers (card_id, caregiver_id) select cid, g.caregiver_id from public.care_card_caregivers g where g.card_id = cur.id;
  perform public.log_action(c.id, '建立照顧摘要卡第 ' || nv || ' 版草稿', false);
  return nv;
end $function$;

CREATE OR REPLACE FUNCTION public.resume_care_card(p_case uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); k public.care_cards;
begin
  if not public.case_can_process(c) then raise exception '案件已結案或授權已撤回，不能開放' using errcode = 'P0001'; end if;
  select * into k from public.care_cards where case_id = c.id and status = '已停用' order by v desc limit 1 for update;
  if k.id is null then raise exception '摘要卡目前不是停用狀態' using errcode = 'P0001'; end if;
  update public.care_cards set status = '已開放', end_at = null, end_note = null, updated_by = auth.uid(), updated_at = now() where id = k.id;
  perform public.log_action(c.id, '重新開放照顧摘要卡第 ' || k.v || ' 版', false);
end $function$;

CREATE OR REPLACE FUNCTION public.resume_care_card_as(p_case uuid, p_by uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases; k public.care_cards;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception '只有後端程式可以執行' using errcode = '42501'; end if;
  select * into c from public.cases where id = p_case for update;
  if not found then raise exception '找不到這個案件' using errcode = 'P0002'; end if;
  if c.nurse_id is distinct from p_by or not exists (select 1 from public.profiles where id = p_by and role = 'nurse' and status = '啟用') then
    raise exception '您不是這位住民的負責護理師' using errcode = '42501'; end if;
  if not public.case_can_process(c) then raise exception '案件已結案或授權已撤回，不能開放' using errcode = 'P0001'; end if;
  select * into k from public.care_cards where case_id = c.id and status = '已停用' order by v desc limit 1 for update;
  if k.id is null then raise exception '摘要卡目前不是停用狀態' using errcode = 'P0001'; end if;
  update public.care_cards set status = '已開放', end_at = null, end_note = null, updated_by = p_by, updated_at = now() where id = k.id;
  insert into public.audit_logs (case_id, actor, actor_name, role, action, family_visible)
    values (c.id, p_by, coalesce((select name from public.profiles where id = p_by), ''), 'nurse', '重新開放照顧摘要卡第 ' || k.v || ' 版', false);
  return k.v;
end $function$;

CREATE OR REPLACE FUNCTION public.stop_care_card(p_case uuid, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); n text := btrim(coalesce(p_note, '')); k public.care_cards;
begin
  if n = '' then raise exception '請填寫原因' using errcode = '22023'; end if;
  select * into k from public.care_cards where case_id = c.id and status = '已開放' for update;
  if k.id is null then raise exception '摘要卡目前不是開放狀態' using errcode = 'P0001'; end if;
  update public.care_cards set status = '已停用', end_at = now(), end_note = n, updated_by = auth.uid(), updated_at = now() where id = k.id;
  perform public.log_action(c.id, '停用照顧摘要卡第 ' || k.v || ' 版：' || n, false);
end $function$;
alter table public.resident_conflicts add column id bigint generated always as identity;
alter table public.resident_conflicts drop constraint resident_conflicts_pkey, add constraint resident_conflicts_pkey primary key (id),
  add constraint resident_conflicts_family_id_apply_token_key unique (family_id, apply_token);
drop function public.resolve_resident_conflict(uuid, text, text);
CREATE OR REPLACE FUNCTION public.resolve_resident_conflict(p_id bigint, p_resolution text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.resident_conflicts; note text := btrim(coalesce(p_resolution, ''));
begin
  if public.auth_role() is distinct from 'staff' then raise exception '只有行政可以處理' using errcode = '42501'; end if;
  if note = '' then raise exception '請填寫處理說明（例如已電話確認的結果）' using errcode = '22023'; end if;
  select * into r from public.resident_conflicts where id = p_id for update;
  if not found then raise exception '找不到這筆紀錄' using errcode = 'P0002'; end if;
  if r.resolved_at is not null then raise exception '這筆紀錄已經處理過了' using errcode = 'P0001'; end if;
  update public.resident_conflicts set resolved_at = now(), resolved_by = auth.uid(), resolution = note where id = p_id;
  perform public.log_action(null, '處理住民資料不一致的申請（' || r.submitted_name || '）：' || note, false);
end $function$;
revoke execute on function public.resolve_resident_conflict(bigint, text) from public, anon;
grant execute on function public.resolve_resident_conflict(bigint, text) to authenticated, service_role;

-- 2. 用現在的資料重建舊表（合併後新增的資料都在新欄位裡，先清空舊表再整批轉回）
delete from public.system_env;
delete from public.partner_hospitals;
delete from public.doc_catalog_parts;
delete from public.document_parts;
delete from public.case_visits;
delete from public.case_deposits;
delete from public.review_drafts;
delete from public.assessment_items;
delete from public.habit_card_sections;
delete from public.habit_reviews;
delete from public.document_need_changes;
delete from public.document_need_asks;
delete from public.document_reminders;
delete from public.document_returns;
delete from public.case_assignments;
delete from public.diagnosis_changes;
delete from public.mail_attempts;
delete from public.contacts;
delete from public.habit_cards;
insert into public.system_env (id, is_test) select 1, is_test from public.org_settings where id = 1;
insert into public.partner_hospitals (name, sort, active)
  select x->>'name', (x->>'sort')::int, (x->>'active')::boolean from public.org_settings o, jsonb_array_elements(o.partners) with ordinality a(x, i) where o.id = 1 order by i;
insert into public.doc_catalog_parts (catalog_key, k, name, need, sort)
  select k.key, x->>'k', x->>'name', x->>'need', (x->>'sort')::int from public.doc_catalog k, jsonb_array_elements(k.parts) x;
insert into public.document_parts (document_id, k, name, need, sort)
  select d.id, x->>'k', x->>'name', x->>'need', (x->>'sort')::int from public.documents d, jsonb_array_elements(d.parts) x;
insert into public.contacts (case_id, name, rel, phone, sort, updated_by, updated_at)
  select c.id, x->>'name', coalesce(x->>'rel', ''), x->>'phone', (a.i - 1)::int, (x->>'updated_by')::uuid, coalesce((x->>'updated_at')::timestamptz, now())
  from public.cases c, jsonb_array_elements(c.contacts) with ordinality a(x, i);
insert into public.case_visits (case_id, needed, status, visit_date, visit_time, done_at, note, updated_by, updated_at)
  select id, visit->>'needed', visit->>'status', (visit->>'visit_date')::date, (visit->>'visit_time')::time, (visit->>'done_at')::timestamptz, visit->>'note',
    (visit->>'updated_by')::uuid, (visit->>'updated_at')::timestamptz from public.cases where visit is not null;
insert into public.case_deposits (case_id, applicable, status, note, updated_by, updated_at)
  select id, deposit->>'applicable', deposit->>'status', deposit->>'note', (deposit->>'updated_by')::uuid, (deposit->>'updated_at')::timestamptz
  from public.cases where deposit is not null;
insert into public.review_drafts (document_id, version_v, data, updated_by, updated_at)
  select document_id, v, draft->'data', (draft->>'updated_by')::uuid, (draft->>'updated_at')::timestamptz from public.document_versions where draft is not null;
insert into public.assessment_items (assessment_id, document_id) select a.id, (x #>> '{}')::uuid from public.assessments a, jsonb_array_elements(a.items) x;
insert into public.habit_cards (case_id, draft, draft_rev, draft_updated_at, draft_updated_by, sections)
  select id, habit_draft, habit_rev, habit_updated_at, habit_updated_by, habit_sections from public.cases where habit_draft is not null;
insert into public.habit_card_sections (case_id, sec, updated_at, updated_by)
  select h.case_id, s.key, (s.value->>'updated_at')::timestamptz, (s.value->>'updated_by')::uuid from public.habit_cards h, jsonb_each(h.sections) s;
insert into public.habit_reviews (case_id, rev, state, diff_res, note, med_snapshot, snap, reviewed_by, reviewed_at)
  select s.case_id, s.rev, x->>'state', x->'diff_res', x->>'note', x->'med_snapshot', x->'snap', (x->>'reviewed_by')::uuid, (x->>'reviewed_at')::timestamptz
  from public.habit_submissions s, jsonb_array_elements(s.reviews) x order by (x->>'reviewed_at')::timestamptz, (x->>'seq')::bigint;
insert into public.mail_attempts (job_id, at, by, send_key, result, error, to_email)
  select j.id, (x->>'at')::timestamptz, (x->>'by')::uuid, x->>'send_key', x->>'result', x->>'error', x->>'to_email'
  from public.mail_jobs j, jsonb_array_elements(j.attempts) with ordinality a(x, i) order by (x->>'at')::timestamptz, i;
insert into public.document_need_changes (document_id, by, at, note, from_text, to_text, role)
  select document_id, by, at, note, coalesce(detail->>'from_text', ''), detail->>'to_text', detail->>'role' from public.document_events where kind = '需求判斷' order by at, id;
insert into public.document_need_asks (document_id, asked_by, asked_at, note, done_at, done_by)
  select document_id, by, at, note, (detail->>'done_at')::timestamptz, (detail->>'done_by')::uuid from public.document_events where kind = '請護理重新判斷' order by at, id;
insert into public.document_reminders (document_id, by, at, due)
  select document_id, by, at, (detail->>'due')::date from public.document_events where kind = '提醒' order by at, id;
insert into public.document_returns (document_id, version_v, by, at, reason, note_for_family)
  select document_id, version_v, by, at, detail->>'reason', note from public.document_events where kind = '退回' order by at, id;
-- 分配：舊資料轉入的（legacy）在舊表是「操作人、時間都空白」
insert into public.case_assignments (case_id, nurse_id, from_nurse_id, reason, by, at)
  select case_id, (detail->>'nurse_id')::uuid, (detail->>'from_nurse_id')::uuid, detail->>'reason',
    case when detail ? 'legacy' then null else actor end, case when detail ? 'legacy' then null else at end
  from public.audit_logs where detail->>'type' = '分配' order by at, id;
insert into public.diagnosis_changes (diagnosis_id, by, at, from_status, to_status, text_before, text_after, reason)
  select (detail->>'diagnosis_id')::uuid, actor, at, detail->>'from_status', detail->>'to_status', detail->>'text_before', detail->>'text_after', detail->>'reason'
  from public.audit_logs l where detail->>'type' = '診斷' and exists (select 1 from public.diagnoses g where g.id = (l.detail->>'diagnosis_id')::uuid) order by at, id;

-- 3. 外鍵、讀取規則、API 權限
alter table public.document_need_changes add constraint document_need_changes_by_fkey FOREIGN KEY (by) REFERENCES profiles(id);
alter table public.document_need_changes add constraint document_need_changes_document_id_fkey FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE;
alter table public.document_need_asks add constraint document_need_asks_asked_by_fkey FOREIGN KEY (asked_by) REFERENCES profiles(id);
alter table public.document_need_asks add constraint document_need_asks_document_id_fkey FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE;
alter table public.document_need_asks add constraint document_need_asks_done_by_fkey FOREIGN KEY (done_by) REFERENCES profiles(id);
alter table public.diagnosis_changes add constraint diagnosis_changes_by_fkey FOREIGN KEY (by) REFERENCES profiles(id);
alter table public.diagnosis_changes add constraint diagnosis_changes_diagnosis_id_fkey FOREIGN KEY (diagnosis_id) REFERENCES diagnoses(id) ON DELETE CASCADE;
alter table public.review_drafts add constraint review_drafts_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
alter table public.review_drafts add constraint review_drafts_version_fk FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;
alter table public.case_assignments add constraint case_assignments_by_fkey FOREIGN KEY (by) REFERENCES profiles(id);
alter table public.case_assignments add constraint case_assignments_case_id_fkey FOREIGN KEY (case_id) REFERENCES cases(id) ON DELETE CASCADE;
alter table public.case_assignments add constraint case_assignments_from_nurse_id_fkey FOREIGN KEY (from_nurse_id) REFERENCES profiles(id);
alter table public.case_assignments add constraint case_assignments_nurse_id_fkey FOREIGN KEY (nurse_id) REFERENCES profiles(id);
alter table public.contacts add constraint contacts_case_id_fkey FOREIGN KEY (case_id) REFERENCES cases(id) ON DELETE CASCADE;
alter table public.contacts add constraint contacts_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
alter table public.assessment_items add constraint assessment_items_assessment_id_fkey FOREIGN KEY (assessment_id) REFERENCES assessments(id) ON DELETE CASCADE;
alter table public.assessment_items add constraint assessment_items_document_id_fkey FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE;
alter table public.document_returns add constraint document_returns_by_fkey FOREIGN KEY (by) REFERENCES profiles(id);
alter table public.document_returns add constraint document_returns_version_fk FOREIGN KEY (document_id, version_v) REFERENCES document_versions(document_id, v) ON DELETE CASCADE;
alter table public.doc_catalog_parts add constraint doc_catalog_parts_catalog_key_fkey FOREIGN KEY (catalog_key) REFERENCES doc_catalog(key) ON DELETE CASCADE;
alter table public.document_parts add constraint document_parts_document_id_fkey FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE;
alter table public.document_reminders add constraint document_reminders_by_fkey FOREIGN KEY (by) REFERENCES profiles(id);
alter table public.document_reminders add constraint document_reminders_document_id_fkey FOREIGN KEY (document_id) REFERENCES documents(id) ON DELETE CASCADE;
alter table public.mail_attempts add constraint mail_attempts_by_fkey FOREIGN KEY (by) REFERENCES profiles(id);
alter table public.mail_attempts add constraint mail_attempts_job_id_fkey FOREIGN KEY (job_id) REFERENCES mail_jobs(id) ON DELETE CASCADE;
alter table public.habit_reviews add constraint habit_reviews_case_id_fkey FOREIGN KEY (case_id) REFERENCES cases(id) ON DELETE CASCADE;
alter table public.habit_reviews add constraint habit_reviews_rev_fk FOREIGN KEY (case_id, rev) REFERENCES habit_submissions(case_id, rev);
alter table public.habit_reviews add constraint habit_reviews_reviewed_by_fkey FOREIGN KEY (reviewed_by) REFERENCES profiles(id);
alter table public.case_visits add constraint case_visits_case_id_fkey FOREIGN KEY (case_id) REFERENCES cases(id) ON DELETE CASCADE;
alter table public.case_visits add constraint case_visits_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
alter table public.habit_card_sections add constraint habit_card_sections_case_id_fkey FOREIGN KEY (case_id) REFERENCES habit_cards(case_id) ON DELETE CASCADE;
alter table public.habit_card_sections add constraint habit_card_sections_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
alter table public.case_deposits add constraint case_deposits_case_id_fkey FOREIGN KEY (case_id) REFERENCES cases(id) ON DELETE CASCADE;
alter table public.case_deposits add constraint case_deposits_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES profiles(id);
alter table public.habit_cards add constraint habit_cards_case_id_fkey FOREIGN KEY (case_id) REFERENCES cases(id) ON DELETE CASCADE;
alter table public.habit_cards add constraint habit_cards_draft_updated_by_fkey FOREIGN KEY (draft_updated_by) REFERENCES profiles(id);
create policy partner_hospitals_read on public.partner_hospitals for select using (true);
create policy document_need_changes_read on public.document_need_changes for select using (can_read_document(document_id));
create policy document_need_asks_read on public.document_need_asks for select using (can_read_document(document_id));
create policy diagnosis_changes_read on public.diagnosis_changes for select using ((EXISTS ( SELECT 1
   FROM diagnoses g
  WHERE ((g.id = diagnosis_changes.diagnosis_id) AND is_case_nurse(g.case_id)))));
create policy review_drafts_read on public.review_drafts for select using ((EXISTS ( SELECT 1
   FROM documents d
  WHERE ((d.id = review_drafts.document_id) AND is_case_nurse(d.case_id) AND (d.cat = ANY (ARRAY['B'::text, 'C'::text, 'D'::text]))))));
create policy case_assignments_read on public.case_assignments for select using (((auth_role() = ANY (ARRAY['staff'::text, 'admin'::text])) OR is_case_nurse(case_id) OR can_assign()));
create policy contacts_read on public.contacts for select using (can_read_case(case_id));
create policy assessment_items_read on public.assessment_items for select using ((EXISTS ( SELECT 1
   FROM assessments a
  WHERE ((a.id = assessment_items.assessment_id) AND (is_family_of(a.case_id) OR (auth_role() = 'staff'::text) OR is_case_nurse(a.case_id))))));
create policy document_returns_read on public.document_returns for select using (can_read_document(document_id));
create policy doc_catalog_parts_read on public.doc_catalog_parts for select using (true);
create policy document_parts_read on public.document_parts for select using (can_read_document(document_id));
create policy document_reminders_read on public.document_reminders for select using (can_read_document(document_id));
create policy mail_attempts_read on public.mail_attempts for select using ((auth_role() = ANY (ARRAY['staff'::text, 'admin'::text])));
create policy habit_reviews_read on public.habit_reviews for select using ((is_family_of(case_id) OR (auth_role() = 'staff'::text) OR is_case_nurse(case_id)));
create policy case_visits_read on public.case_visits for select using (((auth_role() = 'staff'::text) OR is_family_of(case_id)));
create policy habit_card_sections_read on public.habit_card_sections for select using (is_family_of(case_id));
create policy system_env_read on public.system_env for select using (true);
create policy case_deposits_read on public.case_deposits for select using (((auth_role() = 'staff'::text) OR is_family_of(case_id)));
create policy habit_cards_read on public.habit_cards for select using (is_family_of(case_id));
grant select on public.system_env to authenticated;
grant select on public.partner_hospitals to authenticated;
grant select on public.doc_catalog_parts to authenticated;
grant select on public.document_parts to authenticated;
grant select on public.case_visits to authenticated;
grant select on public.case_deposits to authenticated;
grant select on public.review_drafts to authenticated;
grant select on public.assessment_items to authenticated;
grant select on public.habit_card_sections to authenticated;
grant select on public.habit_reviews to authenticated;
grant select on public.document_need_changes to authenticated;
grant select on public.document_need_asks to authenticated;
grant select on public.document_reminders to authenticated;
grant select on public.document_returns to authenticated;
grant select on public.case_assignments to authenticated;
grant select on public.diagnosis_changes to authenticated;
grant select on public.mail_attempts to authenticated;
grant select on public.contacts to authenticated;
grant select on public.habit_cards to authenticated;

-- 4. 分配同步觸發器（合併前版本），拿掉合併後的 audit_logs_assign
drop trigger audit_logs_assign on public.audit_logs;
drop function public.assign_from_log();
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
create trigger case_assignment_sync after insert on public.case_assignments for each row execute function public.case_assignment_sync();

-- 5. 函式還原為合併前版本（名稱、參數相同，直接覆蓋）
CREATE OR REPLACE FUNCTION public.is_test_env()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ select coalesce((select is_test from public.system_env where id = 1), false) $function$;

CREATE OR REPLACE FUNCTION public.update_org_settings(p_rev integer, p_name text, p_phone text, p_hours text, p_request_days integer, p_retention_days integer, p_flow_mode text, p_partners text[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.org_settings; n int := 0; h text;
begin
  perform public.admin_guard();
  select * into o from public.org_settings where id = 1 for update;
  if o.rev <> p_rev then raise exception '其他管理員剛更新過設定，請重新開啟後再修改' using errcode = 'P0001'; end if;
  if p_flow_mode not in ('先審後簽','先簽後審') then raise exception '請選擇入住流程順序' using errcode = '22023'; end if;
  if coalesce(p_request_days, 0) not between 1 and 60 then raise exception '補件期限請填 1～60 天' using errcode = '22023'; end if;
  if coalesce(p_retention_days, 0) < 30 then raise exception '結案資料保存天數至少 30 天' using errcode = '22023'; end if;
  update public.org_settings set name = coalesce(nullif(btrim(coalesce(p_name, '')), ''), o.name), phone = btrim(coalesce(p_phone, '')), hours = btrim(coalesce(p_hours, '')),
    request_days = p_request_days, retention_days = p_retention_days, flow_mode = p_flow_mode, rev = o.rev + 1, updated_at = now(), updated_by = auth.uid() where id = 1;
  /* 合作醫院：清單上的依順序啟用（新的就新增），不在清單上的停用（保留紀錄，舊案件的醫院名稱不受影響） */
  update public.partner_hospitals set active = false where active;   -- 一定要有 where：Supabase 的 safeupdate 會拒絕沒有條件的 UPDATE
  foreach h in array coalesce(p_partners, '{}') loop
    h := btrim(h);
    if h <> '' then
      insert into public.partner_hospitals (name, sort, active) values (h, n, true) on conflict (name) do update set sort = excluded.sort, active = true;
      n := n + 1;
    end if;
  end loop;
  perform public.log_action(null, '機構設定已更新' || case when o.flow_mode <> p_flow_mode then '（入住流程：' || o.flow_mode || ' → ' || p_flow_mode || '，只影響之後新建的申請）' else '' end, false);
  return o.rev + 1;
end $function$;

CREATE OR REPLACE FUNCTION public.create_application(p_token text, p_name text, p_nid text, p_birth date, p_relation text, p_hospital text, p_admit date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  me public.profiles; c public.cases; rs public.residents; nm text := btrim(coalesce(p_name, '')); v_nid text := upper(btrim(coalesce(p_nid, ''))); v_no text; doc_count int;
begin
  select * into me from public.profiles where id = auth.uid();
  if me.role is distinct from 'family' or me.status <> '啟用' then raise exception '只有一般申請人帳號可以提出入住申請' using errcode = '42501'; end if;
  if coalesce(btrim(p_token), '') = '' then raise exception '申請識別碼遺失，請重新填寫' using errcode = '22023'; end if;
  /* 同一份申請已送出過（重新送出、網路重試）：回傳原本那一筆 */
  select * into c from public.cases where family_id = me.id and apply_token = p_token;
  if found then return jsonb_build_object('status', 'ok', 'case_id', c.id, 'no', c.no, 'repeat', true); end if;
  if nm = '' then raise exception '請填寫預計入住者姓名' using errcode = '22023'; end if;
  if char_length(nm) > 100 then raise exception '預計入住者姓名太長（最多 100 字）' using errcode = '22023'; end if;
  /* 2026/12/12 報告 6：姓名至少 2 個字，要有中文或英文字 */
  if not public.name_ok(nm) then raise exception '預計入住者姓名至少 2 個字，要有中文或英文字' using errcode = '22023'; end if;
  if v_nid !~ '^[A-Z][12A-D89]\d{8}$' then raise exception '身分證字號格式不正確，請確認（英文字母大寫＋9 位數字）' using errcode = '22023'; end if;
  if p_birth is null or p_birth > current_date then raise exception '請填寫預計入住者出生日期' using errcode = '22023'; end if;
  if p_admit is null then raise exception '請填寫預計入住日期' using errcode = '22023'; end if;
  /* 2026/12/07：原型申請表日期欄 min=今天；以台灣日期判斷 */
  if p_admit < public.today_tw() then raise exception '預計入住日期不能早於今天' using errcode = '22023'; end if;
  /* 2026/12/12 報告 3：可收年齡 18～120 歲（以台灣今天計算足歲；不設 65 歲下限，未滿 50 歲由行政確認頁提醒） */
  if p_birth > public.today_tw() - interval '18 years' then raise exception '預計入住者未滿 18 歲，請確認出生日期' using errcode = '22023'; end if;
  if p_birth <= public.today_tw() - interval '121 years' then raise exception '預計入住者超過 120 歲，請確認出生日期' using errcode = '22023'; end if;
  /* 2026/12/12 報告 4：預計入住日至少 7 天後、最遠 6 個月內（行政之後可依實際安排調整） */
  if p_admit < public.today_tw() + 7 then raise exception '預計入住日期最早是 7 天後（%）', to_char(public.today_tw() + 7, 'YYYY/MM/DD') using errcode = '22023'; end if;
  if p_admit > public.today_tw() + interval '6 months' then raise exception '預計入住日期最遠是 6 個月內（%）', to_char(public.today_tw() + interval '6 months', 'YYYY/MM/DD') using errcode = '22023'; end if;
  if char_length(btrim(coalesce(p_hospital, ''))) > 100 then raise exception '醫院名稱太長（最多 100 字）' using errcode = '22023'; end if;
  if p_relation is null or p_relation not in ('本人','兒子','女兒','配偶','媳婦','女婿','孫子女','其他親屬','監護人或法定代理人') then
    raise exception '請選擇與預計入住者的關係' using errcode = '22023'; end if;

  /* 住民：同一身分證字號已有資料時，姓名與生日都要相同才沿用；不同就擋下並留下待行政確認的紀錄 */
  select * into rs from public.residents where nid = v_nid for update;
  if found and (rs.name <> nm or rs.birth is distinct from p_birth) then
    insert into public.resident_conflicts (resident_id, family_id, apply_token, submitted_name, submitted_birth)
      values (rs.id, me.id, p_token, nm, p_birth) on conflict (family_id, apply_token) do nothing;
    perform public.log_action(null, me.name || ' 送出入住申請，但身分證字號已有不同的住民資料，申請未建立（待行政確認）', false);
    return jsonb_build_object('status', 'resident_conflict');
  end if;
  if not found then
    insert into public.residents (nid, name, birth) values (v_nid, nm, p_birth) returning * into rs;
  end if;

  /* 同一位住民已有進行中（未結案）的申請：不建立第二筆（2026/12/01 使用者決定）。
   * 自己申請過的：告訴他申請編號，請到「我的申請」查看；別人申請的：不透露對方的申請編號與身分，請聯絡本中心。 */
  select * into c from public.cases where resident_id = rs.id and closed_at is null order by created_at limit 1;
  if found then
    if c.family_id = me.id then
      raise exception '您已經為這位住民提出入住申請（申請編號 %），請到「我的申請」查看進度，不需要重新申請', c.no using errcode = 'P0001';
    end if;
    raise exception '這位住民已有其他人提出、尚在處理中的入住申請，不能重複申請。如有疑問請聯絡本中心' using errcode = 'P0001';
  end if;

  v_no := 'C-' || lpad(nextval('public.case_no_seq')::text, 4, '0');
  insert into public.cases (no, family_id, relation, resident_id, flow_mode, hospital, planned_admit, link_status, apply_token)
    values (v_no, me.id, p_relation, rs.id, (select flow_mode from public.org_settings where id = 1), btrim(coalesce(p_hospital, '')), p_admit, '待確認', p_token)
    returning * into c;

  /* 內建文件清單（每案都有的項目，不含「需要時才加入」的代理權證明）＋核對項目，建立當時的快照 */
  insert into public.documents (case_id, key, catalog_key, cat, name, fam_name, stage, need, cond, valid_days, medical, inst, nurse_decides, sort)
    select c.id, k.key, k.key, k.cat, k.name, k.fam_name, k.stage, k.need, k.cond, k.valid_days, k.medical, k.inst, k.nurse_decides, k.sort
    from public.doc_catalog k where not k.on_demand;
  get diagnostics doc_count = row_count;
  insert into public.document_parts (document_id, k, name, need, sort)
    select d.id, p.k, p.name, p.need, p.sort from public.documents d join public.doc_catalog_parts p on p.catalog_key = d.catalog_key where d.case_id = c.id;

  /* 申請確認 Email：測試環境尚未介接郵件服務，只建立通知工作並記錄「未寄出」 */
  insert into public.mail_jobs (id, kind, case_id, to_email, status) values ('apply_' || c.id, '申請確認', c.id, coalesce(nullif(me.notify_email, ''), me.email), '待寄送');
  insert into public.mail_attempts (job_id, result) values ('apply_' || c.id, '未寄出：測試環境尚未介接郵件服務');

  perform public.log_action(c.id, me.name || ' 提出 ' || nm || ' 的入住申請');
  perform public.log_action(c.id, '建立入住文件清單（' || doc_count || ' 份）');
  return jsonb_build_object('status', 'ok', 'case_id', c.id, 'no', c.no, 'repeat', false);
end $function$;

CREATE OR REPLACE FUNCTION public.save_visit(p_case uuid, p_needed text, p_status text, p_date date, p_time time without time zone, p_note text, p_dep_app text, p_dep_status text, p_dep_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.staff_case_for_update(p_case); old public.case_visits;
begin
  if c.closed_at is not null or c.archived_at is not null then raise exception '案件已結案' using errcode = 'P0001'; end if;
  if p_status = '已預約' and p_date is null then raise exception '已預約時請填寫預定日期' using errcode = '22023'; end if;
  if p_dep_app = '不適用' and p_dep_status in ('待繳納','已登錄繳納紀錄') then raise exception '保證金不適用時，狀態請選「不適用」或「未確認」' using errcode = '22023'; end if;
  select * into old from public.case_visits where case_id = c.id;
  -- 2026/12/12：不需要參訪時，狀態只能是未安排或已取消
  if p_needed = '不需要' and p_status in ('已預約','已完成') then raise exception '選「不需要參訪」時，參訪狀態請選「未安排」或「已取消」' using errcode = '22023'; end if;
  -- 2026/12/12：新設定或改日期的已預約，日期不能早於今天
  if p_status = '已預約' and p_date < public.today_tw() and (old.status is distinct from '已預約' or old.visit_date is distinct from p_date) then
    raise exception '預約的參訪日期不能早於今天' using errcode = '22023'; end if;
  insert into public.case_visits (case_id, needed, status, visit_date, visit_time, done_at, note, updated_by, updated_at)
    values (c.id, p_needed, p_status, p_date, p_time,
      case when p_status = '已完成' then case when old.status = '已完成' then old.done_at else now() end end, nullif(btrim(coalesce(p_note, '')), ''), auth.uid(), now())
    on conflict (case_id) do update set needed = excluded.needed, status = excluded.status, visit_date = excluded.visit_date, visit_time = excluded.visit_time,
      done_at = excluded.done_at, note = excluded.note, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  insert into public.case_deposits (case_id, applicable, status, note, updated_by, updated_at)
    values (c.id, p_dep_app, p_dep_status, nullif(btrim(coalesce(p_dep_note, '')), ''), auth.uid(), now())
    on conflict (case_id) do update set applicable = excluded.applicable, status = excluded.status, note = excluded.note, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  perform public.log_action(c.id, '更新參訪（' || p_needed || '，' || p_status || coalesce('，' || to_char(p_date, 'YYYY/MM/DD') || ' ' || coalesce(to_char(p_time, 'HH24:MI'), ''), '')
    || '）與保證金（' || p_dep_app || '，' || p_dep_status || '）', false);
end $function$;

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

CREATE OR REPLACE FUNCTION public.save_habit_section(p_case uuid, p_sec text, p_vals jsonb, p_expect timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); keys text[] := public.habit_sec_keys(p_sec); bad text; rev int; cur timestamptz;
  title text := case p_sec when 'A' then '基本稱呼與溝通' when 'B' then '健康與近期狀況（家屬補充）' when 'C' then '日常活動協助' when 'D' then '生活作息' when 'E' then '個人喜好與禁忌'
    when 'F' then '情緒與安撫方式' when 'G' then '聯絡資訊' end;   -- 分區名稱與 migrations/…000038 相同
begin
  if c.closed_at is not null or public.consent_state(c.id) <> '有效' then raise exception '案件已結案或授權已撤回' using errcode = 'P0001'; end if;
  if keys is null then raise exception '習慣卡分區不正確' using errcode = '22023'; end if;
  select k into bad from jsonb_object_keys(p_vals) k where k <> all(keys) limit 1;
  if bad is not null then raise exception '習慣卡欄位不正確：%', bad using errcode = '22023'; end if;
  /* 2026/12/07：別的裝置或分頁在這段時間已經存過這一區 → 擋下，不蓋掉對方的內容（案件已由 family_case_for_update 鎖定，不會同時判斷） */
  if p_expect is not null then
    select s.updated_at into cur from public.habit_card_sections s where s.case_id = c.id and s.sec = p_sec;
    if coalesce(cur, '-infinity'::timestamptz) <> p_expect then
      raise exception '這一區已在其他裝置或分頁儲存過，請重新整理頁面，確認最新內容後再修改' using errcode = 'P0001'; end if;
  end if;
  insert into public.habit_cards (case_id, draft, draft_rev, draft_updated_at, draft_updated_by) values (c.id, p_vals, 1, now(), auth.uid())
  on conflict (case_id) do update set draft = public.habit_cards.draft || excluded.draft, draft_rev = public.habit_cards.draft_rev + 1, draft_updated_at = now(), draft_updated_by = auth.uid()
  returning draft_rev into rev;
  insert into public.habit_card_sections (case_id, sec, updated_at, updated_by) values (c.id, p_sec, now(), auth.uid())
  on conflict (case_id, sec) do update set updated_at = now(), updated_by = auth.uid();
  perform public.log_action(c.id, '申請人更新生活與照護習慣卡：' || p_sec || '. ' || title || '（第 ' || rev || ' 次修改）');
  return rev;
end $function$;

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

CREATE OR REPLACE FUNCTION public.habit_gate(p_case uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce((
    select h.state = '審核完成'
      and h.rev = (select max(rev) from public.habit_submissions where case_id = p_case)
      and coalesce(h.med_snapshot->>'allergy', '') = public.confirmed_field(p_case, 'allergy')
      and coalesce(h.med_snapshot->>'tube', '') = public.confirmed_field(p_case, 'tube')
      and coalesce(h.med_snapshot->>'swallow', '') = public.confirmed_field(p_case, 'swallow')
    from public.habit_reviews h where h.case_id = p_case and h.state <> '護理已閱' order by h.reviewed_at desc, h.id desc limit 1), false)
$function$;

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

CREATE OR REPLACE FUNCTION public.ask_nurse_need(p_doc uuid, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; n text := btrim(coalesce(p_note, ''));
begin
  if public.auth_role() is distinct from 'staff' then raise exception '只有行政可以對照護紀錄提出重新判斷請求' using errcode = '42501'; end if;
  select * into d from public.documents where id = p_doc for update;
  if not found or not d.nurse_decides or d.need <> '條件式必備' then raise exception '文件要求已改變，請重新整理' using errcode = 'P0001'; end if;
  select * into c from public.cases where id = d.case_id;
  if c.closed_at is not null or c.archived_at is not null or public.consent_state(c.id) <> '有效' then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if c.nurse_id is null then raise exception '案件尚未指派負責護理師' using errcode = 'P0001'; end if;
  if n = '' then raise exception '請填寫原因' using errcode = '22023'; end if;
  if exists (select 1 from public.document_need_asks where document_id = d.id and done_at is null) then raise exception '已經請護理重新判斷，尚未回覆' using errcode = 'P0001'; end if;
  insert into public.document_need_asks (document_id, asked_by, note) values (d.id, auth.uid(), n);
  perform public.log_action(c.id, '行政請護理重新判斷「' || d.name || '」：' || n, false);
end $function$;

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
end $function$;

CREATE OR REPLACE FUNCTION public.set_document_need(p_doc uuid, p_met boolean, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; n text := btrim(coalesce(p_note, '')); before text; after text; active boolean;
begin
  if public.auth_role() is distinct from 'staff' then raise exception '只有行政可以判斷文件是否需要' using errcode = '42501'; end if;
  select * into d from public.documents where id = p_doc for update;
  if not found then raise exception '找不到這份文件' using errcode = 'P0002'; end if;
  select * into c from public.cases where id = d.case_id for update;
  if c.closed_at is not null or c.archived_at is not null or c.link_status <> '已確認' or public.consent_state(c.id) <> '有效' then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if d.nurse_decides then raise exception '管路、傷口、吞嚥資料是否需要，由負責護理師判斷' using errcode = '42501'; end if;
  if d.need <> '條件式必備' or d.not_applicable then raise exception '這份文件不是「視情況繳交」的文件' using errcode = 'P0001'; end if;
  if n = '' then raise exception '請填寫原因' using errcode = '22023'; end if;
  before := public.staff_need_text(d.cond_met); after := public.staff_need_text(p_met);
  if before = after then raise exception '判斷沒有變更' using errcode = 'P0001'; end if;
  update public.documents set cond_met = p_met where id = d.id;
  insert into public.document_need_changes (document_id, from_text, to_text, by, role, note) values (d.id, before, after, auth.uid(), 'staff', n);
  perform public.log_action(c.id, d.name || '：' || before || ' → ' || after || '（' || n || '）');
  /* 需要、還沒上傳、而且目前階段就要繳交：通知家屬準備 */
  active := d.stage = '評估前' or c.flow_mode = '先簽後審' or c.signed_at is not null;
  if p_met is true and active and not exists (select 1 from public.document_versions where document_id = d.id) then
    perform public.notify_family(c.id, '機構請您準備「' || coalesce(nullif(d.fam_name, ''), d.name) || '」：' || n);
  end if;
end $function$;

CREATE OR REPLACE FUNCTION public.doc_due_date(d documents, c cases)
 RETURNS date
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(
    (select q.due from public.document_requests q where q.document_id = d.id order by q.created_at desc limit 1),
    (select r.due from public.document_reminders r where r.document_id = d.id order by r.at desc, r.id desc limit 1),
    case when d.stage = '入住前' then coalesce(c.pre_due, (c.signed_at at time zone 'Asia/Taipei')::date + public.req_days())
         else coalesce(c.doc_due, (c.confirmed_at at time zone 'Asia/Taipei')::date + public.req_days()) end)
$function$;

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
end $function$;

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
end $function$;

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
end $function$;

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
end $function$;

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
end $function$;

CREATE OR REPLACE FUNCTION public.archive_case_as(p_case uuid, p_by uuid, p_removed text[], p_failed integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases; nd int; no int; st text := case when coalesce(p_failed, 0) > 0 then '處理未完成' else '保存處理完成' end;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception '只有後端程式可以執行' using errcode = '42501'; end if;
  if not exists (select 1 from public.profiles where id = p_by and role = 'admin' and status = '啟用') then raise exception '只有系統管理員可以封存' using errcode = '42501'; end if;
  select * into c from public.cases where id = p_case for update;
  if c.archived_at is not null then raise exception '案件已封存' using errcode = 'P0001'; end if;
  update public.document_versions v set file_removed = true from public.documents d
    where d.id = v.document_id and d.case_id = c.id and v.storage_path = any(coalesce(p_removed, '{}'));
  delete from public.review_drafts r using public.documents d where d.id = r.document_id and d.case_id = c.id;
  get diagnostics nd = row_count;
  delete from public.ocr_runs r using public.documents d where d.id = r.document_id and d.case_id = c.id;
  get diagnostics no = row_count;
  update public.cases set archived_at = now(), archive_status = st, updated_at = now() where id = c.id;
  insert into public.audit_logs (case_id, actor, actor_name, role, action, family_visible)
    values (c.id, p_by, coalesce((select name from public.profiles where id = p_by), ''), 'admin',
      '封存案件：工作資料刪除 ' || (nd + no) || ' 筆、上傳檔案刪除 ' || coalesce(array_length(p_removed, 1), 0) || ' 份' || case when p_failed > 0 then '，' || p_failed || ' 份刪除失敗（需管理員處理）' else '' end, false);
  return jsonb_build_object('status', st, 'removed', coalesce(array_length(p_removed, 1), 0), 'work', nd + no);
end $function$;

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
end $function$;

CREATE OR REPLACE FUNCTION public.save_review_draft(p_doc uuid, p_v integer, p_data jsonb, p_expect timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS timestamp with time zone
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; c public.cases; v public.document_versions; t timestamptz; cur timestamptz;
begin
  select x.* into d from public.documents x where x.id = p_doc;
  if not found then raise exception '找不到這份文件' using errcode = 'P0002'; end if;
  c := public.nurse_case_for_update(d.case_id);
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  v := public.doc_cur(d.id);
  if v.v is null or v.v <> p_v then raise exception '文件已有新版本或已被移除，請重新開啟' using errcode = 'P0001'; end if;
  if coalesce(v.nurse_ok, false) then raise exception '這個版本已完成核對' using errcode = 'P0001'; end if;
  if p_expect is not null then
    select r.updated_at into cur from public.review_drafts r where r.document_id = d.id and r.version_v = p_v;
    if coalesce(cur, '-infinity'::timestamptz) <> p_expect then
      raise exception '這份核對草稿已在其他裝置或分頁儲存過，請重新整理頁面載入最新內容（目前畫面上的修改尚未儲存）' using errcode = 'P0001'; end if;
  end if;
  insert into public.review_drafts (document_id, version_v, data, updated_by) values (d.id, p_v, coalesce(p_data, '{}'), auth.uid())
    on conflict (document_id, version_v) do update set data = excluded.data, updated_by = excluded.updated_by, updated_at = now()
    returning updated_at into t;
  return t;
end $function$;

CREATE OR REPLACE FUNCTION public.dx_import(p_case uuid, p_doc uuid, p_v integer, p_parts text[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.nurse_case_for_update(p_case); p text; n int := 0; nid uuid;
begin
  if not public.case_can_process(c) then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.document_versions v join public.documents d on d.id = v.document_id where d.id = p_doc and d.case_id = c.id and v.v = p_v and v.nurse_ok) then
    raise exception '沒有已確認的病摘診斷可以帶入' using errcode = 'P0001'; end if;
  foreach p in array coalesce(p_parts, '{}') loop
    p := btrim(p);
    if p <> '' and not exists (select 1 from public.diagnoses where case_id = c.id and text = p) then
      insert into public.diagnoses (case_id, text, status, source_document, source_version, added_by) values (c.id, p, '待確認', p_doc, p_v, auth.uid()) returning id into nid;
      insert into public.diagnosis_changes (diagnosis_id, to_status, text_after, reason, by) values (nid, '待確認', p, '由病摘帶入', auth.uid());
      n := n + 1;
    end if;
  end loop;
  if n = 0 then raise exception '這些診斷已經帶入過了' using errcode = 'P0001'; end if;
  perform public.log_action(c.id, '由病摘帶入原始診斷 ' || n || ' 筆（待確認）', false);
  return n;
end $function$;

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

CREATE OR REPLACE FUNCTION public.sync_diagnoses(p_doc uuid, p_v integer)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.documents; v public.document_versions; r jsonb; n int := 0; nid uuid;
begin
  select * into d from public.documents where id = p_doc;
  select * into v from public.document_versions where document_id = p_doc and document_versions.v = p_v;
  if v.dx_rows is null or coalesce((v.dx_rows->>'absent')::boolean, false) then return 0; end if;
  update public.diagnoses set superseded_at = now(), updated_at = now() where source_document = d.id and source_version <> p_v and superseded_at is null;
  for r in select * from jsonb_array_elements(coalesce(v.dx_rows->'rows', '[]')) loop
    if r->>'state' = '已確認' and not exists (select 1 from public.diagnoses where source_document = d.id and source_version = p_v and source_row = (r->>'n')::int) then
      insert into public.diagnoses (case_id, text, std, status, source_document, source_version, source_row, confirmed_by, confirmed_at, added_by)
        values (d.case_id, coalesce(nullif(r->>'raw', ''), r->>'text'), r->>'text', '已確認', d.id, p_v, (r->>'n')::int, auth.uid(), now(), auth.uid())
        returning id into nid;
      insert into public.diagnosis_changes (diagnosis_id, to_status, text_after, reason, by) values (nid, '已確認', r->>'text', '由病摘逐筆核對帶入（已確認）', auth.uid());
      n := n + 1;
    end if;
  end loop;
  return n;
end $function$;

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

CREATE OR REPLACE FUNCTION public.claim_mail_job(p_job text, p_by uuid, p_send_key text)
 RETURNS mail_jobs
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare j public.mail_jobs;
begin
  select * into j from public.mail_jobs where id = p_job for update;
  if not found then return null; end if;
  if not (j.status in ('待寄送','寄送失敗') or (j.status = '寄送中' and j.claim_at < now() - interval '2 minutes')) then return null; end if;
  if j.status = '寄送中' then
    insert into public.mail_attempts (job_id, by, to_email, result) values (j.id, p_by, j.to_email, '前一次寄送沒有回寫結果（逾時），結果不明，重新認領');
  end if;
  update public.mail_jobs set status = '寄送中', claim_by = p_by, claim_at = now(), send_key = p_send_key, updated_at = now() where id = j.id returning * into j;
  return j;
end $function$;

CREATE OR REPLACE FUNCTION public.finish_mail_job(p_job text, p_send_key text, p_by uuid, p_ok boolean, p_error text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare j public.mail_jobs;
begin
  select * into j from public.mail_jobs where id = p_job for update;
  if not found or j.send_key is distinct from p_send_key or j.status <> '寄送中' then return false; end if;
  insert into public.mail_attempts (job_id, by, to_email, send_key, result, error)
    values (j.id, p_by, j.to_email, p_send_key, case when p_ok then '模擬已寄送（測試環境未實際寄出）' else '寄送失敗' end, case when p_ok then null else p_error end);
  update public.mail_jobs set status = case when p_ok then '模擬已寄送（測試環境未實際寄出）' else '寄送失敗' end, claim_by = null, claim_at = null, updated_at = now() where id = j.id;
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.release_mail_job(p_job text, p_send_key text, p_by uuid, p_reason text, p_restore text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare j public.mail_jobs;
begin
  select * into j from public.mail_jobs where id = p_job for update;
  if not found or j.send_key is distinct from p_send_key or j.status <> '寄送中' then return false; end if;
  insert into public.mail_attempts (job_id, by, to_email, send_key, result) values (j.id, p_by, j.to_email, p_send_key, '取消寄送：' || p_reason);
  update public.mail_jobs set status = case when p_restore in ('待寄送','寄送失敗') then p_restore else '寄送失敗' end, claim_by = null, claim_at = null, updated_at = now() where id = j.id;
  return true;
end $function$;

CREATE OR REPLACE FUNCTION public.resend_apply_mail(p_case uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); last_at timestamptz; me public.profiles;
begin
  select * into me from public.profiles where id = auth.uid();
  select max(at) into last_at from public.mail_attempts where job_id = 'apply_' || c.id;
  if last_at is not null and now() - last_at < interval '1 minute' then raise exception '剛才已重新寄送，請一分鐘後再試' using errcode = 'P0001'; end if;
  update public.mail_jobs set to_email = coalesce(nullif(me.notify_email, ''), me.email), updated_at = now() where id = 'apply_' || c.id;
  if not found then raise exception '找不到申請確認通知工作' using errcode = 'P0002'; end if;
  insert into public.mail_attempts (job_id, result) values ('apply_' || c.id, '未寄出：測試環境尚未介接郵件服務');
  perform public.log_action(c.id, '申請確認通知：重新寄送（測試環境未實際寄出）');
end $function$;

CREATE OR REPLACE FUNCTION public.req_mails_json(p_case uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', j.id, 'request_id', j.request_id, 'status', j.status, 'to_email', j.to_email, 'created_at', j.created_at,
      'claim_at', j.claim_at, 'claim_by', j.claim_by,
      'attempts', (select count(*) from public.mail_attempts x where x.job_id = j.id),
      'last_error', (select x.error from public.mail_attempts x where x.job_id = j.id order by x.at desc, x.id desc limit 1)) order by j.created_at), '[]')
  from public.mail_jobs j join public.document_requests q on q.id = j.request_id join public.documents d on d.id = q.document_id
  where d.case_id = p_case
$function$;

CREATE OR REPLACE FUNCTION public.admin_mail_issues()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.admin_guard();
  return (select coalesce(jsonb_agg(x order by x->>'at' desc), '[]') from (
    select jsonb_build_object('kind', '通知工作', 'job_id', j.id, 'status', case when j.status = '寄送中' then '寄送中（逾時）' when j.status = '待寄送' then '待寄送（超過 10 分鐘）' else j.status end,
        'case_id', c.id, 'no', c.no, 'name', rs.name, 'doc', d.name, 'reason', q.reason, 'to_email', j.to_email, 'at', j.updated_at,
        'attempts', (select count(*) from public.mail_attempts a where a.job_id = j.id),
        'last_error', (select a.error from public.mail_attempts a where a.job_id = j.id order by a.at desc, a.id desc limit 1),
        'event', public.req_event(q.id)) as x
      from public.mail_jobs j join public.document_requests q on q.id = j.request_id join public.documents d on d.id = q.document_id
      join public.cases c on c.id = d.case_id join public.residents rs on rs.id = c.resident_id
      where j.status = '寄送失敗' or (j.status = '寄送中' and j.claim_at < now() - interval '2 minutes') or (j.status = '待寄送' and j.created_at < now() - interval '10 minutes')
    union all
    select jsonb_build_object('kind', '待建立', 'job_id', null, 'status', '待建立／建立失敗', 'case_id', c.id, 'no', c.no, 'name', rs.name, 'doc', d.name, 'reason', q.reason,
        'to_email', null, 'at', q.created_at, 'attempts', 0, 'last_error', null, 'event', 'open')
      from public.document_requests q join public.documents d on d.id = q.document_id join public.cases c on c.id = d.case_id join public.residents rs on rs.id = c.resident_id
      where q.closed_at is null and q.superseded_by is null and q.created_at < now() - interval '10 minutes'
        and not exists (select 1 from public.mail_jobs j where j.request_id = q.id) and public.req_event(q.id) = 'open'
  ) t);
end $function$;

CREATE OR REPLACE FUNCTION public.version_json(v document_versions, show_all boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select case when show_all then
      to_jsonb(v) || jsonb_build_object('facts', (select jsonb_object_agg(f.field, f.value) from public.medical_facts f where f.document_id = v.document_id and f.version_v = v.v))
    else jsonb_build_object('v', v.v, 'uploaded_by', v.uploaded_by, 'uploaded_at', v.uploaded_at, 'phase', v.phase, 'provider', v.provider,
      'id_checked_by', v.id_checked_by, 'id_checked_at', v.id_checked_at,
      'date_prelim', v.date_prelim, 'user_date', v.user_date, 'date_confirmed', v.date_confirmed, 'date_by', v.date_by, 'date_at', v.date_at,
      'admin_ok', v.admin_ok, 'nurse_ok', v.nurse_ok, 'nurse_by', v.nurse_by, 'nurse_at', v.nurse_at,
      'supp_src', case when v.supp_src is null then null else '' end, 'from_document_id', v.from_document_id, 'from_version', v.from_version, 'file_removed', v.file_removed)
  end
$function$;

CREATE OR REPLACE FUNCTION public.get_case_models(p_case uuid DEFAULT NULL::uuid, p_include_closed boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  r text := coalesce(public.auth_role(), case when auth.role() = 'service_role' then 'staff' end);
  out jsonb;
begin
  if r is null or r = 'care' then raise exception '沒有權限' using errcode = '42501'; end if;
  select coalesce(jsonb_agg(m order by m->'case'->>'created_at', m->'case'->>'id'), '[]'::jsonb) into out from (
    select jsonb_build_object(
      'full', v.is_full,
      'case', to_jsonb(c),
      'resident', to_jsonb(rs),
      'assignments', (select coalesce(jsonb_agg(to_jsonb(a) order by a.at nulls first, a.id), '[]') from public.case_assignments a where a.case_id = c.id),
      'consents', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(k) order by k.ver), '[]') from public.consents k where k.case_id = c.id) else '[]' end,
      'documents', case when v.is_full then (select coalesce(jsonb_agg(
          to_jsonb(d) || jsonb_build_object(
            'visible', dv.vis,
            'parts', (select coalesce(jsonb_agg(to_jsonb(p) order by p.sort), '[]') from public.document_parts p where p.document_id = d.id),
            'versions', (select coalesce(jsonb_agg(public.version_json(x, dv.vis) order by x.v), '[]') from public.document_versions x where x.document_id = d.id),
            'returns', (select coalesce(jsonb_agg(to_jsonb(t) order by t.at, t.id), '[]') from public.document_returns t where t.document_id = d.id),
            'requests', (select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at), '[]') from public.document_requests q where q.document_id = d.id),
            'need_changes', (select coalesce(jsonb_agg(to_jsonb(n) order by n.at, n.id), '[]') from public.document_need_changes n where n.document_id = d.id),
            'need_asks', (select coalesce(jsonb_agg(to_jsonb(n) order by n.asked_at, n.id), '[]') from public.document_need_asks n where n.document_id = d.id),
            'reminders', (select coalesce(jsonb_agg(to_jsonb(n) order by n.at, n.id), '[]') from public.document_reminders n where n.document_id = d.id)
          ) order by d.sort), '[]') from public.documents d cross join lateral (select case when r = 'nurse' then d.cat in ('B','C','D') else true end as vis) dv where d.case_id = c.id) else '[]' end,
      'visit', case when r = 'staff' or public.is_family_of(c.id) then (select to_jsonb(x) from public.case_visits x where x.case_id = c.id) end,
      'deposit', case when r = 'staff' then (select to_jsonb(x) from public.case_deposits x where x.case_id = c.id) end,
      'contacts', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(t) order by t.sort), '[]') from public.contacts t where t.case_id = c.id) else '[]' end,
      'habit_draft', case when public.is_family_of(c.id) then (select to_jsonb(h) from public.habit_cards h where h.case_id = c.id) end,
      'habit_sections', case when public.is_family_of(c.id) then (select coalesce(jsonb_agg(to_jsonb(s)), '[]') from public.habit_card_sections s where s.case_id = c.id) else '[]' end,
      'apply_mail', case when v.is_full then (select jsonb_build_object('status', j.status, 'to_email', j.to_email, 'created_at', j.created_at,
          'attempts', (select count(*) from public.mail_attempts x where x.job_id = j.id)) from public.mail_jobs j where j.id = 'apply_' || c.id) end,
      'req_mails', case when v.is_full then public.req_mails_json(c.id) else '[]' end,
      'habit_submissions', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(s) order by s.rev), '[]') from public.habit_submissions s where s.case_id = c.id) else '[]' end,
      'habit_reviews', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(h) order by h.reviewed_at, h.id), '[]') from public.habit_reviews h where h.case_id = c.id) else '[]' end,
      'assessments', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(a) || jsonb_build_object('items', (select coalesce(jsonb_agg(i.document_id), '[]') from public.assessment_items i where i.assessment_id = a.id)) order by a.at, a.id), '[]') from public.assessments a where a.case_id = c.id) else '[]' end,
      'cards', case when v.is_full then (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'v', k.v, 'status', k.status, 'basis', k.basis, 'opened_by', k.opened_by, 'opened_at', k.opened_at,
          'end_at', k.end_at, 'end_note', k.end_note, 'call', k.content->>'call',
          'caregivers', (select coalesce(jsonb_agg(g.caregiver_id), '[]') from public.care_card_caregivers g where g.card_id = k.id)) order by k.v), '[]')
        from public.care_cards k where k.case_id = c.id) else '[]' end,
      -- 診斷清單：行政與家屬只需要狀態與文字（計算摘要卡依據是否變更）；承辦護理另外拿到 ICD 與確認者
      'diagnoses', case when v.is_full then (select coalesce(jsonb_agg(jsonb_build_object('id', g.id, 'status', g.status, 'text', g.text, 'std', g.std,
          'source_document', g.source_document, 'source_version', g.source_version, 'source_row', g.source_row, 'superseded_at', g.superseded_at,
          'icd_code', case when r = 'nurse' then g.icd_code end, 'icd_name', case when r = 'nurse' then g.icd_name end,
          'confirmed_by', g.confirmed_by, 'confirmed_at', g.confirmed_at, 'reason', g.reason) order by g.added_at, coalesce(g.source_row, 0), g.id), '[]')
        from public.diagnoses g where g.case_id = c.id) else '[]' end
    ) as m
    from public.cases c
    join public.residents rs on rs.id = c.resident_id
    cross join lateral (select (r = 'staff' or public.is_family_of(c.id) or public.is_case_nurse(c.id)) as is_full) v
    where (p_case is null or c.id = p_case)
      and (p_case is not null or p_include_closed or (c.closed_at is null and c.archived_at is null))
      and (public.can_read_case(c.id) or r = 'admin' or auth.role() = 'service_role')
    offset 0   -- 不讓子查詢被展開：否則排序鍵 m->'case'->>… 會讓整個 m 重算（效能-1）
  ) q;
  return out;
end $function$;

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
    select c.id from public.cases c join public.profiles p on p.id = c.family_id where public.is_test_email(p.email);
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
end $function$;

CREATE OR REPLACE FUNCTION public.audit_logs_immutable()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'DELETE' and coalesce(current_setting('app.purge_tests', true), '') = 'on' and (
       exists (select 1 from public.cases c join public.profiles p on p.id = c.family_id where c.id = old.case_id and public.is_test_email(p.email))
       or (old.case_id is null and exists (select 1 from public.profiles p where p.id = old.actor and public.is_test_email(p.email)))
       or (public.is_test_env() and exists (select 1 from public.cases c where c.id = old.case_id and c.no in ('T-A','T-B','T-C','T-D')))) then
    return old;
  end if;
  raise exception '操作紀錄只能新增，不能修改或刪除';
end $function$;
-- complete_review 在 1-0 先刪掉再重建（參數不同），權限要重新給（與合併前相同：只給登入使用者與後端）
revoke execute on function public.complete_review(uuid, integer, jsonb, jsonb, text, jsonb, jsonb) from public, anon;
grant execute on function public.complete_review(uuid, integer, jsonb, jsonb, text, jsonb, jsonb) to authenticated, service_role;

-- 6. 操作紀錄：刪掉合併後才有的診斷修改紀錄（已轉回 diagnosis_changes）與轉入時、種子資料、測試補建的「主責護理師分配紀錄…」（已轉回 case_assignments；assign_nurse 自己寫的分配文字紀錄保留，合併前也有），讀取規則還原
alter table public.audit_logs disable trigger audit_logs_no_update;
delete from public.audit_logs where detail->>'type' = '診斷' or (detail->>'type' = '分配' and action like '主責護理師分配紀錄%');
alter table public.audit_logs enable trigger audit_logs_no_update;
drop policy audit_logs_read on public.audit_logs;
create policy audit_logs_read on public.audit_logs for select using (((auth_role() = ANY (ARRAY['staff'::text, 'admin'::text])) OR is_case_nurse(case_id) OR (family_visible AND is_family_of(case_id))));

-- 7. 刪掉合併新增的表、欄位、函式；欄位權限改回整張表
drop table public.document_events;
alter table public.org_settings drop column is_test, drop column partners;
alter table public.doc_catalog drop column parts;
alter table public.documents drop column parts;
alter table public.cases drop column contacts, drop column visit, drop column deposit,
  drop column habit_draft, drop column habit_rev, drop column habit_updated_at, drop column habit_updated_by, drop column habit_sections;
alter table public.document_versions drop column draft;
alter table public.assessments drop column items;
alter table public.habit_cards drop column sections;
alter table public.habit_submissions drop column reviews;
alter table public.mail_jobs drop column attempts;
alter table public.audit_logs drop column detail;
grant select on public.cases, public.document_versions, public.mail_jobs to authenticated;
drop function public.dx_history(uuid[]), public.get_review_draft(uuid, int), public.active_hospitals(), public.catalog_parts(),
  public.log_detail(uuid, text, boolean, jsonb), public.dx_log(uuid, text, text, text, text, text), public.doc_last_return_v(uuid);
drop function public.parts_ok(jsonb), public.contacts_ok(jsonb), public.visit_ok(jsonb), public.deposit_ok(jsonb), public.partners_ok(jsonb),
  public.habit_reviews_ok(jsonb), public.habit_sections_ok(jsonb), public.jsonb_text_len_ok(jsonb, text, int);
drop schema archive;
