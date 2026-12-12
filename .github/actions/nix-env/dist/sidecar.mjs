import { createRequire as __createRequire } from 'node:module'; const require = __createRequire(import.meta.url);

// src/sidecar.ts
import { chmod, mkdir, rename, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { dirname } from "node:path";
import { pathToFileURL } from "node:url";
var ACTIVITY = {
  COPY_PATH: 100,
  FILE_TRANSFER: 101,
  BUILD: 105,
  SUBSTITUTE: 108,
  QUERY_PATH_INFO: 109,
  POST_BUILD_HOOK: 110,
  FETCH_TREE: 112
};
var RESULT = {
  PROGRESS: 105,
  SET_EXPECTED: 106
};
var DRV_IN_MSG_RE = /'(\/nix\/store\/[^']+\.drv)'/;
var STORE_PATH_IN_MSG_RE = /'(\/nix\/store\/[^']+)'/g;
var HASH_MISMATCH_RE = /hash mismatch in fixed-output derivation '([^']+)':[\s\S]*?specified:\s*(\S+)[\s\S]*?got:\s*(\S+)/;
var NETRC_REFRESH_MS = 18e4;
var NETRC_RETRY_MS = 15e3;
var asString = (value) => typeof value === "string" ? value : "";
var asNumber = (value) => typeof value === "number" && Number.isFinite(value) ? value : 0;
var hostOf = (value) => {
  const raw = asString(value);
  if (!raw) return "unknown";
  try {
    return new URL(raw).host || "unknown";
  } catch {
    return "unknown";
  }
};
var percentile = (samples, p) => {
  if (samples.length === 0) return 0;
  const sorted = [...samples].sort((a, b) => a - b);
  const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil(sorted.length * p) - 1));
  return Math.round(sorted[idx] ?? 0);
};
var parseNixRecord = (line) => {
  const trimmed = line.trim();
  const payload = trimmed.startsWith("@nix ") ? trimmed.slice(5) : trimmed;
  const parse = JSON.parse;
  return parse(payload, (key, value, ctx) => (key === "id" || key === "parent") && ctx?.source ? ctx.source : value);
};
var createTelemetryState = () => ({
  active: /* @__PURE__ */ new Map(),
  hostHits: /* @__PURE__ */ new Map(),
  hostBytes: /* @__PURE__ */ new Map(),
  hostNarinfoMs: /* @__PURE__ */ new Map(),
  allNarinfoMs: [],
  builds: [],
  hashMismatches: [],
  substitutedPaths: /* @__PURE__ */ new Set(),
  failedStorePaths: /* @__PURE__ */ new Set(),
  failedDrvs: /* @__PURE__ */ new Set(),
  downloadBytes: 0
});
var findAncestorSubstitute = (state, startKey) => {
  let cursor = startKey;
  for (let depth = 0; cursor !== void 0 && depth < 16; depth += 1) {
    const node = state.active.get(cursor);
    if (!node) return void 0;
    if (node.type === ACTIVITY.SUBSTITUTE) return node;
    cursor = node.parentKey;
  }
  return void 0;
};
var addMapNumber = (map, key, delta) => {
  map.set(key, (map.get(key) ?? 0) + delta);
};
var pushMapSample = (map, key, value) => {
  const list = map.get(key);
  if (list) {
    list.push(value);
  } else {
    map.set(key, [value]);
  }
};
var ingestRecord = (state, connId, record, nowMs = Date.now()) => {
  const fields = record.fields ?? [];
  const key = record.id !== void 0 ? `${connId}:${record.id}` : void 0;
  if (record.action === "start" && key !== void 0 && record.type !== void 0) {
    const parentKey = record.parent !== void 0 && record.parent !== "0" ? `${connId}:${record.parent}` : void 0;
    const type = record.type;
    const host = type === ACTIVITY.FILE_TRANSFER ? hostOf(fields[0]) : type === ACTIVITY.SUBSTITUTE || type === ACTIVITY.QUERY_PATH_INFO ? hostOf(fields[1]) : "unknown";
    state.active.set(key, {
      type,
      parentKey,
      startMs: nowMs,
      host,
      storePath: type === ACTIVITY.SUBSTITUTE ? asString(fields[0]) : "",
      drv: type === ACTIVITY.BUILD ? asString(fields[0]) : "",
      maxBytes: 0,
      confirmed: false
    });
    return;
  }
  if (record.action === "result" && key !== void 0 && record.type === RESULT.PROGRESS) {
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
  if (record.action === "stop" && key !== void 0) {
    const activity = state.active.get(key);
    state.active.delete(key);
    if (!activity) return;
    if (activity.type === ACTIVITY.FILE_TRANSFER) {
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
    if (activity.type === ACTIVITY.SUBSTITUTE) {
      if (activity.confirmed && activity.storePath !== "" && !state.failedStorePaths.has(activity.storePath)) {
        addMapNumber(state.hostHits, activity.host, 1);
        state.substitutedPaths.add(activity.storePath);
      }
      return;
    }
    if (activity.type === ACTIVITY.QUERY_PATH_INFO) {
      const elapsed = Math.max(0, nowMs - activity.startMs);
      pushMapSample(state.hostNarinfoMs, activity.host, elapsed);
      state.allNarinfoMs.push(elapsed);
      return;
    }
    if (activity.type === ACTIVITY.BUILD && activity.drv !== "") {
      state.builds.push({
        drv: activity.drv,
        status: state.failedDrvs.has(activity.drv) ? "failed" : "ok",
        ms: Math.max(0, nowMs - activity.startMs)
      });
    }
    return;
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
          got: hashMatch[3]
        });
      }
    }
  }
};
var finalizeTelemetry = (state) => {
  const hosts = /* @__PURE__ */ new Set([...state.hostHits.keys(), ...state.hostBytes.keys(), ...state.hostNarinfoMs.keys()]);
  const substituters = Object.fromEntries(
    [...hosts].sort().map((host) => {
      const samples = state.hostNarinfoMs.get(host) ?? [];
      return [
        host,
        {
          hits: state.hostHits.get(host) ?? 0,
          bytes: state.hostBytes.get(host) ?? 0,
          p50_ms: percentile(samples, 0.5),
          p90_ms: percentile(samples, 0.9)
        }
      ];
    })
  );
  return {
    substituters,
    download_bytes: state.downloadBytes,
    narinfo_p50_ms: percentile(state.allNarinfoMs, 0.5),
    narinfo_p90_ms: percentile(state.allNarinfoMs, 0.9),
    builds: state.builds,
    hash_mismatches: state.hashMismatches,
    substituted_paths: [...state.substitutedPaths].sort()
  };
};
var atomicWriteFile = async (path, content, mode) => {
  await mkdir(dirname(path), { recursive: true });
  const tmp = `${path}.tmp.${process.pid}.${Date.now()}`;
  await writeFile(tmp, content, { encoding: "utf8", mode });
  await chmod(tmp, mode);
  await rename(tmp, path);
};
var fetchOidcJwt = async (audience) => {
  const reqUrl = process.env.ACTIONS_ID_TOKEN_REQUEST_URL;
  const reqToken = process.env.ACTIONS_ID_TOKEN_REQUEST_TOKEN;
  if (!reqUrl || !reqToken) {
    throw new Error("GitHub OIDC environment variables are unavailable");
  }
  const url = new URL(reqUrl);
  url.searchParams.set("audience", audience);
  const res = await fetch(url, {
    headers: { Authorization: `Bearer ${reqToken}`, Accept: "application/json" },
    signal: AbortSignal.timeout(1e4)
  });
  if (!res.ok) {
    throw new Error(`OIDC token request failed with HTTP ${res.status}`);
  }
  const body = await res.json();
  if (!body.value) {
    throw new Error("OIDC token response omitted value");
  }
  return body.value;
};
var writeOidcNetrc = async (netrcPath, host, audience) => {
  const token = await fetchOidcJwt(audience);
  await atomicWriteFile(netrcPath, `machine ${host}
login oidc
password ${token}
`, 384);
};
var runSidecar = async () => {
  const rawConfig = process.env.NIX_ENV_SIDECAR_CONFIG;
  if (!rawConfig) {
    throw new Error("Missing NIX_ENV_SIDECAR_CONFIG");
  }
  const config = JSON.parse(rawConfig);
  const state = createTelemetryState();
  let connCounter = 0;
  let refreshTimer;
  let shuttingDown = false;
  await mkdir(dirname(config.socketPath), { recursive: true });
  await rm(config.socketPath, { force: true });
  const server = createServer((socket) => {
    const connId = ++connCounter;
    let buffer = "";
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => {
      buffer += chunk;
      const lines = buffer.split("\n");
      buffer = lines.pop() ?? "";
      for (const line of lines) {
        if (!line.trim()) continue;
        try {
          ingestRecord(state, connId, parseNixRecord(line));
        } catch {
        }
      }
    });
    socket.on("end", () => {
      if (buffer.trim()) {
        try {
          ingestRecord(state, connId, parseNixRecord(buffer));
        } catch {
        }
      }
    });
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(config.socketPath, () => {
      server.off("error", reject);
      resolve();
    });
  });
  await chmod(config.socketPath, 438);
  const scheduleNetrcRefresh = (delayMs) => {
    if (shuttingDown || !config.netrcPath || !config.netrcHost || !config.oidcAudience) return;
    refreshTimer = setTimeout(async () => {
      try {
        await writeOidcNetrc(config.netrcPath, config.netrcHost, config.oidcAudience);
        scheduleNetrcRefresh(NETRC_REFRESH_MS);
      } catch {
        scheduleNetrcRefresh(NETRC_RETRY_MS);
      }
    }, delayMs);
  };
  if (config.netrcPath && config.netrcHost && config.oidcAudience) {
    await writeOidcNetrc(config.netrcPath, config.netrcHost, config.oidcAudience);
    scheduleNetrcRefresh(NETRC_REFRESH_MS);
  }
  await atomicWriteFile(config.readyFile, `${process.pid}
`, 384);
  const shutdown = async () => {
    if (shuttingDown) return;
    shuttingDown = true;
    if (refreshTimer) clearTimeout(refreshTimer);
    await new Promise((resolve) => server.close(() => resolve()));
    await atomicWriteFile(config.rawTelemetryFile, `${JSON.stringify(finalizeTelemetry(state))}
`, 420);
    process.exit(0);
  };
  process.once("SIGTERM", () => void shutdown());
  process.once("SIGINT", () => void shutdown());
};
if (process.argv[1] !== void 0 && import.meta.url === pathToFileURL(process.argv[1]).href) {
  void runSidecar();
}
export {
  ACTIVITY,
  RESULT,
  createTelemetryState,
  finalizeTelemetry,
  ingestRecord,
  parseNixRecord,
  percentile
};
