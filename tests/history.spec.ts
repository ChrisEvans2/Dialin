import { test, expect, type Page } from '@playwright/test';
import { initialState, reducer, restoreState } from '../src/store';
import { dayKey, focusSecondsAt } from '../src/session';
import { appUsage, buildHistory, localDay, type RoundSlice } from '../src/history/model';

const openHistory = (page: Page) => page.getByRole('button', { name: '查看历史任务' }).click();
const dailyTotal = (page: Page) => page.getByRole('button', { name: '查看当天专注详情' });
const completedTasks = (page: Page) => page.getByRole('region', { name: '全部已完成任务' });
const completionGroup = (page: Page, name: string) => completedTasks(page).getByRole('region', { name, exact: true });
const dayBar = (page: Page, date: string) => page.getByRole('button', { name: new RegExp(date) });
const roundPicker = (page: Page) => page.getByRole('combobox', { name: '选择专注记录' });
const noApps = '这轮专注没有保存应用明细。';

async function openSavedHistory(page: Page, saved: object, today = new Date(2026, 8, 24, 18)) {
  await page.clock.install({ time: today });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.addInitScript(state => {
    if (!localStorage.getItem('focus-on.v1')) localStorage.setItem('focus-on.v1', JSON.stringify(state));
  }, { minutes: 25, tasks: [], session: null, ...saved });
  await page.goto('/');
  await openHistory(page);
}

async function chooseRound(page: Page, time: string) {
  const select = roundPicker(page);
  const option = select.getByRole('option', { name: new RegExp(time) });
  await expect(option).toHaveCount(1);
  await select.selectOption({ label: (await option.textContent())! });
}

test('focus accounting excludes breaks and pauses, survives reset, and archives exactly once', () => {
  const start = new Date(2026, 8, 24, 9).getTime();
  let state = initialState();
  state = reducer(state, { type: 'add', task: { id: 'a', title: '写完方案' }, now: start });
  state = reducer(state, { type: 'duration', minutes: 35 });
  state = reducer(state, { type: 'toggle', now: start, sessionId: 'first' });
  state = reducer(state, { type: 'distraction', id: 'reminder-1', sessionId: 'first', at: start + 20_000 });
  state = reducer(state, { type: 'distraction', id: 'reminder-1', sessionId: 'first', at: start + 21_000 });
  state = reducer(state, { type: 'toggle', now: start + 600_000 });
  expect(state.tasks[0].focusSeconds).toBe(600);
  state = restoreState(JSON.parse(JSON.stringify(state)));
  state = reducer(state, { type: 'toggle', now: start + 720_000 });
  state = reducer(state, { type: 'reset', now: start + 1_200_000 }); // 18 elapsed minutes: 15 focus + 3 break.
  expect(state.tasks[0].focusSeconds).toBe(900);
  state = reducer(state, { type: 'toggle', now: start + 2_000_000, sessionId: 'second' });
  state = reducer(state, { type: 'distraction', id: 'stale', sessionId: 'first', at: start + 2_020_000 });
  state = reducer(state, { type: 'distraction', id: 'reminder-2', sessionId: 'second', at: start + 2_020_000 });
  state = reducer(state, { type: 'complete', id: 'a', now: start + 2_120_000 });
  state = reducer(state, { type: 'complete', id: 'a', now: start + 2_120_001 });
  expect(state.history).toEqual([{ id: 'a', title: '写完方案', completedAt: start + 2_120_000, focusSeconds: 1020, distractions: 2,
    spans: [{ at: start, seconds: 600, session: 'first', phaseIndex: 0 },
      { at: start + 720_000, seconds: 300, session: 'first', phaseIndex: 0 },
      { at: start + 2_000_000, seconds: 120, session: 'second', phaseIndex: 0 }] }]);
  expect(state.tasks).toEqual([]);
  expect(state.session).toBeNull();
});

test('timer completion credits focus once without claiming the task is complete', () => {
  const start = new Date(2026, 8, 23, 23, 0).getTime();
  let state = reducer(initialState(), { type: 'add', task: { id: 'a', title: '读书' }, now: start });
  state = reducer(state, { type: 'duration', minutes: 35 });
  state = reducer(state, { type: 'toggle', now: start, sessionId: 'a-session' });
  state = reducer(state, { type: 'tick', now: start + 3_600_000 * 3 });
  state = reducer(state, { type: 'tick', now: start + 3_600_000 * 4 });
  expect(state.tasks[0].focusSeconds).toBe(1800);
  expect(state.tasks[0].spans).toEqual([
    { at: start, seconds: 900, session: 'a-session', phaseIndex: 0 },
    { at: start + 1_200_000, seconds: 900, session: 'a-session', phaseIndex: 2 },
  ]);
  const recordedFirstPhase: RoundSlice = {
    id: 'a-session#0', sessionID: 'a-session', taskID: 'a', phaseIndex: 0,
    startedAt: start, seconds: 900, ranges: [[0, 900]],
  };
  const day = buildHistory([], state.tasks, [recordedFirstPhase], state.freeSpans).get(localDay(start))!;
  expect(day.seconds).toBe(1800);
  expect(day.entries.map(e => [e.phaseIndex, e.source])).toEqual([[2, 'span'], [0, 'native']]);
  expect(state.history).toEqual([]);
  expect(state.stats).toEqual({ day: dayKey(start + 2_100_000), count: 1 });
  state = reducer(state, { type: 'complete', id: 'a', now: start + 3_600_000 * 4 });
  expect(state.history[0].focusSeconds).toBe(1800);
  expect(state.history[0].completedAt).toBe(start + 3_600_000 * 4);
});

test('native pause at a delayed timer deadline settles time without starting another session', () => {
  const start = Date.now();
  let state = reducer(initialState(), { type: 'add', task: { id: 'a', title: '最后一段' }, now: start });
  state = reducer(state, { type: 'duration', minutes: 1 });
  state = reducer(state, { type: 'toggle', now: start, sessionId: 'ending' });
  state = reducer(state, { type: 'pause', now: start + 61_000 });
  state = reducer(state, { type: 'pause', now: start + 62_000 });
  expect(state.session?.startedAt).toBeNull();
  expect(state.session?.done).toBe(true);
  expect(state.session?.id).toBe('ending');
  expect(state.stats.count).toBe(1);
  expect(state.tasks[0].focusSeconds).toBe(60);
});

test('anonymous time, queued tasks, break alerts and old saved data do not leak statistics', () => {
  const start = new Date(2026, 8, 24, 10).getTime();
  let state = reducer(initialState(), { type: 'toggle', now: start, sessionId: 'anonymous' });
  state = reducer(state, { type: 'add', task: { id: 'a', title: '后添加的任务' }, now: start + 60_000 });
  state = reducer(state, { type: 'add', task: { id: 'b', title: '队列任务' }, now: start + 65_000 });
  state = reducer(state, { type: 'remove', id: 'b' });
  state = reducer(state, { type: 'complete', id: 'a', now: start + 120_000 });
  expect(state.history[0].focusSeconds).toBe(60);
  expect(state.history).toHaveLength(1);
  const restored = restoreState(JSON.parse(JSON.stringify(state)));
  expect(restored.freeSpans).toEqual([{ at: start, seconds: 60, session: 'anonymous' }]);
  const day = buildHistory(restored.history, restored.tasks, [], restored.freeSpans).get(localDay(start))!;
  expect(day.seconds).toBe(120);
  expect(day.entries).toHaveLength(1);

  const legacy = restoreState({ minutes: 35, tasks: [{ id: 'old', title: '旧任务' }],
    session: { minutes: 35, elapsed: 960, startedAt: null, done: false } });
  expect(legacy.history).toEqual([]);
  expect(legacy.session?.taskId).toBe('old');
  const pausedEvent = reducer(legacy, { type: 'distraction', id: 'paused', sessionId: legacy.session!.id, at: start });
  expect(pausedEvent.tasks[0].distractions).toBe(0);
  const resumed = reducer(legacy, { type: 'toggle', now: start });
  const duringBreak = reducer(resumed, { type: 'distraction', id: 'break', sessionId: resumed.session!.id, at: start + 10_000 });
  expect(duringBreak.tasks[0].distractions).toBe(0);
  expect(reducer(duringBreak, { type: 'complete', id: 'old', now: start + 10_000 }).history[0].focusSeconds).toBe(900);
  expect(focusSecondsAt({ minutes: 60, elapsed: 99999, startedAt: null, done: true }, start)).toBe(3000);
});

test('native dates replace a legacy aggregate and separate each day’s apps, gaps and reminders', () => {
  const before = new Date(2026, 8, 23, 23, 30).getTime();
  const midnight = new Date(2026, 8, 24).getTime();
  const slices: RoundSlice[] = [
    { id: 'same-round', sessionID: 'night', taskID: 'notes', phaseIndex: 0, startedAt: before, seconds: 600, ranges: [[0, 600]] },
    { id: 'same-round', sessionID: 'night', taskID: 'notes', phaseIndex: 0, startedAt: midnight, seconds: 600, ranges: [[600, 1200]] },
  ];
  const legacy = { id: 'notes', title: '整理笔记', completedAt: midnight + 600_000, focusSeconds: 1200, distractions: 0,
    spans: [{ at: before, seconds: 1200, session: 'night' }] };
  const days = buildHistory([legacy], [], slices, []);
  expect(days.get(localDay(before))?.seconds).toBe(600);
  expect(days.get(midnight)?.seconds).toBe(600);
  expect(days.get(localDay(before))?.entries).toHaveLength(1);
  expect(days.get(midnight)?.entries).toHaveLength(1);
  const detail = { roundID: 'same-round', segments: [
    { startSecond: 0, endSecond: 600, appID: 'com.apple.Preview', appName: '预览' },
    { startSecond: 600, endSecond: 700, appID: 'org.zotero.zotero', appName: 'Zotero' },
    { startSecond: 700, endSecond: 800 },
    { startSecond: 800, endSecond: 1200, appID: 'org.zotero.zotero', appName: 'Zotero' },
  ], reminders: [599, 600, 1199, 1200].map(second => ({ second, source: 'camera' })) };
  const prior = appUsage(days.get(localDay(before))!.entries[0], detail);
  expect(prior.apps).toEqual([{ id: 'com.apple.Preview', name: '预览', seconds: 600 }]);
  expect(prior.reminders.map(r => r.second)).toEqual([599]);
  const next = appUsage(days.get(midnight)!.entries[0], detail);
  expect(next.apps).toEqual([{ id: 'org.zotero.zotero', name: 'Zotero', seconds: 500 }]);
  expect(next.unknown).toBe(100);
  expect(next.reminders.map(r => r.second)).toEqual([600, 1199]);
});

test('partial native coverage keeps one round and leaves unobserved focus unattributed', () => {
  const start = new Date(2026, 8, 24, 10).getTime();
  const task = { id: 'task', title: '阅读', focusSeconds: 600, distractions: 0,
    spans: [{ at: start, seconds: 600, session: 'schedule', phaseIndex: 0 }] };
  const native: RoundSlice = { id: 'schedule#0', sessionID: 'schedule', taskID: 'task', phaseIndex: 0,
    startedAt: start, seconds: 300, ranges: [[0, 300]] };
  const day = buildHistory([], [task], [native], []).get(localDay(start))!;
  expect(day.seconds).toBe(600);
  expect(day.entries).toHaveLength(1);
  expect(day.entries[0]).toMatchObject({ id: native.id, seconds: 600 });
  const usage = appUsage(day.entries[0], { roundID: native.id, reminders: [],
    segments: [{ startSecond: 0, endSecond: 300, appID: 'com.apple.Preview', appName: '预览' }] });
  expect(usage.apps).toEqual([{ id: 'com.apple.Preview', name: '预览', seconds: 300 }]);
  expect(usage.unknown).toBe(300);
});

test('two timers on one task appear as separate rounds before and after task completion', async ({ page }) => {
  await page.clock.install({ time: new Date(2026, 8, 24, 14, 0) });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.goto('/');
  const input = page.getByRole('textbox');
  await input.fill('写季度总结');
  await input.press('Enter');
  const slider = page.getByRole('slider', { name: '专注时长' });
  await slider.focus();
  await slider.press('Home');
  for (let i = 0; i < 4; i++) await slider.press('PageUp'); // 20 分钟
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.clock.fastForward(1_200_000);
  await expect(slider).toHaveAttribute('aria-valuenow', '20');
  await expect(page.getByRole('button', { name: '完成任务：写季度总结', exact: true })).toBeVisible();
  const saved = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  expect(saved.tasks[0].focusSeconds).toBe(1200);
  expect(saved.tasks[0].spans).toHaveLength(1);
  expect(saved.tasks[0].spans[0].seconds).toBe(1200);
  expect(Math.abs(saved.tasks[0].spans[0].at - new Date(2026, 8, 24, 14, 0).getTime())).toBeLessThan(10_000);
  expect(saved.history).toEqual([]);
  await openHistory(page);
  await expect(dailyTotal(page)).toContainText(/20\s*分/);
  await page.getByRole('button', { name: '关闭历史任务' }).click();
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.clock.fastForward(1_200_000);
  await page.getByRole('button', { name: '完成任务：写季度总结', exact: true }).click();
  await openHistory(page);
  await expect(dailyTotal(page)).toContainText(/40\s*分/);
  await expect(completionGroup(page, '今天').getByText('写季度总结', { exact: true })).toBeVisible();
  await dailyTotal(page).click();
  await expect(roundPicker(page).getByRole('option')).toHaveCount(2);
  await chooseRound(page, '14:00');
  await expect(page.getByText(noApps).first()).toBeVisible();
  await chooseRound(page, '14:20');
  await expect(page.getByText(noApps).first()).toBeVisible();
});

test('history records native reminders, completion time and focused time across pause and reload', async ({ page }) => {
  await page.clock.install({ time: new Date(2026, 8, 24, 10, 0) });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.addInitScript(() => {
    window.__FOCUS_NATIVE__ = true;
    window.webkit = { messageHandlers: { focusOn: { postMessage: payload => {
      const request = payload as { command: string; requestID: string };
      if (request.command === 'historyRounds') void Promise.resolve().then(() =>
        window.dispatchEvent(new CustomEvent('focus-native-history', {
          detail: { requestID: request.requestID, error: '测试记录不可用' },
        })));
    } } } };
  });
  await page.goto('/');
  const input = page.getByRole('textbox');
  await input.fill('写完今天的提纲'); await input.press('Enter');
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.clock.fastForward(20_000);
  await page.evaluate(() => {
    const session = JSON.parse(localStorage.getItem('focus-on.v1')!).session;
    for (let i = 0; i < 2; i++) window.dispatchEvent(new CustomEvent('focus-native-distraction', {
      detail: { id: 'one-reminder', sessionId: session.id, at: Date.now() },
    }));
    // Generic status changes, including a return that fails, are not new reminders.
    for (const code of ['returning', 'distracted']) window.dispatchEvent(new CustomEvent('focus-native-status', { detail: { code, message: 'test' } }));
  });
  await page.getByRole('button', { name: '暂停任务' }).click();
  await page.clock.fastForward(120_000);
  await page.reload();
  await page.getByRole('button', { name: '继续任务' }).click();
  await page.clock.fastForward(10_000);
  await page.getByRole('button', { name: '完成任务：写完今天的提纲', exact: true }).click();
  await openHistory(page);
  await expect(page.locator('#history-heading')).toBeFocused();
  await expect(page.locator('.timer-section')).toBeHidden();
  await expect(page.locator('.task-section')).toBeHidden();
  await expect(page.locator('.start-button')).toBeHidden();
  await expect(input).toBeHidden();
  await expect(completionGroup(page, '今天').getByText('写完今天的提纲', { exact: true })).toBeVisible();
  await expect(dailyTotal(page)).toContainText(/30\s*秒/);
  await expect(completedTasks(page).getByText('10:02 完成')).toBeVisible();
  await expect(completedTasks(page).getByText('分神 1 次')).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('button', { name: '查看历史任务' })).toBeFocused();
  await page.reload();
  await openHistory(page);
  await expect(completionGroup(page, '今天').getByText('写完今天的提纲', { exact: true })).toBeVisible();
  await expect(dailyTotal(page)).toContainText(/30\s*秒/);
  await page.getByRole('button', { name: '关闭历史任务' }).click();
  await input.fill('下一件事'); await input.press('Enter');
  await expect(page.getByRole('heading', { name: '下一件事', exact: true })).toBeVisible();
  await expect(page.locator('.history-sheet')).toHaveCount(0);
});

test('legacy spans belong to the day of focus even when the task was completed later', async ({ page }) => {
  const completedAt = new Date(2026, 9, 9, 15, 33).getTime();
  const earlier = new Date(2026, 9, 2, 16, 41).getTime();
  await openSavedHistory(page, {
    history: [{ id: 'cross-day', title: '跨天完成的事', completedAt, focusSeconds: 1913, distractions: 0,
      spans: [{ at: earlier, seconds: 1253, session: 'earlier-session' },
        { at: completedAt - 1_200_000, seconds: 600, session: 'today-session' }] }],
  }, new Date(2026, 9, 9, 18));

  await expect(dayBar(page, '2026年10月9日')).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/11\s*分/);
  await expect(page.getByText('跨天完成的事', { exact: true })).toBeVisible();
  await dailyTotal(page).click();
  await chooseRound(page, '15:13');
  await expect(page.getByText(/15:13 开始.*10 分钟/)).toBeVisible();
  await expect(page.getByText(/16:41 开始/)).toBeHidden();
  await page.getByRole('button', { name: '返回任务历史' }).click();

  await page.getByRole('button', { name: '上七天' }).click();
  await dayBar(page, '2026年10月2日').click();
  await expect(dailyTotal(page)).toContainText(/20\s*分/);
  await dailyTotal(page).click();
  await expect(page.getByText(/16:41 开始.*20 分钟 53 秒/)).toBeVisible();
  await expect(page.getByText(noApps).first()).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(dayBar(page, '2026年10月2日')).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toBeFocused();
  const taskTime = completionGroup(page, '今天').getByRole('button', { name: /专注 31 分钟 53 秒/ });
  await taskTime.click();
  const detail = page.getByRole('region', { name: '专注详情' });
  await expect(detail.getByText(/2026年10月9日/)).toBeVisible();
  await expect(detail.getByText(/15:13 开始.*10 分钟/)).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(taskTime).toBeFocused();
  await expect(dayBar(page, '2026年10月2日')).toHaveAttribute('aria-pressed', 'true');
  await page.getByRole('button', { name: '下七天' }).click();
  await dayBar(page, '2026年10月9日').click();
  await expect(dailyTotal(page)).toContainText(/11\s*分/);
});

test('a task with a legacy remainder opens its most recent real round from yesterday', async ({ page }) => {
  const yesterday = new Date(2026, 8, 23, 16, 45).getTime();
  const completedAt = new Date(2026, 8, 24, 10).getTime();
  await openSavedHistory(page, { history: [
    { id: 'notes', title: '整理上周笔记', completedAt, focusSeconds: 720, distractions: 0,
      spans: [{ at: new Date(2026, 8, 22, 11).getTime(), seconds: 180, session: 'earlier-notes' },
        { at: yesterday, seconds: 420, session: 'yesterday-notes' }] },
    { id: 'other', title: '较晚的另一件事', completedAt: yesterday + 3_900_000, focusSeconds: 300, distractions: 0,
      spans: [{ at: yesterday + 3_600_000, seconds: 300, session: 'later-round' }] },
  ] });
  const today = dayBar(page, '2026年9月24日');
  await expect(today).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/2\s*分/);
  const taskTime = completionGroup(page, '今天').getByRole('button', { name: /专注 12 分钟/ });
  await taskTime.click();
  const detail = page.getByRole('region', { name: '专注详情' });
  await expect(detail.getByText(/2026年9月23日/)).toBeVisible();
  await expect(detail.getByRole('heading', { name: '整理上周笔记' })).toBeVisible();
  await expect(detail.getByText(/16:45 开始.*7 分钟/)).toBeVisible();
  await page.getByRole('button', { name: '返回任务历史' }).click();
  await expect(today).toHaveAttribute('aria-pressed', 'true');
  await expect(taskTime).toBeFocused();
});

for (const chartDay of [24, 22]) {
  test('an open task follows its delayed native round with September ' + chartDay + ' selected', async ({ page }) => {
    await page.addInitScript(() => {
      window.__FOCUS_NATIVE__ = true;
      window.webkit = { messageHandlers: { focusOn: { postMessage: payload => {
        const { command, requestID, roundID } = payload as { command: string; requestID: string; roundID?: string };
        if (command === 'historyRounds') sessionStorage.setItem('rounds-request', requestID);
        if (command === 'historyDetail') {
          const detail = { roundID, reminders: [], segments: [
            { startSecond: 0, endSecond: 600, appID: 'com.apple.Preview', appName: '预览' },
          ] };
          queueMicrotask(() => window.dispatchEvent(new CustomEvent('focus-native-history', { detail: { requestID, detail } })));
        }
      } } } };
    });
    const yesterday = new Date(2026, 8, 23, 16, 45).getTime();
    const today = new Date(2026, 8, 24, 10).getTime();
    await openSavedHistory(page, { history: [
      { id: 'notes', title: '整理资料', completedAt: today, focusSeconds: 600 },
      { id: 'review', title: '校对稿件', completedAt: today + 3_600_000, focusSeconds: 600,
        spans: [{ at: today, seconds: 300, session: 'review-today' },
          { at: yesterday + 3_600_000, seconds: 300, session: 'review-yesterday' }] },
    ] });
    const selected = dayBar(page, '2026年9月' + chartDay + '日');
    if (chartDay !== 24) await selected.click();
    const taskTime = completionGroup(page, '今天').getByRole('listitem').filter({ hasText: '整理资料' })
      .getByRole('button', { name: /专注 10 分钟/ });
    await taskTime.click();
    const detail = page.getByRole('region', { name: '专注详情' });
    await expect(detail.getByText(/2026年9月24日/)).toBeVisible();
    await expect(detail.getByText(/任务累计.*10 分钟/)).toBeVisible();

    await page.evaluate(startedAt => window.dispatchEvent(new CustomEvent('focus-native-history', {
      detail: { requestID: sessionStorage.getItem('rounds-request'), rounds: [
        { id: 'native-notes', sessionID: 'notes-session', taskID: 'notes', phaseIndex: 0, startedAt, seconds: 600, ranges: [[0, 600]] },
      ] },
    })), yesterday);
    await expect(detail.getByText(/2026年9月23日/)).toBeVisible();
    await expect(detail.getByRole('heading', { name: '整理资料' })).toBeVisible();
    await expect(detail.getByText(/16:45 开始.*10 分钟/)).toBeVisible();
    await expect(detail.getByText('预览', { exact: true })).toBeVisible();
    await chooseRound(page, '17:45');
    await expect(detail.getByRole('heading', { name: '校对稿件' })).toBeVisible();
    await page.keyboard.press('Escape');
    await expect(taskTime).toBeFocused();
    await expect(selected).toHaveAttribute('aria-pressed', 'true');
  });
}

test('midnight updates completion groups and keeps the earliest selected bar in view', async ({ page }) => {
  await openSavedHistory(page, { history: [
    { id: 'old', title: '周五的笔记', completedAt: new Date(2026, 8, 18, 12).getTime(), focusSeconds: 300, distractions: 0 },
    { id: 'new', title: '周四的笔记', completedAt: new Date(2026, 8, 24, 22).getTime(), focusSeconds: 0, distractions: 0 },
  ] }, new Date(2026, 8, 24, 23, 59));
  const oldest = dayBar(page, '2026年9月18日');
  await oldest.click();
  await expect(oldest).toHaveAttribute('aria-pressed', 'true');
  await expect(completionGroup(page, '今天').getByText('周四的笔记')).toBeVisible();
  await page.clock.fastForward(120_000);
  await expect(oldest).toBeInViewport();
  await expect(oldest).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('group', { name: '七天专注时长' }).getByRole('button', { pressed: true })).toHaveCount(1);
  await expect(completedTasks(page).getByRole('heading')).toHaveText(['昨天', '更早些时间']);
  await expect(completionGroup(page, '昨天').getByText('周四的笔记')).toBeVisible();
  await expect(completionGroup(page, '更早些时间').getByText('周五的笔记')).toBeVisible();
  await page.getByRole('button', { name: '下七天' }).click();
  await expect(dayBar(page, '2026年9月25日')).toHaveAttribute('aria-pressed', 'true');
});

test('global Control and Command Enter shortcuts still control the timer from history', async ({ page }) => {
  await openSavedHistory(page, { tasks: [{ id: 'reading', title: '继续读书' }] });
  await expect(page.locator('#history-heading')).toBeFocused();
  const running = () => page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!).session?.startedAt != null);
  await page.keyboard.press('Control+Enter');
  await expect.poll(running).toBe(true);
  await page.clock.fastForward(10_000);
  await page.keyboard.press('Meta+Enter');
  await expect.poll(running).toBe(false);
  await expect(page.locator('#history-heading')).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('button', { name: '继续任务' })).toBeVisible();
});

test('seven daily bars change the summary above the full list on desktop and phone', async ({ page }) => {
  const today = new Date(2026, 8, 24, 16, 30).getTime();
  const history = [
    { id: 'oldest', title: '读完昨天的一章', completedAt: new Date(2026, 8, 23, 10).getTime(), focusSeconds: 1200, distractions: 1 },
    { id: 'early', title: '整理上午笔记', completedAt: today - 3_600_000, focusSeconds: 600, distractions: 0 },
    { id: 'recent', title: '完成首页交互细节', completedAt: today, focusSeconds: 300, distractions: 0 },
  ];
  await page.setViewportSize({ width: 1024, height: 768 });
  await openSavedHistory(page, { history, tasks: [{ id: 'active', title: '继续手上的任务' }] });

  const days = page.getByRole('button', { name: /2026年9月\d+日/ });
  await expect(days).toHaveCount(7);
  await expect(dayBar(page, '2026年9月18日')).toBeVisible();
  const todayBar = dayBar(page, '2026年9月24日');
  const yesterdayBar = dayBar(page, '2026年9月23日');
  await expect(todayBar).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/15\s*分/);
  const rows = completedTasks(page).getByRole('listitem');
  const titles = ['完成首页交互细节', '整理上午笔记', '读完昨天的一章'];
  await expect(rows).toHaveCount(3);
  await expect(rows).toContainText(titles);
  await expect(page.getByText('3 件已完成', { exact: true })).toBeVisible();
  await expect(page.getByRole('textbox')).toBeHidden();
  await page.screenshot({ path: 'artifacts/history-desktop.png' });

  const bar = yesterdayBar.locator('.day-bar');
  const restingColor = await bar.evaluate(el => getComputedStyle(el).backgroundColor);
  await yesterdayBar.hover();
  await page.clock.fastForward(1000);
  await expect(bar).toHaveCSS('background-color', restingColor);
  await expect(bar).toHaveCSS('box-shadow', 'none');
  await expect(days.and(page.locator('[title]'))).toHaveCount(0);
  await expect(page.getByRole('tooltip')).toHaveCount(0);
  await expect(yesterdayBar).toHaveAccessibleName(/2026年9月23日.*专注 20 分钟/);
  await expect(todayBar).toHaveAttribute('aria-pressed', 'true');
  await yesterdayBar.click();
  await expect(yesterdayBar).toHaveAttribute('aria-pressed', 'true');
  await expect(bar).not.toHaveCSS('background-color', restingColor);
  await expect(dailyTotal(page)).toContainText(/20\s*分/);
  await expect(rows).toContainText(titles);
  await expect(page.getByText('3 件已完成', { exact: true })).toBeVisible();
  await page.setViewportSize({ width: 375, height: 812 });
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth && document.documentElement.scrollHeight <= innerHeight)).toBe(true);
  await expect(days.first()).toBeInViewport();
  await expect(days.last()).toBeInViewport();
  await page.screenshot({ path: 'artifacts/history-mobile.png' });
  await page.keyboard.press('Tab');
  await expect(todayBar).toBeFocused();
  await expect(todayBar).toHaveCSS('outline-style', 'solid');
  await page.keyboard.press('Enter');
  await expect(todayBar).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/15\s*分/);
  await page.getByRole('button', { name: '关闭历史任务' }).click();
  await expect(page.getByRole('heading', { name: '继续手上的任务' })).toBeVisible();
});

test.describe('history in America/New_York', () => {
  test.use({ timezoneId: 'America/New_York' });

  test('completion groups use local calendar days across a month change and a 25-hour day', async ({ page }) => {
    const history = [
      ['十月末深夜', '2026-10-31T23:59:00-04:00'],
      ['上个月的记录', '2026-09-25T12:00:00-04:00'],
      ['昨天凌晨', '2026-11-01T00:01:00-04:00'],
      ['今天凌晨', '2026-11-02T00:02:00-05:00'],
      ['上周五深夜', '2026-10-30T23:59:00-04:00'],
      ['昨晚', '2026-11-01T23:58:00-05:00'],
      ['十月末凌晨', '2026-10-31T00:01:00-04:00'],
    ].map(([title, time]) => ({ id: title, title, completedAt: Date.parse(time), focusSeconds: 0, distractions: 0 }));
    await page.setViewportSize({ width: 375, height: 550 });
    await openSavedHistory(page, { history }, new Date('2026-11-02T00:05:00-05:00'));

    const list = completedTasks(page);
    await expect(list.getByRole('heading')).toHaveText(['今天', '昨天', '前天', '更早些时间']);
    await expect(list.getByRole('listitem')).toHaveCount(history.length);
    await expect(completionGroup(page, '今天').getByRole('listitem')).toContainText(['今天凌晨']);
    await expect(completionGroup(page, '昨天').getByRole('listitem')).toContainText(['昨晚', '昨天凌晨']);
    await expect(completionGroup(page, '前天').getByRole('listitem')).toContainText(['十月末深夜', '十月末凌晨']);
    await expect(completionGroup(page, '更早些时间').getByRole('listitem')).toContainText(['上周五深夜', '上个月的记录']);
    const oldTime = completionGroup(page, '更早些时间').getByRole('listitem').filter({ hasText: '上周五深夜' }).locator('time');
    await expect(oldTime).toHaveText(/2026\D+10\D+30.*23:59 完成/);

    const oldest = list.getByText('上个月的记录', { exact: true });
    await oldest.scrollIntoViewIfNeeded();
    await expect(oldest).toBeInViewport();
    const position = await list.evaluate(el => el.scrollTop);
    expect(position).toBeGreaterThan(0);
    await dayBar(page, '2026年11月1日').click();
    expect(await list.evaluate(el => el.scrollTop)).toBe(position);
    await expect(oldest).toBeInViewport();
  });
});

test.describe('history in America/Santiago', () => {
  test.use({ timezoneId: 'America/Santiago' });

  test('a day starting at 01:00 still groups yesterday and rolls over at the next midnight', async ({ page }) => {
    await openSavedHistory(page, { history: [{
      id: 'saturday', title: '周六笔记', completedAt: Date.parse('2026-09-05T23:58:00-04:00'), focusSeconds: 120,
    }] }, new Date('2026-09-06T23:59:00-03:00'));
    await expect(completionGroup(page, '昨天').getByText('周六笔记')).toBeVisible();
    await expect(dayBar(page, '2026年9月5日')).toHaveAccessibleName(/专注 2 分钟/);
    await page.clock.fastForward(120_000);
    await expect(completionGroup(page, '前天').getByText('周六笔记')).toBeVisible();
    await expect(dayBar(page, '2026年9月7日')).toHaveAttribute('aria-pressed', 'true');
  });
});

test('an empty selected day has no activity and visiting it keeps the timer running', async ({ page }) => {
  await page.clock.install({ time: new Date(2026, 8, 24, 12) });
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.goto('/');
  await page.getByRole('button', { name: '开始任务' }).click();
  await openHistory(page);
  const yesterday = dayBar(page, '2026年9月23日');
  await yesterday.click();
  await expect(yesterday).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/0\s*(?:秒|分)/);
  await expect(page.getByText(/(?:还没有|没有|暂无).*任务/).first()).toBeVisible();
  await dailyTotal(page).click();
  await expect(page.getByRole('heading', { name: '专注详情' })).toBeVisible();
  await expect(page.getByText(/(?:还没有|没有|暂无).*专注/).first()).toBeVisible();
  await page.clock.fastForward(60_000);
  await page.getByRole('button', { name: '返回主页面' }).click();
  await expect(page.locator('.dial-time')).toHaveText('24:00');
  await expect(page.getByRole('button', { name: '暂停任务' })).toBeVisible();
});

test('a paused browser timer crossing midnight credits only the focus worked on each date', async ({ page }) => {
  const start = new Date(2026, 8, 23, 23, 57);
  await page.clock.pauseAt(start);
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.goto('/');
  const slider = page.getByRole('slider', { name: '专注时长' });
  await slider.press('Home');
  await slider.press('PageUp');
  await page.getByRole('textbox').fill('跨夜阅读');
  await page.getByRole('button', { name: '开始任务' }).click();
  await page.clock.fastForward(120_000);
  await page.getByRole('button', { name: '暂停任务' }).click();
  await page.clock.fastForward(180_000);
  await page.getByRole('button', { name: '继续任务' }).click();
  await page.clock.fastForward(180_000);
  await expect(slider).toHaveAttribute('aria-valuenow', '5');
  await page.clock.resume();
  await openHistory(page);
  await expect(dayBar(page, '2026年9月24日')).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/3\s*分/);
  await dayBar(page, '2026年9月23日').click();
  await expect(dailyTotal(page)).toContainText(/2\s*分/);
});

test('recorded app usage follows the chosen round and both detail return paths', async ({ page }) => {
  const first = new Date(2026, 8, 23, 9).getTime();
  const second = new Date(2026, 8, 23, 10).getTime();
  const rounds = [
    { id: 'round-a', sessionID: 'schedule', taskID: 'notes', phaseIndex: 0, startedAt: first, seconds: 600, ranges: [[0, 600]] },
    { id: 'round-b', sessionID: 'schedule', taskID: 'notes', phaseIndex: 2, startedAt: second, seconds: 1200, ranges: [[0, 1200]] },
  ];
  const details = [
    { roundID: 'round-a', segments: [
      { startSecond: 0, endSecond: 480, appID: 'org.zotero.zotero', appName: 'Zotero' },
      { startSecond: 480, endSecond: 600, appID: 'org.inkscape.Inkscape', appName: 'Inkscape' },
    ], reminders: [{ second: 300, source: 'app-dwell-v1' }] },
    { roundID: 'round-b', segments: [
      { startSecond: 0, endSecond: 1200, appID: 'com.barebones.bbedit', appName: 'BBEdit' },
    ], reminders: [] },
  ];
  await page.addInitScript(({ rounds, details }) => {
    window.__FOCUS_NATIVE__ = true;
    window.webkit = { messageHandlers: { focusOn: { postMessage: payload => {
      const { command, requestID, roundID } = payload as { command: string; requestID: string; roundID?: string };
      if (command !== 'historyRounds' && command !== 'historyDetail') return;
      const detail = details.find(round => round.roundID === roundID);
      if (command === 'historyDetail') sessionStorage.setItem('requested-' + roundID, requestID);
      void Promise.resolve().then(() => window.dispatchEvent(new CustomEvent('focus-native-history', {
        detail: command === 'historyRounds' ? { requestID, rounds } : { requestID, detail },
      })));
    } } } };
  }, { rounds, details });
  await openSavedHistory(page, {
    tasks: [{ id: 'active', title: '继续阅读' }],
    history: [{ id: 'notes', title: '整理读书笔记', completedAt: second + 1_200_000, focusSeconds: 1800,
      spans: [{ at: first, seconds: 600, session: 'schedule', phaseIndex: 0 }, { at: second, seconds: 1200, session: 'schedule', phaseIndex: 2 }] }],
  });
  const previousDay = dayBar(page, '2026年9月23日');
  await previousDay.click();
  await expect(dailyTotal(page)).toContainText(/30\s*分/);
  const taskTime = completionGroup(page, '昨天').getByRole('button', { name: /专注 30 分钟/ });
  await taskTime.click();
  await expect(page.getByText('BBEdit', { exact: true }).first()).toBeVisible();
  await page.getByRole('button', { name: '返回任务历史' }).click();
  await expect(taskTime).toBeFocused();
  await expect(previousDay).toHaveAttribute('aria-pressed', 'true');
  await dailyTotal(page).click();
  await expect(page.getByRole('heading', { name: '专注详情' })).toBeFocused();
  await expect(roundPicker(page).getByRole('option')).toHaveCount(2);
  await chooseRound(page, '09:00');
  await expect(page.getByText('Zotero', { exact: true }).first()).toBeVisible();
  await expect(page.getByText('Inkscape', { exact: true }).first()).toBeVisible();
  await expect(page.getByRole('listitem').filter({ hasText: 'Zotero' }).first()).toContainText('8 分钟');
  await expect(page.getByText('实际提醒 1 次')).toBeVisible();
  await page.getByText('应用时间线', { exact: true }).click();
  await expect(page.getByText('08:00 – 10:00', { exact: true })).toBeVisible();
  await expect(page.getByText('BBEdit', { exact: true })).toBeHidden();
  await chooseRound(page, '10:00');
  await expect(page.getByText('BBEdit', { exact: true }).first()).toBeVisible();
  await expect(page.getByText('实际提醒 0 次')).toBeVisible();
  await page.evaluate(detail => window.dispatchEvent(new CustomEvent('focus-native-history', {
    detail: { requestID: sessionStorage.getItem('requested-round-a'), detail },
  })), details[0]);
  await expect(page.getByText('Zotero', { exact: true })).toBeHidden();
  await expect(page.getByText('BBEdit', { exact: true }).first()).toBeVisible();
  await page.getByRole('button', { name: '返回任务历史' }).click();
  await expect(previousDay).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toBeFocused();
  await expect(dailyTotal(page)).toContainText(/30\s*分/);
  await dailyTotal(page).click();
  await page.getByRole('button', { name: '返回主页面' }).click();
  await expect(page.getByRole('button', { name: '查看历史任务' })).toBeFocused();
  await expect(page.getByRole('heading', { name: '继续阅读' })).toBeVisible();
});

test('home, history and details travel along the vertical and horizontal axes', async ({ page }) => {
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.setViewportSize({ width: 1024, height: 768 });
  await page.goto('/');
  const initial = await page.locator('.home-page').boundingBox();
  await page.getByRole('button', { name: '查看历史任务' }).click();
  const frame = await page.evaluate(() => new Promise<{ homeTop: number; homeBottom: number; historyTop: number; visibility: string }>((resolve, reject) => {
    const deadline = performance.now() + 2000;
    const sample = () => {
      const home = document.querySelector('.home-page')!;
      const rect = home.getBoundingClientRect();
      const viewport = document.querySelector('.page-viewport')!.getBoundingClientRect();
      const displacement = viewport.top - rect.top;
      if (displacement > 5 && displacement < rect.height - 5) resolve({ homeTop: rect.top, homeBottom: rect.bottom,
        historyTop: document.querySelector('.history-page')!.getBoundingClientRect().top, visibility: getComputedStyle(home).visibility });
      else if (performance.now() > deadline) reject(new Error('No shared scrolling animation observed'));
      else requestAnimationFrame(sample);
    };
    sample();
  }));
  expect(frame.homeTop).toBeLessThan(initial!.y);
  expect(frame.homeBottom).toBeCloseTo(frame.historyTop, 1);
  expect(frame.visibility).toBe('visible');
  await expect(page.locator('#history-heading')).toBeFocused();
  await expect(page.locator('.home-page')).toBeHidden();
  const viewport = await page.locator('.page-viewport').boundingBox();
  const history = await page.locator('.history-page').boundingBox();
  expect(history!.y).toBeCloseTo(viewport!.y, 1);
  const total = dailyTotal(page);
  const summaryX = (await total.boundingBox())!.x;
  const horizontalFrame = () => page.waitForFunction(({ summaryX, width }) => {
    const overview = document.querySelector('[aria-label="查看当天专注详情"]');
    const detail = Array.from(document.querySelectorAll('h1,h2')).find(h => h.textContent === '专注详情');
    if (!overview || !detail) return false;
    const x = overview.getBoundingClientRect().x;
    const distance = summaryX - x;
    return distance > 5 && distance < width - 5 && detail.getBoundingClientRect().x > x;
  }, { summaryX, width: viewport!.width }, { timeout: 3000 });
  await Promise.all([horizontalFrame(), total.click()]);
  await expect(page.getByRole('heading', { name: '专注详情' })).toBeFocused();
  await Promise.all([horizontalFrame(), page.getByRole('button', { name: '返回任务历史' }).click()]);
  await expect(total).toBeFocused();
  await page.getByRole('button', { name: '关闭历史任务' }).click();
  await expect(page.getByRole('button', { name: '查看历史任务' })).toBeFocused();
  expect(await page.locator('.home-page').boundingBox()).toEqual(initial);
  await expect(page.locator('.history-page')).toHaveCount(0);
});

test('deleting a task keeps the selected day and preserves other days, tasks and totals', async ({ page }) => {
  await openSavedHistory(page, {
    tasks: [{ id: 'active', title: '继续写方案', focusSeconds: 70, distractions: 1 }],
    stats: { day: '2026-9-24', count: 4 },
    history: [
      { id: 'new', title: '今天完成的事', completedAt: new Date(2026, 8, 24, 11).getTime(), focusSeconds: 600, distractions: 2 },
      { id: 'early', title: '上午完成的事', completedAt: new Date(2026, 8, 24, 9).getTime(), focusSeconds: 120, distractions: 0 },
      { id: 'old', title: '昨天完成的事', completedAt: new Date(2026, 8, 23, 10).getTime(), focusSeconds: 900, distractions: 0 },
    ],
  });
  const yesterday = dayBar(page, '2026年9月23日');
  await yesterday.click();
  await page.getByRole('button', { name: '删除历史任务：今天完成的事', exact: true }).click();
  const lastToday = page.getByRole('button', { name: '删除历史任务：上午完成的事', exact: true });
  await expect(lastToday).toBeFocused();
  await expect(page.getByText('2 件已完成', { exact: true })).toBeVisible();
  await lastToday.click();
  const lastTask = completionGroup(page, '昨天').getByRole('button', { name: '删除历史任务：昨天完成的事', exact: true });
  await expect(lastTask).toBeFocused();
  await expect(completedTasks(page).getByRole('heading')).toHaveText(['昨天']);
  await expect(page.getByText('1 件已完成', { exact: true })).toBeVisible();
  await expect(yesterday).toHaveAttribute('aria-pressed', 'true');
  await expect(dailyTotal(page)).toContainText(/15\s*分/);
  await page.reload();
  await openHistory(page);
  await expect(completedTasks(page).getByRole('listitem')).toHaveCount(1);
  await lastTask.click();
  await expect(page.locator('#history-heading')).toBeFocused();
  await expect(completedTasks(page).getByRole('heading')).toHaveCount(0);
  await expect(completedTasks(page).getByText('还没有已完成的任务')).toBeVisible();
  await expect(page.getByText('0 件已完成', { exact: true })).toBeVisible();
  await expect(dayBar(page, '2026年9月24日')).toHaveAttribute('aria-pressed', 'true');
  const stored = await page.evaluate(() => JSON.parse(localStorage.getItem('focus-on.v1')!));
  expect(stored.history).toEqual([]);
  expect(stored.stats.count).toBe(4);
  expect(stored.tasks).toEqual([{ id: 'active', title: '继续写方案', focusSeconds: 70, distractions: 1, spans: [] }]);
  await page.getByRole('button', { name: '关闭历史任务' }).click();
  await expect(page.getByRole('heading', { name: '继续写方案' })).toBeVisible();
});
