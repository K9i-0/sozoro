// -*- mode: Bluespec; -*-
// 接尾辞なし = セッション 3 個 (C は別プロジェクト)・送信 4 通・記録あり (ランダム実行と再生用)
// _s        = セッション 2 個・送信 3 通・記録なし (TLC の全探索・活性用)

module cur {
  import sessmsg(M1 = false, M2 = false, M3 = false, M4 = false,
    SESS = Set("A", "B", "C"), FOREIGN = Set("C"), ASYNC = Set("B"),
    OUTCOMES = Set("reply", "failure"), MAX_SENDS = 4, MAX_BLOCKS = 2, MAX_NOW = -1, MAX_REJECTS = -1, LOG = true).* from "./sessmsg"
}
module m1 {
  import sessmsg(M1 = true, M2 = false, M3 = false, M4 = false,
    SESS = Set("A", "B", "C"), FOREIGN = Set("C"), ASYNC = Set("B"),
    OUTCOMES = Set("reply", "failure"), MAX_SENDS = 4, MAX_BLOCKS = 2, MAX_NOW = -1, MAX_REJECTS = -1, LOG = true).* from "./sessmsg"
}
module m2 {
  import sessmsg(M1 = false, M2 = true, M3 = false, M4 = false,
    SESS = Set("A", "B", "C"), FOREIGN = Set("C"), ASYNC = Set("B"),
    OUTCOMES = Set("reply", "failure"), MAX_SENDS = 4, MAX_BLOCKS = 2, MAX_NOW = -1, MAX_REJECTS = -1, LOG = true).* from "./sessmsg"
}
module m3 {
  import sessmsg(M1 = false, M2 = false, M3 = true, M4 = false,
    SESS = Set("A", "B", "C"), FOREIGN = Set("C"), ASYNC = Set("B"),
    OUTCOMES = Set("reply", "failure"), MAX_SENDS = 4, MAX_BLOCKS = 2, MAX_NOW = -1, MAX_REJECTS = -1, LOG = true).* from "./sessmsg"
}
module m4 {
  import sessmsg(M1 = false, M2 = false, M3 = false, M4 = true,
    SESS = Set("A", "B", "C"), FOREIGN = Set("C"), ASYNC = Set("B"),
    OUTCOMES = Set("reply", "failure"), MAX_SENDS = 4, MAX_BLOCKS = 2, MAX_NOW = -1, MAX_REJECTS = -1, LOG = true).* from "./sessmsg"
}

module cur_s {
  import sessmsg(M1 = false, M2 = false, M3 = false, M4 = false,
    SESS = Set("A", "B"), FOREIGN = Set(), ASYNC = Set("B"),
    OUTCOMES = Set("reply"), MAX_SENDS = 3, MAX_BLOCKS = 1, MAX_NOW = -1, MAX_REJECTS = -1, LOG = false).* from "./sessmsg"
}
module m1_s {
  import sessmsg(M1 = true, M2 = false, M3 = false, M4 = false,
    SESS = Set("A", "B"), FOREIGN = Set(), ASYNC = Set("B"),
    OUTCOMES = Set("reply"), MAX_SENDS = 3, MAX_BLOCKS = 1, MAX_NOW = -1, MAX_REJECTS = -1, LOG = false).* from "./sessmsg"
}
module m2_s {
  import sessmsg(M1 = false, M2 = true, M3 = false, M4 = false,
    SESS = Set("A", "B"), FOREIGN = Set(), ASYNC = Set("B"),
    OUTCOMES = Set("reply"), MAX_SENDS = 3, MAX_BLOCKS = 1, MAX_NOW = -1, MAX_REJECTS = -1, LOG = false).* from "./sessmsg"
}
module m3_s {
  import sessmsg(M1 = false, M2 = false, M3 = true, M4 = false,
    SESS = Set("A", "B"), FOREIGN = Set(), ASYNC = Set("B"),
    OUTCOMES = Set("reply"), MAX_SENDS = 3, MAX_BLOCKS = 1, MAX_NOW = -1, MAX_REJECTS = -1, LOG = false).* from "./sessmsg"
}
module m4_s {
  import sessmsg(M1 = false, M2 = false, M3 = false, M4 = true,
    SESS = Set("A", "B"), FOREIGN = Set(), ASYNC = Set("B"),
    OUTCOMES = Set("reply"), MAX_SENDS = 3, MAX_BLOCKS = 1, MAX_NOW = -1, MAX_REJECTS = -1, LOG = false).* from "./sessmsg"
}

// 活性用: 送信 2 通 (TLC の活性の検査は全探索より重い)、今すぐ送信とステアの拒否は 2 回まで
// (失敗する「今すぐ送信」や拒否が永久に続くと、メッセージは渡らないまま回り続ける)
module cur_l {
  import sessmsg(M1 = false, M2 = false, M3 = false, M4 = false,
    SESS = Set("A", "B"), FOREIGN = Set(), ASYNC = Set("B"),
    OUTCOMES = Set("reply"), MAX_SENDS = 2, MAX_BLOCKS = 1, MAX_NOW = 2, MAX_REJECTS = 2, LOG = false).* from "./sessmsg"
}
