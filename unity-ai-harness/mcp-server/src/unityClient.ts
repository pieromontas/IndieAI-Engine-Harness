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

type JobResult = { state?: string; responseJson?: string; session?: string };

export type UnityClientOptions = {
  host?: string;
  port?: number;
  connectTimeoutMs?: number;
  requestTimeoutMs?: number;
};

/** The connection dropped while Unity was working on a request. */
export class ConnectionLostError extends Error {}

const RECONNECT_DELAY_MS = 300;
/** How long Unity may stay unreachable while it reloads scripts. */
const RELOAD_GRACE_MS = 120_000;
/** A connection this recent means Unity is probably reloading, not closed. */
const RECENT_CONNECTION_MS = 60_000;

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/**
 * Reconnecting TCP client talking length-prefixed JSON to the Unity Editor bridge.
 */
export class UnityClient {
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
  private lastOpenAt = 0;

  constructor(opts: UnityClientOptions = {}) {
    this.host = opts.host ?? process.env.UNITY_HARNESS_HOST ?? "127.0.0.1";
    this.port = opts.port ?? Number(process.env.UNITY_HARNESS_PORT ?? 8787);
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
          new ConnectionLostError(
            `Cannot connect to Unity AI Harness at ${this.address}. Is the Unity Editor open with the package installed?`,
          ),
        );
      }, this.connectTimeoutMs);

      socket.once("connect", () => {
        clearTimeout(timer);
        socket.setNoDelay(true);
        this.socket = socket;
        this.lastOpenAt = Date.now();
        this.buffer = Buffer.alloc(0);
        this.connecting = null;

        socket.on("data", (chunk) => this.onData(chunk));
        socket.on("close", () => this.onClose(socket));
        socket.on("error", () => this.onClose(socket));
        resolve();
      });

      socket.once("error", (err) => {
        clearTimeout(timer);
        this.connecting = null;
        reject(
          new ConnectionLostError(
            `Unity harness connection error (${this.address}): ${err.message}. Is the Unity Editor open with the package installed, or reloading scripts?`,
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
    id: string = randomUUID(),
  ): Promise<BridgeResponse> {
    await this.ensureConnected();
    const req: BridgeRequest = {
      id,
      method,
      paramsJson: JSON.stringify(params ?? {}),
    };

    return new Promise<BridgeResponse>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Unity request '${method}' timed out after ${timeoutMs ?? this.requestTimeoutMs}ms`));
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
    return this.unwrap<T>(method, await this.request(method, params, timeoutMs));
  }

  /**
   * Like call(), for requests during which Unity may reload its scripts. A reload closes
   * the connection, so reconnect and ask for the result by request id.
   */
  async callAcrossReload<T = Record<string, unknown>>(
    method: string,
    params: Record<string, unknown> = {},
    timeoutMs: number = this.requestTimeoutMs,
  ): Promise<T> {
    const deadline = Date.now() + timeoutMs;
    const id = randomUUID();
    let resent = false;
    let started = false;
    await this.connectOrWaitForReload(deadline);
    const session = await this.editorSession(id);
    try {
      return this.unwrap<T>(method, await this.request(method, params, timeoutMs, id));
    } catch (err) {
      if (!(err instanceof ConnectionLostError)) throw err;
    }

    let lastSeen = Date.now();
    while (Date.now() < deadline) {
      await sleep(RECONNECT_DELAY_MS);
      let res: BridgeResponse;
      try {
        res = await this.request("job_result", { job: id }, 10_000);
        lastSeen = Date.now();
      } catch (err) {
        // Connected but too busy to answer (importing, loading a scene): keep waiting.
        if (!(err instanceof ConnectionLostError)) {
          lastSeen = Date.now();
        } else if (Date.now() - lastSeen > RELOAD_GRACE_MS) {
          throw new Error(
            `Unity stopped answering during '${method}'. Was the Editor closed, or is it showing a dialog?`,
          );
        }
        continue;
      }
      if (!res.ok) {
        throw new Error(
          `Unity reloaded its scripts during '${method}' and the installed com.indieai.harness package is too old to resume. Update the package, or disable Reload Domain in Enter Play Mode Options.`,
        );
      }
      const job = JSON.parse(res.resultJson || "{}") as JobResult;

      if (job.state === "done") {
        return this.unwrap<T>(method, JSON.parse(job.responseJson ?? "{}") as BridgeResponse);
      }
      if (job.state === "running") {
        started = true;
        continue;
      }
      // Never start it again by itself: the request may be what brought the Editor down.
      if (started || (session && job.session !== session)) {
        throw new Error(`Unity was restarted during '${method}', so there is no result.`);
      }

      // Unity never saw the request: it was still queued when the reload began.
      if (resent) throw new Error(`Unity lost the '${method}' request during a script reload.`);
      resent = true;
      try {
        return this.unwrap<T>(
          method,
          await this.request(method, params, Math.max(1, deadline - Date.now()), id),
        );
      } catch (err) {
        if (!(err instanceof ConnectionLostError)) throw err;
      }
    }
    throw new Error(`Unity request '${method}' timed out after ${timeoutMs}ms`);
  }

  /** Fail at once when no Editor is running, but wait when one was there moments ago. */
  private async connectOrWaitForReload(deadline: number): Promise<void> {
    for (;;) {
      try {
        return await this.ensureConnected();
      } catch (err) {
        const recent = Date.now() - this.lastOpenAt < RECENT_CONNECTION_MS;
        if (!recent || Date.now() >= deadline) throw err;
        await sleep(RECONNECT_DELAY_MS);
      }
    }
  }

  /** Id of this run of the Editor, or undefined when an older package does not tell. */
  private async editorSession(jobId: string): Promise<string | undefined> {
    try {
      const res = await this.request("job_result", { job: jobId }, 10_000);
      return res.ok ? (JSON.parse(res.resultJson || "{}") as JobResult).session : undefined;
    } catch {
      return undefined; // the request itself will report or outlast the problem
    }
  }

  private unwrap<T>(method: string, res: BridgeResponse): T {
    if (!res.ok) {
      throw new Error(res.error || `Unity method '${method}' failed`);
    }
    try {
      return JSON.parse(res.resultJson || "{}") as T;
    } catch {
      throw new Error(`Invalid JSON from Unity for '${method}': ${res.resultJson}`);
    }
  }

  close(): void {
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(new Error("Unity client closed"));
    }
    this.pending.clear();
    this.socket?.destroy();
    this.socket = null;
  }

  private writeFrame(json: string): void {
    if (!this.socket || this.socket.destroyed) {
      throw new Error("Not connected to Unity");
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

  private onClose(socket: net.Socket): void {
    // A late event from an earlier connection must not drop the current one.
    if (this.socket !== socket) return;
    this.socket = null;
    this.lastOpenAt = Date.now();
    for (const [, p] of this.pending) {
      clearTimeout(p.timer);
      p.reject(new ConnectionLostError("Connection to Unity closed"));
    }
    this.pending.clear();
  }
}
