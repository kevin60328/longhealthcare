-- 2026/12/12 角色情境測試報告第 20 項的其餘兩點（報告裡不需要客戶決定的建議）：延長保存期限至少到明天；原因選「其他」時說明必填。
-- 內容與 000046 的 add_retention_hold 相同（含最長 10 年），只改期限下限並加說明必填。

create or replace function public.add_retention_hold(p_case uuid, p_type text, p_note text, p_until date) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.cases;
begin
  perform public.admin_guard();
  select * into c from public.cases where id = p_case for update;
  if not found or c.closed_at is null or c.archived_at is not null then raise exception '案件狀態已改變' using errcode = 'P0001'; end if;
  if p_type not in ('法定保存義務','爭議處理中','主管機關調查','其他') then raise exception '請選擇保留原因' using errcode = '22023'; end if;
  if p_until is null then raise exception '請選擇保存期限' using errcode = '22023'; end if;
  /* 2026/12/12 報告 20：期限至少到明天（選今天等於沒有延長）；原因「其他」必須填說明 */
  if p_until <= public.today_tw() then raise exception '保存期限至少要到明天' using errcode = '22023'; end if;
  if p_type = '其他' and btrim(coalesce(p_note, '')) = '' then raise exception '保留原因選「其他」時請填寫說明' using errcode = '22023'; end if;
  /* 2026/12/12 報告 20：延長保存最長 10 年（暫定；正式年限請客戶依主管機關規定確認） */
  if p_until > public.today_tw() + interval '10 years' then raise exception '保存期限最長 10 年（到 %）', to_char(public.today_tw() + interval '10 years', 'YYYY/MM/DD') using errcode = '22023'; end if;
  insert into public.retention_holds (case_id, until, type, note, by) values (c.id, p_until, p_type, nullif(btrim(coalesce(p_note, '')), ''), auth.uid());
  perform public.log_action(c.id, '延長保存至 ' || to_char(p_until, 'YYYY/MM/DD') || '（' || p_type || '）', false);
end $$;
