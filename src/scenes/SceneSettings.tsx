import { useEffect, useState } from 'react';
import { nativeCommand } from '../native';

export type DesktopSource = 'input' | 'title' | 'domain';
type AttentionSettings = { pet: boolean; strongSeconds: number; switchThreshold: number; allowed: string[]; blocked: string[] };
export type SceneSettingsData = {
  revision: number; privacy: 'local' | 'standard' | 'enhanced'; textHost: string; cameraHost: string; cameraToken: string;
  cameraAuthorized: boolean; desktop: Record<DesktopSource, boolean>; statuses: Partial<Record<DesktopSource, string>>;
  attention?: AttentionSettings;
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

function ActivityLists({ rules }: { rules: AttentionSettings }) {
  const [allowed, setAllowed] = useState(rules.allowed.join('\n'));
  const [blocked, setBlocked] = useState(rules.blocked.join('\n'));
  const [error, setError] = useState('');
  function entries(text: string) { return [...new Set(text.toLowerCase().split(/[\s,，]+/).filter(Boolean))].sort(); }
  const changed = allowed !== rules.allowed.join('\n') || blocked !== rules.blocked.join('\n');
  return <form className="activity-lists" onSubmit={event => {
    event.preventDefault();
    const lists = { allowed: entries(allowed), blocked: entries(blocked) };
    const valid = (id: string) => id.length <= 253 && id.split('.').every(part =>
      part.length <= 63 && /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(part));
    if (Object.values(lists).some(list => list.length > 128 || !list.every(valid))) {
      setError('请填写域名或应用 bundle ID，每份名单最多 128 项。');
      return;
    }
    setError('');
    setAllowed(lists.allowed.join('\n'));
    setBlocked(lists.blocked.join('\n'));
    nativeCommand('setActivityLists', lists);
  }}>
    <p>每行一个域名或应用 bundle ID。名单保存后立即生效。</p>
    <label>始终允许<textarea rows={2} value={allowed} spellCheck={false} onChange={e => setAllowed(e.target.value)} /></label>
    <label>始终限制<textarea rows={2} value={blocked} spellCheck={false} onChange={e => setBlocked(e.target.value)} /></label>
    {error && <small role="alert">{error}</small>}
    <div className="camera-actions"><button type="submit" disabled={!changed}>保存名单</button></div>
  </form>;
}

function DesktopReminders({ rules }: { rules: AttentionSettings }) {
  function update(change: Partial<Pick<AttentionSettings, 'pet' | 'strongSeconds' | 'switchThreshold'>>) {
    nativeCommand('setAttentionRules', change);
  }
  return <details className="settings-info desktop-settings">
    <summary>桌面提醒规则</summary>
    <label className="setting-row"><span>桌面宠物提醒<small>从下一专注段使用桌面规则驱动宠物。默认只记录候选提醒。</small></span>
      <input type="checkbox" role="switch" aria-label="桌面宠物提醒" checked={rules.pet} onChange={e => update({ pet: e.target.checked })} /></label>
    <label className="setting-row">受限活动持续<select value={rules.strongSeconds} onChange={e => update({ strongSeconds: Number(e.target.value) })}>
      {Array.from({ length: 16 }, (_, i) => i + 15).map(n => <option key={n} value={n}>{n} 秒</option>)}</select></label>
    <label className="setting-row">两分钟内灰黑名单切换<select value={rules.switchThreshold} onChange={e => update({ switchThreshold: Number(e.target.value) })}>
      {Array.from({ length: 19 }, (_, i) => i + 2).map(n => <option key={n} value={n}>{n} 次</option>)}</select></label>
    <ActivityLists key={JSON.stringify([rules.allowed, rules.blocked])} rules={rules} />
  </details>;
}

export function SceneSettings({ settings }: { settings: SceneSettingsData }) {
  return <>
    {sources.map(([key, label]) => <label className="setting-row" key={key}>
      <span><strong>{label}</strong>{settings.desktop[key] && <small>{status[settings.statuses[key] ?? 'pending']}</small>}</span>
      <input type="checkbox" role="switch" aria-label={label} checked={settings.desktop[key]}
        onChange={e => nativeCommand('setDesktopSignal', { source: key, enabled: e.target.checked })} />
    </label>)}
    <label className="setting-row"><strong>文本隐私</strong><select value={settings.privacy} onChange={e => nativeCommand('setTextPrivacy', { privacy: e.target.value })}>
      <option value="local">本地</option><option value="standard">标准</option><option value="enhanced">增强</option>
    </select></label>
    <p className="settings-help">{settings.textHost ? (settings.privacy === 'local' ? '生成画像仅发送任务名至 ' : '生成画像发送任务名及手写子任务至 ') + settings.textHost + '。' : '当前使用本地规则，可在任务下方手选场景。'}</p>
    {settings.privacy === 'enhanced' && settings.textHost && <p className="settings-help">标题分类会将任务主题和获准的窗口标题发送至 {settings.textHost}。</p>}
    <div className="camera-actions"><button onClick={() => nativeCommand('retryAI')}>重读模型配置</button></div>
    {settings.attention && <DesktopReminders rules={settings.attention} />}
  </>;
}
