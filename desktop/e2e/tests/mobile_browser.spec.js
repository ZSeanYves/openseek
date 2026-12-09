import { test, expect } from './support/test.js';
import { readFile } from 'node:fs/promises';
import { DesktopBrowserHarness } from './support/desktop_browser_harness.js';
import { CloudHarness, authOrigin, importedSession, sessionA, sessionB, sessionC } from './support/cloud_harness.js';

// Exercise the browser packager's normal HTML, CSS and frontend bundle.
// Only the remote account and host responses contain fixture data.
async function installConsole(page) {
  const app = new DesktopBrowserHarness(page);
  await app.install();
  return app;
}

test.use({ viewport: { width: 393, height: 851 }, isMobile: true, hasTouch: true });

async function installIPhoneConsole(page) {
  const shell = new URL('../../../ios/MoonBit365/', import.meta.url);
  const [composer, surfaces, navigation, style] = await Promise.all(
    ['ConsoleComposer.js', 'ConsoleSurfaces.js', 'ConsoleNavigation.js', 'ConsoleMobile.css'].map(name => readFile(new URL(name, shell), 'utf8')),
  );
  const cloud = new CloudHarness(page);
  await cloud.install();
  // Supply the same app marker and WebKit message destination as the iPhone.
  await page.addInitScript({ content: `
    Object.defineProperty(navigator, 'userAgent', { value: navigator.userAgent + ' SeekMoonIOS/0.1.0' });
    window.iphone = {act(group, id = '') {
      const owner = group === 'panel' || group === 'skills' ? this.panel : this.update;
      return window.consoleShellV1.perform(owner?.data?.token, group, id);
    },
      refresh() { return window.consoleShellV1.refresh(this.update.data.token); }};
    window.webkit = { messageHandlers: {
      consoleComposerV1: {postMessage(message) { if (message.event === 'state') window.iphone.composer = message; }},
      consoleCloudHistoryV1: { postMessage(rows) { window.iphone.history = rows; } },
      consoleShellV1: { postMessage(message) {
      window.iphone[message.event] = message;
      if (message.event === 'glass' && message.data.transfer)
        queueMicrotask(() => window.consoleShellV1.glassPrepared(message.data.transfer.token, true));
    } } } };
    ${composer}
    {
      const mobile = {style: ${JSON.stringify(style)}, nativeMenu: true, hostedGlass: true};
      ${surfaces}
      ${navigation}
    }
  ` });
  return cloud;
}

test('iPhone opens Cloud history by account and session without web sidebar buttons', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  cloud.sessionIds.push(sessionC);
  cloud.archived.add(sessionC);
  cloud.titles.set(sessionB, cloud.titles.get(sessionA));
  cloud.sessionSettings.set(sessionB, { updated_at: 2000 });
  await page.addInitScript(() => {
    // Model a web redesign before the first sidebar snapshot reaches the shell.
    new MutationObserver(() => {
      for (const button of document.querySelectorAll('aside button.conversation-open')) button.remove();
    }).observe(document, { childList: true, subtree: true });
  });
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const rows = () => page.evaluate(() => window.iphone.history);
  const first = { id: { account: '123', session: sessionA }, title: 'Cloud fixture A', current: true };
  const second = { id: { account: '123', session: sessionB }, title: first.title, current: false };
  await expect.poll(rows).toEqual([second, first]);
  const result = await page.evaluate(({id, archived}) => {
    const { open } = window.consoleCloudHistoryV1;
    return [open('another-account', id.session), open(id.account, archived), open(id.account, id.session)];
  }, { id: second.id, archived: sessionC });
  expect(result).toEqual([false, false, true]);
  await expect(page).toHaveURL(authOrigin + '/cloud/session/' + sessionB);
  await expect.poll(rows).toEqual([{ ...second, current: true }, { ...first, current: false }]);
});

test('Android opens Cloud history and sends from its web editor', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = new CloudHarness(page);
  await cloud.install();
  const bridge = await readFile(new URL('../../../android/app/src/main/res/raw/console_bridge.js', import.meta.url), 'utf8');
  await page.addInitScript({ content: `
    Object.defineProperty(navigator, 'userAgent', { value: navigator.userAgent + ' SeekMoonAndroid/0.1.0 SeekMoonNativeNav/1' });
    window.openseekAndroidNav = { postMessage(raw) {
      const message = JSON.parse(raw);
      if (message.event === 'update') window.androidCatalog = message.data;
      if (message.event === 'panel') window.androidPanel = message;
    } };
    ${bridge}({style: ''});
  ` });
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const chat = () => page.evaluate(() => window.androidCatalog?.chats.find(row => row.title === 'Cloud fixture B'));
  await expect.poll(chat).toMatchObject({ current: false });
  const { id } = await chat();
  expect(await page.evaluate(id => window.__openseekNavAction('chat', id), id)).toBe(true);
  await expect(page).toHaveURL(authOrigin + '/cloud/session/' + sessionB);
  await expect.poll(chat).toMatchObject({ current: true });
  await page.locator('#task').fill('From the Android editor');
  await page.locator('#send').click();
  await expect.poll(() => cloud.postCount).toBe(1);
  expect(cloud.histories.get(sessionB).messages.find(message => message.kind === 'user').data.content).toBe('From the Android editor');
  await expect(page.locator('#transcript')).toContainText('您好 🌙 — calculation complete.');
  await expect(page.locator('#stop')).toHaveCount(0);
  await expect.poll(() => page.evaluate(() => window.androidCatalog?.remote.devices)).toEqual([
    expect.objectContaining({id: 'remote.device-a', online: true}),
  ]);
  expect(await page.evaluate(() => typeof window.consoleShellV1)).toBe('undefined');
  expect(await page.evaluate(() => window.__openseekNavAction('tool', 'settings'))).toBe(true);
  const panel = () => page.evaluate(() => window.androidPanel?.data);
  await expect.poll(panel).toMatchObject({overview: true});
  const remote = (await panel()).sections.find(section => section.sourceID === 'settings-tab-remote');
  expect(await page.evaluate(id => window.__openseekSettingsAction(id), remote.id)).toBe(true);
  await expect.poll(panel).toMatchObject({hosted: false, rows: [expect.objectContaining({title: 'Test Mac'})]});
});

test('iPhone navigation starts a Cloud draft and opens the Skills and Settings panels', { tag: '@webkit-layout' }, async ({ page }) => {
  await installIPhoneConsole(page);
  await page.goto(authOrigin + '/cloud');
  const act = (action, id = '') => page.evaluate(([a, i]) => window.iphone.act(a, i), [action, id]);
  await expect.poll(() => page.evaluate(() => window.iphone.update?.data)).toMatchObject({
    account: 'octocat', canCreate: true, canImport: true,
    tools: expect.arrayContaining([{id: 'skills', title: expect.any(String), enabled: true},
      {id: 'settings', title: expect.any(String), enabled: true}]),
  });
  expect(await act('newCloud')).toBe(true);
  await expect.poll(() => page.evaluate(() => window.iphone.composer?.data?.disabled)).toBe(false);
  expect(await act('tool', 'skills')).toBe(true);
  const panel = () => page.evaluate(() => window.iphone.panel);
  await expect.poll(panel).toMatchObject({mode: 'list'});
  expect(await page.evaluate(() => window.iphone.act('skills', window.iphone.panel.data.close.id))).toBe(true);
  await expect(page.locator('#skills-dialog')).toBeHidden();
  await expect.poll(panel).toMatchObject({mode: null, data: null});
  await expect(page.locator('[data-ios-native-menu]')).toBeAttached();
  expect(await act('tool', 'settings')).toBe(true);
  await expect.poll(panel).toMatchObject({
    mode: 'settings',
    data: {overview: true, hosted: true, section: 'general', identity: {name: 'octocat'}},
  });
});

test('iPhone settings commands survive renamed web controls and expire with their page', { tag: '@webkit-layout' }, async ({ page }) => {
  await installIPhoneConsole(page);
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  await expect.poll(() => page.evaluate(() => window.iphone.update?.data?.account)).toBe('octocat');
  const token = await page.evaluate(() => window.iphone.update.data.token);
  expect(await page.evaluate(() => window.iphone.act('tool', 'settings'))).toBe(true);
  const panel = () => page.evaluate(() => window.iphone.panel?.data);
  await expect.poll(panel).toMatchObject({overview: true});
  const devices = (await panel()).sections.find(section => section.sourceID === 'remote');
  // The native screen still has to open Devices without finding a tab or using its label.
  await page.locator('#settings-tab-remote').evaluate(button => {
    button.className = 'redesigned-tab';
    button.textContent = 'Changed web label';
    button.addEventListener('click', event => event.stopImmediatePropagation(), {capture: true});
  });
  expect(await page.evaluate(id => window.iphone.act('panel', id), devices.id)).toBe(true);
  await expect.poll(panel).toMatchObject({section: 'remote', rows: [expect.objectContaining({title: 'Test Mac'})]});
  const remove = (await panel()).rows[0].controls.find(action => action.sourceID === 'remove');
  await page.locator('#settings-panel-remote button').evaluateAll(buttons => buttons.forEach(button => {
    button.addEventListener('click', event => event.stopImmediatePropagation(), {capture: true});
  }));
  expect(await page.evaluate(id => window.iphone.act('panel', id), remove.id)).toBe(true);
  await expect(page.locator('#remove-device-dialog')).toBeVisible();
  expect(await page.evaluate(id => window.iphone.act('panel', id), remove.id)).toBe(false);
  await page.getByRole('button', {name: 'Cancel', exact: true}).click();
  await expect.poll(panel).toMatchObject({section: 'remote'});
  await page.goto(authOrigin + '/cloud/session/' + sessionB);
  await expect.poll(() => page.evaluate(() => window.iphone.update?.data?.canCreate)).toBe(true);
  expect(await page.evaluate(old => window.consoleShellV1.perform(old, 'newCloud', ''), token)).toBe(false);
  await expect(page).toHaveURL(authOrigin + '/cloud/session/' + sessionB);
});

test('iPhone native edits and actions reach only the mounted Cloud draft', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  cloud.manualTasks = true;
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const state = () => page.evaluate(() => window.iphone.composer?.data);
  const act = (token, action, payload) => page.evaluate(([t, a, p]) => window.consoleComposerV1.perform(t, a, p),
    [token, action, {revision: 1, ...payload}]);
  await expect.poll(state).toMatchObject({disabled: false, text: ''});
  const {token} = await state();
  const text = '第一行 🌙\nSecond line';
  const edit = {revision: 1, text};
  const dialog = page.getByRole('dialog');
  expect(await page.evaluate(() => window.iphone.act('tool', 'settings'))).toBe(true);
  await expect(dialog).toBeVisible();
  expect(await act(token, 'edit', edit)).toBe(true);
  expect(await act(token, 'send', {intent: 'send', text})).toBe(false);
  await expect.poll(() => page.evaluate(() => window.iphone.panel?.mode)).toBe('settings');
  expect(await page.evaluate(() => window.iphone.act('panel', window.iphone.panel.data.close))).toBe(true);
  await expect(dialog).toBeHidden();
  await expect.poll(state).toMatchObject({text, actions: expect.arrayContaining([{id: 'send', intent: 'send', label: 'Send', enabled: true}])});
  // The native renderer owns these controls. Opening, editing and sending a
  // draft must work when the web composer renders only its supplementary UI.
  await expect(page.locator('.composer textarea, .composer #send')).toHaveCount(0);
  expect(await act(token, 'edit', {...edit, text: 'late UIKit echo'})).toBe(false);
  expect(await act(token, 'send', {intent: 'send', revision: 0, text})).toBe(false);
  expect(await act(token, 'send', {intent: 'queue', text})).toBe(false);
  expect(await act(token, 'send', {intent: 'send', text})).toBe(true);
  await expect.poll(() => cloud.postCount).toBe(1);
  expect(cloud.histories.get(sessionA).messages.find(message => message.kind === 'user').data.content).toBe(text);
  await expect.poll(state).toMatchObject({text: '', actions: expect.arrayContaining([{id: 'stop', intent: 'stop', label: 'Stop', enabled: true}])});
  expect(await act(token, 'stop', {intent: 'stop', text: ''})).toBe(true);
  await expect.poll(() => cloud.controlState(sessionA).data.status).toBe('stopping');
  expect(await page.evaluate(() => window.iphone.act('newCloud', ''))).toBe(true);
  await expect.poll(state).toMatchObject({token: expect.not.stringMatching(token), text: ''});
  expect(await act(token, 'edit', {...edit, revision: 2})).toBe(false);
  expect(await act(token, 'send', {intent: 'send', text})).toBe(false);
  await expect.poll(state).toMatchObject({text: '', revision: 0});
  expect(cloud.postCount).toBe(1);
});

test('iPhone jumps to the live tail through the current transcript action', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  const content = Array.from({length: 75}, (_, line) => 'Answer line ' + line).join('\n\n');
  cloud.historyTurns.set(sessionA, [{
    messages: [{task_id: 'turn-1', kind: 'user', data: {}, created_at: 1, id: 1, engine_sequence: 1}],
    events: [
      {sequence: 1, item: {kind: 'user', payload: {content: 'Question'}}},
      {sequence: 2, item: {kind: 'assistant', payload: {content}}},
      {sequence: 3, item: {kind: 'terminal', payload: {kind: 'finished'}}},
    ],
  }]);
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const transcript = page.locator('#transcript');
  await expect(transcript).toContainText('Answer line 74');
  await expect.poll(() => transcript.evaluate(node => node.scrollTop)).toBeGreaterThan(500);
  await transcript.evaluate(node => { node.scrollTop -= 500; });
  await expect.poll(() => page.evaluate(() => !!window.iphone.glass?.data?.jump)).toBe(true);
  await page.locator('[data-ios-anchor=jump]').evaluate(button => button.addEventListener(
    'click', event => event.stopImmediatePropagation(), {capture: true},
  ));
  expect(await page.evaluate(() => window.consoleShellV1.jumpLatest(window.iphone.glass.data.owner))).toBe(true);
  await expect.poll(() => page.evaluate(() => window.iphone.glass?.data?.jump)).toBeNull();
  await expect.poll(() => transcript.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop)).toBeLessThan(2);
});

test('iPhone passes pasted images and Return to the active workspace composer', {tag: '@webkit-layout'}, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  await page.goto(authOrigin + '/device/device-a/chat/session/session-1');
  const current = () => page.evaluate(() => window.iphone.composer?.data);
  await expect.poll(current).toMatchObject({disabled: false, actions: expect.arrayContaining([expect.objectContaining({id: 'attach'})])});
  const {token} = await current();
  const image = {name: 'sample.png', type: 'image/png', base64: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aCfoAAAAASUVORK5CYII='};
  expect(await page.evaluate(([t, file]) => window.consoleComposerV1.perform(t, 'paste', file), [token, image])).toBe(true);
  await expect(page.locator('.composer-image img')).toBeVisible();
  const text = '检查这张图';
  expect(await page.evaluate(([t, text]) => window.consoleComposerV1.perform(t, 'edit', {text, revision: 1}), [token, text])).toBe(true);
  expect(await page.evaluate(([t, text]) => window.consoleComposerV1.perform(t, 'key', {text, revision: 1, key: 'Enter'}), [token, text])).toBe(true);
  await expect.poll(() => cloud.device.requests.filter(r => r.method === 'agent.start').map(r => r.params)).toEqual([
    expect.objectContaining({task: text, images: ['data:image/png;base64,' + image.base64]}),
  ]);
});

test('iPhone Return accepts a completion and only the goal editor can set the goal', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  await page.goto(authOrigin + '/device/device-a/chat/session/session-1');
  const state = () => page.evaluate(() => window.iphone.composer?.data);
  const perform = (token, action, args) => page.evaluate(([t, a, p]) => window.consoleComposerV1.perform(t, a, p), [token, action, args]);
  await expect.poll(state).toMatchObject({disabled: false, goal: false});
  const message = await state();
  const command = {revision: 1, text: '/goal'};
  expect(await perform(message.token, 'edit', command)).toBe(true);
  await expect.poll(state).toMatchObject({completion: true});
  expect(await perform(message.token, 'key', {...command, key: 'Enter'})).toBe(true);
  await expect.poll(state).toMatchObject({goal: true, revision: 0});
  const goal = await state();
  expect(goal.token).not.toBe(message.token);
  expect(await perform(message.token, 'edit', {revision: 2, text: 'late message'})).toBe(false);
  const edit = {revision: 1, text: '把第二批交给 review'};
  expect(await perform(goal.token, 'edit', edit)).toBe(true);
  expect(await perform(goal.token, 'goal', {...edit, intent: 'setGoal'})).toBe(true);
  await expect.poll(() => cloud.device.requests.filter(r => r.method === 'agent.command').map(r => r.params.command))
    .toEqual([{command: 'goal', action: 'set', text: edit.text}]);
  expect(cloud.device.requests.some(r => r.method === 'agent.start')).toBe(false);
});

test('iPhone hands a provisional Cloud message over to history exactly once', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  cloud.manualTasks = true;
  let release;
  cloud.pauseCreate = new Promise(done => { release = done; });
  await page.goto(authOrigin + '/cloud');
  await expect.poll(() => page.evaluate(() => window.iphone.update?.data?.canCreate)).toBe(true);
  await page.evaluate(() => window.iphone.act('newCloud', ''));
  const state = () => page.evaluate(() => window.iphone.composer?.data);
  await expect.poll(state).toMatchObject({disabled: false, text: ''});
  const {token} = await state();
  const text = 'Keep one copy of this turn';
  const command = (action, args) => page.evaluate(([t, a, p]) => window.consoleComposerV1.perform(t, a, p), [token, action, {text, revision: 1, ...args}]);
  const bubbles = page.locator('#transcript .msg.user').filter({hasText: text});
  try {
    expect(await command('edit')).toBe(true);
    await expect.poll(state).toMatchObject({text, revision: 1});
    expect(await command('send', {intent: 'send'})).toBe(true);
    await expect.poll(state).toMatchObject({sending: true});
    await expect(bubbles).toHaveCount(1);
    expect(await command('send', {intent: 'send'})).toBe(false);
  } finally { release(); }
  await expect(page).toHaveURL(authOrigin + '/cloud/session/' + sessionC);
  await expect.poll(() => cloud.postCount).toBe(1);
  await expect.poll(state).toMatchObject({text: '', sending: false});
  await expect(bubbles).toHaveCount(1);
  expect(cloud.histories.get(sessionC).messages.filter(message => message.kind === 'user')).toHaveLength(1);
});

test('iPhone remote projects keep device identities, project history and actions together', async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  // Native Workspaces still needs the project tree with Project focus saved.
  await page.addInitScript(() => localStorage.setItem('openseek.work_sidebar_layout', 'recent'));
  cloud.device.liveSessions = Array.from({ length: 9 }, (_, index) => ({
    id: 'session-' + (index + 1), title: 'First Mac chat ' + (index + 1), updated_at_ms: 10 - index,
  }));
  const other = new DesktopBrowserHarness(page);
  other.liveSessions = [{ id: 'session-1', title: 'Other Mac chat', updated_at_ms: 1 }];
  await page.routeWebSocket('**/v2/devices/device-b/ws?*', socket => {
    socket.onMessage(async raw => {
      const request = JSON.parse(raw.toString());
      if (request.id !== undefined) socket.send(JSON.stringify({
        jsonrpc: '2.0', id: request.id, result: await other.replyFor(request),
      }));
    });
    socket.send(JSON.stringify({ jsonrpc: '2.0', method: 'agent.connected', params: { protocol: other.hostProtocol } }));
  });
  await page.route('**/v2/devices', route => route.fulfill({ json: { devices: [
    { id: 'device-a', name: 'Lab Mac', hostname: 'east.local', online: true },
    { id: 'device-b', name: 'Lab Mac', hostname: 'west.local', online: true },
    { id: 'offline', name: 'Office Mac', online: false },
  ] } }));
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const remote = () => page.evaluate(() => window.iphone.update?.data?.remote);
  const act = (action, id) => page.evaluate(([action, id]) => window.iphone.act(action, id), [action, id]);
  await expect.poll(remote).toMatchObject({
    devices: [
      { id: 'remote.device-a', name: 'Lab Mac', hostname: 'east.local', online: true },
      { id: 'remote.device-b', name: 'Lab Mac', hostname: 'west.local', online: true },
      { id: 'remote.offline', online: false },
    ],
    projects: expect.arrayContaining([
      expect.objectContaining({ channel: 'remote.device-a', hasMore: true }),
      expect.objectContaining({ channel: 'remote.device-b', chats: [expect.objectContaining({ title: 'Other Mac chat' })] }),
    ]),
    loading: false,
  });
  const catalog = await remote();
  const first = catalog.projects.find(p => p.channel === 'remote.device-a');
  const second = catalog.projects.find(p => p.channel === 'remote.device-b');
  expect(first.title).toBe(second.title);
  expect(first.id).not.toBe(second.id);
  expect(catalog.projects).toHaveLength(2);
  expect(JSON.stringify(catalog)).not.toContain('Cloud fixture');
  await page.locator('aside .workspace-row').evaluateAll(rows => rows.forEach(row => {
    row.classList.replace('workspace-row', 'redesigned-workspace');
    row.querySelectorAll('button').forEach(button => button.addEventListener('click', event => event.stopImmediatePropagation(), {capture: true}));
  }));
  expect(await act('more', first.id)).toBe(true);
  await expect.poll(async () => (await remote()).projects.find(p => p.id === first.id)?.chats.length).toBe(9);
  expect(await act('chat', second.chats[0].id)).toBe(true);
  await expect(page).toHaveURL(/\/device\/device-b\/chat\/session\/session-1/);
  expect(await act('newWork', first.id)).toBe(true);
  await expect(page).toHaveURL(/\/device\/device-a\/chat(?!\/session)/);
  await expect.poll(() => page.evaluate(() => window.iphone.composer?.data?.disabled)).toBe(false);

  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  await expect.poll(async () => (await remote())?.projects.length).toBe(2);
  cloud.device.notify('agent.connected', { protocol: cloud.device.hostProtocol - 1 });
  await expect.poll(remote).toMatchObject({
    devices: [
      { id: 'remote.device-a', online: true, projectNotice: {kind: 'incompatible', text: 'Incompatible version'} },
      { id: 'remote.device-b', projectNotice: null },
      { id: 'remote.offline', projectNotice: null },
    ],
    projects: [{ channel: 'remote.device-b' }],
  });
});

test('iPhone workspaces distinguish a pending or failed project read from an empty result', async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  const list = Promise.withResolvers();
  cloud.device.onRpc('workspace.list', () => list.promise);
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const remote = () => page.evaluate(() => window.iphone.update?.data?.remote);
  await expect.poll(() => cloud.device.requests.some(request => request.method === 'workspace.list')).toBe(true);
  await expect.poll(remote).toMatchObject({devices: [{projectNotice: {kind: 'loading'}}], projects: []});
  list.resolve({workspaces: [], chat_root: cloud.device.chatRoot});
  await expect.poll(remote).toMatchObject({devices: [{projectNotice: null}], projects: []});

  cloud.device.rpcErrors.set('workspace.list', 'Cannot read workspace registry');
  cloud.device.notify('agent.connected', {protocol: cloud.device.hostProtocol});
  await expect.poll(remote).toMatchObject({
    devices: [{projectNotice: {kind: 'failed', text: expect.stringContaining('Cannot read workspace registry')}}],
    projects: [],
  });
  cloud.device.rpcErrors.delete('workspace.list');
  await page.evaluate(() => window.iphone.refresh());
  await expect.poll(remote).toMatchObject({devices: [{projectNotice: null}], projects: []});
});

test('iPhone workspace refresh picks up a restarted computer and rechecks a rejected handshake', async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  const supported = cloud.device.hostProtocol;
  let online = false;
  let rosterStatus = 200;
  let requests = 0;
  let pending;
  await page.route('**/v2/devices', async route => {
    requests++;
    if (pending) await pending.promise;
    await route.fulfill({status: rosterStatus, json: {devices: [{id: 'device-a', name: 'Test Mac', online}]}});
  });
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  const remote = () => page.evaluate(() => window.iphone.update?.data?.remote);
  const refresh = () => page.evaluate(() => window.iphone.refresh());
  await expect.poll(remote).toMatchObject({devices: [{online: false}], projects: [], loading: false});
  const before = requests;
  online = true;
  cloud.device.hostProtocol = supported - 1;
  pending = Promise.withResolvers();
  expect(await page.evaluate(() => {
    const first = window.iphone.refresh();
    window.refreshFinished = false;
    first.then(() => { window.refreshFinished = true; });
    return first === window.iphone.refresh();
  })).toBe(true);
  await expect.poll(() => requests).toBe(before + 1);
  await expect.poll(remote).toMatchObject({loading: true, devices: [{id: 'remote.device-a'}]});
  expect(await page.evaluate(() => window.refreshFinished)).toBe(false);
  pending.resolve();
  pending = null;
  await expect.poll(() => page.evaluate(() => window.refreshFinished)).toBe(true);
  await expect.poll(remote).toMatchObject({devices: [{online: true, projectNotice: {kind: 'incompatible'}}]});
  expect(cloud.device.requests.some(request => request.method === 'workspace.list')).toBe(false);

  online = false;
  await refresh();
  await expect.poll(remote).toMatchObject({devices: [{online: false, projectNotice: null}]});
  online = true;
  cloud.device.hostProtocol = supported;
  await refresh();
  await expect.poll(remote).toMatchObject({devices: [{projectNotice: null}], projects: [{channel: 'remote.device-a'}]});
  const connections = cloud.device.socketTickets.length;
  rosterStatus = 503;
  await refresh();
  await expect.poll(remote).toMatchObject({loading: false, error: expect.stringContaining('503'), projects: [{channel: 'remote.device-a'}]});
  rosterStatus = 200;
  await refresh();
  await expect.poll(remote).toMatchObject({error: null, devices: [{projectNotice: null}]});
  expect(cloud.device.socketTickets).toHaveLength(connections);
  await expect(page).toHaveURL(authOrigin + '/cloud/session/' + sessionA);
});

test('iPhone imports a Cloud conversation from JSON and shares a workspace file', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = await installIPhoneConsole(page);
  await page.goto(authOrigin + '/cloud/session/' + sessionA);
  await expect(page.locator('[data-ios-native-menu]')).toBeAttached();
  await page.evaluate(() => window.iphone.act('importCloud', ''));
  const dialog = page.locator('#session-import-dialog:modal');
  const chooser = page.waitForEvent('filechooser');
  await dialog.getByRole('button', {name: 'Import JSON file'}).click();
  await (await chooser).setFiles({name:'conversation.json', mimeType:'application/json', buffer:Buffer.from('{"example":"chat"}')});
  await expect(dialog).toHaveCount(0);
  await expect.poll(() => page.evaluate(id => window.cloudSessionStreams.has(id), importedSession)).toBe(true);

  const shareUrl = authOrigin + '/v1/shares/sh_note';
  cloud.device.directoryEntries['/workspace'] = [{ name: 'note.txt', is_dir: false }];
  cloud.device.workingFiles['note.txt'] = 'Shared note';
  await page.route(authOrigin + '/v2/shares/upload-grants', route => route.fulfill({
    status: 201, json: { upload_token: 'sug_fixture', expires_in: 600 },
  }));
  cloud.device.mockRpc({ 'fs.share_file': { status: 'shared', url: shareUrl } });
  await page.goto(authOrigin + '/device/device-a/chat/session/session-1');
  await expect(page.locator('[data-ios-native-menu]')).toBeAttached();
  expect(await page.evaluate(() => window.iphone.act('header', 'files'))).toBe(true);
  await page.locator('.dock-launcher').getByRole('button', {name:/^Files /}).click();
  await page.getByRole('treeitem', {name: 'note.txt', exact: true}).click();
  await page.locator('.viewer-breadcrumb').getByRole('button', {name: 'Share', exact: true}).click();
  const share = page.getByRole('dialog', {name: 'Share file', exact: true});
  await expect(share).toBeVisible();
  const shareLink = share.getByRole('textbox', {name: 'Share link'});
  await expect(shareLink).toHaveValue(shareUrl);
  await expect(shareLink).toHaveJSProperty('readOnly', true);
});

test('phone conversation sends and stops once without resubmitting after reconnect', async ({ page }) => {
  const app = await installConsole(page);
  await app.goto();
  await expect(page.locator('#transcript')).toHaveAttribute('data-transcript-session', /.+/);
  await page.locator('.sidebar-toggle').click();
  await app.openSession();
  await page.locator('#task').fill('Continue from my phone');
  await page.locator('#send').click();
  await expect.poll(() => app.requests.filter(r => r.method === 'agent.start').length).toBe(1);
  await page.locator('#stop').click();
  await expect.poll(() => app.requests.filter(r => r.method === 'agent.cancel').length).toBe(1);
  const oldSocket = app.socket;
  oldSocket.close({ code: 1001, reason: 'fixture network transition' });
  await expect.poll(() => app.socket !== oldSocket, { timeout: 15000 }).toBe(true);
  await expect(page.locator('#task')).toBeEnabled();
  expect(app.requests.filter(r => r.method === 'agent.start')).toHaveLength(1);
});

test('Back closes the topmost layer first and reports when none is open', async ({ page }) => {
  const app = new DesktopBrowserHarness(page);
  app.gitBranch = { branch: 'phone/back', diffstat: { added: 1, removed: 0, files: 1, partial: false } };
  await app.install();
  await app.goto();
  await expect(page.locator('#transcript')).toHaveAttribute('data-transcript-session', /.+/);
  // The Android shell's Back: true exactly when a layer took it.
  const back = () => page.evaluate(() => !document.dispatchEvent(new Event('openseek-back', { cancelable: true })));
  expect(await back()).toBe(false);
  await page.locator('.sidebar-toggle').click();
  await expect(page.locator('.sidebar-backdrop')).toHaveClass(/open/);
  await page.locator('.workspace-row').first().click({ button: 'right', position: { x: 24, y: 16 } });
  const menu = page.getByRole('menu', { name: 'Workspace actions' });
  await expect(menu).toBeVisible();
  // The menu opened over the drawer, so it closes first.
  expect(await back()).toBe(true);
  await expect(menu).toBeHidden();
  await expect(page.locator('.sidebar-backdrop')).toHaveClass(/open/);
  expect(await back()).toBe(true);
  await expect(page.locator('.app')).toHaveClass(/sidebar-collapsed/);
  expect(await back()).toBe(false);
  // Escape reaches the same layers from a keyboard, including the Git menu,
  // which has no Escape handling of its own.
  await page.locator('.sidebar-toggle').click();
  await app.openSession();
  await expect(page.locator('.app')).toHaveClass(/sidebar-collapsed/);
  await page.locator('.composer-git-button').click();
  await expect(page.locator('.composer-git-menu')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.locator('.composer-git-menu')).toHaveCount(0);
});

test('a phone reports an engine start failure and restores the unsent draft', { tag: '@webkit-layout' }, async ({ page }) => {
  const app = await installConsole(page);
  const failure = 'Engine failed to start: invalid option\nUsage: openseek serve [OPTIONS]\n' +
    '--session-root <directory> Directory containing durable sessions.\n'.repeat(65);
  app.rpcErrors.set('agent.start', failure);
  await app.goto();
  await expect(page.locator('#transcript')).toHaveAttribute('data-transcript-session', /.+/);
  await page.locator('.sidebar-toggle').click();
  await app.openSession();
  await page.locator('#task').fill('Retryable draft');
  await page.locator('#send').click();
  const notice = page.locator('.notification').filter({ hasText: 'Engine failed to start' });
  await expect(notice).toBeVisible();
  await expect(page.locator('#task')).toHaveValue('Retryable draft');
  await notice.click();
  await expect(notice).toHaveCount(0);
});

test('a phone sends a Cloud message without a device and retains its follow-up draft across resize', { tag: '@webkit-layout' }, async ({ page }) => {
  const cloud = new CloudHarness(page);
  // Cloud must work with none of the account's devices reachable.
  cloud.device.connectionAvailable = false;
  await cloud.install();
  await page.goto(`${authOrigin}/cloud`);
  await expect(page.locator('#task')).toBeEnabled();
  await page.locator('#task').fill('A mobile browser Cloud message');
  await page.getByRole('button', { name: 'Send', exact: true }).click();
  await expect(page.locator('#transcript').getByText('您好 🌙 — calculation complete.', { exact: true })).toHaveCount(1);
  await expect(page.locator('#task')).toHaveValue('');
  await page.locator('#task').fill('An unsent follow-up\nwith a second line\nand a third line');
  await page.setViewportSize({ width: 393, height: 480 });
  await expect(page.locator('#task')).toHaveValue('An unsent follow-up\nwith a second line\nand a third line');
  await expect(page.getByRole('button', { name: 'Send', exact: true })).toBeEnabled();
  expect(cloud.postCount).toBe(1);
  expect(cloud.device.socket).toBeNull();
});

test.describe('Cloud ask_user on a phone', () => {
  // The bundled apps run the shared frontend without a desktop bridge.
  test.use({ userAgent: 'Mozilla/5.0 (iPhone) Mobile SeekMoonIOS/0.1.0' });

  test('a phone reopens a pending question and sends its answer to the session', async ({ page }) => {
    const app = new CloudHarness(page);
    app.device.connectionAvailable = false;
    const question = { id: 'same-question', session: sessionA, questions: [{ id: 'plan', title: 'Which plan?', options: ['Small change'] }] };
    app.controlSnapshots.set(sessionA, { ...app.controlState(sessionA), data: { ...app.controlState(sessionA).data, status: 'running', active_task_id: 'asking-run', questions: {generation: 1, requests: [question]} } });
    await app.install();
    await page.goto(`${authOrigin}/cloud/session/${sessionA}`);
    const card = page.locator('.user-question-card');
    await expect(card).toContainText('Which plan?');
    await page.reload();
    await expect(card).toContainText('Which plan?');
    await card.getByRole('button', { name: 'Small change', exact: true }).click();
    await card.getByRole('button', { name: 'Send', exact: true }).click();
    await expect(card).toHaveCount(0);
    expect(app.requests.filter(r => r.path.endsWith('/questions/answer')).map(r=>JSON.parse(r.body))).toEqual([{session:sessionA,id:question.id,answers:{plan:'Small change'}}]);
    expect(app.mcpFrames).toHaveLength(0);
    expect(app.device.socket).toBeNull();
  });
});
