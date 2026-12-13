// Quint の ITF トレース (quint run --mbt --out-itf) を、台本どおりに動く SessionMessengerHost を付けた
// 本物の SessionMessenger に 1 ステップずつ流し、モデルの状態と実装の状態を突き合わせる。
// packages/ 以下には何も置かない。実行は check.sh の replay 段:
//   packages/bridge/node_modules/.bin/vitest run --config formal/session-messaging/quint/repro/vitest.config.mjs
// 環境変数 ITF_DIR に ITF の置き場 (既定は ../out/itf)。
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import {
  SESSION_MESSAGE_HEADER,
  SessionMessenger,
  type SessionMessengerHost,
  type SessionPeer,
  type SessionRef,
  type SessionReplyOutcome,
} from "../../../../packages/bridge/src/session-messaging.js";

// sessmsg.qnt の pure val と同じ値
const MAX_TURNS = 2;
const MAX_INBOX = 2;
const MAX_PENDING = 2;
// instances.qnt の ASYNC / FOREIGN と同じ
const ASYNC = new Set(["B"]);
const FOREIGN = new Set(["C"]);

// ---------- ITF の読み取り ----------

const conv = (v: any): any => {
  if (v === null || typeof v !== "object") return v;
  if (Array.isArray(v)) return v.map(conv);
  if ("#bigint" in v) return Number(v["#bigint"]);
  if ("#set" in v) return v["#set"].map(conv).sort();
  if ("#map" in v) return Object.fromEntries(v["#map"].map(([k, x]: any[]) => [conv(k), conv(x)]));
  if ("#tup" in v) return v["#tup"].map(conv);
  return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, conv(x)]));
};

interface Step {
  action: string;
  picks: Record<string, any>;
  model: any;
}

function loadTrace(file: string): Step[] {
  const itf = JSON.parse(readFileSync(file, "utf8"));
  return itf.states.map((raw: any) => {
    const key = Object.keys(raw).find((k) => k === "s" || k.endsWith("::s"))!;
    const picks: Record<string, any> = {};
    for (const [name, opt] of Object.entries<any>(raw["mbt::nondetPicks"] ?? {})) {
      if (opt.tag === "Some") picks[name] = conv(opt.value);
    }
    return { action: raw["mbt::actionTaken"], picks, model: conv(raw[key]) };
  });
}

// ---------- メッセージの見分け方 ----------

interface Env {
  id: number;
  kind: string;
  src: string;
}

// send_message の本文は "m<モデルの ID>"。Bridge が作る reply・failure は -1。
const idOf = (body: string): number => {
  const m = body.trim().match(/^m(\d+)$/);
  return m ? Number(m[1]) : -1;
};

/** ホストに渡ったプロンプトを、メッセージの並びに戻す。ステア用の文面かどうかも返す。 */
function parsePrompt(text: string): { items: Env[]; steeredFooters: boolean[] } {
  const items: Env[] = [];
  const steeredFooters: boolean[] = [];
  const lines = text.split("\n");
  for (let n = 0; n < lines.length; n++) {
    const header = lines[n].match(SESSION_MESSAGE_HEADER);
    if (!header) continue;
    items.push({ id: idOf(lines[n + 1] ?? ""), kind: header[1], src: header[4] });
    const footer =
      lines
        .slice(n + 1)
        .find((line) => line.startsWith("[sozoro: ") || line.startsWith("[ccpocket: ")) ?? "";
    steeredFooters.push(footer.includes("into your running turn"));
  }
  return { items, steeredFooters };
}

function sendResult(result: { text: string; isError?: boolean }): string {
  if (result.text.startsWith("Not sent to ")) return "notsent";
  if (result.isError) return "error";
  if (result.text.startsWith("Delivered to ")) {
    return result.text.includes("which is working") ? "steered" : "delivered";
  }
  if (result.text.startsWith("Held for ")) return "held";
  if (result.text.startsWith("Queued for ")) return "queued";
  return `unknown: ${result.text}`;
}

// キーの順番によらない比較用の文字列
const canon = (v: any): string =>
  JSON.stringify(v, (_key, value) =>
    value && typeof value === "object" && !Array.isArray(value)
      ? Object.fromEntries(Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)))
      : value,
  );

const flush = async () => {
  for (let i = 0; i < 4; i++) await new Promise<void>((r) => setImmediate(r));
};

// ---------- 再生 ----------

async function replay(steps: Step[]): Promise<string[]> {
  const names: string[] = Object.keys(steps[0].model.alive).sort();
  const alive = new Map(names.map((x) => [x, true]));
  const turn = new Map(names.map((x) => [x, false]));
  const blocked = new Map(names.map((x) => [x, false]));
  const pendingSteers: Array<{ dst: string; onRejected: () => void }> = [];
  const pendingOps: Array<(r: { ok: true } | { ok: false; error: string }) => void> = [];
  let calls: Array<{ what: string; dst: string; items: Env[] }> = [];
  const mismatches: string[] = [];
  let outcome: SessionReplyOutcome = { kind: "empty" };
  let seq = 0;

  const peer = (x: string): SessionPeer => ({
    sessionId: x,
    name: x,
    provider: ASYNC.has(x) ? "codex" : "claude",
  });
  const ref = (x: string): SessionRef => ({
    ...peer(x),
    status: turn.get(x) ? "running" : "idle",
    projectRoots: [FOREIGN.has(x) ? "/other" : "/project"],
  });
  const record = (what: string, dst: string, text: string) => {
    const { items, steeredFooters } = parsePrompt(text);
    calls.push({ what, dst, items });
    // ステアした message だけが「自動では返らない」文面になる
    items.forEach((item, n) => {
      const want = what !== "deliver" && item.kind === "message";
      if (steeredFooters[n] !== want) {
        mismatches.push(`${what} to ${dst}: footer of ${JSON.stringify(item)} 実装=${steeredFooters[n]} モデル=${want}`);
      }
    });
  };

  const host: SessionMessengerHost = {
    get: (x) => (alive.get(x) ? ref(x) : undefined),
    peers: (x) => names.filter((y) => y !== x && alive.get(y)).map(ref),
    canDeliver: (x) => !!alive.get(x) && !turn.get(x) && !blocked.get(x),
    deliver: (x, text) => {
      if (!host.canDeliver(x)) return undefined;
      turn.set(x, true);
      record("deliver", x, text);
      return ++seq;
    },
    steer: (x, text, onRejected) => {
      if (!alive.get(x) || !turn.get(x) || blocked.get(x)) return false;
      record("steer", x, text);
      if (ASYNC.has(x) && pendingSteers.length < MAX_PENDING) {
        pendingSteers.push({ dst: x, onRejected });
      }
      return true;
    },
    steerNow: (x, text) => {
      record("steerNow", x, text);
      return new Promise((resolve) => pendingOps.push(resolve));
    },
    replySince: () => outcome,
    recent: () => [],
  };
  const messenger = new SessionMessenger(host, { maxAgentTurns: MAX_TURNS, maxInbox: MAX_INBOX });
  const internal = messenger as any;

  const startUserTurn = (x: string) => {
    if (host.canDeliver(x)) turn.set(x, true);
  };
  const itemId = (x: string, idx: number): string | undefined =>
    idx < 0 ? undefined : messenger.inbox(x)[idx].id;

  for (let n = 1; n < steps.length; n++) {
    const { action, picks, model } = steps[n];
    const before = steps[n - 1].model;
    calls = [];
    let result = "";
    switch (action) {
      case "Send":
        result = sendResult(
          messenger.callTool(picks.x, "send_message", {
            to: picks.y,
            message: `m${before.sent}`,
            expect_reply: picks.wantsReply,
          }),
        );
        break;
      case "ReplyLater":
        messenger.callTool(picks.x, "reply_later", {});
        break;
      case "TurnEnd":
        if (picks.chained) messenger.onUserInput(picks.x, "next");
        else turn.set(picks.x, false);
        outcome = picks.kind === "reply" ? { kind: "text", text: "answer" } : { kind: "error" };
        messenger.onTurnEnd(picks.x);
        break;
      case "Poke":
        messenger.poke(picks.x);
        break;
      case "Block":
        blocked.set(picks.x, true);
        break;
      case "Unblock":
        blocked.set(picks.x, false);
        break;
      case "Gone":
        alive.set(picks.x, false);
        turn.set(picks.x, false);
        blocked.set(picks.x, false);
        messenger.onSessionGone(peer(picks.x));
        break;
      case "SteerReject":
        pendingSteers.splice(picks.i, 1)[0].onRejected();
        break;
      case "SteerSettle":
        pendingSteers.splice(picks.i, 1);
        break;
      case "DeliverNowBegin": {
        const started = messenger.deliverNow(picks.x, itemId(picks.x, picks.idx));
        if (model.result === "ok") result = (await started).ok ? "ok" : "failed";
        break;
      }
      case "DeliverNowReturn":
        pendingOps.splice(picks.i, 1)[0](
          picks.ok ? { ok: true } : { ok: false, error: "refused" },
        );
        break;
      case "UserInput":
        messenger.onUserInput(picks.x, "hello");
        startUserTurn(picks.x);
        break;
      case "UserMention":
        messenger.onUserInput(picks.x, `ask @${picks.y} (${picks.y})`);
        startUserTurn(picks.x);
        break;
      case "UserInterrupt":
        messenger.onInterrupted(picks.x);
        break;
      case "Discard":
        messenger.discard(picks.x, itemId(picks.x, picks.idx));
        break;
      case "Stutter":
        // 状態をそのまま持ち越すので、直前のステップの記録が残っている
        calls = model.calls;
        result = model.result;
        break;
      default:
        throw new Error(`unknown action ${action}`);
    }
    await flush();

    const boxes: Record<string, any> = {};
    for (const x of names) {
      const box = internal.mailboxes.get(x);
      boxes[x] = {
        active: box?.active
          ? [{ id: idOf(box.active.envelope.body), kind: box.active.envelope.kind, src: box.active.envelope.from.sessionId }]
          : [],
        inbox: messenger.inbox(x).map((item) => ({
          id: idOf(item.preview),
          kind: item.kind,
          src: item.from.sessionId,
        })),
        interrupted: box?.active?.interrupted === true,
        owed: (box?.owed ?? []).map((item: any) => ({
          hard: item.notifyOnStop,
          id: idOf(item.envelope.body),
          src: item.envelope.from.sessionId,
        })),
        turns: box?.agentTurns ?? 0,
      };
    }
    const links: string[][] = [];
    for (const [from, set] of internal.links as Map<string, Set<string>>) {
      for (const to of set) links.push([from, to]);
    }
    const real = {
      box: boxes,
      links: links.sort(),
      turn: Object.fromEntries(names.map((x) => [x, turn.get(x)])),
      calls,
      result,
      pendingSteers: pendingSteers.map((p) => p.dst),
      pendingOps: pendingOps.length,
    };
    const expected = {
      box: model.box,
      links: model.links,
      turn: model.turn,
      calls: model.calls,
      result: model.result,
      pendingSteers: model.steers.map((p: any) => p.dst),
      pendingOps: model.ops.length,
    };
    for (const key of Object.keys(expected) as (keyof typeof expected)[]) {
      const a = canon(real[key]);
      const b = canon(expected[key]);
      if (a !== b) {
        mismatches.push(
          `step ${n} ${action}(${JSON.stringify(picks)}): ${key} 実装=${a} モデル=${b}`,
        );
      }
    }
    if (mismatches.length > 0) break; // 以後はずれたままなので最初の食い違いで止める
  }
  return mismatches;
}

const dir = process.env.ITF_DIR ?? join(import.meta.dirname, "..", "out", "itf");
const files = readdirSync(dir)
  .filter((f) => f.endsWith(".itf.json"))
  .sort();

describe("Quint のトレースを SessionMessenger で再生する", () => {
  it.each(files)("%s", async (file) => {
    const steps = loadTrace(join(dir, file));
    const mismatches = await replay(steps);
    expect(mismatches).toEqual([]);
  });
});
