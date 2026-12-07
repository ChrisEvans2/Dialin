import { useLayoutEffect, useRef, type KeyboardEvent } from 'react';
import { X } from '@phosphor-icons/react';
import { nativeCommand, type useNativeMonitoring } from './native';
import { SceneSettings, type SceneSettingsData } from './scenes/SceneSettings';
import type { Theme } from './theme';
import './settings.css';

const tabs = [['appearance', '外观'], ['attention', '专注提醒'], ['desktop', '桌面信号']] as const;
export type SettingsTab = typeof tabs[number][0];
export type SettingsSelection = { tab: SettingsTab };
type Monitor = ReturnType<typeof useNativeMonitoring>;

function CameraSettings({ monitor, settings, message, running, resting }: {
  monitor: Monitor; settings: SceneSettingsData | null; message: string; running: boolean; resting: boolean;
}) {
  const enabled = monitor.enabled || monitor.aiEnabled;
  const canRetry = ['unavailable', 'unknown'].includes(monitor.status.code);
  if (!monitor.native) return <p className="settings-help">摄像头提醒需使用 macOS 应用。</p>;
  return <div className="camera-settings">
    <label className="setting-row"><span><strong>摄像头专注提醒</strong><small>在本机识别头部和视线，持续偏离时提醒。</small></span>
      <input type="checkbox" role="switch" aria-label="摄像头专注提醒" checked={monitor.enabled}
        onChange={e => monitor.setEnabled(e.target.checked)} /></label>
    <label className="setting-row"><span><strong>AI 摄像头识别</strong><small>{settings?.cameraHost ? '允许发送抽样画面至 ' + settings.cameraHost : '结合当前任务与连续画面，推断可能的专注或分神状态。'}</small></span>
      <input type="checkbox" role="switch" aria-label="AI 摄像头识别"
        disabled={window.__FOCUS_NATIVE_SCENES__ && (!settings?.cameraHost || settings.privacy === 'local')}
        checked={monitor.aiEnabled} onChange={e => monitor.setAIEnabled(e.target.checked)} /></label>
    <p className="settings-help" role="status">{message}</p>
    {enabled && monitor.status.code === 'denied' ? <div className="camera-actions">
      <button onClick={() => nativeCommand('settings')}>打开摄像头权限设置</button>
      <button disabled={!running} onClick={() => nativeCommand('retry')}>已授权，重试</button>
    </div> : enabled && (monitor.enabled || canRetry) && <div className="camera-actions">
      <button disabled={!running || resting} onClick={() => nativeCommand(canRetry ? 'retry' : 'calibrate')}>{canRetry ? '重试监测' : '重新适应坐姿'}</button>
    </div>}
    {monitor.aiEnabled && <>
      <p className="settings-help ai-status">{monitor.aiStatus.split('\n')[0]}</p>
      <div className="camera-actions"><button onClick={() => nativeCommand('retryAI')}>重新读取 AI 配置</button></div>
    </>}
    <div className="camera-actions">
      <button onClick={() => nativeCommand('monitorDiagnostics')}>监测诊断</button>
      <button onClick={() => nativeCommand('eyeTest')}>眼动测试（实验）</button>
    </div>
    <details className="settings-info">
      <summary>监测与隐私</summary>
      {monitor.enabled && <p>开始后会自动适应。调整屏幕或坐姿后，可面向工作屏幕，点“重新适应坐姿”。</p>}
      <p>启用 AI 后，当前任务与抽样图片会发送到配置的接口，用于推断可能的分神。本机不录像、不保存图片，暂停、休息或结束后停止采集与请求。AI 结果可能误判或无法判断。</p>
    </details>
  </div>;
}

export function SettingsDialog({
  selection, onTab, onClose, theme, onTheme, sound, onSound, monitor, settings, monitoringMessage, running, resting, uploadHost,
}: {
  selection: SettingsSelection | null; onTab: (tab: SettingsTab) => void; onClose: () => void;
  theme: Theme; onTheme: (theme: Theme) => void; sound: boolean; onSound: (sound: boolean) => void;
  monitor: Monitor; settings: SceneSettingsData | null; monitoringMessage: string;
  running: boolean; resting: boolean; uploadHost: string;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const close = useRef<HTMLButtonElement>(null);
  const scroll = useRef<HTMLDivElement>(null);
  const tab = selection?.tab;
  useLayoutEffect(() => {
    if (selection && dialog.current && !dialog.current.open) {
      dialog.current.showModal();
      close.current?.focus({ preventScroll: true });
    }
    if (scroll.current) scroll.current.scrollTop = 0;
  }, [selection]);

  function navigateTabs(event: KeyboardEvent) {
    const index = tabs.findIndex(([value]) => value === tab);
    const next = { ArrowLeft: (index + tabs.length - 1) % tabs.length, ArrowRight: (index + 1) % tabs.length,
      Home: 0, End: tabs.length - 1 }[event.key];
    if (next === undefined) return;
    event.preventDefault();
    const [value] = tabs[next];
    onTab(value);
    document.getElementById(`settings-tab-${value}`)?.focus();
  }

  return <dialog ref={dialog} className="settings-dialog" aria-labelledby="settings-title"
    onClose={event => { if (!event.currentTarget.open) onClose(); }}
    onClick={event => { if (event.target === event.currentTarget) dialog.current?.close(); }}>
    <div className="settings-sheet">
      <h2 id="settings-title" className="sr-only">专注偏好</h2>
      <div className="settings-heading">
        <div className="settings-tabs" role="tablist" aria-label="设置分类" onKeyDown={navigateTabs}>
          {tabs.map(([value, title]) => <button type="button" role="tab" key={value} id={`settings-tab-${value}`}
            aria-selected={tab === value} tabIndex={tab === value ? 0 : -1} aria-controls={`settings-pane-${value}`}
            onClick={() => onTab(value)}>{title}</button>)}
        </div>
        <button ref={close} className="icon-button" aria-label="关闭设置" onClick={() => dialog.current?.close()}><X size={18} /></button>
      </div>
      {uploadHost && tab && <p className="camera-transfer" role="status">正在发送摄像头画面 · {uploadHost}</p>}
      <div ref={scroll} className="settings-scroll">
        <section className="settings-pane" id="settings-pane-appearance" role="tabpanel"
          aria-labelledby="settings-tab-appearance" hidden={tab !== 'appearance'}>
          <div className="setting-row"><strong>外观主题</strong>
            <div className="theme-options" role="radiogroup" aria-label="外观主题">
              {(['light', 'dark'] as const).map(value => <label className="theme-option" key={value}>
                <input className="sr-only" type="radio" name="theme" value={value} checked={theme === value} onChange={() => onTheme(value)} />
                <span>{value === 'light' ? '浅色' : '深色'}</span>
              </label>)}
            </div>
          </div>
          <label className="setting-row"><span><strong>阶段结束提示音</strong><small>专注或休息结束时，轻声提醒。</small></span>
            <input type="checkbox" role="switch" checked={sound} onChange={e => onSound(e.target.checked)} /></label>
          <details className="settings-info"><summary>总时长包含休息</summary>
            <p>满 35 分钟后自动分段，每段专注不超过 25 分钟，段间休息 5 分钟。休息结束后自动继续。</p>
          </details>
        </section>
        <section className="settings-pane" id="settings-pane-attention" role="tabpanel"
          aria-labelledby="settings-tab-attention" hidden={tab !== 'attention'}>
          <CameraSettings monitor={monitor} settings={settings} message={monitoringMessage} running={running} resting={resting} />
        </section>
        <section className="settings-pane desktop-settings" id="settings-pane-desktop" role="tabpanel"
          aria-labelledby="settings-tab-desktop" hidden={tab !== 'desktop'}>
          {monitor.native && settings ? <SceneSettings settings={settings} /> :
            <p className="settings-help">{monitor.native && window.__FOCUS_NATIVE_SCENES__ ? '正在读取桌面信号设置…' : '桌面信号设置需使用 macOS 应用。'}</p>}
        </section>
      </div>
    </div>
  </dialog>;
}
