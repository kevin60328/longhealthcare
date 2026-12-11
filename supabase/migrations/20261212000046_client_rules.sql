-- 2026/12/12 角色情境測試報告「請客戶決定的規則」：使用者決定照建議做（報告第 3、4、6、9、16、20 項；第 11 項民國年只改畫面；第 1 項 Turnstile、第 21 項實際入住日不做）
-- 1. 姓名（申請人帳號、預計入住者、緊急聯絡人）至少 2 個字，要有中文或英文字（報告 6；簽署人姓名已在 000045）
-- 2. 入住申請：可收年齡 18～120 歲；預計入住日 7 天後～6 個月內（報告 3、4）
-- 3. 行政修改預計入住日（確認申請、修改入住日、協調延後）不能早於今天；延後要晚於原本的日期（報告 9）。
--    000043 原本依原型不限制行政；客戶決定改為限制。補登過去的資料由系統管理員以後端處理（service role 不受限制）。
-- 4. 按「我不同意」後，申請人可以改回同意：案件重新開啟，操作紀錄保留「曾不同意」（報告 16）
-- 5. 延長保存最長 10 年（報告 20）
-- 套用前已用唯讀查詢確認既有的帳號、住民、聯絡人姓名都符合；既有住民的出生日期不檢查（只在新申請時檢查）。

-- ===================== 1. 姓名格式 =====================
create or replace function public.name_ok(p text) returns boolean
language sql immutable set search_path = '' as $$
  select char_length(btrim(coalesce(p, ''))) >= 2 and btrim(p) ~ '[A-Za-z㐀-鿿]'
$$;
grant execute on function public.name_ok(text) to authenticated, service_role;

alter table public.profiles  add constraint profiles_name_fmt  check (public.name_ok(name));
alter table public.residents add constraint residents_name_fmt check (public.name_ok(name));
alter table public.contacts  add constraint contacts_name_fmt  check (public.name_ok(name));

-- ===================== 2. 入住申請（內容與 000043 相同，只加姓名、年齡、入住日範圍） =====================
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

-- ===================== 3. 行政修改預計入住日不能早於今天 =====================
-- 用觸發器一次涵蓋 confirm_case、update_admit、coordinate（延期）三個入口；日期沒變（例如確認申請時沿用原日期）不檢查。
-- 只限制登入的使用者（authenticated）；後端程式（service role）補登或重置測試資料不受限制。
create or replace function public.cases_admit_guard() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.planned_admit is distinct from old.planned_admit and new.planned_admit < public.today_tw()
     and coalesce(auth.role(), '') = 'authenticated' then
    raise exception '預計入住日不能早於今天。補登過去的入住資料請聯絡系統管理員' using errcode = '22023';
  end if;
  return new;
end $$;
create trigger cases_admit_guard before update of planned_admit on public.cases
  for each row execute function public.cases_admit_guard();

-- 協調「延後」：內容與 000038 相同，只加「要晚於目前的預計入住日」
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
    /* 2026/12/12 報告 9：「延後」的日期要晚於目前的預計入住日 */
    if c.planned_admit is not null and p_date <= c.planned_admit then raise exception '延後的日期要晚於目前的預計入住日（%）', to_char(c.planned_admit, 'YYYY/MM/DD') using errcode = '22023'; end if;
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

-- ===================== 4. 不同意後改回同意 =====================
-- 只限申請人自己、案件因「不同意」結案、還沒有任何同意書、尚未封存；同一位住民已有其他進行中的申請時不能重新開啟。
-- 重新開啟後回到「待簽署同意書」，原本的不同意紀錄保留在操作紀錄（操作紀錄不可修改）。
create or replace function public.reopen_declined(p_case uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.cases := public.family_case_for_update(p_case);
begin
  if c.closed_type is distinct from '不同意' or c.closed_at is null or c.archived_at is not null
     or exists (select 1 from public.consents where case_id = c.id) then
    raise exception '這個申請目前不能改回同意' using errcode = 'P0001'; end if;
  if exists (select 1 from public.cases where resident_id = c.resident_id and closed_at is null and id <> c.id) then
    raise exception '這位住民已有其他處理中的入住申請，不能重新開啟這一筆。如有疑問請聯絡本中心' using errcode = 'P0001'; end if;
  update public.cases set closed_at = null, closed_by = null, closed_title = null, closed_text = null, closed_reason = null, closed_type = null,
    updated_at = now() where id = c.id;
  perform public.log_action(c.id, '申請人改回同意：撤銷 ' || to_char(c.closed_at at time zone 'Asia/Taipei', 'YYYY/MM/DD HH24:MI')
    || ' 的「不同意」，案件重新開啟，等待簽署個人資料同意書');
end $$;
revoke execute on function public.reopen_declined(uuid) from public, anon;
grant execute on function public.reopen_declined(uuid) to authenticated;

-- ===================== 5. 延長保存最長 10 年（內容與 000033 相同，只加上限） =====================
create or replace function public.add_retention_hold(p_case uuid, p_type text, p_note text, p_until date) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.cases;
begin
  perform public.admin_guard();
  select * into c from public.cases where id = p_case for update;
  if not found or c.closed_at is null or c.archived_at is not null then raise exception '案件狀態已改變' using errcode = 'P0001'; end if;
  if p_type not in ('法定保存義務','爭議處理中','主管機關調查','其他') then raise exception '請選擇保留原因' using errcode = '22023'; end if;
  if p_until is null or p_until < public.today_tw() then raise exception '請選擇保存期限' using errcode = '22023'; end if;
  /* 2026/12/12 報告 20：延長保存最長 10 年（暫定；正式年限請客戶依主管機關規定確認） */
  if p_until > public.today_tw() + interval '10 years' then raise exception '保存期限最長 10 年（到 %）', to_char(public.today_tw() + interval '10 years', 'YYYY/MM/DD') using errcode = '22023'; end if;
  insert into public.retention_holds (case_id, until, type, note, by) values (c.id, p_until, p_type, nullif(btrim(coalesce(p_note, '')), ''), auth.uid());
  perform public.log_action(c.id, '延長保存至 ' || to_char(p_until, 'YYYY/MM/DD') || '（' || p_type || '）', false);
end $$;
