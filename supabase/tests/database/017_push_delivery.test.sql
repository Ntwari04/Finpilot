-- pgTAP: push delivery. Tokens, the sender's claim/complete cycle, and the rules that keep a reminder from reaching the
-- wrong phone, arriving twice, arriving during quiet hours, or leaking details onto a lock screen.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

insert into auth.users (id) values
  ('aaaaaaaa-0000-0000-0000-000000000001'),
  ('bbbbbbbb-0000-0000-0000-000000000002');

-- Reminders created as the system would (clients cannot write them).
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after, created_at) values
  ('11000000-0000-0000-0000-000000000001', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'Rent due in 2 days', 'RWF 80,000 left to pay', 'debt', gen_random_uuid(), 'k1', now() - interval '1 minute', now()),
  ('11000000-0000-0000-0000-000000000002', 'aaaaaaaa-0000-0000-0000-000000000001', 'debt_due', 'Loan due', 'RWF 50,000', 'debt', gen_random_uuid(), 'k2', now() + interval '3 hours', now()),
  ('11000000-0000-0000-0000-000000000003', 'aaaaaaaa-0000-0000-0000-000000000001', 'goal_due', 'Phone goal', 'x', 'savings_goal', gen_random_uuid(), 'k3', now() - interval '2 days', now() - interval '2 days');

select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-0000-0000-000000000001"}', true);
set local role authenticated;

-- ---- Registering ------------------------------------------------------------------------------------
select lives_ok($$select public.register_device_token('token-aaaaaaaaaaaaaaaaaaaa-1', 'android')$$, 'a phone registers');
select lives_ok($$select public.register_device_token('token-aaaaaaaaaaaaaaaaaaaa-1', 'android')$$, 'registering again is harmless');
select throws_like($$select public.register_device_token('short', 'android')$$, '%INVALID_TOKEN%', 'a too-short token is refused');
select throws_like($$select public.register_device_token('token-aaaaaaaaaaaaaaaaaaaa-2', 'windows')$$, '%INVALID_PLATFORM%', 'an unknown platform is refused');
select throws_ok($$select * from public.device_tokens$$, '42501', null, 'clients cannot read tokens');
select throws_ok($$select * from public.push_deliveries$$, '42501', null, 'or deliveries');
select throws_ok($$insert into public.device_tokens (user_id, token, platform) values ('aaaaaaaa-0000-0000-0000-000000000001', 'token-aaaaaaaaaaaaaaaaaaaa-9', 'android')$$, '42501', null, 'or write them directly');
select throws_ok($$select public.claim_push_deliveries()$$, '42501', null, 'a signed-in person cannot run the sender');
select throws_ok($$select public.complete_push_delivery(gen_random_uuid(), 'sent')$$, '42501', null, 'or complete a delivery');

reset role;
select is((select count(*) from public.device_tokens), 1::bigint, 'one token stored once');

-- ---- Claiming ---------------------------------------------------------------------------------------
set local role service_role;
create temp table c1 as select public.claim_push_deliveries() as r;
grant all on c1 to anon, authenticated, service_role;
select is(jsonb_array_length((select r from c1)), 1, 'one reminder is due for one phone (quiet-hours and 2-day-old ones are not)');
select is((select r->0->>'title' from c1), 'A bill is coming up', 'the lock-screen title is generic');
select is((select r->0->>'body' from c1), 'Open FinPilot to see the details.', 'and the body shows no details');
select ok((select r::text from c1) !~ '80,000|Rent', 'no amount or name appears anywhere in the message');
select is((select r->0->>'notification_id' from c1), '11000000-0000-0000-0000-000000000001', 'the app can open the right reminder');
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'asking again gives nothing: a delivery is claimed once');

reset role;
select is((select count(*) from public.push_deliveries), 1::bigint, 'exactly one delivery row');
select is((select status from public.push_deliveries), 'claimed', 'it is claimed');
select is((select attempts from public.push_deliveries), 1::smallint, 'on its first attempt');

-- ---- Completing -------------------------------------------------------------------------------------
set local role service_role;
select lives_ok($$select public.complete_push_delivery((select (r->0->>'delivery_id')::uuid from c1), 'sent')$$, 'a delivery is marked sent');
select throws_like($$select public.complete_push_delivery((select (r->0->>'delivery_id')::uuid from c1), 'sent')$$, '%DELIVERY_NOT_CLAIMED%', 'it cannot be completed twice');
select throws_like($$select public.complete_push_delivery((select (r->0->>'delivery_id')::uuid from c1), 'maybe')$$, '%INVALID_OUTCOME%', 'an unknown outcome is refused');
select throws_like($$select public.complete_push_delivery(gen_random_uuid(), 'sent')$$, '%DELIVERY_NOT_CLAIMED%', 'an unknown delivery is refused');
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'a sent reminder is never sent again');
reset role;
select is((select status from public.push_deliveries), 'sent', 'status is sent');
select isnt((select sent_at from public.push_deliveries), null, 'with the time it was sent');

-- ---- A small batch size never starves later reminders ------------------------------------------------
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after) values
  ('11000000-0000-0000-0000-000000000009', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'Batch 1', 'x', 'debt', gen_random_uuid(), 'k9', now()),
  ('11000000-0000-0000-0000-000000000010', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'Batch 2', 'x', 'debt', gen_random_uuid(), 'k10', now());
set local role service_role;
create temp table b1 as select public.claim_push_deliveries(1) as r;
create temp table b2 as select public.claim_push_deliveries(1) as r;
grant all on b1, b2 to anon, authenticated, service_role;
select is(jsonb_array_length((select r from b1)), 1, 'a batch of one gives one');
select is(jsonb_array_length((select r from b2)), 1, 'and the next batch of one gives the other, not nothing');
select isnt((select r->0->>'notification_id' from b1), (select r->0->>'notification_id' from b2), 'a different reminder each time');
select public.complete_push_delivery((select (r->0->>'delivery_id')::uuid from b1), 'sent');
select public.complete_push_delivery((select (r->0->>'delivery_id')::uuid from b2), 'sent');
reset role;

-- ---- Quiet hours end, the reminder becomes sendable -------------------------------------------------
update public.notifications set push_after = now() - interval '1 second' where id = '11000000-0000-0000-0000-000000000002';
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 1, 'after quiet hours the held reminder is sent');
reset role;

-- ---- Retries ----------------------------------------------------------------------------------------
set local role service_role;
select public.complete_push_delivery((select id from public.push_deliveries where notification_id = '11000000-0000-0000-0000-000000000002'), 'failed', 'FCM unavailable');
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'a failed delivery waits before it is retried');
reset role;
update public.push_deliveries set updated_at = now() - interval '6 minutes' where status = 'failed';
set local role service_role;
select is((select (public.claim_push_deliveries())->0->>'attempt'), '2', 'after the pause it is retried (attempt 2)');
select public.complete_push_delivery((select id from public.push_deliveries where notification_id = '11000000-0000-0000-0000-000000000002'), 'failed', 'again');
reset role;
update public.push_deliveries set updated_at = now() - interval '6 minutes' where status = 'failed';
set local role service_role;
select is((select (public.claim_push_deliveries())->0->>'attempt'), '3', 'and again (attempt 3)');
select public.complete_push_delivery((select id from public.push_deliveries where notification_id = '11000000-0000-0000-0000-000000000002'), 'failed', 'third');
reset role;
update public.push_deliveries set updated_at = now() - interval '6 minutes' where status = 'failed';
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'it is given up after three attempts');
reset role;

-- ---- A claim that is never completed (sender crashed) is retried after a while -----------------------
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after) values
  ('11000000-0000-0000-0000-000000000004', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_overdue', 'Late', 'x', 'debt', gen_random_uuid(), 'k4', now());
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 1, 'a new reminder is claimed');
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'not handed to a second sender while it is being sent');
reset role;
update public.push_deliveries set updated_at = now() - interval '11 minutes' where notification_id = '11000000-0000-0000-0000-000000000004';
set local role service_role;
select is((select (public.claim_push_deliveries())->0->>'attempt'), '2', 'if the sender died, it is picked up again');
select public.complete_push_delivery((select id from public.push_deliveries where notification_id = '11000000-0000-0000-0000-000000000004'), 'sent');
reset role;

-- ---- Read reminders are not pushed ------------------------------------------------------------------
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after) values
  ('11000000-0000-0000-0000-000000000005', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'Read already', 'x', 'debt', gen_random_uuid(), 'k5', now());
update public.notifications set read_at = now() where id = '11000000-0000-0000-0000-000000000005';
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'a reminder already read in the app is not pushed');
reset role;

-- ---- Invalid tokens are switched off ----------------------------------------------------------------
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after) values
  ('11000000-0000-0000-0000-000000000006', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'Dead token', 'x', 'debt', gen_random_uuid(), 'k6', now());
set local role service_role;
select public.complete_push_delivery(((public.claim_push_deliveries())->0->>'delivery_id')::uuid, 'invalid_token', 'UNREGISTERED');
reset role;
select isnt((select disabled_at from public.device_tokens where token = 'token-aaaaaaaaaaaaaaaaaaaa-1'), null, 'a token FCM says is dead is disabled');
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after) values
  ('11000000-0000-0000-0000-000000000007', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'After dead', 'x', 'debt', gen_random_uuid(), 'k7', now());
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'nothing is sent to a disabled token');
reset role;

-- ---- A phone changing hands -------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-0000-0000-000000000001', true);
set local role authenticated;
select public.register_device_token('token-aaaaaaaaaaaaaaaaaaaa-1', 'android');
reset role;
select is((select disabled_at from public.device_tokens where token = 'token-aaaaaaaaaaaaaaaaaaaa-1'), null, 'registering again re-enables a token');
set local role service_role;
create temp table c2 as select public.claim_push_deliveries() as r;
grant all on c2 to anon, authenticated, service_role;
select is(jsonb_array_length((select r from c2)), 1, 'A has a pending reminder for the phone');
reset role;
-- B signs in on the same phone before it is delivered
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"bbbbbbbb-0000-0000-0000-000000000002"}', true);
set local role authenticated;
select public.register_device_token('token-aaaaaaaaaaaaaaaaaaaa-1', 'android');
reset role;
select is((select user_id::text from public.device_tokens where token = 'token-aaaaaaaaaaaaaaaaaaaa-1'), 'bbbbbbbb-0000-0000-0000-000000000002', 'the phone now belongs to B');
select is((select status from public.push_deliveries where id = (select (r->0->>'delivery_id')::uuid from c2)), 'skipped', 'A''s unsent reminder for that phone is dropped');
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'and is never delivered to B');
reset role;
-- B cannot remove A's tokens, and A cannot remove B's
insert into public.device_tokens (user_id, token, platform) values ('aaaaaaaa-0000-0000-0000-000000000001', 'token-aaaaaaaaaaaaaaaaaaaa-A', 'android');
set local role authenticated;
select public.unregister_device_token('token-aaaaaaaaaaaaaaaaaaaa-A');
reset role;
select is((select count(*) from public.device_tokens where token = 'token-aaaaaaaaaaaaaaaaaaaa-A'), 1::bigint, 'one person cannot remove another''s token');
set local role authenticated;
select public.unregister_device_token('token-aaaaaaaaaaaaaaaaaaaa-1');
reset role;
select is((select count(*) from public.device_tokens where token = 'token-aaaaaaaaaaaaaaaaaaaa-1'), 0::bigint, 'the owner can remove their own');

-- ---- Pending deletion stops pushes ------------------------------------------------------------------
insert into public.notifications (id, user_id, kind, title, body, entity_type, entity_id, dedupe_key, push_after) values
  ('11000000-0000-0000-0000-000000000008', 'aaaaaaaa-0000-0000-0000-000000000001', 'bill_due', 'Leaving', 'x', 'debt', gen_random_uuid(), 'k8', now());
update public.profiles set deletion_requested_at = now(), deletion_scheduled_for = now() + interval '30 days' where id = 'aaaaaaaa-0000-0000-0000-000000000001';
set local role service_role;
select is(jsonb_array_length(public.claim_push_deliveries()), 0, 'a person who asked for deletion gets no pushes');
reset role;
update public.profiles set deletion_requested_at = null, deletion_scheduled_for = null where id = 'aaaaaaaa-0000-0000-0000-000000000001';

-- ---- At most ten phones -----------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'bbbbbbbb-0000-0000-0000-000000000002', true);
set local role authenticated;
select public.register_device_token('token-bbbbbbbbbbbbbbbbbbbb-' || g, 'android') from generate_series(1, 12) g;
reset role;
select is((select count(*) from public.device_tokens where user_id = 'bbbbbbbb-0000-0000-0000-000000000002'), 10::bigint, 'a person keeps at most ten phones');

-- ---- Signed out -------------------------------------------------------------------------------------
set local role anon;
select throws_ok($$select public.register_device_token('token-aaaaaaaaaaaaaaaaaaaa-5', 'android')$$, '42501', null, 'signed-out callers cannot register');
reset role;

select * from finish();
rollback;
