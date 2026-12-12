import { chmod, mkdir, rename, rm, writeFile } from "node:fs/promises";
import { createServer, type Server } from "node:net";
import { dirname } from "node:path";
import { pathToFileURL } from "node:url";

// --- [TYPES] ----------------------------------------------------------------------------

export type NixLogRecord = Readonly<{
    action?: string;
    id?: string;
    parent?: string;
    type?: number;
    fields?: readonly unknown[];
    level?: number;
    msg?: string;
}>;

export interface SubstituterStats {
    readonly hits: number;
    readonly bytes: number;
    readonly p50_ms: number;
    readonly p90_ms: number;
}

export interface BuildRecord {
    readonly drv: string;
    readonly status: "ok" | "failed";
    readonly ms: number;
}

export interface HashMismatchRecord {
    readonly drv: string;
    readonly specified: string;
    readonly got: string;
}

export interface SidecarOutput {
    readonly substituters: Readonly<Record<string, SubstituterStats>>;
    readonly download_bytes: number;
    readonly narinfo_p50_ms: number;
    readonly narinfo_p90_ms: number;
    readonly builds: readonly BuildRecord[];
    readonly hash_mismatches: readonly HashMismatchRecord[];
    readonly substituted_paths: readonly string[];
}

export interface SidecarConfig {
    readonly socketPath: string;
    readonly rawTelemetryFile: string;
    readonly readyFile: string;
    readonly netrcPath: string;
    readonly netrcHost: string;
    readonly oidcAudience: string;
}

interface ActiveActivity {
    readonly type: number;
    readonly parentKey: string | undefined;
    readonly startMs: number;
    readonly host: string;
    readonly storePath: string;
    readonly drv: string;
    maxBytes: number;
    confirmed: boolean;
}

export interface TelemetryState {
    readonly active: Map<string, ActiveActivity>;
    readonly hostHits: Map<string, number>;
    readonly hostBytes: Map<string, number>;
    readonly hostNarinfoMs: Map<string, number[]>;
    readonly allNarinfoMs: number[];
    readonly builds: BuildRecord[];
    readonly hashMismatches: HashMismatchRecord[];
    readonly substitutedPaths: Set<string>;
    readonly failedStorePaths: Set<string>;
    readonly failedDrvs: Set<string>;
    downloadBytes: number;
}

// --- [CONSTANTS] ------------------------------------------------------------------------

// Verified Nix 2.36.0 src/libutil/include/nix/util/logging.hh enum IDs
export const ACTIVITY = {
    COPY_PATH: 100,
    FILE_TRANSFER: 101,
    BUILD: 105,
    SUBSTITUTE: 108,
    QUERY_PATH_INFO: 109,
    POST_BUILD_HOOK: 110,
    FETCH_TREE: 112,
} as const;

export const RESULT = {
    PROGRESS: 105,
    SET_EXPECTED: 106,
} as const;

const HOST_FIELD_BY_ACTIVITY: Readonly<Record<number, number>> = {
    [ACTIVITY.FILE_TRANSFER]: 0,
    [ACTIVITY.SUBSTITUTE]: 1,
    [ACTIVITY.QUERY_PATH_INFO]: 1,
};

const DRV_IN_MSG_RE = /'(\/nix\/store\/[^']+\.drv)'/;
const STORE_PATH_IN_MSG_RE = /'(\/nix\/store\/[^']+)'/g;
const HASH_MISMATCH_RE = /hash mismatch in fixed-output derivation '([^']+)':[\s\S]*?specified:\s*(\S+)[\s\S]*?got:\s*(\S+)/;
const NETRC_REFRESH_MS = 180_000;
const NETRC_RETRY_MS = 15_000;

// --- [OPERATIONS] -----------------------------------------------------------------------

const asString = (value: unknown): string => (typeof value === "string" ? value : "");

const asNumber = (value: unknown): number => (typeof value === "number" && Number.isFinite(value) ? value : 0);

const hostOf = (value: unknown): string => {
    const raw = asString(value);
    if (!raw) return "unknown";
    try {
        return new URL(raw).host || "unknown";
    } catch {
        return "unknown";
    }
};

export const percentile = (samples: readonly number[], p: number): number => {
    if (samples.length === 0) return 0;
    const sorted = [...samples].sort((a, b) => a - b);
    const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil(sorted.length * p) - 1));
    return Math.round(sorted[idx] ?? 0);
};

type JsonParseWithContext = (text: string, reviver?: (key: string, value: unknown, context?: { readonly source?: string }) => unknown) => unknown;

// Preserves 64-bit ActivityId (logging.cc:217 overflows Number.MAX_SAFE_INTEGER when pid >= 2^21)
export const parseNixRecord = (line: string): NixLogRecord => {
    const trimmed = line.trim();
    const payload = trimmed.startsWith("@nix ") ? trimmed.slice(5) : trimmed;
    const parse = JSON.parse as JsonParseWithContext;
    return parse(payload, (key, value, ctx) => ((key === "id" || key === "parent") && ctx?.source ? ctx.source : value)) as NixLogRecord;
};

export const createTelemetryState = (): TelemetryState => ({
    active: new Map(),
    hostHits: new Map(),
    hostBytes: new Map(),
    hostNarinfoMs: new Map(),
    allNarinfoMs: [],
    builds: [],
    hashMismatches: [],
    substitutedPaths: new Set(),
    failedStorePaths: new Set(),
    failedDrvs: new Set(),
    downloadBytes: 0,
});

const findAncestorSubstitute = (state: TelemetryState, startKey: string | undefined): ActiveActivity | undefined => {
    let cursor = startKey;
    for (let depth = 0; cursor !== undefined && depth < 16; depth += 1) {
        const node = state.active.get(cursor);
        if (!node) return undefined;
        if (node.type === ACTIVITY.SUBSTITUTE) return node;
        cursor = node.parentKey;
    }
    return undefined;
};

const addMapNumber = (map: Map<string, number>, key: string, delta: number): void => {
    map.set(key, (map.get(key) ?? 0) + delta);
};

const pushMapSample = (map: Map<string, number[]>, key: string, value: number): void => {
    const list = map.get(key);
    if (list) {
        list.push(value);
    } else {
        map.set(key, [value]);
    }
};

export const ingestRecord = (state: TelemetryState, connId: number, record: NixLogRecord, nowMs: number = Date.now()): void => {
    const fields = record.fields ?? [];
    const key = record.id !== undefined ? `${connId}:${record.id}` : undefined;

    if (record.action === "start" && key !== undefined && record.type !== undefined) {
        const parentKey = record.parent !== undefined && record.parent !== "0" ? `${connId}:${record.parent}` : undefined;
        const type = record.type;
        const hostField = HOST_FIELD_BY_ACTIVITY[type];
        const host = hostField !== undefined ? hostOf(fields[hostField]) : "unknown";
        state.active.set(key, {
            type,
            parentKey,
            startMs: nowMs,
            host,
            storePath: type === ACTIVITY.SUBSTITUTE ? asString(fields[0]) : "",
            drv: type === ACTIVITY.BUILD ? asString(fields[0]) : "",
            maxBytes: 0,
            confirmed: false,
        });
        return;
    }

    if (record.action === "result" && key !== undefined && record.type === RESULT.PROGRESS) {
        const activity = state.active.get(key);
        if (!activity) return;
        const done = asNumber(fields[0]);
        const expected = asNumber(fields[1]);
        if (activity.type === ACTIVITY.FILE_TRANSFER) {
            activity.maxBytes = Math.max(activity.maxBytes, done);
        } else if (activity.type === ACTIVITY.COPY_PATH && expected > 0 && done === expected) {
            const sub = findAncestorSubstitute(state, activity.parentKey);
            if (sub) sub.confirmed = true;
        }
        return;
    }

    if (record.action === "stop" && key !== undefined) {
        const activity = state.active.get(key);
        state.active.delete(key);
        if (!activity) return;

        switch (activity.type) {
            case ACTIVITY.FILE_TRANSFER: {
                if (activity.maxBytes > 0) {
                    addMapNumber(state.hostBytes, activity.host, activity.maxBytes);
                    state.downloadBytes += activity.maxBytes;
                }
                const sub = findAncestorSubstitute(state, activity.parentKey);
                if (sub && sub.storePath !== "" && !state.failedStorePaths.has(sub.storePath)) {
                    sub.confirmed = true;
                }
                return;
            }
            case ACTIVITY.SUBSTITUTE: {
                if (activity.confirmed && activity.storePath !== "" && !state.failedStorePaths.has(activity.storePath)) {
                    addMapNumber(state.hostHits, activity.host, 1);
                    state.substitutedPaths.add(activity.storePath);
                }
                return;
            }
            case ACTIVITY.QUERY_PATH_INFO: {
                const elapsed = Math.max(0, nowMs - activity.startMs);
                pushMapSample(state.hostNarinfoMs, activity.host, elapsed);
                state.allNarinfoMs.push(elapsed);
                return;
            }
            case ACTIVITY.BUILD: {
                if (activity.drv !== "") {
                    state.builds.push({
                        drv: activity.drv,
                        status: state.failedDrvs.has(activity.drv) ? "failed" : "ok",
                        ms: Math.max(0, nowMs - activity.startMs),
                    });
                }
                return;
            }
            default:
                return;
        }
    }

    if (record.action === "msg") {
        const level = record.level ?? 3;
        const msg = record.msg ?? "";
        if (level <= 1) {
            for (const match of msg.matchAll(STORE_PATH_IN_MSG_RE)) {
                if (match[1]) state.failedStorePaths.add(match[1]);
            }
        }
        if (level === 0) {
            const drvMatch = DRV_IN_MSG_RE.exec(msg);
            if (drvMatch?.[1]) {
                const failedDrv = drvMatch[1];
                state.failedDrvs.add(failedDrv);
                for (let idx = 0; idx < state.builds.length; idx += 1) {
                    const entry = state.builds[idx];
                    if (entry && entry.drv === failedDrv && entry.status !== "failed") {
                        state.builds[idx] = { ...entry, status: "failed" };
                    }
                }
            }
            const hashMatch = HASH_MISMATCH_RE.exec(msg);
            if (hashMatch?.[1] && hashMatch[2] && hashMatch[3]) {
                state.hashMismatches.push({
                    drv: hashMatch[1],
                    specified: hashMatch[2],
                    got: hashMatch[3],
                });
            }
        }
    }
};

export const finalizeTelemetry = (state: TelemetryState): SidecarOutput => {
    const hosts = new Set([...state.hostHits.keys(), ...state.hostBytes.keys(), ...state.hostNarinfoMs.keys()]);
    const substituters = Object.fromEntries(
        [...hosts].sort().map((host) => {
            const samples = state.hostNarinfoMs.get(host) ?? [];
            return [
                host,
                {
                    hits: state.hostHits.get(host) ?? 0,
                    bytes: state.hostBytes.get(host) ?? 0,
                    p50_ms: percentile(samples, 0.5),
                    p90_ms: percentile(samples, 0.9),
                },
            ];
        }),
    );

    return {
        substituters,
        download_bytes: state.downloadBytes,
        narinfo_p50_ms: percentile(state.allNarinfoMs, 0.5),
        narinfo_p90_ms: percentile(state.allNarinfoMs, 0.9),
        builds: state.builds,
        hash_mismatches: state.hashMismatches,
        substituted_paths: [...state.substitutedPaths].sort(),
    };
};

// --- [SERVICES] -------------------------------------------------------------------------

export const atomicWriteFile = async (path: string, content: string, mode: number): Promise<void> => {
    await mkdir(dirname(path), { recursive: true });
    const tmp = `${path}.tmp.${process.pid}.${Date.now()}`;
    await writeFile(tmp, content, { encoding: "utf8", mode });
    await chmod(tmp, mode);
    await rename(tmp, path);
};

const fetchOidcJwt = async (audience: string): Promise<string> => {
    const reqUrl = process.env.ACTIONS_ID_TOKEN_REQUEST_URL;
    const reqToken = process.env.ACTIONS_ID_TOKEN_REQUEST_TOKEN;
    if (!reqUrl || !reqToken) {
        throw new Error("GitHub OIDC environment variables are unavailable");
    }
    const url = new URL(reqUrl);
    url.searchParams.set("audience", audience);
    const res = await fetch(url, {
        headers: { Authorization: `Bearer ${reqToken}`, Accept: "application/json" },
        signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) {
        throw new Error(`OIDC token request failed with HTTP ${res.status}`);
    }
    const body = (await res.json()) as { readonly value?: string };
    if (!body.value) {
        throw new Error("OIDC token response omitted value");
    }
    return body.value;
};

const writeOidcNetrc = async (netrcPath: string, host: string, audience: string): Promise<void> => {
    const token = await fetchOidcJwt(audience);
    await atomicWriteFile(netrcPath, `machine ${host}\nlogin oidc\npassword ${token}\n`, 0o600);
};

// --- [COMPOSITION] ----------------------------------------------------------------------

const runSidecar = async (): Promise<void> => {
    const rawConfig = process.env.NIX_ENV_SIDECAR_CONFIG;
    if (!rawConfig) {
        throw new Error("Missing NIX_ENV_SIDECAR_CONFIG");
    }
    const config = JSON.parse(rawConfig) as SidecarConfig;
    const state = createTelemetryState();
    let connCounter = 0;
    let refreshTimer: ReturnType<typeof setTimeout> | undefined;
    let shuttingDown = false;

    await mkdir(dirname(config.socketPath), { recursive: true });
    await rm(config.socketPath, { force: true });

    const server: Server = createServer((socket) => {
        const connId = ++connCounter;
        const tryIngest = (line: string): void => {
            if (!line.trim()) return;
            try {
                ingestRecord(state, connId, parseNixRecord(line));
            } catch {
                // Ignore partial or malformed log frames
            }
        };
        let buffer = "";
        socket.setEncoding("utf8");
        socket.on("data", (chunk: string) => {
            buffer += chunk;
            const lines = buffer.split("\n");
            buffer = lines.pop() ?? "";
            for (const line of lines) tryIngest(line);
        });
        socket.on("end", () => tryIngest(buffer));
    });

    await new Promise<void>((resolve, reject) => {
        server.once("error", reject);
        server.listen(config.socketPath, () => {
            server.off("error", reject);
            resolve();
        });
    });
    await chmod(config.socketPath, 0o666);

    const hasNetrcConfig = Boolean(config.netrcPath && config.netrcHost && config.oidcAudience);
    const scheduleNetrcRefresh = (delayMs: number): void => {
        if (shuttingDown || !hasNetrcConfig) return;
        refreshTimer = setTimeout(async () => {
            try {
                await writeOidcNetrc(config.netrcPath, config.netrcHost, config.oidcAudience);
                scheduleNetrcRefresh(NETRC_REFRESH_MS);
            } catch {
                scheduleNetrcRefresh(NETRC_RETRY_MS);
            }
        }, delayMs);
    };

    if (hasNetrcConfig) {
        await writeOidcNetrc(config.netrcPath, config.netrcHost, config.oidcAudience);
        scheduleNetrcRefresh(NETRC_REFRESH_MS);
    }

    await atomicWriteFile(config.readyFile, `${process.pid}\n`, 0o600);

    const shutdown = async (): Promise<void> => {
        if (shuttingDown) return;
        shuttingDown = true;
        if (refreshTimer) clearTimeout(refreshTimer);
        await new Promise<void>((resolve) => server.close(() => resolve()));
        await atomicWriteFile(config.rawTelemetryFile, `${JSON.stringify(finalizeTelemetry(state))}\n`, 0o644);
        process.exit(0);
    };

    process.once("SIGTERM", () => void shutdown());
    process.once("SIGINT", () => void shutdown());
};

if (process.argv[1] !== undefined && import.meta.url === pathToFileURL(process.argv[1]).href) {
    void runSidecar();
}
