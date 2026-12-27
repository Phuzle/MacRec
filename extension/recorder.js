import { S3, loadConfig } from './s3.js';

const $ = (id) => document.getElementById(id);
let rec, chunks = [], streams = [], ctx, timer, t0;
const log = (m) => ($('log').textContent += m + '\n');

function pickMime() {
  for (const m of ['video/mp4;codecs=avc1,mp4a.40.2', 'video/webm;codecs=vp9,opus', 'video/webm;codecs=vp8,opus', 'video/webm'])
    if (MediaRecorder.isTypeSupported(m)) return m;
  return '';
}

$('start').onclick = async () => {
  try {
    const screen = await navigator.mediaDevices.getDisplayMedia({
      video: { frameRate: 60, width: { ideal: 3840 }, height: { ideal: 2160 } },
      audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false },
      preferCurrentTab: false, systemAudio: 'include', selfBrowserSurface: 'exclude',
    });
    streams.push(screen);
    ctx = new AudioContext({ sampleRate: 48000 });
    const dest = ctx.createMediaStreamDestination();
    if (screen.getAudioTracks().length) ctx.createMediaStreamSource(new MediaStream(screen.getAudioTracks())).connect(dest);
    if ($('mic').checked) {
      const c = $('clean').checked;
      const mic = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: c, noiseSuppression: c, autoGainControl: c, channelCount: 1 } });
      streams.push(mic);
      const src = ctx.createMediaStreamSource(mic);
      // light voice polish: high-pass + gentle compressor
      const hp = ctx.createBiquadFilter(); hp.type = 'highpass'; hp.frequency.value = 80;
      const comp = ctx.createDynamicsCompressor(); comp.threshold.value = -24; comp.ratio.value = 3;
      src.connect(hp).connect(comp).connect(dest);
    }
    const out = new MediaStream([...screen.getVideoTracks(), ...dest.stream.getAudioTracks()]);
    const mime = pickMime();
    rec = new MediaRecorder(out, { mimeType: mime, videoBitsPerSecond: 12_000_000, audioBitsPerSecond: 192_000 });
    chunks = [];
    rec.ondataavailable = (e) => e.data.size && chunks.push(e.data);
    rec.onstop = () => finish(mime);
    screen.getVideoTracks()[0].addEventListener('ended', () => rec.state !== 'inactive' && rec.stop());
    rec.start(1000);
    t0 = Date.now();
    timer = setInterval(() => { const s = ((Date.now() - t0) / 1000) | 0; $('time').textContent = String((s / 60) | 0).padStart(2, '0') + ':' + String(s % 60).padStart(2, '0'); }, 500);
    $('start').disabled = true; $('stop').disabled = false;
  } catch (e) { log('Could not start: ' + e.message); }
};
$('stop').onclick = () => rec && rec.state !== 'inactive' && rec.stop();

async function finish(mime) {
  clearInterval(timer);
  streams.forEach((s) => s.getTracks().forEach((t) => t.stop())); streams = [];
  ctx && ctx.close();
  $('start').disabled = false; $('stop').disabled = true;
  const ext = mime.includes('mp4') ? 'mp4' : 'webm';
  const blob = new Blob(chunks, { type: mime.split(';')[0] });
  const name = `macrec-${new Date().toISOString().replace(/[:.]/g, '-')}.${ext}`;
  const url = URL.createObjectURL(blob);
  $('preview').src = url; $('preview').hidden = false;
  log(`Recorded ${(blob.size / 1e6).toFixed(1)} MB (${ext})`);
  if ($('dl').checked) chrome.downloads.download({ url, filename: name });
  if ($('upload').checked) {
    try {
      const cfg = await loadConfig();
      if (!cfg.bucket || !cfg.accessKey || !cfg.secret) throw new Error('Configure S3 in extension settings first');
      $('prog').hidden = false;
      const link = await new S3(cfg).upload(blob, (cfg.prefix || '') + name, (p) => ($('prog').value = p));
      await navigator.clipboard.writeText(link).catch(() => {});
      log('Uploaded. Link copied:\n' + link);
    } catch (e) { log('Upload failed: ' + e.message); }
  }
}
