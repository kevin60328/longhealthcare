/* 20261218000049：修正 000048 的 save_contacts（2026/12/18，資料表合併方案 B 的補正）
 * 用途：000048 改寫 save_contacts 時多加了三行預先檢查（姓名、長度、電話），丟出 22023，
 *       跟合併前的行為（由資料表 CHECK 擋下，錯誤碼 23514、訊息含 _fmt）不同，前端與測試依賴舊行為。
 *       這裡重建 save_contacts，拿掉那三行，改由 cases_contacts_fmt 這個 CHECK 擋下，結果與合併前一致。
 * 用法：npm run db:push（000048 已套用到雲端測試專案，不能再改，所以用新的 migration 補正）。 */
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
  /* 2026/12/18：緊急聯絡人改存 cases.contacts（陣列順序＝主要、第二）；姓名、電話、長度由 cases_contacts_fmt 擋下（與原 contacts 表的 CHECK 相同，錯誤碼 23514） */
  for x in select * from jsonb_array_elements(p_contacts) loop
    if coalesce(btrim(x->>'name'), '') = '' then continue; end if;
    arr := arr || jsonb_build_array(jsonb_build_object('name', btrim(x->>'name'), 'rel', btrim(coalesce(x->>'rel', '')), 'phone', btrim(x->>'phone'),
      'updated_by', auth.uid(), 'updated_at', now()));
  end loop;
  update public.cases set contacts = arr where id = c.id;
  perform public.log_action(c.id, '申請人更新緊急聯絡人');
end $function$;


