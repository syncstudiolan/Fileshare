// File Share — centralized Master Admin Cloudflare Worker (ES module).
// Bindings: DB (D1), FILES (private R2), ASSETS (static guest page), INBOX_EVENTS (DO).
// Secrets: OWNER_TOKEN, MASTER_ADMIN_EMAIL, MASTER_ADMIN_PASSWORD (NEVER commit).
const GUEST_HTML = ''; // Embedded by deployment/setup when ASSETS is not bound.
const MB = 1024 * 1024;
const QUOTA = 200 * MB;
const GLOBAL_R2_CAP = 8 * 1024 * MB; // Hard 8 GiB global R2 cap (leaves 2 GiB safety buffer under 10 GB free tier).
const CHUNK = 6 * MB; // R2 multipart parts: all non-final parts >=5 MiB.
const DAY = 24 * 3600 * 1000;

const json = (data, status = 200, headers = {}) => new Response(
  JSON.stringify(data), {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'x-content-type-options': 'nosniff',
      ...headers,
    },
  },
);

const fail = (message, status = 400) => json({ok: false, error: message}, status);
const nextMidnightIST = (now) =>
  (Math.floor((now + 19800000) / DAY) + 1) * DAY - 19800000;
const id = () => crypto.randomUUID();
const safeName = (name) => String(name).replace(/[\\/\x00-\x1f]/g, '_').slice(-180);
const guestCookie = (request) =>
  request.headers.get('cookie')?.match(/(?:^|;\s*)fs_guest=([a-zA-Z0-9-]{36})/)?.[1] ?? null;

function licenseExpiryForPlan(plan, now, durationDays = null) {
  if (durationDays === 0 || plan === 'lifetime' || plan === 'unlimited') return null;
  if (Number.isFinite(durationDays) && durationDays > 0) {
    return now + Math.round(durationDays) * DAY;
  }
  if (plan === 'yearly') return now + 365 * DAY;
  return now + 30 * DAY;
}

async function getQuotaBreakdown(env, userId) {
  const since = Date.now() - DAY;
  try {
    const row = await env.DB.prepare(
      "SELECT COALESCE(SUM(CASE WHEN kind='qr' THEN bytes ELSE 0 END),0) AS qr_bytes, " +
      "COALESCE(SUM(CASE WHEN kind='transfer' THEN bytes ELSE 0 END),0) AS transfer_bytes " +
      'FROM quota_usage WHERE user_id=? AND created_at>=?'
    ).bind(userId, since).first();
    const qrUsedBytes = Number(row?.qr_bytes || 0);
    const transferUsedBytes = Number(row?.transfer_bytes || 0);
    return {qrUsedBytes, transferUsedBytes, totalUsedBytes: qrUsedBytes + transferUsedBytes};
  } catch (_) {
    return {qrUsedBytes: 0, transferUsedBytes: 0, totalUsedBytes: 0};
  }
}

async function recordQuotaUsage(env, userId, kind, bytes) {
  if (!userId || !Number.isFinite(bytes) || bytes <= 0) return;
  try {
    await env.DB.prepare(
      'INSERT INTO quota_usage(id,user_id,kind,bytes,created_at) VALUES(?,?,?,?,?)'
    ).bind(id(), userId, kind, bytes, Date.now()).run();
  } catch (_) {}
}

async function checkGlobalR2Cap(env, additionalBytes) {
  try {
    const now = Date.now();
    const row = await env.DB.prepare(
      'SELECT (SELECT COALESCE(SUM(size),0) FROM uploads WHERE expires_at>?) + ' +
      '(SELECT COALESCE(SUM(size),0) FROM device_transfers WHERE expires_at>?) AS used_bytes'
    ).bind(now, now).first();
    const usedBytes = Number(row?.used_bytes || 0);
    return {allowed: usedBytes + additionalBytes <= GLOBAL_R2_CAP, usedBytes};
  } catch (_) {
    return {allowed: true, usedBytes: 0};
  }
}

async function checkUserQuota(env, actor, additionalBytes) {
  if (actor.role === 'master_admin' || actor.dailyQuotaBytes < 0) {
    return {allowed: true, qrUsedBytes: 0, transferUsedBytes: 0, totalUsedBytes: 0};
  }
  const usage = await getQuotaBreakdown(env, actor.userId);
  return {
    allowed: usage.totalUsedBytes + additionalBytes <= actor.dailyQuotaBytes,
    ...usage,
  };
}

async function timingSafeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false;
  const [ha, hb] = await Promise.all([
    crypto.subtle.digest('SHA-256', enc.encode(a)),
    crypto.subtle.digest('SHA-256', enc.encode(b)),
  ]);
  const va = new Uint8Array(ha);
  const vb = new Uint8Array(hb);
  let diff = 0;
  for (let i = 0; i < va.length; i++) diff |= va[i] ^ vb[i];
  return diff === 0;
}

async function resolveActor(request, env) {
  const credential = request.headers.get('authorization');
  if (!env.OWNER_TOKEN || !credential?.startsWith('Bearer ')) return null;
  const token = credential.slice(7);
  if (await timingSafeEqual(token, env.OWNER_TOKEN)) {
    return {
      userId: 'owner',
      email: (env.MASTER_ADMIN_EMAIL || 'admin@fileshare.local').trim().toLowerCase(),
      name: 'Master Admin',
      role: 'master_admin',
      status: 'active',
      licensePlan: 'unlimited',
      licensePrice: 0,
      licenseExpiresAt: null,
      dailyQuotaBytes: -1,
    };
  }
  const session = await readSession(token, env);
  if (!session) return null;
  if (!session.uid) {
    return {
      userId: 'owner',
      email: session.email,
      name: 'Owner',
      role: 'master_admin',
      status: 'active',
      licensePlan: 'unlimited',
      licensePrice: 0,
      licenseExpiresAt: null,
      dailyQuotaBytes: -1,
      expiresAt: session.exp,
    };
  }
  const user = await env.DB.prepare('SELECT * FROM users WHERE id=?')
    .bind(session.uid).first();
  if (!user) return null;
  if (user.status !== 'active') {
    return {denied: true, status: user.status, error: 'Account is ' + user.status};
  }
  if (user.role !== 'master_admin' && user.license_expires_at != null &&
      user.license_expires_at <= Date.now()) {
    return {denied: true, status: 'expired', error: 'License expired. Contact Master Admin.'};
  }
  if (user.last_password_reset_at != null &&
      Number(session.iat || 0) < Number(user.last_password_reset_at)) {
    return null;
  }
  return {
    userId: user.id,
    email: user.email,
    name: user.name || '',
    role: user.role,
    status: user.status,
    licensePlan: user.license_plan,
    licensePrice: Number(user.license_price || 0),
    licenseExpiresAt: user.license_expires_at ?? null,
    dailyQuotaBytes: user.role === 'master_admin' ? -1 : Number(user.daily_quota_bytes ?? QUOTA),
    expiresAt: session.exp,
  };
}

function originAllowed(request) {
  const origin = request.headers.get('origin');
  return !origin || origin === new URL(request.url).origin;
}

async function digest(value) {
  const bytes = new TextEncoder().encode(value);
  const hash = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(hash), (b) => b.toString(16).padStart(2, '0')).join('');
}

async function guest(request, env) {
  const cookie = guestCookie(request);
  if (!cookie) return null;
  return {
    key: await digest(env.OWNER_TOKEN + ':' + cookie),
    ipHash: await digest(env.OWNER_TOKEN + ':' +
      (request.headers.get('cf-connecting-ip') || 'unknown')),
  };
}

async function uploadAccess(request, env, session, fileId) {
  const who = await guest(request, env);
  if (!who) return null;
  const f = await env.DB.prepare(
    'SELECT f.*, q.user_id AS owner_user_id FROM uploads f ' +
    'JOIN guest_sessions s ON s.id=f.session_id ' +
    'JOIN qr_codes q ON q.token=s.qr ' +
    'WHERE f.id=? AND f.session_id=? AND s.guest_key=? AND f.expires_at>?'
  ).bind(fileId, session, who.key, Date.now()).first();
  return f;
}

async function qrActiveRow(env, token) {
  if (!token || token.length > 150) return null;
  return await env.DB.prepare(
    'SELECT token, user_id FROM qr_codes WHERE token=? AND active=1'
  ).bind(token).first();
}

async function createSession(request, env) {
  const who = await guest(request, env);
  if (!who) return fail('Open the QR link first to start your session', 401);
  const body = await request.json().catch(() => null);
  const files = body?.files;
  const qrRow = typeof body?.qr === 'string' ? await qrActiveRow(env, body.qr) : null;
  if (!Array.isArray(files) || files.length < 1 || files.length > 500 || !qrRow) {
    return fail('Invalid QR or file selection');
  }
  let total = 0;
  for (const f of files) {
    if (typeof f.name !== 'string' || !f.name || f.name.length > 500 ||
        !Number.isSafeInteger(f.size) || f.size < 0 || f.size > QUOTA) {
      return fail('Invalid file name or size');
    }
    total += f.size;
  }
  if (total > QUOTA) return fail('Maximum 200 MB per guest', 413);

  const globalCap = await checkGlobalR2Cap(env, total);
  if (!globalCap.allowed) {
    return fail('Global 8 GB R2 storage cap reached. Uploads paused until cleanup.', 429);
  }

  // Enforce the QR owner's 24h cloud quota and active license.
  const ownerUserId = qrRow.user_id || 'owner';
  if (ownerUserId !== 'owner') {
    const ownerUser = await env.DB.prepare('SELECT * FROM users WHERE id=?')
      .bind(ownerUserId).first();
    if (!ownerUser || ownerUser.status !== 'active') {
      return fail('Recipient account is inactive', 403);
    }
    if (ownerUser.role !== 'master_admin' && ownerUser.license_expires_at != null &&
        ownerUser.license_expires_at <= Date.now()) {
      return fail('Recipient license expired', 403);
    }
    const quota = await checkUserQuota(env, {
      userId: ownerUser.id,
      role: ownerUser.role,
      dailyQuotaBytes: Number(ownerUser.daily_quota_bytes ?? QUOTA),
    }, total);
    if (!quota.allowed) {
      return fail('Daily cloud quota limit reached for this user', 429);
    }
  }

  const now = Date.now();
  const session = id();
  const expires = nextMidnightIST(now);
  const quotaWindowStart = expires - DAY;
  const statements = [
    env.DB.prepare(
      'INSERT INTO guest_sessions(id,qr,guest_key,ip_hash,created_at,reserved_bytes,expires_at) ' +
      'SELECT ?,?,?,?,?,?,? WHERE ' +
      '(SELECT COUNT(*) FROM guest_sessions WHERE qr=? AND guest_key=? AND created_at>=?) < 4 ' +
      'AND (SELECT COALESCE(SUM(reserved_bytes),0) FROM guest_sessions ' +
      'WHERE qr=? AND guest_key=? AND created_at>=?) + ? <= ?'
    ).bind(session, body.qr, who.key, who.ipHash, now, total, expires,
      body.qr, who.key, quotaWindowStart, body.qr, who.key, quotaWindowStart, total, QUOTA),
  ];
  const returned = files.map((f, i) => ({
    id: id(),
    name: safeName(f.name),
    size: f.size,
    index: i,
  }));
  for (const f of returned) {
    const key = 'uploads/' + session + '/' + f.id;
    statements.push(env.DB.prepare(
      'INSERT INTO uploads(id,session_id,file_index,name,size,object_key,created_at,expires_at) ' +
      'VALUES (?,?,?,?,?,?,?,?)'
    ).bind(f.id, session, f.index, f.name, f.size, key, now, expires));
  }
  try {
    await env.DB.batch(statements);
  } catch (e) {
    return fail('Guest limit reached or session could not be created', 429);
  }
  return json({ok: true, session, expiresAt: expires,
    files: returned, chunkSize: CHUNK});
}

async function smallUpload(request, env, session, fileId) {
  const f = await uploadAccess(request, env, session, fileId);
  if (!f) return fail('Upload session not found', 404);
  if (f.completed) return json({ok: true, duplicate: true});
  if (f.size > CHUNK) return fail('Large files require multipart upload');
  const reported = Number(request.headers.get('content-length'));
  if (!Number.isSafeInteger(reported) || reported !== f.size) {
    return fail('File size does not match selection', 413);
  }
  const bytes = await request.arrayBuffer();
  if (bytes.byteLength !== f.size) return fail('Incomplete file body', 400);
  await env.FILES.put(f.object_key, bytes, {
    httpMetadata: {contentType: 'application/octet-stream'},
  });
  await env.DB.prepare('UPDATE uploads SET completed=1 WHERE id=?')
    .bind(f.id).run();
  await recordQuotaUsage(env, f.owner_user_id || 'owner', 'qr', f.size);
  await notifyOwnerInbox(env, f.owner_user_id || 'owner');
  return json({ok: true});
}

async function beginLarge(request, env, session, fileId) {
  const f = await uploadAccess(request, env, session, fileId);
  if (!f) return fail('Upload session not found', 404);
  if (f.size <= CHUNK) return fail('Use the small-file endpoint');
  if (f.completed) return json({ok: true, completed: true});
  if (f.upload_id) return json({ok: true, uploadId: f.upload_id, chunkSize: CHUNK});
  const upload = await env.FILES.createMultipartUpload(f.object_key, {
    httpMetadata: {contentType: 'application/octet-stream'},
  });
  const result = await env.DB.prepare(
    'UPDATE uploads SET upload_id=? WHERE id=? AND upload_id IS NULL'
  ).bind(upload.uploadId, f.id).run();
  if (!result.meta.changes) {
    await upload.abort().catch(() => {});
    const current = await uploadAccess(request, env, session, fileId);
    return json({ok: true, uploadId: current.upload_id, chunkSize: CHUNK});
  }
  return json({ok: true, uploadId: upload.uploadId, chunkSize: CHUNK});
}

async function putPart(request, env, session, fileId, partString) {
  const f = await uploadAccess(request, env, session, fileId);
  if (!f || !f.upload_id || f.completed) return fail('Multipart upload not active', 404);
  const part = Number(partString);
  const count = Math.ceil(f.size / CHUNK);
  if (!Number.isInteger(part) || part < 1 || part > count) {
    return fail('Invalid chunk number');
  }
  const expected = part === count ? f.size - CHUNK * (count - 1) : CHUNK;
  const length = Number(request.headers.get('content-length'));
  if (length !== expected || length > CHUNK) return fail('Chunk size mismatch', 413);
  const bytes = await request.arrayBuffer();
  if (bytes.byteLength !== expected) return fail('Incomplete chunk');
  const multipart = env.FILES.resumeMultipartUpload(f.object_key, f.upload_id);
  const saved = await multipart.uploadPart(part, bytes);
  await env.DB.prepare(
    'INSERT INTO upload_parts(file_id,part_number,etag) VALUES(?,?,?) ' +
    'ON CONFLICT(file_id,part_number) DO UPDATE SET etag=excluded.etag'
  ).bind(f.id, part, saved.etag).run();
  return json({ok: true, part});
}

async function completeLarge(request, env, session, fileId) {
  const f = await uploadAccess(request, env, session, fileId);
  if (!f || !f.upload_id) return fail('Multipart upload not found', 404);
  if (f.completed) return json({ok: true, duplicate: true});
  const parts = await env.DB.prepare(
    'SELECT part_number,etag FROM upload_parts WHERE file_id=? ORDER BY part_number'
  ).bind(f.id).all();
  const count = Math.ceil(f.size / CHUNK);
  if (parts.results.length !== count ||
      parts.results.some((p, i) => p.part_number !== i + 1)) {
    return fail('Some chunks are still missing', 409);
  }
  const multipart = env.FILES.resumeMultipartUpload(f.object_key, f.upload_id);
  try {
    await multipart.complete(parts.results.map((p) =>
      ({partNumber: p.part_number, etag: p.etag})));
  } catch (e) {
    if (!await env.FILES.head(f.object_key)) throw e;
  }
  await env.DB.prepare('UPDATE uploads SET completed=1 WHERE id=?')
    .bind(f.id).run();
  await recordQuotaUsage(env, f.owner_user_id || 'owner', 'qr', f.size);
  await notifyOwnerInbox(env, f.owner_user_id || 'owner');
  return json({ok: true});
}

async function finish(request, env, session) {
  const who = await guest(request, env);
  if (!who) return fail('Guest session not found', 401);
  const s = await env.DB.prepare(
    'SELECT id,expires_at FROM guest_sessions WHERE id=? AND guest_key=?'
  ).bind(session, who.key).first();
  if (!s || s.expires_at <= Date.now()) return fail('Guest session expired', 410);
  const row = await env.DB.prepare(
    'SELECT COUNT(*) AS pending FROM uploads WHERE session_id=? AND completed=0'
  ).bind(session).first();
  if (row.pending) return fail('Some uploads have not finished', 409);
  const updated = await env.DB.prepare(
    'UPDATE guest_sessions SET completed=1 WHERE id=? AND completed=0'
  ).bind(session).run();
  if (updated.meta?.changes) await notifyOwnerInbox(env, 'owner');
  return json({ok: true});
}

export class InboxEvents {
  constructor(state, env) { this.state = state; this.env = env; }
  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === '/internal/inbox-notify' && request.method === 'POST') {
      for (const socket of this.state.getWebSockets()) {
        try { socket.send('files-changed'); }
        catch (_) { try { socket.close(1011, 'Reconnect'); } catch (_) {} }
      }
      return new Response(null, {status: 204});
    }
    if (url.pathname !== '/internal/inbox-socket' ||
        request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return new Response('WebSocket upgrade required', {status: 426});
    }
    const [client, server] = Object.values(new WebSocketPair());
    this.state.acceptWebSocket(server);
    return new Response(null, {status: 101, webSocket: client});
  }
  webSocketMessage(socket, message) {
    if (message === 'ping') socket.send('pong');
  }
  webSocketClose(socket, code, reason) {
    try { socket.close(code, reason); } catch (_) {}
  }
  webSocketError(socket) {
    try { socket.close(1011, 'Socket error'); } catch (_) {}
  }
}

async function notifyOwnerInbox(env, userId = 'owner') {
  if (!env.INBOX_EVENTS) return;
  try {
    const room = env.INBOX_EVENTS.getByName(userId || 'owner');
    await room.fetch('https://inbox.internal/internal/inbox-notify', {
      method: 'POST',
    });
  } catch (_) {}
}

const AUTH_PERIOD = 10 * 365 * 24 * 60 * 60 * 1000; // Persistent until manual logout, password reset, or admin deactivation
const enc = new TextEncoder(), dec = new TextDecoder();
const b64url = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes)))
  .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
const from64 = value => Uint8Array.from(atob(value.replace(/-/g, '+')
  .replace(/_/g, '/').padEnd(Math.ceil(value.length / 4) * 4, '=')), c => c.charCodeAt(0));

async function derivePassword(password, salt, env) {
  const key = await crypto.subtle.importKey('raw',
    enc.encode(password + '\u0000' + env.OWNER_TOKEN), 'PBKDF2', false, ['deriveBits']);
  return b64url(await crypto.subtle.deriveBits(
    {name: 'PBKDF2', salt, iterations: 12000, hash: 'SHA-256'}, key, 256));
}
const hmacKey = env => crypto.subtle.importKey('raw', enc.encode(env.OWNER_TOKEN),
  {name: 'HMAC', hash: 'SHA-256'}, false, ['sign', 'verify']);

async function makeSession(email, env, uid = null, role = 'user') {
  const iat = Date.now();
  const exp = iat + AUTH_PERIOD;
  const payload = b64url(enc.encode(JSON.stringify({v: 1, email, uid, role, iat, exp})));
  const mac = await crypto.subtle.sign('HMAC', await hmacKey(env),
    enc.encode('fileshare.session.' + payload));
  return {token: payload + '.' + b64url(mac), exp};
}

async function readSession(token, env) {
  try {
    if (typeof token !== 'string' || token.length > 1600) return null;
    const parts = token.split('.'); if (parts.length !== 2) return null;
    const ok = await crypto.subtle.verify('HMAC', await hmacKey(env),
      from64(parts[1]), enc.encode('fileshare.session.' + parts[0]));
    if (!ok) return null;
    const data = JSON.parse(dec.decode(from64(parts[0])));
    return data.v === 1 && typeof data.email === 'string' &&
      (data.exp == null || (Number.isFinite(data.exp) && data.exp > Date.now())) ? data : null;
  } catch (_) { return null; }
}

function userProfileJson(actor, usage) {
  return {
    id: actor.userId,
    email: actor.email,
    name: actor.name || '',
    role: actor.role,
    status: actor.status,
    licensePlan: actor.licensePlan,
    licensePrice: actor.licensePrice,
    licenseExpiresAt: actor.licenseExpiresAt,
    dailyQuotaBytes: actor.dailyQuotaBytes,
    qrUsedBytes: usage.qrUsedBytes,
    transferUsedBytes: usage.transferUsedBytes,
    totalUsedBytes: usage.totalUsedBytes,
  };
}

async function getAppSettings(env) {
  const out = {
    pricingMonthly: 0,
    pricingYearly: 0,
    pricingLifetime: 0,
    activeCloudUrl: '',
    plans: [],
  };
  try {
    const [rows, planRows] = await Promise.all([
      env.DB.prepare('SELECT key, value FROM app_settings').all(),
      env.DB.prepare('SELECT id, name, duration_days, price FROM pricing_plans ORDER BY duration_days ASC, created_at ASC').all(),
    ]);
    for (const r of (rows.results || [])) {
      if (r.key === 'pricing_monthly') out.pricingMonthly = Number(r.value) || 0;
      if (r.key === 'pricing_yearly') out.pricingYearly = Number(r.value) || 0;
      if (r.key === 'pricing_lifetime') out.pricingLifetime = Number(r.value) || 0;
      if (r.key === 'active_cloud_url') out.activeCloudUrl = String(r.value || '');
    }
    const dbPlans = (planRows.results || []).map((p) => ({
      id: p.id,
      name: p.name,
      durationDays: Number(p.duration_days) || 0,
      price: Number(p.price) || 0,
    }));
    out.plans = dbPlans.length > 0 ? dbPlans : [
      {id: 'monthly', name: '1 Month', durationDays: 30, price: out.pricingMonthly},
      {id: 'yearly', name: '1 Year', durationDays: 365, price: out.pricingYearly},
      {id: 'lifetime', name: 'Lifetime', durationDays: 0, price: out.pricingLifetime},
    ];
  } catch (_) {}
  return out;
}

async function recordUserDevice(env, userId, request, meta = {}) {
  try {
    const deviceId = String(meta?.deviceId ?? request.headers.get('x-device-id') ?? '').trim().slice(0, 120);
    if (!deviceId || !userId) return;
    const deviceName = safeName(String(meta?.deviceName ?? request.headers.get('x-device-name') ?? '')).slice(0, 80);
    const platform = String(meta?.platform ?? request.headers.get('x-device-platform') ?? '').trim().slice(0, 40);
    const localIp = String(meta?.localIp ?? request.headers.get('x-device-local-ip') ?? '').trim().slice(0, 64);
    const networkType = String(meta?.networkType ?? request.headers.get('x-device-network') ?? '').trim().slice(0, 40);
    const ipAddress = String(request.headers.get('cf-connecting-ip') || '').trim().slice(0, 64);
    const now = Date.now();
    await env.DB.prepare(
      'INSERT INTO user_devices(user_id,device_id,device_name,platform,ip_address,local_ip,network_type,last_seen_at) ' +
      'VALUES(?,?,?,?,?,?,?,?) ' +
      'ON CONFLICT(user_id,device_id) DO UPDATE SET ' +
      'device_name=CASE WHEN excluded.device_name!=\'\' THEN excluded.device_name ELSE user_devices.device_name END,' +
      'platform=CASE WHEN excluded.platform!=\'\' THEN excluded.platform ELSE user_devices.platform END,' +
      'ip_address=CASE WHEN excluded.ip_address!=\'\' THEN excluded.ip_address ELSE user_devices.ip_address END,' +
      'local_ip=CASE WHEN excluded.local_ip!=\'\' THEN excluded.local_ip ELSE user_devices.local_ip END,' +
      'network_type=CASE WHEN excluded.network_type!=\'\' THEN excluded.network_type ELSE user_devices.network_type END,' +
      'last_seen_at=excluded.last_seen_at'
    ).bind(userId, deviceId, deviceName, platform, ipAddress, localIp, networkType, now).run();
  } catch (_) {}
}

async function setAppSetting(env, key, value, now) {
  await env.DB.prepare(
    'INSERT INTO app_settings(key,value,updated_at) VALUES(?,?,?) ' +
    'ON CONFLICT(key) DO UPDATE SET value=excluded.value,updated_at=excluded.updated_at'
  ).bind(key, String(value), now).run();
}

async function sendResetEmailIfConfigured(env, toEmail, resetUrl) {
  if (!env.RESEND_API_KEY) return false;
  try {
    const res = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: {
        authorization: 'Bearer ' + env.RESEND_API_KEY,
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        from: env.MAIL_FROM || 'File Share <onboarding@resend.dev>',
        to: [toEmail],
        subject: 'File Share — Password Reset Link',
        text: 'Click this link to reset your File Share password (valid 1 hour): ' + resetUrl,
      }),
    });
    return res.ok;
  } catch (_) { return false; }
}

async function isRateLimited(env, key, maxFailures, now, windowMs = 15 * 60 * 1000) {
  await env.DB.prepare('DELETE FROM auth_attempts WHERE changed_at<?').bind(now - windowMs).run();
  const row = await env.DB.prepare('SELECT failures FROM auth_attempts WHERE id=?').bind(key).first();
  return (row?.failures ?? 0) >= maxFailures;
}

async function bumpRateLimit(env, keys, now) {
  for (const key of keys) {
    await env.DB.prepare(
      'INSERT INTO auth_attempts(id,failures,changed_at) VALUES(?,1,?) ' +
      'ON CONFLICT(id) DO UPDATE SET failures=failures+1,changed_at=excluded.changed_at'
    ).bind(key, now).run();
  }
}

async function clearRateLimit(env, keys) {
  for (const key of keys) {
    await env.DB.prepare('DELETE FROM auth_attempts WHERE id=?').bind(key).run();
  }
}

async function authApi(request, env, url) {
  if (url.pathname === '/v1/auth/me' && request.method === 'GET') {
    const actor = await resolveActor(request, env);
    if (!actor) return fail('Session expired: please log in again', 401);
    if (actor.denied) return fail(actor.error || 'Access denied', 403);
    await recordUserDevice(env, actor.userId, request);
    const [usage, settings] = await Promise.all([
      getQuotaBreakdown(env, actor.userId),
      getAppSettings(env),
    ]);
    return json({
      ok: true,
      email: actor.email,
      expiresAt: actor.expiresAt || Date.now() + AUTH_PERIOD,
      activeCloudUrl: settings.activeCloudUrl || null,
      user: userProfileJson(actor, usage),
    });
  }
  if (request.method === 'POST' && url.pathname === '/v1/auth/forgot-password') {
    const input = await request.json().catch(() => null);
    const email = String(input?.email ?? '').trim().toLowerCase();
    if (!/^[^@\s]{1,64}@[^@\s]{1,190}\.[^@\s]+$/.test(email)) {
      return fail('Valid email address required');
    }
    const now = Date.now();
    const ip = request.headers.get('cf-connecting-ip') || 'unknown';
    const [ipKey, acctKey] = await Promise.all([
      digest(env.OWNER_TOKEN + ':forgot:' + ip),
      digest(env.OWNER_TOKEN + ':forgot-acct:' + email),
    ]);
    if (await isRateLimited(env, ipKey, 5, now) || await isRateLimited(env, acctKey, 3, now)) {
      return fail('Too many reset requests; retry later', 429);
    }
    await bumpRateLimit(env, [ipKey, acctKey], now);
    if (!env.RESEND_API_KEY) {
      return fail('Email password reset is not configured on this server. Contact Master Admin to reset your password.', 503);
    }
    let user = await env.DB.prepare('SELECT id, email, status FROM users WHERE email=?').bind(email).first();
    const adminEmail = (env.MASTER_ADMIN_EMAIL || '').trim().toLowerCase();
    if (!user && adminEmail && email === adminEmail && env.MASTER_ADMIN_PASSWORD) {
      const salt = crypto.getRandomValues(new Uint8Array(16));
      await env.DB.prepare(
        'INSERT OR IGNORE INTO users(id,email,name,salt,hash,role,status,license_plan,license_price,daily_quota_bytes,created_at,updated_at,approved_at) ' +
        'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)'
      ).bind('master_admin', email, 'Master Admin', b64url(salt),
        await derivePassword(env.MASTER_ADMIN_PASSWORD, salt, env),
        'master_admin', 'active', 'unlimited', 0, -1, now, now, now).run();
      user = await env.DB.prepare('SELECT id, email, status FROM users WHERE email=?').bind(email).first();
    }
    if (user && user.status !== 'deleted') {
      const token = id().replace(/-/g, '') + id().replace(/-/g, '').slice(0, 12);
      const expires = now + 3600 * 1000;
      await env.DB.prepare(
        'INSERT INTO password_resets(token,user_id,email,expires_at,created_at) VALUES(?,?,?,?,?)'
      ).bind(token, user.id, email, expires, now).run();
      const resetUrl = new URL('/reset-password?token=' + token, request.url).href;
      await sendResetEmailIfConfigured(env, email, resetUrl);
    }
    return json({
      ok: true,
      emailSent: true,
      message: 'If an account exists for ' + email + ', a password reset link has been sent.',
    });
  }
  if (request.method === 'POST' && url.pathname === '/v1/auth/reset-password') {
    const now = Date.now();
    const ip = request.headers.get('cf-connecting-ip') || 'unknown';
    const resetIpKey = await digest(env.OWNER_TOKEN + ':reset:' + ip);
    if (await isRateLimited(env, resetIpKey, 8, now)) {
      return fail('Too many reset attempts; retry later', 429);
    }
    const input = await request.json().catch(() => null);
    const token = String(input?.token ?? '').trim();
    const newPassword = input?.newPassword;
    if (!token || typeof newPassword !== 'string' || newPassword.length < 6 || newPassword.length > 1024) {
      return fail('Valid reset token and new password (6+ characters) required');
    }
    const row = await env.DB.prepare(
      'SELECT token, user_id, email, expires_at, used_at FROM password_resets WHERE token=?'
    ).bind(token).first();
    if (!row || row.used_at != null || row.expires_at <= now) {
      await bumpRateLimit(env, [resetIpKey], now);
      return fail('Reset link expired or already used', 400);
    }
    await clearRateLimit(env, [resetIpKey]);
    const salt = crypto.getRandomValues(new Uint8Array(16));
    const hash = await derivePassword(newPassword, salt, env);
    await env.DB.batch([
      env.DB.prepare('UPDATE users SET salt=?, hash=?, last_password_reset_at=?, updated_at=? WHERE id=?')
        .bind(b64url(salt), hash, now, now, row.user_id),
      env.DB.prepare('UPDATE password_resets SET used_at=? WHERE token=?')
        .bind(now, token),
    ]);
    return json({ok: true, email: row.email, resetAt: now, message: 'Password updated successfully.'});
  }
  if (request.method !== 'POST' ||
      !['/v1/auth/register', '/v1/auth/signup', '/v1/auth/login'].includes(url.pathname)) {
    return fail('Unsupported auth request', 405);
  }
  const input = await request.json().catch(() => null);
  const email = String(input?.email ?? '').trim().toLowerCase();
  const password = input?.password;
  const displayName = safeName(String(input?.name ?? '').trim()).slice(0, 80);
  if (!/^[^@\s]{1,64}@[^@\s]{1,190}\.[^@\s]+$/.test(email) ||
      typeof password !== 'string' || password.length < 6 || password.length > 1024) {
    return fail('Valid email and password (at least 6 characters) required');
  }

  // Client self-signup -> enters Pending state for Master Admin approval.
  if (url.pathname === '/v1/auth/signup') {
    const now = Date.now();
    const ip = request.headers.get('cf-connecting-ip') || 'unknown';
    const signupIpKey = await digest(env.OWNER_TOKEN + ':signup:' + ip);
    if (await isRateLimited(env, signupIpKey, 10, now)) {
      return fail('Too many signup requests; retry later', 429);
    }
    await bumpRateLimit(env, [signupIpKey], now);
    const adminEmail = (env.MASTER_ADMIN_EMAIL || '').trim().toLowerCase();
    if (adminEmail && email === adminEmail) {
      return fail('This email is reserved', 409);
    }
    const existing = await env.DB.prepare('SELECT id,status FROM users WHERE email=?')
      .bind(email).first();
    if (existing) {
      if (existing.status === 'pending') {
        return json({ok: true, status: 'pending', email,
          message: 'Signup request is already pending Master Admin approval.'});
      }
      return fail('Account already exists. Please log in.', 409);
    }
    const userId = id();
    const salt = crypto.getRandomValues(new Uint8Array(16));
    const phone = String(input?.phone ?? '').trim().slice(0, 32);
    await env.DB.prepare(
      'INSERT INTO users(id,email,name,phone,salt,hash,role,status,license_plan,license_price,daily_quota_bytes,created_at,updated_at) ' +
      'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)'
    ).bind(userId, email, displayName, phone, b64url(salt),
      await derivePassword(password, salt, env),
      'user', 'pending', 'monthly', 0, QUOTA, now, now).run();
    return json({
      ok: true,
      status: 'pending',
      email,
      message: 'Signup request sent! Master Admin approval is required before login.',
    }, 201);
  }

  // Legacy first-owner register (preserved for compatibility).
  if (url.pathname === '/v1/auth/register') {
    const cred = request.headers.get('authorization') || '';
    const bearer = cred.startsWith('Bearer ') ? cred.slice(7) : '';
    if (!await timingSafeEqual(bearer, env.OWNER_TOKEN))
      return fail('Owner setup secret required for first registration', 403);
    if (await env.DB.prepare('SELECT email FROM accounts LIMIT 1').first())
      return fail('Owner account already registered', 409);
    const salt = crypto.getRandomValues(new Uint8Array(16));
    const result = await env.DB.prepare(
      'INSERT OR IGNORE INTO accounts(singleton,email,salt,hash,created_at) VALUES(1,?,?,?,?)'
    ).bind(email, b64url(salt), await derivePassword(password, salt, env), Date.now()).run();
    if (result.meta?.changes !== 1) return fail('Account already exists', 409);
    const session = await makeSession(email, env, null, 'master_admin');
    return json({ok: true, email, session: session.token, expiresAt: session.exp}, 201);
  }

  // Login: multi-layer rate-limited check (IP+email, email-wide, and IP-wide).
  const ip = request.headers.get('cf-connecting-ip') || 'unknown';
  const [key, acctKey, ipKey] = await Promise.all([
    digest(env.OWNER_TOKEN + ':' + ip + ':' + email),
    digest(env.OWNER_TOKEN + ':acct:' + email),
    digest(env.OWNER_TOKEN + ':ip:' + ip),
  ]);
  const now = Date.now();
  if (await isRateLimited(env, key, 8, now) ||
      await isRateLimited(env, acctKey, 15, now) ||
      await isRateLimited(env, ipKey, 30, now)) {
    return fail('Too many attempts; retry later', 429);
  }

  // Master Admin secret login bootstrap (respects password resets if performed).
  const adminEmail = (env.MASTER_ADMIN_EMAIL || '').trim().toLowerCase();
  const adminPass = env.MASTER_ADMIN_PASSWORD || '';
  if (adminEmail && adminPass && email === adminEmail) {
    let adminRow = await env.DB.prepare('SELECT * FROM users WHERE email=?').bind(email).first();
    const hasReset = adminRow && adminRow.last_password_reset_at != null;
    const matchesSecret = !hasReset && await timingSafeEqual(password, adminPass);
    const matchesResetHash = hasReset &&
      (await derivePassword(password, from64(adminRow.salt), env)) === adminRow.hash;
    if (matchesSecret || matchesResetHash) {
      await clearRateLimit(env, [key, acctKey]);
      if (!adminRow) {
        const salt = crypto.getRandomValues(new Uint8Array(16));
        const adminId = 'master_admin';
        await env.DB.prepare(
          'INSERT OR REPLACE INTO users(id,email,name,salt,hash,role,status,license_plan,license_price,daily_quota_bytes,created_at,updated_at,approved_at) ' +
          'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)'
        ).bind(adminId, email, 'Master Admin', b64url(salt),
          await derivePassword(password, salt, env),
          'master_admin', 'active', 'unlimited', 0, -1, now, now, now).run();
        adminRow = await env.DB.prepare('SELECT * FROM users WHERE id=?').bind(adminId).first();
      }
      const session = await makeSession(email, env, adminRow.id, 'master_admin');
      const [usage, settings] = await Promise.all([
        getQuotaBreakdown(env, adminRow.id),
        getAppSettings(env),
      ]);
      return json({
        ok: true,
        email,
        session: session.token,
        expiresAt: session.exp,
        activeCloudUrl: settings.activeCloudUrl || null,
        user: userProfileJson({
          userId: adminRow.id, email, name: adminRow.name, role: 'master_admin',
          status: 'active', licensePlan: 'unlimited', licensePrice: 0,
          licenseExpiresAt: null, dailyQuotaBytes: -1,
        }, usage),
      });
    }
    if (!matchesSecret && !matchesResetHash) {
      await bumpRateLimit(env, [key, acctKey, ipKey], now);
      return fail('Incorrect password', 401);
    }
  }

  // Centralized multi-user table lookup.
  const user = await env.DB.prepare('SELECT * FROM users WHERE email=?')
    .bind(email).first();
  if (user) {
    const computed = await derivePassword(password, from64(user.salt), env);
    if (user.hash !== computed) {
      await bumpRateLimit(env, [key, acctKey, ipKey], now);
      return fail('Incorrect password', 401);
    }
    await clearRateLimit(env, [key, acctKey]);
    if (user.status === 'pending') {
      return fail('Account is pending Master Admin approval.', 403);
    }
    if (user.status === 'deactivated') {
      return fail('Account is deactivated by Master Admin.', 403);
    }
    if (user.status === 'deleted') {
      return fail('Account has been deleted.', 403);
    }
    if (user.role !== 'master_admin' && user.license_expires_at != null &&
        user.license_expires_at <= now) {
      return fail('License expired. Contact Master Admin to renew.', 403);
    }
    const session = await makeSession(email, env, user.id, user.role);
    await recordUserDevice(env, user.id, request, input);
    const [usage, settings] = await Promise.all([
      getQuotaBreakdown(env, user.id),
      getAppSettings(env),
    ]);
    return json({
      ok: true,
      email,
      session: session.token,
      expiresAt: session.exp,
      activeCloudUrl: settings.activeCloudUrl || null,
      user: userProfileJson({
        userId: user.id,
        email: user.email,
        name: user.name || '',
        role: user.role,
        status: user.status,
        licensePlan: user.license_plan,
        licensePrice: Number(user.license_price || 0),
        licenseExpiresAt: user.license_expires_at ?? null,
        dailyQuotaBytes: user.role === 'master_admin' ? -1 : Number(user.daily_quota_bytes ?? QUOTA),
      }, usage),
    });
  }

  // Fallback to legacy single-owner accounts table.
  const account = await env.DB.prepare('SELECT salt,hash FROM accounts WHERE email=?')
    .bind(email).first();
  if (!account) {
    await bumpRateLimit(env, [key, acctKey, ipKey], now);
    return fail('Email address is not registered', 404);
  }
  const computed = await derivePassword(password, from64(account.salt), env);
  if (account.hash !== computed) {
    await bumpRateLimit(env, [key, acctKey, ipKey], now);
    return fail('Incorrect password', 401);
  }
  await clearRateLimit(env, [key, acctKey]);
  const session = await makeSession(email, env, null, 'master_admin');
  return json({ok: true, email, session: session.token, expiresAt: session.exp});
}

async function adminApi(request, env, url) {
  const actor = await resolveActor(request, env);
  if (!actor) return fail('Authentication required', 401);
  if (actor.denied) return fail(actor.error || 'Access denied', 403);
  if (actor.role !== 'master_admin') return fail('Master Admin access required', 403);

  const now = Date.now();
  if (url.pathname === '/v1/admin/settings' && request.method === 'GET') {
    const settings = await getAppSettings(env);
    return json({ok: true, settings});
  }
  if (url.pathname === '/v1/admin/settings' && request.method === 'POST') {
    const body = await request.json().catch(() => ({}));
    if (body.pricingMonthly != null) {
      await setAppSetting(env, 'pricing_monthly', Math.max(0, Math.round(Number(body.pricingMonthly) || 0)), now);
    }
    if (body.pricingYearly != null) {
      await setAppSetting(env, 'pricing_yearly', Math.max(0, Math.round(Number(body.pricingYearly) || 0)), now);
    }
    if (body.pricingLifetime != null) {
      await setAppSetting(env, 'pricing_lifetime', Math.max(0, Math.round(Number(body.pricingLifetime) || 0)), now);
    }
    if (typeof body.activeCloudUrl === 'string') {
      const trimmed = body.activeCloudUrl.trim();
      if (trimmed && !/^https:\/\/[a-z0-9.-]+\.workers\.dev$/.test(trimmed)) {
        return fail('Use a valid https://*.workers.dev URL');
      }
      await setAppSetting(env, 'active_cloud_url', trimmed, now);
    }
    return json({ok: true, settings: await getAppSettings(env)});
  }

  if (url.pathname === '/v1/admin/plans' && request.method === 'POST') {
    const body = await request.json().catch(() => ({}));
    const planName = safeName(String(body?.name ?? '').trim()).slice(0, 60);
    const durationDays = Math.max(0, Math.round(Number(body?.durationDays) || 0));
    const price = Math.max(0, Math.round(Number(body?.price) || 0));
    if (!planName) return fail('Plan name is required');
    const planId = String(body?.id ?? '').trim().replace(/[^a-zA-Z0-9_-]/g, '') || id();
    await env.DB.prepare(
      'INSERT INTO pricing_plans(id,name,duration_days,price,created_at,updated_at) VALUES(?,?,?,?,?,?) ' +
      'ON CONFLICT(id) DO UPDATE SET name=excluded.name,duration_days=excluded.duration_days,price=excluded.price,updated_at=excluded.updated_at'
    ).bind(planId, planName, durationDays, price, now, now).run();
    return json({ok: true, settings: await getAppSettings(env)});
  }

  const deletePlanMatch = url.pathname.match(/^\/v1\/admin\/plans\/([a-zA-Z0-9_-]+)$/);
  if (deletePlanMatch && request.method === 'DELETE') {
    await env.DB.prepare('DELETE FROM pricing_plans WHERE id=?').bind(deletePlanMatch[1]).run();
    return json({ok: true, settings: await getAppSettings(env)});
  }

  if (url.pathname === '/v1/admin/users' && request.method === 'GET') {
    const rows = await env.DB.prepare(
      'SELECT id,email,name,phone,role,status,license_plan,license_price,license_expires_at,' +
      'daily_quota_bytes,last_password_reset_at,created_at,updated_at,approved_at FROM users ORDER BY created_at DESC'
    ).all();
    const since = now - DAY;
    const [usageRows, deviceRows] = await Promise.all([
      env.DB.prepare(
        "SELECT user_id, " +
        "COALESCE(SUM(CASE WHEN kind='qr' THEN bytes ELSE 0 END),0) AS qr_bytes, " +
        "COALESCE(SUM(CASE WHEN kind='transfer' THEN bytes ELSE 0 END),0) AS transfer_bytes " +
        'FROM quota_usage WHERE created_at>=? GROUP BY user_id'
      ).bind(since).all(),
      env.DB.prepare(
        'SELECT user_id,device_id,device_name,platform,ip_address,local_ip,network_type,last_seen_at ' +
        'FROM user_devices ORDER BY last_seen_at DESC'
      ).all().catch(() => ({results: []})),
    ]);
    const usageMap = new Map();
    for (const u of (usageRows.results || [])) {
      usageMap.set(u.user_id, {
        qrUsedBytes: Number(u.qr_bytes || 0),
        transferUsedBytes: Number(u.transfer_bytes || 0),
      });
    }
    const deviceMap = new Map();
    for (const d of (deviceRows.results || [])) {
      if (!deviceMap.has(d.user_id)) deviceMap.set(d.user_id, []);
      deviceMap.get(d.user_id).push({
        deviceId: d.device_id,
        deviceName: d.device_name || '',
        platform: d.platform || '',
        ipAddress: d.ip_address || '',
        localIp: d.local_ip || '',
        networkType: d.network_type || '',
        lastSeenAt: Number(d.last_seen_at || 0),
      });
    }
    const users = (rows.results || []).map((u) => {
      const usage = usageMap.get(u.id) || {qrUsedBytes: 0, transferUsedBytes: 0};
      return {
        id: u.id,
        email: u.email,
        name: u.name || '',
        phone: u.phone || '',
        role: u.role,
        status: u.status,
        licensePlan: u.license_plan,
        licensePrice: Number(u.license_price || 0),
        licenseExpiresAt: u.license_expires_at ?? null,
        dailyQuotaBytes: Number(u.daily_quota_bytes ?? QUOTA),
        qrUsedBytes: usage.qrUsedBytes,
        transferUsedBytes: usage.transferUsedBytes,
        totalUsedBytes: usage.qrUsedBytes + usage.transferUsedBytes,
        lastPasswordResetAt: u.last_password_reset_at ?? null,
        devices: deviceMap.get(u.id) || [],
        createdAt: u.created_at,
        approvedAt: u.approved_at ?? null,
      };
    });
    return json({ok: true, users});
  }

  if (url.pathname === '/v1/admin/users' && request.method === 'POST') {
    const body = await request.json().catch(() => null);
    const email = String(body?.email ?? '').trim().toLowerCase();
    const password = body?.password;
    const displayName = safeName(String(body?.name ?? '').trim()).slice(0, 80);
    const phone = String(body?.phone ?? '').trim().slice(0, 32);
    if (!/^[^@\s]{1,64}@[^@\s]{1,190}\.[^@\s]+$/.test(email) ||
        typeof password !== 'string' || password.length < 6 || password.length > 1024) {
      return fail('Valid email and password (at least 6 characters) required');
    }
    const adminEmail = (env.MASTER_ADMIN_EMAIL || '').trim().toLowerCase();
    if (adminEmail && email === adminEmail) return fail('Reserved Master Admin email', 409);
    const existing = await env.DB.prepare('SELECT id FROM users WHERE email=?').bind(email).first();
    if (existing) return fail('User with this email already exists', 409);
    const plan = safeName(String(body?.licensePlan ?? 'monthly').trim()).slice(0, 60) || 'monthly';
    const durationDays = body?.durationDays != null && Number.isFinite(Number(body.durationDays))
      ? Math.max(0, Math.round(Number(body.durationDays))) : null;
    const price = Number.isFinite(Number(body?.licensePrice))
      ? Math.max(0, Math.round(Number(body.licensePrice))) : 0;
    const quotaBytes = Number.isFinite(Number(body?.dailyQuotaBytes))
      ? Math.max(MB, Math.round(Number(body.dailyQuotaBytes))) : QUOTA;
    const expiresAt = licenseExpiryForPlan(plan, now, durationDays);
    const userId = id();
    const salt = crypto.getRandomValues(new Uint8Array(16));
    await env.DB.prepare(
      'INSERT INTO users(id,email,name,phone,salt,hash,role,status,license_plan,license_price,license_expires_at,daily_quota_bytes,created_at,updated_at,approved_at) ' +
      'VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)'
    ).bind(userId, email, displayName, phone, b64url(salt),
      await derivePassword(password, salt, env),
      'user', 'active', plan, price, expiresAt, quotaBytes, now, now, now).run();
    return json({
      ok: true,
      id: userId,
      email,
      status: 'active',
      licensePlan: plan,
      licensePrice: price,
      licenseExpiresAt: expiresAt,
      dailyQuotaBytes: quotaBytes,
    }, 201);
  }

  const approveMatch = url.pathname.match(/^\/v1\/admin\/users\/([a-zA-Z0-9_-]+)\/approve$/);
  if (approveMatch && request.method === 'POST') {
    const userId = approveMatch[1];
    const body = await request.json().catch(() => ({}));
    const plan = safeName(String(body?.licensePlan ?? 'monthly').trim()).slice(0, 60) || 'monthly';
    const durationDays = body?.durationDays != null && Number.isFinite(Number(body.durationDays))
      ? Math.max(0, Math.round(Number(body.durationDays))) : null;
    const price = Number.isFinite(Number(body?.licensePrice))
      ? Math.max(0, Math.round(Number(body.licensePrice))) : 0;
    const quotaBytes = Number.isFinite(Number(body?.dailyQuotaBytes))
      ? Math.max(MB, Math.round(Number(body.dailyQuotaBytes))) : QUOTA;
    const expiresAt = licenseExpiryForPlan(plan, now, durationDays);
    const res = await env.DB.prepare(
      "UPDATE users SET status='active', license_plan=?, license_price=?, " +
      'license_expires_at=?, daily_quota_bytes=?, approved_at=?, updated_at=? ' +
      "WHERE id=? AND role!='master_admin'"
    ).bind(plan, price, expiresAt, quotaBytes, now, now, userId).run();
    if (!res.meta?.changes) return fail('User not found', 404);
    return json({ok: true, id: userId, status: 'active', licensePlan: plan,
      licensePrice: price, licenseExpiresAt: expiresAt, dailyQuotaBytes: quotaBytes});
  }

  const updateMatch = url.pathname.match(/^\/v1\/admin\/users\/([a-zA-Z0-9_-]+)\/update$/);
  if (updateMatch && request.method === 'POST') {
    const userId = updateMatch[1];
    const existing = await env.DB.prepare('SELECT * FROM users WHERE id=?')
      .bind(userId).first();
    if (!existing) return fail('User not found', 404);
    if (existing.role === 'master_admin') return fail('Cannot modify Master Admin', 403);
    const body = await request.json().catch(() => ({}));
    const status = ['pending', 'active', 'deactivated', 'deleted'].includes(body?.status)
      ? body.status : existing.status;
    const nextName = typeof body?.name === 'string' ? safeName(body.name.trim()).slice(0, 80) : existing.name;
    const nextPhone = typeof body?.phone === 'string' ? body.phone.trim().slice(0, 32) : (existing.phone || '');
    const plan = typeof body?.licensePlan === 'string' && body.licensePlan.trim()
      ? safeName(body.licensePlan.trim()).slice(0, 60) : existing.license_plan;
    const durationDays = body?.durationDays != null && Number.isFinite(Number(body.durationDays))
      ? Math.max(0, Math.round(Number(body.durationDays))) : null;
    const price = body?.licensePrice != null && Number.isFinite(Number(body.licensePrice))
      ? Math.max(0, Math.round(Number(body.licensePrice))) : existing.license_price;
    const quotaBytes = body?.dailyQuotaBytes != null && Number.isFinite(Number(body.dailyQuotaBytes))
      ? Math.max(MB, Math.round(Number(body.dailyQuotaBytes))) : existing.daily_quota_bytes;
    let expiresAt = existing.license_expires_at;
    if (body?.renewLicense === true || body?.licensePlan != null || durationDays != null) {
      expiresAt = licenseExpiryForPlan(plan, now, durationDays);
    }
    await env.DB.prepare(
      'UPDATE users SET name=?, phone=?, status=?, license_plan=?, license_price=?, license_expires_at=?, ' +
      'daily_quota_bytes=?, updated_at=? WHERE id=?'
    ).bind(nextName, nextPhone, status, plan, price, expiresAt, quotaBytes, now, userId).run();
    if (typeof body?.newPassword === 'string' && body.newPassword.length >= 6) {
      const salt = crypto.getRandomValues(new Uint8Array(16));
      await env.DB.prepare(
        'UPDATE users SET salt=?, hash=?, last_password_reset_at=?, updated_at=? WHERE id=?'
      ).bind(b64url(salt), await derivePassword(body.newPassword, salt, env), now, now, userId).run();
    }
    if (status !== 'active') {
      await env.DB.prepare('UPDATE qr_codes SET active=0 WHERE user_id=?')
        .bind(userId).run();
    }
    if (body?.resetUsage === true) {
      await env.DB.prepare('DELETE FROM quota_usage WHERE user_id=?')
        .bind(userId).run();
    }
    return json({ok: true, id: userId, status, licensePlan: plan,
      licensePrice: price, licenseExpiresAt: expiresAt, dailyQuotaBytes: quotaBytes});
  }

  const deleteMatch = url.pathname.match(/^\/v1\/admin\/users\/([a-zA-Z0-9_-]+)$/);
  if (deleteMatch && request.method === 'DELETE') {
    const userId = deleteMatch[1];
    const existing = await env.DB.prepare('SELECT role FROM users WHERE id=?')
      .bind(userId).first();
    if (!existing) return fail('User not found', 404);
    if (existing.role === 'master_admin') return fail('Cannot delete Master Admin', 403);
    await env.DB.prepare("UPDATE users SET status='deleted', updated_at=? WHERE id=?")
      .bind(now, userId).run();
    await env.DB.prepare('UPDATE qr_codes SET active=0 WHERE user_id=?')
      .bind(userId).run();
    return json({ok: true, id: userId, status: 'deleted'});
  }

  return fail('Unsupported admin action', 405);
}

async function ownerApi(request, env, url) {
  const actor = await resolveActor(request, env);
  if (!actor) return fail('Owner authentication required', 401);
  if (actor.denied) return fail(actor.error || 'Access denied', 403);

  if (url.pathname === '/v1/owner/self-test' && request.method === 'POST') {
    const key = 'setup-self-test/' + id();
    const data = 'file-share-storage-test';
    try {
      await env.FILES.put(key, data);
      const item = await env.FILES.get(key);
      if (!item || await item.text() !== data) {
        return fail('R2 round-trip verification failed', 503);
      }
      await env.DB.prepare('SELECT 1').first();
      return json({ok: true, d1: true, r2: true});
    } finally {
      await env.FILES.delete(key).catch(() => {});
    }
  }
  if (url.pathname === '/v1/owner/qr' && request.method === 'GET') {
    const code = await env.DB.prepare(
      'SELECT token,created_at FROM qr_codes WHERE user_id=? AND active=1 ORDER BY created_at DESC LIMIT 1'
    ).bind(actor.userId).first();
    return json({ok: true, qr: code || null});
  }
  if (url.pathname === '/v1/owner/qr' && request.method === 'POST') {
    let code = await env.DB.prepare(
      'SELECT token FROM qr_codes WHERE user_id=? AND active=1 LIMIT 1'
    ).bind(actor.userId).first();
    if (!code) {
      const token = id() + id();
      await env.DB.prepare(
        'INSERT INTO qr_codes(token,user_id,active,created_at) VALUES(?,?,1,?)'
      ).bind(token, actor.userId, Date.now()).run();
      code = {token};
    }
    return json({ok: true, qr: code.token,
      url: new URL('/q/' + code.token, request.url).href});
  }
  if (url.pathname === '/v1/owner/qr/regenerate' && request.method === 'POST') {
    await env.DB.prepare('UPDATE qr_codes SET active=0 WHERE user_id=? AND active=1')
      .bind(actor.userId).run();
    const token = id() + id();
    await env.DB.prepare(
      'INSERT INTO qr_codes(token,user_id,active,created_at) VALUES(?,?,1,?)'
    ).bind(token, actor.userId, Date.now()).run();
    return json({ok: true, qr: token,
      url: new URL('/q/' + token, request.url).href});
  }
  if (url.pathname === '/v1/owner/inbox' && request.method === 'GET') {
    const now = Date.now();
    const [qr, transfers] = await Promise.all([
      env.DB.prepare(
        'SELECT u.id,u.name,u.size,u.session_id,u.created_at FROM uploads u ' +
        'JOIN guest_sessions s ON s.id=u.session_id ' +
        'JOIN qr_codes q ON q.token=s.qr ' +
        'WHERE q.user_id=? AND u.completed=1 AND u.expires_at>? ORDER BY u.created_at DESC LIMIT 100'
      ).bind(actor.userId, now).all(),
      env.DB.prepare(
        'SELECT id,name,size,sender_id,sender_name,received_at,received_by,created_at,expires_at ' +
        'FROM device_transfers WHERE user_id=? AND completed=1 AND expires_at>? ' +
        'ORDER BY created_at DESC LIMIT 100'
      ).bind(actor.userId, now).all(),
    ]);
    return json({
      ok: true,
      files: qr.results || [],
      transfers: transfers.results || [],
    });
  }
  if (url.pathname === '/v1/owner/files' && request.method === 'GET') {
    const offset = Math.max(0, Math.min(100000, Number(url.searchParams.get('offset')) || 0));
    const rows = await env.DB.prepare(
      'SELECT u.id,u.name,u.size,u.session_id,u.created_at FROM uploads u ' +
      'JOIN guest_sessions s ON s.id=u.session_id ' +
      'JOIN qr_codes q ON q.token=s.qr ' +
      'WHERE q.user_id=? AND u.completed=1 AND u.expires_at>? ORDER BY u.created_at DESC LIMIT 100 OFFSET ?'
    ).bind(actor.userId, Date.now(), offset).all();
    return json({ok: true, files: rows.results, nextOffset: offset + rows.results.length});
  }
  const fileMatch = url.pathname.match(/^\/v1\/owner\/file\/([a-zA-Z0-9-]+)$/);
  if (fileMatch && request.method === 'GET') {
    const item = await env.DB.prepare(
      'SELECT u.name,u.object_key,u.expires_at FROM uploads u ' +
      'JOIN guest_sessions s ON s.id=u.session_id ' +
      'JOIN qr_codes q ON q.token=s.qr ' +
      'WHERE u.id=? AND q.user_id=? AND u.completed=1'
    ).bind(fileMatch[1], actor.userId).first();
    if (!item || item.expires_at <= Date.now()) return fail('File expired', 410);
    const object = await env.FILES.get(item.object_key);
    if (!object?.body) return fail('File missing', 404);
    const clean = safeName(item.name).replace(/["\\]/g, '_');
    return new Response(object.body, {
      headers: {
        'content-type': 'application/octet-stream',
        'content-disposition': 'attachment; filename="' + clean + '"',
        'cache-control': 'private, no-store',
        'x-content-type-options': 'nosniff',
      },
    });
  }
  if (fileMatch && request.method === 'DELETE') {
    const item = await env.DB.prepare(
      'SELECT u.object_key FROM uploads u ' +
      'JOIN guest_sessions s ON s.id=u.session_id ' +
      'JOIN qr_codes q ON q.token=s.qr ' +
      'WHERE u.id=? AND q.user_id=?'
    ).bind(fileMatch[1], actor.userId).first();
    if (!item) return json({ok: true});
    await env.FILES.delete(item.object_key);
    await env.DB.prepare('DELETE FROM uploads WHERE id=?').bind(fileMatch[1]).run();
    await notifyOwnerInbox(env, actor.userId);
    return json({ok: true});
  }
  return fail('Not found', 404);
}

async function deviceTransferApi(request, env, url) {
  const actor = await resolveActor(request, env);
  if (!actor) return fail('Login required', 401);
  if (actor.denied) return fail(actor.error || 'Access denied', 403);
  const path = url.pathname, now = Date.now();
  if (path === '/v1/owner/transfers' && request.method === 'GET') {
    const data = await env.DB.prepare(
      'SELECT id,name,size,sender_id,sender_name,received_at,received_by,created_at,expires_at FROM device_transfers ' +
      'WHERE user_id=? AND completed=1 AND expires_at>? ORDER BY created_at DESC LIMIT 100'
    ).bind(actor.userId, now).all();
    return json({ok: true, files: data.results});
  }
  if (path === '/v1/owner/transfer' && request.method === 'POST') {
    const body = await request.json().catch(() => null);
    if (typeof body?.name !== 'string' || !body.name.trim() || body.name.length > 500 ||
        !Number.isSafeInteger(body.size) || body.size < 1 || body.size > QUOTA ||
        typeof body.senderId !== 'string' || !/^[a-zA-Z0-9_-]{8,100}$/.test(body.senderId))
      return fail('Invalid file or sender; max 200 MB', 413);
    const quota = await checkUserQuota(env, actor, body.size);
    if (!quota.allowed) {
      return fail('Daily cloud quota limit reached. Upgrade or wait 24h.', 429);
    }
    const globalCap = await checkGlobalR2Cap(env, body.size);
    if (!globalCap.allowed) {
      return fail('Global 8 GB R2 storage cap reached. Uploads paused until cleanup.', 429);
    }
    const fileId = id(), key = 'device-transfers/' + actor.userId + '/' + fileId;
    const expiresAt = nextMidnightIST(now);
    const upload = body.size > CHUNK ? await env.FILES.createMultipartUpload(key, {
      httpMetadata: {contentType: 'application/octet-stream'}}) : null;
    try {
      await env.DB.prepare(
        'INSERT INTO device_transfers(id,user_id,sender_id,sender_name,name,size,object_key,upload_id,created_at,expires_at) ' +
        'VALUES(?,?,?,?,?,?,?,?,?,?)'
      ).bind(fileId, actor.userId, body.senderId, safeName(body.senderName || 'Device'),
        safeName(body.name), body.size, key, upload?.uploadId ?? null, now, expiresAt).run();
    } catch (e) { if (upload) await upload.abort().catch(() => {}); throw e; }
    return json({ok: true, id: fileId, chunkSize: CHUNK, expiresAt});
  }
  const match = path.match(/^\/v1\/owner\/transfer\/([a-zA-Z0-9-]+)(?:\/(part\/[0-9]+|complete|received))?$/);
  if (!match) return fail('Not found', 404);
  const fileId = match[1], mode = match[2];
  const f = await env.DB.prepare('SELECT * FROM device_transfers WHERE id=? AND user_id=?')
    .bind(fileId, actor.userId).first();
  if (!f || f.expires_at <= now) return fail('Transfer expired', 404);
  if (mode === 'received' && request.method === 'POST') {
    if (!f.completed) return fail('Upload not complete', 409);
    const body = await request.json().catch(() => null);
    const receiverId = body?.deviceId;
    if (typeof receiverId !== 'string' ||
        !/^[a-zA-Z0-9_-]{8,100}$/.test(receiverId) ||
        receiverId === f.sender_id) return fail('Other approved device ID required', 400);
    const result = await env.DB.prepare(
      'UPDATE device_transfers SET received_at=?,received_by=? ' +
      'WHERE id=? AND completed=1 AND received_at IS NULL'
    ).bind(now, receiverId, fileId).run();
    if (result.meta?.changes) await notifyOwnerInbox(env, actor.userId);
    return json({ok: true, received: true});
  }
  if (!mode && request.method === 'GET') {
    if (!f.completed) return fail('Upload incomplete', 409);
    const obj = await env.FILES.get(f.object_key);
    if (!obj?.body) return fail('File unavailable', 404);
    return new Response(obj.body, {headers: {
      'content-type': 'application/octet-stream', 'cache-control': 'private, no-store',
      'content-disposition': 'attachment; filename="' + safeName(f.name).replace(/["\\]/g, '_') + '"',
    }});
  }
  if (!mode && request.method === 'DELETE') {
    if (f.upload_id && !f.completed)
      await env.FILES.resumeMultipartUpload(f.object_key, f.upload_id).abort().catch(() => {});
    await env.FILES.delete(f.object_key);
    await env.DB.prepare('DELETE FROM device_transfer_parts WHERE file_id=?').bind(fileId).run();
    await env.DB.prepare('DELETE FROM device_transfers WHERE id=?').bind(fileId).run();
    await notifyOwnerInbox(env, actor.userId);
    return json({ok: true});
  }
  if (f.completed) return json({ok: true, duplicate: true});
  if (!mode && request.method === 'PUT' && f.size <= CHUNK) {
    if (Number(request.headers.get('content-length')) !== f.size) return fail('Size mismatch', 413);
    const bytes = await request.arrayBuffer();
    if (bytes.byteLength !== f.size) return fail('Incomplete file', 400);
    await env.FILES.put(f.object_key, bytes, {httpMetadata: {contentType: 'application/octet-stream'}});
    await env.DB.prepare('UPDATE device_transfers SET completed=1 WHERE id=?').bind(fileId).run();
    await recordQuotaUsage(env, actor.userId, 'transfer', f.size);
    await notifyOwnerInbox(env, actor.userId);
    return json({ok: true});
  }
  if (mode?.startsWith('part/') && request.method === 'PUT' && f.upload_id) {
    const part = Number(mode.slice(5)), count = Math.ceil(f.size / CHUNK);
    if (!Number.isInteger(part) || part < 1 || part > count) return fail('Invalid part');
    const expected = part === count ? f.size - CHUNK * (count - 1) : CHUNK;
    if (Number(request.headers.get('content-length')) !== expected) return fail('Chunk length mismatch', 413);
    const bytes = await request.arrayBuffer();
    if (bytes.byteLength !== expected) return fail('Incomplete chunk', 400);
    const saved = await env.FILES.resumeMultipartUpload(f.object_key, f.upload_id).uploadPart(part, bytes);
    await env.DB.prepare(
      'INSERT INTO device_transfer_parts(file_id,part_number,etag) VALUES(?,?,?) ' +
      'ON CONFLICT(file_id,part_number) DO UPDATE SET etag=excluded.etag'
    ).bind(fileId, part, saved.etag).run();
    return json({ok: true, part});
  }
  if (mode === 'complete' && request.method === 'POST' && f.upload_id) {
    const rows = await env.DB.prepare(
      'SELECT part_number,etag FROM device_transfer_parts WHERE file_id=? ORDER BY part_number'
    ).bind(fileId).all();
    const parts = rows.results || [], count = Math.ceil(f.size / CHUNK);
    if (parts.length !== count || parts.some((p, i) => p.part_number !== i + 1)) return fail('Missing chunks', 409);
    try {
      await env.FILES.resumeMultipartUpload(f.object_key, f.upload_id).complete(
        parts.map(p => ({partNumber: p.part_number, etag: p.etag})));
    } catch (e) { if (!await env.FILES.head(f.object_key)) throw e; }
    await env.DB.prepare('UPDATE device_transfers SET completed=1 WHERE id=?').bind(fileId).run();
    await recordQuotaUsage(env, actor.userId, 'transfer', f.size);
    await notifyOwnerInbox(env, actor.userId);
    return json({ok: true});
  }
  return fail('Unsupported transfer action', 405);
}

async function cleanup(env) {
  const now = Date.now();
  let recordsDeleted = 0;
  const affectedUsers = new Set();
  try {
    for (let batch = 0; batch < 20; batch++) {
      const rows = await env.DB.prepare(
        'SELECT id,object_key,upload_id FROM uploads ' +
        'WHERE expires_at<=? LIMIT 500'
      ).bind(now).all();
      const items = rows.results || [];
      if (!items.length) break;
      for (const item of items) {
        if (item.upload_id) {
          await env.FILES.resumeMultipartUpload(item.object_key, item.upload_id)
            .abort().catch(() => {});
        }
      }
      await env.FILES.delete(items.map(item => item.object_key));
      const ids = items.map(item => item.id);
      for (let offset = 0; offset < ids.length; offset += 100) {
        const chunk = ids.slice(offset, offset + 100);
        const placeholders = chunk.map(() => '?').join(',');
        await env.DB.batch([
          env.DB.prepare('DELETE FROM upload_parts WHERE file_id IN (' + placeholders + ')').bind(...chunk),
          env.DB.prepare('DELETE FROM uploads WHERE id IN (' + placeholders + ')').bind(...chunk),
        ]);
        recordsDeleted += chunk.length;
      }
    }
    for (let batch = 0; batch < 20; batch++) {
      const result = await env.DB.prepare(
        'SELECT id,object_key,upload_id,completed FROM device_transfers WHERE expires_at<=? LIMIT 200'
      ).bind(now).all(), items = result.results || [];
      if (!items.length) break;
      for (const item of items) {
        if (item.upload_id && !item.completed)
          await env.FILES.resumeMultipartUpload(item.object_key, item.upload_id).abort().catch(() => {});
      }
      await env.FILES.delete(items.map(item => item.object_key));
      for (let i = 0; i < items.length; i += 90) {
        const ids = items.slice(i, i + 90).map(item => item.id), qs = ids.map(() => '?').join(',');
        await env.DB.batch([
          env.DB.prepare('DELETE FROM device_transfer_parts WHERE file_id IN (' + qs + ')').bind(...ids),
          env.DB.prepare('DELETE FROM device_transfers WHERE id IN (' + qs + ')').bind(...ids),
        ]);
        recordsDeleted += ids.length;
      }
    }
    await env.DB.prepare(
      'DELETE FROM guest_sessions WHERE expires_at<=? AND ' +
      'NOT EXISTS (SELECT 1 FROM uploads WHERE uploads.session_id=guest_sessions.id)'
    ).bind(now).run();
    await env.DB.prepare('DELETE FROM auth_attempts WHERE changed_at<?')
      .bind(now - DAY).run();
    try {
      await env.DB.prepare('DELETE FROM quota_usage WHERE created_at<?')
        .bind(now - DAY).run();
    } catch (_) {}
  } finally {
    if (recordsDeleted > 0) {
      await notifyOwnerInbox(env, 'owner');
    }
  }
}

export default {
  async fetch(request, env) {
    try {
      if (!env.DB || !env.FILES || !env.OWNER_TOKEN) {
        return fail('Worker is not configured: missing bindings or secret', 503);
      }
      const url = new URL(request.url);
      if (!originAllowed(request) && request.method !== 'GET') {
        return fail('Cross-origin request refused', 403);
      }
      if (url.pathname.startsWith('/v1/auth/')) return authApi(request, env, url);
      if (url.pathname.startsWith('/v1/admin/')) return adminApi(request, env, url);
      if (url.pathname === '/v1/owner/events' && request.method === 'GET') {
        const actor = await resolveActor(request, env);
        if (!actor || actor.denied) return fail('Owner authentication required', 401);
        if (!env.INBOX_EVENTS)
          return fail('Live inbox not provisioned; update cloud setup', 503);
        if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket')
          return fail('WebSocket upgrade required', 426);
        const room = env.INBOX_EVENTS.getByName(actor.userId || 'owner');
        return room.fetch(new Request('https://inbox.internal/internal/inbox-socket', {
          headers: {Upgrade: 'websocket'},
        }));
      }
      if (url.pathname === '/v1/owner/transfers' ||
          url.pathname === '/v1/owner/transfer' ||
          url.pathname.startsWith('/v1/owner/transfer/')) {
        return deviceTransferApi(request, env, url);
      }
      if (url.pathname.startsWith('/v1/owner/')) {
        return ownerApi(request, env, url);
      }
      const qrPage = url.pathname.match(/^\/q\/([a-zA-Z0-9-]+)$/);
      if (qrPage && request.method === 'GET') {
        if (!await qrActiveRow(env, qrPage[1])) return fail('QR revoked or missing', 404);
        const response = env.ASSETS
          ? await env.ASSETS.fetch(new Request(new URL('/guest.html', request.url)))
          : new Response(GUEST_HTML, {headers: {
              'content-type': 'text/html; charset=utf-8',
              'x-content-type-options': 'nosniff',
              'content-security-policy':
                "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'",
            }});
        const headers = new Headers(response.headers);
        headers.set('cache-control', 'no-store');
        headers.set('x-content-type-options', 'nosniff');
        if (!guestCookie(request)) {
          headers.append('set-cookie',
            'fs_guest=' + id() + '; Path=/; Max-Age=31536000; SameSite=Lax; Secure; HttpOnly');
        }
        return new Response(response.body, {status: response.status, headers});
      }
      if (url.pathname === '/v1/guest/session' && request.method === 'POST') {
        return createSession(request, env);
      }
      const upload = url.pathname.match(
        /^\/v1\/guest\/file\/([a-zA-Z0-9-]+)\/([a-zA-Z0-9-]+)(?:\/(start|complete|part\/[0-9]+))?$/);
      if (upload) {
        const session = upload[1];
        const fileId = upload[2];
        const mode = upload[3];
        if (!mode && request.method === 'PUT') {
          return smallUpload(request, env, session, fileId);
        }
        if (mode === 'start' && request.method === 'POST') {
          return beginLarge(request, env, session, fileId);
        }
        if (mode?.startsWith('part/') && request.method === 'PUT') {
          return putPart(request, env, session, fileId, mode.slice(5));
        }
        if (mode === 'complete' && request.method === 'POST') {
          return completeLarge(request, env, session, fileId);
        }
      }
      const finished = url.pathname.match(/^\/v1\/guest\/finish\/([a-zA-Z0-9-]+)$/);
      if (finished && request.method === 'POST') {
        return finish(request, env, finished[1]);
      }
      if (url.pathname === '/v1/cloud/config' && request.method === 'GET') {
        const settings = await getAppSettings(env);
        return json({
          ok: true,
          activeCloudUrl: settings.activeCloudUrl || new URL(request.url).origin,
          pricing: {
            monthly: settings.pricingMonthly,
            yearly: settings.pricingYearly,
            lifetime: settings.pricingLifetime,
          },
        });
      }
      if (url.pathname === '/reset-password' && request.method === 'GET') {
        const token = url.searchParams.get('token') || '';
        const html = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Reset Password — File Share</title></head><body style="font-family:system-ui,sans-serif;max-width:420px;margin:48px auto;padding:16px"><h2>Reset Password</h2><p>Enter your new password (at least 6 characters).</p><input id="p" type="password" placeholder="New password" style="width:100%;padding:10px;margin:8px 0;box-sizing:border-box"><button onclick="go()" style="padding:10px 18px;background:#087f87;color:#fff;border:0;border-radius:8px;cursor:pointer">Update Password</button><p id="m"></p><script>async function go(){const r=await fetch('/v1/auth/reset-password',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({token:${JSON.stringify(token)},newPassword:document.getElementById('p').value})});const d=await r.json();document.getElementById('m').textContent=d.ok?'Password updated! You can now log in.':(d.error||'Failed');}</script></body></html>`;
        return new Response(html, {headers: {'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store'}});
      }
      if (url.pathname === '/health' && request.method === 'GET') {
        return json({ok: true, service: 'file-share', configured: true});
      }
      return fail('Not found', 404);
    } catch (e) {
      return fail('Request could not be completed', 500);
    }
  },

  async scheduled(event, env) {
    await cleanup(env);
  },
};
