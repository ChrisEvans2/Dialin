import { CaretLeft, CaretRight } from '@phosphor-icons/react';
import { dateLabel, emptyDay, focusDuration, shiftDay, type HistoryDay } from './model';

const weekdays = ['日', '一', '二', '三', '四', '五', '六'];

function Duration({ seconds }: { seconds: number }) {
  const minutes = Math.floor(seconds / 60);
  if (seconds > 0 && minutes === 0) return <><b>{Math.floor(seconds)}</b><small>秒</small></>;
  return <>{minutes >= 60 && <><b>{Math.floor(minutes / 60)}</b><small>小时</small></>}
    {(minutes < 60 || minutes % 60 !== 0) && <><b>{minutes % 60}</b><small>分</small></>}</>;
}

export function WeekSummary({ days, today, end, selected, onSelect, onWeek, onDetails }: {
  days: Map<number, HistoryDay>; today: number; end: number; selected: number;
  onSelect: (day: number) => void; onWeek: (direction: number) => void;
  onDetails: (button: HTMLButtonElement) => void;
}) {
  const dates = Array.from({ length: 7 }, (_, i) => shiftDay(end, i - 6));
  const maximum = Math.max(1, ...dates.map(d => days.get(d)?.seconds ?? 0));
  const day = days.get(selected) ?? emptyDay;
  const delta = Math.trunc(day.seconds) - Math.trunc(days.get(shiftDay(selected, -1))?.seconds ?? 0);
  const count = day.entries.filter(e => e.source !== 'total').length;
  const older = Array.from(days.keys()).some(d => d < dates[0]);
  const current = end === today;
  const title = selected === today ? '今日专注' : selected === shiftDay(today, -1) ? '昨日专注' : '当日专注';
  const comparison = selected === today ? '昨天' : '前一天';
  return <div className="history-summary">
    <div className="day-overview">
      <p>{title}</p>
      <button type="button" className="history-total" aria-label="查看当天专注详情" title="查看当天专注详情"
        onClick={e => onDetails(e.currentTarget)}><Duration seconds={day.seconds} /><CaretRight size={17} aria-hidden="true" /></button>
      <div className="day-comparison">{!count && day.seconds > 0 ? '任务累计' : count + ' 次专注'} · {delta === 0
        ? '与' + comparison + '持平' : '比' + comparison + (delta > 0 ? '多 ' : '少 ') + focusDuration(Math.abs(delta))}</div>
    </div>
    <div className="week-chart" role="group" aria-label="七天专注时长">
      {(older || !current) && <button type="button" className="chart-step previous" aria-label="上七天"
        disabled={!older} onClick={() => onWeek(-1)}><CaretLeft size={16} /></button>}
      {dates.map(date => {
        const value = days.get(date)?.seconds ?? 0;
        const label = dateLabel.format(date) + '，专注 ' + focusDuration(value);
        return <button type="button" className="chart-day" key={date} onClick={() => onSelect(date)}
          aria-pressed={date === selected} aria-label={label}>
          <span className="bar-space"><span className={'day-bar' + (value ? '' : ' is-zero')}
            style={value ? { height: Math.max(5, value / maximum * 100) + '%' } : undefined} /></span>
          <span className="weekday">{date === today ? '今' : weekdays[new Date(date).getDay()]}</span>
        </button>;
      })}
      {!current && <button type="button" className="chart-step next" aria-label="下七天"
        onClick={() => onWeek(1)}><CaretRight size={16} /></button>}
    </div>
  </div>;
}
