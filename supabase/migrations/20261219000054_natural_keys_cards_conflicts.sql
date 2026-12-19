/* 20261219000054：照顧摘要卡、住民身分待確認改用有意義的主鍵（2026/12/19 使用者決定；docs/DATABASE.md 第 13、15 節）
 * 用途：兩張表本來就有唯一的欄位組合，另外的流水號 id 是多餘的：
 *   - care_cards：主鍵 id → （case_id, v）＝「案件＋第幾版」，和 document_versions 一樣；
 *     care_card_caregivers 跟著改成（case_id, v, caregiver_id），外鍵（case_id, v）→ care_cards。
 *     is_caregiver_of 參數改為（案件, 版本）；get_case_models、case_cards、my_care_card 的回傳拿掉 id（前端沒有用到）。
 *   - resident_conflicts：主鍵 id → （family_id, apply_token）＝「申請人＋這次申請的代碼」（原本就是唯一）。
 *     resolve_resident_conflict 參數由 p_id 改為 p_family、p_token（前端 dashboard.js 跟著改）。
 * 用法：npm run db:push。 */

-- 1. 摘要卡：先拿掉用到 id 的讀取規則與函式
drop policy care_cards_read on public.care_cards;
drop policy care_card_caregivers_read on public.care_card_caregivers;
drop function public.is_caregiver_of(uuid);

-- 2. 開放對象表加上（案件, 版本），由舊的 card_id 對回
alter table public.care_card_caregivers add column case_id uuid, add column v int;
update public.care_card_caregivers g set case_id = k.case_id, v = k.v from public.care_cards k where k.id = g.card_id;
alter table public.care_card_caregivers drop constraint care_card_caregivers_card_id_fkey, drop constraint care_card_caregivers_pkey,
  alter column case_id set not null, alter column v set not null, drop column card_id;

-- 3. 摘要卡主鍵改成（案件, 版本），拿掉 id
alter table public.care_cards drop constraint care_cards_pkey, drop constraint care_cards_case_id_v_key, add primary key (case_id, v), drop column id;
alter table public.care_card_caregivers add primary key (case_id, v, caregiver_id),
  add constraint care_card_caregivers_card_fk foreign key (case_id, v) references public.care_cards (case_id, v) on delete cascade;

-- 4. 讀取規則（內容與原本相同，只是改用案件＋版本）
create or replace function public.is_caregiver_of(p_case uuid, p_v int) returns boolean language sql stable security definer set search_path to '' as $$
  select public.auth_role() = 'care' and exists (
    select 1 from public.care_cards k join public.care_card_caregivers g on g.case_id = k.case_id and g.v = k.v
    where k.case_id = p_case and k.v = p_v and k.status = '已開放' and g.caregiver_id = auth.uid())
$$;
revoke execute on function public.is_caregiver_of(uuid, int) from public, anon;
grant execute on function public.is_caregiver_of(uuid, int) to authenticated, service_role;
create policy care_cards_read on public.care_cards for select using (public.is_case_nurse(case_id) or public.auth_role() = 'staff' or public.is_caregiver_of(case_id, v));
create policy care_card_caregivers_read on public.care_card_caregivers for select using (
  (caregiver_id = auth.uid() and public.auth_role() = 'care') or public.is_case_nurse(case_id) or public.auth_role() = 'staff');

-- 5. 改寫用到摘要卡 id 的函式（名稱、參數不變）
CREATE OR REPLACE FUNCTION public.case_cards(p_case uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not public.is_case_nurse(p_case) then raise exception '只有主責護理師可以查看摘要卡內容' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('v', k.v, 'status', k.status, 'content', k.content, 'opened_by', k.opened_by, 'opened_at', k.opened_at,
      'end_at', k.end_at, 'end_note', k.end_note, 'caregivers', (select coalesce(jsonb_agg(g.caregiver_id), '[]') from public.care_card_caregivers g where g.case_id = k.case_id and g.v = k.v)) order by k.v), '[]')
    from public.care_cards k where k.case_id = p_case);
end $function$;

CREATE OR REPLACE FUNCTION public.my_care_card(p_user uuid, p_case uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select jsonb_build_object('v', k.v, 'status', k.status, 'content', case when k.status = '已開放' then k.content end,
      'opened_at', k.opened_at, 'opened_by_name', (select name from public.profiles where id = k.opened_by), 'end_at', k.end_at, 'end_note', k.end_note,
      'patient_name', rs.name, 'planned_admit', c.planned_admit)
  from public.care_cards k join public.cases c on c.id = k.case_id join public.residents rs on rs.id = c.resident_id
  where k.case_id = p_case and k.status in ('已開放','已停用') and c.closed_at is null and c.archived_at is null
    and exists (select 1 from public.care_card_caregivers g where g.case_id = k.case_id and g.v = k.v and g.caregiver_id = p_user)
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
  join public.care_card_caregivers g on g.case_id = k.case_id and g.v = k.v and g.caregiver_id = auth.uid()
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
declare c public.cases := public.nurse_case_for_update(p_case); dr public.care_cards; cur public.care_cards; nv int; names text;
begin
  if not public.card_allowed(c) then raise exception '案件尚未符合開放條件（需已簽約、評估通過、必要文件確認符合、診斷已同步、習慣卡初審完成，且授權有效）' using errcode = 'P0001'; end if;
  perform public.check_caregivers(p_caregivers);
  if jsonb_typeof(p_content) <> 'object' or jsonb_typeof(p_basis) <> 'object' then raise exception '摘要卡內容不完整' using errcode = '22023'; end if;
  select * into cur from public.care_cards where case_id = c.id and status in ('已開放','已停用') order by v desc limit 1;
  select * into dr from public.care_cards where case_id = c.id and status = '草稿' order by v desc limit 1;
  if p_draft_v is null then
    /* 第一次開放：不能已經有開放或停用中的卡（那要用修訂） */
    if cur.v is not null or dr.v is not null then raise exception '摘要卡已被其他人修改，請重新開啟' using errcode = 'P0001'; end if;
    nv := coalesce((select max(v) from public.care_cards where case_id = c.id), 0) + 1;
    insert into public.care_cards (case_id, v, status, content, basis, review, opened_by, opened_at, updated_by)
      values (c.id, nv, '已開放', p_content, p_basis, jsonb_build_object('state', '有效', 'fields', '[]'::jsonb), auth.uid(), now(), auth.uid());
  else
    if dr.v is null or dr.v <> p_draft_v then raise exception '摘要卡已被其他人修改，請重新開啟' using errcode = 'P0001'; end if;
    nv := dr.v;
    /* 新版開放與舊版取代在同一個交易內完成 */
    if cur.v is not null then
      update public.care_cards set status = '已取代', end_at = now(), end_note = '由第 ' || nv || ' 版取代', updated_by = auth.uid(), updated_at = now() where case_id = c.id and v = cur.v;
    end if;
    update public.care_cards set status = '已開放', content = p_content, basis = p_basis, review = jsonb_build_object('state', '有效', 'fields', '[]'::jsonb),
      opened_by = auth.uid(), opened_at = now(), updated_by = auth.uid(), updated_at = now() where case_id = c.id and v = dr.v;
    delete from public.care_card_caregivers where case_id = c.id and v = nv;
  end if;
  insert into public.care_card_caregivers (case_id, v, caregiver_id) select c.id, nv, x from unnest(p_caregivers) x;   -- 2026/12/19：主鍵改為（案件, 版本）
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
declare c public.cases := public.nurse_case_for_update(p_case); cur public.care_cards; nv int;
begin
  if not public.case_can_process(c) then raise exception '目前不能建立新版本' using errcode = 'P0001'; end if;
  select * into cur from public.care_cards where case_id = c.id and status in ('已開放','已停用') order by v desc limit 1;
  if cur.v is null or cur.v <> p_expect_v or exists (select 1 from public.care_cards where case_id = c.id and status = '草稿') then
    raise exception '摘要卡已被其他人修改，請重新整理' using errcode = 'P0001'; end if;
  nv := cur.v + 1;
  insert into public.care_cards (case_id, v, status, content, basis, updated_by) values (c.id, nv, '草稿', coalesce(p_content, '{}'), '{}', auth.uid());
  insert into public.care_card_caregivers (case_id, v, caregiver_id) select c.id, nv, g.caregiver_id from public.care_card_caregivers g where g.case_id = c.id and g.v = cur.v;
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
  if k.v is null then raise exception '摘要卡目前不是停用狀態' using errcode = 'P0001'; end if;
  update public.care_cards set status = '已開放', end_at = null, end_note = null, updated_by = auth.uid(), updated_at = now() where case_id = k.case_id and v = k.v;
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
  if k.v is null then raise exception '摘要卡目前不是停用狀態' using errcode = 'P0001'; end if;
  update public.care_cards set status = '已開放', end_at = null, end_note = null, updated_by = p_by, updated_at = now() where case_id = k.case_id and v = k.v;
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
  if k.v is null then raise exception '摘要卡目前不是開放狀態' using errcode = 'P0001'; end if;
  update public.care_cards set status = '已停用', end_at = now(), end_note = n, updated_by = auth.uid(), updated_at = now() where case_id = k.case_id and v = k.v;
  perform public.log_action(c.id, '停用照顧摘要卡第 ' || k.v || ' 版：' || n, false);
end $function$;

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
      'case', to_jsonb(c) - 'contacts' - 'visit' - 'deposit' - 'habit_draft' - 'habit_rev' - 'habit_updated_at' - 'habit_updated_by' - 'habit_sections',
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
      'habit_draft', case when public.is_family_of(c.id) then (case when c.habit_draft is not null then jsonb_build_object('case_id', c.id, 'draft', c.habit_draft, 'draft_rev', c.habit_rev,
        'draft_updated_at', c.habit_updated_at, 'draft_updated_by', c.habit_updated_by) end) end,
      'habit_sections', case when public.is_family_of(c.id) then (select coalesce(jsonb_agg(jsonb_build_object('case_id', c.id, 'sec', e.key, 'updated_at', e.value->>'updated_at', 'updated_by', e.value->>'updated_by')), '[]')
        from jsonb_each(c.habit_sections) e) else '[]' end,
      'apply_mail', case when v.is_full then (select jsonb_build_object('status', j.status, 'to_email', j.to_email, 'created_at', j.created_at,
          'attempts', jsonb_array_length(j.attempts)) from public.mail_jobs j where j.id = 'apply_' || c.id) end,
      'req_mails', case when v.is_full then public.req_mails_json(c.id) else '[]' end,
      'habit_submissions', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(s) - 'reviews' order by s.rev), '[]') from public.habit_submissions s where s.case_id = c.id) else '[]' end,
      'habit_reviews', case when v.is_full then (select coalesce(jsonb_agg(h || jsonb_build_object('id', h->'seq', 'case_id', s.case_id, 'rev', s.rev)
          order by (h->>'reviewed_at')::timestamptz, (h->>'seq')::bigint), '[]') from public.habit_submissions s, jsonb_array_elements(s.reviews) h where s.case_id = c.id) else '[]' end,
      'assessments', case when v.is_full then (select coalesce(jsonb_agg(to_jsonb(a) order by a.at, a.id), '[]') from public.assessments a where a.case_id = c.id) else '[]' end,
      'cards', case when v.is_full then (select coalesce(jsonb_agg(jsonb_build_object('v', k.v, 'status', k.status, 'basis', k.basis, 'opened_by', k.opened_by, 'opened_at', k.opened_at,
          'end_at', k.end_at, 'end_note', k.end_note, 'call', k.content->>'call',
          'caregivers', (select coalesce(jsonb_agg(g.caregiver_id), '[]') from public.care_card_caregivers g where g.case_id = k.case_id and g.v = k.v)) order by k.v), '[]')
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

-- 6. 住民身分待確認：主鍵改成（申請人, 申請代碼），拿掉 id
alter table public.resident_conflicts drop constraint resident_conflicts_pkey, drop constraint resident_conflicts_family_id_apply_token_key,
  add primary key (family_id, apply_token), drop column id;
drop function public.resolve_resident_conflict(bigint, text);
CREATE OR REPLACE FUNCTION public.resolve_resident_conflict(p_family uuid, p_token text, p_resolution text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r public.resident_conflicts; note text := btrim(coalesce(p_resolution, ''));
begin
  if public.auth_role() is distinct from 'staff' then raise exception '只有行政可以處理' using errcode = '42501'; end if;
  if note = '' then raise exception '請填寫處理說明（例如已電話確認的結果）' using errcode = '22023'; end if;
  select * into r from public.resident_conflicts where family_id = p_family and apply_token = p_token for update;
  if not found then raise exception '找不到這筆紀錄' using errcode = 'P0002'; end if;
  if r.resolved_at is not null then raise exception '這筆紀錄已經處理過了' using errcode = 'P0001'; end if;
  update public.resident_conflicts set resolved_at = now(), resolved_by = auth.uid(), resolution = note where family_id = p_family and apply_token = p_token;
  perform public.log_action(null, '處理住民資料不一致的申請（' || r.submitted_name || '）：' || note, false);
end $function$;
revoke execute on function public.resolve_resident_conflict(uuid, text, text) from public, anon;
grant execute on function public.resolve_resident_conflict(uuid, text, text) to authenticated, service_role;
