import { useEffect, useMemo, useRef, useState, type Dispatch } from 'react';
import { isNative, nativeCommand } from '../native';
import { createID, type Action, type Task } from '../store';
import { changePreference, corrected, isPreference, isProfile, localProfile, nameKey, presets,
  type Candidate, type Correction, type Preference, type Profile } from './model';

type Answer = { profile: Profile; choices: Candidate[]; source: string; analyzing: boolean; revision: number; context: string };
type Lookup = { id: string; task: Task; titleKey: string; revision: number; context: string; settled: boolean };
type Edit = { id: string; titleKey: string; revision: number; context: string; resume: boolean };
const webKey = 'focus-on.web-scenario-preferences.v2';
const titles = (task: Task) => task.subtasks?.map(s => s.title) ?? [];
const contextOf = (task: Task) => JSON.stringify([task.title, ...titles(task)]);
const distinct = (choices: Candidate[]) => [...new Map(choices.map(c => [nameKey(c.name), c])).values()];
function loadPreferences(): Map<string, Preference> {
  try {
    const rows: unknown = JSON.parse(localStorage.getItem(webKey) ?? '[]');
    return new Map(Array.isArray(rows) ? rows.filter(p => Array.isArray(p) && typeof p[0] === 'string' && isPreference(p[1])) : []);
  } catch { return new Map(); }
}
function cancel(lookup: Lookup | undefined) {
  if (lookup && !lookup.settled) {
    lookup.settled = true;
    nativeCommand('cancelScene', { requestID: lookup.id });
  }
}
function lookupScene(live: Map<string, Lookup>, task: Task, revision: number, generate: boolean) {
  const req = { id: createID(), task, titleKey: nameKey(task.title), revision, context: contextOf(task), settled: false };
  live.set(task.id, req);
  queueMicrotask(() => {
    if (live.get(task.id) === req && !req.settled) nativeCommand('scenePlan', {
      requestID: req.id, taskID: task.id, title: task.title, subtasks: titles(task), generate, revision,
    });
  });
}
export function useTaskScenes(tasks: Task[], revision: number, dispatch: Dispatch<Action>) {
  const [answers, setAnswers] = useState<Map<string, Answer>>(() => new Map());
  const [preferences, setPreferences] = useState(() => isNative() ? new Map<string, Preference>() : loadPreferences());
  const manual = useRef(new Map<string, { preference: Preference; failed: boolean; pending: boolean }>());
  const lookups = useRef(new Map<string, Lookup>());
  const edits = useRef(new Map<string, Edit>());
  useEffect(() => {
    if (!isNative()) return;
    const live = lookups.current, writes = edits.current;
    const receive = (event: Event) => {
      const d = (event as CustomEvent).detail;
      if (!d || !isProfile(d.plan, ['model','cache'].includes(d.source))) return;
      const lookup = live.get(d.taskID);
      const write = writes.get(d.taskID);
      const edit = write && write.id === d.requestID ? write : undefined;
      if (!edit && (!lookup || lookup.id !== d.requestID || lookup.settled)) return;
      const titleKey = edit?.titleKey ?? lookup?.titleKey;
      if (!titleKey) return;
      const override = manual.current.get(titleKey);
      if (edit) {
        writes.delete(d.taskID);
        if (override) {
          override.pending = false;
          override.failed = d.source === 'storage-error';
          if (!override.failed && isPreference(d.preference)) {
            override.preference = d.preference;
            setPreferences(prev => new Map(prev).set(titleKey, d.preference));
          }
        }
        // A preference write belongs to every task with this title, including after the origin finishes.
        if (d.source === 'storage-error') {
          setAnswers(prev => {
            const next = new Map(prev);
            for (const [id, peer] of live) {
              const current = prev.get(id);
              if (peer.titleKey === titleKey && current) next.set(id, { ...current, source: 'storage-error' });
            }
            return next;
          });
          return;
        }
        for (const peer of live.values()) {
          if (peer.titleKey === titleKey && peer.settled && (edit.resume || peer.task.id !== d.taskID)) {
            const generate = edit.resume && (peer.task.id === d.taskID || !!peer.task.sceneRequested);
            lookupScene(live, peer.task, peer.revision, generate);
          }
        }
      }
      if (!lookup || (edit && (lookup.revision !== edit.revision || lookup.context !== edit.context))) return;
      if (!edit) lookup.settled = d.source !== 'pending';
      if (!override && isPreference(d.preference)) setPreferences(prev => new Map(prev).set(titleKey, d.preference));
      setAnswers(prev => {
        const previous = prev.get(d.taskID);
        const same = previous?.revision === lookup.revision && previous.context === lookup.context;
        const options = isProfile(d.base) ? d.base.scenarios : same ? previous.choices : [];
        const analyzing = edit ? !!(same && previous.analyzing && !lookup.settled) : d.source === 'pending';
        return new Map(prev).set(d.taskID, { profile: corrected(d.plan, override?.preference),
          choices: distinct([...options, ...d.plan.scenarios]), revision: lookup.revision, context: lookup.context,
          source: override?.failed ? 'storage-error' : d.source, analyzing });
      });
    };
    window.addEventListener('focus-native-scene', receive);
    return () => {
      window.removeEventListener('focus-native-scene', receive);
      for (const req of live.values()) cancel(req);
      live.clear(); writes.clear();
    };
  }, []);
  useEffect(() => {
    if (!isNative() || revision < 0) return;
    const live = lookups.current;
    // A new settings revision re-reads the committed preference from SQLite.
    for (const [id, edit] of edits.current) if (edit.revision !== revision) {
      edits.current.delete(id);
      manual.current.delete(edit.titleKey);
    }
    const ids = new Set(tasks.map(t => t.id));
    for (const [taskID, req] of live) if (!ids.has(taskID)) {
      cancel(req); live.delete(taskID);
      setAnswers(prev => { const next = new Map(prev); next.delete(taskID); return next; });
    }
    for (const task of tasks) {
      const prev = live.get(task.id);
      if (prev?.revision === revision && prev.context === contextOf(task)) {
        prev.task = task;
        continue;
      }
      cancel(prev);
      lookupScene(live, task, revision, !!task.sceneRequested);
    }
  }, [tasks, revision]);

  const current = tasks[0], title = current?.title ?? '';
  const context = current ? contextOf(current) : '[]';
  const saved = current ? answers.get(current.id) : undefined;
  const answer = saved && saved.revision === revision && saved.context === context ? saved : undefined;
  const pref = preferences.get(nameKey(title));
  const local = useMemo(() => localProfile(title, (JSON.parse(context) as string[]).slice(1)), [title, context]);
  const profile = useMemo(() => {
    if (answer) return answer.profile;
    const fallback = corrected(local, pref);
    // While SQLite is checking this context, only an explicit choice can grant permission.
    return isNative() && !pref?.selection?.length ? { ...fallback, confidence: 0 } : fallback;
  }, [answer, local, pref]);
  const choices = distinct([...presets, ...(answer?.choices ?? local.scenarios), ...profile.scenarios]);

  function correct(change: Correction) {
    if (!current) return;
    const key = nameKey(title);
    const previousPreference = preferences.get(key);
    const updated = changePreference(previousPreference, change, choices);
    const resume = change.action === 'automatic';
    if (resume && !current.sceneRequested) dispatch({ type: 'request-scenes', id: current.id });
    // A failed reset must keep the existing choice and leave the retry button available.
    const visible = isNative() && resume && previousPreference ? previousPreference : updated;
    const next = new Map(preferences).set(key, visible);
    setPreferences(next);
    if (!isNative()) {
      try { localStorage.setItem(webKey, JSON.stringify([...next])); } catch { /* still effective this session */ }
      return;
    }
    const previousWrite = manual.current.get(key);
    const recovering = previousWrite?.failed || previousWrite?.pending ? previousWrite.preference : undefined;
    manual.current.set(key, { preference: visible, failed: false, pending: true });
    for (const [id, edit] of edits.current) if (edit.titleKey === key) edits.current.delete(id);
    const updates = new Map<string, Answer>();
    for (const task of tasks.filter(t => nameKey(t.title) === key)) {
      const lookup = lookups.current.get(task.id);
      if (change.action !== 'remove') cancel(lookup);
      const previous = answers.get(task.id), context = contextOf(task);
      const before = previous?.context === context && previous.revision === revision ? previous.profile : localProfile(task.title, titles(task));
      const analyzing = change.action === 'remove' && !!previous?.analyzing && previous.context === context && previous.revision === revision;
      updates.set(task.id, { profile: corrected(before, visible), choices: previous?.choices ?? choices, source: 'manual', analyzing, revision, context });
    }
    setAnswers(prev => new Map([...prev, ...updates]));
    const id = createID();
    edits.current.set(current.id, { id, titleKey: key, revision, context, resume });
    nativeCommand('correctScene', { requestID: id, taskID: current.id, title, subtasks: titles(current), ...change, ...(recovering ? { recovering } : {}), revision });
  }
  return { profile, choices, source: answer?.source ?? (pref ? 'manual' : 'local'), analyzing: !!answer?.analyzing,
    canResume: pref?.selection !== undefined, correct };
}
