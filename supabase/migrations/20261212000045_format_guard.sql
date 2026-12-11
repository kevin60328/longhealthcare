-- 輸入格式防護（2026/12/12 角色情境測試報告「不用客戶決定、可以直接修」的項目，使用者同意修改）
--
-- 畫面已經先檢查；這裡是資料庫端的最後一道關卡，擋住繞過畫面直接送資料的情況。
-- 限制名稱都以 _fmt 結尾，畫面（js/ui.js errText）依此顯示「格式不正確」，不顯示英文技術訊息。
-- 建立前已用唯讀查詢確認雲端測試資料庫的既有資料全部符合，所以直接驗證（不用 NOT VALID）。
--
--   報告 7：簽署人真實姓名至少 2 個字，且要有中文或英文字母（「12」「!!」不能簽署同意書）
--   報告 8：緊急聯絡人電話＝手機 09 開頭 10 碼，或市話含區碼 9～10 碼；分機用 # 接在後面（例 02-2345-6789#123）
--   報告 12：機構名稱不能空白；機構電話套用同一個電話規則
--   報告 15：病歷號只能有英文、數字、減號（各醫院格式不同，不再更嚴）
--   報告 13：「不需要參訪」時參訪狀態不能是已預約或已完成；新設定或改日期的「已預約」不能早於今天

-- 電話規則：去掉 # 之後的分機，只留數字，須為 09xxxxxxxx 或 0[2-8] 開頭 9～10 碼
create or replace function public.phone_ok(p text) returns boolean
language sql immutable set search_path = '' as $$
  select regexp_replace(split_part(coalesce(p, ''), '#', 1), '[^0-9]', '', 'g') ~ '^(09[0-9]{8}|0[2-8][0-9]{7,8})$'
    and coalesce(p, '') ~ '^[0-9()#. -]+$'
$$;
grant execute on function public.phone_ok(text) to authenticated, service_role;

alter table public.consents     add constraint consents_signer_name_fmt
  check (signer_name is null or (char_length(btrim(signer_name)) >= 2 and signer_name ~ '[A-Za-z㐀-鿿]'));
alter table public.contacts     add constraint contacts_phone_fmt check (public.phone_ok(phone));
alter table public.org_settings add constraint org_settings_name_fmt check (btrim(name) <> ''),
                                add constraint org_settings_phone_fmt check (public.phone_ok(phone));
alter table public.residents    add constraint residents_chart_no_fmt check (chart_no is null or chart_no ~ '^[A-Za-z0-9-]*$');
alter table public.case_visits  add constraint case_visits_need_status_fmt check (not (needed = '不需要' and status in ('已預約', '已完成')));

-- 參訪：沿用 migrations/…000014 的 save_visit，只加兩個檢查（標「2026/12/12」的兩行）。
-- 日期只在「新設定為已預約」或「改了日期」時檢查：已預約的日期過了以後，行政只改保證金也不會被擋。
create or replace function public.save_visit(p_case uuid, p_needed text, p_status text, p_date date, p_time time, p_note text,
  p_dep_app text, p_dep_status text, p_dep_note text) returns void
language plpgsql security definer set search_path = '' as $$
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
end $$;
