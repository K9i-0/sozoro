import { describe, expect, it } from "vitest";
import {
  BRIDGE_PACKAGE_NAME,
  BRIDGE_STABLE_PACKAGE_SPEC,
  BRIDGE_STABLE_SETUP_COMMAND,
  LEGACY_BRIDGE_PACKAGE_NAME,
  legacyPackageDeprecationNotice,
  usesLegacyBridgePackage,
  usesUnboundedBridgeLatest,
} from "./distribution.js";

describe("Bridge distribution channel", () => {
  it("pins persistent services to the current major", () => {
    expect(BRIDGE_STABLE_PACKAGE_SPEC).toBe("sozoro-bridge@1");
  });

  it("detects an unbounded latest service", () => {
    expect(
      usesUnboundedBridgeLatest(
        "exec npx --yes @ccpocket/bridge@latest",
      ),
    ).toBe(true);
    expect(
      usesUnboundedBridgeLatest("exec npx --yes @ccpocket/bridge@1"),
    ).toBe(false);
  });

  it("detects an unbounded latest service under the Sozoro name", () => {
    expect(
      usesUnboundedBridgeLatest("exec npx --yes sozoro-bridge@latest"),
    ).toBe(true);
    expect(
      usesUnboundedBridgeLatest("exec npx --yes sozoro-bridge@1"),
    ).toBe(false);
  });

  it.each([
    "npx --yes sozoro-bridge@latest setup",
    "ExecStart='npx' 'sozoro-bridge@latest'",
    "<string>sozoro-bridge@latest</string>",
    "npx --yes @ccpocket/bridge@latest setup",
    "npx --yes @ccpocket/bridge@latest\n",
    "ExecStart='npx' '@ccpocket/bridge@latest'",
    'args = ["--yes", "@ccpocket/bridge@latest"]',
    "<string>@ccpocket/bridge@latest</string>",
  ])("detects latest at the end of a token: %j", (contents) => {
    expect(usesUnboundedBridgeLatest(contents)).toBe(true);
  });

  it.each([
    "npx --yes @ccpocket/bridge@latest-1",
    "npx --yes @ccpocket/bridge@latestish setup",
    "npx --yes sozoro-bridge@latest-1",
    "npx --yes @other/bridge@latest",
    "",
  ])("ignores other specs that merely start with latest: %j", (contents) => {
    expect(usesUnboundedBridgeLatest(contents)).toBe(false);
  });

  it.each([
    "exec npx --yes @ccpocket/bridge@1",
    "ExecStart=/bin/bash -lc 'exec npx --yes @ccpocket/bridge@1'",
    "ExecStart='npx' '@ccpocket/bridge@latest'",
    "<string>exec npx --yes @ccpocket/bridge@1</string>",
    "<string>@ccpocket/bridge</string>",
    "@ccpocket/bridge",
  ])("detects legacy package references: %j", (contents) => {
    expect(usesLegacyBridgePackage(contents)).toBe(true);
  });

  it.each([
    "exec npx --yes sozoro-bridge@1",
    "ExecStart=/bin/bash -lc 'exec npx --yes sozoro-bridge@1'",
    "<string>exec npx --yes sozoro-bridge@1</string>",
    "npx --yes @ccpocket/bridge-extra@1",
    "foo@ccpocket/bridge@1",
    "",
  ])("ignores non-legacy package references: %j", (contents) => {
    expect(usesLegacyBridgePackage(contents)).toBe(false);
  });

  it("returns a deprecation notice only for the legacy package name", () => {
    expect(legacyPackageDeprecationNotice(BRIDGE_PACKAGE_NAME)).toBeNull();
    expect(legacyPackageDeprecationNotice("other-package")).toBeNull();
    const notice = legacyPackageDeprecationNotice(LEGACY_BRIDGE_PACKAGE_NAME);
    expect(notice).toContain("@ccpocket/bridge");
    expect(notice).toContain("sozoro-bridge");
    expect(notice).toContain(BRIDGE_STABLE_SETUP_COMMAND);
  });

  it("builds the setup command from the pinned spec", () => {
    expect(BRIDGE_STABLE_SETUP_COMMAND).toBe("npx --yes sozoro-bridge@1 setup");
  });
});
