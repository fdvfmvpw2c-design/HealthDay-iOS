import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {webcrypto} from 'node:crypto';
import {readFileSync} from 'node:fs';
import worker, {handle, challenge, scopesFrom} from '../worker.mjs';
if (!globalThis.crypto) globalThis.crypto = webcrypto;

function setup() {
  const db = new DatabaseSync(':memory:');
  db.exec(readFileSync(new URL('../schema.sql', import.meta.url), 'utf8'));
  const adapter = {prepare(sql) {return {bind(...args) {return {
    async first() {return db.prepare(sql).get(...args) || null;},
    async run() {return db.prepare(sql).run(...args);},
  };}};}};
  return {BASE_URL: 'https://personal.example', HUAWEI_CLIENT_ID: 'test-client', HUAWEI_CLIENT_SECRET: 'synthetic-secret',
    PAIRING_KEY: 'synthetic-pairing-key-for-tests-only-xxxxxxxxxxxx', HUAWEI_SCOPES: 'https://www.huawei.com/healthkit/step.read', DB: adapter, db};
}
function req(path, env, data) {
  return new Request(env.BASE_URL + path, {method: data ? 'POST' : 'GET', headers: {Authorization: 'Bearer ' + env.PAIRING_KEY, 'Content-Type': 'application/json'}, body: data ? JSON.stringify(data) : undefined});
}
test('requires pairing, rejects wrong origin, rejects write scopes', async () => {
  const env = setup();
  assert.equal((await handle(new Request(env.BASE_URL + '/config'), env)).status, 401);
  assert.equal((await handle(new Request('https://other.example/config'), env)).status, 400);
  assert.throws(() => scopesFrom({...env, HUAWEI_SCOPES: 'https://www.huawei.com/healthkit/step.write'}));
  assert.throws(() => scopesFrom({...env, HUAWEI_SCOPES: 'https://attacker.example/read'}));
});
test('complete code flow binds ticket to verifier and consumes it atomically', async () => {
  const env = setup(), verifier = 'v'.repeat(43), app_state = 'a'.repeat(32);
  const session = await (await handle(req('/session', env, {challenge: await challenge(verifier), app_state}), env)).json();
  const authorize = await handle(new Request(session.authorize_url), env);
  assert.equal(authorize.status, 302);
  const huawei = new URL(authorize.headers.get('location'));
  assert.equal(huawei.origin, 'https://oauth-login.cloud.huawei.com');
  assert.equal(huawei.searchParams.get('access_type'), 'offline');
  assert.equal((await handle(new Request(session.authorize_url), env)).status, 400);
  const cb = '/callback?state=' + huawei.searchParams.get('state') + '&code=synthetic-code';
  const response = await handle(new Request(env.BASE_URL + cb), env);
  const app = new URL(response.headers.get('location'));
  assert.equal(app.protocol, 'healthday:'); assert.equal(app.searchParams.get('state'), app_state);
  assert.equal(app.searchParams.has('access_token'), false);
  const ticket = app.searchParams.get('ticket');
  assert.equal((await handle(req('/token', env, {ticket, verifier: 'x'.repeat(43)}), env)).status, 400);
  let calls = 0;
  const fetcher = async (url, options) => {
    calls++;
    assert.equal(url, 'https://oauth-login.cloud.huawei.com/oauth2/v3/token');
    assert.equal(options.redirect, 'manual');
    const payload = new URLSearchParams(options.body);
    assert.equal(payload.get('client_secret'), env.HUAWEI_CLIENT_SECRET);
    return Response.json({access_token: 'synthetic-access', refresh_token: 'synthetic-refresh', expires_in: 3600, scope: env.HUAWEI_SCOPES});
  };
  const responses = await Promise.all([1,2].map(() => handle(req('/token', env, {ticket, verifier}), env, fetcher)));
  assert.deepEqual(responses.map(r => r.status).sort(), [200, 400]);
  assert.equal(calls, 1);
  assert.equal((await handle(new Request(env.BASE_URL + cb), env)).status, 400);
  assert.equal(env.db.prepare('SELECT count(*) AS n FROM sessions').get().n, 0);
});
test('expired session and user denial never exchange tokens', async () => {
  const env = setup();
  const s = await (await handle(req('/session', env, {challenge: await challenge('v'.repeat(43)), app_state: 'b'.repeat(32)}), env)).json();
  const r = await handle(new Request(s.authorize_url), env);
  const state = new URL(r.headers.get('location')).searchParams.get('state');
  const denied = await handle(new Request(env.BASE_URL + '/callback?state=' + state + '&error=access_denied'), env);
  assert.equal(new URL(denied.headers.get('location')).searchParams.get('error'), 'access_denied');
  assert.equal((await handle(new Request(env.BASE_URL + '/callback?state=' + state + '&code=anything'), env)).status, 400);
  const s2 = await (await handle(req('/session', env, {challenge: await challenge('v'.repeat(43)), app_state: 'b'.repeat(32)}), env)).json();
  env.db.exec('UPDATE sessions SET expires=0');
  assert.equal((await handle(new Request(s2.authorize_url), env)).status, 400);
});
test('refresh does not persist tokens or forward upstream diagnostics', async () => {
  const env = setup();
  const response = await handle(req('/refresh', env, {refresh_token: 'synthetic-refresh'}), env,
    async () => Response.json({error: 'invalid_grant', error_description: 'sensitive diagnostic'}, {status: 400}));
  assert.deepEqual(await response.json(), {error: 'invalid_grant'});
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(env.db.prepare('SELECT count(*) AS n FROM sessions').get().n, 0);
});
test('malformed payload gives controlled error', async () => {
  const env = setup();
  const r = new Request(env.BASE_URL + '/session', {method: 'POST', headers: {Authorization: 'Bearer ' + env.PAIRING_KEY, 'Content-Type': 'application/json'}, body: '{'});
  assert.equal((await worker.fetch(r, env)).status, 400);
});
