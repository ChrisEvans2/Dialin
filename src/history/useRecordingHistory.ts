import { useEffect, useState } from 'react';
import { isNative, nativeCommand } from '../native';
import { createID } from '../store';
import type { HistoryDetail, RoundSlice } from './model';

type Reply = { requestID: string; rounds?: RoundSlice[]; detail?: HistoryDetail; error?: string };
type Query<T> = { key: string; value?: T; error?: string };

function useHistoryQuery<T>(key: string | null, command: string, select: (reply: Reply, key: string) => T | undefined,
  refreshKey: string, live: boolean) {
  const [state, setState] = useState<Query<T>>();
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    if (!isNative() || !key) return;
    let pending: string | null = null;
    let timeout: number;
    const fail = (error: string) => setState(previous => ({
      key, value: previous?.key === key ? previous.value : undefined, error,
    }));
    const receive = (event: Event) => {
      const reply = (event as CustomEvent<Reply>).detail;
      if (!pending || reply?.requestID !== pending) return;
      pending = null;
      window.clearTimeout(timeout);
      const value = select(reply, key);
      if (value !== undefined) setState({ key, value });
      else fail(reply.error || '无法读取本机专注记录');
    };
    const read = () => {
      if (pending) return;
      pending = createID();
      timeout = window.setTimeout(() => { pending = null; fail('读取本机专注记录超时'); }, 5000);
      nativeCommand(command, { requestID: pending, ...(command === 'historyDetail' ? { roundID: key } : {}) });
    };
    window.addEventListener('focus-native-history', receive);
    read();
    const timer = live ? window.setInterval(() => { if (!document.hidden) read(); }, 10000) : undefined;
    return () => {
      window.removeEventListener('focus-native-history', receive);
      window.clearTimeout(timeout);
      window.clearInterval(timer);
    };
  }, [key, command, refreshKey, live, attempt, select]);
  const result = state?.key === key ? state : undefined;
  return { value: result?.value, error: result?.error, retry: () => setAttempt(n => n + 1) };
}

const readRounds = (reply: Reply) => Array.isArray(reply.rounds) ? reply.rounds : undefined;
const readDetail = (reply: Reply, id: string) => reply.detail?.roundID === id ? reply.detail : undefined;
export function useHistoryRounds(refreshKey: string, live: boolean) {
  return useHistoryQuery('rounds', 'historyRounds', readRounds, refreshKey, live);
}
export function useRoundDetail(id: string | null, refreshKey: string, live: boolean) {
  return useHistoryQuery(id, 'historyDetail', readDetail, refreshKey, live);
}
