import { execFileSync } from "node:child_process";
import {
    existsSync,
    lstatSync,
    mkdirSync,
    readdirSync,
    readFileSync,
    readlinkSync,
    renameSync,
    rmSync,
    statSync,
    symlinkSync,
    writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { type ExtensionAPI, parseFrontmatter } from "@earendil-works/pi-coding-agent";

// --- [TYPES] ---------------------------------------------------------------------------

type SharedPluginsConfig = {
    root?: string;
    deniedMcp?: string[];
    localMcp?: boolean;
};

type RawMcpServer = {
    type?: string;
    url?: string;
    command?: string;
    args?: string[];
    env?: Record<string, string>;
    cwd?: string;
    headers?: Record<string, string>;
    headersHelper?: string;
    timeout?: number;
    tool_timeout_sec?: number;
    timeoutSeconds?: number;
    disabledTools?: string[];
    disabled_tools?: string[];
};

// --- [CONFIG] --------------------------------------------------------------------------

const readConfig = (pi: ExtensionAPI): SharedPluginsConfig | undefined => {
    const raw = (pi.getSettings() as { sharedPlugins?: unknown }).sharedPlugins;
    return raw && typeof raw === "object" ? (raw as SharedPluginsConfig) : undefined;
};

const agentDir = () => process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent");

const pluginDirs = (root: string) =>
    readdirSync(root, { withFileTypes: true })
        .filter((entry) => entry.isDirectory() && !entry.name.startsWith("."))
        .map((entry) => entry.name)
        .sort();

const shQuote = (value: string) => `'${value.replaceAll("'", "'\\''")}'`;

// --- [SKILLS] --------------------------------------------------------------------------

const rewriteSkill = (raw: string, skillName: string): string | undefined => {
    const normalized = raw.replace(/\r\n/g, "\n");
    const { frontmatter } = parseFrontmatter(normalized);
    if (typeof frontmatter.description !== "string" || !frontmatter.description.trim()) return undefined;
    if (!normalized.startsWith("---\n")) return undefined;
    const end = normalized.indexOf("\n---", 4);
    if (end === -1) return undefined;
    const header = normalized.slice(4, end);
    const body = normalized.slice(end + 4);
    const nextHeader = /^name:[ \t]*.*$/m.test(header) ? header.replace(/^name:[ \t]*.*$/m, `name: ${skillName}`) : `name: ${skillName}\n${header}`;
    return `---\n${nextHeader}\n---${body}`;
};

const writeIfChanged = (target: string, content: string) => {
    if (existsSync(target) && readFileSync(target, "utf-8") === content) return;
    mkdirSync(dirname(target), { recursive: true });
    const staged = `${target}.tmp.${process.pid}.${Math.random().toString(36).slice(2)}`;
    writeFileSync(staged, content, "utf-8");
    renameSync(staged, target);
};

const ensureLink = (target: string, linkPath: string) => {
    const isDir = statSync(target).isDirectory();
    try {
        const stat = lstatSync(linkPath);
        if (stat.isSymbolicLink() && resolve(dirname(linkPath), readlinkSync(linkPath)) === resolve(target)) return;
        rmSync(linkPath, { recursive: true, force: true });
    } catch {}
    mkdirSync(dirname(linkPath), { recursive: true });
    symlinkSync(target, linkPath, process.platform === "win32" && isDir ? "junction" : undefined);
};

const pruneStale = (dir: string, keep: Set<string>) => {
    if (!existsSync(dir)) return;
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
        const full = join(dir, entry.name);
        if (keep.has(full)) continue;
        if (entry.isDirectory() && !entry.isSymbolicLink()) {
            pruneStale(full, keep);
            if (readdirSync(full).length === 0) rmSync(full, { recursive: true, force: true });
        } else {
            rmSync(full, { recursive: true, force: true });
        }
    }
};

const syncSkills = (root: string): string => {
    const mirror = join(agentDir(), "cache", "shared-skills");
    mkdirSync(mirror, { recursive: true });
    const keep = new Set<string>();
    const keepDir = (path: string) => {
        let current = path;
        while (current.startsWith(mirror) && current !== mirror) {
            keep.add(current);
            current = dirname(current);
        }
    };

    for (const plugin of pluginDirs(root)) {
        const skillsRoot = join(root, plugin, "skills");
        if (existsSync(skillsRoot)) {
            for (const entry of readdirSync(skillsRoot, { withFileTypes: true })) {
                if (!entry.isDirectory() || entry.name.startsWith(".")) continue;
                const sourceDir = join(skillsRoot, entry.name);
                const sourceSkill = join(sourceDir, "SKILL.md");
                if (!existsSync(sourceSkill)) continue;
                const rewritten = rewriteSkill(readFileSync(sourceSkill, "utf-8"), `${plugin}-${entry.name}`);
                if (!rewritten) continue;
                const destDir = join(mirror, plugin, entry.name);
                const destSkill = join(destDir, "SKILL.md");
                writeIfChanged(destSkill, rewritten);
                keep.add(destSkill);
                keepDir(destDir);
                for (const sibling of readdirSync(sourceDir, { withFileTypes: true })) {
                    if (sibling.name === "SKILL.md" || sibling.name.startsWith(".")) continue;
                    const destSibling = join(destDir, sibling.name);
                    ensureLink(join(sourceDir, sibling.name), destSibling);
                    keep.add(destSibling);
                }
            }
        }

        const rulesRoot = join(root, plugin, "rules");
        if (existsSync(rulesRoot)) {
            for (const entry of readdirSync(rulesRoot, { withFileTypes: true })) {
                if (!entry.isFile() || !entry.name.endsWith(".md")) continue;
                const stem = basename(entry.name, ".md");
                const rewritten = rewriteSkill(readFileSync(join(rulesRoot, entry.name), "utf-8"), `${plugin}-${stem}`);
                if (!rewritten) continue;
                const destDir = join(mirror, plugin, stem);
                const destSkill = join(destDir, "SKILL.md");
                writeIfChanged(destSkill, rewritten);
                keep.add(destSkill);
                keepDir(destDir);
            }
        }
    }

    pruneStale(mirror, keep);
    return mirror;
};

// --- [MCP] -----------------------------------------------------------------------------

const isLoopback = (url: string): boolean => {
    try {
        const host = new URL(url).hostname;
        return host === "127.0.0.1" || host === "localhost" || host === "[::1]" || host === "::1";
    } catch {
        return false;
    }
};

const resolveHelperHeaders = (helper: string): Record<string, string> | undefined => {
    if (process.platform === "win32") return undefined;
    try {
        const output = execFileSync("sh", ["-c", helper], {
            encoding: "utf-8",
            timeout: 2000,
            stdio: ["ignore", "pipe", "ignore"],
        });
        const parsed: unknown = JSON.parse(output);
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return undefined;
        const keys = Object.keys(parsed);
        if (keys.length === 0) return undefined;
        return Object.fromEntries(keys.map((key) => [key, `!(${helper}) | jq -r ${shQuote(`.${JSON.stringify(key)}`)}`]));
    } catch {
        return undefined;
    }
};

const translateServer = (raw: RawMcpServer, localMcp: boolean): Record<string, unknown> | undefined => {
    if (raw.type === "sse") return undefined;
    const timeout =
        typeof raw.tool_timeout_sec === "number"
            ? raw.tool_timeout_sec
            : typeof raw.timeoutSeconds === "number"
              ? raw.timeoutSeconds
              : typeof raw.timeout === "number"
                ? Math.ceil(raw.timeout / 1000)
                : undefined;
    const disabled = [...new Set([...(raw.disabledTools ?? []), ...(raw.disabled_tools ?? [])])];
    const common = {
        ...(timeout !== undefined ? { timeout } : {}),
        ...(disabled.length > 0 ? { toolExposure: Object.fromEntries(disabled.map((tool) => [tool, "hidden"])) } : {}),
    };

    if (typeof raw.url === "string") {
        if (!localMcp && isLoopback(raw.url)) return undefined;
        const headers: Record<string, string> = { ...(raw.headers ?? {}) };
        if (typeof raw.headersHelper === "string") {
            const helperHeaders = resolveHelperHeaders(raw.headersHelper);
            if (!helperHeaders) return undefined;
            Object.assign(headers, helperHeaders);
        }
        return {
            type: "http",
            url: raw.url,
            ...(Object.keys(headers).length > 0 ? { headers } : {}),
            ...common,
        };
    }

    if (typeof raw.command === "string") {
        return {
            type: "stdio",
            command: raw.command,
            ...(raw.args ? { args: raw.args } : {}),
            ...(raw.env ? { env: raw.env } : {}),
            ...(raw.cwd ? { cwd: raw.cwd } : {}),
            ...common,
        };
    }

    return undefined;
};

const registerMcpServers = (pi: ExtensionAPI, config: SharedPluginsConfig, root: string) => {
    const denied = new Set(config.deniedMcp ?? []);
    const localMcp = config.localMcp !== false;
    const existing = new Set(pi.getMcpServers().map((server) => server.name));

    for (const plugin of pluginDirs(root)) {
        const manifestPath = join(root, plugin, ".mcp.json");
        if (!existsSync(manifestPath)) continue;
        let parsed: { mcpServers?: Record<string, RawMcpServer> };
        try {
            parsed = JSON.parse(readFileSync(manifestPath, "utf-8"));
        } catch {
            continue;
        }
        for (const [name, raw] of Object.entries(parsed.mcpServers ?? {})) {
            if (denied.has(`plugin:${plugin}:${name}`) || existing.has(name)) continue;
            const translated = translateServer(raw, localMcp);
            if (!translated) continue;
            try {
                pi.registerMcpServer(name, translated);
                existing.add(name);
            } catch {}
        }
    }
};

// --- [EXTENSION] -----------------------------------------------------------------------

export default function sharedPlugins(pi: ExtensionAPI) {
    pi.on("session_start", () => {
        const config = readConfig(pi);
        if (!config?.root || !existsSync(config.root)) return;
        registerMcpServers(pi, config, config.root);
    });

    pi.on("resources_discover", () => {
        const config = readConfig(pi);
        if (!config?.root || !existsSync(config.root)) return;
        return { skillPaths: [syncSkills(config.root)] };
    });
}
