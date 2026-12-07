// Capture composited frames via CDP screencast; page bg forced to magenta.
const { chromium } = require('playwright');
const fs = require('fs'), path = require('path');
const file = path.resolve(process.argv[2]), secs = +(process.argv[3]||25), out = process.argv[4], thr = +(process.argv[5]||1);
fs.rmSync(out, { recursive: true, force: true }); fs.mkdirSync(out);
(async () => {
  const browser = await chromium.launch({ args: ['--autoplay-policy=no-user-gesture-required'] });
  const page = await browser.newPage({ viewport: { width: 640, height: 360 } });
  await page.addInitScript(() => {
    document.addEventListener('DOMContentLoaded', () => { document.documentElement.style.background = '#ff00ff'; });
    const seqs = [
      ['101_AP001_Intro_From_BP003', '101_AP001_Loop', '101_AP001_Outro_To_BP001'],
      ['101_AP003_Intro_From_BP004', '101_AP003_Loop', '101_AP003_Outro_To_BP003'],
      ['104_AP028_Intro_From_BP002', '104_AP028_Loop', '104_AP028_Outro_To_BP001'],
    ];
    let i = 0;
    window.__next = () => { const s = seqs[i++ % seqs.length];
      playCharacterClip('videos/'+s[0]+'.webm','videos/'+s[1]+'.webm','videos/'+s[2]+'.webm',4); };
    window.Android = { onClipSequenceEnded: () => setTimeout(window.__next, 0) };
  });
  const cdp = await page.context().newCDPSession(page);
  if (thr > 1) await cdp.send('Emulation.setCPUThrottlingRate', { rate: thr });
  let n = 0;
  cdp.on('Page.screencastFrame', async f => {
    fs.writeFileSync(path.join(out, String(n++).padStart(5,'0') + '_' + Math.round(f.metadata.timestamp*1000) + '.png'), Buffer.from(f.data, 'base64'));
    cdp.send('Page.screencastFrameAck', { sessionId: f.sessionId }).catch(()=>{});
  });
  await page.goto('file://' + file);
  await page.evaluate(() => window.__next());
  await page.waitForTimeout(1500);
  await cdp.send('Page.startScreencast', { format: 'png', everyNthFrame: 1 });
  await page.waitForTimeout(secs * 1000);
  await cdp.send('Page.stopScreencast');
  await browser.close();
  console.log('frames', n);
})();
