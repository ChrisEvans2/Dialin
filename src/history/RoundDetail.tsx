import { useMemo, useState } from 'react';
import { ArrowLeft, CaretDown } from '@phosphor-icons/react';
import { clockText } from '../session';
import type { HistoryTask } from '../store';
import { appUsage, dateLabel, focusDuration, localDay, timeLabel, type HistoryDetail, type HistoryEntry } from './model';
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
        {reminderLabel(r.source)}</li>)}</ol>
    </details>}
  </section>;
}

function reminderLabel(source: string) {
  if (source === 'desktop-attention-v1-budget') return '宠物表情提醒';
  if (source === 'desktop-attention-v1') return '桌面强提醒';
  if (source === 'legacy-semantic') return 'AI 专注提醒';
  if (['app-dwell-v1', 'app-dwell-v2'].includes(source)) return '应用停留提醒';
  return '专注提醒';
}

export function RoundDetail({ entries, entry, task, day, onSelect, onBack, refreshKey, live }: {
  entries: HistoryEntry[]; entry?: HistoryEntry; task?: HistoryTask; day: number; onSelect: (id: string) => void;
  onBack?: () => void; refreshKey: string; live: boolean;
}) {
  const detail = useRoundDetail(entry?.source === 'native' ? entry.id : null, refreshKey, live);
  const title = entry?.title ?? task?.title;
  return <section className="round-sheet" aria-labelledby="round-heading">
    <h2 id="round-heading" className="sr-only" tabIndex={-1}>专注详情</h2>
    <div className="round-scroll" key={day}>
      <div className="round-overview">
        <div>
          {title && <h3>{title}</h3>}
          <p>{dateLabel.format(day)}</p>
          {entry && <p>{entry.source === 'total' ? '任务累计' : timeLabel.format(entry.startedAt) + ' 开始'} · 专注 {focusDuration(entry.seconds)}</p>}
        </div>
        {onBack && <button className="icon-button" type="button" aria-label="返回任务历史" title="返回任务历史" onClick={onBack}><ArrowLeft size={18} /></button>}
      </div>
      {task && <p className="task-history-meta">
        <time dateTime={new Date(task.completedAt).toISOString()}>
          {localDay(task.completedAt) !== day && dateLabel.format(task.completedAt) + ' '}
          {timeLabel.format(task.completedAt)} 完成
        </time>
        {task.distractions > 0 && <span>提醒 {task.distractions} 次</span>}
      </p>}
      {!entry ? <p className="day-empty">{task ? '这项任务没有专注记录' : '当天还没有专注记录'}</p> : <>
          {entries.length > 1 && <div className="round-picker">
            <select aria-label="选择专注记录" value={entry.id} onChange={e => onSelect(e.target.value)}>
              {entries.map(item => <option key={item.id} value={item.id}>{timeLabel.format(item.startedAt)} · {item.title}</option>)}
            </select><CaretDown size={14} aria-hidden="true" />
          </div>}
        {entry.source !== 'native' ? <p className="detail-message">{entry.source === 'total'
          ? '这条任务只保存了累计时长，没有应用明细。' : '这轮专注没有保存应用明细。'}</p> :
          <>
            {detail.error && <p className="detail-message" role="status">应用明细暂时无法读取。 <button onClick={detail.retry}>重试</button></p>}
            {detail.value ? <ApplicationList key={entry.id} entry={entry} detail={detail.value} /> :
              !detail.error && <p className="detail-message" role="status">正在读取应用明细…</p>}
          </>}
      </>}
    </div>
  </section>;
}
