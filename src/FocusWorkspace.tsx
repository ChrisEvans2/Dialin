import { useEffect, useRef, useState, type Dispatch, type FormEvent, type ReactNode } from 'react';
import { ArrowElbowDownLeft, CaretDown, Check, Minus, Plus, X } from '@phosphor-icons/react';
import { motion } from 'motion/react';
import { Dial } from './Dial';
import type { sessionView } from './session';
import { TaskScene } from './scenes/TaskScene';
import { UserSubtasks } from './scenes/UserSubtasks';
import type { useTaskScenes } from './scenes/useTaskScenes';
import { createID, type Action, type Task } from './store';
import petSprite from '../macos/Sources/FocusOn/Resources/phase-peek.png';

function TaskQueue({ tasks, locked, onSelect, onRemove }: {
  tasks: Task[]; locked: boolean; onSelect: (id: string) => void; onRemove: (id: string) => void;
}) {
  const [open, setOpen] = useState(false);
  const list = useRef<HTMLDivElement>(null);
  const disclosure = useRef<HTMLButtonElement>(null);
  const [moreBelow, setMoreBelow] = useState(false);
  function updateShadow() {
    const el = list.current;
    setMoreBelow(!!el && el.scrollHeight - el.scrollTop - el.clientHeight > 1);
  }
  useEffect(() => {
    if (!open || !list.current) return;
    const observer = new ResizeObserver(updateShadow);
    observer.observe(list.current);
    return () => observer.disconnect();
  }, [open]);
  useEffect(updateShadow, [tasks.length]);
  const next = tasks[0];
  function select(id: string) {
    onSelect(id);
    setOpen(false);
  }
  return <div className="task-queue">
    <div className="queue-summary">
      {open ? <span className="queue-count">接下来 · {tasks.length}</span> :
        <button className="next-task" type="button" disabled={locked} title={next.title} onClick={() => select(next.id)}>
          <span>接下来</span><strong>{next.title}</strong>
        </button>}
      <button ref={disclosure} className="queue-disclosure" type="button"
        aria-label={open ? '收起待办队列' : `展开待办队列，共 ${tasks.length} 项`}
        aria-expanded={open} aria-controls="queued-tasks" onClick={() => setOpen(!open)}>
        {open ? '收起' : tasks.length > 1 ? '+' + (tasks.length - 1) : '展开'}
        <CaretDown size={9} weight="fill" aria-hidden="true" />
      </button>
    </div>
    <div className={`queue${moreBelow ? ' has-more' : ''}`} id="queued-tasks" hidden={!open}>
      <div ref={list} className="queue-list" onScroll={updateShadow} role="region" aria-label="接下来要做的任务" tabIndex={0}>
        {tasks.map(task => <div className="queue-item" key={task.id}>
          <button className="queue-select" type="button" disabled={locked} title={task.title} onClick={() => select(task.id)}>
            <span className="queue-dot" /><span className="queue-title">{task.title}</span>
          </button>
          <button className="icon-button" type="button" aria-label={`删除任务：${task.title}`}
            onClick={() => {
              if (tasks.length > 1) disclosure.current?.focus({ preventScroll: true });
              onRemove(task.id);
            }}><X size={15} /></button>
        </div>)}
      </div>
    </div>
  </div>;
}

function TaskFields({ task, scene, scenePending, dispatch }: {
  task: Task; scene: ReturnType<typeof useTaskScenes>; scenePending: boolean; dispatch: Dispatch<Action>;
}) {
  const [open, setOpen] = useState<'steps' | 'scene' | null>(null);
  const items = task.subtasks ?? [];
  const scenes = scene.profile.scenarios.map(s => s.name);
  const sceneNames = scenes.join('、');
  return <>
    <div className="task-meta">
      <button type="button" className="meta-trigger" aria-expanded={open === 'steps'} aria-controls="task-steps"
        onClick={() => setOpen(open === 'steps' ? null : 'steps')}>
        子任务{items.length > 0 && <span className="meta-count">{items.filter(s => s.done).length}/{items.length}</span>}
      </button>
      <span className="meta-dot" aria-hidden="true" />
      <button type="button" className="meta-trigger scene-trigger" aria-expanded={open === 'scene'} aria-controls="task-scene"
        aria-label={sceneNames ? '场景 · ' + sceneNames : '场景'} title={sceneNames || undefined}
        onClick={() => setOpen(open === 'scene' ? null : 'scene')}>
        <span className="scene-summary">{scenes[0] ?? '场景'}</span>
        {scenes.length > 1 && <span className="meta-count">+{scenes.length - 1}</span>}
      </button>
    </div>
    <div id="task-steps" hidden={open !== 'steps'}>
      <UserSubtasks items={items}
        add={title => dispatch({ type: 'add-subtask', id: task.id, subtask: { id: createID(), title, done: false } })}
        toggle={subtaskId => dispatch({ type: 'toggle-subtask', id: task.id, subtaskId })}
        remove={subtaskId => dispatch({ type: 'remove-subtask', id: task.id, subtaskId })} />
    </div>
    <div id="task-scene" hidden={open !== 'scene'}>
      <TaskScene disabled={scenePending} {...scene} />
    </div>
  </>;
}

type Props = {
  tasks: Task[]; minutes: number; view: ReturnType<typeof sessionView>;
  locked: boolean; running: boolean; resting: boolean; taskOptionsOpen: boolean;
  draft: string; onDraftChange: (draft: string) => void; onSubmit: () => void;
  onToggle: () => void; onReset: () => void; onComplete: (id: string) => void;
  scene: ReturnType<typeof useTaskScenes>; scenePending: boolean; dispatch: Dispatch<Action>;
  recap?: ReactNode;
};

export function FocusWorkspace({
  tasks, minutes, view, locked, running, resting, taskOptionsOpen, draft, onDraftChange, onSubmit,
  onToggle, onReset, onComplete, scene, scenePending, dispatch, recap,
}: Props) {
  const current = tasks[0];
  const title = useRef<HTMLHeadingElement>(null);
  const taskInput = useRef<HTMLInputElement>(null);
  const primary = useRef<HTMLButtonElement>(null);
  const nextStep = current?.subtasks?.find(step => !step.done);
  const stage = resting ? 'break' : locked ? 'focus' : current ? 'ready' : 'empty';
  const editVisible = !locked || taskOptionsOpen;
  const duration = (value: number) => dispatch({ type: 'duration', minutes: value });
  const submit = (event: FormEvent) => { event.preventDefault(); onSubmit(); };

  return <main className="main" data-stage={stage} aria-label="专注工作区">
    <div className="workspace">
      <section className="task-section" aria-label={current ? '任务列表' : undefined}>
        {resting && <h1 className="break-caption">歇 {view.phase.seconds / 60} 分钟，待会继续</h1>}
        {resting && current && !taskOptionsOpen && <p className="break-task" title={current.title}>{current.title}</p>}
        {current && (!resting || taskOptionsOpen) && <div className="current-task">
          {resting ? <strong className="task-title">{current.title}</strong> :
            <h1 ref={title} className="task-title" tabIndex={-1} title={current.title}>{current.title}</h1>}
          <button className="complete-task" aria-label={`完成任务：${current.title}`} title="完成当前任务"
            onClick={() => onComplete(current.id)}><Check size={15} weight="bold" /></button>
        </div>}
        {locked && !resting && !current && <h1 className="free-focus">自由专注</h1>}
        {locked && !resting && !taskOptionsOpen && nextStep && <label className="next-step">
          <input type="checkbox" checked={false} onChange={() => {
            if (!current.subtasks?.some(step => !step.done && step.id !== nextStep.id)) primary.current?.focus({ preventScroll: true });
            dispatch({ type: 'toggle-subtask', id: current.id, subtaskId: nextStep.id });
          }} />
          <span>{nextStep.title}</span>
        </label>}
        <div className="task-options" id="task-options" hidden={!editVisible}>
          {current && <TaskFields key={current.id} task={current} scene={scene} scenePending={scenePending} dispatch={dispatch} />}
          <div className="task-followup">
            {tasks.length > 1 && <TaskQueue key={current.id} tasks={tasks.slice(1)} locked={locked}
              onSelect={id => { title.current?.focus({ preventScroll: true }); dispatch({ type: 'select', id }); }}
              onRemove={id => {
                if (tasks.length === 2) taskInput.current?.focus({ preventScroll: true });
                dispatch({ type: 'remove', id });
              }} />}
            <div className="composer-section">
              <form className="task-form" onSubmit={submit}>
                <label htmlFor="task-input" className="sr-only">{current ? '添加下一个任务' : '当前要专注的任务'}</label>
                <input ref={taskInput} id="task-input" value={draft} onChange={e => onDraftChange(e.target.value)}
                  onKeyDown={e => { if (e.nativeEvent.isComposing && e.key === 'Enter') e.preventDefault(); }}
                  maxLength={160} autoComplete="off" placeholder={current ? '记下下一件事…' : '接下来要做什么…'} />
                <button type="submit" className="submit-task" aria-label="添加任务" disabled={!draft.trim()}><ArrowElbowDownLeft size={17} /></button>
              </form>
            </div>
          </div>
        </div>
      </section>
      <motion.div layout className="timer-section" role="region" aria-label="专注计时器">
        <Dial minutes={minutes} onChange={duration} locked={locked} remaining={view.remaining}
          phaseSeconds={view.phase.seconds} phase={view.phase.kind} nextPhase={view.plan[view.index + 1]?.kind} />
      </motion.div>
      <div className="session-controls">
        {!locked && <button className="adjust-button" aria-label="减少 5 分钟" disabled={minutes <= 0}
          onClick={() => duration(minutes - 5)}><Minus size={17} /></button>}
        <button ref={primary} className={`start-button${resting ? ' rest-button' : locked ? ' focus-button' : ''}`}
          disabled={!locked && minutes < 1} onClick={onToggle}>
          {resting ? '跳过休息' : running ? '暂停任务' : locked ? '继续任务' : '开始任务'}
        </button>
        {!locked && <button className="adjust-button" aria-label="增加 5 分钟" disabled={minutes >= 120}
          onClick={() => duration(minutes + 5)}><Plus size={17} /></button>}
        {locked && !running && !resting && <button className="reset-button"
          onClick={() => { primary.current?.focus({ preventScroll: true }); onReset(); }}>重置计时</button>}
      </div>
      {recap && <div className="recap-slot">{recap}</div>}
    </div>
    {resting && <div className="break-pet" aria-hidden="true" style={{ backgroundImage: `url("${petSprite}")` }} />}
  </main>;
}
