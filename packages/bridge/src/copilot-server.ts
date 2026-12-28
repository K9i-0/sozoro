import { tmpdir } from "node:os";
import type { Readable } from "node:stream";
import { AcpRpcClient, StdioAcpTransport, type AcpTransport } from "./acp-transport.js";
import { copilotBin, copilotEnv } from "./copilot-cli.js";

type JsonObject = Record<string, unknown>;

const REQUEST_TIMEOUT_MS = 15_000;
const HEADER_END = "\r\n\r\n";

/** Like a language server: every message follows a header with its length in bytes. */
class HeaderFramedTransport extends StdioAcpTransport {
  protected override read(output: Readable): void {
    let buffer = Buffer.alloc(0);
    output.on("data", (chunk: Buffer) => {
      buffer = Buffer.concat([buffer, chunk]);
      for (;;) {
        const headerEnd = buffer.indexOf(HEADER_END);
        if (headerEnd < 0) return;
        const start = headerEnd + HEADER_END.length;
        const header = buffer.toString("latin1", 0, headerEnd);
        const length = Number(/^content-length: *(\d+)/im.exec(header)?.[1] ?? 0);
        if (buffer.length < start + length) return;
        const body = buffer.toString("utf8", start, start + length);
        buffer = buffer.subarray(start + length);
        this.receive(body);
      }
    });
  }

  protected override frame(message: string): string {
    return `Content-Length: ${Buffer.byteLength(message)}${HEADER_END}${message}`;
  }
}

export function createCopilotServerTransport(): AcpTransport {
  return new HeaderFramedTransport({
    command: copilotBin(),
    args: ["--headless", "--no-auto-update", "--stdio"],
    env: copilotEnv(process.env),
  });
}

export interface CopilotServerOptions {
  createTransport?: () => AcpTransport;
  timeoutMs?: number;
}

/**
 * Asks the CLI something that ACP has no method for. This is the interface
 * GitHub's Copilot SDK uses, limited here to methods its documentation
 * describes. None of them may send a prompt: that would spend AI credits.
 */
export async function copilotServerRequest(
  method: "account.getQuota" | "session.delete",
  params: JsonObject,
  options: CopilotServerOptions = {},
): Promise<JsonObject> {
  const transport = (options.createTransport ?? createCopilotServerTransport)();
  const rpc = new AcpRpcClient(transport, { agentName: "GitHub Copilot" });
  // A transport error also closes the client, which rejects its requests.
  transport.on("error", () => {});
  try {
    transport.start(tmpdir());
    return await rpc.request(method, params, options.timeoutMs ?? REQUEST_TIMEOUT_MS);
  } finally {
    rpc.stop();
  }
}
