// Drives a Snoozy index.html in Chromium and counts "blank" frames: rendered
// frames where no visible <video> element has a presented frame on screen
// (i.e. Snoopy disappears and only the background shows = flicker).
// usage: node run.js <html-file> [seconds] [cpuThrottle]   (STRICT=1 also counts frames where a
// visible video has readyState<2, e.g. mid-seek; Chromium keeps the old frame then, so off by default)
const { chromium } = require('playwright');
const path = require('path');

const file = path.resolve(process.argv[2]);
const seconds = +(process.argv[3] || 30);
const throttle = +(process.argv[4] || 1);

const probe = `const process_strict = ${process.env.STRICT === '1'};
(() => {
  const st = { frames: 0, blank: 0, blankRuns: [], run: 0, seekWhilePlaying: 0, swaps: 0, everShown: false, errs: 0 };
  window.__st = st;
  const meta = new WeakMap();
  function track(v) {
    const m = { presented: false };
    meta.set(v, m);
    v.addEventListener('loadstart', () => { m.presented = false; });
    v.addEventListener('emptied', () => { m.presented = false; });
    v.addEventListener('seeking', () => { if (!v.paused && v.currentTime < 0.05 && v.played.length && !v.loop) st.seekWhilePlaying++; });
    v.addEventListener('error', () => { if (v.getAttribute('src')) st.errs++; });
    const cb = () => { m.presented = true; v.requestVideoFrameCallback(cb); };
    v.requestVideoFrameCallback(cb);
  }
  document.addEventListener('DOMContentLoaded', () => {
    document.querySelectorAll('video').forEach(track);
    const tick = () => {
      st.frames++;
      let ok = false;
      document.querySelectorAll('video').forEach(v => {
        const cs = getComputedStyle(v);
        const vis = cs.visibility !== 'hidden' && parseFloat(cs.opacity) > 0 && cs.display !== 'none';
        if (vis && meta.get(v).presented && (process_strict ? v.readyState >= 2 : true)) ok = true;
      });
      if (ok) { st.everShown = true; if (st.run) { st.blankRuns.push(st.run); st.run = 0; } }
      else if (st.everShown) { st.blank++; st.run++; (st.ctx=st.ctx||[]).length<8 && st.ctx.push([...document.querySelectorAll('video')].map(v=>{const cs=getComputedStyle(v);return [v.id,(v.getAttribute('src')||'-').split('/').pop().slice(0,22),cs.visibility[0],cs.opacity,'p'+(+meta.get(v).presented),'rs'+v.readyState,v.seeking?'SEEK':'',v.loop?'L':'',v.ended?'E':'',v.currentTime.toFixed(2)].join(' ')}).join(' | ')); }
      requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  });
})();`;

(async () => {
  const browser = await chromium.launch({ args: ['--autoplay-policy=no-user-gesture-required'] });
  const page = await browser.newPage({ viewport: { width: 1280, height: 720 } });
  page.on('console', m => { if (/error/i.test(m.text())) console.log('console:', m.text()); });
  page.on('pageerror', e => console.log('pageerror:', e.message));
  await page.addInitScript(probe);
  await page.addInitScript(() => {
    const seqs = [
      ['101_AP001_Intro_From_BP003', '101_AP001_Loop', '101_AP001_Outro_To_BP001'],
      ['101_AP003_Intro_From_BP004', '101_AP003_Loop', '101_AP003_Outro_To_BP003'],
      ['101_AP002_Intro_From_BP002', '101_AP002_Loop', '101_AP002_Outro_To_BP004'],
      ['104_AP028_Intro_From_BP002', '104_AP028_Loop', '104_AP028_Outro_To_BP001'],
    ];
    let i = 0;
    window.__sequences = 0;
    window.__next = () => {
      const s = seqs[i++ % seqs.length];
      window.__sequences++; (window.__t=window.__t||[]).push(performance.now());
      if (i % 3 === 0) playTransitionClip('videos/101_CM007_From_BP004_To_BP003.webm');
      else playCharacterClip('videos/' + s[0] + '.webm', 'videos/' + s[1] + '.webm', 'videos/' + s[2] + '.webm', 4);
    };
    window.Android = { onClipSequenceEnded: () => setTimeout(window.__next, 0) };
  });
  if (throttle > 1) {
    const cdp = await page.context().newCDPSession(page);
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: throttle });
  }
  await page.goto('file://' + file);
  await page.evaluate(() => window.__next());
  await page.waitForTimeout(seconds * 1000);
  const st = await page.evaluate(() => Object.assign({}, window.__st, { sequences: window.__sequences, t: window.__t }));
  const runs = st.blankRuns.slice().sort((a, b) => b - a);
  console.log(JSON.stringify({
    file: path.basename(file), throttle, frames: st.frames, blankFrames: st.blank,
    blankEvents: st.blankRuns.length, longestBlankRun: runs[0] || 0,
    seekAfterPlay: st.seekWhilePlaying, mediaErrors: st.errs, sequences: st.sequences, ctx: st.ctx, seqDurationsS: st.t.slice(1).map((x,i)=>((x-st.t[i])/1000).toFixed(2)).join(' '),
  }));
  await browser.close();
})();
