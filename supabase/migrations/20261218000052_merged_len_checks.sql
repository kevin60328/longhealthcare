/* 20261218000052：合併後欄位的長度上限改回獨立的 _len 限制（2026/12/18，資料表合併方案 B 的補正）
 * 用途：前端（js/ui.js errText）看錯誤訊息裡的限制名稱：結尾 _len → 「輸入的文字太長」，結尾 _fmt → 「格式不正確」。
 *       合併前各表的長度上限都是獨立的 *_len 限制；000048 把長度併進 *_fmt 的檢查裡，畫面就變成顯示「格式不正確」
 *       （E2E writes/multi-device「文字超過資料庫上限」測試發現）。這裡把長度從 *_fmt 拿出來，另外加 *_len 限制，
 *       上限數字與合併前相同：聯絡人姓名 100、電話 30、關係 30；合作醫院名稱 100；各種備註、原因 2000；核對草稿 300000。
 * 用法：npm run db:push。 */

-- 1. 共用：JSONB 陣列每一筆（或物件本身）的某個文字欄位不超過 n 字；沒有值算通過
create or replace function public.jsonb_text_len_ok(p jsonb, k text, n int) returns boolean language sql immutable set search_path to '' as $$
  select case jsonb_typeof(p)
    when 'array' then not exists (select 1 from jsonb_array_elements(p) x where jsonb_typeof(x) = 'object' and char_length(coalesce(x->>k, '')) > n)
    when 'object' then char_length(coalesce(p->>k, '')) <= n
    else true end
$$;
revoke execute on function public.jsonb_text_len_ok(jsonb, text, int) from public, anon;

-- 2. 格式檢查函式拿掉長度（長度改由下面的 _len 限制檢查；其他條件不變）
create or replace function public.contacts_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 緊急聯絡人：最多 2 位；姓名、電話格式與原 contacts 的 CHECK 相同（name_ok、phone_ok）；長度見 cases_contacts_len
  select coalesce((jsonb_typeof(p) = 'array' and jsonb_array_length(p) <= 2 and not exists (select 1 from jsonb_array_elements(p) x
    where jsonb_typeof(x) <> 'object' or coalesce(x->>'name', '') = '' or coalesce(x->>'phone', '') = '' or not public.name_ok(x->>'name')
      or not public.phone_ok(x->>'phone'))), false)
$$;
create or replace function public.visit_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 參訪：與原 case_visits 的 CHECK 相同；備註長度見 cases_visit_len
  select p is null or coalesce((jsonb_typeof(p) = 'object'
    and p->>'needed' in ('未確認','需要','不需要') and p->>'status' in ('未安排','已預約','已完成','已取消')
    and not (p->>'needed' = '不需要' and p->>'status' in ('已預約','已完成'))
    and (p->>'status' <> '已預約' or p->>'visit_date' is not null)
    and ((p->>'status' = '已完成') = (p->>'done_at' is not null))
    and p->>'updated_by' is not null), false)
$$;
create or replace function public.deposit_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 保證金：與原 case_deposits 的 CHECK 相同；備註長度見 cases_deposit_len
  select p is null or coalesce((jsonb_typeof(p) = 'object'
    and p->>'applicable' in ('未確認','適用','不適用') and p->>'status' in ('未確認','待繳納','已登錄繳納紀錄','不適用')
    and not (p->>'applicable' = '不適用' and p->>'status' in ('待繳納','已登錄繳納紀錄'))
    and p->>'updated_by' is not null), false)
$$;
create or replace function public.partners_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 合作醫院：[{name, sort, active}]，名稱必填、不重複（原 partner_hospitals 的 UNIQUE）；長度見 org_settings_partners_len
  select coalesce((jsonb_typeof(p) = 'array'
    and not exists (select 1 from jsonb_array_elements(p) x where coalesce(btrim(x->>'name'), '') = '' or jsonb_typeof(x->'active') is distinct from 'boolean')
    and (select count(*) = count(distinct x->>'name') from jsonb_array_elements(p) x)), false)
$$;
create or replace function public.habit_reviews_ok(p jsonb) returns boolean language sql immutable set search_path to '' as $$
  -- 習慣卡審核紀錄：狀態與原 habit_reviews 的 CHECK 相同；備註長度見 habit_submissions_reviews_len
  select coalesce((jsonb_typeof(p) = 'array' and not exists (select 1 from jsonb_array_elements(p) x
    where coalesce(x->>'state', '') not in ('待審核','有疑義／待確認','審核完成','資料已變更，需重新確認','護理已閱')
      or x->>'reviewed_by' is null or x->>'reviewed_at' is null)), false)
$$;

-- 3. 長度限制（名稱以 _len 結尾）
alter table public.cases add constraint cases_contacts_len check (public.jsonb_text_len_ok(contacts, 'name', 100)
    and public.jsonb_text_len_ok(contacts, 'phone', 30) and public.jsonb_text_len_ok(contacts, 'rel', 30)),
  add constraint cases_visit_len check (public.jsonb_text_len_ok(visit, 'note', 2000)),
  add constraint cases_deposit_len check (public.jsonb_text_len_ok(deposit, 'note', 2000));
alter table public.org_settings add constraint org_settings_partners_len check (public.jsonb_text_len_ok(partners, 'name', 100));
alter table public.habit_submissions add constraint habit_submissions_reviews_len check (public.jsonb_text_len_ok(reviews, 'note', 2000));

alter table public.document_versions drop constraint document_versions_draft_fmt,
  add constraint document_versions_draft_fmt check (draft is null or (jsonb_typeof(draft->'data') = 'object' and draft->>'updated_by' is not null
    and draft->>'updated_at' is not null)),
  add constraint document_versions_draft_len check (draft is null or char_length((draft->'data')::text) <= 300000);

alter table public.document_events drop constraint document_events_note_check,
  add constraint document_events_note_len check (char_length(note) <= 2000),
  drop constraint document_events_return_reason,
  add constraint document_events_return_reason check (kind <> '退回' or (by is not null and coalesce(detail->>'reason', '') <> '')),
  add constraint document_events_reason_len check (char_length(coalesce(detail->>'reason', '')) <= 2000);

alter table public.audit_logs drop constraint audit_logs_detail_fmt,
  add constraint audit_logs_detail_fmt check (detail is null or (jsonb_typeof(detail) = 'object'
    and (detail->>'type' <> '分配' or (detail->>'nurse_id' is not null and (detail->>'from_nurse_id' is null or coalesce(btrim(detail->>'reason'), '') <> '')))
    and (detail->>'type' <> '診斷' or (detail->>'diagnosis_id' is not null and detail->>'to_status' is not null)))),
  add constraint audit_logs_detail_len check (char_length(coalesce(detail->>'reason', '')) <= 2000);
