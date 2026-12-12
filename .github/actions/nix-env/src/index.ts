import * as cache from "@actions/cache";
import * as core from "@actions/core";
import * as exec from "@actions/exec";
import * as tc from "@actions/tool-cache";
import { execFileSync, spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { existsSync, openSync, readdirSync, readFileSync, statfsSync } from "node:fs";
import { chmod, copyFile, mkdir, readdir, rm, writeFile } from "node:fs/promises";
import { homedir, userInfo } from "node:os";
import { basename, dirname, join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { stripVTControlCharacters } from "node:util";
import { atomicWriteFile, type SidecarConfig, type SidecarOutput } from "./sidecar.js";

// --- [TYPES] ----------------------------------------------------------------------------

type NixSystem = "x86_64-linux" | "aarch64-linux" | "aarch64-darwin";
type CacheMode = "none" | "read" | "read-write";
type InstallMode = "auto" | "multi-user" | "single-user" | "skip";
type AuthReadMode = "auto" | "true" | "false";
type UploadMode = "post" | "hook";

type NixConfMap = Readonly<Record<string, string | number | boolean | readonly string[]>>;

interface AssetPin {
    readonly url: string;
    readonly hash?: string;
    readonly sha256?: string;
}

interface VersionsDoc {
    readonly nixVersion: string;
    readonly rustcVersion: string;
    readonly rustOverlayStable: string;
    readonly nixConf: {
        readonly base: NixConfMap;
        readonly strictEval: NixConfMap;
    };
    readonly niks3: {
        readonly version: string;
        readonly assets: Readonly<Record<NixSystem, AssetPin>>;
    };
    readonly nixInstaller: Readonly<Record<NixSystem, AssetPin>>;
    readonly nixTarballs: Readonly<Partial<Record<NixSystem, AssetPin>>>;
}

export interface CacheDiscoveryConfig {
    readonly substituter_url: string;
    readonly public_keys: readonly string[];
    readonly oidc_audience?: string;
}

export interface PathInfoEntry {
    readonly narSize?: number;
    readonly signatures?: readonly string[];
}

export interface NixTelemetry extends Omit<SidecarOutput, "substituted_paths"> {
    readonly nix_version: string;
    readonly pushed_count: number;
    readonly pushed_bytes: number;
    readonly push_seconds: number;
    readonly peak_rss_bytes: number;
    readonly free_bytes: number;
}

export interface SessionConfOptions {
    readonly cacheUrl: string;
    readonly cachePublicKeys: readonly string[];
    readonly authRead: boolean;
    readonly hasOidc: boolean;
    readonly netrcPath: string;
    readonly socketPath: string;
    readonly upload: boolean;
    readonly uploadMode: UploadMode;
    readonly hookWrapper: string;
    readonly strictEval: boolean;
    readonly strictEvalSettings: NixConfMap;
    readonly extraConf: string;
}

export interface RenderedTelemetry {
    readonly markdown: string;
    readonly annotations: readonly string[];
}

// --- [CONSTANTS] ------------------------------------------------------------------------

const EPHEMERAL_ENV = /^(TMPDIR|TEMP|TMP|NIX_BUILD_TOP|SHLVL|PWD|OLDPWD|_|IN_NIX_SHELL|SHELL)$/;
const MAX_SUMMARY_BYTES = 900_000;
const PATH_INFO_CHUNK = 250;
const HOOK_DRAIN_MAX_MS = 310_000;
const HOOK_HEARTBEAT_MS = 30_000;
const CACHE_CONFIG_RETRY_MS = [1_000, 2_000, 4_000] as const;
const DEV_SHELL_RETRY_MS = [15_000, 30_000] as const;
const NIX_DEFAULT_BIN = "/nix/var/nix/profiles/default/bin";
const IEC_UNITS = [
    ["GiB", 1024 ** 3],
    ["MiB", 1024 ** 2],
    ["KiB", 1024],
] as const;
const SYSTEM_BY_HOST: Readonly<Record<string, NixSystem>> = {
    "darwin/arm64": "aarch64-darwin",
    "linux/x64": "x86_64-linux",
    "linux/arm64": "aarch64-linux",
};
const ALIGN_SHIFT: Readonly<Record<":-" | ":-:" | "-:", number>> = {
    ":-": 0,
    ":-:": 0.5,
    "-:": 1,
};

// --- [OPERATIONS] -----------------------------------------------------------------------

const loadVersions = (): VersionsDoc => JSON.parse(readFileSync(new URL("../versions.json", import.meta.url), "utf8")) as VersionsDoc;

const nixSystem = (): NixSystem => {
    const key = `${process.platform}/${process.arch}`;
    const sys = SYSTEM_BY_HOST[key];
    if (!sys) throw new Error(`Unsupported platform: ${key}`);
    return sys;
};

const formatConfValue = (value: string | number | boolean | readonly string[]): string => (Array.isArray(value) ? value.join(" ") : String(value));

const formatConfMap = (settings: NixConfMap): readonly string[] =>
    Object.entries(settings)
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([key, value]) => `${key} = ${formatConfValue(value)}`);

const shortStoreName = (storePath: string): string => {
    const base = basename(storePath);
    return base.length > 33 ? base.slice(33) : base;
};

const formatIec = (bytes: number): string => {
    const match = IEC_UNITS.find(([, factor]) => bytes >= factor);
    return match ? `${(bytes / match[1]).toFixed(1)} ${match[0]}` : `${Math.round(bytes)} B`;
};

const formatDuration = (seconds: number): string => {
    const rounded = Math.round(seconds);
    if (rounded >= 3600) return `${Math.floor(rounded / 3600)}h ${Math.floor((rounded % 3600) / 60)}m`;
    if (rounded >= 60) return `${Math.floor(rounded / 60)}m ${rounded % 60}s`;
    return `${rounded}s`;
};

const formatTable = (headers: readonly string[], aligns: readonly (":-" | ":-:" | "-:")[], rows: readonly (readonly string[])[]): string => {
    const allRows = [headers, ...rows];
    const widths = headers.map((header, col) => Math.max(header.length, aligns[col]?.length ?? 2, ...allRows.map((r) => (r[col] ?? "").length)));
    const pad = (cell: string, width: number, align: ":-" | ":-:" | "-:"): string => {
        const safe = cell.replaceAll("|", "\\|");
        const gap = Math.max(0, width - safe.length);
        const left = Math.floor(gap * ALIGN_SHIFT[align]);
        return `${" ".repeat(left)}${safe}${" ".repeat(gap - left)}`;
    };
    const renderRule = (align: ":-" | ":-:" | "-:", width: number): string => {
        const dashes = "-".repeat(Math.max(1, width - (align === ":-:" ? 2 : 1)));
        return align === ":-:" ? `:${dashes}:` : align === "-:" ? `${dashes}:` : `:${dashes}`;
    };
    const renderLine = (cols: readonly string[]): string => `| ${cols.join(" | ")} |`;
    return [
        renderLine(headers.map((h, i) => pad(h, widths[i] ?? h.length, aligns[i] ?? ":-"))),
        renderLine(aligns.map((a, i) => renderRule(a, widths[i] ?? 2))),
        ...rows.map((r) => renderLine(headers.map((_, i) => pad(r[i] ?? "", widths[i] ?? 0, aligns[i] ?? ":-")))),
    ].join("\n");
};

const shortSocketPath = (workDir: string, name: string): string => {
    const candidate = join(workDir, name);
    const limit = process.platform === "darwin" ? 103 : 107;
    if (Buffer.byteLength(candidate, "utf8") <= limit) return candidate;
    return join("/tmp", `nx-${randomBytes(6).toString("hex")}-${name}`);
};

export const parsePathInfoJson = (raw: string): Readonly<Record<string, PathInfoEntry>> => {
    const parsed = JSON.parse(raw) as {
        readonly storeDir?: string;
        readonly info?: Readonly<Record<string, PathInfoEntry>>;
    };
    const storeDir = (parsed.storeDir ?? "/nix/store").replace(/\/+$/, "");
    return Object.fromEntries(Object.entries(parsed.info ?? {}).map(([key, value]) => [key.startsWith("/") ? key : `${storeDir}/${key}`, value]));
};

export const filterLocalOnlyPaths = (
    candidatePaths: readonly string[],
    pathInfo: Readonly<Record<string, PathInfoEntry>>,
    substitutedPaths: ReadonlySet<string> = new Set(),
): readonly string[] =>
    candidatePaths.filter(
        (path) =>
            !path.endsWith(".drv") &&
            !path.endsWith(".lock") &&
            !substitutedPaths.has(path) &&
            !(pathInfo[path]?.signatures ?? []).some((sig) => sig.startsWith("cache.nixos.org-1:")),
    );

export const buildSessionNixConf = (opts: SessionConfOptions): string => {
    const canReadPrivateCache = !opts.authRead || opts.hasOidc;
    const lines = [
        ...(opts.cacheUrl !== "" && canReadPrivateCache
            ? [
                  `extra-substituters = ${opts.cacheUrl}`,
                  ...(opts.cachePublicKeys.length > 0 ? [`extra-trusted-public-keys = ${opts.cachePublicKeys.join(" ")}`] : []),
              ]
            : []),
        ...(opts.socketPath !== "" ? [`json-log-path = ${opts.socketPath}`] : []),
        ...(opts.authRead && opts.hasOidc && opts.netrcPath !== "" ? [`netrc-file = ${opts.netrcPath}`] : []),
        ...(opts.upload && opts.uploadMode === "hook" && opts.hookWrapper !== "" ? [`post-build-hook = ${opts.hookWrapper}`] : []),
        ...(opts.strictEval ? formatConfMap(opts.strictEvalSettings) : []),
        ...(opts.extraConf.trim() !== "" ? [opts.extraConf.trim()] : []),
    ];
    return lines.length > 0 ? `${lines.join("\n")}\n` : "";
};

export const buildNiks3PushArgs = (opts: {
    readonly serverUrl: string;
    readonly authTokenScript: string;
    readonly stdin?: boolean;
    readonly pinName?: string;
    readonly path?: string;
}): string[] => [
    "push",
    "--server-url",
    opts.serverUrl,
    "--auth-token-script",
    opts.authTokenScript,
    ...(opts.pinName ? ["--pin", opts.pinName] : []),
    ...(opts.stdin ? ["--stdin"] : []),
    ...(opts.path ? [opts.path] : []),
];

export const buildNiks3HookServeArgs = (opts: {
    readonly serverUrl: string;
    readonly authTokenScript: string;
    readonly socketPath: string;
    readonly dbPath: string;
}): string[] => [
    "serve",
    "--server-url",
    opts.serverUrl,
    "--auth-token-script",
    opts.authTokenScript,
    "--socket",
    opts.socketPath,
    "--db-path",
    opts.dbPath,
    "--idle-exit-timeout",
    "0",
    "--drain-timeout",
    "5m",
];

export const checkpointSqlite = (dbPath: string): void => {
    using db = new DatabaseSync(dbPath);
    db.exec("PRAGMA wal_checkpoint(TRUNCATE);");
};

export const isAlive = (pid: number): boolean => {
    if (!Number.isInteger(pid) || pid <= 0) return false;
    try {
        process.kill(pid, 0);
    } catch {
        return false;
    }
    if (process.platform === "linux") {
        try {
            const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
            const closeIdx = stat.lastIndexOf(")");
            if (closeIdx !== -1 && stat.slice(closeIdx + 2, closeIdx + 3) === "Z") {
                return false;
            }
        } catch {
            return false;
        }
    }
    return true;
};

export const renderNixTelemetry = (telemetry: NixTelemetry, failureLogs: Readonly<Record<string, string>> = {}): RenderedTelemetry => {
    const annotations = telemetry.hash_mismatches.map(
        (m) => `::error title=Hash mismatch (${shortStoreName(m.drv)})::specified ${m.specified}, got ${m.got}`,
    );

    const overviewRows: (readonly string[])[] = [
        ["[01]", "`nix`", `\`${telemetry.nix_version || "unknown"}\``],
        [
            "[02]",
            "Downloads",
            `\`${formatIec(telemetry.download_bytes)}\` (narinfo p50 \`${telemetry.narinfo_p50_ms}ms\`, p90 \`${telemetry.narinfo_p90_ms}ms\`)`,
        ],
        ["[03]", "Builds", `\`${telemetry.builds.length}\` total (\`${telemetry.builds.filter((b) => b.status === "failed").length}\` failed)`],
        [
            "[04]",
            "Uploads",
            `\`${telemetry.pushed_count}\` paths (\`${formatIec(telemetry.pushed_bytes)}\` in \`${formatDuration(telemetry.push_seconds)}\`)`,
        ],
        ["[05]", "Resources", `peak RSS \`${formatIec(telemetry.peak_rss_bytes)}\`, \`/nix\` free \`${formatIec(telemetry.free_bytes)}\``],
    ];

    const sections: string[] = ["### [NIX_TELEMETRY]", "", formatTable(["[INDEX]", "[METRIC]", "[VALUE]"], [":-:", ":-", ":-"], overviewRows)];

    const subEntries = Object.entries(telemetry.substituters).sort(([, a], [, b]) => b.hits - a.hits || b.bytes - a.bytes);
    if (subEntries.length > 0) {
        sections.push(
            "",
            formatTable(
                ["[INDEX]", "[SUBSTITUTER]", "[HITS]", "[BYTES]", "[P50]", "[P90]"],
                [":-:", ":-", "-:", "-:", "-:", "-:"],
                subEntries.map(([host, stats], i) => [
                    `[${String(i + 1).padStart(2, "0")}]`,
                    `\`${host}\``,
                    String(stats.hits),
                    formatIec(stats.bytes),
                    `${stats.p50_ms}ms`,
                    `${stats.p90_ms}ms`,
                ]),
            ),
        );
    }

    const failedBuilds = [...new Set(telemetry.builds.filter((b) => b.status === "failed").map((b) => b.drv))];
    const slowBuilds = [...telemetry.builds].sort((a, b) => b.ms - a.ms).slice(0, 10);
    if (slowBuilds.length > 0) {
        sections.push(
            "",
            formatTable(
                ["[INDEX]", "[DERIVATION]", "[STATUS]", "[DURATION]"],
                [":-:", ":-", ":-", "-:"],
                slowBuilds.map((b, i) => [
                    `[${String(i + 1).padStart(2, "0")}]`,
                    `\`${shortStoreName(b.drv)}\``,
                    `\`${b.status}\``,
                    formatDuration(b.ms / 1000),
                ]),
            ),
        );
    }

    let markdown = sections.join("\n");
    for (const drv of failedBuilds) {
        const rawLog = failureLogs[drv];
        if (!rawLog) continue;
        const clean = stripVTControlCharacters(rawLog).trim();
        const prefix = `\n\n<details>\n<summary>Failure log: <code>${shortStoreName(drv)}</code></summary>\n\n\`\`\`text\n`;
        const suffix = "\n```\n\n</details>";
        const remaining =
            MAX_SUMMARY_BYTES - Buffer.byteLength(markdown, "utf8") - Buffer.byteLength(prefix, "utf8") - Buffer.byteLength(suffix, "utf8");
        if (remaining <= 64) break;
        const body =
            Buffer.byteLength(clean, "utf8") <= remaining
                ? clean
                : `${Buffer.from(clean, "utf8")
                      .subarray(0, remaining - 32)
                      .toString("utf8")}\n...[truncated]`;
        markdown += `${prefix}${body}${suffix}`;
    }

    if (Buffer.byteLength(markdown, "utf8") > MAX_SUMMARY_BYTES) {
        markdown = Buffer.from(markdown, "utf8").subarray(0, MAX_SUMMARY_BYTES).toString("utf8");
    }

    return { markdown, annotations };
};

// --- [SERVICES] -------------------------------------------------------------------------

const waitForPath = async (target: string, timeoutMs: number, intervalMs = 100): Promise<boolean> => {
    const deadline = Date.now() + timeoutMs;
    while (!existsSync(target) && Date.now() < deadline) {
        await delay(intervalMs);
    }
    return existsSync(target);
};

const verifyFileSha256 = (filePath: string, expected: string): void => {
    const buf = readFileSync(filePath);
    const actual = expected.startsWith("sha256-")
        ? `sha256-${createHash("sha256").update(buf).digest("base64")}`
        : createHash("sha256").update(buf).digest("hex");
    if (actual !== expected) {
        throw new Error(`SHA-256 mismatch for ${filePath}: expected ${expected}, got ${actual}`);
    }
};

const cachedToolFile = async (toolName: string, version: string, fileName: string, spec: AssetPin, mode?: number): Promise<string> => {
    let cachedDir = tc.find(toolName, version);
    if (!cachedDir) {
        const downloaded = await tc.downloadTool(spec.url);
        const expected = spec.hash ?? spec.sha256;
        if (expected) verifyFileSha256(downloaded, expected);
        if (mode !== undefined) await chmod(downloaded, mode);
        cachedDir = await tc.cacheFile(downloaded, fileName, toolName, version);
    }
    return join(cachedDir, fileName);
};

const waitBeforeRetry = async (attempt: number, retryAfterSec?: number): Promise<void> => {
    const backoff = CACHE_CONFIG_RETRY_MS[attempt];
    if (backoff === undefined) return;
    const waitMs = retryAfterSec !== undefined && Number.isFinite(retryAfterSec) && retryAfterSec > 0 ? retryAfterSec * 1000 : backoff;
    await delay(waitMs);
};

const discoverCacheConfig = async (
    serverUrl: string,
    cacheUrlOverride: string,
    cacheKeyOverride: string,
): Promise<{
    readonly cacheUrl: string;
    readonly cachePublicKeys: readonly string[];
    readonly oidcAudience: string;
}> => {
    const cleanServer = serverUrl.replace(/\/+$/, "");
    const endpoint = `${cleanServer}/api/cache-config?issuer=https://token.actions.githubusercontent.com`;
    let lastError: unknown;

    for (let attempt = 0; attempt <= CACHE_CONFIG_RETRY_MS.length; attempt += 1) {
        let retryAfterSec: number | undefined;
        try {
            const res = await fetch(endpoint, {
                headers: { Accept: "application/json" },
                signal: AbortSignal.timeout(10_000),
            });
            if (res.ok) {
                const body = (await res.json()) as CacheDiscoveryConfig;
                return {
                    cacheUrl: cacheUrlOverride || body.substituter_url,
                    cachePublicKeys: cacheKeyOverride ? [cacheKeyOverride] : body.public_keys,
                    oidcAudience: body.oidc_audience ?? serverUrl,
                };
            }
            retryAfterSec = Number(res.headers.get("retry-after") ?? "");
            lastError = new Error(`GET ${endpoint} returned HTTP ${res.status}`);
        } catch (err) {
            lastError = err;
        }
        await waitBeforeRetry(attempt, retryAfterSec);
    }

    if (cacheUrlOverride && cacheKeyOverride) {
        core.warning(`Cache discovery failed (${String(lastError)}); using explicit cache-url/cache-public-key overrides`);
        return {
            cacheUrl: cacheUrlOverride,
            cachePublicKeys: [cacheKeyOverride],
            oidcAudience: serverUrl,
        };
    }

    throw new Error(`Failed to discover cache config from ${endpoint} and no overrides were provided: ${String(lastError)}`);
};

const probeAuthRead = async (cacheUrl: string, mode: AuthReadMode): Promise<boolean> => {
    if (mode === "true") return true;
    if (mode === "false" || cacheUrl === "") return false;
    const base = cacheUrl.split("?")[0]?.replace(/\/+$/, "") ?? "";
    const res = await fetch(`${base}/nix-cache-info`, {
        method: "HEAD",
        signal: AbortSignal.timeout(5_000),
    });
    if (res.status === 401 || res.status === 403) return true;
    if (res.status === 200) return false;
    throw new Error(`HEAD ${base}/nix-cache-info returned unexpected HTTP ${res.status}`);
};

const findOnPath = (binary: string): string =>
    [...(process.env.PATH ?? "").split(":"), NIX_DEFAULT_BIN, join(homedir(), ".nix-profile/bin")]
        .filter(Boolean)
        .map((dir) => join(dir, binary))
        .find((candidate) => existsSync(candidate)) ?? "";

const isSystemdActive = (): boolean => {
    if (process.platform !== "linux" || !existsSync("/run/systemd/system")) return false;
    try {
        const out = execFileSync("systemctl", ["is-system-running"], {
            encoding: "utf8",
            stdio: ["ignore", "pipe", "ignore"],
        }).trim();
        return out === "running" || out === "degraded";
    } catch (err) {
        const stdout = (err as { stdout?: string }).stdout?.trim() ?? "";
        return stdout === "running" || stdout === "degraded";
    }
};

const isCgroupV2 = (): boolean => {
    if (process.platform !== "linux") return false;
    try {
        return (
            execFileSync("stat", ["-fc", "%T", "/sys/fs/cgroup"], {
                encoding: "utf8",
                stdio: ["ignore", "pipe", "ignore"],
            }).trim() === "cgroup2fs"
        );
    } catch {
        return false;
    }
};

const buildSystemNixConf = (versions: VersionsDoc, sandbox: boolean, hasKvm: boolean, enableCgroups: boolean): string => {
    const user = userInfo().username;
    const lines = [
        `trusted-users = root ${user}`,
        ...formatConfMap(versions.nixConf.base),
        ...(process.platform === "linux" && hasKvm ? ["extra-system-features = kvm"] : []),
        ...(process.platform === "linux" && enableCgroups
            ? ["extra-experimental-features = auto-allocate-uids cgroups", "auto-allocate-uids = true", "use-cgroups = true"]
            : []),
        ...(process.platform === "darwin" && sandbox ? ["sandbox = relaxed", "ssl-cert-file = /etc/ssl/cert.pem"] : []),
    ];
    return `${lines.join("\n")}\n`;
};

const installMultiUserNix = async (
    sys: NixSystem,
    versions: VersionsDoc,
    sysConfPath: string,
    systemdActive: boolean,
    enableCgroups: boolean,
): Promise<void> => {
    const installerBin = await cachedToolFile(`nix-installer-${sys}`, versions.nixVersion, "nix-installer", versions.nixInstaller[sys], 0o755);
    const platformArg = process.platform === "darwin" ? "macos" : "linux";
    const initArgs = process.platform === "linux" && !systemdActive ? ["--init", "none"] : [];

    await exec.exec(installerBin, ["install", platformArg, "--no-confirm", "--extra-conf", sysConfPath, ...initArgs]);

    if (process.platform === "linux" && enableCgroups) {
        await exec.exec("sudo", ["mkdir", "-p", "/etc/systemd/system/nix-daemon.service.d"]);
        await exec.exec("sudo", ["tee", "/etc/systemd/system/nix-daemon.service.d/delegate.conf"], {
            input: Buffer.from("[Service]\nDelegate=yes\n"),
            silent: true,
        });
        await exec.exec("sudo", ["systemctl", "daemon-reload"]);
        await exec.exec("sudo", ["systemctl", "restart", "nix-daemon"]);
    } else if (process.platform === "linux" && !systemdActive) {
        const daemon = spawn("sudo", [`${NIX_DEFAULT_BIN}/nix-daemon`], {
            detached: true,
            stdio: "ignore",
        });
        daemon.unref();
        await waitForPath("/nix/var/nix/daemon-socket/socket", 5_000);
    }
    core.addPath(NIX_DEFAULT_BIN);
};

const installSingleUserDarwinNix = async (versions: VersionsDoc, sysConfPath: string): Promise<void> => {
    const spec = versions.nixTarballs["aarch64-darwin"];
    if (!spec) throw new Error("Missing aarch64-darwin tarball pin in versions.json");

    const tarballPath = await cachedToolFile("nix-tarball-aarch64-darwin", versions.nixVersion, "nix.tar.xz", spec);

    const user = userInfo().username;
    const nixRoot = "/Users/Shared/nix";
    await exec.exec("sudo", ["mkdir", "-p", nixRoot, "/etc/nix"]);
    await exec.exec("sudo", ["chown", "-R", `${user}:staff`, nixRoot]);
    if (!existsSync("/nix")) {
        const synth = existsSync("/etc/synthetic.conf") ? readFileSync("/etc/synthetic.conf", "utf8") : "";
        if (!/^nix\t/m.test(synth)) {
            await exec.exec("sudo", ["tee", "-a", "/etc/synthetic.conf"], {
                input: Buffer.from(`nix\t${nixRoot}\n`),
                silent: true,
            });
        }
        await exec.exec("sudo", ["/System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util", "-t"]);
    }

    const extractDir = join(process.env.RUNNER_TEMP ?? "/tmp", `nix-unpack-${process.pid}`);
    await mkdir(extractDir, { recursive: true });
    await exec.exec("tar", ["-xJf", tarballPath, "--strip-components=1", "-C", extractDir]);
    await exec.exec("sh", [join(extractDir, "install"), "--no-daemon"]);
    await exec.exec("sudo", ["cp", sysConfPath, "/etc/nix/nix.conf"]);
    await rm(extractDir, { recursive: true, force: true });
    core.addPath(join(homedir(), ".nix-profile/bin"));
};

const ensureNixInstalled = async (installMode: InstallMode, sandbox: boolean, versions: VersionsDoc, workDir: string): Promise<void> => {
    if (installMode === "skip") {
        if (existsSync(NIX_DEFAULT_BIN)) core.addPath(NIX_DEFAULT_BIN);
        return;
    }
    const existing = findOnPath("nix");
    if (installMode === "auto" && existing !== "") {
        core.addPath(dirname(existing));
        return;
    }

    const sys = nixSystem();
    const hasKvm = process.platform === "linux" && existsSync("/dev/kvm");
    if (hasKvm) {
        await exec.exec("sudo", ["chmod", "0666", "/dev/kvm"]);
        if (findOnPath("udevadm") !== "") {
            await exec.exec("sudo", ["udevadm", "trigger", "/dev/kvm"], { ignoreReturnCode: true });
        }
    }

    const systemdActive = isSystemdActive();
    const enableCgroups = process.platform === "linux" && systemdActive && isCgroupV2();
    const sysConfPath = join(workDir, "system-nix.conf");
    await atomicWriteFile(sysConfPath, buildSystemNixConf(versions, sandbox, hasKvm, enableCgroups), 0o644);

    const useSingleUserDarwin = process.platform === "darwin" && (installMode === "single-user" || (installMode === "auto" && !sandbox));

    if (useSingleUserDarwin) {
        try {
            await installSingleUserDarwinNix(versions, sysConfPath);
            return;
        } catch (err) {
            core.warning(`Single-user Darwin Nix install failed (${String(err)}); falling back to multi-user nix-installer`);
        }
    }

    await installMultiUserNix(sys, versions, sysConfPath, systemdActive, enableCgroups);
};

const ensureNiks3 = async (versions: VersionsDoc, cacheMode: CacheMode): Promise<{ readonly niks3Bin: string; readonly niks3HookBin: string }> => {
    const sys = nixSystem();
    const version = versions.niks3.version;
    const asset = versions.niks3.assets[sys];
    const cacheDir = join(homedir(), ".cache/niks3-bin", `${version}-${sys}`);
    const niks3Bin = join(cacheDir, "niks3");
    const niks3HookBin = join(cacheDir, "niks3-hook");
    const cacheKey = `niks3-${version}-${process.platform}-${process.arch}`;

    if (existsSync(niks3Bin) && existsSync(niks3HookBin)) {
        return { niks3Bin, niks3HookBin };
    }

    let cachedToolDir = tc.find("niks3", version);
    if (cachedToolDir && existsSync(join(cachedToolDir, "niks3")) && existsSync(join(cachedToolDir, "niks3-hook"))) {
        return {
            niks3Bin: join(cachedToolDir, "niks3"),
            niks3HookBin: join(cachedToolDir, "niks3-hook"),
        };
    }

    if (cacheMode !== "none") {
        const hit = await cache.restoreCache([cacheDir], cacheKey).catch(() => undefined);
        if (hit && existsSync(niks3Bin) && existsSync(niks3HookBin)) {
            return { niks3Bin, niks3HookBin };
        }
    }

    const archive = await tc.downloadTool(asset.url);
    const expectedHash = asset.hash ?? asset.sha256;
    if (expectedHash) verifyFileSha256(archive, expectedHash);
    const extracted = await tc.extractTar(archive);
    await mkdir(cacheDir, { recursive: true });
    await copyFile(join(extracted, "niks3"), niks3Bin);
    await copyFile(join(extracted, "niks3-hook"), niks3HookBin);
    await chmod(niks3Bin, 0o755);
    await chmod(niks3HookBin, 0o755);
    cachedToolDir = await tc.cacheDir(cacheDir, "niks3", version);

    if (cacheMode === "read-write") {
        await cache.saveCache([cacheDir], cacheKey).catch(() => undefined);
    }

    return {
        niks3Bin: join(cachedToolDir, "niks3"),
        niks3HookBin: join(cachedToolDir, "niks3-hook"),
    };
};

const writeOidcTokenScript = async (scriptPath: string, oidcAudience: string): Promise<string> => {
    const source = [
        `const audience = ${JSON.stringify(oidcAudience)};`,
        "const reqUrl = process.env.ACTIONS_ID_TOKEN_REQUEST_URL;",
        "const reqToken = process.env.ACTIONS_ID_TOKEN_REQUEST_TOKEN;",
        'if (!reqUrl || !reqToken) throw new Error("GitHub OIDC environment unavailable");',
        "const url = new URL(reqUrl);",
        'url.searchParams.set("audience", audience);',
        'const res = await fetch(url, { headers: { Authorization: `Bearer ${reqToken}`, Accept: "application/json" }, signal: AbortSignal.timeout(10000) });',
        "if (!res.ok) throw new Error(`OIDC HTTP ${res.status}`);",
        "const { value: token } = await res.json();",
        "let expMs = Date.now() + 300_000;",
        "try {",
        '  const payload = JSON.parse(Buffer.from(token.split(".")[1], "base64url").toString("utf8"));',
        '  if (typeof payload.exp === "number") expMs = payload.exp * 1000;',
        "} catch {}",
        "process.stdout.write(`${JSON.stringify({ token, expires_at: new Date(expMs).toISOString() })}\\n`);",
        "",
    ].join("\n");
    await atomicWriteFile(scriptPath, source, 0o600);
    return `${process.execPath} ${scriptPath}`;
};

const listStorePaths = (): readonly string[] => {
    if (!existsSync("/nix/store")) return [];
    return readdirSync("/nix/store").map((entry) => `/nix/store/${entry}`);
};

export const queryPathInfoOffline = (paths: readonly string[]): Readonly<Record<string, PathInfoEntry>> => {
    const merged: Record<string, PathInfoEntry> = {};
    for (let i = 0; i < paths.length; i += PATH_INFO_CHUNK) {
        const chunk = paths.slice(i, i + PATH_INFO_CHUNK);
        if (chunk.length === 0) continue;
        try {
            const raw = execFileSync("nix", ["path-info", "--offline", "--json", "--json-format", "2", ...chunk], {
                encoding: "utf8",
                maxBuffer: 64 * 1024 * 1024,
            });
            Object.assign(merged, parsePathInfoJson(raw));
        } catch (err) {
            core.warning(`nix path-info chunk failed: ${String(err)}`);
        }
    }
    return merged;
};

const prepareEvalCacheForSave = async (nixCacheDir: string): Promise<void> => {
    if (!existsSync(nixCacheDir)) return;

    const entries = await readdir(nixCacheDir);
    for (const entry of entries) {
        if (entry.startsWith("binary-cache-v") && entry.includes(".sqlite")) {
            await rm(join(nixCacheDir, entry), { force: true });
        }
    }

    const walkSqlite = async (dir: string): Promise<void> => {
        for (const dirent of await readdir(dir, { withFileTypes: true })) {
            const full = join(dir, dirent.name);
            if (dirent.isDirectory()) {
                await walkSqlite(full);
            } else if (dirent.isFile() && dirent.name.endsWith(".sqlite")) {
                try {
                    checkpointSqlite(full);
                } catch (err) {
                    core.warning(`SQLite checkpoint skipped for ${full}: ${String(err)}`);
                }
            }
        }
    };
    await walkSqlite(nixCacheDir);

    const tarballDir = join(nixCacheDir, "tarball-cache-v2");
    const packDir = join(tarballDir, "objects/pack");
    if (existsSync(packDir)) {
        const packs = readdirSync(packDir).filter((f) => f.endsWith(".pack"));
        if (packs.length > 1) {
            await exec.exec("git", ["-C", tarballDir, "multi-pack-index", "write", "--bitmap"], {
                ignoreReturnCode: true,
            });
            await exec.exec("git", ["-C", tarballDir, "multi-pack-index", "repack"], {
                ignoreReturnCode: true,
            });
            await exec.exec("git", ["-C", tarballDir, "multi-pack-index", "expire"], {
                ignoreReturnCode: true,
            });
        }
    }
};

const readPeakRssBytes = (): number => {
    if (process.platform !== "linux") return 0;
    const candidates: string[] = [];
    try {
        const cg = execFileSync("systemctl", ["show", "-p", "ControlGroup", "--value", "nix-daemon.service"], {
            encoding: "utf8",
            stdio: ["ignore", "pipe", "ignore"],
        }).trim();
        if (cg) candidates.push(`/sys/fs/cgroup${cg}/memory.peak`);
    } catch {
        // Single-user or non-systemd fallback below
    }
    try {
        const selfCg = readFileSync("/proc/self/cgroup", "utf8");
        const line = selfCg.split("\n").find((l) => l.startsWith("0::"));
        if (line) candidates.push(`/sys/fs/cgroup${line.slice(3).trim()}/memory.peak`);
    } catch {
        // Ignore missing /proc/self/cgroup
    }
    for (const file of candidates) {
        if (!existsSync(file)) continue;
        const val = Number(readFileSync(file, "utf8").trim());
        if (Number.isFinite(val) && val > 0) return val;
    }
    return 0;
};

const readNixVersion = (): string => {
    try {
        const parsed = JSON.parse(execFileSync("nix", ["version", "--json"], { encoding: "utf8" })) as { readonly version?: string };
        return parsed.version ?? "";
    } catch {
        return "";
    }
};

const readFreeBytes = (target: string): number => {
    try {
        const stat = statfsSync(target);
        return stat.bavail * stat.bsize;
    } catch {
        return 0;
    }
};

const realizeDevShell = async (devShell: string): Promise<string> => {
    let outPath = "";
    let lastError: unknown;
    for (let attempt = 0; attempt <= DEV_SHELL_RETRY_MS.length; attempt += 1) {
        try {
            const result = await exec.getExecOutput("nix", ["build", devShell, "--no-link", "--print-out-paths"]);
            outPath = result.stdout.trim().split("\n").filter(Boolean).at(-1) ?? "";
            break;
        } catch (err) {
            lastError = err;
            if (attempt < DEV_SHELL_RETRY_MS.length) {
                await delay(DEV_SHELL_RETRY_MS[attempt] ?? 15_000);
            }
        }
    }
    if (!outPath) {
        throw new Error(`Failed to realize dev-shell ${devShell}: ${String(lastError)}`);
    }

    const beforeEnv = { ...process.env };
    const capture = await exec.getExecOutput("nix", [
        "develop",
        devShell,
        "--no-warn-dirty",
        "--command",
        process.execPath,
        "-e",
        "process.stdout.write(JSON.stringify(process.env))",
    ]);
    const afterEnv = JSON.parse(capture.stdout) as Record<string, string>;

    const beforePathSet = new Set((beforeEnv.PATH ?? "").split(":").filter(Boolean));
    const newPathEntries = (afterEnv.PATH ?? "").split(":").filter((segment) => segment !== "" && !beforePathSet.has(segment));
    for (const entry of [...newPathEntries].reverse()) {
        core.addPath(entry);
    }

    for (const [key, value] of Object.entries(afterEnv)) {
        if (key === "PATH" || EPHEMERAL_ENV.test(key)) continue;
        if (key === "CARGO_HOME" && beforeEnv.CARGO_HOME) continue;
        if (beforeEnv[key] !== value) {
            core.exportVariable(key, value);
        }
    }

    return outPath;
};

// --- [MAIN] -----------------------------------------------------------------------------

const runMain = async (): Promise<void> => {
    const versions = loadVersions();
    const installMode = (core.getInput("install") || "auto") as InstallMode;
    const sandbox = core.getInput("sandbox") === "true";
    const strictEval = core.getInput("strict-eval") === "true";
    const devShell = core.getInput("dev-shell").trim();
    const serverUrl = core.getInput("server-url").trim();
    const cacheUrlOverride = core.getInput("cache-url").trim();
    const cacheKeyOverride = core.getInput("cache-public-key").trim();
    const authReadInput = (core.getInput("auth-read") || "auto") as AuthReadMode;
    const githubToken = core.getInput("github-token").trim();
    const upload = core.getInput("upload") === "true";
    const uploadMode = (core.getInput("upload-mode") || "post") as UploadMode;
    const pinName = core.getInput("pin-name").trim();
    const pinOutPath = core.getInput("pin-out-path").trim();
    const evalCache = (core.getInput("eval-cache") || "true") === "true";
    const extraConf = core.getInput("extra-conf");

    const cacheMode = (process.env.ACTIONS_CACHE_MODE ?? "read-write") as CacheMode;
    const hasOidc = Boolean(process.env.ACTIONS_ID_TOKEN_REQUEST_URL);
    const workDir = join(process.env.RUNNER_TEMP ?? "/tmp", "nix-env");
    await mkdir(workDir, { recursive: true });

    // Restore ~/.cache/nix before Nix evaluation
    const nixCacheDir = join(homedir(), ".cache/nix");
    const evalCachePrefix = `nix-eval-v1-${process.platform}-${process.arch}`;
    const evalCacheKey = `${evalCachePrefix}-${process.env.GITHUB_SHA ?? "local"}`;
    let evalCacheHit = false;
    if (evalCache && cacheMode !== "none") {
        const hit = await cache.restoreCache([nixCacheDir], evalCacheKey, [`${evalCachePrefix}-`]).catch(() => undefined);
        evalCacheHit = Boolean(hit);
    }

    // Discover cache configuration and auth requirements
    let cacheUrl = cacheUrlOverride;
    let cachePublicKeys: readonly string[] = cacheKeyOverride ? [cacheKeyOverride] : [];
    let oidcAudience = serverUrl;
    if (serverUrl !== "") {
        const discovered = await discoverCacheConfig(serverUrl, cacheUrlOverride, cacheKeyOverride);
        cacheUrl = discovered.cacheUrl;
        cachePublicKeys = discovered.cachePublicKeys;
        oidcAudience = discovered.oidcAudience;
    }

    const authRead = await probeAuthRead(cacheUrl, authReadInput);
    const useNetrc = authRead && hasOidc && cacheUrl !== "";
    const netrcPath = useNetrc ? join(workDir, "netrc") : "";
    const netrcHost = useNetrc ? new URL(cacheUrl).host : "";

    await ensureNixInstalled(installMode, sandbox, versions, workDir);

    // Prepare niks3 CLI and OIDC token script whenever OIDC + server-url are available
    let niks3Bin = "";
    let niks3HookBin = "";
    let authTokenScript = "";
    if (serverUrl !== "" && hasOidc) {
        const bins = await ensureNiks3(versions, cacheMode);
        niks3Bin = bins.niks3Bin;
        niks3HookBin = bins.niks3HookBin;
        authTokenScript = await writeOidcTokenScript(join(workDir, "fetch-oidc-token.mjs"), oidcAudience);
    }

    const canUpload = upload && hasOidc && serverUrl !== "";

    // Spawn detached JSON-log & netrc refresh sidecar
    const socketPath = shortSocketPath(workDir, "log.sock");
    const rawTelemetryFile = join(workDir, "raw-telemetry.json");
    const telemetryFile = join(workDir, "telemetry.json");
    const readyFile = join(workDir, "sidecar.ready");
    await rm(readyFile, { force: true });

    const sidecarConfig: SidecarConfig = {
        socketPath,
        rawTelemetryFile,
        readyFile,
        netrcPath,
        netrcHost,
        oidcAudience,
    };
    const sidecarScript = fileURLToPath(new URL("./sidecar.mjs", import.meta.url));
    const sidecar = spawn(process.execPath, [sidecarScript], {
        detached: true,
        stdio: "ignore",
        env: { ...process.env, NIX_ENV_SIDECAR_CONFIG: JSON.stringify(sidecarConfig) },
    });
    sidecar.unref();

    if (!(await waitForPath(readyFile, 15_000))) {
        throw new Error("nix-env telemetry sidecar failed to become ready within 15s");
    }

    // Optional post-build-hook upload daemon
    let hookPid = 0;
    let hookSocket = "";
    let hookDb = "";
    let hookWrapper = "";
    let hookLog = "";
    if (canUpload && uploadMode === "hook" && niks3HookBin !== "") {
        hookSocket = shortSocketPath(workDir, "hook.sock");
        hookDb = join(workDir, "hook-queue.db");
        hookWrapper = join(workDir, "post-build-hook.sh");
        hookLog = join(workDir, "hook.log");
        const shQuote = (value: string): string => `'${value.replaceAll("'", "'\\''")}'`;
        await rm(hookSocket, { force: true });
        await atomicWriteFile(hookWrapper, `#!/bin/sh\nexec ${shQuote(niks3HookBin)} send --socket ${shQuote(hookSocket)}\n`, 0o755);
        const logFd = openSync(hookLog, "a");
        const hookDaemon = spawn(
            niks3HookBin,
            buildNiks3HookServeArgs({
                serverUrl,
                authTokenScript,
                socketPath: hookSocket,
                dbPath: hookDb,
            }),
            { detached: true, stdio: ["ignore", logFd, logFd] },
        );
        hookDaemon.unref();
        hookPid = hookDaemon.pid ?? 0;

        if (!(await waitForPath(hookSocket, 5_000))) {
            throw new Error("niks3-hook daemon failed to bind socket within 5s");
        }
    }

    // Write Session Layer tokens.conf (0600) and nix.conf (0644)
    let tokensConfPath = "";
    if (githubToken !== "") {
        const ghHost = new URL(process.env.GITHUB_SERVER_URL ?? "https://github.com").host;
        tokensConfPath = join(workDir, "tokens.conf");
        await atomicWriteFile(tokensConfPath, `access-tokens = ${ghHost}=${githubToken}\n`, 0o600);
    }
    const sessionConfPath = join(workDir, "nix.conf");
    await atomicWriteFile(
        sessionConfPath,
        buildSessionNixConf({
            cacheUrl,
            cachePublicKeys,
            authRead,
            hasOidc,
            netrcPath,
            socketPath,
            upload: canUpload,
            uploadMode,
            hookWrapper,
            strictEval,
            strictEvalSettings: versions.nixConf.strictEval,
            extraConf,
        }),
        0o644,
    );

    const existingUserConfs = (process.env.NIX_USER_CONF_FILES ?? "").split(":").filter(Boolean);
    const joinedUserConfs = [tokensConfPath, sessionConfPath, ...existingUserConfs].filter(Boolean).join(":");
    process.env.NIX_USER_CONF_FILES = joinedUserConfs;
    core.exportVariable("NIX_USER_CONF_FILES", joinedUserConfs);

    // Snapshot /nix/store before dev-shell and job steps
    const storeBeforeFile = join(workDir, "store-before.json");
    await atomicWriteFile(storeBeforeFile, JSON.stringify(listStorePaths()), 0o644);

    // Realize optional dev-shell
    const devShellOutPath = devShell !== "" ? await realizeDevShell(devShell) : "";

    // Emit all outputs in main: (GitHub Actions ignores post: outputs)
    for (const [key, value] of Object.entries({
        "cache-url": cacheUrl,
        "netrc-path": netrcPath,
        "niks3-bin": niks3Bin,
        "auth-token-script": authTokenScript,
        "dev-shell-out-path": devShellOutPath,
        "eval-cache-hit": evalCacheHit,
        "telemetry-json": telemetryFile,
    })) {
        core.setOutput(key, String(value));
    }

    // Persist state for post:
    for (const [key, value] of Object.entries({
        isPost: true,
        sidecarPid: sidecar.pid ?? 0,
        socketPath,
        rawTelemetryFile,
        telemetryFile,
        netrcPath,
        tokensConfPath,
        storeBeforeFile,
        serverUrl,
        niks3Bin,
        authTokenScript,
        upload,
        uploadMode,
        pinName,
        pinOutPath: pinOutPath || devShellOutPath,
        evalCache,
        evalCacheKey,
        hookPid,
        hookSocket,
        hookDb,
        hookWrapper,
        hookLog,
    })) {
        core.saveState(key, String(value));
    }
};

// --- [POST] -----------------------------------------------------------------------------

const sumNarSize = (paths: readonly string[], pathInfo: Readonly<Record<string, PathInfoEntry>>): number =>
    paths.reduce((acc, p) => acc + (pathInfo[p]?.narSize ?? 0), 0);

const runPost = async (): Promise<void> => {
    const sidecarPid = Number(core.getState("sidecarPid") || "0");
    const socketPath = core.getState("socketPath");
    const rawTelemetryFile = core.getState("rawTelemetryFile");
    const telemetryFile = core.getState("telemetryFile");
    const netrcPath = core.getState("netrcPath");
    const tokensConfPath = core.getState("tokensConfPath");
    const storeBeforeFile = core.getState("storeBeforeFile");
    const serverUrl = core.getState("serverUrl");
    const niks3Bin = core.getState("niks3Bin");
    const authTokenScript = core.getState("authTokenScript");
    const upload = core.getState("upload") === "true";
    const uploadMode = (core.getState("uploadMode") || "post") as UploadMode;
    const pinName = core.getState("pinName");
    const pinOutPath = core.getState("pinOutPath");
    const evalCache = core.getState("evalCache") === "true";
    const evalCacheKey = core.getState("evalCacheKey");
    const hookPid = Number(core.getState("hookPid") || "0");
    const hookSocket = core.getState("hookSocket");
    const hookDb = core.getState("hookDb");
    const hookWrapper = core.getState("hookWrapper");
    const hookLog = core.getState("hookLog");
    const hasOidc = Boolean(process.env.ACTIONS_ID_TOKEN_REQUEST_URL);
    const cacheMode = (process.env.ACTIONS_CACHE_MODE ?? "read-write") as CacheMode;

    // Drain telemetry sidecar
    if (sidecarPid > 0) {
        try {
            process.kill(-sidecarPid, "SIGTERM");
        } catch {
            try {
                process.kill(sidecarPid, "SIGTERM");
            } catch {
                // Already exited
            }
        }
        for (let i = 0; i < 20; i += 1) {
            if (!isAlive(sidecarPid) && existsSync(rawTelemetryFile)) break;
            await delay(50);
        }
    }

    const rawTelemetry: SidecarOutput = existsSync(rawTelemetryFile)
        ? (JSON.parse(readFileSync(rawTelemetryFile, "utf8")) as SidecarOutput)
        : {
              substituters: {},
              download_bytes: 0,
              narinfo_p50_ms: 0,
              narinfo_p90_ms: 0,
              builds: [],
              hash_mismatches: [],
              substituted_paths: [],
          };

    const storeBefore = new Set<string>(existsSync(storeBeforeFile) ? (JSON.parse(readFileSync(storeBeforeFile, "utf8")) as string[]) : []);
    const storeAfter = new Set<string>(listStorePaths());
    const substitutedPaths = new Set<string>(rawTelemetry.substituted_paths);
    const candidatePaths = [...storeAfter.difference(storeBefore).difference(substitutedPaths)].filter(
        (p) => !p.endsWith(".drv") && !p.endsWith(".lock"),
    );

    let pushedCount = 0;
    let pushedBytes = 0;
    let pushSeconds = 0;

    if (upload && uploadMode === "hook" && hookPid > 0) {
        const drainStart = Date.now();
        try {
            process.kill(hookPid, "SIGTERM");
        } catch {
            // Already exited
        }
        let lastHeartbeat = drainStart;
        while (isAlive(hookPid) && Date.now() - drainStart < HOOK_DRAIN_MAX_MS) {
            await delay(500);
            if (Date.now() - lastHeartbeat >= HOOK_HEARTBEAT_MS) {
                core.info(`Waiting for niks3-hook drain (${Math.round((Date.now() - drainStart) / 1000)}s)...`);
                lastHeartbeat = Date.now();
            }
        }
        if (isAlive(hookPid)) {
            core.warning("niks3-hook exceeded 310s drain window; terminating");
            try {
                process.kill(hookPid, "SIGKILL");
            } catch {
                // Ignore
            }
            if (hookLog && existsSync(hookLog)) {
                const tail = readFileSync(hookLog, "utf8").slice(-4096);
                core.warning(`niks3-hook log tail:\n${tail}`);
            }
        }
        pushSeconds = (Date.now() - drainStart) / 1000;
        const pathInfo = queryPathInfoOffline(candidatePaths);
        const localPaths = filterLocalOnlyPaths(candidatePaths, pathInfo, substitutedPaths);
        pushedCount = localPaths.length;
        pushedBytes = sumNarSize(localPaths, pathInfo);
    } else if (upload && uploadMode === "post" && hasOidc && serverUrl !== "" && niks3Bin !== "" && candidatePaths.length > 0) {
        const pathInfo = queryPathInfoOffline(candidatePaths);
        const localOnlyPaths = filterLocalOnlyPaths(candidatePaths, pathInfo, substitutedPaths);
        if (localOnlyPaths.length > 0) {
            const pushStart = Date.now();
            const result = await exec.getExecOutput(
                niks3Bin,
                buildNiks3PushArgs({
                    serverUrl,
                    authTokenScript,
                    stdin: true,
                }),
                {
                    input: Buffer.from(`${localOnlyPaths.join("\n")}\n`),
                    ignoreReturnCode: true,
                },
            );
            pushSeconds = (Date.now() - pushStart) / 1000;
            if (result.exitCode !== 0) {
                core.warning(`niks3 push exited ${result.exitCode}: ${result.stderr.trim()}`);
            }
            const pushedPaths: string[] = [];
            for (const line of result.stdout.split("\n")) {
                if (!line.trim()) continue;
                try {
                    const rec = JSON.parse(line) as {
                        readonly path?: string;
                        readonly status?: string;
                        readonly skipped?: boolean;
                        readonly signatures?: readonly string[];
                    };
                    if (rec.status === "ok" && !rec.skipped && Array.isArray(rec.signatures) && rec.signatures.length > 0 && rec.path) {
                        pushedPaths.push(rec.path);
                    }
                } catch {
                    // Ignore non-JSON stdout lines
                }
            }
            pushedCount = pushedPaths.length;
            pushedBytes = sumNarSize(pushedPaths, pathInfo);
        }
    }

    // Atomic push+pin strictly AFTER upload/drain on refs/heads/main
    if (
        pinName !== "" &&
        pinOutPath !== "" &&
        process.env.GITHUB_REF === "refs/heads/main" &&
        hasOidc &&
        serverUrl !== "" &&
        niks3Bin !== "" &&
        existsSync(pinOutPath)
    ) {
        await exec.exec(
            niks3Bin,
            buildNiks3PushArgs({
                serverUrl,
                authTokenScript,
                pinName,
                path: pinOutPath,
            }),
        );
    }

    // Prepare and save ~/.cache/nix on refs/heads/main
    if (evalCache && cacheMode === "read-write" && process.env.GITHUB_REF === "refs/heads/main" && evalCacheKey !== "") {
        const nixCacheDir = join(homedir(), ".cache/nix");
        if (existsSync(nixCacheDir)) {
            await prepareEvalCacheForSave(nixCacheDir);
            await cache.saveCache([nixCacheDir], evalCacheKey).catch(() => undefined);
        }
    }

    // Assemble telemetry and clean ephemeral credentials/sockets
    const telemetry: NixTelemetry = {
        nix_version: readNixVersion(),
        substituters: rawTelemetry.substituters,
        download_bytes: rawTelemetry.download_bytes,
        narinfo_p50_ms: rawTelemetry.narinfo_p50_ms,
        narinfo_p90_ms: rawTelemetry.narinfo_p90_ms,
        builds: rawTelemetry.builds,
        hash_mismatches: rawTelemetry.hash_mismatches,
        pushed_count: pushedCount,
        pushed_bytes: pushedBytes,
        push_seconds: pushSeconds,
        peak_rss_bytes: readPeakRssBytes(),
        free_bytes: readFreeBytes("/nix"),
    };

    if (telemetryFile) {
        await atomicWriteFile(telemetryFile, `${JSON.stringify(telemetry, null, 2)}\n`, 0o644);
    }

    await Promise.all([socketPath, netrcPath, tokensConfPath, hookSocket, hookDb, hookWrapper].filter(Boolean).map((p) => rm(p, { force: true })));

    // Fetch failure logs strictly on failed builds (zero execution on green runs)
    const failureLogs: Record<string, string> = {};
    const failedDrvs = [...new Set(telemetry.builds.filter((b) => b.status === "failed").map((b) => b.drv))];
    for (const drv of failedDrvs) {
        try {
            const log = execFileSync("nix", ["log", drv], {
                encoding: "utf8",
                maxBuffer: 4 * 1024 * 1024,
                stdio: ["ignore", "pipe", "ignore"],
            });
            failureLogs[drv] = log;
        } catch {
            // Non-fatal if build log is unavailable
        }
    }

    const rendered = renderNixTelemetry(telemetry, failureLogs);
    for (const line of rendered.annotations) {
        process.stdout.write(`${line}\n`);
    }
    const summaryPath = process.env.GITHUB_STEP_SUMMARY;
    if (summaryPath) {
        await writeFile(summaryPath, `\n${rendered.markdown}\n`, { flag: "a", encoding: "utf8" });
    }
};

// --- [COMPOSITION] ----------------------------------------------------------------------

const entrypoint = async (): Promise<void> => {
    try {
        if (core.getState("isPost") === "true") {
            await runPost();
        } else {
            await runMain();
        }
    } catch (err) {
        core.setFailed(err instanceof Error ? err.message : String(err));
    }
};

if (process.argv[1] !== undefined && import.meta.url === pathToFileURL(process.argv[1]).href) {
    void entrypoint();
}
