-- 輸入防護與多裝置（2026/12/07 情境測試發現的 4 個小缺口，使用者決定改善）
--
-- 1. 文字長度上限：使用者會輸入的文字欄位加 CHECK 限制（名稱都以 _len 結尾，畫面依此顯示「內容太長」）。
--    上限刻意寬鬆，只為了擋住亂填（實測 10 萬字姓名、20 萬字習慣卡都會被收下），一般使用碰不到；
--    原型只有習慣卡欄位有上限（畫面 maxlength 60／120），其他欄位原型沒有規定。
--    建立前已量過雲端測試資料庫現有資料，最長的是核對草稿約 2,400 字，都在上限內。
-- 2. 入住申請的預計入住日不能早於今天：原型申請表的日期欄有 min=今天（但表單不檢查），這裡在資料庫補上。
--    行政修改入住日（update_admit、confirm_case）原型沒有這個限制，不改。
-- 3. 改密碼／重設密碼後讓其他裝置失效：revoke_user_sessions 刪除該帳號全部登入（只給 service role，管理員重設臨時密碼的 Edge Function 使用）。
--    使用者自己改密碼時由畫面呼叫 signOut({ scope: 'others' })，不需要資料庫函式。
-- 4. 兩台裝置同時改同一份草稿：習慣卡分區、護理核對草稿加 p_expect（畫面載入時看到的最後修改時間），
--    不一致代表別的裝置或分頁已經存過，擋下並請使用者重新整理，不再默默蓋掉。
--    p_expect 為 null（舊呼叫方式）時不檢查；'-infinity' 代表「載入時還沒有草稿」。

-- ===================== 1. 文字長度上限 =====================
alter table public.profiles            add constraint profiles_name_len        check (char_length(name) <= 100),
                                       add constraint profiles_phone_len       check (char_length(phone) <= 30);
alter table public.residents           add constraint residents_name_len       check (char_length(name) <= 100),
                                       add constraint residents_chart_no_len   check (char_length(chart_no) <= 50);
alter table public.cases               add constraint cases_hospital_len       check (char_length(hospital) <= 100),
                                       add constraint cases_closed_reason_len  check (char_length(closed_reason) <= 2100);
alter table public.consents            add constraint consents_signer_name_len check (char_length(signer_name) <= 100);
alter table public.contacts            add constraint contacts_name_len        check (char_length(name) <= 100),
                                       add constraint contacts_rel_len         check (char_length(rel) <= 30),
                                       add constraint contacts_phone_len       check (char_length(phone) <= 30);
alter table public.resident_conflicts  add constraint resident_conflicts_name_len check (char_length(submitted_name) <= 100),
                                       add constraint resident_conflicts_resolution_len check (char_length(resolution) <= 2000);
alter table public.org_settings        add constraint org_settings_name_len    check (char_length(name) <= 100),
                                       add constraint org_settings_phone_len   check (char_length(phone) <= 30),
                                       add constraint org_settings_hours_len   check (char_length(hours) <= 100);
alter table public.partner_hospitals   add constraint partner_hospitals_name_len check (char_length(name) <= 100);
-- 說明、原因、備註（最多 2,000 字）
alter table public.case_assignments    add constraint case_assignments_reason_len check (char_length(reason) <= 2000);
alter table public.document_returns    add constraint document_returns_reason_len check (char_length(reason) <= 2000),
                                       add constraint document_returns_note_len check (char_length(note_for_family) <= 2000);
alter table public.document_requests   add constraint document_requests_reason_len check (char_length(reason) <= 2000),
                                       add constraint document_requests_note_len check (char_length(note) <= 2000);
alter table public.document_need_changes add constraint document_need_changes_note_len check (char_length(note) <= 2000);
alter table public.document_need_asks  add constraint document_need_asks_note_len check (char_length(note) <= 2000);
alter table public.document_versions   add constraint document_versions_note_len check (char_length(note) <= 2000),
                                       add constraint document_versions_id_note_len check (char_length(id_note) <= 2000),
                                       add constraint document_versions_supp_note_len check (char_length(supp_note) <= 2000);
alter table public.diagnoses           add constraint diagnoses_text_len       check (char_length(text) <= 1000),
                                       add constraint diagnoses_reason_len     check (char_length(reason) <= 2000);
alter table public.diagnosis_changes   add constraint diagnosis_changes_reason_len check (char_length(reason) <= 2000);
alter table public.medical_facts       add constraint medical_facts_value_len  check (char_length(value) <= 5000);
alter table public.assessments         add constraint assessments_coord_note_len check (char_length(coord_note) <= 2000);
alter table public.case_visits         add constraint case_visits_note_len     check (char_length(note) <= 2000);
alter table public.case_deposits       add constraint case_deposits_note_len   check (char_length(note) <= 2000);
alter table public.retention_holds     add constraint retention_holds_note_len check (char_length(note) <= 2000);
-- 整份草稿或內容（JSON 轉成文字後的長度）：習慣卡約 30 個欄位、每欄畫面上限 60～120 字，3 萬字已非常寬鬆；
-- 護理核對草稿含 AI 辨識原文，給 30 萬字；照顧摘要卡 10 萬字
alter table public.habit_cards         add constraint habit_cards_draft_len    check (char_length(draft::text) <= 30000);
alter table public.habit_submissions   add constraint habit_submissions_data_len check (char_length(data::text) <= 30000);
alter table public.review_drafts       add constraint review_drafts_data_len   check (char_length(data::text) <= 300000);
alter table public.care_cards          add constraint care_cards_content_len   check (char_length(content::text) <= 100000),
                                       add constraint care_cards_basis_len     check (char_length(basis::text) <= 100000);

-- ===================== 2. 入住申請：預計入住日不能早於今天 =====================
-- 內容與 migrations/…000037 相同，只多「p_admit < 今天」與姓名長度的友善訊息（其餘檢查由上面的 CHECK 兜底）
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
  if v_nid !~ '^[A-Z][12A-D89]\d{8}$' then raise exception '身分證字號格式不正確，請確認（英文字母大寫＋9 位數字）' using errcode = '22023'; end if;
  if p_birth is null or p_birth > current_date then raise exception '請填寫預計入住者出生日期' using errcode = '22023'; end if;
  if p_admit is null then raise exception '請填寫預計入住日期' using errcode = '22023'; end if;
  /* 2026/12/07：原型申請表日期欄 min=今天；以台灣日期判斷 */
  if p_admit < public.today_tw() then raise exception '預計入住日期不能早於今天' using errcode = '22023'; end if;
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

-- ===================== 3. 作廢某個帳號的全部登入（管理員重設臨時密碼後使用） =====================
-- 刪除 auth.sessions 會一併刪除該登入的 refresh token；其他裝置下次開頁面時（js/auth.js 向伺服器確認登入）就會回到登入頁。
create or replace function public.revoke_user_sessions(p_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  delete from auth.sessions where user_id = p_id;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.revoke_user_sessions(uuid) from public, anon, authenticated;
grant execute on function public.revoke_user_sessions(uuid) to service_role;

-- ===================== 4. 草稿衝突檢查 =====================
-- 4a. 習慣卡分區：p_expect＝畫面載入時這一區的最後儲存時間（還沒存過傳 '-infinity'）
drop function public.save_habit_section(uuid, text, jsonb);
CREATE FUNCTION public.save_habit_section(p_case uuid, p_sec text, p_vals jsonb, p_expect timestamptz default null)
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
revoke execute on function public.save_habit_section(uuid, text, jsonb, timestamptz) from public, anon;
grant execute on function public.save_habit_section(uuid, text, jsonb, timestamptz) to authenticated;

-- 4b. 護理核對草稿：p_expect＝載入或上次儲存回傳的時間（還沒有草稿傳 '-infinity'）
drop function public.save_review_draft(uuid, int, jsonb);
CREATE FUNCTION public.save_review_draft(p_doc uuid, p_v integer, p_data jsonb, p_expect timestamptz default null)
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
revoke execute on function public.save_review_draft(uuid, int, jsonb, timestamptz) from public, anon;
grant execute on function public.save_review_draft(uuid, int, jsonb, timestamptz) to authenticated;
