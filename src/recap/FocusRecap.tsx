import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { clockText } from '../session';
import { focusDuration } from '../history/model';
import { nativeCommand } from '../native';
import { createID } from '../store';
import './recap.css';

type Feedback = 'focused' | 'distracted';
type SegmentState = Feedback | 'away' | 'unknown';
type Segment = {
  id: string; startSecond: number; endSecond: number; state: SegmentState;
  budgetSeconds: number; label?: Feedback; suggested: boolean; canLabel: boolean; appName?: string;
};
type Recap = { roundID: string; seconds: number; segments: Segment[] };
type Reply = { requestID: string; recap?: Recap; segmentID?: string; value?: Feedback; error?: string };

const states: Record<SegmentState, string> = { focused: '专注', distracted: '分神', away: '离开', unknown: '未知' };
const categories = Object.keys(states) as SegmentState[];

function request(command: string, fields: Record<string, unknown>, signal: AbortSignal): Promise<Reply> {
  return new Promise((resolve, reject) => {
    const requestID = createID();
    function finish() {
      window.clearTimeout(timer);
      window.removeEventListener('focus-native-recap', receive);
      signal.removeEventListener('abort', abort);
    }
    function abort() {
      finish();
      reject(new DOMException('Request cancelled', 'AbortError'));
    }
    function receive(event: Event) {
      const result = (event as CustomEvent<Reply>).detail;
      if (result?.requestID !== requestID) return;
      finish();
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    }
    const timer = window.setTimeout(() => { finish(); reject(new Error('本机记录响应超时，请重试')); }, 5000);
    window.addEventListener('focus-native-recap', receive);
    signal.addEventListener('abort', abort, { once: true });
    nativeCommand(command, { ...fields, requestID });
  });
}

function FollowUp({ roundID }: { roundID: string }) {
  const [recap, setRecap] = useState<Recap>();
  const [error, setError] = useState('');
  const [saveError, setSaveError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [saving, setSaving] = useState<string>();
  const [all, setAll] = useState(false);
  const [limit, setLimit] = useState(12);
  const pending = useRef<AbortController>(null);

  useEffect(() => {
    const controller = new AbortController();
    request('recapRead', { roundID }, controller.signal).then(reply => {
      if (reply.recap?.roundID !== roundID) throw new Error('无法读取这轮专注记录');
      if (!controller.signal.aborted) setRecap(reply.recap);
    }).catch(error => { if (!controller.signal.aborted) setError(error.message); });
    return () => {
      controller.abort();
      pending.current?.abort();
    };
  }, [roundID, attempt]);

  async function save(segmentID: string, value: Feedback) {
    if (pending.current) return;
    const controller = new AbortController();
    pending.current = controller;
    setSaving(segmentID);
    setSaveError('');
    try {
      const reply = await request('recapLabel', { roundID, segmentID, value }, controller.signal);
      const saved = reply.value;
      if (reply.segmentID !== segmentID || (saved !== 'focused' && saved !== 'distracted')) throw new Error('反馈未确认，请重试');
      if (!controller.signal.aborted) setRecap(previous => previous && ({
        ...previous,
        segments: previous.segments.map(segment => segment.id === segmentID ? { ...segment, state: saved, label: saved } : segment),
      }));
    } catch (error) {
      if (!controller.signal.aborted) setSaveError(error instanceof Error ? error.message : '反馈保存失败，请重试');
    } finally {
      pending.current = null;
      if (!controller.signal.aborted) setSaving(undefined);
    }
  }

  const summary = useMemo(() => {
    const durations = { focused: 0, distracted: 0, away: 0, unknown: 0 };
    const spans: { state: SegmentState; start: number; end: number }[] = [];
    let budget = 0;
    for (const segment of recap?.segments ?? []) {
      const state = segment.state;
      durations[state] += segment.endSecond - segment.startSecond;
      budget += segment.budgetSeconds;
      const previous = spans.at(-1);
      if (previous?.state === state && previous.end === segment.startSecond) previous.end = segment.endSecond;
      else spans.push({ state, start: segment.startSecond, end: segment.endSecond });
    }
    return { durations, spans, budget };
  }, [recap]);

  if (error) return <div className="recap-empty"><p role="alert">{error}</p>
    <button type="button" onClick={() => { setError(''); setAttempt(n => n + 1); }}>重试</button></div>;
  if (!recap) return <p className="recap-empty" role="status">正在读取专注记录…</p>;
  if (!recap.seconds) return <p className="recap-empty">这轮暂无复盘记录</p>;
  const segments = all ? recap.segments : recap.segments.filter(segment => segment.suggested || segment.label);

  return <>
    <section aria-label="本轮时间线" className="recap-summary">
      <div className="recap-track" aria-hidden="true">
        {summary.spans.map(span => <i key={span.start} data-state={span.state} style={{ flexGrow: span.end - span.start }} />)}
      </div>
      <dl className="recap-legend">
        {categories.map(state => <div key={state} data-state={state}>
          <dt>{states[state]}</dt><dd>{focusDuration(summary.durations[state])}</dd>
        </div>)}
      </dl>
      <p className="recap-totals">实际时长 {focusDuration(recap.seconds)} <span>加权预算 {summary.budget} 秒</span></p>
    </section>
    <section className="recap-clips" aria-labelledby="recap-clips-heading">
      <header><h3 id="recap-clips-heading">片段反馈</h3>
        {recap.segments.length > 0 && <button type="button" aria-expanded={all}
          onClick={() => { setAll(!all); setLimit(12); }}>{all ? '仅看建议片段' : '查看全部片段'}</button>}
      </header>
      {segments.length === 0 ? <p>本轮暂无建议确认的片段</p> :
        <ol className="recap-segments">
          {segments.slice(0, limit).map(segment => <li key={segment.id}>
            <div>
              <strong>{segment.appName ?? states[segment.state]}</strong>
              <span>{clockText(segment.startSecond)}–{clockText(segment.endSecond)} · 实际 {focusDuration(segment.endSecond - segment.startSecond)}
                {segment.budgetSeconds > 0 && <> · 加权 {segment.budgetSeconds} 秒</>}</span>
            </div>
            {segment.label ? <span className="recap-label" role="status">已标为{states[segment.label]}</span> :
              segment.canLabel && <div className="recap-actions" role="group"
                aria-label={clockText(segment.startSecond) + ' 片段反馈'} aria-busy={saving === segment.id}>
                <button type="button" disabled={!!saving} onClick={() => void save(segment.id, 'focused')}>标为专注</button>
                <button type="button" disabled={!!saving} onClick={() => void save(segment.id, 'distracted')}>标为分神</button>
              </div>}
          </li>)}
        </ol>}
      {saveError && <p role="alert">{saveError}</p>}
      {segments.length > limit && <button type="button" onClick={() => setLimit(n => n + 12)}>查看更多片段</button>}
    </section>
  </>;
}

export function FocusRecapButton({ roundID }: { roundID: string }) {
  const [open, setOpen] = useState(false);
  const dialog = useRef<HTMLDialogElement>(null);
  const skip = useRef<HTMLButtonElement>(null);
  useLayoutEffect(() => {
    const element = dialog.current;
    if (!open || !element) return;
    element.showModal();
    skip.current?.focus({ preventScroll: true });
    return () => { if (element.open) element.close(); };
  }, [open]);
  return <>
    <button type="button" className="recap-trigger" onClick={() => setOpen(true)}>查看专注复盘</button>
    {open && <dialog ref={dialog} className="recap-dialog" aria-labelledby="recap-heading"
      onClose={event => { if (!event.currentTarget.open) setOpen(false); }}>
      <div className="recap-sheet">
        <header className="recap-heading"><h2 id="recap-heading">专注复盘</h2>
          <button ref={skip} type="button" onClick={() => dialog.current?.close()}>跳过复盘</button></header>
        <FollowUp roundID={roundID} />
      </div>
    </dialog>}
  </>;
}
