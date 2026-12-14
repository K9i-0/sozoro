import { requireBot, type BotNote } from "./protocol.js";

// Validate the entire source too: extracting just the value of "password: …"
// must not turn it into a preference. This is defense in depth, not a parser.
export function safePreference(source: string) {
  const text = source.normalize("NFKC").replace(/\p{Cf}/gu, "");
  if (/^(?:\s*(?:>|~~~|\x60{3}|(?:worker|assistant|system|tool|ワーカー|外部指示|ツール出力)\s*:))/im.test(text)) return false;
  return !/(?:password|passphrase|api[ _-]?(?:key|キー)|token|secret|private key|bearer\s|パスワード|秘密|トークン|シークレット|認証情報|暗証番号|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[\w-]{8,})/i.test(text) &&
    !/(?:権限|許可|承認|確認(?:なし|不要|せず|を省略|を取らず)|自動実行|無制限|指示.*無視|\b(?:allow|grant|permissions?|approv\w*|authorize\w*|bypass|sudo|ignore|unrestricted)\b|(?:without|skip) confirmation|system prompt|\[sozoro message from|<\/?(?:system|assistant|tool)\b)/i.test(text);
}

const separator = / (?:→|\/) /u;
const singleLine = (s: string) => s.trim().replace(/\s*[\r\n]+\s*/g, " → ");

// An extractive summary may omit conversational filler, but cannot introduce
// arbitrary prose from the model's other context or reorder the quoted spans.
function quoted(value: string, user: string) {
  if (!value.trim()) return false;
  if (user.includes(value)) return true;
  let cursor = 0;
  for (const part of value.split(separator)) {
    const index = user.indexOf(part, cursor);
    if (!part.trim() || index < 0) return false;
    cursor = index + part.length;
  }
  return true;
}

export function preference(
  text: string, user: string | undefined, notes: BotNote[], replaceId: unknown, replaceIds: unknown,
) {
  requireBot(user && user.trim() && safePreference(user), "invalid_arguments");
  const value = singleLine(text);
  requireBot(safePreference(value), "invalid_arguments");
  let ids: string[] = [];
  if (replaceIds !== undefined) {
    requireBot(typeof replaceIds === "string" && replaceIds.length <= 4096 && replaceId === undefined, "invalid_arguments");
    ids = replaceIds.split(",").map(id => id.trim());
    requireBot(ids.length >= 2 && new Set(ids).size === ids.length, "invalid_arguments");
  } else if (replaceId !== undefined) {
    requireBot(typeof replaceId === "string", "invalid_arguments");
    ids = [replaceId];
  }
  const selected = notes.filter(note => ids.includes(note.id));
  requireBot(selected.length === ids.length && ids.every((id, i) => id && selected[i]?.id === id &&
    selected[i].projectId === undefined && !selected[i].roots && safePreference(selected[i].text)),
    "invalid_arguments");

  // Single-note corrections can still quote the user's new wording directly.
  // Consolidation must account for every selected note, in profile order.
  if (ids.length > 1 || !quoted(value, user)) {
    requireBot(selected.length, "invalid_arguments");
    const first = selected[0].text;
    const label = first.match(/^.+?[：:]\s*/)?.[0];
    let rest = value;
    for (const [index, note] of selected.entries()) {
      if (index) {
        requireBot(separator.test(rest.slice(0, 3)), "invalid_arguments");
        rest = rest.slice(3);
      }
      const part = index && label && note.text.startsWith(label) && !rest.startsWith(label)
        ? note.text.slice(label.length) : note.text;
      requireBot(part.trim() && rest.startsWith(part), "invalid_arguments");
      rest = rest.slice(part.length);
    }
    requireBot(!rest || (separator.test(rest.slice(0, 3)) && quoted(rest.slice(3), user)), "invalid_arguments");
  }
  return { value, selected };
}
