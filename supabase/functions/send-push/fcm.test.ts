// Run: node --test supabase/functions/send-push/   (Node 22+; also works under `deno test`)
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, createVerify } from 'node:crypto';
import { base64url, buildFcmMessage, classifyFcmResponse, safeEqual, signServiceAccountJwt } from './fcm.ts';

const delivery = {
  delivery_id: 'd1', token: 'tok-1234567890123456789', platform: 'android', notification_id: 'n1', kind: 'bill_due',
  entity_type: 'debt', entity_id: 'e1', title: 'A bill is coming up', body: 'Open FinPilot to see the details.', attempt: 1,
};

test('message carries the generic text and ids only, to the right token', () => {
  const m = buildFcmMessage(delivery).message;
  assert.equal(m.token, delivery.token);
  assert.deepEqual(m.notification, { title: delivery.title, body: delivery.body });
  assert.deepEqual(m.data, { notification_id: 'n1', kind: 'bill_due', entity_type: 'debt', entity_id: 'e1' });
  assert.ok(!JSON.stringify(m).match(/RWF|\d{2,},\d{3}/), 'no amount in the message');
});

test('an iPhone message has the APNs settings and still carries no amount', () => {
  const m = buildFcmMessage({ ...delivery, platform: 'ios' }).message;
  assert.equal(m.apns.headers['apns-priority'], '10');
  assert.equal(m.apns.payload.aps.sound, 'default');
  assert.deepEqual(m.notification, { title: delivery.title, body: delivery.body });
  assert.ok(!JSON.stringify(m).match(/RWF|\d{2,},\d{3}/));
});

test('success is sent', () => {
  assert.deepEqual(classifyFcmResponse(200, { name: 'projects/x/messages/1' }), { outcome: 'sent' });
});

test('an unregistered token is invalid, by status or by error code', () => {
  assert.equal(classifyFcmResponse(404, { error: { status: 'NOT_FOUND' } }).outcome, 'invalid_token');
  assert.equal(classifyFcmResponse(400, { error: { status: 'FAILED_PRECONDITION', details: [{ errorCode: 'UNREGISTERED' }] } }).outcome, 'invalid_token');
  assert.equal(classifyFcmResponse(400, { error: { status: 'INVALID_ARGUMENT', message: 'The registration token is not a valid FCM registration token' } }).outcome, 'invalid_token');
});

test('other 400s, throttling and server errors are retried, not disabled', () => {
  assert.equal(classifyFcmResponse(400, { error: { status: 'INVALID_ARGUMENT', message: 'Invalid JSON payload' } }).outcome, 'failed');
  assert.equal(classifyFcmResponse(429, { error: { status: 'RESOURCE_EXHAUSTED' } }).outcome, 'failed');
  assert.equal(classifyFcmResponse(503, null).outcome, 'failed');
  assert.equal(classifyFcmResponse(401, { error: { status: 'UNAUTHENTICATED' } }).outcome, 'failed');
});

test('errors never contain the token', () => {
  const r = classifyFcmResponse(404, { error: { message: `bad ${delivery.token}` } });
  assert.ok(!(r.error ?? '').includes(delivery.token));
});

test('the service-account JWT is a valid RS256 signature with the right claims', async () => {
  const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const pem = privateKey.export({ type: 'pkcs8', format: 'pem' }).toString();
  const jwt = await signServiceAccountJwt({ client_email: 'sa@p.iam.gserviceaccount.com', private_key: pem, project_id: 'p' }, 1000);
  const [h, c, s] = jwt.split('.');
  const verify = createVerify('RSA-SHA256');
  verify.update(`${h}.${c}`);
  assert.ok(verify.verify(publicKey, Buffer.from(s.replace(/-/g, '+').replace(/_/g, '/'), 'base64')));
  const claims = JSON.parse(Buffer.from(c, 'base64url').toString());
  assert.equal(claims.iss, 'sa@p.iam.gserviceaccount.com');
  assert.equal(claims.scope, 'https://www.googleapis.com/auth/firebase.messaging');
  assert.equal(claims.aud, 'https://oauth2.googleapis.com/token');
  assert.equal(claims.exp - claims.iat, 3600);
  assert.equal(JSON.parse(Buffer.from(h, 'base64url').toString()).alg, 'RS256');
});

test('base64url has no padding or unsafe characters', () => {
  assert.equal(base64url(new Uint8Array([251, 255, 254])), '-__-');
  assert.equal(base64url('a'), 'YQ');
});

test('secret comparison', () => {
  assert.ok(safeEqual('abc', 'abc'));
  assert.ok(!safeEqual('abc', 'abd'));
  assert.ok(!safeEqual('abc', 'abcd'));
});
