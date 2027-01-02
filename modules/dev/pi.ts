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

// --- [CONFIG] --------------------------------------------------------------------------

const agentDir = () => process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent");

const pluginDirs = (root: string) =>
    readdirSync(root, { withFileTypes: true })
        .filter((entry) => entry.isDirectory() && !entry.name.startsWith("."))
        .map((entry) => entry.name)
        .sort();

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

// --- [EXTENSION] -----------------------------------------------------------------------

export default function sharedPlugins(pi: ExtensionAPI) {
    pi.on("resources_discover", () => {
        const root = pi.getSettings().sharedPlugins;
        return typeof root === "string" && existsSync(root) ? { skillPaths: [syncSkills(root)] } : undefined;
    });
}
