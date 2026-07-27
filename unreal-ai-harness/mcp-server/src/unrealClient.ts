import net from "node:net";
import { randomUUID } from "node:crypto";

export type BridgeRequest = {
  id: string;
  method: string;
  paramsJson: string;
};

export type BridgeResponse = {
  id: string;
  ok: boolean;
  error: string;
  resultJson: string;
};

export type UnrealClientOptions = {
  host?: string;
  port?: number;
  connectTimeoutMs?: number;
  requestTimeoutMs?: number;
};

/**
 * Reconnecting TCP client talking length-prefixed JSON to the Unreal Editor bridge.
 */
export class UnrealClient {
  private readonly host: string;
  private readonly port: number;
  private readonly connectTimeoutMs: number;
  private readonly requestTimeoutMs: number;
  private socket: net.Socket | null = null;
  private buffer = Buffer.alloc(0);
  private pending = new Map<
    string,
    {
      resolve: (r: BridgeResponse) => void;
      reject: (e: Error) => void;
      timer: NodeJS.Timeout;
    }
  >();
  private connecting: Promise<void> | null = null;

  constructor(opts: UnrealClientOptions = {}) {
    this.host = opts.host ?? process.env.UNREAL_HARNESS_HOST ?? "127.0.0.1";
    this.port = opts.port ?? Number(process.env.UNREAL_HARNESS_PORT ?? 8788);
    this.connectTimeoutMs = opts.connectTimeoutMs ?? 3000;
    this.requestTimeoutMs = opts.requestTimeoutMs ?? 180_000;
  }

  get address(): string {
    return `${this.host}:${this.port}`;
  }

  async ensureConnected(): Promise<void> {
    if (this.socket && !this.socket.destroyed) return;
    if (this.connecting) return this.connecting;

    this.connecting = new Promise<void>((resolve, reject) => {
      const socket = net.createConnection({ host: this.host, port: this.port });
      const timer = setTimeout(() => {
        socket.destroy();
        this.connecting = null;
        reject(
          new Error(
            `Cannot connect to Unreal AI Harness at ${this.address}. Is the Unreal Editor open with AIHarness installed?`,
          ),
        );
      }, this.connectTimeoutMs);

      socket.once("connect", () => {
        clearTimeout(timer);
        socket.setNoDelay(true);
        this.socket = socket;
        this.buffer = Buffer.alloc(0);
        this.connecting = null;

        socket.on("data", (chunk) => this.onData(chunk));
        socket.on("close", () => this.onClose());
        socket.on("error", () => this.onClose());
        resolve();
      });

      socket.once("error", (err) => {
        clearTimeout(timer);
        this.connecting = null;
        reject(
          new Error(
            `Unreal harness connection error (${this.address}): ${err.message}`,
          ),
        );
      });
    });

    return this.connecting;
  }

  async request(
    method: string,
    params: Record<string, unknown> = {},
    timeoutMs?: number,
  ): Promise<BridgeResponse> {
    await this.ensureConnected();
    const id = randomUUID();
    const req: BridgeRequest = {
      id,
      method,
      paramsJson: JSON.stringify(params ?? {}),
    };

    return new Promise<BridgeResponse>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(
          new Error(
            `Unreal request '${method}' timed out after ${timeoutMs ?? this.requestTimeoutMs}ms`,
          ),
        );
      }, timeoutMs ?? this.requestTimeoutMs);

      this.pending.set(id, { resolve, reject, timer });

      try {
        this.writeFrame(JSON.stringify(req));
      } catch (err) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(err instanceof Error ? err : new Error(String(err)));
      }
    });
  }

  async call<T = Record<string, unknown>>(
    method: string,
    params: Record<string, unknown> = {},
    timeoutMs?: number,
  ): Promise<T> {
    const res = await this.request(method, params, timeoutMs);
    if (!res.ok) {
      throw new Error(res.error || `Unreal method '${method}' failed`);
    }
    try {
      return JSON.parse(res.resultJson || "{}") as T;
    } catch {
      throw new Error(`Invalid JSON from Unreal for '${method}': ${res.resultJson}`);
    }
  }

  close(): void {
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(new Error("Unreal client closed"));
    }
    this.pending.clear();
    this.socket?.destroy();
    this.socket = null;
  }

  private writeFrame(json: string): void {
    if (!this.socket || this.socket.destroyed) {
      throw new Error("Not connected to Unreal");
    }
    const body = Buffer.from(json, "utf8");
    const header = Buffer.alloc(4);
    header.writeUInt32BE(body.length, 0);
    this.socket.write(Buffer.concat([header, body]));
  }

  private onData(chunk: Buffer): void {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    while (this.buffer.length >= 4) {
      const len = this.buffer.readUInt32BE(0);
      if (this.buffer.length < 4 + len) break;
      const body = this.buffer.subarray(4, 4 + len);
      this.buffer = this.buffer.subarray(4 + len);
      try {
        const res = JSON.parse(body.toString("utf8")) as BridgeResponse;
        const pending = this.pending.get(res.id);
        if (pending) {
          clearTimeout(pending.timer);
          this.pending.delete(res.id);
          pending.resolve(res);
        }
      } catch {
        // ignore malformed frame
      }
    }
  }

  private onClose(): void {
    this.socket = null;
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(new Error("Connection to Unreal closed"));
    }
    this.pending.clear();
  }
}
