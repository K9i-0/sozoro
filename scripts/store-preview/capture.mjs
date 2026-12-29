#!/usr/bin/env node
// Captures the raw store screenshots from apps/mobile_preview, which runs
// Sozoro on iPhone 17 Pro, iPhone Duo (closed) and iPad Pro 13" (M5,
// landscape) side by side with multi_device_preview.
//
//   cd apps/mobile_preview && flutter run -d macos   # keep the window visible
//   node scripts/landing-preview/serve.mjs &           # LP Imagegen/Video/Audio after prepare.sh
//   node scripts/store-preview/capture.mjs <vm-service-ws-uri> [--only iphone|ipad|site]
//
// `--only site` takes the website-only iPhone captures. Pass --out for
// where to put them and --keys bot-chat,session-messaging to skip media.
//
// Each scenario is opened on every device at once; the iPhone and Duo
// captures use dark mode. The iPad uses light mode except for Dark Workspace.
// Files go to apps/mobile/fastlane/screenshots/en-US (override with --out).
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const args = process.argv.slice(2);
const uri = args.find((a) => a.startsWith('ws://'));
const option = (name) => {
  const i = args.indexOf(name);
  return i < 0 ? undefined : args[i + 1];
};
const only = option('--only');
const outDir = path.resolve(
  option('--out') ?? path.join(root, 'apps/mobile/fastlane/screenshots/en-US'),
);
if (!uri || (args.includes('--only') && !['iphone', 'ipad', 'site'].includes(only))) {
  console.error('usage: capture.mjs <ws://127.0.0.1:PORT/TOKEN=/ws> [--only iphone|ipad|site] [--keys key,...] [--out dir]');
  process.exit(64);
}

// [key, extension, scenario, extra wait in ms, tap key before capture]
const phoneShots = [
  ['01_running_sessions', 'ccpocket.navigateToStoreScenario', 'Self-Hosted Agents'],
  ['02_worker_messaging', 'ccpocket.mock.openScenario', 'LP Session Messaging'],
  ['03_task_progress', 'ccpocket.navigateToStoreScenario', 'Task Progress'],
  ['04_approval_list', 'ccpocket.navigateToStoreScenario', 'Approval List'],
  ['05_network_resilience', 'ccpocket.mock.openScenario', 'LP Network'],
  ['06_imagegen', 'ccpocket.mock.openScenario', 'LP Imagegen', 1500],
  ['07_personal_bots', 'ccpocket.mock.openScenario', 'LP Bot Chat'],
];
// Website-only captures.
const siteShots = [
  ['git-review', 'ccpocket.navigateToStoreScenario', 'Git Actions'],
  ['bot-chat', 'ccpocket.mock.openScenario', 'LP Bot Chat'],
  ['session-messaging', 'ccpocket.mock.openScenario', 'LP Session Messaging'],
  ['video', 'ccpocket.mock.openScenario', 'LP Video', 2000, 'file_peek_video_viewport'],
  ['audio', 'ccpocket.mock.openScenario', 'LP Audio', 2000],
];
const ipadShots = [
  ['01_workspace_overview', 'Workspace Overview'],
  ['02_workspace_explorer', 'Workspace Explorer'],
  ['03_approval_context', 'Approval In Context'],
  ['04_approval_queue', 'Approval Queue'],
  ['05_dark_workspace', 'Dark Workspace'],
];

// A partial refresh should never overwrite unrelated raw captures.
const keys = option('--keys')?.split(',');
const selected = (shots) => shots.filter(([key]) => !keys || keys.includes(key));
const available = { iphone: phoneShots, ipad: ipadShots, site: siteShots }[only]
  ?? [...phoneShots, ...ipadShots];
if (args.includes('--keys') && (!keys || keys.some((key) => !available.some(([k]) => k === key)))) {
  console.error('Choose --keys from:', available.map(([key]) => key).join(', '));
  process.exit(64);
}

const ws = new WebSocket(uri);
let nextId = 0;
const pending = new Map();
ws.onmessage = (event) => {
  const message = JSON.parse(event.data);
  const request = pending.get(message.id);
  if (!request) return;
  pending.delete(message.id);
  if (message.error) request.reject(new Error(JSON.stringify(message.error)));
  else request.resolve(message.result);
};
const rpc = (method, params = {}) =>
  new Promise((resolve, reject) => {
    const id = String(++nextId);
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
  });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let isolateId;
const ext = (name, params = {}) =>
  rpc(`ext.flutter.${name}`, { isolateId, ...params });

async function capture(device, file) {
  const target = path.join(outDir, file);
  await ext('multiDevicePreview.saveScreenshot', {
    path: target,
    device: String(device),
    frame: 'false',
  });
  console.log(`saved ${path.relative(root, target)}`);
}

async function open(extension, scenario, wait = 0, tapKey) {
  await ext('ccpocket.popToRoot');
  await sleep(500);
  await ext(extension, { scenario });
  await sleep(3000 + wait);
  if (tapKey) {
    await ext('marionette.tap', { key: tapKey });
    await sleep(800);
  }
}

ws.onopen = async () => {
  let previewReady = false;
  try {
    const vm = await rpc('getVM');
    isolateId = vm.isolates.find((i) => i.name === 'main')?.id ?? vm.isolates[0].id;
    const state = await ext('multiDevicePreview.getState');
    const index = (preset) => state.devices.find((d) => d.preset === preset)?.index;
    const iphone = index('apple-iphone-17-pro');
    const duo = index('apple-iphone-duo');
    const ipad = index('apple-ipad-pro-13-m5');

    await ext('ccpocket.setLocale', { locale: 'en' });
    previewReady = true;
    if (only === 'site') {
      await ext('ccpocket.setTheme', { theme: 'dark' });
      for (const [key, extension, scenario, wait, tapKey] of selected(siteShots)) {
        await open(extension, scenario, wait, tapKey);
        await capture(iphone, `${key}.png`);
      }
    } else if (only !== 'ipad') {
      await ext('ccpocket.setTheme', { theme: 'dark' });
      for (const [key, extension, scenario, wait, tapKey] of selected(phoneShots)) {
        await open(extension, scenario, wait, tapKey);
        if (iphone !== undefined) await capture(iphone, `${key}.png`);
        if (duo !== undefined) await capture(duo, `duo_${key}.png`);
      }
    }
    if (only !== 'iphone' && only !== 'site' && ipad !== undefined) {
      await ext('ccpocket.setTheme', { theme: 'light' });
      for (const [key, scenario] of selected(ipadShots)) {
        await open('ccpocket.navigateToStoreScenario', scenario);
        await capture(ipad, `ipad_${key}.png`);
      }
    }
  } catch (error) {
    console.error(error);
    process.exitCode = 1;
  } finally {
    try {
      if (previewReady && ws.readyState === WebSocket.OPEN) {
        await ext('ccpocket.popToRoot');
        // Dark Workspace restores its previous theme when the route exits.
        await sleep(500);
        await ext('ccpocket.setTheme', { theme: 'system' });
        await ext('ccpocket.setLocale', { locale: '' });
      }
    } finally {
      ws.close();
    }
  }
};
