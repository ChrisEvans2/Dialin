import { test, expect } from '@playwright/test';

test('popover controls preserve drafts and reset all phases while retaining task effort', async ({ page }) => {
  const start = new Date('2026-09-24T08:00:00Z');
  await page.clock.install({ time: start });
  await page.clock.pauseAt(start);
  await nativeFixture(page);
  const slider = page.getByRole('slider');
  await slider.focus(); await slider.press('PageUp'); await slider.press('PageUp');
  await page.getByRole('textbox').fill('完整多轮专注');
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.getByRole('button', { name: '任务选项' }).click();
  await page.getByRole('textbox').fill('未提交的下一项');
  await page.clock.fastForward(1230_000);
  await page.evaluate(() => window.dispatchEvent(new Event('focus-native-pause')));
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-control', { detail: { action: 'toggle' } })));
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  await expect(page.getByRole('textbox')).toHaveValue('未提交的下一项');
  await expect(page.locator('.queue-item')).toHaveCount(0);
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-control', { detail: { action: 'reset' } })));
  await expect(page.getByRole('button', { name: '开始任务' })).toBeVisible();
  await expect(page.locator('.dial-time')).toHaveText('35:00');
  const saved = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  expect(saved.session).toBeNull();
  expect(saved.tasks).toHaveLength(1);
  expect(saved.tasks[0].focusSeconds).toBe(930);
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-control', { detail: { action: 'toggle' } })));
  await expect(page.locator('.dial-time')).toHaveText('15:00');
  expect((await lastSchedule(page))?.elapsed).toBe(0);
});

test('menu-bar minimize sends the current task and leaves the countdown running', async ({ page }) => {
  await nativeFixture(page);
  await page.getByRole('textbox').fill('菜单栏中的任务');
  await page.getByRole('button', { name: '开始任务' }).click();
  const minimize = page.getByRole('button', { name: '最小化到菜单栏' });
  await expect(minimize).toBeVisible();
  const minimizeBox = await minimize.boundingBox();
  const settingsBox = await page.getByRole('button', { name: '设置', exact: true }).boundingBox();
  expect(minimizeBox!.x + minimizeBox!.width).toBeLessThanOrEqual(settingsBox!.x);
  expect(minimizeBox!.y).toBe(settingsBox!.y);
  await page.getByRole('button', { name: '最小化到菜单栏' }).click();
  await expect(page.getByRole('dialog')).not.toBeVisible();
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  const messages = await page.evaluate(() => (window as unknown as { nativeMessages: Array<{ command: string; taskTitle?: string }> }).nativeMessages);
  expect(messages.at(-1)?.command).toBe('minimizeToMenuBar');
  expect(messages.filter(m => m.command === 'sync').at(-1)?.taskTitle).toBe('菜单栏中的任务');
  expect((await lastSchedule(page))?.running).toBe(true);
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await expect(page.getByRole('dialog').getByRole('button', { name: '最小化到菜单栏' })).toHaveCount(0);
});

test('browser settings do not offer native menu-bar minimize', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await expect(page.getByRole('button', { name: '最小化到菜单栏' })).toHaveCount(0);
});

async function nativeFixture(page: import('@playwright/test').Page) {
  await page.addInitScript(() => {
    const target = window as unknown as { __FOCUS_NATIVE__: boolean; webkit: unknown; nativeMessages: Array<{ command: string; schedule?: unknown }> };
    target.__FOCUS_NATIVE__ = true;
    target.nativeMessages = [];
    target.webkit = { messageHandlers: { focusOn: { postMessage: (message: { command: string; schedule?: unknown }) => target.nativeMessages.push(message) } } };
  });
  await page.goto('/');
}
async function lastSchedule(page: import('@playwright/test').Page) {
  return page.evaluate(() => {
    const messages = (window as unknown as { nativeMessages: Array<{ command: string; schedule: { running: boolean; monitoring: boolean; elapsed: number; startedAt: number | null; phases: Array<{ kind: string; seconds: number }> } }> }).nativeMessages;
    return messages.filter(message => message.command === 'sync').at(-1)?.schedule;
  });
}

test('native bridge carries the full plan and pause/reset/completion lifecycle', async ({ page }) => {
  const start = new Date('2026-09-24T08:00:00Z');
  await page.clock.install({ time: start });
  await page.clock.pauseAt(start);
  await nativeFixture(page);
  expect((await lastSchedule(page))?.running).toBe(false);
  const slider = page.getByRole('slider');
  await slider.focus(); await slider.press('PageUp'); await slider.press('PageUp');
  await page.getByRole('button', { name: '开始任务' }).click();
  expect((await lastSchedule(page))?.phases).toEqual([{ kind: 'focus', seconds: 900 }, { kind: 'break', seconds: 300 }, { kind: 'focus', seconds: 900 }]);
  expect((await lastSchedule(page))?.monitoring).toBe(true);
  await page.clock.fastForward(30_000);
  await page.evaluate(() => window.dispatchEvent(new Event('focus-native-pause')));
  await expect(page.getByRole('button', { name: '继续任务' })).toBeVisible();
  expect((await lastSchedule(page))?.running).toBe(false);
  expect((await lastSchedule(page))?.elapsed).toBeCloseTo(30, 1);
  await page.getByRole('button', { name: '继续任务' }).click();
  expect((await lastSchedule(page))?.running).toBe(true);
  await page.clock.fastForward(2070_000);
  await expect(slider).toHaveAttribute('aria-valuenow', '35');
  await expect(page.locator('.dial-time')).toHaveText('35:00');
  expect((await lastSchedule(page))?.running).toBe(false);
  await expect(page.getByRole('button', { name: '重置计时' })).toBeHidden();
  await page.getByRole('button', { name: '开始任务' }).click();
  expect((await lastSchedule(page))?.running).toBe(true);
  expect((await lastSchedule(page))?.elapsed).toBe(0);
});

test('a delayed native pause settles at the native timestamp before and after a renderer reload', async ({ page }) => {
  const start = new Date('2026-09-24T08:00:00Z');
  await page.clock.install({ time: start });
  await page.clock.pauseAt(start);
  await page.addInitScript(() => { window.__FOCUS_NATIVE_DEADLINE__ = true; });
  await nativeFixture(page);
  await page.getByRole('textbox').fill('校验暂停结算');
  await page.getByRole('button', { name: '开始任务' }).click();
  const saved = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  const pause = { sessionId: saved.session.id, at: start.getTime() + 3_000 };
  await page.clock.fastForward(30 * 60_000);
  const requested = await page.evaluate(() => (window as unknown as { nativeMessages: Array<{ command: string }> }).nativeMessages.some(m => m.command === 'confirmDeadline'));
  expect(requested).toBe(true);
  await page.evaluate(detail => window.dispatchEvent(new CustomEvent('focus-native-pause', { detail })), pause);
  await expect(page.getByRole('button', { name: '继续任务' })).toBeVisible();
  expect((await lastSchedule(page))?.elapsed).toBe(3);
  let state = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  expect([state.tasks[0].focusSeconds, state.stats.count]).toEqual([3, 0]);

  await page.getByRole('button', { name: '继续任务' }).click();
  await page.clock.fastForward(25 * 60_000);
  await page.evaluate(sessionId => window.dispatchEvent(new CustomEvent('focus-native-deadline', {
    detail: { sessionId, at: Date.now() },
  })), saved.session.id);
  await expect(page.getByRole('slider', { name: '专注时长' })).toHaveAttribute('aria-valuenow', '25');
  await expect(page.getByRole('button', { name: '开始任务' })).toBeVisible();
  state = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  expect([state.tasks[0].focusSeconds, state.stats.count]).toEqual([1500, 1]);
  await page.getByRole('button', { name: '开始任务' }).click();
  const restarted = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!).session);
  expect(restarted.id).not.toBe(saved.session.id);
  await page.evaluate(sessionId => {
    const detail = { sessionId, at: Date.now() };
    window.dispatchEvent(new CustomEvent('focus-native-deadline', { detail }));
    window.dispatchEvent(new CustomEvent('focus-native-pause', { detail }));
  }, saved.session.id);
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  expect((await lastSchedule(page))?.running).toBe(true);
  await expect.poll(() => page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!).stats.count)).toBe(1);

  await page.addInitScript(({ saved, pause }) => {
    localStorage.setItem('focus-on.v1', JSON.stringify(saved));
    (window as unknown as { __FOCUS_NATIVE_PAUSE__: typeof pause }).__FOCUS_NATIVE_PAUSE__ = pause;
  }, { saved, pause });
  await page.clock.fastForward(30 * 60_000);
  await page.reload();
  await expect(page.getByRole('button', { name: '继续任务' })).toBeVisible();
  expect((await lastSchedule(page))?.elapsed).toBe(3);
});

test('camera preference, unavailable status and recovery actions are explicit', async ({ page }) => {
  await nativeFixture(page);
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-status', { detail: { code: 'denied', message: '未获摄像头权限，仍可继续计时' } })));
  const monitor = page.locator('.monitor-status');
  await expect(monitor).toHaveAttribute('aria-label', '专注提醒设置 · 监测未开启');
  await monitor.click();
  await page.getByRole('button', { name: '监测诊断', exact: true }).click();
  await page.getByRole('button', { name: '眼动测试（实验）' }).click();
  await page.getByRole('button', { name: '打开摄像头权限设置' }).click();
  await page.getByRole('button', { name: '已授权，重试' }).click();
  const commands = await page.evaluate(() => (window as unknown as { nativeMessages: Array<{ command: string }> }).nativeMessages.map(m => m.command));
  expect(commands).toContain('monitorDiagnostics'); expect(commands).toContain('eyeTest'); expect(commands).toContain('settings'); expect(commands).toContain('retry');
  await page.getByRole('switch', { name: '摄像头专注提醒' }).uncheck();
  expect((await lastSchedule(page))?.monitoring).toBe(false);
  await expect(monitor).toHaveAttribute('aria-label', '专注提醒设置 · 仅计时');
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-recording', {
    detail: { code: 'recording', message: '正按秒在本机记录前台应用标识' },
  })));
  await expect(monitor).toHaveAttribute('aria-label', '专注提醒设置 · 本机记录中');
  await page.reload();
  await expect(monitor).toHaveAttribute('aria-label', '专注提醒设置 · 仅计时');
  expect((await lastSchedule(page))?.monitoring).toBe(false);
});

test('completing the active task ends its monitoring schedule', async ({ page }) => {
  await nativeFixture(page);
  await page.getByLabel('当前要专注的任务').fill('完成当前任务');
  await page.getByLabel('当前要专注的任务').press('Enter');
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.getByRole('button', { name: '完成任务：完成当前任务', exact: true }).click();
  expect((await lastSchedule(page))?.running).toBe(false);
  await expect(page.getByRole('button', { name: '开始任务' })).toBeVisible();
});

test('menu-bar completion targets the synced task ID when titles match', async ({ page }) => {
  await page.addInitScript(() => localStorage.setItem('focus-on.v1', JSON.stringify({ minutes: 25, tasks: [
    { id: 'first', title: '读一章书' }, { id: 'second', title: '读一章书' },
  ] })));
  await nativeFixture(page);
  await page.getByRole('button', { name: '开始任务' }).click();
  const complete = (taskID: string) => page.evaluate(id => window.dispatchEvent(new CustomEvent('focus-native-control', {
    detail: { action: 'complete', taskID: id },
  })), taskID);
  await complete('second');
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
  await complete('first');
  await expect(page.getByRole('button', { name: '开始任务' })).toBeVisible();
  await complete('first');
  const saved = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  expect(saved.history.map((task: { id: string }) => task.id)).toEqual(['first']);
  expect(saved.tasks.map((task: { id: string }) => task.id)).toEqual(['second']);
  expect((await lastSchedule(page))?.running).toBe(false);
});
