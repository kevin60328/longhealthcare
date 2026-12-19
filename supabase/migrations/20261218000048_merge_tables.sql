-- =====================================================================================
-- 000048 資料表合併（2026/12/18 客戶反映資料表太多；使用者選「方案 B」）
--
-- 目的：41 張表 → 24 張。功能、畫面、權限不變；資料庫函式名稱、參數與 get_case_models 回傳格式都不變。
-- 做法：
--   1. 一對一或固定小清單的表，改成主表的欄位（JSONB 或一般欄位），原本的 CHECK 改寫成主表上的 CHECK：
--      system_env → org_settings.is_test；partner_hospitals → org_settings.partners；
--      doc_catalog_parts → doc_catalog.parts；document_parts → documents.parts；
--      case_visits／case_deposits／contacts → cases.visit／deposit／contacts；
--      review_drafts → document_versions.draft；assessment_items → assessments.items；
--      habit_card_sections → habit_cards.sections；habit_reviews → habit_submissions.reviews；mail_attempts → mail_jobs.attempts
--   2. 文件的四種歷程（需求判斷、請護理重新判斷、提醒、退回）合成一張 document_events（kind 區分）。
--   3. 主責護理分配歷程與診斷修改歷程寫進 audit_logs（新增 detail 欄位）。
--      分配：寫入一筆 detail.type＝'分配' 的操作紀錄，由觸發器同步 cases.nurse_id（取代原 case_assignment_sync）。
--      診斷：detail.type＝'診斷'，只有承辦護理師讀得到（與原 diagnosis_changes 規則相同）。
--   4. 舊的 18 張表不刪，移到 archive schema（API 與網站看不到），驗收後再刪；要退回時移回即可（見 docs/DATABASE.md 第 15 節）。
--
-- 權限：原本只有特定角色讀得到的內容，併進主表後用「欄位權限」擋住直接讀取，只能經由原本的 security definer 函式取得：
--   cases.contacts／visit／deposit、document_versions.draft、mail_jobs.attempts。
--
-- 代價（使用者 2026/12/18 已知悉）：JSONB 內的使用者 id 沒有外鍵保證，改由寫入函式檢查。
-- =====================================================================================

-- 0. 封存區：只有資料庫擁有者能用，API（anon／authenticated）看不到
create schema if not exists archive;
revoke all on schema archive from public, anon, authenticated;

-- 1. JSONB 欄位格式檢查用的函式（immutable，給 CHECK 使用）
create or replace function public.parts_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 核對項目清單：[{k, name, need, sort}]，need 與原 doc_catalog_parts／document_parts 的 CHECK 相同
  select coalesce((jsonb_typeof(p) = 'array' and not exists (select 1 from jsonb_array_elements(p) x
    where jsonb_typeof(x) <> 'object' or coalesce(x->>'k', '') = '' or coalesce(x->>'name', '') = ''
      or coalesce(x->>'need', '') not in ('必備','條件式必備','選填','不適用') or jsonb_typeof(x->'sort') is distinct from 'number')), false)
$$;
create or replace function public.contacts_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 緊急聯絡人：最多 2 位；姓名、電話規則與原 contacts 的 CHECK 相同（name_ok、phone_ok、長度）
  select coalesce((jsonb_typeof(p) = 'array' and jsonb_array_length(p) <= 2 and not exists (select 1 from jsonb_array_elements(p) x
    where jsonb_typeof(x) <> 'object' or coalesce(x->>'name', '') = '' or coalesce(x->>'phone', '') = '' or not public.name_ok(x->>'name') or char_length(x->>'name') > 100
      or not public.phone_ok(x->>'phone') or char_length(x->>'phone') > 30 or char_length(coalesce(x->>'rel', '')) > 30)), false)
$$;
create or replace function public.visit_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 參訪：與原 case_visits 的 CHECK 相同
  select p is null or coalesce((jsonb_typeof(p) = 'object'
    and p->>'needed' in ('未確認','需要','不需要') and p->>'status' in ('未安排','已預約','已完成','已取消')
    and not (p->>'needed' = '不需要' and p->>'status' in ('已預約','已完成'))
    and (p->>'status' <> '已預約' or p->>'visit_date' is not null)
    and ((p->>'status' = '已完成') = (p->>'done_at' is not null))
    and char_length(coalesce(p->>'note', '')) <= 2000 and p->>'updated_by' is not null), false)
$$;
create or replace function public.deposit_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 保證金：與原 case_deposits 的 CHECK 相同
  select p is null or coalesce((jsonb_typeof(p) = 'object'
    and p->>'applicable' in ('未確認','適用','不適用') and p->>'status' in ('未確認','待繳納','已登錄繳納紀錄','不適用')
    and not (p->>'applicable' = '不適用' and p->>'status' in ('待繳納','已登錄繳納紀錄'))
    and char_length(coalesce(p->>'note', '')) <= 2000 and p->>'updated_by' is not null), false)
$$;
create or replace function public.partners_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 合作醫院：[{name, sort, active}]，名稱 1～100 字、不重複（原 partner_hospitals 的 UNIQUE 與長度）
  select coalesce((jsonb_typeof(p) = 'array'
    and not exists (select 1 from jsonb_array_elements(p) x where coalesce(btrim(x->>'name'), '') = '' or char_length(x->>'name') > 100
      or jsonb_typeof(x->'active') is distinct from 'boolean')
    and (select count(*) = count(distinct x->>'name') from jsonb_array_elements(p) x)), false)
$$;
create or replace function public.habit_reviews_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 習慣卡審核紀錄：狀態與原 habit_reviews 的 CHECK 相同，備註最多 2000 字
  select coalesce((jsonb_typeof(p) = 'array' and not exists (select 1 from jsonb_array_elements(p) x
    where coalesce(x->>'state', '') not in ('待審核','有疑義／待確認','審核完成','資料已變更，需重新確認','護理已閱')
      or x->>'reviewed_by' is null or x->>'reviewed_at' is null or char_length(coalesce(x->>'note', '')) > 2000)), false)
$$;
create or replace function public.habit_sections_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 習慣卡各區最後修改：{A: {updated_at, updated_by}, …}，分區只能是 A～G
  select coalesce((jsonb_typeof(p) = 'object' and not exists (select 1 from jsonb_each(p) e
    where e.key not in ('A','B','C','D','E','F','G') or e.value->>'updated_at' is null or e.value->>'updated_by' is null)), false)
$$;

-- 2. 主表新增欄位
alter table public.org_settings add column is_test boolean not null default false,
  add column partners jsonb not null default '[]' constraint org_settings_partners_fmt check (public.partners_ok(partners));
alter table public.doc_catalog add column parts jsonb not null default '[]' constraint doc_catalog_parts_fmt check (public.parts_ok(parts));
alter table public.documents add column parts jsonb not null default '[]' constraint documents_parts_fmt check (public.parts_ok(parts));
alter table public.cases add column contacts jsonb not null default '[]' constraint cases_contacts_fmt check (public.contacts_ok(contacts)),
  add column visit jsonb constraint cases_visit_fmt check (public.visit_ok(visit)),
  add column deposit jsonb constraint cases_deposit_fmt check (public.deposit_ok(deposit));
alter table public.document_versions add column draft jsonb
  constraint document_versions_draft_fmt check (draft is null or (jsonb_typeof(draft->'data') = 'object' and draft->>'updated_by' is not null
    and draft->>'updated_at' is not null and char_length((draft->'data')::text) <= 300000));
alter table public.assessments add column items jsonb not null default '[]' constraint assessments_items_fmt check (jsonb_typeof(items) = 'array');
alter table public.habit_cards add column sections jsonb not null default '{}' constraint habit_cards_sections_fmt check (public.habit_sections_ok(sections));
alter table public.habit_submissions add column reviews jsonb not null default '[]' constraint habit_submissions_reviews_fmt check (public.habit_reviews_ok(reviews));
alter table public.mail_jobs add column attempts jsonb not null default '[]' constraint mail_jobs_attempts_fmt check (jsonb_typeof(attempts) = 'array');
alter table public.audit_logs add column detail jsonb constraint audit_logs_detail_fmt check (detail is null or (jsonb_typeof(detail) = 'object'
  and (detail->>'type' <> '分配' or (detail->>'nurse_id' is not null and (detail->>'from_nurse_id' is null or coalesce(btrim(detail->>'reason'), '') <> '')
    and char_length(coalesce(detail->>'reason', '')) <= 2000))
  and (detail->>'type' <> '診斷' or (detail->>'diagnosis_id' is not null and detail->>'to_status' is not null and char_length(coalesce(detail->>'reason', '')) <= 2000))));
create index audit_logs_detail_type_idx on public.audit_logs ((detail->>'type'), case_id) where detail is not null;

-- 3. 文件處理紀錄（取代 document_need_changes、document_need_asks、document_reminders、document_returns）
create table public.document_events (
  id bigint generated always as identity primary key,
  document_id uuid not null references public.documents(id) on delete cascade,
  kind text not null check (kind in ('需求判斷','請護理重新判斷','提醒','退回')),
  version_v int,                                   -- 只有「退回」有：退回的是第幾版
  by uuid references public.profiles(id),          -- 操作人（請護理重新判斷：提出的行政）
  at timestamptz not null default now(),
  note text check (char_length(note) <= 2000),     -- 需求判斷的原因／請重新判斷的原因／退回給申請人的說明
  detail jsonb not null default '{}' check (jsonb_typeof(detail) = 'object'),
  -- detail：需求判斷 {from_text, to_text, role}；請護理重新判斷 {done_at, done_by}；提醒 {due}；退回 {reason}
  foreign key (document_id, version_v) references public.document_versions(document_id, v) on delete cascade,
  constraint document_events_return_v check ((kind = '退回') = (version_v is not null)),
  constraint document_events_return_reason check (kind <> '退回' or (by is not null and coalesce(detail->>'reason', '') <> '' and char_length(detail->>'reason') <= 2000)),
  constraint document_events_need_fmt check (kind <> '需求判斷' or (detail->>'to_text' is not null and coalesce(detail->>'role', 'staff') in ('staff','nurse'))),
  constraint document_events_ask_fmt check (kind <> '請護理重新判斷' or (by is not null and coalesce(btrim(note), '') <> ''
    and ((detail->>'done_at' is null) = (detail->>'done_by' is null))))
);
create index document_events_doc_idx on public.document_events (document_id, kind, at);
create index document_events_by_idx on public.document_events (by);
alter table public.document_events enable row level security;
revoke all on public.document_events from anon, authenticated;
grant select on public.document_events to authenticated;
create policy document_events_read on public.document_events for select using (public.can_read_document(document_id));
comment on table public.document_events is '文件處理紀錄：需求判斷、請護理重新判斷、提醒、退回（2026/12/18 由四張歷程表合併，migration 000048）';

-- 4. 搬資料（舊表仍在 public，搬完再移到 archive）
update public.org_settings set is_test = coalesce((select is_test from public.system_env where id = 1), false),
  partners = coalesce((select jsonb_agg(jsonb_build_object('name', name, 'sort', sort, 'active', active) order by sort, id) from public.partner_hospitals), '[]')
  where id = 1;
update public.doc_catalog k set parts = x.p from (select catalog_key, jsonb_agg(jsonb_build_object('k', k, 'name', name, 'need', need, 'sort', sort) order by sort, k) p
  from public.doc_catalog_parts group by catalog_key) x where x.catalog_key = k.key;
update public.documents d set parts = x.p from (select document_id, jsonb_agg(jsonb_build_object('k', k, 'name', name, 'need', need, 'sort', sort) order by sort, k) p
  from public.document_parts group by document_id) x where x.document_id = d.id;
update public.cases c set contacts = x.p from (select case_id, jsonb_agg(jsonb_build_object('name', name, 'rel', rel, 'phone', phone, 'updated_by', updated_by,
  'updated_at', updated_at) order by sort, id) p from public.contacts group by case_id) x where x.case_id = c.id;
update public.cases c set visit = jsonb_build_object('needed', v.needed, 'status', v.status, 'visit_date', v.visit_date, 'visit_time', v.visit_time, 'done_at', v.done_at,
  'note', v.note, 'updated_by', v.updated_by, 'updated_at', v.updated_at) from public.case_visits v where v.case_id = c.id;
update public.cases c set deposit = jsonb_build_object('applicable', v.applicable, 'status', v.status, 'note', v.note, 'updated_by', v.updated_by,
  'updated_at', v.updated_at) from public.case_deposits v where v.case_id = c.id;
update public.document_versions v set draft = jsonb_build_object('data', r.data, 'updated_by', r.updated_by, 'updated_at', r.updated_at)
  from public.review_drafts r where r.document_id = v.document_id and r.version_v = v.v;
update public.assessments a set items = x.p from (select assessment_id, jsonb_agg(document_id order by document_id) p from public.assessment_items group by assessment_id) x
  where x.assessment_id = a.id;
update public.habit_cards h set sections = x.p from (select case_id, jsonb_object_agg(sec, jsonb_build_object('updated_at', updated_at, 'updated_by', updated_by)) p
  from public.habit_card_sections group by case_id) x where x.case_id = h.case_id;
update public.habit_submissions s set reviews = x.p from (select case_id, rev, jsonb_agg(jsonb_build_object('seq', id, 'state', state, 'diff_res', diff_res, 'note', note,
  'med_snapshot', med_snapshot, 'snap', snap, 'reviewed_by', reviewed_by, 'reviewed_at', reviewed_at) order by reviewed_at, id) p from public.habit_reviews group by case_id, rev) x
  where x.case_id = s.case_id and x.rev = s.rev;
update public.mail_jobs j set attempts = x.p from (select job_id, jsonb_agg(jsonb_build_object('at', at, 'by', by, 'send_key', send_key, 'result', result, 'error', error,
  'to_email', to_email) order by at, id) p from public.mail_attempts group by job_id) x where x.job_id = j.id;
insert into public.document_events (document_id, kind, version_v, by, at, note, detail)
  select document_id, kind, version_v, by, at, note, detail from (
    select document_id, '需求判斷' kind, null::int version_v, by, at, note, jsonb_build_object('from_text', from_text, 'to_text', to_text, 'role', role) detail, id from public.document_need_changes
    union all select document_id, '請護理重新判斷', null, asked_by, asked_at, note, jsonb_strip_nulls(jsonb_build_object('done_at', done_at, 'done_by', done_by)), id from public.document_need_asks
    union all select document_id, '提醒', null, by, at, null, jsonb_strip_nulls(jsonb_build_object('due', due)), id from public.document_reminders
    union all select document_id, '退回', version_v, by, at, note_for_family, jsonb_build_object('reason', reason), id from public.document_returns
  ) x order by at, kind, id;

-- 4-1. 主責護理分配歷程 → 操作紀錄。原本 assign_nurse 已同時寫一筆文字紀錄：找得到（同案件、同操作人、5 秒內、分配文字）就補上 detail，
--      找不到（舊資料、測試資料直接建立的分配）才新增一筆。操作紀錄平常不能修改，這裡暫停保護觸發器、只補 detail 欄位。
alter table public.audit_logs disable trigger audit_logs_no_update;
do $$
declare a record; lid bigint;
begin
  for a in select x.id, x.case_id, x.nurse_id, x.from_nurse_id, x.reason, x.by as by_id, x.at as at_ts, p.name pname, p.role prole, n.name nname from public.case_assignments x left join public.profiles p on p.id = x.by
      left join public.profiles n on n.id = x.nurse_id order by x.id loop
    lid := null;
    if a.by_id is not null then
      select l.id into lid from public.audit_logs l where l.case_id = a.case_id and l.actor = a.by_id and l.detail is null
        and abs(extract(epoch from l.at - a.at_ts)) < 5 and (l.action like '指定主責護理師%' or l.action like '主責護理師由%') order by abs(extract(epoch from l.at - a.at_ts)) limit 1;
    end if;
    if lid is not null then
      update public.audit_logs set detail = jsonb_strip_nulls(jsonb_build_object('type', '分配', 'nurse_id', a.nurse_id, 'from_nurse_id', a.from_nurse_id, 'reason', a.reason))
        where id = lid;
    else
      insert into public.audit_logs (case_id, actor, actor_name, role, action, family_visible, at, detail)
        values (a.case_id, a.by_id, coalesce(a.pname, ''), a.prole, '主責護理師分配紀錄：' || coalesce(a.nname, '') || case when a.by_id is null then '（舊資料轉入）' else '' end, false,
          coalesce(a.at_ts, (select created_at from public.cases where id = a.case_id)),
          jsonb_strip_nulls(jsonb_build_object('type', '分配', 'nurse_id', a.nurse_id, 'from_nurse_id', a.from_nurse_id, 'reason', a.reason,
            'legacy', case when a.at_ts is null then true end)));
    end if;
  end loop;
end $$;
alter table public.audit_logs enable trigger audit_logs_no_update;

-- 4-2. 診斷修改歷程 → 操作紀錄（只有承辦護理師讀得到）
insert into public.audit_logs (case_id, actor, actor_name, role, action, family_visible, at, detail)
  select g.case_id, x.by, coalesce(p.name, ''), p.role, '診斷清單：' || coalesce(x.reason, x.to_status) || '「' || coalesce(x.text_after, x.text_before, '') || '」', false, x.at,
    jsonb_strip_nulls(jsonb_build_object('type', '診斷', 'diagnosis_id', x.diagnosis_id, 'from_status', x.from_status, 'to_status', x.to_status,
      'text_before', x.text_before, 'text_after', x.text_after, 'reason', x.reason))
  from public.diagnosis_changes x join public.diagnoses g on g.id = x.diagnosis_id left join public.profiles p on p.id = x.by order by x.at, x.id;

-- 5. 操作紀錄讀取規則：診斷修改只有承辦護理師讀得到（與原 diagnosis_changes_read 相同），其他維持原規則
drop policy audit_logs_read on public.audit_logs;
create policy audit_logs_read on public.audit_logs for select using (
  case when detail->>'type' = '診斷' then public.is_case_nurse(case_id)
       else (public.auth_role() = any (array['staff','admin']) or public.is_case_nurse(case_id) or (family_visible and public.is_family_of(case_id))) end);

-- 6. 分配：寫入 detail.type＝'分配' 的操作紀錄時，檢查護理師並同步 cases.nurse_id（取代 case_assignment_sync；舊資料轉入不檢查）
create or replace function public.assign_from_log() returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.detail->>'type' is distinct from '分配' then return new; end if;
  if new.case_id is null then raise exception '分配紀錄必須屬於某個案件' using errcode = 'check_violation'; end if;
  if not exists (select 1 from public.profiles where id = (new.detail->>'nurse_id')::uuid and role = 'nurse' and status = '啟用') then
    raise exception '主責護理師必須是啟用中的護理人員' using errcode = 'check_violation';
  end if;
  if new.detail->>'from_nurse_id' is not null and not exists (select 1 from public.profiles where id = (new.detail->>'from_nurse_id')::uuid) then
    raise exception '原主責護理師帳號不存在' using errcode = 'check_violation';
  end if;
  perform set_config('app.assign_sync', 'on', true);
  update public.cases set nurse_id = (new.detail->>'nurse_id')::uuid where id = new.case_id and nurse_id is distinct from (new.detail->>'nurse_id')::uuid;
  perform set_config('app.assign_sync', 'off', true);
  return new;
end $$;
create trigger audit_logs_assign after insert on public.audit_logs for each row execute function public.assign_from_log();

-- 7. 寫一筆帶 detail 的操作紀錄（log_action 的延伸）
create or replace function public.log_detail(p_case uuid, p_action text, p_family_visible boolean, p_detail jsonb) returns void
  language sql security definer set search_path to '' as $$
  insert into public.audit_logs (case_id, actor, actor_name, role, action, family_visible, detail)
  values (p_case, auth.uid(), public.me_name(), public.auth_role(), p_action, p_family_visible, p_detail)
$$;
-- 診斷修改紀錄（原 insert into diagnosis_changes）
create or replace function public.dx_log(p_dx uuid, p_from text, p_to text, p_before text, p_after text, p_reason text) returns void
  language sql security definer set search_path to '' as $$
  select public.log_detail((select case_id from public.diagnoses where id = p_dx),
    '診斷清單：' || coalesce(p_reason, p_to) || '「' || coalesce(p_after, p_before, '') || '」', false,
    jsonb_strip_nulls(jsonb_build_object('type', '診斷', 'diagnosis_id', p_dx, 'from_status', p_from, 'to_status', p_to, 'text_before', p_before,
      'text_after', p_after, 'reason', p_reason)))
$$;
-- 診斷修改歷程（取代前端直接讀 diagnosis_changes；只回承辦護理師看得到的，欄位名稱與原表相同）
create or replace function public.dx_history(p_ids uuid[]) returns table (diagnosis_id uuid, from_status text, to_status text, text_before text,
  text_after text, reason text, by uuid, at timestamptz) language sql stable security definer set search_path to '' as $$
  select (l.detail->>'diagnosis_id')::uuid, l.detail->>'from_status', l.detail->>'to_status', l.detail->>'text_before', l.detail->>'text_after',
    l.detail->>'reason', l.actor, l.at
  from public.audit_logs l where l.detail->>'type' = '診斷' and (l.detail->>'diagnosis_id')::uuid = any(p_ids) and public.is_case_nurse(l.case_id)
  order by l.at, l.id
$$;
-- 護理核對草稿（取代前端直接讀 review_drafts；只有承辦護理師、醫療類文件）
create or replace function public.get_review_draft(p_doc uuid, p_v int) returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('data', v.draft->'data', 'updated_at', v.draft->>'updated_at')
  from public.document_versions v join public.documents d on d.id = v.document_id
  where v.document_id = p_doc and v.v = p_v and v.draft is not null and public.is_case_nurse(d.case_id) and d.cat in ('B','C','D')
$$;
-- 合作醫院（取代前端直接讀 partner_hospitals）：啟用中的名稱，依順序
create or replace function public.active_hospitals() returns table (name text) language sql stable security definer set search_path to '' as $$
  select x->>'name' from public.org_settings o, jsonb_array_elements(o.partners) x where o.id = 1 and (x->>'active')::boolean order by (x->>'sort')::int, x->>'name'
$$;
-- 文件核對項目（取代前端直接讀 doc_catalog_parts）
create or replace function public.catalog_parts() returns table (catalog_key text, name text, sort int) language sql stable security definer set search_path to '' as $$
  select k.key, x->>'name', (x->>'sort')::int from public.doc_catalog k, jsonb_array_elements(k.parts) x order by (x->>'sort')::int, k.key
$$;
-- 文件最近一次「退回」的版本、未處理的「請護理重新判斷」（多個函式共用）
create or replace function public.doc_last_return_v(p_doc uuid) returns int language sql stable security definer set search_path to '' as $$
  select version_v from public.document_events where document_id = p_doc and kind = '退回' order by at desc, id desc limit 1
$$;
-- 8. 改寫的函式（34 個；由雲端現行版本逐段替換產生，名稱、參數、回傳格式不變）

-- is_test_env：測試環境標記改在 org_settings.is_test
CREATE OR REPLACE FUNCTION public.is_test_env()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ select coalesce((select is_test from public.org_settings where id = 1), false) $function$;

-- update_org_settings：合作醫院改存 org_settings.partners
CREATE OR REPLACE FUNCTION public.update_org_settings(p_rev integer, p_name text, p_phone text, p_hours text, p_request_days integer, p_retention_days integer, p_flow_mode text, p_partners text[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.org_settings; n int := 0; h text; ps jsonb := '[]';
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
  /* 2026/12/18 合作醫院改存 org_settings.partners：清單上的依順序啟用（重複的只取第一次），原本有、這次不在清單上的保留並停用 */
  foreach h in array coalesce(p_partners, '{}') loop
    h := btrim(h);
    if h <> '' and not exists (select 1 from jsonb_array_elements(ps) x where x->>'name' = h) then
      if char_length(h) > 100 then raise exception '醫院名稱太長（最多 100 字）' using errcode = '22023'; end if;
      ps := ps || jsonb_build_array(jsonb_build_object('name', h, 'sort', n, 'active', true));
      n := n + 1;
    end if;
  end loop;
  select ps || coalesce(jsonb_agg(jsonb_set(x, '{active}', 'false'::jsonb) order by (x->>'sort')::int), '[]') into ps from jsonb_array_elements(o.partners) x
    where not exists (select 1 from jsonb_array_elements(ps) y where y->>'name' = x->>'name');
  update public.org_settings set partners = ps where id = 1;
  perform public.log_action(null, '機構設定已更新' || case when o.flow_mode <> p_flow_mode then '（入住流程：' || o.flow_mode || ' → ' || p_flow_mode || '，只影響之後新建的申請）' else '' end, false);
  return o.rev + 1;
end $function$;

-- create_application：核對項目隨文件快照（documents.parts）；寄送嘗試存在 mail_jobs.attempts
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
  insert into public.documents (case_id, key, catalog_key, cat, name, fam_name, stage, need, cond, valid_days, medical, inst, nurse_decides, sort, parts)
    select c.id, k.key, k.key, k.cat, k.name, k.fam_name, k.stage, k.need, k.cond, k.valid_days, k.medical, k.inst, k.nurse_decides, k.sort, k.parts
    from public.doc_catalog k where not k.on_demand;
  get diagnostics doc_count = row_count;

  /* 申請確認 Email：測試環境尚未介接郵件服務，只建立通知工作並記錄「未寄出」 */
  insert into public.mail_jobs (id, kind, case_id, to_email, status, attempts) values ('apply_' || c.id, '申請確認', c.id, coalesce(nullif(me.notify_email, ''), me.email), '待寄送',
    jsonb_build_array(jsonb_build_object('at', now(), 'result', '未寄出：測試環境尚未介接郵件服務')));

  perform public.log_action(c.id, me.name || ' 提出 ' || nm || ' 的入住申請');
  perform public.log_action(c.id, '建立入住文件清單（' || doc_count || ' 份）');
  return jsonb_build_object('status', 'ok', 'case_id', c.id, 'no', c.no, 'repeat', false);
end $function$;

-- save_visit：參訪與保證金改存 cases.visit／deposit
CREATE OR REPLACE FUNCTION public.save_visit(p_case uuid, p_needed text, p_status text, p_date date, p_time time without time zone, p_note text, p_dep_app text, p_dep_status text, p_dep_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.staff_case_for_update(p_case); old jsonb := c.visit;
begin
  if c.closed_at is not null or c.archived_at is not null then raise exception '案件已結案' using errcode = 'P0001'; end if;
  if p_status = '已預約' and p_date is null then raise exception '已預約時請填寫預定日期' using errcode = '22023'; end if;
  if p_dep_app = '不適用' and p_dep_status in ('待繳納','已登錄繳納紀錄') then raise exception '保證金不適用時，狀態請選「不適用」或「未確認」' using errcode = '22023'; end if;
  -- 2026/12/12：不需要參訪時，狀態只能是未安排或已取消
  if p_needed = '不需要' and p_status in ('已預約','已完成') then raise exception '選「不需要參訪」時，參訪狀態請選「未安排」或「已取消」' using errcode = '22023'; end if;
  -- 2026/12/12：新設定或改日期的已預約，日期不能早於今天
  if p_status = '已預約' and p_date < public.today_tw() and (old->>'status' is distinct from '已預約' or (old->>'visit_date')::date is distinct from p_date) then
    raise exception '預約的參訪日期不能早於今天' using errcode = '22023'; end if;
  /* 2026/12/18：參訪與保證金改存 cases.visit／deposit（格式檢查 visit_ok／deposit_ok 與原表 CHECK 相同） */
  if p_needed is null or p_needed not in ('未確認','需要','不需要') or p_status is null or p_status not in ('未安排','已預約','已完成','已取消') then
    raise exception '請選擇是否需要參訪與參訪狀態' using errcode = '22023'; end if;
  if p_dep_app is null or p_dep_app not in ('未確認','適用','不適用') or p_dep_status is null or p_dep_status not in ('未確認','待繳納','已登錄繳納紀錄','不適用') then
    raise exception '請選擇保證金是否適用與狀態' using errcode = '22023'; end if;
  if char_length(coalesce(p_note, '')) > 2000 or char_length(coalesce(p_dep_note, '')) > 2000 then raise exception '備註太長（最多 2000 字）' using errcode = '22023'; end if;
  update public.cases set
    visit = jsonb_build_object('needed', p_needed, 'status', p_status, 'visit_date', p_date, 'visit_time', p_time,
      'done_at', case when p_status = '已完成' then case when old->>'status' = '已完成' then (old->>'done_at')::timestamptz else now() end end,
      'note', nullif(btrim(coalesce(p_note, '')), ''), 'updated_by', auth.uid(), 'updated_at', now()),
    deposit = jsonb_build_object('applicable', p_dep_app, 'status', p_dep_status, 'note', nullif(btrim(coalesce(p_dep_note, '')), ''), 'updated_by', auth.uid(), 'updated_at', now())
  where id = c.id;
  perform public.log_action(c.id, '更新參訪（' || p_needed || '，' || p_status || coalesce('，' || to_char(p_date, 'YYYY/MM/DD') || ' ' || coalesce(to_char(p_time, 'HH24:MI'), ''), '')
    || '）與保證金（' || p_dep_app || '，' || p_dep_status || '）', false);
end $function$;

-- save_contacts：緊急聯絡人改存 cases.contacts
CREATE OR REPLACE FUNCTION public.save_contacts(p_case uuid, p_contacts jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); x jsonb; arr jsonb := '[]';
begin
  if c.closed_at is not null then raise exception '案件已結案' using errcode = 'P0001'; end if;
  if jsonb_typeof(p_contacts) <> 'array' or jsonb_array_length(p_contacts) > 2 then raise exception '聯絡人資料格式不正確' using errcode = '22023'; end if;
  if coalesce(btrim(p_contacts->0->>'name'), '') = '' or coalesce(btrim(p_contacts->0->>'phone'), '') = '' then raise exception '請填寫主要聯絡人的姓名和電話' using errcode = '22023'; end if;
  for x in select * from jsonb_array_elements(p_contacts) loop
    if coalesce(btrim(x->>'phone'), '') <> '' and btrim(x->>'phone') !~ '^[\d\-+\s()#]{8,}$' then raise exception '電話號碼格式不正確' using errcode = '22023'; end if;
    if coalesce(btrim(x->>'name'), '') <> '' and coalesce(btrim(x->>'phone'), '') = '' then raise exception '請填寫第二聯絡人的電話' using errcode = '22023'; end if;
  end loop;
  /* 2026/12/18：緊急聯絡人改存 cases.contacts（陣列順序＝主要、第二）；姓名、電話規則與原 contacts 表的 CHECK 相同，這裡先給中文訊息 */
  for x in select * from jsonb_array_elements(p_contacts) loop
    if coalesce(btrim(x->>'name'), '') = '' then continue; end if;
    if not public.name_ok(btrim(x->>'name')) then raise exception '聯絡人姓名至少 2 個字，要有中文或英文字' using errcode = '22023'; end if;
    if char_length(btrim(x->>'name')) > 100 or char_length(btrim(coalesce(x->>'rel', ''))) > 30 then raise exception '聯絡人姓名或關係太長' using errcode = '22023'; end if;
    if not public.phone_ok(btrim(x->>'phone')) or char_length(btrim(x->>'phone')) > 30 then raise exception '電話號碼格式不正確' using errcode = '22023'; end if;
    arr := arr || jsonb_build_array(jsonb_build_object('name', btrim(x->>'name'), 'rel', btrim(coalesce(x->>'rel', '')), 'phone', btrim(x->>'phone'),
      'updated_by', auth.uid(), 'updated_at', now()));
  end loop;
  update public.cases set contacts = arr where id = c.id;
  perform public.log_action(c.id, '申請人更新緊急聯絡人');
end $function$;

-- save_habit_section：各區最後修改改存 habit_cards.sections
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
    select (h.sections->p_sec->>'updated_at')::timestamptz into cur from public.habit_cards h where h.case_id = c.id;
    if coalesce(cur, '-infinity'::timestamptz) <> p_expect then
      raise exception '這一區已在其他裝置或分頁儲存過，請重新整理頁面，確認最新內容後再修改' using errcode = 'P0001'; end if;
  end if;
  insert into public.habit_cards (case_id, draft, draft_rev, draft_updated_at, draft_updated_by) values (c.id, p_vals, 1, now(), auth.uid())
  on conflict (case_id) do update set draft = public.habit_cards.draft || excluded.draft, draft_rev = public.habit_cards.draft_rev + 1, draft_updated_at = now(), draft_updated_by = auth.uid()
  returning draft_rev into rev;
  /* 2026/12/18：各區最後修改改存 habit_cards.sections */
  update public.habit_cards set sections = sections || jsonb_build_object(p_sec, jsonb_build_object('updated_at', now(), 'updated_by', auth.uid())) where case_id = c.id;
  perform public.log_action(c.id, '申請人更新生活與照護習慣卡：' || p_sec || '. ' || title || '（第 ' || rev || ' 次修改）');
  return rev;
end $function$;

-- review_habit：審核紀錄改存 habit_submissions.reviews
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
    select h->>'state' into st from public.habit_submissions s, jsonb_array_elements(s.reviews) h where s.case_id = c.id and h->>'state' <> '護理已閱'
      order by (h->>'reviewed_at')::timestamptz desc, (h->>'seq')::bigint desc limit 1;
    if st = '有疑義／待確認' and note = '' then raise exception '目前標示有疑義，請說明疑義如何處理後再完成審核' using errcode = '22023'; end if;
    select data into sub from public.habit_submissions where case_id = c.id and rev = latest;
  end if;
  /* 2026/12/18：審核紀錄改存 habit_submissions.reviews（附在被審核的那一次提交上；seq 全案遞增，用來排同一時間的先後） */
  if char_length(note) > 2000 then raise exception '說明太長（最多 2000 字）' using errcode = '22023'; end if;
  update public.habit_submissions set reviews = reviews || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
      'seq', (select coalesce(max((h->>'seq')::bigint), 0) + 1 from public.habit_submissions s2, jsonb_array_elements(s2.reviews) h where s2.case_id = c.id),
      'state', case when p_state = '有疑義' then '有疑義／待確認' else p_state end,
      'diff_res', case when p_state = '審核完成' then coalesce(p_diff_res, '[]') end, 'note', nullif(note, ''),
      'med_snapshot', case when p_state = '審核完成' then public.med_snapshot(c.id) end, 'snap', case when p_state = '審核完成' then sub end,
      'reviewed_by', auth.uid(), 'reviewed_at', now())))
    where case_id = c.id and rev = latest;
  perform public.log_action(c.id, case when p_state = '審核完成' then '習慣卡審核完成（申請人第 ' || latest || ' 次修改）' || coalesce('（' || nullif(note, '') || '）', '')
    when p_state = '有疑義' then '習慣卡標示有疑義／待確認：' || note else '習慣卡護理已閱（閱讀紀錄）' || coalesce('：' || nullif(note, ''), '') end);
end $function$;

-- habit_gate：讀 habit_submissions.reviews
CREATE OR REPLACE FUNCTION public.habit_gate(p_case uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce((
    select h->>'state' = '審核完成'
      and s.rev = (select max(rev) from public.habit_submissions where case_id = p_case)
      and coalesce(h->'med_snapshot'->>'allergy', '') = public.confirmed_field(p_case, 'allergy')
      and coalesce(h->'med_snapshot'->>'tube', '') = public.confirmed_field(p_case, 'tube')
      and coalesce(h->'med_snapshot'->>'swallow', '') = public.confirmed_field(p_case, 'swallow')
    from public.habit_submissions s, jsonb_array_elements(s.reviews) h where s.case_id = p_case and h->>'state' <> '護理已閱'
    order by (h->>'reviewed_at')::timestamptz desc, (h->>'seq')::bigint desc limit 1), false)
$function$;

-- add_case_document：需求判斷寫入 document_events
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
  insert into public.document_events (document_id, kind, by, note, detail) values (d.id, '需求判斷', auth.uid(), '個案新增', jsonb_build_object('from_text', '', 'to_text', case when p_need = '必備' then '需要繳交' else '選填' end, 'role', 'staff'));
  perform public.log_action(c.id, '新增個案指定文件：' || n || '（' || case when p_need = '必備' then '需要繳交' else '選填' end || '，' || (select x from (values ('A','身分與聯絡資料'),('B','入住前健康檢查資料'),('C','醫療資料'),('D','特殊照護資料'),('E','授權與法律文件'),('F','契約與費用'),('G','其他補充文件')) t(k, x) where k = p_cat) || '）');
  if p_need = '必備' and public.doc_stage_active(d, c) then perform public.notify_family(c.id, '機構請您補充「' || n || '」：' || why); end if;
  return d.id;
end $function$;

-- ask_nurse_need：寫入 document_events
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
  if exists (select 1 from public.document_events where document_id = d.id and kind = '請護理重新判斷' and detail->>'done_at' is null) then raise exception '已經請護理重新判斷，尚未回覆' using errcode = 'P0001'; end if;
  insert into public.document_events (document_id, kind, by, note) values (d.id, '請護理重新判斷', auth.uid(), n);
  perform public.log_action(c.id, '行政請護理重新判斷「' || d.name || '」：' || n, false);
end $function$;

-- set_nurse_need：讀寫 document_events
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
  ask_open := exists (select 1 from public.document_events where document_id = d.id and kind = '請護理重新判斷' and detail->>'done_at' is null);
  if d.cond_met is not distinct from p_met and (n = '' or n = coalesce((select note from public.document_events where document_id = d.id and kind = '需求判斷' order by at desc, id desc limit 1), '')) then
    raise exception '%', case when ask_open then '判斷沒有變更：要維持原判斷，請在備註寫下回覆行政的原因' else '判斷沒有變更' end using errcode = 'P0001';
  end if;
  update public.documents set cond_met = p_met where id = d.id;
  insert into public.document_events (document_id, kind, by, note, detail) values (d.id, '需求判斷', auth.uid(), n, jsonb_build_object('from_text', before, 'to_text', after, 'role', 'nurse'));
  update public.document_events set detail = detail || jsonb_build_object('done_at', now(), 'done_by', auth.uid()) where document_id = d.id and kind = '請護理重新判斷' and detail->>'done_at' is null;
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

-- set_document_need：寫入 document_events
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
  insert into public.document_events (document_id, kind, by, note, detail) values (d.id, '需求判斷', auth.uid(), n, jsonb_build_object('from_text', before, 'to_text', after, 'role', 'staff'));
  perform public.log_action(c.id, d.name || '：' || before || ' → ' || after || '（' || n || '）');
  /* 需要、還沒上傳、而且目前階段就要繳交：通知家屬準備 */
  active := d.stage = '評估前' or c.flow_mode = '先簽後審' or c.signed_at is not null;
  if p_met is true and active and not exists (select 1 from public.document_versions where document_id = d.id) then
    perform public.notify_family(c.id, '機構請您準備「' || coalesce(nullif(d.fam_name, ''), d.name) || '」：' || n);
  end if;
end $function$;

-- doc_due_date：提醒期限讀 document_events
CREATE OR REPLACE FUNCTION public.doc_due_date(d documents, c cases)
 RETURNS date
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(
    (select q.due from public.document_requests q where q.document_id = d.id order by q.created_at desc limit 1),
    (select (r.detail->>'due')::date from public.document_events r where r.document_id = d.id and r.kind = '提醒' order by r.at desc, r.id desc limit 1),
    case when d.stage = '入住前' then coalesce(c.pre_due, (c.signed_at at time zone 'Asia/Taipei')::date + public.req_days())
         else coalesce(c.doc_due, (c.confirmed_at at time zone 'Asia/Taipei')::date + public.req_days()) end)
$function$;

-- doc_status：最近一次退回讀 document_events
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
  ret := public.doc_last_return_v(d.id);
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

-- remind_document：提醒寫入 document_events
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
  insert into public.document_events (document_id, kind, by, detail)
    values (d.id, '提醒', auth.uid(), jsonb_strip_nulls(jsonb_build_object('due', case when od then new_due else (select (r.detail->>'due')::date from public.document_events r
      where r.document_id = d.id and r.kind = '提醒' order by r.at desc, r.id desc limit 1) end)));
  q := public.open_request(d.id);
  if od and q.id is not null then update public.document_requests set due = new_due where id = q.id; end if;
  perform public.notify_family(c.id, '提醒：請在 ' || public.md_tw(new_due) || ' 前上傳「' || public.fam_doc_name(d) || '」。有困難請來電 ' || coalesce((select phone from public.org_settings where id = 1), ''));
  perform public.log_action(c.id, '再次提醒申請人上傳 ' || d.name || case when od then '（已逾期，期限延至 ' || to_char(new_due, 'YYYY/MM/DD') || '）' else '' end, false);
  return new_due;
end $function$;

-- request_documents：退回與需求判斷寫入 document_events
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
    if v.v is not null then insert into public.document_events (document_id, kind, version_v, by, note, detail) values (d.id, '退回', v.v, auth.uid(), nullif(note, ''), jsonb_build_object('reason', p_reason)); end if;
    reqs := reqs || public.new_request(d.id, '行政', p_reason, note, due);
    if not public.doc_needed(d) then
      before := case when d.need = '選填' then '選填' else public.staff_need_text(d.cond_met) end;
      update public.documents set need = '必備', cond_met = null where id = d.id;
      insert into public.document_events (document_id, kind, by, note, detail) values (d.id, '需求判斷', auth.uid(), '行政要求補件', jsonb_build_object('from_text', before, 'to_text', '必備', 'role', 'staff'));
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

-- verify_proxy：讀 document_events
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
        and not exists (select 1 from public.document_events r where r.document_id = v.document_id and r.kind = '退回' and r.version_v = v.v)) into done;
    if not done then raise exception '請先完成證明文件收件核對' using errcode = 'P0001'; end if;
  end if;
  update public.consents set state = case when p_ok then '有效' else '代理權未通過' end, verified_at = now(), verified_by = auth.uid(), verify_note = n where case_id = k.case_id and ver = k.ver;
  perform public.log_action(c.id, case when p_ok then '代理權已確認，資料授權生效（' || n || '）' else '代理權無法核實，需要重新簽署（' || n || '）' end);
end $function$;

-- return_document：退回寫入 document_events；清草稿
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
  insert into public.document_events (document_id, kind, version_v, by, note, detail) values (d.id, '退回', v.v, auth.uid(), nullif(note, ''), jsonb_build_object('reason', p_reason));
  rid := public.new_request(d.id, '護理', p_reason, note, due);
  update public.document_versions x set draft = null where x.document_id = d.id and x.v = p_v;
  perform public.log_action(c.id, d.name || ' 退回補件：' || p_reason || '（期限 ' || to_char(due, 'YYYY/MM/DD') || '）');
  perform public.notify_family(c.id, '請在 ' || public.md_tw(due) || ' 前重新上傳「' || public.fam_doc_name(d) || '」：' || p_reason);
  return jsonb_build_object('due', due, 'requests', to_jsonb(array[rid]));
end $function$;

-- save_assessment：退回、需求判斷寫入 document_events；指定文件存 assessments.items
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
      if v.v is not null then insert into public.document_events (document_id, kind, version_v, by, note, detail) values (d.id, '退回', v.v, auth.uid(), reason, jsonb_build_object('reason', '護理師需要補充資料')); end if;
      reqs := reqs || public.new_request(d.id, '護理', '護理師需要補充資料', reason, due);
      if d.nurse_decides and d.need = '條件式必備' and d.cond_met is not true then
        before := case when d.cond_met is false then '護理已確認：不需要' else '待護理確認' end;
        update public.documents set cond_met = true where id = d.id;
        insert into public.document_events (document_id, kind, by, note, detail) values (d.id, '需求判斷', auth.uid(), '收治評估要求補充：' || reason, jsonb_build_object('from_text', before, 'to_text', '護理已確認：需要', 'role', 'nurse'));
      end if;
      update public.assessments set items = items || jsonb_build_array(d.id) where id = aid;
      names := names || d.name;
    end loop;
    if other <> '' then
      insert into public.documents (case_id, key, cat, name, fam_name, stage, need, medical, sort, custom_why, custom_where)
        values (c.id, 'extra_' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 10), 'G', other, other, '評估前', '必備', true,
          50 + (select count(*) from public.documents where case_id = c.id), '護理師評估時需要這份資料：' || reason, '請向住民就醫的醫院或診所索取')
        returning id into nid;
      reqs := reqs || public.new_request(nid, '護理', '護理師需要補充資料', reason, due);
      update public.assessments set items = items || jsonb_build_array(nid) where id = aid;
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

-- archive_case_as：清除核對草稿（document_versions.draft）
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
  update public.document_versions v set draft = null from public.documents d where d.id = v.document_id and d.case_id = c.id and v.draft is not null;
  get diagnostics nd = row_count;
  delete from public.ocr_runs r using public.documents d where d.id = r.document_id and d.case_id = c.id;
  get diagnostics no = row_count;
  update public.cases set archived_at = now(), archive_status = st, updated_at = now() where id = c.id;
  insert into public.audit_logs (case_id, actor, actor_name, role, action, family_visible)
    values (c.id, p_by, coalesce((select name from public.profiles where id = p_by), ''), 'admin',
      '封存案件：工作資料刪除 ' || (nd + no) || ' 筆、上傳檔案刪除 ' || coalesce(array_length(p_removed, 1), 0) || ' 份' || case when p_failed > 0 then '，' || p_failed || ' 份刪除失敗（需管理員處理）' else '' end, false);
  return jsonb_build_object('status', st, 'removed', coalesce(array_length(p_removed, 1), 0), 'work', nd + no);
end $function$;

-- complete_review：清除核對草稿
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
  update public.document_versions x set draft = null where x.document_id = d.id and x.v = p_v;
  perform public.log_action(c.id, d.name || ' 第 ' || p_v || ' 版護理核對完成（' || coalesce(nullif(btrim(p_review_src), ''), '人工核對') || '）');
  reqs := public.after_doc_change(d.id);
  return jsonb_build_object('status', public.doc_status(d.id), 'facts', n, 'requests', to_jsonb(reqs));
end $function$;

-- save_review_draft：草稿改存 document_versions.draft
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
    cur := (v.draft->>'updated_at')::timestamptz;
    if coalesce(cur, '-infinity'::timestamptz) <> p_expect then
      raise exception '這份核對草稿已在其他裝置或分頁儲存過，請重新整理頁面載入最新內容（目前畫面上的修改尚未儲存）' using errcode = 'P0001'; end if;
  end if;
  /* 2026/12/18：草稿改存 document_versions.draft */
  if char_length(coalesce(p_data, '{}')::text) > 300000 then raise exception '核對草稿太大，請聯絡系統管理員' using errcode = '22023'; end if;
  t := now();
  update public.document_versions x set draft = jsonb_build_object('data', coalesce(p_data, '{}'), 'updated_by', auth.uid(), 'updated_at', t) where x.document_id = d.id and x.v = p_v;
  return t;
end $function$;

-- dx_import：診斷修改寫入操作紀錄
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
      perform public.dx_log(nid, null, '待確認', null, p, '由病摘帶入');
      n := n + 1;
    end if;
  end loop;
  if n = 0 then raise exception '這些診斷已經帶入過了' using errcode = 'P0001'; end if;
  perform public.log_action(c.id, '由病摘帶入原始診斷 ' || n || ' 筆（待確認）', false);
  return n;
end $function$;

-- dx_save：診斷修改寫入操作紀錄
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
    perform public.dx_log(nid, null, case when p_ok then '已確認' else '待確認' end, null, raw, '人工新增');
  else
    select * into g from public.diagnoses where id = p_id and case_id = c.id for update;
    if not found or g.text is distinct from p_expect_text then raise exception '診斷清單已被修改，請重新整理' using errcode = 'P0001'; end if;
    update public.diagnoses set text = case when g.source_document is null and raw <> '' then raw else g.text end,
      std = nullif(btrim(coalesce(p_std, '')), ''), icd_code = icd, icd_name = nullif(btrim(coalesce(p_icd_name, '')), ''),
      status = case when p_ok then '已確認' else '待確認' end, confirmed_by = case when p_ok then auth.uid() end, confirmed_at = case when p_ok then now() end, updated_at = now()
      where id = g.id;
    perform public.dx_log(g.id, g.status, case when p_ok then '已確認' else '待確認' end, coalesce(g.std, g.text), coalesce(nullif(btrim(coalesce(p_std, '')), ''), g.text),
      case when p_ok then '人工確認' else '修改（待確認）' end);
    nid := g.id;
  end if;
  perform public.log_action(c.id, '診斷' || case when p_id is null then '新增' else '更新' end || '：' || coalesce(nullif(raw, ''), (select text from public.diagnoses where id = nid))
    || coalesce('（' || icd || '）', '') || '，' || case when p_ok then '已確認' else '待確認' end, false);
  return nid;
end $function$;

-- sync_diagnoses：診斷修改寫入操作紀錄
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
      perform public.dx_log(nid, null, '已確認', null, r->>'text', '由病摘逐筆核對帶入（已確認）');
      n := n + 1;
    end if;
  end loop;
  return n;
end $function$;

-- assign_nurse：分配歷程寫入操作紀錄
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
  /* 2026/12/18：分配歷程改成帶 detail 的操作紀錄，觸發器 audit_logs_assign 會同步 cases.nurse_id（取代原本的分配歷程表與同步觸發器） */
  perform public.log_detail(c.id, case when p_prev is null then '指定主責護理師：' || t.name || case when r <> '' then '（' || r || '）' else '' end
    else '主責護理師由 ' || (select name from public.profiles where id = p_prev) || ' 更換為 ' || t.name || '（' || r || '）' end, false,
    jsonb_strip_nulls(jsonb_build_object('type', '分配', 'nurse_id', t.id, 'from_nurse_id', p_prev, 'reason', nullif(r, ''))));
end $function$;

-- claim_mail_job：寄送嘗試存 mail_jobs.attempts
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
    update public.mail_jobs set attempts = attempts || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('at', now(), 'by', p_by, 'to_email', j.to_email, 'send_key', null::text, 'result', '前一次寄送沒有回寫結果（逾時），結果不明，重新認領', 'error', null::text))) where id = j.id;
  end if;
  update public.mail_jobs set status = '寄送中', claim_by = p_by, claim_at = now(), send_key = p_send_key, updated_at = now() where id = j.id returning * into j;
  return j;
end $function$;

-- finish_mail_job：寄送嘗試存 mail_jobs.attempts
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
  update public.mail_jobs set attempts = attempts || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('at', now(), 'by', p_by, 'to_email', j.to_email, 'send_key', p_send_key, 'result', case when p_ok then '模擬已寄送（測試環境未實際寄出）' else '寄送失敗' end, 'error', case when p_ok then null else p_error end))) where id = j.id;
  update public.mail_jobs set status = case when p_ok then '模擬已寄送（測試環境未實際寄出）' else '寄送失敗' end, claim_by = null, claim_at = null, updated_at = now() where id = j.id;
  return true;
end $function$;

-- release_mail_job：寄送嘗試存 mail_jobs.attempts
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
  update public.mail_jobs set attempts = attempts || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('at', now(), 'by', p_by, 'to_email', j.to_email, 'send_key', p_send_key, 'result', '取消寄送：' || p_reason, 'error', null::text))) where id = j.id;
  update public.mail_jobs set status = case when p_restore in ('待寄送','寄送失敗') then p_restore else '寄送失敗' end, claim_by = null, claim_at = null, updated_at = now() where id = j.id;
  return true;
end $function$;

-- resend_apply_mail：寄送嘗試存 mail_jobs.attempts
CREATE OR REPLACE FUNCTION public.resend_apply_mail(p_case uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); last_at timestamptz; me public.profiles;
begin
  select * into me from public.profiles where id = auth.uid();
  select max((x->>'at')::timestamptz) into last_at from public.mail_jobs j, jsonb_array_elements(j.attempts) x where j.id = 'apply_' || c.id;
  if last_at is not null and now() - last_at < interval '1 minute' then raise exception '剛才已重新寄送，請一分鐘後再試' using errcode = 'P0001'; end if;
  update public.mail_jobs set to_email = coalesce(nullif(me.notify_email, ''), me.email), updated_at = now() where id = 'apply_' || c.id;
  if not found then raise exception '找不到申請確認通知工作' using errcode = 'P0002'; end if;
  update public.mail_jobs set attempts = attempts || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('at', now(), 'by', null::uuid, 'to_email', null::text, 'send_key', null::text, 'result', '未寄出：測試環境尚未介接郵件服務', 'error', null::text))) where id = 'apply_' || c.id;
  perform public.log_action(c.id, '申請確認通知：重新寄送（測試環境未實際寄出）');
end $function$;

-- req_mails_json：寄送嘗試讀 mail_jobs.attempts
CREATE OR REPLACE FUNCTION public.req_mails_json(p_case uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', j.id, 'request_id', j.request_id, 'status', j.status, 'to_email', j.to_email, 'created_at', j.created_at,
      'claim_at', j.claim_at, 'claim_by', j.claim_by,
      'attempts', jsonb_array_length(j.attempts),
      'last_error', (select x->>'error' from jsonb_array_elements(j.attempts) with ordinality a(x, i) order by (x->>'at')::timestamptz desc, i desc limit 1)) order by j.created_at), '[]')
  from public.mail_jobs j join public.document_requests q on q.id = j.request_id join public.documents d on d.id = q.document_id
  where d.case_id = p_case
$function$;

-- admin_mail_issues：寄送嘗試讀 mail_jobs.attempts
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
        'attempts', jsonb_array_length(j.attempts),
        'last_error', (select x->>'error' from jsonb_array_elements(j.attempts) with ordinality a(x, i) order by (x->>'at')::timestamptz desc, i desc limit 1),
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

-- version_json：不含核對草稿
CREATE OR REPLACE FUNCTION public.version_json(v document_versions, show_all boolean)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select case when show_all then
      (to_jsonb(v) - 'draft') || jsonb_build_object('facts', (select jsonb_object_agg(f.field, f.value) from public.medical_facts f where f.document_id = v.document_id and f.version_v = v.v))
    else jsonb_build_object('v', v.v, 'uploaded_by', v.uploaded_by, 'uploaded_at', v.uploaded_at, 'phase', v.phase, 'provider', v.provider,
      'id_checked_by', v.id_checked_by, 'id_checked_at', v.id_checked_at,
      'date_prelim', v.date_prelim, 'user_date', v.user_date, 'date_confirmed', v.date_confirmed, 'date_by', v.date_by, 'date_at', v.date_at,
      'admin_ok', v.admin_ok, 'nurse_ok', v.nurse_ok, 'nurse_by', v.nurse_by, 'nurse_at', v.nurse_at,
      'supp_src', case when v.supp_src is null then null else '' end, 'from_document_id', v.from_document_id, 'from_version', v.from_version, 'file_removed', v.file_removed)
  end
$function$;

-- get_case_models：回傳格式不變，改從合併後的欄位與 document_events、audit_logs 組出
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
      'case', to_jsonb(c) - 'contacts' - 'visit' - 'deposit',
      'resident', to_jsonb(rs),
      -- 分配歷程（操作紀錄 detail.type＝'分配'；舊資料轉入的 at 給 null，與原本分配歷程表相同）
      'assignments', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'case_id', a.case_id, 'nurse_id', a.detail->>'nurse_id', 'from_nurse_id', a.detail->>'from_nurse_id',
          'by', a.actor, 'at', case when a.detail ? 'legacy' then null else a.at end, 'reason', a.detail->>'reason') order by a.at, a.id), '[]')
        from public.audit_logs a where a.case_id = c.id and a.detail->>'type' = '分配'),
      'consents', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(k) order by k.ver), '[]') from public.consents k where k.case_id = c.id) else '[]' end,
      'documents', case when v.is_full then (select coalesce(jsonb_agg(
          (to_jsonb(d) - 'parts') || jsonb_build_object(
            'visible', dv.vis,
            'parts', (select coalesce(jsonb_agg(p || jsonb_build_object('document_id', d.id) order by (p->>'sort')::int), '[]') from jsonb_array_elements(d.parts) p),
            'versions', (select coalesce(jsonb_agg(public.version_json(x, dv.vis) order by x.v), '[]') from public.document_versions x where x.document_id = d.id),
            -- 文件處理紀錄（document_events）依 kind 組回原本的四種格式
            'returns', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'document_id', t.document_id, 'version_v', t.version_v, 'by', t.by, 'at', t.at,
                'reason', t.detail->>'reason', 'note_for_family', t.note) order by t.at, t.id), '[]') from public.document_events t where t.document_id = d.id and t.kind = '退回'),
            'requests', (select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at), '[]') from public.document_requests q where q.document_id = d.id),
            'need_changes', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'document_id', n.document_id, 'from_text', n.detail->>'from_text', 'to_text', n.detail->>'to_text',
                'by', n.by, 'role', n.detail->>'role', 'note', n.note, 'at', n.at) order by n.at, n.id), '[]') from public.document_events n where n.document_id = d.id and n.kind = '需求判斷'),
            'need_asks', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'document_id', n.document_id, 'asked_by', n.by, 'asked_at', n.at, 'note', n.note,
                'done_at', n.detail->>'done_at', 'done_by', n.detail->>'done_by') order by n.at, n.id), '[]') from public.document_events n where n.document_id = d.id and n.kind = '請護理重新判斷'),
            'reminders', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'document_id', n.document_id, 'by', n.by, 'at', n.at, 'due', n.detail->>'due') order by n.at, n.id), '[]')
              from public.document_events n where n.document_id = d.id and n.kind = '提醒')
          ) order by d.sort), '[]') from public.documents d cross join lateral (select case when r = 'nurse' then d.cat in ('B','C','D') else true end as vis) dv where d.case_id = c.id) else '[]' end,
      'visit', case when (r = 'staff' or public.is_family_of(c.id)) and c.visit is not null then c.visit || jsonb_build_object('case_id', c.id) end,
      'deposit', case when r = 'staff' and c.deposit is not null then c.deposit || jsonb_build_object('case_id', c.id) end,
      'contacts', case when v.is_full then (select coalesce(jsonb_agg(t || jsonb_build_object('case_id', c.id, 'sort', i - 1) order by i), '[]') from jsonb_array_elements(c.contacts) with ordinality a(t, i)) else '[]' end,
      'habit_draft', case when public.is_family_of(c.id) then (select to_jsonb(h) - 'sections' from public.habit_cards h where h.case_id = c.id) end,
      'habit_sections', case when public.is_family_of(c.id) then (select coalesce(jsonb_agg(jsonb_build_object('case_id', h.case_id, 'sec', e.key, 'updated_at', e.value->>'updated_at', 'updated_by', e.value->>'updated_by')), '[]')
        from public.habit_cards h, jsonb_each(h.sections) e where h.case_id = c.id) else '[]' end,
      'apply_mail', case when v.is_full then (select jsonb_build_object('status', j.status, 'to_email', j.to_email, 'created_at', j.created_at,
          'attempts', jsonb_array_length(j.attempts)) from public.mail_jobs j where j.id = 'apply_' || c.id) end,
      'req_mails', case when v.is_full then public.req_mails_json(c.id) else '[]' end,
      'habit_submissions', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(s) - 'reviews' order by s.rev), '[]') from public.habit_submissions s where s.case_id = c.id) else '[]' end,
      'habit_reviews', case when v.is_full then (select coalesce(jsonb_agg(h || jsonb_build_object('id', h->'seq', 'case_id', s.case_id, 'rev', s.rev)
          order by (h->>'reviewed_at')::timestamptz, (h->>'seq')::bigint), '[]') from public.habit_submissions s, jsonb_array_elements(s.reviews) h where s.case_id = c.id) else '[]' end,
      'assessments', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(a) order by a.at, a.id), '[]') from public.assessments a where a.case_id = c.id) else '[]' end,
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

-- 9. 舊的 18 張表：拿掉觸發器、外鍵、讀取規則與 API 權限，移到 archive（資料保留，驗收後再刪；要退回時移回 public 並還原函式）
drop trigger case_assignment_sync on public.case_assignments;
drop function public.case_assignment_sync();
do $$
declare t text; r record;
begin
  foreach t in array array['system_env','partner_hospitals','doc_catalog_parts','document_parts','case_visits','case_deposits','review_drafts',
    'assessment_items','habit_card_sections','habit_reviews','document_need_changes','document_need_asks','document_reminders','document_returns',
    'case_assignments','diagnosis_changes','mail_attempts','contacts'] loop
    -- 外鍵拿掉：封存的舊資料不能擋住刪除測試帳號、案件（外鍵定義另存在 docs/DATABASE.md 與備份檔）
    for r in select conname from pg_constraint where conrelid = ('public.' || t)::regclass and contype = 'f' loop
      execute format('alter table public.%I drop constraint %I', t, r.conname);
    end loop;
    for r in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
      execute format('drop policy %I on public.%I', r.policyname, t);
    end loop;
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('alter table public.%I set schema archive', t);
  end loop;
end $$;

-- 10. 欄位權限：原本只有特定角色讀得到的內容，不開放直接讀取（網站一律經由 get_case_models 等函式取得，規則與原本相同）
--     cases.contacts／visit／deposit、document_versions.draft、mail_jobs.attempts
--     注意：之後這三張表新增欄位時，要另外 grant select (新欄位) to authenticated（見 docs/DATABASE.md 第 15 節）
do $$
declare t text; hide text[]; cols text;
begin
  foreach t in array array['cases','document_versions','mail_jobs'] loop
    hide := case t when 'cases' then array['contacts','visit','deposit'] when 'document_versions' then array['draft'] else array['attempts'] end;
    select string_agg(format('%I', column_name), ', ' order by ordinal_position) into cols from information_schema.columns
      where table_schema = 'public' and table_name = t and column_name <> all(hide);
    execute format('revoke select on public.%I from authenticated, anon', t);
    execute format('grant select (%s) on public.%I to authenticated', cols, t);
  end loop;
end $$;

-- 11. 新函式的執行權限：只給登入使用者（與其他 RPC 相同）
revoke execute on function public.dx_history(uuid[]), public.get_review_draft(uuid, int), public.active_hospitals(), public.catalog_parts(),
  public.log_detail(uuid, text, boolean, jsonb), public.dx_log(uuid, text, text, text, text, text), public.doc_last_return_v(uuid), public.assign_from_log() from public, anon;
grant execute on function public.dx_history(uuid[]), public.get_review_draft(uuid, int), public.catalog_parts() to authenticated, service_role;
-- 合作醫院清單：申請表（登入後）與機構設定頁使用；未登入的頁面不需要
grant execute on function public.active_hospitals() to authenticated, service_role;
-- 內部用（只由其他 security definer 函式呼叫）：不開放給網站直接呼叫
revoke execute on function public.log_detail(uuid, text, boolean, jsonb), public.dx_log(uuid, text, text, text, text, text), public.doc_last_return_v(uuid) from authenticated;
