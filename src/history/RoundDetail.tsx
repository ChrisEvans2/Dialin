import { useMemo, useState } from 'react';
import { ArrowLeft, ArrowUp, CaretDown } from '@phosphor-icons/react';
import { clockText } from '../session';
import { appUsage, dateLabel, focusDuration, timeLabel, type HistoryDetail, type HistoryEntry } from './model';
import { useRoundDetail } from './useRecordingHistory';

function ApplicationList({ entry, detail }: { entry: HistoryEntry; detail: HistoryDetail }) {
  const [expanded, setExpanded] = useState(false);
  const usage = useMemo(() => appUsage(entry, detail), [entry, detail]);
  return <section className="application-list" aria-label="应用使用">
    <div className="application-heading"><h3>应用使用</h3><span>实际提醒 {usage.reminders.length} 次</span></div>
    <ul className="usage-rows">{usage.apps.map(app =>
      <li key={app.id}><div><span title={app.id}>{app.name}</span><time>{focusDuration(app.seconds)}</time></div>
        <div className="usage-track" aria-hidden="true"><i style={{ width: app.seconds / entry.seconds * 100 + '%' }} /></div></li>)}
      {usage.unknown > 0 && <li className="unknown-usage"><div><span>未识别时段</span><time>{focusDuration(usage.unknown)}</time></div></li>}
    </ul>
    {usage.intervals.length > 0 && <details className="round-timeline" onToggle={e => setExpanded(e.currentTarget.open)}>
      <summary>应用时间线</summary>
      {expanded && <ol>{usage.intervals.map(interval => <li key={interval.from}>
        <span>{clockText(interval.from)} – {clockText(interval.to)}</span>{interval.name}</li>)}</ol>}
    </details>}
    {usage.reminders.length > 0 && <details className="round-timeline"><summary>提醒记录</summary>
      <ol>{usage.reminders.map((r, i) => <li key={i}><span>{clockText(r.second)}</span>
        {['app-dwell-v1', 'app-dwell-v2'].includes(r.source) ? '应用停留提醒' : r.source === 'legacy-semantic' ? 'AI 专注提醒' : '专注提醒'}</li>)}</ol>
    </details>}
  </section>;
}

export function RoundDetail({ entries, entry, day, onSelect, onBack, onHome, refreshKey, live }: {
  entries: HistoryEntry[]; entry?: HistoryEntry; day: number; onSelect: (id: string) => void;
  onBack: () => void; onHome: () => void; refreshKey: string; live: boolean;
}) {
  const detail = useRoundDetail(entry?.source === 'native' ? entry.id : null, refreshKey, live);
  return <section className="history-sheet round-sheet" aria-labelledby="round-heading">
    <div className="history-heading"><div><h1 id="round-heading" tabIndex={-1}>专注详情</h1><p>{dateLabel.format(day)}</p></div>
      <nav aria-label="详情导航">
        <button className="icon-button" type="button" aria-label="返回任务历史" title="返回任务历史" onClick={onBack}><ArrowLeft size={22} /></button>
        <button className="icon-button" type="button" aria-label="返回主页面" title="返回主页面" onClick={onHome}><ArrowUp size={22} /></button>
      </nav>
    </div>
    {!entry ? <div className="day-empty">当天还没有专注记录</div> :
      <div className="round-scroll" key={day}>
        <div className="round-overview">
          <div><h2>{entry.title}</h2><p>{entry.source === 'total' ? '任务累计' : timeLabel.format(entry.startedAt) + ' 开始'} · 专注 {focusDuration(entry.seconds)}</p></div>
          {entries.length > 1 && <label className="round-picker">
            <select aria-label="选择专注记录" value={entry.id} onChange={e => onSelect(e.target.value)}>
              {entries.map(item => <option key={item.id} value={item.id}>{timeLabel.format(item.startedAt)} · {item.title}</option>)}
            </select><CaretDown size={14} aria-hidden="true" />
          </label>}
        </div>
        {entry.source !== 'native' ? <p className="detail-message">{entry.source === 'total'
          ? '这条任务只保存了累计时长，没有应用明细。' : '这轮专注没有保存应用明细。'}</p> :
          <>
            {detail.error && <p className="detail-message" role="status">应用明细暂时无法读取。 <button onClick={detail.retry}>重试</button></p>}
            {detail.value ? <ApplicationList key={entry.id} entry={entry} detail={detail.value} /> :
              !detail.error && <p className="detail-message" role="status">正在读取应用明细…</p>}
          </>}
      </div>}
  </section>;
}
