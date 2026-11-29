import { useRef } from 'react';
import { Check, Trash } from '@phosphor-icons/react';
import { focusDuration, timeLabel, type completedTaskHistory, type HistoryEntry } from './model';

const completionDate = new Intl.DateTimeFormat('zh-CN', { year: 'numeric', month: 'numeric', day: 'numeric' });

export function CompletedTaskList({ history, onOpen, onDelete, focusHeading }: {
  history: ReturnType<typeof completedTaskHistory>;
  onOpen: (button: HTMLButtonElement, entry: HistoryEntry) => void;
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
      <ul>{group.tasks.map(task => {
        const entry = history.roundByTask.get(task.id);
        const duration = '专注 ' + focusDuration(task.focusSeconds);
        return <li className="history-task" key={task.id}>
          <Check size={17} className="history-check" aria-hidden="true" />
          <div className="history-task-content">
            <s className="history-title">{task.title}</s>
            <div className="history-details">
              <time dateTime={new Date(task.completedAt).toISOString()}>
                {group.showDate && completionDate.format(task.completedAt) + ' '}{timeLabel.format(task.completedAt)} 完成
              </time>
              {entry ? <button type="button" className="task-focus-time" title="查看关联的专注记录"
                onClick={e => onOpen(e.currentTarget, entry)}>{duration}</button> : <span>{duration}</span>}
              <span>分神 {task.distractions} 次</span>
            </div>
          </div>
          <button type="button" className="icon-button history-delete" aria-label={'删除历史任务：' + task.title}
            title="删除这条历史记录" onClick={e => remove(e.currentTarget, task.id)}><Trash size={17} /></button>
        </li>;
      })}</ul>
    </section>)}
  </div>;
}
