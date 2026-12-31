-- pgTAP: message capture (migration 025). A key can only add PENDING items for its owner.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table k (name text primary key, key text);
grant all on k to anon, authenticated, service_role;
do $$
begin
  if pg_my_temp_schema() <> 0 then
    execute 'grant usage on schema ' || pg_my_temp_schema()::regnamespace || ' to anon, authenticated, service_role';
  end if;
end $$;
create function pg_temp.hash(p_name text) returns text language sql as
$$ select encode(sha256(convert_to(key, 'UTF8')), 'hex') from k where name = p_name $$;
create function pg_temp.send(p_name text, p_fp text) returns text language sql as
$$ select public.submit_message_transaction(pg_temp.hash(p_name), 'm_money', 1500, 'out', 'Shop', now(), p_fp) $$;

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;
select throws_ok($$select public.create_message_key()$$, '55000', 'FEATURE_DISABLED', 'no key while the flag is off');
select is((public.get_message_key_status() ->> 'enabled')::boolean, false, 'and the app is told it is off');

reset role;
update public.feature_flags set enabled = true where name = 'sms_detection';
set local role authenticated;
insert into k values ('first', public.create_message_key());
select matches((select key from k where name = 'first'), '^fpm_[0-9a-f]{64}$', 'the key has the expected shape');
select throws_ok($$select * from public.message_keys$$, '42501', null, 'the key table cannot be read, even by its owner');
select throws_ok($$select pg_temp.send('first', 'mm:ft:1000001')$$, '42501', null, 'a signed-in user cannot call the receiver function');

reset role;
select is((select count(*) from public.message_keys where key_hash = (select key from k where name = 'first')), 0::bigint, 'the key itself is not stored');

set local role service_role;
select is(pg_temp.send('first', 'mm:ft:1000001'), 'saved', 'the receiver saves an item');
select is(pg_temp.send('first', 'mm:ft:1000001'), 'duplicate', 'the same message again adds nothing');
select throws_ok($$select public.submit_message_transaction(repeat('0', 64), 'm_money', 1, 'out', null, now(), 'mm:ft:2000002')$$, '28000', 'UNKNOWN_KEY', 'an unknown key is refused');
select throws_ok($$select public.submit_message_transaction(pg_temp.hash('first'), 'other', 1, 'out', null, now(), 'mm:ft:2000003')$$, '22023', 'INVALID_SOURCE', 'an unknown sender is refused');

reset role;
set local role authenticated;
select is((select count(*) from public.get_detected_transactions('pending') where source = 'm_money' and amount = 1500), 1::bigint, 'the owner sees one pending item with its sender');
select is((select count(*) from public.transactions), 0::bigint, 'and nothing is in the ledger');
select isnt(public.get_message_key_status() ->> 'last_used_at', null, 'the app can show when the key was last used');

select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
select is((select count(*) from public.get_detected_transactions('pending')), 0::bigint, 'another person sees nothing');
select is(public.get_message_key_status() ->> 'created_at', null, 'and has no key');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
insert into k values ('second', public.create_message_key());
reset role;
set local role service_role;
select throws_ok($$select pg_temp.send('first', 'mm:ft:3000003')$$, '28000', 'UNKNOWN_KEY', 'a new key replaces the old one');
select is(pg_temp.send('second', 'mm:ft:3000003'), 'saved', 'the new key works');

reset role;
set local role authenticated;
select lives_ok($$select public.revoke_message_key()$$, 'capture can be turned off');
reset role;
set local role service_role;
select throws_ok($$select pg_temp.send('second', 'mm:ft:4000004')$$, '28000', 'UNKNOWN_KEY', 'a revoked key is refused');

select * from finish();
rollback;
