-- LOCAL FALLBACK ONLY. A tiny stand-in for the pgTAP functions used in supabase/tests/database/*.test.sql,
-- for machines that cannot install pgTAP. CI runs real pgTAP via `supabase test db`.
-- Implements: no_plan, plan, finish, ok, is, isnt, matches, lives_ok, throws_like, throws_ok. State lives in session GUCs so it works
-- after `set role` (no temp tables).

create or replace function extensions.no_plan() returns setof text language plpgsql as $$
begin
    perform set_config('tap.n', '0', false);
    perform set_config('tap.failed', '0', false);
    return;
end $$;

create or replace function extensions.plan(int) returns setof text language plpgsql as $$
begin
    perform set_config('tap.n', '0', false);
    perform set_config('tap.failed', '0', false);
    return next '1..' || $1;
end $$;

create or replace function extensions._tap(p_ok boolean, p_desc text, p_diag text default null) returns text
language plpgsql as $$
declare n int := coalesce(nullif(current_setting('tap.n', true), ''), '0')::int + 1;
begin
    perform set_config('tap.n', n::text, false);
    if p_ok then
        return 'ok ' || n || ' - ' || coalesce(p_desc, '');
    end if;
    perform set_config('tap.failed', (coalesce(nullif(current_setting('tap.failed', true), ''), '0')::int + 1)::text, false);
    return 'not ok ' || n || ' - ' || coalesce(p_desc, '') || coalesce(E'\n# ' || p_diag, '');
end $$;

create or replace function extensions.ok(boolean, text default null) returns text language sql as
$$ select extensions._tap(coalesce($1, false), $2) $$;

create or replace function extensions.is(anyelement, anyelement, text default null) returns text language sql as
$$ select extensions._tap($1 is not distinct from $2, $3, 'have: ' || coalesce($1::text, 'NULL') || ' want: ' || coalesce($2::text, 'NULL')) $$;

create or replace function extensions.lives_ok(p_sql text, p_desc text default null) returns text language plpgsql as $$
begin
    execute p_sql;
    return extensions._tap(true, p_desc);
exception when others then
    return extensions._tap(false, p_desc, 'died: ' || sqlerrm);
end $$;

create or replace function extensions.throws_like(p_sql text, p_pattern text, p_desc text default null) returns text
language plpgsql as $$
begin
    execute p_sql;
    return extensions._tap(false, p_desc, 'no error thrown, wanted like ' || p_pattern);
exception when others then
    return extensions._tap(sqlerrm like p_pattern, p_desc, 'got: ' || sqlerrm || ' wanted like ' || p_pattern);
end $$;

create or replace function extensions.isnt(anyelement, anyelement, text default null) returns text language sql as
$$ select extensions._tap($1 is distinct from $2, $3, 'both: ' || coalesce($1::text, 'NULL')) $$;

create or replace function extensions.matches(p_value text, p_regex text, p_desc text default null) returns text language sql as
$$ select extensions._tap(coalesce(p_value ~ p_regex, false), p_desc, 'have: ' || coalesce(p_value, 'NULL') || ' want to match: ' || p_regex) $$;

-- As in pgTAP: the second argument is an error code when it is five characters long, otherwise the message.
create or replace function extensions.throws_ok(p_sql text, p_code text, p_message text default null, p_desc text default null)
returns text language plpgsql as $$
declare
    v_is_code boolean := coalesce(octet_length(p_code) = 5, false);
    v_message text := case when v_is_code then p_message else p_code end;
begin
    execute p_sql;
    return extensions._tap(false, p_desc, 'no error thrown');
exception when others then
    return extensions._tap(
        (not v_is_code or sqlstate = p_code) and (v_message is null or sqlerrm = v_message),
        p_desc, 'got: ' || sqlstate || ' ' || sqlerrm);
end $$;

create or replace function extensions.finish() returns setof text language plpgsql as $$
declare f int := coalesce(nullif(current_setting('tap.failed', true), ''), '0')::int;
begin
    if f > 0 then
        return next '# Looks like you failed ' || f || ' tests';
    end if;
    return;
end $$;

grant usage on schema extensions to anon, authenticated, service_role;
grant execute on all functions in schema extensions to anon, authenticated, service_role;
