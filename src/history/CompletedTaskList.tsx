import { useRef } from 'react';
import { Trash } from '@phosphor-icons/react';
import type { HistoryTask } from '../store';
import { dateLabel, focusDuration, timeLabel, type completedTaskHistory } from './model';

export function CompletedTaskList({ history, selectedID, onOpen, onDelete, focusHeading }: {
  history: ReturnType<typeof completedTaskHistory>; selectedID?: string;
  onOpen: (button: HTMLButtonElement, task: HistoryTask) => void;
  onDelete: (id: string) => void; focusHeading: () => void;
}) {
  const list = useRef<HTMLDivElement>(null);

  function remove(button: HTMLButtonElement, id: string) {
    const buttons = Array.from(list.current?.querySelectorAll<HTMLButtonElement>('.history-delete') ?? []);
    const index = buttons.indexOf(button);
    const next = buttons[index + 1] ?? buttons[index - 1];
    onDelete(id);
    requestAnimationFrame(() => {
      if (next?.isConnected) next.focus({ preventScroll: true });
      else focusHeading();
    });
  }

  return <div ref={list} className="history-scroll" role="region" aria-label="全部已完成任务" tabIndex={0}>
    {history.groups.length === 0 && <p className="day-empty">还没有已完成的任务</p>}
    {history.groups.map(group => <section className="history-day" key={group.label} aria-label={group.label}>
      <h2>{group.label}</h2>
      <ul>{group.tasks.map(task => <li className="history-task" key={task.id} data-selected={selectedID === task.id}>
        <button type="button" className="history-task-button" aria-pressed={selectedID === task.id}
          title={group.showDate ? dateLabel.format(task.completedAt) + ' ' + timeLabel.format(task.completedAt) + ' 完成' : undefined}
          onClick={e => onOpen(e.currentTarget, task)}>
          <span className="history-title">{task.title}</span>
          <span className="task-focus-time"><span className="sr-only">专注 </span>{focusDuration(task.focusSeconds)}</span>
        </button>
        <button type="button" className="icon-button history-delete" aria-label={'删除历史任务：' + task.title}
          title="删除这条历史记录" onClick={e => remove(e.currentTarget, task.id)}><Trash size={16} /></button>
      </li>)}</ul>
    </section>)}
  </div>;
}
