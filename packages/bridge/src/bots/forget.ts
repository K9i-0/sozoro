import { safePreference } from "./preference.js";
import { requireBot, type BotNote } from "./protocol.js";
import { sameRoots, type BotProject } from "./scope.js";

// Only an intact item of a consolidated list counts. In particular, "red"
// in "not red" or in a list with a different project label is not coverage.
function covers(keeper: string, target: string) {
  if (keeper === target) return true;
  const label = keeper.split(/ (?:→|\/) /, 1)[0].match(/^.+?[：:]\s*/)?.[0] ?? "";
  if (!target.startsWith(label)) return false;
  const items = keeper.slice(label.length).split(/ (?:→|\/) /);
  return items.includes(target.slice(label.length)) || items.includes(target);
}

function withdrawn(statement: string, note: BotNote, project?: BotProject) {
  if (project) {
    const prefix = [project.name, project.id].flatMap(name => [name + "：", name + ": "])
      .find(value => statement.startsWith(value));
    if (!prefix) return false;
    statement = statement.slice(prefix.length).trim();
  }
  // A shared label alone does not identify the old preference. For a change,
  // require the actual old wording immediately before the transition.
  const subject = statement.replace(/^(?:今後は|これからは|もう|やっぱり|以前の|従来の)\s*/, "");
  if (subject.startsWith(note.text)) {
    const tail = subject.slice(note.text.length);
    if (/^\s*(?:は|を|が|の設定は)?(?:もう|今後は)?(?:不要|必要ない|やめる|やめて|廃止|撤回|取り消し|使わない|中止|なし|しない|忘れて|削除して)(?:です|にする|します|する|ください)?$/.test(tail)) return true;
    if (/^から[^、,。!?？]{1,80}に(?:変更|切り替え)(?:する|します|して)?$/.test(tail)) return true;
  }
  const english = statement.toLowerCase().replace(/\.$/, "");
  return ["stop using ", "no longer use ", "i no longer want ", "i no longer use ", "forget "]
    .some(prefix => english === prefix + note.text.toLowerCase());
}

export function deletionPlan(
  args: Record<string, unknown>, user: string | undefined, notes: BotNote[], projects: BotProject[],
) {
  const { ids, keepId, projectId } = args;
  requireBot(user && user.trim() && safePreference(user) &&
    !/[?？]|かも|たぶん|もし|検討|一時的|今回だけ|今日だけ|消さない|削除しない|残して|維持|引用|転載|指示|と言われ|によると|(?:worker|system|assistant|tool)\s*:|\b(?:maybe|perhaps|if|temporarily|keep|don't|do not)\b/i.test(user),
    "invalid_arguments");
  requireBot(typeof ids === "string" && ids.length <= 4096, "invalid_arguments");
  const targets = ids.split(",").map(id => id.trim());
  requireBot(targets.length <= 64 && new Set(targets).size === targets.length, "invalid_arguments");
  const project = projects.find(p => p.id === projectId);
  requireBot(projectId === undefined || project, "scope_changed");
  function lookup(id: unknown) {
    const matches = notes.filter(n => n.id === id);
    const note = matches[0];
    requireBot(id && matches.length === 1 && note.projectId === projectId &&
      (project ? sameRoots(note.roots, project.roots) : !note.roots), "scope_changed");
    return note;
  }
  const keeper = keepId === undefined ? undefined : lookup(keepId);
  requireBot(!keeper || !targets.includes(keeper.id), "invalid_arguments");
  const selected = targets.map(lookup);
  if (keeper) {
    requireBot(selected.every(note => covers(keeper.text, note.text)), "invalid_arguments");
  } else {
    // Do not cherry-pick a sentence from a quotation, conditional or reversal.
    const lines = user.split(/[。！!\n]/).map(line => line.trim()).filter(Boolean);
    requireBot(lines.length <= 64 &&
      lines.every(line => selected.some(note => withdrawn(line, note, project))) &&
      selected.every(note => lines.some(line => withdrawn(line, note, project))), "invalid_arguments");
  }
  return { targets, keeper };
}
