import { createInterface } from "node:readline/promises";
import { callLocalAdmin } from "./qr-command.js";

interface WaitingDevice {
  deviceName?: string;
  address?: string;
}

function describe(device: WaitingDevice): string {
  return `${device.deviceName || "Unknown device"} (${device.address || "unknown address"})`;
}

async function askForCode(): Promise<string> {
  const prompt = createInterface({
    input: process.stdin,
    output: process.stdout,
  });
  try {
    return await prompt.question("Code shown on the device: ");
  } finally {
    prompt.close();
  }
}

/**
 * `sozoro-bridge approve [<code>]`: let the device that shows [code] connect.
 *
 * The code is never printed here. Typing it from the device is the check that
 * nobody sits between the device and this Bridge.
 */
export async function runApproveCommand(
  port: number,
  code = "",
  ask: () => Promise<string> = askForCode,
): Promise<number> {
  let list: Awaited<ReturnType<typeof callLocalAdmin>>;
  try {
    list = await callLocalAdmin(port, "GET", "/admin/pairing/requests");
  } catch {
    console.error(
      `ERROR: No Bridge is responding on port ${port}. Start it first, or pass --port <port>.`,
    );
    return 1;
  }
  const error = {
    403: "The running Bridge rejected the pairing secret. Run this command as the user that runs the Bridge.",
    404: "The running Bridge is too old for this command. Restart it with the latest version and try again.",
    409: "This Bridge has no API key to share, so there is nothing to approve.",
  }[list.status];
  if (error || list.status !== 200) {
    console.error(
      `ERROR: ${error ?? `The running Bridge refused the request (HTTP ${list.status}).`}`,
    );
    return 1;
  }

  const waiting = (
    Array.isArray(list.body.requests) ? list.body.requests : []
  ) as WaitingDevice[];
  if (waiting.length === 0) {
    console.error(
      "ERROR: No device is waiting. Open the connection link in Sozoro first; it then shows a code.",
    );
    return 1;
  }
  let typed = code;
  if (!typed) {
    console.log("Waiting to connect:");
    for (const device of waiting) console.log(`  ${describe(device)}`);
    typed = await ask();
  }
  const digits = typed.replace(/[\s-]/g, "");
  if (!/^\d{6}$/.test(digits)) {
    console.error("ERROR: The code has 6 digits.");
    return 1;
  }

  const result = await callLocalAdmin(port, "POST", "/admin/pairing/approve", {
    code: digits,
  });
  if (result.status !== 200) {
    console.error(
      "ERROR: No waiting device shows this code. Check it and try again. If it is right, something between the device and this machine may be altering the connection: do not enter the API key there.",
    );
    return 1;
  }
  console.log(`Connected: ${describe((result.body.device ?? {}) as WaitingDevice)}`);
  return 0;
}
