-- 同一位住民同時只能有一筆進行中的入住申請（2026/12/01 使用者決定：擋下）
-- 原本：同一身分證字號、資料不同 → 擋下交行政確認；資料相同 → 沿用住民並建立新案件（兒子、女兒可各自申請一筆）。
-- 改為：資料相同、但這位住民已有未結案的案件 → 不建立，提示申請人（不透露別人的申請編號與身分）。案件結案後可以重新申請。
-- 1. create_application：內容取自線上目前的定義，只加入上述檢查。
-- 2. 資料庫保險：同一位住民最多一筆未結案的案件（兩人同時送出也只會成立一筆；後到的人收到資料庫錯誤，畫面顯示「送出失敗」）。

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
  if v_nid !~ '^[A-Z][12A-D89]\d{8}$' then raise exception '身分證字號格式不正確，請確認（英文字母大寫＋9 位數字）' using errcode = '22023'; end if;
  if p_birth is null or p_birth > current_date then raise exception '請填寫預計入住者出生日期' using errcode = '22023'; end if;
  if p_admit is null then raise exception '請填寫預計入住日期' using errcode = '22023'; end if;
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

create unique index cases_one_open_per_resident on public.cases (resident_id) where closed_at is null;
