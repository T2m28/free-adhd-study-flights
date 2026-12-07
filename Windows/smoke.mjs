// Run in a fresh browser profile. Capture only this application's viewport.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';

const file = path.resolve(process.argv[2] || (process.platform === 'win32'
  ? path.join(process.env.LOCALAPPDATA, 'Locked In Flight', 'Locked In Flight.html')
  : 'build/windows/Locked In Flight.html'));
await fs.access(file);
const browser = process.env.BROWSER_BINARY || (process.platform === 'win32'
  ? path.join(process.env['ProgramFiles(x86)'], 'Microsoft/Edge/Application/msedge.exe')
  : '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome');
const out = path.resolve(process.argv[3] || 'build/screenshots');
await fs.mkdir(out, { recursive: true });
const dir = await fs.mkdtemp(path.join(tmpdir(), 'locked-in-flight-smoke-'));
const proc = spawn(browser, ['--headless=new', '--no-first-run', '--no-default-browser-check',
  '--disable-background-networking', '--remote-debugging-port=0', '--remote-debugging-address=127.0.0.1',
  '--window-size=1365,850', '--user-data-dir=' + dir, 'about:blank'], { stdio: 'ignore' });
const failures = [], pending = new Map(), requests = [];
let ws, seq = 0;
async function until(fn, msg, ms = 16000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    try { const result = await fn(); if (result) return result; }
    catch (e) { if (!/Execution context was destroyed|Cannot find context|Inspected target navigated/.test(e.message)) throw e; }
    await sleep(120);
  }
  throw Error('Timed out: ' + msg);
}
function command(method, params = {}) {
  const id = ++seq;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { pending.delete(id); reject(Error(method + ' timed out')); }, 15000);
    pending.set(id, (v, err) => { clearTimeout(timer); err ? reject(Error(err.message)) : resolve(v); });
    ws.send(JSON.stringify({ id, method, params }));
  });
}
async function evaluate(expression) {
  const r = await command('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
  assert.equal(r.exceptionDetails, undefined, JSON.stringify(r.exceptionDetails));
  return r.result.value;
}
async function visible(s) {
  return evaluate(`Boolean(document.querySelector(${JSON.stringify(s)})?.checkVisibility())`);
}
async function click(s) {
  await until(() => visible(s), s);
  await evaluate(`document.querySelector(${JSON.stringify(s)}).click()`);
}
async function shot(name) {
  const { data } = await command('Page.captureScreenshot', { format: 'png', fromSurface: true });
  const image = Buffer.from(data, 'base64');
  assert.ok(image.length > 20000, 'Screenshot should contain a rendered scene');
  await fs.writeFile(path.join(out, name + '.png'), image);
}
try {
  const port = await until(async () => { try { return (await fs.readFile(path.join(dir, 'DevToolsActivePort'), 'utf8')).split(/\r?\n/)[0]; } catch { return ''; } }, 'Edge port');
  const pages = await (await fetch('http://127.0.0.1:' + port + '/json/list')).json();
  ws = new WebSocket(pages.find(p => p.type === 'page').webSocketDebuggerUrl);
  await new Promise((res, rej) => { ws.addEventListener('open', res, {once:true}); ws.addEventListener('error', rej, {once:true}); });
  ws.addEventListener('message', e => {
    const m = JSON.parse(e.data);
    if (m.id) { pending.get(m.id)?.(m.result, m.error); pending.delete(m.id); }
    if (m.method === 'Runtime.exceptionThrown') failures.push(m.params.exceptionDetails.text);
    if (m.method === 'Network.requestWillBeSent' && /^https?:/.test(m.params.request.url)) requests.push(m.params.request.url);
  });
  for (const domain of ['Runtime', 'Page', 'Network']) await command(domain + '.enable');
  await command('Network.setBlockedURLs', {urls:['http://*','https://*']});
  await command('Emulation.setDeviceMetricsOverride', { width:1365, height:850, deviceScaleFactor:1, mobile:false });
  await command('Page.navigate', { url: pathToFileURL(file).href });
  await until(() => visible('#start'), 'departure screen');
  assert.equal(await evaluate('document.documentElement.lang'), 'en');
  await evaluate('document.fonts.ready.then(() => true)');
  await until(() => evaluate("document.getElementById('earth-source')?.naturalWidth > 0 && document.getElementById('from-code')?.textContent === 'LHR'"), 'airport directory and Earth image');
  await until(() => evaluate("(() => {const c = document.querySelector('#overlay'); return c.getContext('2d').getImageData(0,0,c.width,c.height).data.some(x=>x>200)})()"), 'drawn map overlay');
  await click('#map-world'); await click('#map-plus');
  await click('#origin-open');
  await until(() => visible('#airport-query'), 'airport search');
  await evaluate(`{const input=document.querySelector('#airport-query'); input.value='BOS'; input.dispatchEvent(new Event('input',{bubbles:true}));}`);
  await until(() => visible('[data-airport="BOS"]'), 'Boston departure choice');
  await evaluate(`document.querySelector('[data-airport="BOS"]').focus()`);
  await command('Page.bringToFront');
  assert.equal(await evaluate('document.activeElement?.dataset.airport'), 'BOS');
  await command('Input.dispatchKeyEvent', {type:'keyDown', key:'Enter', code:'Enter', windowsVirtualKeyCode:13, text:'\r', unmodifiedText:'\r'});
  await command('Input.dispatchKeyEvent', {type:'keyUp', key:'Enter', code:'Enter', windowsVirtualKeyCode:13});
  await until(() => evaluate("document.querySelector('#from-code')?.textContent === 'BOS'"), 'keyboard airport selection');
  await click('#map-fit');
  await sleep(800);
  await shot('windows-departure');
  await click('#start');
  await until(() => visible('#pause'), 'active flight');
  await sleep(1400);
  await shot('windows-in-flight');
  await evaluate("(() => {const el=document.querySelector('#volume'); el.value='78'; el.dispatchEvent(new Event('input',{bubbles:true}));})()");
  assert.equal(await evaluate("document.querySelector('#volume-value').textContent"), '78%');
  await click('#pause');
  const paused = () => evaluate("/resume/i.test(document.querySelector('#pause')?.textContent || '')");
  await until(paused, 'pause state');
  await command('Page.navigate', {url:'about:blank'});
  await until(() => evaluate("document.URL === 'about:blank'"), 'unmounted app');
  await command('Page.navigate', {url:pathToFileURL(file).href});
  await until(() => visible('#pause'), 'restored flight');
  await until(paused, 'restored pause state');
  assert.equal(await evaluate("document.querySelector('#volume-value').textContent"), '78%');
  await click('#pause');
  await click('#end'); await click('#confirm-end'); await click('#log-open');
  await until(() => visible('#log-dialog'), 'flight log');
  await until(() => evaluate("/BOS/.test(document.querySelector('#log-list')?.innerText || '')"), 'saved Boston flight');
  const ax = await command('Accessibility.getFullAXTree');
  assert.ok(ax.nodes.some(n => n.role?.value === 'dialog' && n.name?.value === 'Flight log'), 'Log dialog should have an accessible name');
  await evaluate("document.getElementById('log-dialog').close()");
  await click('#start');
  // Simulate reopening after the scheduled landing, using the isolated test profile.
  await evaluate("(() => {const key='locked-in-flight.portable.v1',s=JSON.parse(localStorage.getItem(key)); s.flight.anchor-=604800000; localStorage.setItem(key,JSON.stringify(s));})()");
  await command('Page.reload');
  await until(() => evaluate("document.getElementById('panel-title')?.textContent==='Touchdown'"), 'scheduled landing after reopening');
  await click('#log-open');
  assert.equal(await evaluate("document.querySelectorAll('#log-list .log-row').length"), 2);
  assert.match(await evaluate("document.getElementById('log-list').textContent"), /Arrived/);
  assert.deepEqual(failures, [], 'Browser runtime errors');
  assert.deepEqual(requests, [], 'The offline edition made a network request');
  console.log('Passed launch, takeoff, pause, reload, resume, early ending, scheduled landing and logbook in an isolated offline session.');
} finally {
  ws?.close(); proc.kill();
  // Closing an app-mode Chromium process can release profile files asynchronously.
  await fs.rm(dir, {recursive:true, force:true, maxRetries:8, retryDelay:200}).catch(() => {});
}
