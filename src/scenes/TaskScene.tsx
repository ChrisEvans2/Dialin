import { CaretDown, X } from '@phosphor-icons/react';
import { minimumConfidence, type Candidate, type Correction, type Profile } from './model';

export function TaskScene({ profile, choices, source, analyzing, canResume, correct, disabled }: {
  disabled?: boolean; profile: Profile; choices: Candidate[]; source: string; analyzing: boolean; canResume: boolean; correct: (change: Correction) => void;
}) {
  return <div className="task-scene" role="group" aria-label="任务场景">
    {profile.scenarios.map(s => <span className="scene-option" key={s.name}>
      <span className="scene-name" title={s.name}>{s.name}</span><button type="button" disabled={disabled} aria-label={'移除场景：' + s.name} title={'移除' + s.name}
        onClick={() => correct({ action: 'remove', name: s.name })}><X size={11} weight="bold" /></button>
    </span>)}
    <span className="scene-picker">
      <select disabled={disabled} aria-label="调整场景（可选）" value="" onChange={e => correct({ action: 'select', name: e.target.value })}>
        <option value="" disabled>调整场景（可选）</option>
        {choices.map(c => <option key={c.name} value={c.name}>{c.name}</option>)}
      </select>
      <CaretDown size={11} weight="bold" className="scene-picker-icon" aria-hidden="true" />
    </span>
    {analyzing ? <small className="scene-status" role="status">正在分析场景…</small> :
      profile.confidence < minimumConfidence && <small className="scene-status">{canResume ? '已清空场景，使用全局规则' : '使用全局规则'}</small>}
    {canResume && <button type="button" className="scene-resume" disabled={disabled}
      onClick={() => correct({ action: 'automatic' })}>恢复自动分析</button>}
    {source === 'storage-error' && <small className="scene-status scene-error" role="status">画像未能保存到本机</small>}
  </div>;
}
