import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { FocusSpan, HistoryTask, Task } from './store';
import { buildHistory, completedTaskHistory, emptyDay, localDay, shiftDay } from './history/model';
import { CompletedTaskList } from './history/CompletedTaskList';
import { useHistoryRounds } from './history/useRecordingHistory';
import { WeekSummary } from './history/WeekSummary';
import { RoundDetail } from './history/RoundDetail';
import './history/history.css';

type Props = {
  tasks: HistoryTask[]; active: Task[]; freeSpans: FocusSpan[]; refreshKey: string; live: boolean;
  onDelete: (id: string) => void;
};

export function HistoryPanel({ tasks, active, freeSpans, refreshKey, live, onDelete }: Props) {
  const [today, setToday] = useState(() => localDay(Date.now()));
  const [selected, setSelected] = useState(today);
  const [detailOpen, setDetailOpen] = useState(false);
  const [target, setTarget] = useState<{ day: number; entryID?: string; taskID?: string }>();
  const heading = useRef<HTMLHeadingElement>(null);
  const opener = useRef<HTMLButtonElement | null>(null);
  const focusAfterRender = useRef<'detail' | 'overview' | null>(null);
  const rounds = useHistoryRounds(refreshKey, live);
  const days = useMemo(() => buildHistory(tasks, active, rounds.value ?? [], freeSpans), [tasks, active, rounds.value, freeSpans]);
  const completed = useMemo(() => completedTaskHistory(days, today), [days, today]);
  const daysAgo = Math.round((today - selected) / 86_400_000);
  const end = shiftDay(today, -7 * Math.floor(daysAgo / 7));

  const task = target?.taskID ? tasks.find(t => t.id === target.taskID) : undefined;
  // A pending SQLite reply can replace a legacy total with a round on a different date.
  const linked = task ? completed.roundByTask.get(task.id) : undefined;
  const detailDay = linked ? localDay(linked.startedAt) : target?.day ?? selected;
  const detail = days.get(detailDay) ?? emptyDay;
  const entry = task ? linked : detail.entries.find(e => e.id === target?.entryID) ?? detail.entries[0];
  const completedTask = task ?? tasks.find(t => t.id === entry?.taskID);

  useEffect(() => {
    const update = () => {
      const date = localDay(Date.now());
      if (date !== today) {
        setToday(date);
        setSelected(previous => previous === today ? date : Math.min(date, previous));
      }
    };
    const midnight = window.setTimeout(update, Math.max(1, shiftDay(today, 1) - Date.now()));
    document.addEventListener('visibilitychange', update);
    return () => { window.clearTimeout(midnight); document.removeEventListener('visibilitychange', update); };
  }, [today]);
  useLayoutEffect(() => {
    if (focusAfterRender.current === 'detail') document.getElementById('round-heading')?.focus({ preventScroll: true });
    if (focusAfterRender.current === 'overview') {
      (opener.current?.isConnected ? opener.current : heading.current)?.focus({ preventScroll: true });
    }
    focusAfterRender.current = null;
  });

  function selectDay(day: number) {
    setSelected(day);
    setTarget(undefined);
    setDetailOpen(false);
  }
  function openDetail(button: HTMLButtonElement, task?: HistoryTask) {
    opener.current = button;
    focusAfterRender.current = 'detail';
    setTarget(task ? { day: localDay(task.completedAt), taskID: task.id } : { day: selected });
    setDetailOpen(true);
  }
  function closeDetail() {
    focusAfterRender.current = 'overview';
    setDetailOpen(false);
    setTarget(undefined);
  }

  return <main id="task-history" className="history-sheet" aria-labelledby="history-heading" data-detail={detailOpen} onKeyDown={e => {
    if (detailOpen && e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeDetail(); }
  }}>
    <h1 id="history-heading" ref={heading} tabIndex={-1} className="sr-only">历史任务</h1>
    <WeekSummary days={days} today={today} end={end} selected={selected} onSelect={selectDay}
      onWeek={direction => selectDay(shiftDay(selected, direction * 7))} onDetails={openDetail} />
    {rounds.error && <p className="history-read-error" role="status">本机记录暂时无法读取。 <button onClick={rounds.retry}>重试</button></p>}
    <div className="history-body">
      <CompletedTaskList history={completed} selectedID={completedTask?.id} onOpen={openDetail}
        onDelete={id => { if (target?.taskID === id) { setTarget(undefined); setDetailOpen(false); } onDelete(id); }}
        focusHeading={() => heading.current?.focus({ preventScroll: true })} />
      <RoundDetail day={detailDay} entries={detail.entries} entry={entry} task={completedTask}
        onSelect={id => setTarget({ day: detailDay, entryID: id })} onBack={detailOpen ? closeDetail : undefined}
        refreshKey={refreshKey} live={live} />
    </div>
  </main>;
}
