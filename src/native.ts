import { useEffect, useState } from 'react';
import type { Profile } from './scenes/model';
import type { SceneSettingsData } from './scenes/SceneSettings';
import { makePlan } from './session';
import type { Session } from './session';
import type { Task } from './store';

type MonitorStatus = { code: string; message: string };
declare global {
  interface Window {
    __FOCUS_NATIVE__?: boolean;
    __FOCUS_NATIVE_SCENES__?: boolean;
    __FOCUS_NATIVE_DEADLINE__?: boolean;
    __FOCUS_NATIVE_PAUSE__?: { at: number; sessionId: string };
    webkit?: { messageHandlers?: { focusOn?: { postMessage: (message: unknown) => void } } };
  }
}
export const isNative = () => window.__FOCUS_NATIVE__ === true;
export function nativeCommand(command: string, extra: Record<string, unknown> = {}) {
  window.webkit?.messageHandlers?.focusOn?.postMessage({ command, ...extra });
}
export type DistractionEvent = { id: string; sessionId: string; at: number };
export function useNativeDistractions(onDistraction: (event: DistractionEvent) => void) {
  useEffect(() => {
    const receive = (event: Event) => {
      const detail = (event as CustomEvent<DistractionEvent>).detail;
      if (isNative() && typeof detail?.id === 'string' && typeof detail.sessionId === 'string' && Number.isFinite(detail.at)) onDistraction(detail);
    };
    window.addEventListener('focus-native-distraction', receive);
    return () => window.removeEventListener('focus-native-distraction', receive);
  }, [onDistraction]);
}
export function useNativeMonitoring(session: (Session & { taskId?: string | null }) | null,
  onPause: (at?: number, sessionId?: string) => void, task: Task | undefined, minutes: number,
  sceneProfile: Profile | null, settings: SceneSettingsData | null) {
  const taskTitle = task?.title ?? '';
  const currentTaskID = task?.id ?? null;
  const subtaskId = task?.subtasks?.find(s => !s.done)?.id ?? null;
  const [enabled, setEnabled] = useState(() => {
    try { return localStorage.getItem('focus-on.camera') !== 'off'; } catch { return true; }
  });
  const [status, setStatus] = useState<MonitorStatus>({ code: 'idle', message: '摄像头仅在专注时开启' });
  const [aiPreference, setAIEnabled] = useState(() => {
    try { return localStorage.getItem('focus-on.ai') === 'on'; } catch { return false; }
  });
  const aiEnabled = settings?.cameraAuthorized ?? (!window.__FOCUS_NATIVE_SCENES__ && aiPreference);
  const [aiStatus, setAIStatus] = useState('AI 识别未启用');
  const [recording, setRecording] = useState<MonitorStatus>({ code: 'idle', message: '' });
  useEffect(() => {
    const receive = (event: Event) => {
      const detail = (event as CustomEvent<MonitorStatus>).detail;
      if (typeof detail?.code === 'string' && typeof detail?.message === 'string') setStatus(detail);
    };
    window.addEventListener('focus-native-status', receive);
    const receiveAI = (event: Event) => {
      const detail = (event as CustomEvent<{ message: string }>).detail;
      if (typeof detail?.message === 'string') setAIStatus(detail.message);
    };
    window.addEventListener('focus-native-ai', receiveAI);
    const receiveRecording = (event: Event) => {
      const detail = (event as CustomEvent<MonitorStatus>).detail;
      if (typeof detail?.code === 'string' && typeof detail.message === 'string') setRecording(detail);
    };
    window.addEventListener('focus-native-recording', receiveRecording);
    nativeCommand('ready');
    return () => {
      window.removeEventListener('focus-native-status', receive);
      window.removeEventListener('focus-native-ai', receiveAI);
      window.removeEventListener('focus-native-recording', receiveRecording);
    };
  }, []);
  useEffect(() => {
    const receive = (event: Event) => {
      const detail = (event as CustomEvent<{ at?: number; sessionId?: string }>).detail;
      onPause(Number.isFinite(detail?.at) ? detail.at : undefined, detail?.sessionId);
    };
    window.addEventListener('focus-native-pause', receive);
    return () => window.removeEventListener('focus-native-pause', receive);
  }, [onPause]);
  useEffect(() => {
    if (!isNative()) return;
    nativeCommand('sync', { taskTitle, currentTaskID, semanticEnabled: aiEnabled, schedule: {
      sessionId: session?.id ?? null,
      taskId: session?.taskId ?? null,
      subtaskId: session?.taskId ? subtaskId : null,
      sceneProfile: session?.taskId ? sceneProfile : null,
      running: session?.startedAt != null && !session.done,
      startedAt: session?.startedAt == null ? null : session.startedAt / 1000,
      elapsed: session?.elapsed ?? 0,
      phases: makePlan(session?.minutes ?? minutes),
      monitoring: enabled,
    } });
  }, [session, enabled, aiEnabled, taskTitle, currentTaskID, minutes, subtaskId, sceneProfile]);
  const changeEnabled = (value: boolean) => {
    setEnabled(value);
    try { localStorage.setItem('focus-on.camera', value ? 'on' : 'off'); } catch { /* still works this session */ }
  };
  const changeAIEnabled = (value: boolean) => {
    nativeCommand('setCameraConsent', { enabled: value, token: settings?.cameraToken });
    setAIEnabled(value);
    try { localStorage.setItem('focus-on.ai', value ? 'on' : 'off'); } catch { /* still works this session */ }
  };
  return { native: isNative(), enabled, setEnabled: changeEnabled, status, recording, aiEnabled, setAIEnabled: changeAIEnabled, aiStatus };
}
