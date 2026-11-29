import { useEffect, useMemo, useRef, useState } from 'react';
import { ArrowUp } from '@phosphor-icons/react';
import { motion, useReducedMotion } from 'motion/react';
import type { FocusSpan, HistoryTask, Task } from './store';
import { buildHistory, completedTaskHistory, emptyDay, localDay, shiftDay, type HistoryEntry } from './history/model';
import { CompletedTaskList } from './history/CompletedTaskList';
import { useHistoryRounds } from './history/useRecordingHistory';
import { WeekSummary } from './history/WeekSummary';
import { RoundDetail } from './history/RoundDetail';
import './history/history.css';

type Props = {
  tasks: HistoryTask[]; active: Task[]; freeSpans: FocusSpan[]; refreshKey: string; live: boolean;
  onClose: () => void; onDelete: (id: string) => void;
};

export function HistoryPanel({ tasks, active, freeSpans, refreshKey, live, onClose, onDelete }: Props) {
  const [today, setToday] = useState(() => localDay(Date.now()));
  const [selected, setSelected] = useState(today);
  const [detailOpen, setDetailOpen] = useState(false);
  const [detailMounted, setDetailMounted] = useState(false);
  const [target, setTarget] = useState<{ day: number; entryID?: string; taskID?: string | null }>({ day: today });
  const heading = useRef<HTMLHeadingElement>(null);
  const opener = useRef<HTMLButtonElement | null>(null);
  const reduced = useReducedMotion();
  const rounds = useHistoryRounds(refreshKey, live);
  const days = useMemo(() => buildHistory(tasks, active, rounds.value ?? [], freeSpans), [tasks, active, rounds.value, freeSpans]);
  const completed = useMemo(() => completedTaskHistory(days, today), [days, today]);
  const daysAgo = Math.round((today - selected) / 86_400_000);
  const end = shiftDay(today, -7 * Math.floor(daysAgo / 7));
  // A pending SQLite reply may replace a legacy total with a round on a different date.
  const linked = target.taskID ? completed.roundByTask.get(target.taskID) : undefined;
  const detailDay = linked ? localDay(linked.startedAt) : target.day;
  const detail = days.get(detailDay) ?? emptyDay;
  const entry = target.taskID ? linked : detail.entries.find(e => e.id === target.entryID) ?? detail.entries[0];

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

  function moveWeek(direction: number) {
    setSelected(shiftDay(selected, direction * 7));
  }
  function openDetail(button: HTMLButtonElement, round?: HistoryEntry) {
    opener.current = button;
    setTarget(round ? { day: localDay(round.startedAt), entryID: round.id, taskID: round.taskID } : { day: selected });
    setDetailMounted(true);
    setDetailOpen(true);
  }

  return <div className="history-pages" data-detail={detailOpen} onKeyDown={e => {
    if (detailOpen && e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); setDetailOpen(false); }
  }}>
    <motion.div className="history-track" initial={false} animate={{ x: detailOpen ? '-100%' : '0%' }}
      transition={{ type: 'tween', duration: reduced ? 0 : 0.32, ease: [0.65, 0, 0.35, 1] }}
      onAnimationComplete={() => {
        if (detailOpen) document.getElementById('round-heading')?.focus({ preventScroll: true });
        else if (detailMounted) {
          setDetailMounted(false);
          (opener.current?.isConnected ? opener.current : heading.current)?.focus({ preventScroll: true });
        }
      }}>
      <section id="task-history" className="history-sheet history-overview" aria-labelledby="history-heading" aria-hidden={detailOpen} inert={detailOpen}>
        <div className="history-heading"><div><h1 id="history-heading" ref={heading} tabIndex={-1}>历史任务</h1>
          <p>{tasks.length} 件已完成</p></div>
          <button type="button" className="icon-button history-return" aria-label="关闭历史任务" title="向上返回主页面" onClick={onClose}><ArrowUp size={22} /></button>
        </div>
        <WeekSummary days={days} today={today} end={end} selected={selected} onSelect={setSelected} onWeek={moveWeek} onDetails={openDetail} />
        {rounds.error && <p className="history-read-error" role="status">本机记录暂时无法读取。 <button onClick={rounds.retry}>重试</button></p>}
        <CompletedTaskList history={completed} onOpen={openDetail} onDelete={onDelete}
          focusHeading={() => heading.current?.focus({ preventScroll: true })} />
      </section>
      {detailMounted && <div className="round-page" aria-hidden={!detailOpen} inert={!detailOpen}>
        <RoundDetail day={detailDay} entries={detail.entries} entry={entry} onSelect={id => setTarget({ day: detailDay, entryID: id })}
          onBack={() => setDetailOpen(false)} onHome={onClose}
          refreshKey={refreshKey} live={live} />
      </div>}
    </motion.div>
  </div>;
}
