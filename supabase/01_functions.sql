-- Table Talk: server-side access functions. Additive only: the current live page keeps working
-- after this runs. Run this BEFORE deploying the new index.html, then run 02_lockdown.sql after.
--
-- Groups:  every call carries the group code, and the database checks it.
-- Admins:  sign in with a Mission Mississippi Hub account; the database checks lm_profiles.
-- Data shape in tt_store is unchanged, so existing group codes and commitments keep working.

create or replace function public.tt_code_key(p_code text) returns text
language sql immutable set search_path = '' as $$
  select 'tt_' || left(encode(sha256(convert_to(upper(btrim(coalesce(p_code, ''))), 'UTF8')), 'hex'), 24)
$$;

create or replace function public.tt_registry() returns jsonb
language sql stable set search_path = '' as $$
  select coalesce((select s.value::jsonb from public.tt_store s where s.key = 'tt_registry'), '{}'::jsonb)
$$;

create or replace function public.tt_all_commits(p_key text) returns jsonb
language sql stable set search_path = '' as $$
  select coalesce(jsonb_object_agg(i::text, s.value::jsonb), '{}'::jsonb)
  from generate_series(0, 7) i
  join public.tt_store s on s.key = p_key || ':commits_' || i
$$;

-- ---------------------------------------------------------------- groups
-- Returns {name, commits} for a valid code, or null. Never reveals any other group.
create or replace function public.tt_group_open(p_code text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare k text := public.tt_code_key(p_code); g jsonb;
begin
  g := public.tt_registry() -> k;
  if g is null then return null; end if;
  return jsonb_build_object('name', g ->> 'name', 'commits', public.tt_all_commits(k));
end $$;

create or replace function public.tt_group_save(p_code text, p_talk int, p_commits jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare k text := public.tt_code_key(p_code);
begin
  if public.tt_registry() -> k is null then raise exception 'Group code not found.'; end if;
  if p_talk is null or p_talk not between 0 and 7 then raise exception 'Unknown talk.'; end if;
  if jsonb_typeof(p_commits) is distinct from 'array' or length(p_commits::text) > 100000 then
    raise exception 'Those commitments could not be saved.';
  end if;
  insert into public.tt_store (key, value, updated_at) values (k || ':commits_' || p_talk, p_commits, now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
end $$;

-- ---------------------------------------------------------------- admins
-- 'ok', 'change_password' (still on a temporary Hub password) or 'not_admin'.
create or replace function public.tt_admin_status() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select case when p.role is distinct from 'admin' or p.active is false then 'not_admin'
                when p.must_change_password is true then 'change_password'
                else 'ok' end
    from public.lm_profiles p where p.id = auth.uid()), 'not_admin')
$$;

-- Checks the caller, then returns the registry locked for editing.
create or replace function public.tt_admin_lock() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb;
begin
  if public.tt_admin_status() <> 'ok' then
    raise exception 'Only administrators can do this.' using errcode = '42501';
  end if;
  insert into public.tt_store (key, value, updated_at) values ('tt_registry', '{}', now()) on conflict (key) do nothing;
  select s.value::jsonb into r from public.tt_store s where s.key = 'tt_registry' for update;
  return r;
end $$;

create or replace function public.tt_admin_list() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if public.tt_admin_status() <> 'ok' then
    raise exception 'Only administrators can do this.' using errcode = '42501';
  end if;
  return coalesce((select jsonb_agg(g.value || jsonb_build_object('key', g.key, 'commits', public.tt_all_commits(g.key))
                                    order by (g.value ->> 'createdAt')::numeric nulls first, g.key)
                   from jsonb_each(public.tt_registry()) g), '[]'::jsonb);
end $$;

create or replace function public.tt_admin_create(p_name text, p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare r jsonb := public.tt_admin_lock(); c text := upper(btrim(coalesce(p_code, ''))); k text := public.tt_code_key(p_code);
begin
  if btrim(coalesce(p_name, '')) = '' then raise exception 'Please enter a group name.'; end if;
  if length(c) < 4 then raise exception 'Code must be at least 4 characters.'; end if;
  if r ? k then raise exception 'That code is already in use.'; end if;
  update public.tt_store set updated_at = now(), value = r || jsonb_build_object(k, jsonb_build_object(
    'name', btrim(p_name), 'code', c, 'createdAt', floor(extract(epoch from now()) * 1000))) where key = 'tt_registry';
end $$;

create or replace function public.tt_admin_rename(p_key text, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare r jsonb := public.tt_admin_lock();
begin
  if not r ? p_key then raise exception 'That group no longer exists.'; end if;
  if btrim(coalesce(p_name, '')) = '' then raise exception 'Please enter a group name.'; end if;
  update public.tt_store set updated_at = now(), value = jsonb_set(r, array[p_key, 'name'], to_jsonb(btrim(p_name))) where key = 'tt_registry';
end $$;

create or replace function public.tt_admin_reset_code(p_key text, p_code text) returns void
language plpgsql security definer set search_path = '' as $$
declare r jsonb := public.tt_admin_lock(); c text := upper(btrim(coalesce(p_code, ''))); k text := public.tt_code_key(p_code);
begin
  if not r ? p_key then raise exception 'That group no longer exists.'; end if;
  if length(c) < 4 then raise exception 'Code must be at least 4 characters.'; end if;
  if k <> p_key then
    if r ? k then raise exception 'That code is already in use.'; end if;
    delete from public.tt_store where key in (select k || ':commits_' || i from generate_series(0, 7) i);
    update public.tt_store set key = k || substr(key, length(p_key) + 1)
      where key in (select p_key || ':commits_' || i from generate_series(0, 7) i);
  end if;
  update public.tt_store set updated_at = now(),
    value = (r - p_key) || jsonb_build_object(k, (r -> p_key) || jsonb_build_object('code', c)) where key = 'tt_registry';
end $$;

create or replace function public.tt_admin_clear(p_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare r jsonb := public.tt_admin_lock();
begin
  if not r ? p_key then raise exception 'That group no longer exists.'; end if;
  delete from public.tt_store where key in (select p_key || ':commits_' || i from generate_series(0, 7) i);
end $$;

create or replace function public.tt_admin_delete(p_key text) returns void
language plpgsql security definer set search_path = '' as $$
declare r jsonb := public.tt_admin_lock();
begin
  if not r ? p_key then raise exception 'That group no longer exists.'; end if;
  delete from public.tt_store where key in (select p_key || ':commits_' || i from generate_series(0, 7) i);
  update public.tt_store set updated_at = now(), value = r - p_key where key = 'tt_registry';
end $$;

create or replace function public.tt_admin_del_commit(p_key text, p_talk int, p_index int) returns void
language plpgsql security definer set search_path = '' as $$
declare r jsonb := public.tt_admin_lock();
begin
  if not r ? p_key then raise exception 'That group no longer exists.'; end if;
  if p_talk not between 0 and 7 or p_index < 0 then raise exception 'Unknown commitment.'; end if;
  update public.tt_store set updated_at = now(), value = value::jsonb - p_index where key = p_key || ':commits_' || p_talk;
end $$;

-- ---------------------------------------------------------------- keep-alive
create or replace function public.tt_ping() returns void
language sql security definer set search_path = '' as $$
  insert into public.tt_store (key, value, updated_at) values ('tt_keepalive', 'true', now())
  on conflict (key) do update set updated_at = excluded.updated_at
$$;

-- ---------------------------------------------------------------- who may call what
-- Supabase grants new functions to everyone by default, so take it all away and give back the minimum.
do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and p.proname in ('tt_code_key','tt_registry','tt_all_commits','tt_group_open','tt_group_save','tt_admin_status',
               'tt_admin_lock','tt_admin_list','tt_admin_create','tt_admin_rename','tt_admin_reset_code','tt_admin_clear',
               'tt_admin_delete','tt_admin_del_commit','tt_ping')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
grant execute on function public.tt_group_open(text), public.tt_group_save(text, int, jsonb), public.tt_ping() to anon, authenticated;
grant execute on function public.tt_admin_status(), public.tt_admin_list(), public.tt_admin_create(text, text),
  public.tt_admin_rename(text, text), public.tt_admin_reset_code(text, text), public.tt_admin_clear(text),
  public.tt_admin_delete(text), public.tt_admin_del_commit(text, int, int) to authenticated;

notify pgrst, 'reload schema';
