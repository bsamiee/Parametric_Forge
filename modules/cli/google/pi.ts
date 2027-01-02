import { readFile } from "node:fs/promises";
import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { lazyStream } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const service = "@service@";
const relay = "@relay@";
const accounts: Record<string, string> = JSON.parse("@accounts@");
const effortLevels = ["minimal", "low", "medium", "high", "xhigh", "max"];

type Lease = { ready: string; contextWindow: number; input: string[]; reasoningEfforts: string[] };
type LeaseEvent = { progress: string } | Lease | { error: string };

async function relayAccount(): Promise<string | undefined> {
    try {
        const { account }: { account?: string } = JSON.parse(await readFile(relay, "utf8"));
        return account ? accounts[account.toLowerCase()] : undefined;
    } catch (error) {
        if (error instanceof Error && "code" in error && error.code === "ENOENT") return undefined;
        throw error;
    }
}

async function request(path: string, init?: RequestInit): Promise<Response> {
    const response = await fetch(`${service}${path}`, init).catch((error: unknown) => {
        init?.signal?.throwIfAborted();
        throw new Error("Colab service temporarily unavailable", { cause: error });
    });
    if (response.ok) return response;
    const { error } = await response.json().catch(() => ({ error: response.statusText }));
    throw new Error(`Colab HTTP ${response.status}: ${error}`);
}

async function lease(account: string | undefined, progress: (text: string) => void, signal?: AbortSignal): Promise<Lease> {
    const response = await request("/colab/leases", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ account }),
        signal: signal ?? null,
    });
    if (!response.body) throw new Error("Colab service temporarily unavailable: missing lease response");
    for await (const line of createInterface({ input: Readable.fromWeb(response.body) })) {
        const event: LeaseEvent = JSON.parse(line);
        if ("ready" in event) return event;
        if ("error" in event) throw new Error(event.error);
        progress(event.progress);
    }
    throw new Error("Colab service temporarily unavailable: lease response ended");
}

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
    const args = process.argv.slice(2);
    const background = Boolean(process.env.T3_PI_CACHE_SESSION_ID) || args.includes("--no-extensions") || args.includes("-ne");
    const forkedRpc = args.includes("--no-session") || args.some((arg) => arg === "--fork" || arg.startsWith("--fork="));
    let context: ExtensionContext | undefined;
    const progress = (text?: string) =>
        context?.mode === "rpc" ? context.ui.setStatus(provider, text) : context?.ui.setWorkingMessage(text);
    const account = async () => {
        const entry = context?.sessionManager.getBranch().findLast((item) => item.type === "custom" && item.customType === provider);
        return process.env.GOOGLE_ACCOUNT ?? (entry?.type === "custom" && typeof entry.data === "string" ? entry.data : await relayAccount());
    };

    pi.on("session_start", (_, ctx) => { context = ctx; });
    pi.on("provider_stream_event", ({ provider: active, data }) => {
        if (active !== provider || !data || typeof data !== "object" || !("prompt_progress" in data)) return;
        const prompt = data.prompt_progress;
        if (prompt && typeof prompt === "object" && "processed" in prompt && "total" in prompt) {
            progress(`[colab] Processing prompt · ${prompt.processed} / ${prompt.total} tokens`);
        }
    });

    pi.registerCommand(provider, {
        description: "Choose the Colab account for this Pi session",
        handler: async (_, ctx) => {
            if (process.env.GOOGLE_ACCOUNT) return ctx.ui.notify(`Colab is pinned to ${process.env.GOOGLE_ACCOUNT} by GOOGLE_ACCOUNT.`, "info");
            const { colab }: { colab: { accounts: string[] } } = await (await request("/")).json();
            const selected = await account();
            const relaySelected = await relayAccount();
            const automatic = relaySelected ? `Follow Relay (${relaySelected})` : "Automatic";
            const choice = await ctx.ui.select(`Colab account · ${selected ?? automatic}`, [automatic, ...colab.accounts]);
            if (choice === undefined) return;
            pi.appendEntry(provider, choice === automatic ? null : choice);
            ctx.ui.notify(`Colab · ${choice}`, "info");
        },
    });

    pi.registerProvider(provider, {
        api: "openai-completions",
        streamSimple: (model, transcript, options) => {
            const signal = options?.signal;
            return lazyStream(
                model,
                async () => {
                    if (background || (context?.mode === "rpc" && forkedRpc)) throw new Error("Colab opens for interactive turns only.");
                    progress("[colab] Looking for a runtime…");
                    const { ready, contextWindow, input, reasoningEfforts } = await lease(await account(), progress, signal);
                    const thinkingLevelMap = {
                        ...(reasoningEfforts.includes("none") ? { off: "none" } : {}),
                        ...Object.fromEntries(effortLevels.map((level) => [level, reasoningEfforts.includes(level) ? level : null])),
                    };
                    const metadata = { contextWindow, maxTokens: contextWindow, input: input.filter((mode) => mode === "text" || mode === "image"), thinkingLevelMap };
                    const current = context?.model;
                    if (current?.provider === provider && current.id === model.id) Object.assign(current, metadata);
                    Object.assign(model, metadata);
                    progress("[colab] Model ready · waiting for first token…");
                    return transport.streamSimple({ ...model, baseUrl: service + ready }, transcript, { ...options, maxRetries: 0 });
                },
                { onResult: () => progress() },
                signal,
            );
        },
    });
}
