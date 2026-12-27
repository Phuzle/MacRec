// Minimal SigV4 S3 client (browser, WebCrypto). Works with AWS S3, R2, B2, MinIO. Bucket needs CORS allowing PUT/POST/DELETE + ETag exposed.
const enc = new TextEncoder();
const hex = (b) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, '0')).join('');
const sha = async (d) => hex(await crypto.subtle.digest('SHA-256', typeof d === 'string' ? enc.encode(d) : d));
async function hmac(key, msg) {
  const k = await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return new Uint8Array(await crypto.subtle.sign('HMAC', k, enc.encode(msg)));
}
const uenc = (s) => encodeURIComponent(s).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase());

export const loadConfig = () => chrome.storage.local.get({ endpoint: '', region: 'us-east-1', bucket: '', prefix: 'macrec/', accessKey: '', secret: '', pathStyle: true, publicBase: '', presignHours: 168 });

export class S3 {
  constructor(c) { this.c = c; }
  target(key) {
    const c = this.c; const k = key.split('/').map(uenc).join('/');
    if (!c.endpoint) return c.pathStyle ? { host: `s3.${c.region}.amazonaws.com`, path: `/${c.bucket}/${k}`, origin: `https://s3.${c.region}.amazonaws.com` }
      : { host: `${c.bucket}.s3.${c.region}.amazonaws.com`, path: `/${k}`, origin: `https://${c.bucket}.s3.${c.region}.amazonaws.com` };
    const u = new URL(c.endpoint);
    return c.pathStyle ? { host: u.host, path: `/${c.bucket}/${k}`, origin: u.origin }
      : { host: `${c.bucket}.${u.host}`, path: `/${k}`, origin: `${u.protocol}//${c.bucket}.${u.host}` };
  }
  async req(method, key, query = {}, body = new Uint8Array(), headers = {}) {
    const t = this.target(key); const now = new Date();
    const amz = now.toISOString().replace(/[-:]/g, '').replace(/\.\d+/, ''); const day = amz.slice(0, 8);
    const ph = await sha(body);
    const h = { host: t.host, 'x-amz-content-sha256': ph, 'x-amz-date': amz, ...headers };
    const names = Object.keys(h).sort();
    const cq = Object.entries(query).map(([k, v]) => [uenc(k), uenc(v)]).sort((a, b) => (a[0] < b[0] ? -1 : 1)).map(([k, v]) => `${k}=${v}`).join('&');
    const canon = [method, t.path, cq, names.map((n) => `${n}:${h[n]}\n`).join(''), names.join(';'), ph].join('\n');
    const scope = `${day}/${this.c.region}/s3/aws4_request`;
    const sts = `AWS4-HMAC-SHA256\n${amz}\n${scope}\n${await sha(canon)}`;
    let k = await hmac(enc.encode('AWS4' + this.c.secret), day);
    for (const p of [this.c.region, 's3', 'aws4_request']) k = await hmac(k, p);
    const sig = hex(await hmac(k, sts));
    const { host, ...send } = h;
    send.Authorization = `AWS4-HMAC-SHA256 Credential=${this.c.accessKey}/${scope}, SignedHeaders=${names.join(';')}, Signature=${sig}`;
    const res = await fetch(`${t.origin}${t.path}${cq ? '?' + cq : ''}`, { method, headers: send, body: method === 'GET' || method === 'DELETE' ? undefined : body });
    if (!res.ok) throw new Error(`S3 ${res.status}: ${(await res.text()).slice(0, 200)}`);
    return res;
  }
  async upload(blob, key, onProgress = () => {}) {
    const part = 16 * 1024 * 1024; const ct = blob.type || 'video/mp4';
    if (blob.size <= part) { await this.req('PUT', key, {}, new Uint8Array(await blob.arrayBuffer()), { 'content-type': ct }); onProgress(1); }
    else {
      const init = await (await this.req('POST', key, { uploads: '' }, new Uint8Array(), { 'content-type': ct })).text();
      const uid = /<UploadId>(.*?)<\/UploadId>/.exec(init)?.[1]; if (!uid) throw new Error('No UploadId');
      try {
        const parts = [];
        for (let i = 0, n = 1; i < blob.size; i += part, n++) {
          const r = await this.req('PUT', key, { partNumber: String(n), uploadId: uid }, new Uint8Array(await blob.slice(i, i + part).arrayBuffer()));
          parts.push(`<Part><PartNumber>${n}</PartNumber><ETag>${r.headers.get('ETag')}</ETag></Part>`);
          onProgress(Math.min(1, (i + part) / blob.size));
        }
        await this.req('POST', key, { uploadId: uid }, enc.encode(`<CompleteMultipartUpload>${parts.join('')}</CompleteMultipartUpload>`), { 'content-type': 'application/xml' });
      } catch (e) { await this.req('DELETE', key, { uploadId: uid }).catch(() => {}); throw e; }
    }
    return this.link(key);
  }
  async link(key) {
    const c = this.c;
    if (c.publicBase) return c.publicBase.replace(/\/+$/, '') + '/' + key.split('/').map(uenc).join('/');
    const t = this.target(key); const amz = new Date().toISOString().replace(/[-:]/g, '').replace(/\.\d+/, ''); const day = amz.slice(0, 8);
    const scope = `${day}/${c.region}/s3/aws4_request`;
    const q = { 'X-Amz-Algorithm': 'AWS4-HMAC-SHA256', 'X-Amz-Credential': `${c.accessKey}/${scope}`, 'X-Amz-Date': amz, 'X-Amz-Expires': String(Math.min(c.presignHours * 3600, 604800)), 'X-Amz-SignedHeaders': 'host' };
    const cq = Object.entries(q).map(([k, v]) => [uenc(k), uenc(v)]).sort((a, b) => (a[0] < b[0] ? -1 : 1)).map(([k, v]) => `${k}=${v}`).join('&');
    const sts = `AWS4-HMAC-SHA256\n${amz}\n${scope}\n${await sha(['GET', t.path, cq, `host:${t.host}\n`, 'host', 'UNSIGNED-PAYLOAD'].join('\n'))}`;
    let k = await hmac(enc.encode('AWS4' + c.secret), day);
    for (const p of [c.region, 's3', 'aws4_request']) k = await hmac(k, p);
    return `${t.origin}${t.path}?${cq}&X-Amz-Signature=${hex(await hmac(k, sts))}`;
  }
}
