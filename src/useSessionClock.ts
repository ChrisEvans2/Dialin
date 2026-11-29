import { useEffect, useState, type Dispatch } from 'react';
import { isNative, nativeCommand } from './native';
import { sessionView, type Session } from './session';
import type { Action } from './store';

export function useSessionClock(session: Session | null, dispatch: Dispatch<Action>) {
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    if (!session || session.startedAt === null || session.done) return;
    const nativeDeadline = isNative() && window.__FOCUS_NATIVE_DEADLINE__ === true && !!session.id;
    let lastRequest = -Infinity;
    const update = () => {
      const time = Date.now();
      setNow(time);
      if (!nativeDeadline) {
        dispatch({ type: 'tick', now: time });
      } else if (sessionView(session, session.minutes, time).finished && (time < lastRequest || time - lastRequest >= 1000)) {
        // A sleeping WebKit can reach the deadline before receiving an earlier native pause.
        lastRequest = time;
        nativeCommand('confirmDeadline', { sessionId: session.id });
      }
    };
    const confirm = (event: Event) => {
      const detail = (event as CustomEvent<{ sessionId?: string; at?: number }>).detail;
      if (nativeDeadline && detail?.sessionId === session.id && typeof detail.at === 'number' && Number.isFinite(detail.at)) {
        dispatch({ type: 'tick', now: detail.at, sessionId: session.id });
      }
    };
    window.addEventListener('focus-native-deadline', confirm);
    document.addEventListener('visibilitychange', update);
    update();
    const timer = window.setInterval(update, 250);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener('visibilitychange', update);
      window.removeEventListener('focus-native-deadline', confirm);
    };
  }, [session, dispatch]);
  return [now, setNow] as const;
}
