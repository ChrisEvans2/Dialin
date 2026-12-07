import { StrictMode, useEffect, useLayoutEffect, useReducer, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { MotionConfig } from 'motion/react';
import { ChartBar, GearSix, ListChecks, Minus } from '@phosphor-icons/react';
import { FocusWorkspace } from './FocusWorkspace';
import { HistoryPanel } from './HistoryPanel';
import { FocusRecapButton } from './recap/FocusRecap';
import { SettingsDialog, type SettingsSelection, type SettingsTab } from './SettingsDialog';
import { sessionView } from './session';
import { useSessionClock } from './useSessionClock';
import { useSceneSettings } from './scenes/SceneSettings';
import { useTaskScenes } from './scenes/useTaskScenes';
import { createID, loadState, reducer, STORAGE } from './store';
import { applyTheme, loadTheme, saveTheme } from './theme';
import { isNative, nativeCommand, useNativeDistractions, useNativeMonitoring } from './native';
import './styles.css';

const monitorLabels: Record<string, string> = {
  ai: 'AI 识别中', focused: '本地监测中', suspected: '正在确认偏离', idle: '摄像头已关闭',
  calibrating: '自动适应中', denied: '监测未开启', unavailable: '监测未开启',
  permission: '等待摄像头权限', unknown: '暂时无法判断',
};

function App() {
  const [state, dispatch] = useReducer(reducer, undefined, loadState);
  const [theme, setTheme] = useState(loadTheme);
  const [draft, setDraft] = useState('');
  const [focusMode, setFocusMode] = useState<'pointer' | 'keyboard'>('keyboard');
  const [historyOpen, setHistoryOpen] = useState(false);
  const [preferences, setPreferences] = useState<SettingsSelection | null>(null);
  const [taskOptionsSession, setTaskOptionsSession] = useState<string | null>(null);
  const [notice, setNotice] = useState('');
  const [now, setNow] = useSessionClock(state.session, dispatch);
  const historyButton = useRef<HTMLButtonElement>(null);
  const audio = useRef<AudioContext | null>(null);
  const previousPhase = useRef('');
  const running = state.session?.startedAt != null;
  const locked = !!state.session && !state.session.done;
  const view = sessionView(state.session, state.minutes, now);
  const resting = locked && view.phase.kind === 'break';
  const reviewPhase = resting ? view.index - 1 : state.session?.done ? view.index : undefined;
  const recapRound = isNative() && !historyOpen
    ? state.session?.id && reviewPhase !== undefined ? state.session.id + '#' + reviewPhase
      : !state.session ? state.finishedRound : undefined
    : undefined;
  const current = state.tasks[0];
  const currentID = current?.id;
  const phaseKey = state.session ? `${view.index}:${state.session.done}` : '';
  const taskOptionsOpen = locked && taskOptionsSession === state.session?.id;
  const { settings: sceneSettings, uploadHost } = useSceneSettings();
  const scene = useTaskScenes(state.tasks, sceneSettings?.revision ?? (window.__FOCUS_NATIVE_SCENES__ ? -1 : 0), dispatch);
  const monitor = useNativeMonitoring(state.session, (at, sessionId) => {
    const time = Date.now(); setNow(time); dispatch({ type: 'pause', now: at ?? time, sessionId });
  }, current, state.minutes, current ? scene.profile : null, sceneSettings);
  const monitoringEnabled = monitor.enabled || monitor.aiEnabled;
  const cameraLabel = monitoringEnabled ? monitorLabels[monitor.status.code] ?? '专注提醒' : '仅计时';
  const monitorLabel = monitor.recording.code === 'error' ? '记录不可用'
    : !monitoringEnabled && monitor.recording.code === 'recording' ? '本机记录中' : cameraLabel;
  const monitoringMessage = [monitoringEnabled ? monitor.status.message : '摄像头已关闭，仅观察电脑活动', monitor.recording.message].filter(Boolean).join(' · ');

  useNativeDistractions(event => dispatch({ type: 'distraction', ...event }));

  function completeTask(id: string, time: number) {
    dispatch({ type: 'complete', id, now: time });
    setNotice('任务已完成');
  }

  useEffect(() => {
    const control = (event: Event) => {
      if (!isNative()) return;
      const detail = (event as CustomEvent<{ action?: string; taskID?: string }>).detail;
      const time = Date.now();
      if (detail?.action === 'complete' && currentID && detail.taskID === currentID) {
        completeTask(currentID, time);
      } else if (detail?.action === 'toggle' || detail?.action === 'reset' || detail?.action === 'skip-break') {
        setNow(time);
        // Menu-bar controls affect the saved session without submitting an unfinished draft.
        dispatch({ type: detail.action, now: time, sessionId: createID() });
      }
    };
    window.addEventListener('focus-native-control', control);
    return () => window.removeEventListener('focus-native-control', control);
  }, [currentID, setNow]);

  useEffect(() => { try { localStorage.setItem(STORAGE, JSON.stringify(state)); } catch { setNotice('浏览器未允许保存，当前页面仍可正常使用'); } }, [state]);
  useEffect(() => { if (!notice) return; const timer = setTimeout(() => setNotice(''), 3000); return () => clearTimeout(timer); }, [notice]);
  useEffect(() => {
    if (phaseKey && previousPhase.current && phaseKey !== previousPhase.current && state.sound && audio.current) {
      const ctx = audio.current;
      const oscillator = ctx.createOscillator(); const gain = ctx.createGain();
      oscillator.connect(gain); gain.connect(ctx.destination);
      oscillator.frequency.value = 660; gain.gain.setValueAtTime(0.07, ctx.currentTime); gain.gain.exponentialRampToValueAtTime(0.001, ctx.currentTime + 0.8);
      oscillator.start(); oscillator.stop(ctx.currentTime + 0.8);
    }
    previousPhase.current = phaseKey;
  }, [phaseKey, state.sound]);

  useLayoutEffect(() => {
    if (historyOpen) document.getElementById('history-heading')?.focus({ preventScroll: true });
  }, [historyOpen]);

  function closeHistory() {
    setHistoryOpen(false);
    historyButton.current?.focus({ preventScroll: true });
  }
  function openSettings(tab: SettingsTab) {
    setPreferences({ tab });
  }
  function enableAudio() {
    audio.current ??= new AudioContext();
    void audio.current.resume();
  }
  function submitDraft(time: number) {
    if (!draft.trim()) return;
    dispatch({ type: 'add', task: { id: createID(), title: draft.trim() }, now: time });
    setDraft('');
  }
  function toggle() {
    const time = Date.now();
    if (resting) {
      setNow(time); dispatch({ type: 'skip-break', now: time });
      return;
    }
    if (!locked && state.minutes < 1) return;
    if (state.sound) enableAudio();
    if (!running) {
      submitDraft(time);
      setTaskOptionsSession(null);
    }
    setNow(time); dispatch({ type: 'toggle', now: time, sessionId: createID() });
  }
  useEffect(() => {
    const key = (event: KeyboardEvent) => {
      if (preferences || event.isComposing || event.defaultPrevented || document.querySelector('.recap-dialog[open]')) return;
      if (historyOpen && event.key === 'Escape') { event.preventDefault(); closeHistory(); return; }
      if ((event.metaKey || event.ctrlKey) && event.key === 'Enter') { event.preventDefault(); toggle(); }
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  });

  return <MotionConfig reducedMotion="user" transition={{ type: 'spring', stiffness: 240, damping: 30 }}>
    <div className="app-shell" data-native={monitor.native} data-focus-mode={focusMode}
      data-quiet={!historyOpen && (running || resting)} data-resting={!historyOpen && resting}
      onPointerDownCapture={() => setFocusMode('pointer')}
      onKeyDownCapture={event => {
        if (!['Shift', 'Control', 'Alt', 'Meta'].includes(event.key)) setFocusMode('keyboard');
      }}>
      <header className="app-header">
        {historyOpen ? <button className="brand brand-button" onClick={closeHistory} aria-label="返回主页面">
          <span className="brand-symbol" aria-hidden="true" />focus on
        </button> : <div className="brand"><span className="brand-symbol" aria-hidden="true" />focus on</div>}
        <div className="header-actions">
          {locked && !historyOpen && <button className="icon-button task-options-button" aria-label="任务选项" title="任务选项"
            aria-expanded={taskOptionsOpen} aria-controls="task-options"
            onClick={() => setTaskOptionsSession(taskOptionsOpen ? null : state.session!.id)}><ListChecks size={18} /></button>}
          {monitor.native && <button className={`icon-button monitor-status monitor-${monitoringEnabled ? monitor.status.code : 'idle'}`}
            aria-label={`专注提醒设置 · ${monitorLabel}`} title={`${monitorLabel} · ${monitoringMessage}`}
            onClick={() => openSettings('attention')}><span className="monitor-dot" aria-hidden="true" /></button>}
          <button ref={historyButton} className="icon-button history-toggle" aria-expanded={historyOpen} aria-controls="task-history"
            aria-label={historyOpen ? '关闭历史任务' : '查看历史任务'} title={historyOpen ? '关闭历史任务' : '查看历史任务'}
            onClick={historyOpen ? closeHistory : () => setHistoryOpen(true)}><ChartBar size={19} /></button>
          {monitor.native && <button className="icon-button minimize-button" aria-label="最小化到菜单栏" title="最小化到菜单栏，计时继续"
            onClick={() => nativeCommand('minimizeToMenuBar')}><Minus size={18} /></button>}
          <button className="icon-button settings-button" aria-label="设置" title="设置"
            onClick={() => openSettings('appearance')}><GearSix size={19} /></button>
        </div>
      </header>
      {uploadHost && !preferences && <span className="camera-transfer window-transfer" role="status">正在发送摄像头画面 · {uploadHost}</span>}
      <div className="home-page" hidden={historyOpen}>
        <FocusWorkspace tasks={state.tasks} minutes={state.minutes} view={view} locked={locked} running={running} resting={resting}
          taskOptionsOpen={taskOptionsOpen} draft={draft} onDraftChange={setDraft} onSubmit={() => submitDraft(Date.now())}
          onToggle={toggle} onReset={() => { dispatch({ type: 'reset', now: Date.now() }); setNotice('计时已重置'); }}
          onComplete={id => completeTask(id, Date.now())}
          recap={recapRound ? <FocusRecapButton key={recapRound} roundID={recapRound} /> : undefined}
          scene={scene} scenePending={!!window.__FOCUS_NATIVE_SCENES__ && !sceneSettings} dispatch={dispatch} />
      </div>
      {historyOpen && <HistoryPanel tasks={state.history} active={state.tasks} freeSpans={state.freeSpans} live={running}
        refreshKey={[state.session?.id, state.session?.startedAt, state.session?.elapsed, state.session?.done].join('/')}
        onDelete={id => { dispatch({ type: 'delete-history', id }); setNotice('历史记录已删除'); }} />}
      <div className="sr-only" role="status" aria-live="polite">{state.session?.done ? '本次专注已完成' : locked ? view.phase.kind === 'break' ? '进入五分钟休息' : `第 ${Math.floor(view.index / 2) + 1} 段专注${running ? '进行中' : '已暂停'}` : ''}</div>
      <div className="sr-only" role="status">{notice}</div>
      <SettingsDialog selection={preferences} onTab={openSettings} onClose={() => setPreferences(null)} theme={theme}
        onTheme={value => { saveTheme(value); setTheme(value); }} sound={state.sound}
        onSound={enabled => { dispatch({ type: 'sound', enabled }); if (enabled) enableAudio(); }}
        monitor={monitor} settings={sceneSettings} monitoringMessage={monitoringMessage} running={running} resting={resting} uploadHost={uploadHost} />
    </div>
  </MotionConfig>;
}

applyTheme(loadTheme());
createRoot(document.getElementById('root')!).render(<StrictMode><App /></StrictMode>);
