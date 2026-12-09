-- 第二輪程式碼審查（2026/12/07）修正：
--   資安 R2-1：作廢登入（改密碼登出其他裝置、管理員重設臨時密碼、登出）後，舊裝置手上的「存取權杖」在過期前（約 1 小時）
--              仍能直接呼叫資料 API 讀寫資料（實測：作廢後還能送出入住申請）。
--              做法：每個資料 API 請求先檢查這個權杖所屬的登入（JWT 的 session_id）還在不在 auth.sessions；
--              檔案（Storage）的讀取與上傳規則也加同樣的檢查。Edge Functions 用 auth.getUser 驗證，本來就會擋下。
--   資安 R2-2：補上還沒有長度上限的文字欄位（多為行政、護理、管理員填寫；套用前量過雲端現有資料，最長 26 字）。

-- ===================== 1. 這次請求的登入是否還有效 =====================
-- 只檢查「已登入使用者」的請求；匿名（anon key）、後端（service role）、沒有 session_id 的權杖都不在這裡擋，交給原本的權限規則。
-- 讀不懂的 claims 也放行（不因格式問題讓整個網站無法使用），真正的權限仍由 RLS 與各 RPC 判斷。
create or replace function public.session_ok() returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare cl jsonb; sid text;
begin
  begin
    cl := nullif(current_setting('request.jwt.claims', true), '')::jsonb;
  exception when others then return true;
  end;
  if cl is null or coalesce(cl->>'role', '') <> 'authenticated' then return true; end if;
  sid := cl->>'session_id';
  if sid is null or sid !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return true; end if;
  return exists (select 1 from auth.sessions s where s.id = sid::uuid);
end $$;
revoke execute on function public.session_ok() from public;
grant execute on function public.session_ok() to anon, authenticated, service_role;

-- PostgREST 的 pre-request：每個資料 API 請求（查表、RPC）執行前先跑。
-- 登入已作廢 → 回 HTTP 401（SQLSTATE PT401 是 PostgREST 指定回應狀態碼的寫法），訊息與 js/modules/login.js 的 revoked 提示相同。
create or replace function public.check_session() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.session_ok() then
    raise exception '這台裝置的登入已失效（可能在其他裝置修改了密碼，或管理員重設了密碼），請重新登入' using errcode = 'PT401';
  end if;
end $$;
revoke execute on function public.check_session() from public;
grant execute on function public.check_session() to anon, authenticated, service_role;

alter role authenticator set pgrst.db_pre_request to 'public.check_session';
notify pgrst, 'reload config';

-- ===================== 2. 檔案（Storage）：讀取與上傳也要登入有效 =====================
-- Storage 不經過 PostgREST，pre-request 管不到，所以在規則裡加 session_ok()（其餘條件與 migrations/…000023 相同）。
drop policy if exists case_files_read on storage.objects;
drop policy if exists case_files_insert on storage.objects;
create policy case_files_read on storage.objects for select to authenticated
  using (bucket_id = 'case-files' and public.session_ok() and public.can_read_file(name));
create policy case_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'case-files' and public.session_ok() and public.can_upload_file(name));

-- ===================== 3. 其餘文字欄位的長度上限（名稱都以 _len 結尾，js/ui.js errText 轉成中文訊息） =====================
alter table public.assessments     add constraint assessments_reason_len      check (char_length(reason) <= 2000),
                                   add constraint assessments_move_len        check (char_length(move) <= 100),
                                   add constraint assessments_behav_len       check (char_length(behav) <= 100),
                                   add constraint assessments_iso_len         check (char_length(iso) <= 100),
                                   add constraint assessments_outcome_len     check (char_length(outcome) <= 2000);
alter table public.habit_reviews   add constraint habit_reviews_note_len      check (char_length(note) <= 2000);
alter table public.care_cards      add constraint care_cards_end_note_len     check (char_length(end_note) <= 2000);
alter table public.retention_holds add constraint retention_holds_type_len    check (char_length(type) <= 100);
alter table public.documents       add constraint documents_name_len          check (char_length(name) <= 100),
                                   add constraint documents_fam_name_len      check (char_length(fam_name) <= 100),
                                   add constraint documents_cond_len          check (char_length(cond) <= 500);
alter table public.profiles        add constraint profiles_notify_email_len   check (char_length(notify_email) <= 254);
alter table public.diagnoses       add constraint diagnoses_icd_name_len      check (char_length(icd_name) <= 200),
                                   add constraint diagnoses_icd_code_len      check (char_length(icd_code) <= 20);
