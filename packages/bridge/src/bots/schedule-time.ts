import { BotError, requireBot, type ScheduleSpec, type ScheduleTiming } from "./protocol.js";

const DAY_MS = 86_400_000;
const MAX_FUTURE_MS = 366 * DAY_MS;
const TIME_RE = /^(?:[01]\d|2[0-3]):[0-5]\d$/;
const WEEKDAYS: Record<string, number> = { Sun: 0, Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6 };

const formatters = new Map<string, Intl.DateTimeFormat>();

function formatterFor(timeZone: string): Intl.DateTimeFormat {
  let fmt = formatters.get(timeZone);
  if (!fmt) {
    try {
      fmt = new Intl.DateTimeFormat("en-US", {
        timeZone,
        year: "numeric",
        month: "2-digit",
        day: "2-digit",
        weekday: "short",
        hour: "2-digit",
        minute: "2-digit",
        second: "2-digit",
        hourCycle: "h23",
      });
    } catch {
      throw new BotError("invalid_schedule");
    }
    if (formatters.size > 128) formatters.clear();
    formatters.set(timeZone, fmt);
  }
  return fmt;
}

export function validateTimeZone(timeZone: string): void {
  formatterFor(timeZone);
}

export interface WallClock {
  year: number;
  month: number;
  day: number;
  weekday: number;
  hour: number;
  minute: number;
  second: number;
}

export function wallClockInZone(ms: number, timeZone: string): WallClock {
  const parts = formatterFor(timeZone).formatToParts(new Date(ms));
  let year = 0, month = 0, day = 0, weekday = 0, hour = 0, minute = 0, second = 0;
  for (const part of parts) {
    switch (part.type) {
      case "year": year = Number(part.value); break;
      case "month": month = Number(part.value); break;
      case "day": day = Number(part.value); break;
      case "weekday": weekday = WEEKDAYS[part.value] ?? 0; break;
      case "hour": hour = Number(part.value) % 24; break;
      case "minute": minute = Number(part.value); break;
      case "second": second = Number(part.value); break;
    }
  }
  return { year, month, day, weekday, hour, minute, second };
}

function tzOffsetMs(ms: number, timeZone: string): number {
  const sec = Math.floor(ms / 1000) * 1000;
  const p = wallClockInZone(sec, timeZone);
  return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - sec;
}

/**
 * Convert a local wall-clock date+time in an IANA time zone to UTC epoch ms.
 * - Normal time: exact instant.
 * - DST fall-back (ambiguous time): returns the FIRST occurrence so recurring
 *   schedules fire once rather than twice.
 * - DST spring-forward (nonexistent gap): shifts forward by the pre-gap offset
 *   so the run happens right after the gap on the same local date.
 */
export function wallToUtcMs(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  timeZone: string,
): number {
  const target = Date.UTC(year, month - 1, day, hour, minute, 0, 0);
  const g1 = target - tzOffsetMs(target, timeZone);
  const g2 = target - tzOffsetMs(g1, timeZone);
  const g3 = target - tzOffsetMs(g2 - 2 * 3_600_000, timeZone);
  const g4 = target - tzOffsetMs(g2 + 2 * 3_600_000, timeZone);
  const candidates = [...new Set([g1, g2, g3, g4])];
  const matches = candidates.filter(ms => {
    const w = wallClockInZone(ms, timeZone);
    return w.year === year && w.month === month && w.day === day && w.hour === hour && w.minute === minute;
  });
  if (matches.length > 0) return Math.min(...matches);
  const beforeOffset = tzOffsetMs(Math.min(...candidates) - 3_600_000, timeZone);
  return target - beforeOffset;
}

export function daysInMonth(year: number, month: number): number {
  return new Date(Date.UTC(year, month, 0)).getUTCDate();
}

export function parseTimeOfDay(value: string): { hour: number; minute: number } {
  requireBot(TIME_RE.test(value), "invalid_schedule");
  return { hour: Number(value.slice(0, 2)), minute: Number(value.slice(3, 5)) };
}

export function validateScheduleSpec(
  spec: ScheduleSpec,
  now: number,
  options: { allowPastOnce?: boolean } = {},
): void {
  validateTimeZone(spec.timeZone);
  const { timing } = spec;
  switch (timing.kind) {
    case "once":
      if (!options.allowPastOnce) {
        requireBot(timing.at > now && timing.at - now < MAX_FUTURE_MS, "invalid_schedule");
      }
      break;
    case "interval":
      requireBot(
        Number.isInteger(timing.everyMinutes) && timing.everyMinutes >= 5 && timing.everyMinutes <= 43_200,
        "invalid_schedule",
      );
      if (timing.startAt !== undefined) {
        requireBot(timing.startAt > 0 && timing.startAt - now < MAX_FUTURE_MS, "invalid_schedule");
      }
      break;
    case "weekly":
      requireBot(
        timing.days.length >= 1 && timing.days.length <= 7 &&
        new Set(timing.days).size === timing.days.length &&
        timing.days.every(d => Number.isInteger(d) && d >= 0 && d <= 6),
        "invalid_schedule",
      );
      requireBot(
        timing.times.length >= 1 && timing.times.length <= 12 &&
        new Set(timing.times).size === timing.times.length,
        "invalid_schedule",
      );
      for (const t of timing.times) parseTimeOfDay(t);
      break;
    case "monthly":
      requireBot(
        Number.isInteger(timing.dayOfMonth) &&
        (timing.dayOfMonth === -1 || (timing.dayOfMonth >= 1 && timing.dayOfMonth <= 31)),
        "invalid_schedule",
      );
      requireBot(
        timing.times.length >= 1 && timing.times.length <= 12 &&
        new Set(timing.times).size === timing.times.length,
        "invalid_schedule",
      );
      for (const t of timing.times) parseTimeOfDay(t);
      break;
  }
}

/**
 * Compute the next scheduled execution timestamp (epoch ms) strictly after
 * `afterMs` for recurring schedules (or `timing.at` for `once`).
 * For `interval`, `anchorMs` preserves phase across ticks when `startAt` is unset.
 */
export function computeNextAt(
  timing: ScheduleTiming,
  timeZone: string,
  afterMs: number,
  anchorMs?: number,
): number {
  validateTimeZone(timeZone);
  switch (timing.kind) {
    case "once":
      return timing.at;
    case "interval": {
      const period = timing.everyMinutes * 60_000;
      const anchor = timing.startAt ?? anchorMs;
      if (anchor !== undefined) {
        if (anchor > afterMs) return anchor;
        const steps = Math.floor((afterMs - anchor) / period) + 1;
        return anchor + steps * period;
      }
      return afterMs + period;
    }
    case "weekly": {
      const nowWall = wallClockInZone(afterMs, timeZone);
      const daySet = new Set(timing.days);
      const times = timing.times.map(parseTimeOfDay);
      for (let dayOffset = 0; dayOffset <= 8; dayOffset++) {
        const d = new Date(Date.UTC(nowWall.year, nowWall.month - 1, nowWall.day + dayOffset));
        if (!daySet.has(d.getUTCDay())) continue;
        const y = d.getUTCFullYear();
        const m = d.getUTCMonth() + 1;
        const day = d.getUTCDate();
        const candidates = times
          .map(t => wallToUtcMs(y, m, day, t.hour, t.minute, timeZone))
          .filter(ms => ms > afterMs);
        if (candidates.length > 0) return Math.min(...candidates);
      }
      throw new BotError("invalid_schedule");
    }
    case "monthly": {
      const nowWall = wallClockInZone(afterMs, timeZone);
      const times = timing.times.map(parseTimeOfDay);
      for (let monthOffset = 0; monthOffset <= 2; monthOffset++) {
        const d = new Date(Date.UTC(nowWall.year, nowWall.month - 1 + monthOffset, 1));
        const y = d.getUTCFullYear();
        const m = d.getUTCMonth() + 1;
        const maxDay = daysInMonth(y, m);
        const day = timing.dayOfMonth === -1 ? maxDay : Math.min(timing.dayOfMonth, maxDay);
        const candidates = times
          .map(t => wallToUtcMs(y, m, day, t.hour, t.minute, timeZone))
          .filter(ms => ms > afterMs);
        if (candidates.length > 0) return Math.min(...candidates);
      }
      throw new BotError("invalid_schedule");
    }
  }
}
