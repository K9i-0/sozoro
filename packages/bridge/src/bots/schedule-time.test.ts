import { describe, expect, it } from "vitest";
import type { ScheduleSpec } from "./protocol.js";
import { computeNextAt, daysInMonth, validateScheduleSpec, wallClockInZone, wallToUtcMs } from "./schedule-time.js";

const baseRun = { kind: "prompt", prompt: "Check status" } as const;

describe("schedule-time", () => {
  it("validates time zones, once bounds, interval bounds, and unique days/times", () => {
    const now = Date.UTC(2026, 5, 1, 12, 0);
    const make = (timing: ScheduleSpec["timing"], timeZone = "Asia/Tokyo"): ScheduleSpec => ({
      name: "Test", timeZone, timing, run: baseRun,
    });

    validateScheduleSpec(make({ kind: "once", at: now + 60_000 }), now);
    expect(() => validateScheduleSpec(make({ kind: "once", at: now }), now)).toThrow("invalid_schedule");
    expect(() => validateScheduleSpec(make({ kind: "once", at: now + 366 * 86_400_000 }), now)).toThrow("invalid_schedule");
    expect(() => validateScheduleSpec(make({ kind: "once", at: now + 60_000 }, "Not/A_Zone"), now)).toThrow("invalid_schedule");

    validateScheduleSpec(make({ kind: "interval", everyMinutes: 5 }), now);
    validateScheduleSpec(make({ kind: "interval", everyMinutes: 43_200, startAt: now + 60_000 }), now);
    expect(() => validateScheduleSpec(make({ kind: "interval", everyMinutes: 4 }), now)).toThrow("invalid_schedule");

    validateScheduleSpec(make({ kind: "weekly", days: [1, 3, 5], times: ["09:00", "18:30"] }), now);
    expect(() => validateScheduleSpec(make({ kind: "weekly", days: [1, 1], times: ["09:00"] }), now)).toThrow("invalid_schedule");
    expect(() => validateScheduleSpec(make({ kind: "weekly", days: [1], times: ["09:00", "09:00"] }), now)).toThrow("invalid_schedule");
    expect(() => validateScheduleSpec(make({ kind: "weekly", days: [1], times: ["24:00"] }), now)).toThrow("invalid_schedule");

    validateScheduleSpec(make({ kind: "monthly", dayOfMonth: -1, times: ["09:00"] }), now);
    validateScheduleSpec(make({ kind: "monthly", dayOfMonth: 31, times: ["23:59"] }), now);
    expect(() => validateScheduleSpec(make({ kind: "monthly", dayOfMonth: 0, times: ["09:00"] }), now)).toThrow("invalid_schedule");
  });

  it("computes interval nextAt with and without startAt and preserves phase via anchorMs", () => {
    const start = Date.UTC(2026, 0, 1, 0, 0);
    const period = 30 * 60_000;
    expect(computeNextAt({ kind: "interval", everyMinutes: 30, startAt: start + period }, "UTC", start))
      .toBe(start + period);
    expect(computeNextAt({ kind: "interval", everyMinutes: 30, startAt: start }, "UTC", start + 2.5 * period))
      .toBe(start + 3 * period);
    expect(computeNextAt({ kind: "interval", everyMinutes: 30 }, "UTC", start + 10_000, start))
      .toBe(start + period);
    expect(computeNextAt({ kind: "interval", everyMinutes: 30 }, "UTC", start))
      .toBe(start + period);
  });

  it("computes weekly schedules across multiple days, multiple times, and timezone date boundaries", () => {
    // 2026-06-01 is Monday. In Asia/Tokyo (+09:00), 2026-06-01 09:00 JST = 2026-06-01 00:00 UTC.
    const timing = { kind: "weekly" as const, days: [1, 3, 5], times: ["18:00", "09:00"] };
    const beforeMorning = Date.UTC(2026, 4, 31, 23, 30); // Mon 08:30 JST
    const first = computeNextAt(timing, "Asia/Tokyo", beforeMorning);
    expect(wallClockInZone(first, "Asia/Tokyo")).toMatchObject({ year: 2026, month: 6, day: 1, weekday: 1, hour: 9, minute: 0 });

    const second = computeNextAt(timing, "Asia/Tokyo", first);
    expect(wallClockInZone(second, "Asia/Tokyo")).toMatchObject({ year: 2026, month: 6, day: 1, weekday: 1, hour: 18, minute: 0 });

    const third = computeNextAt(timing, "Asia/Tokyo", second);
    expect(wallClockInZone(third, "Asia/Tokyo")).toMatchObject({ year: 2026, month: 6, day: 3, weekday: 3, hour: 9, minute: 0 });

    // Wrap from Friday 18:00 JST to next Monday 09:00 JST
    const fridayEvening = wallToUtcMs(2026, 6, 5, 18, 0, "Asia/Tokyo");
    const wrapped = computeNextAt(timing, "Asia/Tokyo", fridayEvening);
    expect(wallClockInZone(wrapped, "Asia/Tokyo")).toMatchObject({ year: 2026, month: 6, day: 8, weekday: 1, hour: 9, minute: 0 });
  });

  it("handles monthly last-day (-1) and clamps day 29/31 on February and 30-day months including leap years", () => {
    expect(daysInMonth(2026, 2)).toBe(28);
    expect(daysInMonth(2028, 2)).toBe(29);

    // dayOfMonth: -1 in Jan -> Jan 31 -> Feb 28 (2026) -> Mar 31 -> Apr 30
    const lastDay = { kind: "monthly" as const, dayOfMonth: -1, times: ["09:00"] };
    const jan31 = computeNextAt(lastDay, "UTC", Date.UTC(2026, 0, 15, 0, 0));
    expect(wallClockInZone(jan31, "UTC")).toMatchObject({ year: 2026, month: 1, day: 31, hour: 9, minute: 0 });
    const feb28 = computeNextAt(lastDay, "UTC", jan31);
    expect(wallClockInZone(feb28, "UTC")).toMatchObject({ year: 2026, month: 2, day: 28, hour: 9, minute: 0 });
    const mar31 = computeNextAt(lastDay, "UTC", feb28);
    expect(wallClockInZone(mar31, "UTC")).toMatchObject({ year: 2026, month: 3, day: 31, hour: 9, minute: 0 });
    const apr30 = computeNextAt(lastDay, "UTC", mar31);
    expect(wallClockInZone(apr30, "UTC")).toMatchObject({ year: 2026, month: 4, day: 30, hour: 9, minute: 0 });

    // Leap year 2028: dayOfMonth: 31 clamps to Feb 29
    const day31 = { kind: "monthly" as const, dayOfMonth: 31, times: ["08:00", "20:00"] };
    const feb29Morning = computeNextAt(day31, "UTC", Date.UTC(2028, 1, 1, 0, 0));
    expect(wallClockInZone(feb29Morning, "UTC")).toMatchObject({ year: 2028, month: 2, day: 29, hour: 8, minute: 0 });
    const feb29Evening = computeNextAt(day31, "UTC", feb29Morning);
    expect(wallClockInZone(feb29Evening, "UTC")).toMatchObject({ year: 2028, month: 2, day: 29, hour: 20, minute: 0 });

    // Non-leap 2026: dayOfMonth: 29 clamps to Feb 28
    const day29 = { kind: "monthly" as const, dayOfMonth: 29, times: ["10:00"] };
    const feb28Clamp = computeNextAt(day29, "UTC", Date.UTC(2026, 1, 1, 0, 0));
    expect(wallClockInZone(feb28Clamp, "UTC")).toMatchObject({ year: 2026, month: 2, day: 28, hour: 10, minute: 0 });
  });

  it("handles DST spring-forward gaps and fall-back ambiguous hours cleanly for negative and positive offsets", () => {
    // America/New_York spring-forward: 2026-03-08 02:00 EST -> 03:00 EDT (Sunday)
    // 02:30 does not exist -> shifts forward to 03:30 EDT (07:30 UTC).
    // With times ["02:30", "03:15"], 03:15 EDT (07:15 UTC) is earlier than shifted 03:30 EDT!
    const nySpring = { kind: "weekly" as const, days: [0], times: ["02:30", "03:15"] };
    const beforeGap = Date.UTC(2026, 2, 8, 6, 30); // 01:30 EST
    const first = computeNextAt(nySpring, "America/New_York", beforeGap);
    expect(wallClockInZone(first, "America/New_York")).toMatchObject({ year: 2026, month: 3, day: 8, hour: 3, minute: 15 });
    const second = computeNextAt(nySpring, "America/New_York", first);
    expect(wallClockInZone(second, "America/New_York")).toMatchObject({ year: 2026, month: 3, day: 8, hour: 3, minute: 30 });

    // America/New_York fall-back: 2026-11-01 02:00 EDT -> 01:00 EST (Sunday)
    // 01:30 occurs twice: 05:30 UTC (EDT) and 06:30 UTC (EST). Must fire ONCE at first occurrence (05:30 UTC).
    const nyFall = { kind: "weekly" as const, days: [0], times: ["01:30"] };
    const beforeFall = Date.UTC(2026, 10, 1, 5, 0); // 01:00 EDT
    const fallHit = computeNextAt(nyFall, "America/New_York", beforeFall);
    expect(fallHit).toBe(Date.UTC(2026, 10, 1, 5, 30));
    const afterFallHit = computeNextAt(nyFall, "America/New_York", fallHit);
    // Must advance to next Sunday (2026-11-08 01:30 EST = 06:30 UTC), NOT double-fire at 06:30 UTC same day!
    expect(wallClockInZone(afterFallHit, "America/New_York")).toMatchObject({ year: 2026, month: 11, day: 8, hour: 1, minute: 30 });

    // Australia/Sydney (+10/+11) fall-back: 2026-04-05 03:00 AEDT -> 02:00 AEST
    // 02:30 AEDT = 2026-04-04 15:30 UTC (first); 02:30 AEST = 2026-04-04 16:30 UTC (second).
    const sydFall = { kind: "weekly" as const, days: [0], times: ["02:30"] };
    const sydHit = computeNextAt(sydFall, "Australia/Sydney", Date.UTC(2026, 3, 4, 15, 0));
    expect(sydHit).toBe(Date.UTC(2026, 3, 4, 15, 30));
    const sydNext = computeNextAt(sydFall, "Australia/Sydney", sydHit);
    expect(wallClockInZone(sydNext, "Australia/Sydney")).toMatchObject({ year: 2026, month: 4, day: 12, hour: 2, minute: 30 });

    // Australia/Sydney spring-forward: 2026-10-04 02:00 AEST -> 03:00 AEDT
    const sydSpring = { kind: "weekly" as const, days: [0], times: ["02:30"] };
    const sydSpringHit = computeNextAt(sydSpring, "Australia/Sydney", Date.UTC(2026, 9, 3, 15, 30));
    expect(wallClockInZone(sydSpringHit, "Australia/Sydney")).toMatchObject({ year: 2026, month: 10, day: 4, hour: 3, minute: 30 });
  });
});
