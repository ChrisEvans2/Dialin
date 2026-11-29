import type { FocusSpan, HistoryTask, Task } from '../store';

export type RoundSlice = {
  id: string; sessionID: string; taskID?: string | null; startedAt: number;
  seconds: number; ranges: [number, number][]; phaseIndex?: number;
};
export type HistoryEntry = RoundSlice & { title: string; source: 'native' | 'span' | 'total' };
export type HistoryDetail = {
  roundID: string;
  segments: { startSecond: number; endSecond: number; appID?: string | null; appName?: string }[];
  reminders: { second: number; source: string }[];
};
export type HistoryDay = { seconds: number; entries: HistoryEntry[]; tasks: HistoryTask[] };
export const emptyDay: HistoryDay = { seconds: 0, entries: [], tasks: [] };
export const dateLabel = new Intl.DateTimeFormat('zh-CN', { year: 'numeric', month: 'long', day: 'numeric', weekday: 'long' });
export const timeLabel = new Intl.DateTimeFormat('zh-CN', { hour: '2-digit', minute: '2-digit', hour12: false });

export function localDay(time: number): number {
  const d = new Date(time);
  return d.setHours(0, 0, 0, 0);
}
export function shiftDay(day: number, amount: number): number {
  const d = new Date(day);
  d.setDate(d.getDate() + amount);
  return d.setHours(0, 0, 0, 0);
}
export function focusDuration(seconds: number): string {
  const total = Math.floor(seconds);
  if (total < 60) return total + ' 秒';
  const minutes = Math.floor(total / 60);
  const rest = total % 60 ? ' ' + total % 60 + ' 秒' : '';
  if (minutes < 60) return minutes + ' 分钟' + rest;
  return Math.floor(minutes / 60) + ' 小时' + (minutes % 60 ? ' ' + minutes % 60 + ' 分钟' : '') + rest;
}

export function buildHistory(completed: HistoryTask[], active: Task[], native: RoundSlice[], freeSpans: FocusSpan[]) {
  const days = new Map<number, HistoryDay>();
  const tasks = [...completed, ...active];
  const names = new Map(tasks.map(t => [t.id, t.title]));
  const recordedSessions = new Map<string, { entry: HistoryEntry; remaining: number }[]>();
  const spansByTask = new Map(tasks.map(t => [t.id, new Set(t.spans.map(s => s.session))]));
  const nativeWithoutSpan = new Map<string, number>();
  function day(at: number) {
    const key = localDay(at);
    let value = days.get(key);
    if (!value) { value = { seconds: 0, entries: [], tasks: [] }; days.set(key, value); }
    return value;
  }
  function add(entry: HistoryEntry) {
    const slice = day(entry.startedAt);
    slice.seconds += entry.seconds;
    slice.entries.push(entry);
  }
  for (const round of native) {
    const entry: HistoryEntry = { ...round, source: 'native', title: round.taskID ? names.get(round.taskID) ?? '专注记录' : '自由专注' };
    add(entry);
    const rows = recordedSessions.get(round.sessionID) ?? [];
    rows.push({ entry, remaining: entry.seconds });
    recordedSessions.set(round.sessionID, rows);
    if (round.taskID && !spansByTask.get(round.taskID)?.has(round.sessionID)) {
      nativeWithoutSpan.set(round.taskID, (nativeWithoutSpan.get(round.taskID) ?? 0) + round.seconds);
    }
  }
  for (const task of completed) day(task.completedAt).tasks.push(task);
  const entries = new Map<string, HistoryEntry>();
  function addSpans(spans: FocusSpan[], task?: Task) {
    let spanSeconds = 0;
    for (const span of spans) {
      spanSeconds += span.seconds;
      const id = 'web/' + span.session + '#' + (span.phaseIndex ?? 'session');
      const end = span.at + span.seconds * 1000;
      for (let at = span.at; at < end;) {
        const date = localDay(at);
        const until = Math.min(end, shiftDay(date, 1));
        if (!(until > at)) break;
        const key = id + '/' + date;
        const entry = entries.get(key) ?? { id, sessionID: span.session, startedAt: at,
          phaseIndex: span.phaseIndex, seconds: 0, ranges: [], source: 'span', title: '自由专注' };
        if (task) { entry.taskID = task.id; entry.title = task.title; }
        entry.startedAt = Math.min(entry.startedAt, at);
        entry.seconds += (until - at) / 1000;
        entries.set(key, entry);
        at = until;
      }
    }
    return spanSeconds;
  }
  addSpans(freeSpans);
  for (const task of tasks) {
    const spanSeconds = addSpans(task.spans, task);
    // Pre-recording task histories may have a total but no dated focus intervals.
    const remaining = task.focusSeconds - spanSeconds - (nativeWithoutSpan.get(task.id) ?? 0);
    if ('completedAt' in task && typeof task.completedAt === 'number' && remaining >= 1) {
      add({ id: 'total/' + task.id, sessionID: '', taskID: task.id, startedAt: task.completedAt,
        seconds: remaining, ranges: [], title: task.title, source: 'total' });
    }
  }
  // Old web spans collapsed pauses and breaks into the first start time. Match
  // the observed dates first, then use any remaining coverage from the same round.
  const pending = Array.from(entries.values(), entry => {
    const candidates = (recordedSessions.get(entry.sessionID) ?? []).filter(({ entry: r }) =>
      entry.phaseIndex === undefined || r.phaseIndex === entry.phaseIndex || r.id === entry.sessionID + '#' + entry.phaseIndex);
    const sameDay = candidates.filter(r => localDay(r.entry.startedAt) === localDay(entry.startedAt));
    return { entry, candidates, sameDay };
  }).sort((a, b) => Number(b.entry.phaseIndex !== undefined) - Number(a.entry.phaseIndex !== undefined));
  function consume(entry: HistoryEntry, rows: { remaining: number }[]) {
    for (const row of rows) {
      const covered = Math.min(entry.seconds, row.remaining);
      entry.seconds -= covered;
      row.remaining -= covered;
      if (entry.seconds <= 0) break;
    }
  }
  for (const { entry, sameDay } of pending) consume(entry, sameDay);
  for (const { entry, candidates, sameDay } of pending) {
    consume(entry, candidates);
    if (entry.seconds <= 0) continue;
    if (sameDay.length === 1) {
      // Timer seconds beyond the available samples remain unknown in this round.
      sameDay[0].entry.seconds += entry.seconds;
      day(entry.startedAt).seconds += entry.seconds;
    } else {
      if (sameDay.length > 1) entry.source = 'total';
      add(entry);
    }
  }
  for (const value of days.values()) {
    value.entries.sort((a, b) => b.startedAt - a.startedAt || a.id.localeCompare(b.id));
    value.tasks.sort((a, b) => b.completedAt - a.completedAt);
  }
  return days;
}

type TaskGroup = { label: string; tasks: HistoryTask[]; showDate?: boolean };

export function completedTaskHistory(days: Map<number, HistoryDay>, today: number) {
  const recent = new Map<number, TaskGroup>();
  ['今天', '昨天', '前天'].forEach((label, i) => recent.set(shiftDay(today, -i), { label, tasks: [] }));
  const earlier: TaskGroup = { label: '更早些时间', tasks: [], showDate: true };
  // buildHistory already sorts tasks and rounds within each local day.
  const newestFirst = [...days].sort(([a], [b]) => b - a);
  const candidates = new Map<string, HistoryEntry[]>();
  for (const [, day] of newestFirst) {
    for (const entry of day.entries) {
      if (!entry.taskID) continue;
      const entries = candidates.get(entry.taskID);
      if (entries) entries.push(entry);
      else candidates.set(entry.taskID, [entry]);
    }
  }
  const roundByTask = new Map<string, HistoryEntry>();
  for (const [date, day] of newestFirst) {
    const group = recent.get(date) ?? earlier;
    for (const task of day.tasks) {
      group.tasks.push(task);
      const entries = candidates.get(task.id);
      if (!entries) continue;
      const round = entries.find(e => e.source !== 'total' && localDay(e.startedAt) === date) ??
        entries.find(e => e.source !== 'total') ?? entries[0];
      roundByTask.set(task.id, round);
    }
  }
  return { groups: [...recent.values(), earlier].filter(group => group.tasks.length > 0), roundByTask };
}

export function appUsage(entry: HistoryEntry, detail: HistoryDetail) {
  const apps = new Map<string, { id: string; name: string; seconds: number }>();
  const intervals: { from: number; to: number; name: string }[] = [];
  for (const segment of detail.segments) {
    const name = segment.appName || segment.appID || '未识别时段';
    for (const [start, end] of entry.ranges) {
      const from = Math.max(start, segment.startSecond), to = Math.min(end, segment.endSecond);
      if (from >= to) continue;
      intervals.push({ from, to, name });
      if (segment.appID) {
        const app = apps.get(segment.appID) ?? { id: segment.appID, name, seconds: 0 };
        app.seconds += to - from;
        apps.set(segment.appID, app);
      }
    }
  }
  const sorted = [...apps.values()].sort((a, b) => b.seconds - a.seconds || a.name.localeCompare(b.name));
  const unknown = Math.max(0, entry.seconds - sorted.reduce((sum, app) => sum + app.seconds, 0));
  const reminders = detail.reminders.filter(r => entry.ranges.some(([from, to]) => from <= r.second && r.second < to));
  return { apps: sorted, unknown, intervals, reminders };
}
