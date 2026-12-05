import { useEffect, useState } from 'react';
import { nativeCommand } from '../native';

export type DesktopSource = 'input' | 'title' | 'domain';
export type SceneSettingsData = {
  revision: number; privacy: 'local' | 'standard' | 'enhanced'; textHost: string; cameraHost: string; cameraToken: string;
  cameraAuthorized: boolean; desktop: Record<DesktopSource, boolean>; statuses: Partial<Record<DesktopSource, string>>;
};
export function useSceneSettings() {
  const [settings, setSettings] = useState<SceneSettingsData | null>(null);
  const [uploadHost, setUploadHost] = useState('');
  useEffect(() => {
    const receive = (event: Event) => {
      const value = (event as CustomEvent<SceneSettingsData>).detail;
      if (value?.desktop && Number.isInteger(value.revision)) setSettings(value);
    };
    const transfer = (event: Event) => setUploadHost((event as CustomEvent).detail?.host ?? '');
    window.addEventListener('focus-native-scene-settings', receive);
    window.addEventListener('focus-native-camera-transfer', transfer);
    return () => {
      window.removeEventListener('focus-native-scene-settings', receive);
      window.removeEventListener('focus-native-camera-transfer', transfer);
    };
  }, []);
  return { settings, uploadHost };
}
const sources: [DesktopSource, string][] = [['input', '键鼠活动计数'], ['title', '焦点窗口标题'], ['domain', 'Safari / Chrome 域名']];
const status: Record<string, string> = { denied: '未获授权', unavailable: '当前不可用', filtered: '已过滤', pending: '等待读取', available: '可用' };
export function SceneSettings({ settings }: { settings: SceneSettingsData }) {
  return <details className="settings-info desktop-settings">
    <summary>桌面信号与任务画像</summary>
    {sources.map(([key, label]) => <label className="setting-row" key={key}>
      <span>{label}{settings.desktop[key] && <small>{status[settings.statuses[key] ?? 'pending']}</small>}</span>
      <input type="checkbox" role="switch" aria-label={label} checked={settings.desktop[key]}
        onChange={e => nativeCommand('setDesktopSignal', { source: key, enabled: e.target.checked })} />
    </label>)}
    <label className="setting-row">文本隐私<select value={settings.privacy} onChange={e => nativeCommand('setTextPrivacy', { privacy: e.target.value })}>
      <option value="local">本地</option><option value="standard">标准</option><option value="enhanced">增强</option>
    </select></label>
    <p>{settings.textHost ? (settings.privacy === 'local' ? '生成画像仅发送任务名至 ' : '生成画像发送任务名及手写子任务至 ') + settings.textHost + '。' : '当前使用本地规则，可在任务下方手选场景。'}</p>
    <div className="camera-actions"><button onClick={() => nativeCommand('retryAI')}>重读模型配置</button></div>
  </details>;
}
