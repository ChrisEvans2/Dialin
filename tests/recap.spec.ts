import { expect, test, type Page } from '@playwright/test';

type RecapRequest = {
  command: 'recapRead' | 'recapLabel';
  requestID: string;
  roundID: string;
  segmentID?: string;
  value?: 'focused' | 'distracted';
};
type RecapWindow = Window & { recapRequests: RecapRequest[] };

const entry = (page: Page) => page.getByRole('button', { name: '查看专注复盘', exact: true });
const recapDialog = (page: Page) => page.getByRole('dialog', { name: '专注复盘', exact: true });

async function openFocus(page: Page, { minutes = 25, native = true, nativeDeadline = false } = {}) {
  await page.clock.pauseAt(new Date('2026-09-26T08:00:00Z'));
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.addInitScript(({ minutes, native, nativeDeadline }) => {
    if (!localStorage.getItem('focus-on.v1')) localStorage.setItem('focus-on.v1', JSON.stringify({ minutes, tasks: [] }));
    if (!native) return;
    const target = window as unknown as RecapWindow;
    target.__FOCUS_NATIVE__ = true;
    target.__FOCUS_NATIVE_DEADLINE__ = nativeDeadline;
    target.recapRequests = [];
    target.webkit = { messageHandlers: { focusOn: { postMessage(message) {
      const request = message as RecapRequest;
      if (request.command === 'recapRead' || request.command === 'recapLabel') target.recapRequests.push(request);
    } } } };
  }, { minutes, native, nativeDeadline });
  await page.goto('/');
}

async function startFocus(page: Page, title?: string) {
  if (title) await page.getByRole('textbox', { name: '当前要专注的任务' }).fill(title);
  await page.getByRole('button', { name: '开始任务' }).click();
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  return page.evaluate(() => {
    const { session } = JSON.parse(localStorage.getItem('focus-on.v1')!);
    return { id: session.id as string, taskId: session.taskId as string | null };
  });
}

function requests(page: Page, command: RecapRequest['command']) {
  return page.evaluate(command => (window as unknown as RecapWindow).recapRequests.filter(request => request.command === command), command);
}

async function openRecap(page: Page, roundID: string) {
  await entry(page).click();
  await expect(recapDialog(page)).toBeVisible();
  await expect.poll(async () => (await requests(page, 'recapRead')).at(-1)?.roundID).toBe(roundID);
  const request = (await requests(page, 'recapRead')).at(-1)!;
  expect(request.requestID).toEqual(expect.any(String));
  expect(request.requestID).not.toBe('');
  return request.requestID;
}

function receiveRecap(page: Page, detail: Record<string, unknown>) {
  return page.evaluate(detail => window.dispatchEvent(new CustomEvent('focus-native-recap', { detail })), detail);
}

test('休息复盘显示四种状态与实际和加权时长，每个片段只提交一次反馈', async ({ page }) => {
  await openFocus(page, { minutes: 35 });
  const { id } = await startFocus(page);
  await page.clock.fastForward(900_000);
  const roundID = `${id}#0`;
  const requestID = await openRecap(page, roundID);
  await receiveRecap(page, { requestID, recap: { roundID, seconds: 900, segments: [
    { id: 'focus', startSecond: 0, endSecond: 765, state: 'focused', budgetSeconds: 0, canLabel: true, suggested: false },
    { id: 'safari', startSecond: 765, endSecond: 805, state: 'distracted', budgetSeconds: 20, appName: 'Safari', suggested: true, canLabel: true },
    { id: 'preview', startSecond: 805, endSecond: 820, state: 'focused', budgetSeconds: 6, appName: 'Preview', suggested: true, canLabel: true, label: 'focused' },
    { id: 'away', startSecond: 820, endSecond: 880, state: 'away', budgetSeconds: 0, canLabel: false, suggested: false },
    { id: 'unknown', startSecond: 880, endSecond: 900, state: 'unknown', budgetSeconds: 0, canLabel: false, suggested: false },
  ] } });

  const recap = recapDialog(page);
  for (const state of ['专注', '分神', '离开', '未知']) await expect(recap.getByText(state, { exact: true }).first()).toBeVisible();
  await expect(recap.getByText('Safari', { exact: true })).toBeVisible();
  await expect(recap).toContainText(/实际\s*40\s*秒/);
  await expect(recap).toContainText(/加权\s*20\s*秒/);
  await expect(recap.getByText('已标为专注', { exact: true })).toBeVisible();
  const markFocused = recap.getByRole('button', { name: '标为专注', exact: true });
  const markDistracted = recap.getByRole('button', { name: '标为分神', exact: true });
  await expect(markFocused).toHaveCount(1);
  await expect(markDistracted).toHaveCount(1);

  await markDistracted.evaluate((button: HTMLButtonElement) => { button.click(); button.click(); });
  await expect.poll(() => requests(page, 'recapLabel')).toEqual([
    { command: 'recapLabel', requestID: expect.any(String), roundID, segmentID: 'safari', value: 'distracted' },
  ]);
  await expect(markFocused).toBeDisabled();
  await expect(markDistracted).toBeDisabled();
  const [label] = await requests(page, 'recapLabel');
  await receiveRecap(page, { requestID: label.requestID, segmentID: 'safari', value: 'distracted' });
  await expect(recap.getByText('已标为分神', { exact: true })).toBeVisible();
  await expect(markFocused).toBeHidden();
  await expect(markDistracted).toBeHidden();
});

test('复盘可用 Esc 或按钮跳过，休息到点和菜单栏跳过会关闭当轮复盘', async ({ page }) => {
  await openFocus(page, { minutes: 60 });
  const { id } = await startFocus(page);
  const timer = page.locator('.dial-time');
  const recap = recapDialog(page);
  await page.clock.fastForward(1000_000);
  await openRecap(page, `${id}#0`);
  await page.clock.fastForward(15_000);
  await expect(timer).toHaveText('04:45');
  await page.keyboard.press('Escape');
  await expect(recap).toBeHidden();
  await expect(timer).toHaveText('04:45');
  const roundID = `${id}#0`;
  const requestID = await openRecap(page, roundID);
  await receiveRecap(page, { requestID, recap: { roundID, seconds: 1000, segments: [
    { id: 'unlabeled', startSecond: 0, endSecond: 1000, state: 'distracted', budgetSeconds: 100, suggested: true, canLabel: true },
  ] } });
  await expect(recap.getByRole('button', { name: '标为专注', exact: true })).toBeEnabled();
  await recap.getByRole('button', { name: '跳过复盘', exact: true }).click();
  await expect(recap).toBeHidden();
  await expect(timer).toHaveText('04:45');
  expect(await requests(page, 'recapLabel')).toEqual([]);

  await openRecap(page, roundID);
  await page.clock.fastForward(285_000);
  await expect(recap).toBeHidden();
  await expect(entry(page)).toBeHidden();
  await expect(timer).toHaveText('16:40');

  await page.clock.fastForward(1000_000);
  await openRecap(page, `${id}#2`);
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-control', { detail: { action: 'skip-break' } })));
  await expect(recap).toBeHidden();
  await expect(entry(page)).toBeHidden();
  await expect(timer).toHaveText('16:40');
});

test('原生 25 分钟计时收到结束确认后提供该轮复盘', async ({ page }) => {
  await openFocus(page, { nativeDeadline: true });
  await expect(entry(page)).toBeHidden();
  const { id } = await startFocus(page);
  await expect(entry(page)).toBeHidden();
  await page.clock.fastForward(1500_000);
  await expect(entry(page)).toBeHidden();
  await page.evaluate(sessionId => window.dispatchEvent(new CustomEvent('focus-native-deadline', {
    detail: { sessionId, at: Date.now() },
  })), id);
  await openRecap(page, `${id}#0`);
  await recapDialog(page).getByRole('button', { name: '跳过复盘', exact: true }).click();
  await startFocus(page);
  await expect(entry(page)).toBeHidden();
});

for (const source of ['任务按钮', '菜单栏'] as const) {
  test(`从${source}手动完成任务后可复盘原计时`, async ({ page }) => {
    await openFocus(page);
    const title = '校对原稿';
    const { id, taskId } = await startFocus(page, title);
    await page.clock.fastForward(30_000);
    if (source === '任务按钮') {
      await page.getByRole('button', { name: `完成任务：${title}`, exact: true }).click();
    } else {
      await page.evaluate(taskID => window.dispatchEvent(new CustomEvent('focus-native-control', {
        detail: { action: 'complete', taskID },
      })), taskId);
    }
    await expect(page.getByRole('button', { name: '开始任务' })).toBeVisible();
    await openRecap(page, `${id}#0`);
    await page.reload();
    await openRecap(page, `${id}#0`);
    await recapDialog(page).getByRole('button', { name: '跳过复盘', exact: true }).click();
    await startFocus(page);
    await expect(entry(page)).toBeHidden();
  });
}

test('浏览器计时的休息和结束界面没有原生复盘入口', async ({ page }) => {
  await openFocus(page, { minutes: 35, native: false });
  await startFocus(page);
  await page.clock.fastForward(900_000);
  await expect(page.getByRole('button', { name: '跳过休息' })).toBeVisible();
  await expect(entry(page)).toBeHidden();
  await page.clock.fastForward(1200_000);
  await expect(page.getByRole('button', { name: '开始任务' })).toBeVisible();
  await expect(entry(page)).toBeHidden();
});
