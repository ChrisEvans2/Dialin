import { expect, test, type Page } from '@playwright/test';
import type { State } from '../src/store';

const lesson = {
  name: '看课程视频', focus_surface: 'screen', allowed_apps: ['Safari'], allowed_sites: ['bilibili.com'],
  input_cadence: 'low', head_down_ok: false, staring_ok: true,
};
const reading = {
  name: '阅读技术文档', focus_surface: 'screen', allowed_apps: ['Preview'], allowed_sites: ['docs.langchain.com'],
  input_cadence: 'low', head_down_ok: false, staring_ok: true,
};
const coding = {
  name: '动手写代码', focus_surface: 'screen', allowed_apps: ['Visual Studio Code'], allowed_sites: ['github.com'],
  input_cadence: 'high', head_down_ok: false, staring_ok: false,
};
const ragProfile = { theme: '学习 RAG 中的混合检索', confidence: 0.86, scenarios: [lesson, reading, coding] };
type Profile = typeof ragProfile;
type SceneMetadata = { base?: Profile; preference?: { removed: string[]; selection?: Profile['scenarios'] } };

type Message = {
  command: string;
  requestID?: string;
  taskID?: string;
  title?: string;
  action?: 'remove' | 'select' | 'automatic';
  name?: string;
  subtasks?: string[];
  generate?: boolean;
  source?: string;
  privacy?: string;
  token?: string;
  enabled?: boolean;
  semanticEnabled?: boolean;
  schedule?: {
    running: boolean;
    sessionId: string | null;
    taskId: string | null;
    subtaskId?: string | null;
    startedAt: number | null;
    elapsed: number;
    sceneProfile?: Profile | null;
  };
};

declare global {
  interface Window { sceneTestMessages: Message[] }
}

const settings = {
  revision: 1, privacy: 'standard', textHost: 'text.example.test', cameraHost: 'camera.example.test',
  cameraToken: 'test-destination', cameraAuthorized: false,
  desktop: { input: false, title: false, domain: false }, statuses: {} as Record<string, string>,
  attention: { pet: false, strongSeconds: 30, switchThreshold: 4, allowed: [] as string[], blocked: [] as string[] },
};

async function mount(page: Page, handshake = true) {
  await page.addInitScript(({ settings, handshake }) => {
    window.__FOCUS_NATIVE__ = true;
    window.__FOCUS_NATIVE_SCENES__ = true;
    window.sceneTestMessages = [];
    window.webkit = { messageHandlers: { focusOn: { postMessage(message: unknown) {
      const request = message as Message;
      window.sceneTestMessages.push(request);
      if (request.command === 'ready' && handshake) {
        queueMicrotask(() => window.dispatchEvent(new CustomEvent('focus-native-scene-settings', { detail: settings })));
      }
      const cached = sessionStorage.getItem('scene-test-cached-' + request.taskID);
      if (request.command === 'scenePlan' && cached) {
        queueMicrotask(() => window.dispatchEvent(new CustomEvent('focus-native-scene', {
          detail: { requestID: request.requestID, taskID: request.taskID, plan: JSON.parse(cached), source: 'cache' },
        })));
      }
    } } } };
  }, { settings, handshake });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.goto('/');
}

async function publishSettings(page: Page, changed: Partial<typeof settings> = {}) {
  await page.evaluate(detail => window.dispatchEvent(new CustomEvent('focus-native-scene-settings', { detail })), { ...settings, ...changed });
}

async function messages(page: Page, command: string) {
  return page.evaluate(value => window.sceneTestMessages.filter(message => message.command === value), command);
}

async function findPlanRequest(page: Page, title: string) {
  const requests = () => page.evaluate(name => window.sceneTestMessages.filter(
    message => message.command === 'scenePlan' && message.title === name,
  ), title);
  await expect.poll(requests).toHaveLength(1);
  const [request] = await requests();
  expect(request.taskID).toBeTruthy();
  expect(request.requestID).toBeTruthy();
  return request;
}

async function sendProfile(page: Page, request: Message, profile: unknown = ragProfile, source = 'model', metadata: SceneMetadata = {}) {
  await page.evaluate(detail => window.dispatchEvent(new CustomEvent('focus-native-scene', { detail })), {
    requestID: request.requestID, taskID: request.taskID, plan: profile, source, ...metadata,
  });
}

async function schedule(page: Page) {
  return page.evaluate(() => window.sceneTestMessages.filter(message => message.command === 'sync').at(-1)?.schedule);
}

async function startTask(page: Page, title: string) {
  await page.getByLabel('当前要专注的任务').fill(title);
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  return findPlanRequest(page, title);
}

async function openTaskOptions(page: Page) {
  const options = page.getByRole('button', { name: '任务选项', exact: true });
  if (await options.isVisible() && await options.getAttribute('aria-expanded') === 'false') await options.click();
}

async function openScenes(page: Page) {
  await openTaskOptions(page);
  const scene = page.getByRole('button', { name: /^场景/ });
  if (await scene.getAttribute('aria-expanded') === 'false') await scene.click();
}

const subtaskToggle = (page: Page) => page.getByRole('button', { name: /^子任务/ });

async function queueTask(page: Page, title: string) {
  await openTaskOptions(page);
  const input = page.getByLabel('添加下一个任务');
  await input.fill(title);
  await input.press('Enter');
}

async function savedState(page: Page) {
  return page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!) as State);
}

async function runningRound(page: Page, taskID: string | undefined) {
  await expect.poll(() => schedule(page)).toMatchObject({ taskId: taskID, running: true });
  const { taskId, sessionId, startedAt, elapsed, running } = (await schedule(page))!;
  expect(sessionId).toBeTruthy();
  expect(startedAt).toEqual(expect.any(Number));
  return { taskId, sessionId, startedAt, elapsed, running };
}

const removeScene = (page: Page, name: string) => page.getByRole('button', { name: '移除场景：' + name, exact: true });
const selectScene = (page: Page) => page.getByRole('combobox', { name: '调整场景（可选）' });

async function expectScenarios(page: Page, names: string[]) {
  await openScenes(page);
  await expect(page.getByRole('button', { name: /^移除场景：/ })).toHaveCount(names.length);
  for (const name of names) await expect(removeScene(page, name)).toBeVisible();
}

for (const entry of ['Enter', 'draft start'] as const) {
  test(entry + ' requests one task profile and leaves the queue and timer intact', async ({ page }) => {
    await mount(page);
    const title = '学 RAG';
    const firstInput = page.getByLabel('当前要专注的任务');
    await firstInput.fill(title);
    if (entry === 'Enter') {
      await firstInput.press('Enter');
      await findPlanRequest(page, title);
    }
    await page.getByRole('button', { name: '开始任务', exact: true }).click();
    const request = await findPlanRequest(page, title);
    expect(request.generate).toBe(true);
    const round = await runningRound(page, request.taskID);
    await queueTask(page, '整理收据');
    const queued = await findPlanRequest(page, '整理收据');
    const queue = (await savedState(page)).tasks;
    expect(queue.map(t => t.id)).toEqual([request.taskID, queued.taskID]);

    await sendProfile(page, request);
    await expect(page.getByRole('button', { name: /^场景/ })).toHaveText(lesson.name + '+2');
    await expectScenarios(page, ragProfile.scenarios.map(s => s.name));
    await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: ragProfile });
    expect((await schedule(page))?.subtaskId ?? null).toBeNull();
    await expect(page.getByRole('heading', { name: title, exact: true })).toBeVisible();
    await expect(page.getByRole('button', { name: '接下来 整理收据', exact: true })).toBeDisabled();
    await expect(page.getByRole('region', { name: '接下来要做的任务' })).toBeHidden();
    await page.getByRole('button', { name: '待办队列' }).click();
    await expect(page.getByRole('button', { name: '整理收据', exact: true })).toBeVisible();
    await expect(page.getByRole('button', { name: /完成子任务/ })).toHaveCount(0);
    await subtaskToggle(page).click();
    await expect(page.getByRole('region', { name: '任务列表' }).getByRole('checkbox')).toHaveCount(0);
    expect((await savedState(page)).tasks).toEqual(queue);
    expect((await messages(page, 'scenePlan')).map(m => m.taskID)).toEqual([request.taskID, queued.taskID]);
  });
}

test('removing and choosing a candidate update the active round before either write returns', async ({ page }) => {
  await mount(page);
  const request = await startTask(page, '学 RAG');
  const round = await runningRound(page, request.taskID);
  await sendProfile(page, request);
  await expect.poll(() => schedule(page)).toMatchObject({ sceneProfile: ragProfile });

  await openScenes(page);
  await removeScene(page, lesson.name).click();
  await expectScenarios(page, [reading.name, coding.name]);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: { scenarios: [reading, coding] } });
  await selectScene(page).selectOption(coding.name);
  await expectScenarios(page, [coding.name]);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: { scenarios: [coding] } });

  const corrections = await messages(page, 'correctScene');
  expect(corrections).toMatchObject([
    { taskID: request.taskID, action: 'remove', name: lesson.name },
    { taskID: request.taskID, action: 'select', name: coding.name },
  ]);
  expect(corrections[0].requestID).not.toBe(corrections[1].requestID);
  await sendProfile(page, corrections[0], { ...ragProfile, scenarios: [reading, coding] }, 'manual');
  await expectScenarios(page, [coding.name]);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: { scenarios: [coding] } });
});

test('a late model reply cannot replace a manual choice for this task or a queued task with the same name', async ({ page }) => {
  await mount(page);
  const title = '学 RAG';
  const first = await startTask(page, title);
  const round = await runningRound(page, first.taskID);
  await queueTask(page, title);
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
  const second = (await messages(page, 'scenePlan'))[1];
  expect(second.taskID).not.toBe(first.taskID);

  const manual = '纸笔书写';
  await expect(removeScene(page, manual)).toHaveCount(0);
  await openScenes(page);
  await selectScene(page).selectOption(manual);
  await expectScenarios(page, [manual]);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: { scenarios: [{ name: manual }] } });
  await sendProfile(page, first);
  await sendProfile(page, second);
  await expectScenarios(page, [manual]);
  await page.getByRole('button', { name: '完成任务：' + title }).click();
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  await expect.poll(() => schedule(page)).toMatchObject({
    taskId: second.taskID, running: true, sceneProfile: { scenarios: [{ name: manual }] },
  });
  await expectScenarios(page, [manual]);
});

test('a pending model request preserves a restored deletion while the user adds new context', async ({ page }) => {
  await mount(page);
  const title = '看课学习 RAG';
  const first = await startTask(page, title);
  const round = await runningRound(page, first.taskID);
  // The native matcher only exempts domains from profiles at or above 0.65.
  const exemptsCourseSite = (message: Message) => {
    const profile = message.schedule?.sceneProfile;
    return !!profile && profile.confidence >= 0.65 && profile.scenarios.some(s => s.allowed_sites.includes('bilibili.com'));
  };
  expect((await messages(page, 'sync')).some(exemptsCourseSite)).toBe(false);
  await sendProfile(page, first);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: ragProfile });
  expect((await messages(page, 'sync')).some(exemptsCourseSite)).toBe(true);
  await openScenes(page);
  await removeScene(page, lesson.name).click();
  const [correction] = await messages(page, 'correctScene');
  const reduced = { ...ragProfile, scenarios: [reading, coding] };
  const preference = { removed: [lesson.name] };
  await sendProfile(page, correction, reduced, 'manual', { base: ragProfile, preference });
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: reduced });

  await page.reload();
  const restored = await findPlanRequest(page, title);
  expect(restored.taskID).toBe(first.taskID);
  await runningRound(page, restored.taskID);
  expect((await messages(page, 'sync')).some(exemptsCourseSite)).toBe(false);
  await sendProfile(page, restored, reduced, 'manual', { base: ragProfile, preference });
  await expectScenarios(page, [reading.name, coding.name]);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: reduced });

  const note = '看课时核对这段讲解的出处';
  await subtaskToggle(page).click();
  const input = page.getByRole('textbox', { name: '添加子任务' });
  await input.fill(note);
  await input.press('Enter');
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
  const refreshed = (await messages(page, 'scenePlan'))[1];
  expect(refreshed).toMatchObject({ taskID: first.taskID, subtasks: [note] });
  expect(refreshed.requestID).not.toBe(restored.requestID);
  await openScenes(page);
  await expect(removeScene(page, lesson.name)).toHaveCount(0);

  const pending = { theme: '等待手写备注的分析', confidence: 0.7, scenarios: [reading] };
  await sendProfile(page, refreshed, pending, 'pending', { preference });
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: pending });
  const finished = { ...reduced, theme: '核对 RAG 课程讲解的出处' };
  await sendProfile(page, refreshed, finished, 'model', { preference });
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: finished });
  await expectScenarios(page, [reading.name, coding.name]);
  expect((await messages(page, 'sync')).some(exemptsCourseSite)).toBe(false);
});

test('a same-name correction writes once and the peer reads its own base candidates from cache', async ({ page }) => {
  const title = '核对两份资料';
  const notes = ['检查访谈录音', '逐页对照扫描件'];
  await page.addInitScript(({ title, notes }) => {
    localStorage.setItem('focus-on.v1', JSON.stringify({ minutes: 25, tasks: notes.map((text, i) => ({
      id: 'task-' + i, title, sceneRequested: true, subtasks: [{ id: 'note-' + i, title: text, done: false }],
    })) }));
  }, { title, notes });
  await mount(page);
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
  const [first, second] = await messages(page, 'scenePlan');
  expect(first).toMatchObject({ taskID: 'task-0', subtasks: [notes[0]] });
  expect(second).toMatchObject({ taskID: 'task-1', subtasks: [notes[1]] });
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  const firstRound = await runningRound(page, first.taskID);
  const listen = { ...lesson, name: '给访谈录音逐段打标', allowed_apps: ['Audacity'], allowed_sites: ['voices.example.test'] };
  const scan = { ...reading, name: '核对扫描件页码', allowed_apps: ['Preview'], allowed_sites: ['scans.example.test'] };
  const interview = { ...ragProfile, theme: '核对访谈录音', scenarios: [listen, reading] };
  const archive = { ...ragProfile, theme: '核对归档扫描件', scenarios: [scan, coding] };
  await sendProfile(page, first, interview);
  await expect.poll(() => schedule(page)).toMatchObject({ ...firstRound, sceneProfile: interview });
  await openScenes(page);
  await selectScene(page).selectOption(listen.name);
  const writes = await messages(page, 'correctScene');
  expect(writes).toMatchObject([{ taskID: first.taskID, subtasks: [notes[0]], action: 'select', name: listen.name }]);
  expect(await messages(page, 'scenePlan')).toHaveLength(2);
  const preference = { removed: [], selection: [listen] };
  const selected = { ...interview, confidence: 1, scenarios: [listen] };
  await sendProfile(page, writes[0], selected, 'manual', { base: interview, preference });

  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(3);
  const peerRead = (await messages(page, 'scenePlan'))[2];
  expect(peerRead).toMatchObject({ taskID: second.taskID, subtasks: [notes[1]], generate: false });
  expect(peerRead.requestID).not.toBe(second.requestID);
  await sendProfile(page, second, interview);
  const peerSelection = { ...selected, theme: archive.theme };
  await sendProfile(page, peerRead, peerSelection, 'manual', { base: archive, preference });
  await page.getByRole('button', { name: '完成任务：' + title }).click();
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  const secondRound = await runningRound(page, second.taskID);
  await expect.poll(() => schedule(page)).toMatchObject({ ...secondRound, sceneProfile: peerSelection });
  await expectScenarios(page, [listen.name]);
  expect(await messages(page, 'correctScene')).toEqual(writes);

  await expect(selectScene(page).getByRole('option', { name: scan.name, exact: true })).toHaveCount(1);
  await selectScene(page).selectOption(scan.name);
  await expect.poll(() => schedule(page)).toMatchObject({ ...secondRound, sceneProfile: { scenarios: [scan] } });
  expect((await messages(page, 'correctScene')).slice(1)).toMatchObject([
    { taskID: second.taskID, subtasks: [notes[1]], action: 'select', name: scan.name },
  ]);
});

test('a failed correction write keeps the effective profile and the running timer', async ({ page }) => {
  await mount(page);
  const request = await startTask(page, '学 RAG');
  const round = await runningRound(page, request.taskID);
  await sendProfile(page, request);
  await expect.poll(() => schedule(page)).toMatchObject({ sceneProfile: ragProfile });
  await openScenes(page);
  await removeScene(page, lesson.name).click();
  const [correction] = await messages(page, 'correctScene');
  expect(correction).toMatchObject({ taskID: request.taskID, action: 'remove', name: lesson.name });

  await sendProfile(page, correction, ragProfile, 'storage-error');
  await expect(page.getByRole('status').filter({ hasText: '画像未能保存到本机' })).toBeVisible();
  await expectScenarios(page, [reading.name, coding.name]);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: { scenarios: [reading, coding] } });
});

test('only user-written subtasks supply context and checking them preserves the task profile and credited time', async ({ page }) => {
  await page.clock.install();
  await mount(page);
  const title = '学 RAG';
  const first = await startTask(page, title);
  const round = await runningRound(page, first.taskID);
  const titles = ['拿自己的段落试一次检索', '核对漏掉的两个出处'];
  const details = subtaskToggle(page);
  await openTaskOptions(page);
  await details.click();
  const input = page.getByRole('textbox', { name: '添加子任务' });
  for (const text of titles) {
    await input.fill(text);
    await input.press('Enter');
    await expect(page.getByRole('checkbox', { name: text, exact: true })).not.toBeChecked();
  }
  await expect.poll(async () => (await messages(page, 'scenePlan')).at(-1)).toMatchObject({
    taskID: first.taskID, title, subtasks: titles,
  });
  const requests = await messages(page, 'scenePlan');
  const withContext = requests.at(-1)!;
  expect(withContext.requestID).not.toBe(first.requestID);
  const firstCheck = page.getByRole('checkbox', { name: titles[0], exact: true });
  const pendingProfile = (await schedule(page))!.sceneProfile;
  await firstCheck.check();
  await expect(firstCheck).toBeChecked();
  await expect(page.getByRole('checkbox', { name: titles[1], exact: true })).not.toBeChecked();
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: pendingProfile });
  expect(await messages(page, 'scenePlan')).toEqual(requests);
  const contextual = { ...ragProfile, theme: '复核自己段落的检索结果' };
  await sendProfile(page, withContext, contextual);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: contextual });
  await sendProfile(page, first);
  await page.clock.fastForward(12_000);

  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: contextual });
  expect((await savedState(page)).tasks.map(t => t.title)).toEqual([title]);

  await page.evaluate(({ taskID, profile }) => sessionStorage.setItem('scene-test-cached-' + taskID, JSON.stringify(profile)),
    { taskID: first.taskID, profile: contextual });
  await page.reload();
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: contextual });
  const nextStep = page.locator('.next-step').getByRole('checkbox', { name: titles[1], exact: true });
  await expect(nextStep).toBeVisible();
  const restoredRequests = await messages(page, 'scenePlan');
  await nextStep.press('Space');
  await expect(page.locator('.next-step')).toBeHidden();
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeFocused();
  await openTaskOptions(page);
  await details.click();
  await expect(firstCheck).toBeChecked();
  const secondCheck = page.getByRole('checkbox', { name: titles[1], exact: true });
  await expect(secondCheck).toBeChecked();
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: contextual });
  expect(await messages(page, 'scenePlan')).toEqual(restoredRequests);
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  await page.getByRole('button', { name: '完成任务：' + title }).click();
  const { history, tasks, session } = await savedState(page);
  expect(tasks).toEqual([]);
  expect(session).toBeNull();
  expect(history).toHaveLength(1);
  expect(history[0]).toMatchObject({ title, id: first.taskID });
  expect(history[0].subtasks).toMatchObject(titles.map(title => ({ title, done: true })));
  expect(history[0].focusSeconds).toBeGreaterThanOrEqual(12);
  expect(history[0].focusSeconds).toBeCloseTo(history[0].completedAt / 1000 - round.startedAt!, 2);
});

test('desktop policy settings send per-phase thresholds and explicit normalized lists', async ({ page }) => {
  await mount(page);
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '桌面信号' }).click();
  await page.getByText('桌面提醒规则', { exact: true }).click();
  await page.getByRole('switch', { name: '桌面宠物提醒' }).click();
  expect(await messages(page, 'setAttentionRules')).toContainEqual({ command: 'setAttentionRules', pet: true });
  await publishSettings(page, { attention: { ...settings.attention, pet: true } });
  await page.getByLabel('两分钟内灰黑名单切换').selectOption('3');
  expect(await messages(page, 'setAttentionRules')).toContainEqual({ command: 'setAttentionRules', switchThreshold: 3 });
  const save = page.getByRole('button', { name: '保存名单' });
  await page.getByLabel('始终允许').fill('https://example.test/private');
  await save.click();
  await expect(page.getByRole('alert')).toBeVisible();
  expect(await messages(page, 'setActivityLists')).toHaveLength(0);
  await page.getByLabel('始终允许').fill('Docs.Example\nDocs.Example');
  await page.getByLabel('始终限制').fill('COM.Example.App');
  await save.click();
  expect(await messages(page, 'setActivityLists')).toEqual([{ command: 'setActivityLists', allowed: ['docs.example'], blocked: ['com.example.app'] }]);
  await publishSettings(page, { attention: { ...settings.attention, allowed: ['docs.example'], blocked: ['com.example.app'] } });
  await expect(save).toBeDisabled();
});

test('permission settings and camera activity show the approved destination and local downgrade', async ({ page }) => {
  await mount(page);
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '桌面信号' }).click();
  const desktop = page.getByRole('switch', { name: '键鼠活动计数' });
  const camera = page.getByRole('switch', { name: 'AI 摄像头识别' });
  await expect(desktop).not.toBeChecked();
  await expect(page.getByText(/任务名.*text\.example\.test/)).toBeVisible();
  await desktop.click();
  expect(await messages(page, 'setDesktopSignal')).toContainEqual({ command: 'setDesktopSignal', source: 'input', enabled: true });
  await publishSettings(page, { desktop: { input: true, title: false, domain: false }, statuses: { input: 'denied' } });
  await expect(desktop).toBeChecked();
  await expect(page.getByText('未获授权', { exact: true })).toBeVisible();
  await page.getByRole('tab', { name: '专注提醒' }).click();
  await expect(camera).not.toBeChecked();
  await expect(page.getByText(/允许发送抽样画面至 camera\.example\.test/)).toBeVisible();
  await camera.click();
  expect(await messages(page, 'setCameraConsent')).toContainEqual({ command: 'setCameraConsent', enabled: true, token: settings.cameraToken });
  await publishSettings(page, { cameraAuthorized: true });
  await expect(camera).toBeChecked();
  await page.getByRole('button', { name: '关闭设置' }).click();
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-camera-transfer', { detail: { host: 'camera.example.test' } })));
  const hostNotice = /正在发送摄像头画面.*camera\.example\.test/;
  const active = page.getByRole('status').filter({ hasText: hostNotice });
  await expect(active).toBeVisible();
  await page.getByRole('button', { name: '查看历史任务' }).click();
  await expect(page.getByRole('button', { name: '关闭历史任务' })).toBeVisible();
  await expect(active).toBeInViewport();
  await page.getByRole('button', { name: '关闭历史任务' }).click();
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await expect(page.getByRole('dialog').getByText(hostNotice)).toBeVisible();
  await page.getByRole('tab', { name: '桌面信号' }).click();
  await page.getByLabel('文本隐私').selectOption('local');
  expect(await messages(page, 'setTextPrivacy')).toContainEqual({ command: 'setTextPrivacy', privacy: 'local' });
  await publishSettings(page, { revision: 2, privacy: 'local' });
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-camera-transfer', { detail: { host: '' } })));
  await page.getByRole('tab', { name: '专注提醒' }).click();
  await expect(camera).toBeDisabled();
  await expect(camera).not.toBeChecked();
  await expect(active).toHaveCount(0);
  await page.getByRole('tab', { name: '桌面信号' }).click();
  await page.getByLabel('文本隐私').selectOption('enhanced');
  await publishSettings(page, { revision: 3, privacy: 'enhanced' });
  await page.getByRole('tab', { name: '专注提醒' }).click();
  await expect(camera).toBeEnabled();
  await expect(camera).not.toBeChecked();
});

test('changing privacy rejects the old profile even if it arrives first', async ({ page }) => {
  await mount(page);
  const first = await startTask(page, '匿名范例');
  const round = await runningRound(page, first.taskID);
  const fallback = (await schedule(page))!.sceneProfile;
  await publishSettings(page, { privacy: 'local', revision: 2 });
  await expect.poll(() => messages(page, 'cancelScene')).toContainEqual(expect.objectContaining({ requestID: first.requestID }));
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
  const fresh = (await messages(page, 'scenePlan'))[1];
  expect(fresh.requestID).not.toBe(first.requestID);
  await sendProfile(page, first);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: fallback });
  const updated = { ...ragProfile, theme: '新隐私范围下的任务', scenarios: [reading, coding] };
  await sendProfile(page, fresh, updated);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: updated });
  const seen = (await messages(page, 'sync')).map(m => m.schedule?.sceneProfile?.theme);
  expect(seen).not.toContain(ragProfile.theme);
});

const legacyProfile = {
  theme: '旧的单模式', mode: 'paper', screen: 'offscreen', allowedApps: [], allowedDomains: [],
  inputRhythm: 'quiet', allowsLookingDown: true, allowsFixedGaze: false, confidence: 0.9,
};
const paper = {
  name: '用纸笔核对索引', focus_surface: 'offscreen', allowed_apps: [], allowed_sites: [],
  input_cadence: 'intermittent', head_down_ok: true, staring_ok: false,
};
const four = [lesson, reading, coding, paper];

for (const invalid of [
  { name: 'v1 step cache', source: 'cache', profile: { profile: legacyProfile, subtasks: [
    { id: 's1', title: '模型遗留的纸上提纲', profile: legacyProfile },
  ] } },
  { name: 'one model candidate', source: 'model', profile: { ...ragProfile, scenarios: [lesson] } },
  { name: 'five model candidates', source: 'model', profile: { ...ragProfile, scenarios: [...four, { ...lesson, name: '额外场景' }] } },
]) {
  test(invalid.name + ' leaves the fallback in place and a configuration retry can apply a valid profile', async ({ page }) => {
    await mount(page);
    const request = await startTask(page, '匿名范例');
    const round = await runningRound(page, request.taskID);
    const fallback = (await schedule(page))!.sceneProfile!;
    await sendProfile(page, request, invalid.profile, invalid.source);
    await page.getByRole('button', { name: '设置', exact: true }).click();
    await page.getByRole('tab', { name: '桌面信号' }).click();
    await page.getByRole('button', { name: '重读模型配置' }).click();
    expect(await messages(page, 'retryAI')).toHaveLength(1);
    expect((await schedule(page))!.sceneProfile).toEqual(fallback);
    await publishSettings(page, { revision: 2 });
    await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
    const retry = (await messages(page, 'scenePlan'))[1];
    expect(retry.requestID).not.toBe(request.requestID);
    expect(retry.taskID).toBe(request.taskID);
    const recovered = { ...ragProfile, scenarios: four };
    await sendProfile(page, retry, recovered);
    await page.getByRole('button', { name: '关闭设置' }).click();
    await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: recovered });
    await expectScenarios(page, four.map(s => s.name));
    await expect(page.getByText('模型遗留的纸上提纲', { exact: true })).toHaveCount(0);
    expect((await savedState(page)).tasks.map(t => t.id)).toEqual([request.taskID]);
  });
}

test('restored tasks wait for native privacy settings and legacy tasks only request cached plans', async ({ page }) => {
  await page.addInitScript(() => {
    localStorage.setItem('focus-on.v1', JSON.stringify({
      minutes: 25, tasks: [{ id: 'old', title: '旧任务' }, { id: 'new', title: '新任务', sceneRequested: true }],
    }));
  });
  await mount(page, false);
  await expect.poll(() => messages(page, 'ready')).not.toHaveLength(0);
  expect(await messages(page, 'scenePlan')).toHaveLength(0);
  await publishSettings(page);
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
  const requests = await messages(page, 'scenePlan');
  expect(requests.map(({ taskID, generate }) => [taskID, generate])).toEqual([['old', false], ['new', true]]);
});

test('an empty manual choice can resume analysis without selecting a scene or restarting the timer', async ({ page }) => {
  const title = '复习专业课';
  await page.addInitScript(title => {
    if (localStorage.getItem('focus-on.v1')) return;
    const tasks = [
      { id: 'current', title, subtasks: [{ id: 'note', title: 'abc', done: false }] },
      { id: 'queued', title, sceneRequested: true },
      { id: 'legacy', title },
    ];
    localStorage.setItem('focus-on.v1', JSON.stringify({ minutes: 25, tasks }));
  }, title);
  await mount(page);
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(3);
  const original = (await messages(page, 'scenePlan')).find(request => request.taskID === 'current')!;
  expect(original.generate).toBe(false);
  const empty = { theme: title, confidence: 0, scenarios: [] };
  const preference = { removed: ['通用'], selection: [] };
  await sendProfile(page, original, empty, 'manual', { base: empty, preference });
  await openScenes(page);
  await expect(page.getByText('已清空场景，使用全局规则')).toBeVisible();
  await expect(selectScene(page)).toHaveValue('');
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  const round = await runningRound(page, 'current');
  await openScenes(page);
  const resume = page.getByRole('button', { name: '恢复自动分析' });
  await resume.click();
  const [first] = await messages(page, 'correctScene');
  expect(first).toMatchObject({ action: 'automatic', taskID: 'current', subtasks: ['abc'] });
  await sendProfile(page, first, empty, 'storage-error');
  await expect(page.getByText('画像未能保存到本机')).toBeVisible();
  await expect(resume).toBeVisible();
  expect(await messages(page, 'scenePlan')).toHaveLength(3);

  await resume.click();
  const retry = (await messages(page, 'correctScene'))[1];
  await sendProfile(page, retry, empty, 'manual', { base: empty, preference: { removed: ['通用'] } });
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(6);
  const resumed = (await messages(page, 'scenePlan')).slice(3);
  expect(resumed.map(r => [r.taskID, r.generate])).toEqual([['current', true], ['queued', true], ['legacy', false]]);
  const current = resumed[0];
  await sendProfile(page, current, empty, 'pending');
  await expect(page.getByRole('status').filter({ hasText: '正在分析场景' })).toBeVisible();
  const suggestions = { theme: title, confidence: 0.55, scenarios: [
    { ...reading, name: '阅读课程讲义' }, { ...paper, name: '纸上做题' },
  ] };
  await sendProfile(page, current, suggestions, 'uncertain');
  await expectScenarios(page, ['阅读课程讲义', '纸上做题']);
  await expect(page.getByText('使用全局规则', { exact: true })).toBeVisible();
  await expect(resume).toHaveCount(0);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: suggestions });
  expect(await messages(page, 'correctScene')).toHaveLength(2);
  await publishSettings(page, { revision: 2 });
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(9);
  expect((await messages(page, 'scenePlan')).slice(6).map(r => r.generate)).toEqual([true, true, false]);
  await page.reload();
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(3);
  expect((await messages(page, 'scenePlan')).map(r => r.generate)).toEqual([true, true, false]);
});

for (const outcome of ['success', 'storage-error']) {
  test('a surviving same-name task handles a late restore ' + outcome + ' with its own context', async ({ page }) => {
    const title = '复习课程';
    await page.addInitScript(title => {
      const tasks = ['甲', '乙'].map(id => ({
        id, title, sceneRequested: true, subtasks: [{ id: 'note-' + id, title: '课程' + id, done: false }],
      }));
      localStorage.setItem('focus-on.v1', JSON.stringify({ minutes: 25, tasks }));
    }, title);
    await mount(page);
    await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
    const empty = { theme: title, confidence: 0, scenarios: [] };
    for (const request of await messages(page, 'scenePlan')) {
      await sendProfile(page, request, empty, 'manual', { base: empty, preference: { removed: ['通用'], selection: [] } });
    }
    await openScenes(page);
    await page.getByRole('button', { name: '恢复自动分析' }).click();
    let [write] = await messages(page, 'correctScene');
    await page.getByRole('button', { name: '完成任务：' + title }).click();
    if (outcome === 'storage-error') {
      await sendProfile(page, write, empty, 'storage-error');
      await openScenes(page);
      await expect(page.getByText('画像未能保存到本机')).toBeVisible();
      expect(await messages(page, 'scenePlan')).toHaveLength(2);
      await openScenes(page);
    await page.getByRole('button', { name: '恢复自动分析' }).click();
      write = (await messages(page, 'correctScene'))[1];
      expect(write.taskID).toBe('乙');
    }
    await sendProfile(page, write, empty, 'manual', { base: empty, preference: { removed: ['通用'] } });
    await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(3);
    const next = (await messages(page, 'scenePlan'))[2];
    expect(next).toMatchObject({ taskID: '乙', subtasks: ['课程乙'], generate: true });
    await sendProfile(page, next);
    await expectScenarios(page, ragProfile.scenarios.map(s => s.name));
    await expect(page.getByRole('button', { name: '恢复自动分析' })).toHaveCount(0);
  });
}

test('offline deletions and manual selection persist across reloads and new same-name tasks', async ({ page }) => {
  await page.goto('/');
  const title = '学 RAG';
  await page.getByLabel('当前要专注的任务').fill(title);
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  await expectScenarios(page, [lesson.name, reading.name, coding.name]);
  await queueTask(page, title);
  await openScenes(page);
  await removeScene(page, lesson.name).click();
  await expectScenarios(page, [reading.name, coding.name]);
  await page.reload();
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  await expectScenarios(page, [reading.name, coding.name]);
  const complete = page.getByRole('button', { name: '完成任务：' + title });
  await complete.click();
  await expectScenarios(page, [reading.name, coding.name]);
  await selectScene(page).selectOption(coding.name);
  await expectScenarios(page, [coding.name]);
  await complete.click();
  await page.getByLabel('当前要专注的任务').fill(title);
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  await page.reload();
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  await expectScenarios(page, [coding.name]);
  await page.getByRole('button', { name: '恢复自动分析' }).click();
  await expectScenarios(page, [reading.name, coding.name]);
  await page.reload();
  await expectScenarios(page, [reading.name, coding.name]);
  await expect(page.getByRole('button', { name: '恢复自动分析' })).toHaveCount(0);
});

test('deleting a pending candidate keeps both same-name tasks subscribed to their own model results', async ({ page }) => {
  const title = '学 RAG';
  const notes = ['通读原论文的实验部分', '复现仓库中的检索示例'];
  await page.addInitScript(({ title, notes }) => {
    localStorage.setItem('focus-on.v1', JSON.stringify({ minutes: 25, tasks: notes.map((note, i) => ({
      id: 'rag-' + i, title, sceneRequested: true, subtasks: [{ id: 'note-' + i, title: note, done: false }],
    })) }));
  }, { title, notes });
  await mount(page);
  await expect.poll(() => messages(page, 'scenePlan')).toHaveLength(2);
  const [first, peer] = await messages(page, 'scenePlan');
  expect([first.subtasks, peer.subtasks]).toEqual(notes.map(note => [note]));
  const firstPending = { ...ragProfile, scenarios: [lesson, reading] };
  const peerPending = { ...ragProfile, scenarios: [lesson, coding] };
  await sendProfile(page, first, firstPending, 'pending');
  await sendProfile(page, peer, peerPending, 'pending');
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  const round = await runningRound(page, first.taskID);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: firstPending });
  const beforeRemoval = (await messages(page, 'sync')).length;
  const progress = page.getByRole('status').filter({ hasText: '正在分析场景' });
  await openScenes(page);
  await removeScene(page, lesson.name).click();
  await expectScenarios(page, [reading.name]);
  await expect(progress).toBeVisible();
  const writes = await messages(page, 'correctScene');
  expect(writes).toMatchObject([{ taskID: first.taskID, action: 'remove', name: lesson.name }]);
  await sendProfile(page, writes[0], { ...firstPending, scenarios: [reading] }, 'manual', {
    base: firstPending, preference: { removed: [lesson.name] },
  });
  await expect(progress).toBeVisible();
  const cancelled = (await messages(page, 'cancelScene')).map(message => message.requestID);
  expect(cancelled).not.toContain(first.requestID);
  expect(cancelled).not.toContain(peer.requestID);

  const annotate = { ...reading, name: '批注实验数据表', allowed_apps: ['Zotero'] };
  const benchmark = { ...coding, name: '重跑检索基准', allowed_apps: ['Terminal'] };
  await sendProfile(page, peer, { ...peerPending, theme: notes[1], scenarios: [lesson, coding, benchmark] });
  await sendProfile(page, first, { ...firstPending, theme: notes[0], scenarios: [lesson, reading, annotate] });
  await expectScenarios(page, [reading.name, annotate.name]);
  await expect(progress).toHaveCount(0);
  await expect.poll(() => schedule(page)).toMatchObject({ ...round, sceneProfile: {
    theme: notes[0], scenarios: [reading, annotate],
  } });
  await page.getByRole('button', { name: '完成任务：' + title }).click();
  await page.getByRole('button', { name: '开始任务', exact: true }).click();
  await expectScenarios(page, [coding.name, benchmark.name]);
  await expect.poll(() => schedule(page)).toMatchObject({
    taskId: peer.taskID, running: true, sceneProfile: { theme: notes[1], scenarios: [coding, benchmark] },
  });
  const later = (await messages(page, 'sync')).slice(beforeRemoval);
  expect(later.flatMap(m => m.schedule?.sceneProfile?.scenarios.map(s => s.name) ?? [])).not.toContain(lesson.name);
});

test('removing a user subtask updates the list, persists across reload, and keeps the timer running', async ({ page }) => {
  await mount(page);
  const first = await startTask(page, '学 RAG');
  const round = await runningRound(page, first.taskID);
  const summary = subtaskToggle(page);
  await openTaskOptions(page);
  await summary.click();
  const input = page.getByRole('textbox', { name: '添加子任务' });
  for (const text of ['通读论文', '复现示例']) {
    await input.fill(text);
    await input.press('Enter');
  }
  await expect(summary).toContainText('0/2');
  await page.getByRole('button', { name: '删除子任务：通读论文', exact: true }).click();
  await expect(page.getByRole('checkbox', { name: '通读论文', exact: true })).toHaveCount(0);
  await expect(page.getByRole('checkbox', { name: '复现示例', exact: true })).toBeVisible();
  await expect(summary).toContainText('0/1');
  await expect.poll(() => schedule(page)).toMatchObject({ ...round });
  await expect.poll(async () => (await messages(page, 'scenePlan')).at(-1)).toMatchObject({
    taskID: first.taskID, subtasks: ['复现示例'],
  });
  await page.reload();
  await openTaskOptions(page);
  await summary.click();
  await expect(page.getByRole('checkbox', { name: '通读论文', exact: true })).toHaveCount(0);
  await expect(page.getByRole('checkbox', { name: '复现示例', exact: true })).toBeVisible();
  await page.getByRole('button', { name: '删除子任务：复现示例', exact: true }).click();
  await expect(page.getByRole('checkbox', { name: '复现示例', exact: true })).toHaveCount(0);
  await expect(summary).toHaveText('子任务');
  expect((await savedState(page)).tasks[0].subtasks).toEqual([]);
});
