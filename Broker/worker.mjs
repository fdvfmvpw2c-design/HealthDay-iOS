// Personal OAuth broker. No Huawei medical-data endpoints, telemetry, or token logging.
// Cloudflare Workers + D1; deploy only to the owner's account after explicit consent.
const AUTHORIZE = 'https://oauth-login.cloud.huawei.com/oauth2/v3/authorize';
const TOKEN = 'https://oauth-login.cloud.huawei.com/oauth2/v3/token';
const headers = {
  'Cache-Control': 'no-store', 'Pragma': 'no-cache', 'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff', 'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'",
};
const json = (body, status = 200) => new Response(JSON.stringify(body), {status, headers: {...headers, 'Content-Type': 'application/json'}});
const redirect = url => new Response(null, {status: 302, headers: {...headers, Location: url}});
const now = () => Math.floor(Date.now() / 1000);
const random = () => crypto.randomUUID().replaceAll('-', '') + crypto.randomUUID().replaceAll('-', '');
export const base64url = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
export async function challenge(verifier) { return base64url(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))); }
export function scopesFrom(env) {
  const scopes = [...new Set(('openid ' + (env.HUAWEI_SCOPES || '')).trim().split(/\s+/))];
  if (scopes.some(s => s !== 'openid' && !/^https:\/\/www\.huawei\.com\/healthkit\/[a-z0-9_.]+(?:\.read|\.open\.(?:week|month|year))$/.test(s))) {
    throw new Error('invalid_scope_configuration');
  }
  return scopes;
}
async function paired(req, env) {
  const input = req.headers.get('Authorization') || '';
  if (!env.PAIRING_KEY || env.PAIRING_KEY.length < 43 || input.length > 512) return false;
  const [a, b] = await Promise.all([input, 'Bearer ' + env.PAIRING_KEY].map(x => crypto.subtle.digest('SHA-256', new TextEncoder().encode(x))));
  const aa = new Uint8Array(a), bb = new Uint8Array(b);
  let diff = 0; for (let i = 0; i < aa.length; i++) diff |= aa[i] ^ bb[i];
  return diff === 0;
}
async function body(req) {
  if (req.method !== 'POST' || !(req.headers.get('Content-Type') || '').startsWith('application/json')) throw new Error('bad_request');
  if (Number(req.headers.get('Content-Length') || 0) > 8192) throw new Error('bad_request');
  const bytes = await req.arrayBuffer();
  if (bytes.byteLength > 8192) throw new Error('bad_request');
  const value = JSON.parse(new TextDecoder().decode(bytes));
  if (!value || Array.isArray(value) || typeof value !== 'object') throw new Error('bad_request');
  return value;
}
function callback(state, fields) {
  const url = new URL('healthday://oauth'); url.searchParams.set('state', state);
  for (const [k,v] of Object.entries(fields)) url.searchParams.set(k, v);
  return redirect(url.href);
}
async function tokenRequest(params, env, fetcher) {
  const data = new URLSearchParams({...params, client_id: env.HUAWEI_CLIENT_ID, client_secret: env.HUAWEI_CLIENT_SECRET});
  const upstream = await fetcher(TOKEN, {
    method: 'POST', headers: {'Content-Type': 'application/x-www-form-urlencoded'}, body: data.toString(),
    redirect: 'manual', signal: AbortSignal.timeout(25000),
  });
  if (upstream.status >= 300 && upstream.status < 400) return json({error: 'upstream_redirect'}, 502);
  const value = await upstream.json();
  if (!upstream.ok || value.error) {
    const allowed = new Set(['invalid_grant', 'invalid_client', 'invalid_request', 'temporarily_unavailable']);
    return json({error: allowed.has(value.error) ? value.error : 'upstream_error'}, 400);
  }
  if (typeof value.access_token !== 'string' || !Number.isFinite(Number(value.expires_in)) || Number(value.expires_in) <= 0) return json({error: 'invalid_upstream_response'}, 502);
  // Never return ID token, names, account identifiers or upstream diagnostics.
  return json({access_token: value.access_token, refresh_token: value.refresh_token,
    expires_in: Number(value.expires_in), scope: typeof value.scope === 'string' ? value.scope : ''});
}
export async function handle(req, env, fetcher = fetch) {
  const url = new URL(req.url);
  if (!env.BASE_URL || !/^https:\/\//.test(env.BASE_URL) || new URL(env.BASE_URL).origin !== url.origin) return json({error: 'wrong_origin'}, 400);
  if (!env.HUAWEI_CLIENT_ID || !env.HUAWEI_CLIENT_SECRET || !env.DB) return json({error: 'not_configured'}, 503);
  const scopes = scopesFrom(env);
  if (req.method === 'GET' && url.pathname === '/authorize') {
    const id = url.searchParams.get('request');
    if (!/^[a-f0-9]{64}$/.test(id || '')) return json({error: 'invalid_session'}, 400);
    const row = await env.DB.prepare("UPDATE sessions SET stage='authorizing' WHERE id=? AND stage='new' AND expires>? RETURNING *").bind(id, now()).first();
    if (!row) return json({error: 'expired_session'}, 400);
    const target = new URL(AUTHORIZE);
    for (const [k,v] of Object.entries({client_id: env.HUAWEI_CLIENT_ID, response_type: 'code',
      redirect_uri: env.BASE_URL + '/callback', scope: scopes.join(' '), state: row.state, access_type: 'offline', display: 'touch'})) target.searchParams.set(k, v);
    return redirect(target.href);
  }
  if (req.method === 'GET' && url.pathname === '/callback') {
    const state = url.searchParams.get('state');
    if (!/^[a-f0-9]{64}$/.test(state || '')) return json({error: 'invalid_state'}, 400);
    const code = url.searchParams.get('code');
    if (url.searchParams.has('error') || !code || code.length > 4096) {
      const row = await env.DB.prepare("DELETE FROM sessions WHERE state=? AND stage='authorizing' AND expires>? RETURNING *").bind(state, now()).first();
      return row ? callback(row.app_state, {error: 'access_denied'}) : json({error: 'invalid_state'}, 400);
    }
    const ticket = random();
    const row = await env.DB.prepare("UPDATE sessions SET stage='ready', ticket=?, code=?, expires=? WHERE state=? AND stage='authorizing' AND expires>? RETURNING *")
      .bind(ticket, code, now() + 60, state, now()).first();
    return row ? callback(row.app_state, {ticket}) : json({error: 'invalid_state'}, 400);
  }
  if (!await paired(req, env)) return json({error: 'unauthorized'}, 401);
  if (req.method === 'GET' && url.pathname === '/config') {
    return json({client_id: env.HUAWEI_CLIENT_ID, scopes, record_types: (env.HEALTH_RECORD_TYPES || '').split(/\s+/).filter(Boolean)});
  }
  if (req.method === 'POST' && url.pathname === '/session') {
    const input = await body(req);
    if (!/^[A-Za-z0-9_-]{43}$/.test(input.challenge || '') || !/^[a-f0-9]{32}$/.test(input.app_state || '')) return json({error: 'bad_request'}, 400);
    await env.DB.prepare('DELETE FROM sessions WHERE expires<=?').bind(now()).run();
    const id = random(), state = random();
    await env.DB.prepare('INSERT INTO sessions(id,state,app_state,challenge,stage,expires) VALUES(?,?,?,?,?,?)')
      .bind(id, state, input.app_state, input.challenge, 'new', now() + 600).run();
    return json({authorize_url: env.BASE_URL + '/authorize?request=' + id});
  }
  if (req.method === 'POST' && url.pathname === '/token') {
    const input = await body(req);
    if (!/^[a-f0-9]{64}$/.test(input.ticket || '') || !/^[A-Za-z0-9_.~-]{43,128}$/.test(input.verifier || '')) return json({error: 'bad_request'}, 400);
    const hash = await challenge(input.verifier);
    // Atomic single-use claim, bound to the originating iPhone's challenge. No token in redirect URLs.
    const row = await env.DB.prepare("DELETE FROM sessions WHERE ticket=? AND challenge=? AND stage='ready' AND expires>? RETURNING *")
      .bind(input.ticket, hash, now()).first();
    if (!row) return json({error: 'invalid_grant'}, 400);
    return tokenRequest({grant_type: 'authorization_code', code: row.code, redirect_uri: env.BASE_URL + '/callback'}, env, fetcher);
  }
  if (req.method === 'POST' && url.pathname === '/refresh') {
    const input = await body(req);
    if (typeof input.refresh_token !== 'string' || input.refresh_token.length < 1 || input.refresh_token.length > 4096) return json({error: 'bad_request'}, 400);
    return tokenRequest({grant_type: 'refresh_token', refresh_token: input.refresh_token}, env, fetcher);
  }
  return json({error: 'not_found'}, 404);
}
export default {
  async fetch(req, env) {
    try { return await handle(req, env); }
    catch (error) { return json({error: error.message === 'bad_request' || error instanceof SyntaxError ? 'bad_request' : 'server_error'}, error.message === 'bad_request' || error instanceof SyntaxError ? 400 : 500); }
  },
  async scheduled(_event, env) { await env.DB.prepare('DELETE FROM sessions WHERE expires<=?').bind(now()).run(); },
};
