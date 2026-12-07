import { test, expect, type Page } from '@playwright/test';

type BridgeMessage = {
  command: string;
  semanticEnabled?: boolean;
  taskTitle?: string;
  schedule?: { running: boolean; monitoring: boolean };
};

async function nativeFixture(page: Page) {
  await page.addInitScript(() => {
    const target = window as unknown as { __FOCUS_NATIVE__: boolean; webkit: unknown; semanticMessages: unknown[] };
    target.__FOCUS_NATIVE__ = true;
    target.semanticMessages = [];
    target.webkit = { messageHandlers: { focusOn: { postMessage: (message: unknown) => target.semanticMessages.push(message) } } };
  });
  await page.goto('/');
}

async function lastSync(page: Page) {
  return page.evaluate(() => ((window as unknown as { semanticMessages: BridgeMessage[] }).semanticMessages)
    .filter(message => message.command === 'sync').at(-1));
}

test('AI camera analysis starts off and requires an explicit persisted choice', async ({ page }) => {
  await nativeFixture(page);
  await page.getByRole('button', { name: /专注提醒设置/ }).click();
  const toggle = page.getByRole('switch', { name: 'AI 摄像头识别', exact: true });
  await expect(toggle).not.toBeChecked();
  expect((await lastSync(page))?.semanticEnabled).toBe(false);
  await expect(page.getByText('结合当前任务与连续画面，推断可能的专注或分神状态。')).toBeVisible();
  await toggle.check();
  await expect.poll(async () => (await lastSync(page))?.semanticEnabled).toBe(true);
  expect(await page.evaluate(() => localStorage.getItem('focus-on.ai'))).toBe('on');
  await page.reload();
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '专注提醒', exact: true }).click();
  await expect(page.getByRole('switch', { name: 'AI 摄像头识别', exact: true })).toBeChecked();
});

test('local and AI monitoring flags remain independent through every switch combination and reload', async ({ page }) => {
  await nativeFixture(page);
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '专注提醒', exact: true }).click();
  const ai = page.getByRole('switch', { name: 'AI 摄像头识别', exact: true });
  const local = page.getByRole('switch', { name: '摄像头专注提醒', exact: true });
  await ai.check();
  await expect.poll(async () => (await lastSync(page))?.semanticEnabled).toBe(true);
  expect((await lastSync(page))?.schedule?.monitoring).toBe(true);
  await local.uncheck();
  await expect(ai).toBeEnabled();
  await expect(ai).toBeChecked();
  await expect.poll(async () => (await lastSync(page))?.semanticEnabled).toBe(true);
  expect((await lastSync(page))?.schedule?.monitoring).toBe(false);
  expect(await page.evaluate(() => localStorage.getItem('focus-on.ai'))).toBe('on');
  await page.evaluate(() => {
    window.dispatchEvent(new CustomEvent('focus-native-status', { detail: { code: 'ai', message: 'AI 识别中 · 本地监测已关闭' } }));
    window.dispatchEvent(new CustomEvent('focus-native-ai', { detail: { message: 'AI 推断：可能专注 · 中等把握' } }));
  });
  await expect(page.locator('.ai-status')).toHaveText('AI 推断：可能专注 · 中等把握');
  await expect(page.getByRole('button', { name: '重新读取 AI 配置', exact: true })).toBeVisible();
  await page.reload();
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '专注提醒', exact: true }).click();
  await expect(local).not.toBeChecked();
  await expect(ai).toBeChecked();
  expect((await lastSync(page))?.schedule?.monitoring).toBe(false);
  expect((await lastSync(page))?.semanticEnabled).toBe(true);
  await ai.uncheck();
  await expect.poll(async () => (await lastSync(page))?.semanticEnabled).toBe(false);
  expect((await lastSync(page))?.schedule?.monitoring).toBe(false);
  await local.check();
  await expect(ai).toBeEnabled();
  await expect(ai).not.toBeChecked();
  await expect.poll(async () => (await lastSync(page))?.schedule?.monitoring).toBe(true);
  expect((await lastSync(page))?.semanticEnabled).toBe(false);
});

test('semantic status and reload actions cross the bridge without exposing model payloads', async ({ page }) => {
  await nativeFixture(page);
  await page.getByRole('textbox').fill('读一章书');
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '专注提醒', exact: true }).click();
  await page.getByRole('switch', { name: 'AI 摄像头识别', exact: true }).check();
  await page.evaluate(() => window.dispatchEvent(new CustomEvent('focus-native-ai', {
    detail: { message: 'AI 推断：可能专注 · 置信较高 · 1.2 秒\n画面：手机操作\n依据：当前任务要求核对手机验证码' },
  })));
  await expect(page.locator('.ai-status')).toHaveText('AI 推断：可能专注 · 置信较高 · 1.2 秒');
  await page.getByRole('button', { name: '重新读取 AI 配置', exact: true }).click();
  const messages = await page.evaluate(() => (window as unknown as { semanticMessages: BridgeMessage[] }).semanticMessages);
  expect(messages.some(message => message.command === 'retryAI')).toBe(true);
  expect((await lastSync(page))?.taskTitle).toBe('读一章书');
  expect((await lastSync(page))?.schedule?.running).toBe(true);
  const serialized = JSON.stringify(messages);
  expect(serialized).not.toContain('apiKey');
  expect(serialized).not.toContain('API_KEY');
  expect(serialized).not.toContain('image/jpeg');
  expect(serialized).not.toContain('base64');
});

test('browser mode does not offer a native AI camera switch', async ({ page }) => {
  await page.goto('/');
  await page.getByRole('button', { name: '设置', exact: true }).click();
  await page.getByRole('tab', { name: '专注提醒', exact: true }).click();
  await expect(page.getByRole('switch', { name: 'AI 摄像头识别', exact: true })).toHaveCount(0);
  await expect(page.getByText('摄像头提醒需使用 macOS 应用。', { exact: true })).toBeVisible();
});
