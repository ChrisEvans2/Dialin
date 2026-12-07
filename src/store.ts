import { clampMinutes, dayKey, elapsedAt, focusSecondsAt, makePlan, sessionView } from './session';
import type { Session } from './session';

export type FocusSpan = { at: number; seconds: number; session: string; phaseIndex?: number };
export type UserSubtask = { id: string; title: string; done: boolean };
export type Task = { id: string; title: string; sceneRequested?: boolean; subtasks?: UserSubtask[]; focusSeconds: number; distractions: number; spans: FocusSpan[] };
export type HistoryTask = Task & { completedAt: number };
type TrackedSession = Session & { id: string; taskId: string | null; creditedFocusSeconds: number; distractionIDs: string[] };
export type State = {
  minutes: number; tasks: Task[]; history: HistoryTask[]; session: TrackedSession | null;
  stats: { day: string; count: number }; sound: boolean; freeSpans: FocusSpan[];
  finishedRound?: string;
};
export type Action =
  | { type: 'request-scenes'; id: string }
  | { type: 'duration'; minutes: number }
  | { type: 'add'; task: { id: string; title: string }; now: number }
  | { type: 'add-subtask'; id: string; subtask: UserSubtask }
  | { type: 'toggle-subtask'; id: string; subtaskId: string }
  | { type: 'remove-subtask'; id: string; subtaskId: string }
  | { type: 'remove' | 'select'; id: string }
  | { type: 'delete-history'; id: string }
  | { type: 'complete'; id: string; now: number }
  | { type: 'toggle' | 'pause' | 'reset' | 'tick' | 'skip-break'; now: number; sessionId?: string }
  | { type: 'distraction'; sessionId: string; id: string; at: number }
  | { type: 'sound'; enabled: boolean };

export const STORAGE = 'focus-on.v1';
export const initialState = (): State => ({ minutes: 25, tasks: [], history: [], freeSpans: [], session: null, stats: { day: dayKey(), count: 0 }, sound: false });
export const createID = () => crypto.randomUUID?.() ?? Array.from(crypto.getRandomValues(new Uint32Array(4)), n => n.toString(16)).join('-');
const nonnegative = (value: unknown): number => typeof value === 'number' && Number.isFinite(value) && value >= 0 ? value : 0;

export function restoreState(saved: unknown): State {
  const initial = initialState();
  if (!saved || typeof saved !== 'object') return initial;
  const data = saved as Record<string, any>;
  if (!Number.isFinite(data.minutes) || !Array.isArray(data.tasks)) return initial;
  function restoreSpans(value: unknown): FocusSpan[] {
    return (Array.isArray(value) ? value : []).flatMap((span: any) =>
      Number.isFinite(span?.at) && span.at > 0 && span.at <= 8.64e15 && Number.isFinite(span?.seconds) && span.seconds > 0 && typeof span?.session === 'string'
        ? [{ at: span.at, seconds: span.seconds, session: span.session,
            ...(Number.isInteger(span.phaseIndex) && span.phaseIndex >= 0 ? { phaseIndex: span.phaseIndex } : {}) }] : []);
  }
  function task(value: any): Task | null {
    if (typeof value?.id !== 'string' || typeof value?.title !== 'string' || !value.title.trim()) return null;
    return { id: value.id, title: value.title.slice(0, 160),
      ...(value.sceneRequested === true ? { sceneRequested: true } : {}),
      ...(Array.isArray(value.subtasks) ? { subtasks: value.subtasks.flatMap((s: Partial<UserSubtask> | null) =>
        typeof s?.id === 'string' && typeof s.title === 'string' && s.title.trim()
          ? [{ id: s.id, title: s.title.trim().slice(0, 160), done: s.done === true }] : []) } : {}),
      focusSeconds: nonnegative(value.focusSeconds), distractions: Math.floor(nonnegative(value.distractions)), spans: restoreSpans(value.spans) };
  }
  const tasks = data.tasks.map(task).filter((t: Task | null): t is Task => t !== null);
  const history: HistoryTask[] = (Array.isArray(data.history) ? data.history : []).flatMap((value: any) => {
    const parsed = task(value);
    return parsed && Number.isFinite(value.completedAt) && value.completedAt > 0 && value.completedAt <= 8.64e15 ? [{ ...parsed, completedAt: value.completedAt }] : [];
  });
  const s = data.session;
  let session: TrackedSession | null = null;
  if (s && Number.isFinite(s.minutes) && s.minutes >= 1 && s.minutes <= 120 && Number.isFinite(s.elapsed) && s.elapsed >= 0 &&
      (s.startedAt === null || Number.isFinite(s.startedAt)) && typeof s.done === 'boolean') {
    session = {
      minutes: s.minutes, elapsed: s.elapsed, startedAt: s.done ? null : s.startedAt, done: s.done,
      id: typeof s.id === 'string' ? s.id : createID(),
      taskId: s.taskId === null ? null : tasks.find((t: Task) => t.id === s.taskId)?.id ?? tasks[0]?.id ?? null,
      creditedFocusSeconds: Math.min(nonnegative(s.creditedFocusSeconds), focusSecondsAt(s, Date.now())),
      distractionIDs: Array.isArray(s.distractionIDs) ? s.distractionIDs.filter((id: unknown) => typeof id === 'string') : [],
    };
  }
  return { ...initial, minutes: clampMinutes(data.minutes), tasks, history, freeSpans: restoreSpans(data.freeSpans), session, sound: data.sound === true,
    ...(typeof data.finishedRound === 'string' && data.finishedRound.length <= 256 && /#[02468]$/.test(data.finishedRound)
      ? { finishedRound: data.finishedRound } : {}),
    stats: typeof data.stats?.day === 'string' && Number.isInteger(data.stats.count) && data.stats.count >= 0 ? data.stats : initial.stats };
}

export function loadState(): State {
  try {
    const state = restoreState(JSON.parse(localStorage.getItem(STORAGE) || 'null'));
    const pause = window.__FOCUS_NATIVE__ && window.__FOCUS_NATIVE_PAUSE__;
    return pause && Number.isFinite(pause.at) && typeof pause.sessionId === 'string'
      ? reducer(state, { type: 'pause', now: pause.at, sessionId: pause.sessionId }) : state;
  }
  catch { return initialState(); }
}

// Reconstruct only the newly credited focus intervals on this run's wall clock.
// A pause or a break creates a real gap that the calendar must not count.
function creditSpans(existing: FocusSpan[], s: TrackedSession, focused: number, now: number): FocusSpan[] {
  const origin = (s.startedAt ?? now) - s.elapsed * 1000;
  const spans = [...existing];
  let elapsed = 0, priorFocus = 0;
  const plan = makePlan(s.minutes);
  for (const [index, phase] of plan.entries()) {
    if (phase.kind === 'focus') {
      const from = Math.max(0, s.creditedFocusSeconds - priorFocus);
      const to = Math.min(phase.seconds, focused - priorFocus);
      if (to > from) {
        const at = origin + (elapsed + from) * 1000;
        const previous = spans.at(-1);
        if (previous?.session === s.id && (previous.phaseIndex ?? 0) === index &&
            Math.abs(previous.at + previous.seconds * 1000 - at) < 1) {
          spans[spans.length - 1] = { ...previous, seconds: previous.seconds + to - from };
        } else {
          spans.push({ at, seconds: to - from, session: s.id, ...(plan.length > 1 ? { phaseIndex: index } : {}) });
        }
      }
      priorFocus += phase.seconds;
    }
    elapsed += phase.seconds;
  }
  return spans;
}

/** Settle at lifecycle boundaries; ticks do not write to storage four times a second. */
function settle(state: State, now: number): State {
  const s = state.session;
  if (!s) return state;
  const focused = focusSecondsAt(s, now);
  const added = Math.max(0, focused - s.creditedFocusSeconds);
  const view = sessionView(s, state.minutes, now);
  const ended = !s.done && view.finished;
  const completedAt = s.startedAt === null ? now : s.startedAt + Math.max(0, view.total - s.elapsed) * 1000;
  const credit = (task: Task): Task => ({ ...task, focusSeconds: task.focusSeconds + added,
    spans: creditSpans(task.spans, s, focused, now) });
  return { ...state,
    tasks: added > 0 ? state.tasks.map(task => task.id === s.taskId ? credit(task) : task) : state.tasks,
    freeSpans: !s.taskId && added > 0 ? creditSpans(state.freeSpans, s, focused, now) : state.freeSpans,
    session: { ...s, creditedFocusSeconds: focused, ...(ended ? { elapsed: view.total, startedAt: null, done: true } : {}) },
    stats: ended ? { day: dayKey(completedAt), count: (state.stats.day === dayKey(completedAt) ? state.stats.count : 0) + 1 } : state.stats,
  };
}

export function reducer(state: State, action: Action): State {
  switch (action.type) {
    case 'duration': return state.session && !state.session.done ? state : { ...state, minutes: clampMinutes(action.minutes), session: null };
    case 'add': {
      const task = { ...action.task, sceneRequested: true, focusSeconds: 0, distractions: 0, spans: [] };
      // A task added to an anonymous timer only owns time from this point onward.
      const attach = state.session && !state.session.done && !state.session.taskId && !state.tasks.length;
      const next = attach ? settle(state, action.now) : state;
      const session = attach && next.session && !next.session.done ? { ...next.session, taskId: task.id } : next.session;
      return { ...next, session, tasks: [...next.tasks, task] };
    }
    case 'request-scenes':
      return { ...state, tasks: state.tasks.map(t => t.id === action.id ? { ...t, sceneRequested: true } : t) };
    case 'add-subtask':
      return { ...state, tasks: state.tasks.map(t => t.id !== action.id || t.subtasks?.some(s => s.id === action.subtask.id) ? t
        : { ...t, sceneRequested: true, subtasks: [...t.subtasks ?? [], action.subtask] }) };
    case 'toggle-subtask':
      return { ...state, tasks: state.tasks.map(t => t.id !== action.id ? t
        : { ...t, subtasks: t.subtasks?.map(s => s.id !== action.subtaskId ? s : { ...s, done: !s.done }) }) };
    case 'remove-subtask':
      return { ...state, tasks: state.tasks.map(t => t.id !== action.id ? t
        : { ...t, subtasks: t.subtasks?.filter(s => s.id !== action.subtaskId) }) };
    case 'remove': return { ...state, tasks: state.tasks.filter(t => t.id !== action.id), session: state.session?.taskId === action.id ? null : state.session };
    case 'delete-history': return { ...state, history: state.history.filter(t => t.id !== action.id) };
    case 'select': return state.session && !state.session.done ? state : { ...state, session: null, tasks: [...state.tasks.filter(t => t.id === action.id), ...state.tasks.filter(t => t.id !== action.id)] };
    case 'complete': {
      if (!state.tasks.some(t => t.id === action.id)) return state;
      const next = settle(state, action.now);
      const { sceneRequested: _requested, ...task } = next.tasks.find(t => t.id === action.id)!;
      const session = next.session?.taskId === task.id ? next.session : null;
      let finishedRound = next.finishedRound;
      if (session) {
        const view = sessionView(session, state.minutes, action.now);
        const phase = view.phase.kind === 'break' ? view.index - 1 : view.index;
        finishedRound = session.id + '#' + phase;
      }
      return { ...next, tasks: next.tasks.filter(t => t.id !== action.id),
        session: session ? null : next.session, finishedRound,
        history: [{ ...task, completedAt: action.now }, ...next.history] };
    }
    case 'sound': return { ...state, sound: action.enabled };
    case 'reset': return { ...settle(state, action.now), session: null };
    case 'skip-break': {
      const s = state.session;
      if (!s || s.done) return state;
      const view = sessionView(s, state.minutes, action.now);
      // Re-evaluate at click time: a delayed or duplicate click must not skip focus.
      if (view.finished || view.phase.kind !== 'break') return state;
      const next = settle(state, action.now);
      const elapsed = view.plan.slice(0, view.index + 1).reduce((sum, phase) => sum + phase.seconds, 0);
      return { ...next, session: { ...next.session!, elapsed, startedAt: action.now } };
    }
    case 'pause': {
      if (state.session?.startedAt == null) return state;
      if (action.sessionId && (action.sessionId !== state.session.id || action.now < state.session.startedAt)) return state;
      const next = settle(state, action.now);
      const s = next.session!;
      return { ...next, session: { ...s, elapsed: elapsedAt(s, action.now), startedAt: null } };
    }
    case 'toggle': {
      const next = settle(state, action.now);
      const s = next.session;
      if (!s || s.done) {
        // A fresh session needs at least one minute; native controls reach here too.
        if (next.minutes < 1) return next;
        return { ...next, finishedRound: undefined, session: { id: action.sessionId ?? String(action.now), taskId: next.tasks[0]?.id ?? null,
          creditedFocusSeconds: 0, distractionIDs: [], minutes: next.minutes, elapsed: 0, startedAt: action.now, done: false } };
      }
      return { ...next, session: { ...s, elapsed: elapsedAt(s, action.now), startedAt: s.startedAt === null ? action.now : null } };
    }
    case 'tick': {
      const s = state.session;
      if (!s || s.done || s.startedAt === null || (action.sessionId && action.sessionId !== s.id)) return state;
      return sessionView(s, state.minutes, action.now).finished ? settle(state, action.now) : state;
    }
    case 'distraction': {
      const s = state.session;
      if (!s || s.done || s.startedAt === null || s.id !== action.sessionId || s.distractionIDs.includes(action.id) ||
          !Number.isFinite(action.at) || action.at < s.startedAt) return state;
      const view = sessionView(s, state.minutes, action.at);
      if (view.finished || view.phase.kind !== 'focus') return state;
      return { ...state, session: { ...s, distractionIDs: [...s.distractionIDs, action.id] },
        tasks: state.tasks.map(task => task.id === s.taskId ? { ...task, distractions: task.distractions + 1 } : task) };
    }
  }
}
