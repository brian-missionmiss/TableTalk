-- Table Talk: close direct access to tt_store. Run only AFTER the new index.html is live,
-- because the old page reads and writes this table directly.
-- From here on the table is reachable only through the functions in 01_functions.sql.

do $$
declare p record;
begin
  for p in select policyname from pg_policies where schemaname = 'public' and tablename = 'tt_store' loop
    execute format('drop policy %I on public.tt_store', p.policyname);
  end loop;
end $$;
alter table public.tt_store enable row level security;
revoke all on table public.tt_store from public, anon, authenticated;
