/* 20261219000053：習慣卡草稿 habit_cards 併入 cases（2026/12/19 使用者決定，資料表 24 → 23 張）
 * 用途：habit_cards 和案件一對一（一個案件最多一張草稿），跟 000048 併入 cases 的參訪、保證金同一種情況。
 *       改成 cases 的 5 個欄位：habit_draft（草稿內容；空白＝還沒填過）、habit_rev（第幾次修改）、habit_updated_at、habit_updated_by（外鍵）、
 *       habit_sections（各區最後修改，原 habit_cards.sections）。
 *       get_case_models 回傳的 habit_draft、habit_sections 格式不變，前端不用改。
 *       權限：cases 已改成逐欄授權（000048），新欄位沒有授權給網站，只能經由 get_case_models（只回給該案申請人，與原 habit_cards_read 相同）。
 *       舊表移到 archive（資料保留；退回方式見 docs/DATABASE.md 第 15 節）。
 * 用法：npm run db:push。 */

-- 1. 新欄位（限制與原 habit_cards 相同：草稿 30000 字、分區只能 A～G）
alter table public.cases add column habit_draft jsonb, add column habit_rev int, add column habit_updated_at timestamptz,
  add column habit_updated_by uuid references public.profiles(id), add column habit_sections jsonb not null default '{}',
  add constraint cases_habit_draft_len check (char_length(habit_draft::text) <= 30000),
  add constraint cases_habit_fmt check ((habit_draft is null) = (habit_rev is null)),
  add constraint cases_habit_sections_fmt check (public.habit_sections_ok(habit_sections));
create index cases_habit_updated_by_idx on public.cases (habit_updated_by);

-- 2. 搬資料
update public.cases c set habit_draft = h.draft, habit_rev = h.draft_rev, habit_updated_at = h.draft_updated_at, habit_updated_by = h.draft_updated_by,
  habit_sections = h.sections from public.habit_cards h where h.case_id = c.id;

-- 3. 改寫用到 habit_cards 的 3 個函式（名稱、參數、回傳格式不變）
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
    cur := (c.habit_sections->p_sec->>'updated_at')::timestamptz;   -- 2026/12/19：c 已由 family_case_for_update 鎖定讀出
    if coalesce(cur, '-infinity'::timestamptz) <> p_expect then
      raise exception '這一區已在其他裝置或分頁儲存過，請重新整理頁面，確認最新內容後再修改' using errcode = 'P0001'; end if;
  end if;
  /* 2026/12/19：習慣卡草稿與各區最後修改改存 cases.habit_*（原 habit_cards；第一次儲存時 habit_draft 由空白變成有內容） */
  update public.cases set habit_draft = coalesce(habit_draft, '{}'::jsonb) || p_vals, habit_rev = coalesce(habit_rev, 0) + 1, habit_updated_at = now(), habit_updated_by = auth.uid(),
    habit_sections = habit_sections || jsonb_build_object(p_sec, jsonb_build_object('updated_at', now(), 'updated_by', auth.uid()))
  where id = c.id returning habit_rev into rev;
  perform public.log_action(c.id, '申請人更新生活與照護習慣卡：' || p_sec || '. ' || title || '（第 ' || rev || ' 次修改）');
  return rev;
end $function$;

CREATE OR REPLACE FUNCTION public.submit_habit(p_case uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.cases := public.family_case_for_update(p_case); d jsonb; prev public.habit_submissions; n int; miss text[];
begin
  if c.closed_at is not null or public.consent_state(c.id) <> '有效' then raise exception '資料授權無效或案件已結案' using errcode = 'P0001'; end if;
  /* 2026/12/19：草稿改存 cases.habit_draft（c 已由 family_case_for_update 鎖定讀出） */
  d := public.habit_filled(c.habit_draft);
  if c.habit_draft is null or d = '{}'::jsonb then raise exception '習慣卡還是空白的，請先填寫再提交' using errcode = 'P0001'; end if;
  select array_agg(lbl) into miss from (values ('call','稱呼'), ('lang','慣用語言'), ('hearing','聽力狀況'), ('famAllergy','過敏'),
      ('adl_walk','日常活動：行走'), ('adl_transfer','日常活動：移位'), ('adl_toilet','日常活動：如廁'), ('adl_bath','日常活動：洗澡'), ('adl_eat','日常活動：進食'), ('adl_swallow','日常活動：吞嚥')) r(k, lbl)
    where not (d ? r.k or (r.k = 'lang' and d ? 'langOther'));
  if miss is not null then raise exception '還有必填欄位未填：%。不確定可以選「不清楚」或填「無」。', array_to_string(miss, '、') using errcode = 'P0001'; end if;
  select * into prev from public.habit_submissions where case_id = c.id order by rev desc limit 1;
  if prev.case_id is not null and public.habit_filled(prev.data) = d then raise exception '內容和上次提交相同，不需要重新提交' using errcode = 'P0001'; end if;
  n := coalesce(prev.n, 0) + 1;
  insert into public.habit_submissions (case_id, rev, n, data, submitted_by, submitted_at) values (c.id, c.habit_rev, n, c.habit_draft, auth.uid(), now());
  perform public.log_action(c.id, '申請人正式提交生活與照護習慣卡（第 ' || n || ' 次提交）');
  return n;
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

-- 4. 舊表移到 archive（拿掉外鍵、讀取規則與 API 權限，資料保留）
do $$
declare r record;
begin
  for r in select conname from pg_constraint where conrelid = 'public.habit_cards'::regclass and contype = 'f' loop
    execute format('alter table public.habit_cards drop constraint %I', r.conname);
  end loop;
end $$;
drop policy habit_cards_read on public.habit_cards;
revoke all on public.habit_cards from anon, authenticated;
alter table public.habit_cards set schema archive;
