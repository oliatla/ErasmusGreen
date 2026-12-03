-- Notes from translators ("the English text is wrong"): who sees them, and an email when one arrives.

-- 1. A translator reads only their own notes through the API (before: everyone signed in read all, with the author id)
drop policy if exists "read notes" on public.notes;
create policy "read own notes" on public.notes for select to authenticated
  using (author = auth.uid());

-- 2. The public issues page gets every note through this function — without the author
create or replace function public.public_notes()
returns table (id bigint, worksheet text, lang text, key text, body text, created_at timestamptz, resolved boolean)
language sql stable security definer set search_path = public
as $$
  select id, worksheet, lang, key, body, created_at, resolved
  from public.notes
  order by created_at;
$$;
revoke all on function public.public_notes() from public;
grant execute on function public.public_notes() to anon, authenticated;

-- 3. Email the project lead when a note arrives: Resend's API through pg_net.
--    The API key and the address live in Supabase Vault, never in git:
--      select vault.create_secret('re_…', 'resend_api_key');
--      select vault.create_secret('name@example.com', 'notes_notify_to');
--    Without both secrets nothing is sent. A failed email never stops a note from being saved.
create extension if not exists pg_net with schema extensions;

create or replace function public.notify_note()
returns trigger
language plpgsql security definer set search_path = public, extensions
as $$
declare
  api_key text;
  to_addr text;
  sheet   text := new.worksheet;
  lng     text := upper(coalesce(new.lang, '?'));
begin
  begin
    select decrypted_secret into api_key from vault.decrypted_secrets where name = 'resend_api_key';
    select decrypted_secret into to_addr from vault.decrypted_secrets where name = 'notes_notify_to';
    if api_key is null or to_addr is null then
      return new;
    end if;
    perform net.http_post(
      url     := 'https://api.resend.com/emails',
      headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'),
      body    := jsonb_build_object(
        'from',    'GREEN translations <noreply@rafdeild.com>',
        'to',      jsonb_build_array(to_addr),
        'subject', 'New translator note (' || lng || ') — ' || sheet,
        'text',    'A translator (' || lng || ') sent a note on the worksheet "' || sheet || '":' || chr(10) || chr(10)
                   || new.body || chr(10) || chr(10)
                   || coalesce('Text id: ' || new.key || chr(10), '')
                   || 'Worksheet: https://green.rafdeild.com/ws/' || sheet || '/?lang=en' || chr(10)
                   || 'All notes and issues: https://green.rafdeild.com/translations/issues.html' || chr(10) || chr(10)
                   || 'Mark it as resolved in Supabase: Table Editor → notes → resolved = true.'
      )
    );
  exception when others then
    raise warning 'notify_note: %', sqlerrm;
  end;
  return new;
end;
$$;

drop trigger if exists notes_notify on public.notes;
create trigger notes_notify after insert on public.notes
  for each row execute function public.notify_note();
