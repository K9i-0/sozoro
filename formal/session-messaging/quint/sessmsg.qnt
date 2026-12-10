// -*- mode: Bluespec; -*-
// セッション間メッセージ (packages/bridge/src/session-messaging.ts の SessionMessenger) のモデル。
// 仕様: docs/session-messaging.md / 性質と前提: formal/session-messaging/README.md
//
// 1 つの同期ハンドラを 1 アクションにする。分割するのは他のイベントが割り込める所だけ:
//   - deliverNow の `await host.steerNow(...)` (DeliverNowBegin / DeliverNowReturn)
//   - Codex 型のステア拒否: host.steer が true を返したあとで onRejected が来る (SteerReject / SteerSettle)
//   - SessionManager がマイクロタスクで呼ぶ poke (Poke)
// SessionMessengerHost の向こう側 (SessionManager とプロバイダー) は環境で、alive / turn / blocked だけを持つ。
module sessmsg {
  // ---- 仕込む退行 ----
  const M1: bool // ステアを拒否されたら、その場で tryDeliver し直す (同じターンへの即時リトライ)
  const M2: bool // deliverNow が await の前に受信箱から抜かない (二重配送)
  const M3: bool // 停止時に、ステア済み (返信任意) の message についても failure を送る
  const M4: bool // deliverNow の await 中にセッションが止まりステアも失敗したとき、送り主に何も知らせない

  // ---- 大きさと環境 ----
  const SESS: Set[str]      // セッション
  const FOREIGN: Set[str]   // そのうち別プロジェクトのもの (残りは同じプロジェクト)
  const ASYNC: Set[str]     // ステアの拒否があとから届くセッション (Codex)
  const OUTCOMES: Set[str]  // ターン終了時に自動で返るものの種類: "reply" / "failure"
  const MAX_SENDS: int      // send_message で作るメッセージの総数
  const MAX_BLOCKS: int     // 承認待ち・圧縮・利用上限などで入力を受けられなくなる回数
  const MAX_NOW: int       // 受信箱からの「今すぐ送信」の回数。負なら数えない (活性の検査でだけ絞る)
  const MAX_REJECTS: int   // ステアの拒否の回数。負なら数えない (活性の検査でだけ絞る)
  const LOG: bool           // ホスト呼び出しと結果を状態に持つ (再生用。全探索では false)

  pure val MAX_TURNS = 2    // maxAgentTurns
  pure val MAX_INBOX = 2    // maxInbox
  pure val MAX_PENDING = 2  // 判定待ちのステア / 処理中の deliverNow の上限

  // id >= 0: send_message で作ったもの / -1: Bridge が作る reply・failure
  type Env = { id: int, kind: str, src: str }
  // hard = reply_later (notifyOnStop: true) / not(hard) = ステア済みの message
  type Owed = { id: int, src: str, hard: bool }
  type Box = {
    inbox: List[Env],
    active: List[Env],   // 長さ 0 か 1
    interrupted: bool,   // active.interrupted
    owed: List[Owed],
    turns: int,          // agentTurns
  }
  type Steer = { dst: str, batch: List[Env] }
  type Op = { dst: str, selected: List[Env], single: bool, steerable: bool }
  type Call = { what: str, dst: str, items: List[Env] }

  type State = {
    // ---- 環境 (SessionMessengerHost の向こう側) ----
    alive: str -> bool,
    turn: str -> bool,      // ターンの途中
    blocked: str -> bool,   // 新規ターンもステアも受けない
    pokeDue: Set[str],      // SessionManager が poke を予約した
    blocks: int,
    nows: int,
    rejects: int,
    steers: List[Steer],    // host.steer が受け取り、まだ拒否されうるもの
    ops: List[Op],          // await host.steerNow の途中の deliverNow
    // ---- SessionMessenger ----
    box: str -> Box,
    links: Set[(str, str)],
    sent: int,
    // ---- ゴースト ----
    kindOf: int -> str,     // "unused" / 送ったときの kind
    handed: int -> int,     // ホストに渡して、拒否で戻っていない回数 (2 で飽和)
    settled: int -> str,    // 渡さずに終わった: "none" / "failure" (送り主に通知) / "silent"
    outcomes: int -> int,   // その message に対する返信・失敗通知の回数 (2 で飽和)
    unjustifiedFailure: bool,
    missedFailure: bool,
    resteerOnReject: bool,
    // ---- 再生用 ----
    calls: List[Call],
    result: str,
    last: { ev: str, arg: str },
  }

  var s: State

  pure val EMPTY: Box = { inbox: [], active: [], interrupted: false, owed: [], turns: 0 }

  // ================= 補助 =================

  pure def min2(a: int, b: int): int = if (a < b) a else b
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def has(l: List[Env], i: int): bool = l.select(e => e.id == i).length() > 0
  pure def setBox(st: State, x: str, b: Box): State = { ...st, box: st.box.set(x, b) }
  pure def sameProject(x: str, y: str): bool = x.in(FOREIGN) == y.in(FOREIGN)

  pure def logCall(st: State, what: str, x: str, items: List[Env]): State =
    if (LOG) { ...st, calls: st.calls.append({ what: what, dst: x, items: items }) } else st

  // ゴースト: batch の各メッセージをホストに渡した (+1) / 拒否で戻った (-1)
  pure def hand(st: State, batch: List[Env], d: int): State = {
    ...st,
    handed: st.handed.keys().mapBy(i =>
      if (has(batch, i)) max2(0, min2(st.handed.get(i) + d, 2)) else st.handed.get(i)),
  }
  pure def bumpOutcomes(st: State, ids: Set[int]): State = {
    ...st,
    outcomes: st.outcomes.keys().mapBy(i =>
      if (i.in(ids)) min2(st.outcomes.get(i) + 1, 2) else st.outcomes.get(i)),
  }
  // 渡さずに終わった: message は送り主に知らせたはず (notified)、それ以外は黙って消える
  pure def settle(st: State, dropped: List[Env], notified: bool): State = {
    ...st,
    settled: st.settled.keys().mapBy(i =>
      if (has(dropped, i))
        (if (st.kindOf.get(i) == "message" and notified) "failure" else "silent")
      else st.settled.get(i)),
  }
  pure def messageIds(l: List[Env]): Set[int] =
    l.foldl(Set(), (acc, e) => if (e.kind == "message") acc.union(Set(e.id)) else acc)
  pure def messageSources(l: List[Env]): Set[str] =
    l.foldl(Set(), (acc, e) => if (e.kind == "message") acc.union(Set(e.src)) else acc)
  pure def softOf(batch: List[Env]): List[Owed] =
    batch.foldl([], (acc, e) =>
      if (e.kind == "message") acc.append({ id: e.id, src: e.src, hard: false }) else acc)

  // ---- ホスト (session.ts の sessionMessengerHost) ----
  pure def canDeliver(st: State, x: str): bool =
    st.alive.get(x) and not(st.turn.get(x)) and not(st.blocked.get(x))
  pure def canSteer(st: State, x: str): bool =
    st.alive.get(x) and st.turn.get(x) and not(st.blocked.get(x))

  // ================= SessionMessenger のメソッド =================

  // deliverBatchAsNewTurn が選ぶ束: message は 1 通で 1 ターン、それ以外は続くかぎりまとめる
  pure def firstBatch(sel: List[Env], single: bool): List[Env] =
    if (single or sel[0].kind == "message") [sel[0]]
    else sel.foldl({ acc: [], open: true }, (a, e) =>
      if (a.open and e.kind != "message") { acc: a.acc.append(e), open: true }
      else { acc: a.acc, open: false }).acc

  // deliverBatchAsNewTurn。batch は受信箱の at 番目から並んでいる。
  // host.deliver でターンが始まり、status が running に変わるので poke が予約される (session.ts の status リスナー)。
  pure def deliverBatch(st: State, x: str, batch: List[Env], at: int): State = {
    pure val b = st.box.get(x)
    pure val isMessage = batch[0].kind == "message"
    pure val b2 = {
      ...b,
      inbox: b.inbox.slice(0, at).concat(b.inbox.slice(at + batch.length(), b.inbox.length())),
      turns: b.turns + 1,
      active: if (isMessage) [batch[0]] else b.active,
      interrupted: if (isMessage) false else b.interrupted,
    }
    pure val st2 = {
      ...setBox(st, x, b2),
      turn: st.turn.set(x, true),
      pokeDue: st.pokeDue.union(Set(x)),
    }
    hand(logCall(st2, "deliver", x, batch), batch, 1)
  }

  // tryDeliver のステア側: 受信箱を全部、実行中のターンへ入れる
  pure def steerAll(st: State, x: str): State = {
    pure val b = st.box.get(x)
    pure val b2 = { ...b, inbox: [], turns: b.turns + 1, owed: b.owed.concat(softOf(b.inbox)) }
    pure val st2 = hand(logCall(setBox(st, x, b2), "steer", x, b.inbox), b.inbox, 1)
    if (x.in(ASYNC) and st.steers.length() < MAX_PENDING)
      { ...st2, steers: st2.steers.append({ dst: x, batch: b.inbox }) }
    else st2
  }

  pure def tryDeliver(st: State, x: str): { st: State, r: str } = {
    pure val b = st.box.get(x)
    if (b.inbox.length() == 0 or b.turns >= MAX_TURNS) { st: st, r: "none" }
    else if (b.active.length() == 0 and canDeliver(st, x))
      { st: deliverBatch(st, x, firstBatch(b.inbox, false), 0), r: "delivered" }
    else if (canSteer(st, x)) { st: steerAll(st, x), r: "steered" }
    else { st: st, r: "none" }
  }

  pure def enqueueSystem(st: State, x: str, src: str, kind: str): State =
    if (not(st.alive.get(x))) st
    else {
      pure val b = st.box.get(x)
      tryDeliver(setBox(st, x, { ...b, inbox: b.inbox.append({ id: -1, kind: kind, src: src }) }), x).st
    }

  pure def notifyAll(st: State, senders: Set[str], src: str): State =
    senders.fold(st, (acc, y) => enqueueSystem(acc, y, src, "failure"))

  pure def visible(st: State, x: str, y: str): bool =
    x != y and st.alive.get(y) and (sameProject(x, y) or (x, y).in(st.links))

  // send (宛先 1 つ)
  pure def sendP(st: State, x: str, y: str, wantsReply: bool): State =
    if (not(visible(st, x, y))) { ...st, result: "error" }
    else {
      pure val bx = st.box.get(x)
      pure val owedNow = bx.owed.select(o => o.src == y)
      pure val owed = owedNow.length() > 0
      pure val kind = if (owed) "reply" else if (wantsReply) "message" else "notice"
      if (not(owed) and st.box.get(y).inbox.length() >= MAX_INBOX) { ...st, result: "notsent" }
      else {
        // 延期していた返信は、この送信で果たされる
        pure val kept = owedNow.foldl(Set(), (acc, o) => if (o.hard) acc.union(Set(o.id)) else acc)
        pure val st1 = bumpOutcomes(
          setBox(st, x, { ...bx, owed: bx.owed.select(o => o.src != y) }), kept)
        pure val e = { id: st.sent, kind: kind, src: x }
        pure val by = st1.box.get(y)
        pure val st2 = {
          ...setBox(st1, y, { ...by, inbox: by.inbox.append(e) }),
          sent: st.sent + 1,
          kindOf: st.kindOf.set(e.id, kind),
        }
        pure val d = tryDeliver(st2, y)
        pure val after = d.st.box.get(y)
        {
          ...d.st,
          result:
            if (not(has(after.inbox, e.id))) (if (d.r == "steered") "steered" else "delivered")
            else if (after.turns >= MAX_TURNS) "held"
            else "queued",
        }
      }
    }

  // onTurnEnd。ターンが終わったかどうか (turn) は呼ぶ側が先に書く。
  pure def turnEndP(st: State, x: str, kind: str): State = {
    pure val b = st.box.get(x)
    pure val st1 =
      if (b.active.length() == 0) st
      else enqueueSystem(
        bumpOutcomes(setBox(st, x, { ...b, active: [], interrupted: false }), Set(b.active[0].id)),
        b.active[0].src, x, if (b.interrupted) "failure" else kind)
    tryDeliver(st1, x).st
  }

  // onUserInput (リンクを除く)
  pure def userInputP(st: State, x: str): State =
    setBox(st, x, { ...st.box.get(x), turns: 0 })

  // onSessionGone
  pure def goneP(st: State, x: str): State = {
    pure val b = st.box.get(x)
    pure val hard = b.owed.select(o => o.hard)
    pure val soft = b.owed.select(o => not(o.hard))
    pure val justified =
      hard.foldl(Set(), (acc, o) => acc.union(Set(o.src)))
        .union(b.active.foldl(Set(), (acc, e) => acc.union(Set(e.src))))
        .union(messageSources(b.inbox))
    pure val told =
      if (M3) justified.union(soft.foldl(Set(), (acc, o) => acc.union(Set(o.src)))) else justified
    pure val st1 = {
      ...st,
      alive: st.alive.set(x, false),
      turn: st.turn.set(x, false),
      blocked: st.blocked.set(x, false),
      pokeDue: st.pokeDue.exclude(Set(x)),
      box: st.box.keys().mapBy(k =>
        if (k == x) EMPTY
        else { ...st.box.get(k), owed: st.box.get(k).owed.select(o => o.src != x) }),
      links: st.links.filter(p => p._1 != x and p._2 != x),
      unjustifiedFailure: st.unjustifiedFailure or told.exclude(justified) != Set(),
      missedFailure: st.missedFailure or justified.exclude(told) != Set(),
    }
    pure val st2 = bumpOutcomes(
      settle(st1, b.inbox, true),
      hard.foldl(Set(), (acc, o) => acc.union(Set(o.id)))
        .union(b.active.foldl(Set(), (acc, e) => acc.union(Set(e.id))))
        .union(messageIds(b.inbox)))
    notifyAll(st2, told, x)
  }

  // discard (idx < 0 は全部)
  pure def discardP(st: State, x: str, idx: int): State = {
    pure val b = st.box.get(x)
    pure val dropped = if (idx < 0) b.inbox else [b.inbox[idx]]
    pure val rest =
      if (idx < 0) [] else b.inbox.slice(0, idx).concat(b.inbox.slice(idx + 1, b.inbox.length()))
    pure val st1 = bumpOutcomes(
      settle(setBox(st, x, { ...b, inbox: rest }), dropped, true), messageIds(dropped))
    dropped.foldl(st1, (acc, e) =>
      if (e.kind == "message") enqueueSystem(acc, e.src, x, "failure") else acc)
  }

  // deliverNow の await まで (idx < 0 は全部)
  pure def deliverNowP(st: State, x: str, idx: int): State = {
    pure val b0 = st.box.get(x)
    pure val selected = if (idx < 0) b0.inbox else [b0.inbox[idx]]
    pure val single = idx >= 0
    pure val b = { ...b0, turns: 0 }
    pure val st1 = setBox(st, x, b)
    if (b.active.length() == 0 and canDeliver(st, x))
      { ...deliverBatch(st1, x, firstBatch(selected, single), if (single) idx else 0), result: "ok" }
    else {
      pure val rest =
        if (M2) b.inbox
        else if (single) b.inbox.slice(0, idx).concat(b.inbox.slice(idx + 1, b.inbox.length()))
        else []
      pure val st2 = logCall(setBox(st1, x, { ...b, inbox: rest }), "steerNow", x, selected)
      {
        ...st2,
        ops: st2.ops.append({
          dst: x, selected: selected, single: single, steerable: canSteer(st, x),
        }),
      }
    }
  }

  // deliverNow の await のあと
  pure def deliverNowReturnP(st: State, i: int, ok: bool): State = {
    pure val op = st.ops[i]
    pure val x = op.dst
    pure val st1 = { ...st, ops: st.ops.slice(0, i).concat(st.ops.slice(i + 1, st.ops.length())) }
    pure val b = st1.box.get(x)
    if (not(st1.alive.get(x))) {
      if (ok) hand(st1, op.selected, 1)
      else if (M2) st1
      else if (M4) settle(st1, op.selected, false)
      // 抜いてあった分は、停止時の受信箱と同じ扱いにする
      else notifyAll(
        bumpOutcomes(settle(st1, op.selected, true), messageIds(op.selected)),
        messageSources(op.selected), x)
    } else if (ok) {
      pure val inbox2 = if (M2) b.inbox.select(e => op.selected.select(m => m == e).length() == 0) else b.inbox
      hand(setBox(st1, x, { ...b, inbox: inbox2, owed: b.owed.concat(softOf(op.selected)) }),
        op.selected, 1)
    } else if (M2) st1
    else {
      pure val st2 = setBox(st1, x, { ...b, inbox: op.selected.concat(b.inbox) })
      // ユーザーの操作の続きなので、待つあいだに他のセッションが始めた分は数えない
      if (b.active.length() == 0 and canDeliver(st2, x))
        deliverBatch(setBox(st2, x, { ...st2.box.get(x), turns: 0 }), x,
          firstBatch(op.selected, op.single), 0)
      else st2
    }
  }

  // onSteerRejected
  pure def steerRejectP(st: State, i: int): State = {
    pure val e = st.steers[i]
    pure val x = e.dst
    pure val st1 = {
      ...st, steers: st.steers.slice(0, i).concat(st.steers.slice(i + 1, st.steers.length())),
    }
    if (not(st1.alive.get(x))) st1
    else {
      pure val b = st1.box.get(x)
      pure val b2 = {
        ...b,
        turns: max2(0, b.turns - 1),
        owed: b.owed.select(o => o.hard or not(has(e.batch, o.id))),
        inbox: e.batch.concat(b.inbox),
      }
      pure val st2 = hand(setBox(st1, x, b2), e.batch, -1)
      pure val st3 =
        if (M1) tryDeliver(st2, x).st
        else if (b2.turns < MAX_TURNS and b2.active.length() == 0 and canDeliver(st2, x))
          deliverBatch(st2, x, firstBatch(b2.inbox, false), 0)
        else st2
      {
        ...st3,
        resteerOnReject: st3.resteerOnReject or st3.steers.select(p =>
          p.dst == x and p.batch.select(m => m.id >= 0 and has(e.batch, m.id)).length() > 0
        ).length() > 0,
      }
    }
  }

  // ================= アクション =================

  pure def lab(st: State, ev: str, arg: str): State =
    if (LOG) { ...st, last: { ev: ev, arg: arg } } else st
  def fresh: State = { ...s, calls: [], result: "" }
  pure val IDS = 0.to(MAX_SENDS - 1)

  action init = s' = {
    alive: SESS.mapBy(_ => true),
    turn: SESS.mapBy(_ => false),
    blocked: SESS.mapBy(_ => false),
    pokeDue: Set(),
    blocks: 0,
    nows: 0,
    rejects: 0,
    steers: [],
    ops: [],
    box: SESS.mapBy(_ => EMPTY),
    links: Set(),
    sent: 0,
    kindOf: IDS.mapBy(_ => "unused"),
    handed: IDS.mapBy(_ => 0),
    settled: IDS.mapBy(_ => "none"),
    outcomes: IDS.mapBy(_ => 0),
    unjustifiedFailure: false,
    missedFailure: false,
    resteerOnReject: false,
    calls: [],
    result: "",
    last: { ev: "init", arg: "" },
  }

  // ---- エージェント (ツール呼び出しはターンの途中にだけ来る) ----

  action Send(x: str, y: str, wantsReply: bool): bool = all {
    s.alive.get(x), s.turn.get(x), s.sent < MAX_SENDS,
    s' = lab(sendP(fresh, x, y, wantsReply), "send", x),
  }

  action ReplyLater(x: str): bool = all {
    s.alive.get(x), s.turn.get(x), s.box.get(x).active.length() > 0,
    s' = {
      val b = s.box.get(x)
      lab(setBox(fresh, x, {
        ...b, active: [], interrupted: false,
        owed: b.owed.append({ id: b.active[0].id, src: b.active[0].src, hard: true }),
      }), "reply_later", x)
    },
  }

  // ---- 環境: プロバイダーと SessionManager ----

  // input_ready。chained: ユーザーのキュー入力が先に次のターンを始めていた (drainQueuedInput)。
  action TurnEnd(x: str, kind: str, chained: bool): bool = all {
    s.alive.get(x), s.turn.get(x),
    s' = {
      val st0 = if (chained) userInputP(fresh, x) else fresh
      val st1 = {
        ...st0,
        turn: st0.turn.set(x, chained),
        pokeDue: if (chained) st0.pokeDue.union(Set(x)) else st0.pokeDue,
      }
      lab(turnEndP(st1, x, kind), "turn_end", x)
    },
  }

  action Poke(x: str): bool = all {
    s.alive.get(x),
    s' = lab({ ...tryDeliver(fresh, x).st, pokeDue: s.pokeDue.exclude(Set(x)) }, "poke", x),
  }

  action Block(x: str): bool = all {
    s.alive.get(x), not(s.blocked.get(x)), s.blocks < MAX_BLOCKS,
    s' = lab({ ...fresh, blocked: s.blocked.set(x, true), blocks: s.blocks + 1 }, "block", x),
  }

  // 承認・圧縮の完了、入力処理の完了、利用上限の解除。どれも poke を予約する。
  action Unblock(x: str): bool = all {
    s.alive.get(x), s.blocked.get(x),
    s' = lab({
      ...fresh, blocked: s.blocked.set(x, false), pokeDue: s.pokeDue.union(Set(x)),
    }, "unblock", x),
  }

  action Gone(x: str): bool = all {
    s.alive.get(x),
    s' = lab(goneP(fresh, x), "gone", x),
  }

  action SteerReject(i: int): bool = all {
    i < s.steers.length(),
    MAX_REJECTS < 0 or s.rejects < MAX_REJECTS,
    s' = lab({
      ...steerRejectP(fresh, i), rejects: if (MAX_REJECTS < 0) 0 else s.rejects + 1,
    }, "steer_rejected", s.steers[i].dst),
  }

  // もう拒否されない
  action SteerSettle(i: int): bool = all {
    i < s.steers.length(),
    s' = lab({
      ...fresh, steers: s.steers.slice(0, i).concat(s.steers.slice(i + 1, s.steers.length())),
    }, "steer_accepted", s.steers[i].dst),
  }

  action DeliverNowReturn(i: int, ok: bool): bool = all {
    i < s.ops.length(),
    ok implies s.ops[i].steerable,
    s' = lab(deliverNowReturnP(fresh, i, ok), "deliver_now_returns", s.ops[i].dst),
  }

  // ---- ユーザー ----

  pure def startUserTurn(st: State, x: str): State =
    if (canDeliver(st, x))
      { ...st, turn: st.turn.set(x, true), pokeDue: st.pokeDue.union(Set(x)) }
    else st

  action UserInput(x: str): bool = all {
    s.alive.get(x),
    s' = lab(startUserTurn(userInputP(fresh, x), x), "user_input", x),
  }

  // @name で別プロジェクトのセッションを名指しする
  action UserMention(x: str, y: str): bool = all {
    s.alive.get(x), s.alive.get(y), not(sameProject(x, y)),
    s' = {
      val st1 = userInputP(fresh, x)
      lab(startUserTurn({ ...st1, links: st1.links.union(Set((x, y), (y, x))) }, x),
        "user_mention", x)
    },
  }

  action UserInterrupt(x: str): bool = all {
    s.alive.get(x), s.box.get(x).active.length() > 0, not(s.box.get(x).interrupted),
    s' = lab(setBox(fresh, x, { ...s.box.get(x), interrupted: true }), "user_interrupt", x),
  }

  action Discard(x: str, idx: int): bool = all {
    s.alive.get(x), s.box.get(x).inbox.length() > 0, idx < s.box.get(x).inbox.length(),
    s' = lab(discardP(fresh, x, idx), "discard", x),
  }

  action DeliverNowBegin(x: str, idx: int): bool = all {
    s.alive.get(x), s.box.get(x).inbox.length() > 0, idx < s.box.get(x).inbox.length(),
    s.ops.length() < MAX_PENDING,
    MAX_NOW < 0 or s.nows < MAX_NOW,
    s' = lab({
      ...deliverNowP(fresh, x, idx), nows: if (MAX_NOW < 0) 0 else s.nows + 1,
    }, "deliver_now", x),
  }

  // 上限を使い切った後にデッドロック扱いにならないための足踏み
  action Stutter = s' = s

  action step = any {
    nondet x = SESS.oneOf()
    nondet y = SESS.oneOf()
    nondet wantsReply = Set(false, true).oneOf()
    Send(x, y, wantsReply),
    nondet x = SESS.oneOf()
    ReplyLater(x),
    nondet x = SESS.oneOf()
    nondet kind = OUTCOMES.oneOf()
    nondet chained = Set(false, true).oneOf()
    TurnEnd(x, kind, chained),
    nondet x = SESS.oneOf()
    Poke(x),
    nondet x = SESS.oneOf()
    Block(x),
    nondet x = SESS.oneOf()
    Unblock(x),
    nondet x = SESS.oneOf()
    Gone(x),
    nondet i = 0.to(MAX_PENDING - 1).oneOf()
    SteerReject(i),
    nondet i = 0.to(MAX_PENDING - 1).oneOf()
    SteerSettle(i),
    nondet i = 0.to(MAX_PENDING - 1).oneOf()
    nondet ok = Set(false, true).oneOf()
    DeliverNowReturn(i, ok),
    nondet x = SESS.oneOf()
    UserInput(x),
    nondet x = SESS.oneOf()
    nondet y = SESS.oneOf()
    UserMention(x, y),
    nondet x = SESS.oneOf()
    UserInterrupt(x),
    nondet x = SESS.oneOf()
    nondet idx = (-1).to(MAX_INBOX).oneOf()
    Discard(x, idx),
    nondet x = SESS.oneOf()
    nondet idx = (-1).to(MAX_INBOX).oneOf()
    DeliverNowBegin(x, idx),
    Stutter,
  }

  // ================= 性質 =================

  def used(i: int): bool = s.kindOf.get(i) != "unused"
  def inboxCount(i: int): int =
    SESS.fold(0, (n, x) => n + s.box.get(x).inbox.select(e => e.id == i).length())
  def flightCount(i: int): int =
    s.ops.foldl(0, (n, op) => n + op.selected.select(e => e.id == i).length())
  def pendingSteer(i: int): bool = s.steers.select(p => has(p.batch, i)).length() > 0

  // S1: 同じメッセージを 2 回渡さない
  val S1_noDuplicate = IDS.forall(i => s.handed.get(i) <= 1)
  // S2: 送ったメッセージは、受信箱・ホストに渡した・deliverNow の処理中・破棄や停止で終わった、のちょうど 1 か所にある
  val S2_conserved = IDS.forall(i => used(i) implies
    inboxCount(i) + s.handed.get(i) + flightCount(i)
      + (if (s.settled.get(i) != "none") 1 else 0) == 1)
  // S3: 返信を待つ message が、相手に渡らず送り主への通知もなしに消えることはない
  val S3_noSilentDrop = IDS.forall(i => s.settled.get(i) != "silent" or s.kindOf.get(i) != "message")
  // S4: 1 つの message への返信・失敗通知は高々 1 回
  val S4_replyOnce = IDS.forall(i => s.outcomes.get(i) <= 1)
  // S5: 自動返信の対象 (active) があるのは、そのセッションがターンの途中のときだけ
  val S5_activeInTurn = SESS.forall(x =>
    s.box.get(x).active.length() > 0 implies (s.alive.get(x) and s.turn.get(x)))
  // S6: active・owed にあるメッセージは、渡し済みで、受信箱には無い
  val S6_owedHanded = SESS.forall(x =>
    s.box.get(x).active.select(e => s.handed.get(e.id) < 1 or inboxCount(e.id) > 0).length() == 0
    and s.box.get(x).owed.select(o => s.handed.get(o.id) < 1 or inboxCount(o.id) > 0).length() == 0)
  // S7: 止まったセッションの受信箱・active・owed・リンクは残らない。
  // 他のセッションの受信箱に残った、止まったセッションからのメッセージは消さない (読む価値は残る)。
  // それが渡されると active・owed に止まった送り主が載るが、返信は enqueueSystem が捨てる。
  val S7_goneClean = SESS.forall(x => s.alive.get(x) or (
    s.box.get(x) == EMPTY and s.links.forall(p => p._1 != x and p._2 != x)))
  // S8: リンクは双方向で、別プロジェクトの間にだけある
  val S8_links = s.links.forall(p => (p._2, p._1).in(s.links) and not(sameProject(p._1, p._2)))
  // S9: agentTurns は 0 以上、上限以下
  val S9_limit = SESS.forall(x => s.box.get(x).turns >= 0 and s.box.get(x).turns <= MAX_TURNS)
  // S10: 停止時の failure は、延期した返信・自動返信の対象・受信箱の message の送り主にだけ、漏れなく送る
  val S10_failureOnStop = not(s.unjustifiedFailure) and not(s.missedFailure)
  // S11: ステアを拒否されたメッセージを、その場で同じターンへステアし直さない
  val S11_noResteerOnReject = not(s.resteerOnReject)

  // ---- 活性 ----

  def done(i: int): bool =
    s.settled.get(i) != "none" or (s.handed.get(i) >= 1 and not(pendingSteer(i)))
  // L1: 受信箱に入ったメッセージは、いずれ相手に渡る (か、破棄・停止で終わる)
  temporal L1 = IDS.forall(i => always(inboxCount(i) > 0 implies eventually(done(i))))
  // L2: 自動返信の対象は、いずれ返信か失敗通知になる (か、延期される)
  temporal L2 = SESS.forall(x =>
    always(s.box.get(x).active.length() > 0 implies eventually(s.box.get(x).active.length() == 0)))

  // 公平性: ターンはいずれ終わる。予約された poke は走る。入力を受けられない状態はいずれ解ける。
  // 拒否されうるステアはいずれ決着する。steerNow はいずれ返る。上限で止まった受信箱には、いずれユーザーが書く。
  action TurnEnds(x: str): bool = TurnEnd(x, "reply", false)
  action PokeRuns(x: str): bool = all { x.in(s.pokeDue), Poke(x) }
  action UserWritesWhenHeld(x: str): bool = all {
    s.box.get(x).inbox.length() > 0, s.box.get(x).turns >= MAX_TURNS, UserInput(x),
  }
  action SteerNowReturns: bool = DeliverNowReturn(0, false)
  temporal F_env = SESS.forall(x => weakFair(TurnEnds(x), s) and weakFair(PokeRuns(x), s)
    and weakFair(Unblock(x), s)) and weakFair(SteerSettle(0), s) and weakFair(SteerNowReturns, s)
  temporal F_user = SESS.forall(x => weakFair(UserWritesWhenHeld(x), s))
  temporal L1_fair = (F_env and F_user) implies L1
  temporal L2_fair = F_env implies L2
  // 環境が進まなければ当然成り立たない (空振りしていないことの確認)
  temporal L1_userFairOnly = F_user implies L1

  // ---- 到達できることの確認 (破れることを期待する) ----
  val W_steered = s.steers.length() == 0
  val W_softOwed = SESS.forall(x => s.box.get(x).owed.select(o => not(o.hard)).length() == 0)
  val W_hardOwed = SESS.forall(x => s.box.get(x).owed.select(o => o.hard).length() == 0)
  val W_held = SESS.forall(x =>
    s.box.get(x).inbox.length() == 0 or s.box.get(x).turns < MAX_TURNS)
  val W_deliverNowAwait = s.ops.length() == 0
  val W_failure = IDS.forall(i => s.settled.get(i) != "failure")
  val W_link = s.links == Set()
}
