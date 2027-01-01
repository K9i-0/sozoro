import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// The relay function is the only writer of Firestore: it uses the Admin SDK,
// which the rules do not apply to. Any rule that lets a client in bypasses
// the function's token validation, token limit and rate limits.
//
// The rules are not evaluated here (that needs the Firestore emulator); this
// reads the file and checks that it grants nothing.
const rules = readFileSync(
  new URL("../../firestore.rules", import.meta.url),
  "utf8",
).replace(/\/\/.*$/gm, "");

describe("firestore.rules", () => {
  it("denies every document path", () => {
    expect(rules).toMatch(
      /match \/\{document=\*\*\}\s*\{\s*allow read, write: if false;\s*\}/,
    );
  });

  it("grants no client access anywhere", () => {
    const allows = rules.match(/\ballow\b[^;]*;/g) ?? [];

    expect(allows.length).toBeGreaterThan(0);
    for (const allow of allows) {
      expect(allow.replace(/\s+/g, " ")).toMatch(/^allow [a-z, ]+: if false;$/);
    }
  });
});
