export const BRIDGE_STABLE_MAJOR = 1;
export const BRIDGE_PACKAGE_NAME = "sozoro-bridge";
export const LEGACY_BRIDGE_PACKAGE_NAME = "@ccpocket/bridge";
export const BRIDGE_STABLE_PACKAGE_SPEC =
  `${BRIDGE_PACKAGE_NAME}@${BRIDGE_STABLE_MAJOR}`;
export const BRIDGE_STABLE_SETUP_COMMAND =
  `npx --yes ${BRIDGE_STABLE_PACKAGE_SPEC} setup`;

export function usesUnboundedBridgeLatest(contents: string): boolean {
  return /(?:@ccpocket\/bridge|sozoro-bridge)@latest(?:\s|['"<]|$)/.test(contents);
}

export function usesLegacyBridgePackage(contents: string): boolean {
  return /(?:^|[\s'"<>])@ccpocket\/bridge(?:@|\s|['"<>]|$)/.test(contents);
}

export function legacyPackageDeprecationNotice(
  packageName: string,
): string | null {
  if (packageName !== LEGACY_BRIDGE_PACKAGE_NAME) return null;
  return `[bridge] ${LEGACY_BRIDGE_PACKAGE_NAME} is deprecated and will stop receiving updates in a future release. Migrate to ${BRIDGE_PACKAGE_NAME} (e.g. \`${BRIDGE_STABLE_SETUP_COMMAND}\`).`;
}
