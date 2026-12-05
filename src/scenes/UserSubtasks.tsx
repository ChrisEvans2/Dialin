import { useState } from 'react';
import { CaretRight, Plus, X } from '@phosphor-icons/react';
import type { UserSubtask } from '../store';

export function UserSubtasks({ items, add, toggle, remove }: {
  items: UserSubtask[]; add: (name: string) => void; toggle: (id: string) => void; remove: (id: string) => void;
}) {
  const [draft, setDraft] = useState('');
  return <details className="user-subtasks">
    <summary><CaretRight size={12} weight="bold" className="subtasks-chevron" aria-hidden="true" /><span>子任务</span>{items.length > 0 && <small className="subtasks-count">{items.filter(s => s.done).length}/{items.length}</small>}</summary>
    <div className="subtasks-body">
      {items.length > 0 && <div className="subtask-list">{items.map(s => <div key={s.id} className="subtask-row">
        <label className="subtask-item">
          <input type="checkbox" checked={s.done} onChange={() => toggle(s.id)} />
          <span>{s.title}</span>
        </label>
        <button type="button" className="icon-button subtask-remove" aria-label={`删除子任务：${s.title}`} onClick={() => remove(s.id)}><X size={13} /></button>
      </div>)}</div>}
      <form className="subtask-form" onSubmit={e => { e.preventDefault(); if (draft.trim()) { add(draft.trim()); setDraft(''); } }}>
        <Plus size={13} className="subtask-add-icon" aria-hidden="true" />
        <input aria-label="添加子任务" placeholder="添加子任务" maxLength={160} value={draft}
          onChange={e => setDraft(e.target.value)}
          onKeyDown={e => { if (e.nativeEvent.isComposing && e.key === 'Enter') e.preventDefault(); }} />
      </form>
    </div>
  </details>;
}
