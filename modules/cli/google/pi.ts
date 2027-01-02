import { randomUUID } from "node:crypto";
import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { setTimeout } from "node:timers/promises";
import { lazyStream } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const service = "@service@";
const json = { "content-type": "application/json" };
const effortLevels = ["minimal", "low", "medium", "high", "xhigh", "max"];

// --- [LEASE] ---------------------------------------------------------------------------

type LeaseMetadata = { contextWindow?: number; input?: ("text" | "image")[]; reasoningEfforts?: string[] };
type LeaseReady = { ready: string; contextWindow: number; input?: ("text" | "image")[]; reasoningEfforts?: string[] };
type LeaseEvent = { progress: string } | { log: string } | LeaseReady | { error: string } | { ping: true };
type ModelTarget = {
    contextWindow: number;
    maxTokens: number;
    input?: ("text" | "image")[];
    thinkingLevelMap?: Record<string, string | null>;
};

class LeaseError extends Error {
    readonly status: number;
    readonly retryable: boolean;

    constructor(detail: string, status: number, retryable: boolean) {
        const heading = retryable ? `Colab service temporarily unavailable (${status || "network"}).` : "Colab runtime unavailable.";
        super(`${heading}\n${detail}`);
        this.status = status;
        this.retryable = retryable;
    }
}

const progress = (context: ExtensionContext | undefined, message?: string) =>
    context?.mode === "rpc" ? context.ui.setStatus(provider, message) : context?.ui.setWorkingMessage(message);

const syncModel = (target: ModelTarget | undefined, meta: LeaseMetadata) => {
    if (!target) return;
    if (meta.contextWindow && meta.contextWindow > 0) {
        target.contextWindow = meta.contextWindow;
        target.maxTokens = meta.contextWindow;
    }
    if (meta.input?.length) target.input = meta.input;
    if (meta.reasoningEfforts?.length) {
        target.thinkingLevelMap = {
            off: meta.reasoningEfforts.includes("none") ? "none" : "off",
            ...Object.fromEntries(effortLevels.map((level) => [level, meta.reasoningEfforts?.includes(level) ? level : null])),
        };
    }
};

async function request(path: string, init?: RequestInit): Promise<Response> {
    const response = await fetch(`${service}${path}`, init).catch((error: Error) => {
        init?.signal?.throwIfAborted();
        throw new LeaseError(`The Colab service at ${service} did not answer: ${String(error.cause ?? error.message)}`, 0, true);
    });
    if (response.ok) return response;
    const detail = await response.json().catch(() => undefined);
    const message = detail && typeof detail === "object" && "error" in detail ? String(detail.error) : response.statusText;
    throw new LeaseError(message, response.status, response.status >= 500 || response.status === 429);
}

async function ready(path: string, context: ExtensionContext | undefined, signal?: AbortSignal): Promise<LeaseReady> {
    const response = await request(path, { signal: signal ?? null });
    if (!response.body) throw new LeaseError("The service returned no lease events.", 503, true);
    for await (const line of createInterface({ input: Readable.fromWeb(response.body) })) {
        const event: LeaseEvent = JSON.parse(line);
        if ("ready" in event) return event;
        if ("error" in event) throw new LeaseError(event.error, 410, false);
        if ("progress" in event) progress(context, event.progress);
    }
    throw new LeaseError("The service closed the lease before it was ready.", 503, true);
}

// --- [PROVIDER] ------------------------------------------------------------------------

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
    const holder = randomUUID();
    const args = process.argv.slice(2);
    const background = Boolean(process.env.T3_PI_CACHE_SESSION_ID) || args.includes("--no-extensions") || args.includes("-ne");
    const forkedRpc = args.includes("--no-session") || args.some((arg) => arg === "--fork" || arg.startsWith("--fork="));
    let context: ExtensionContext | undefined;
    let inTurn = false;
    let held: { path: string; model: string; account: string | null } | undefined;
    const account = () => {
        const entry = context?.sessionManager.getBranch().findLast((item) => item.type === "custom" && item.customType === provider);
        return process.env.GOOGLE_ACCOUNT ?? (entry?.type === "custom" && typeof entry.data === "string" ? entry.data : null);
    };

    pi.registerCommand(provider, {
        description: "Choose the Colab account for this Pi session",
        handler: async (_, ctx) => {
            if (process.env.GOOGLE_ACCOUNT) return ctx.ui.notify(`Colab is pinned to ${process.env.GOOGLE_ACCOUNT} by GOOGLE_ACCOUNT.`, "info");
            const response = await request("/");
            const { colab }: { colab: { accounts: string[]; active: string | null } } = JSON.parse(await response.text());
            const automatic = colab.active ? `Follow Relay (${colab.active})` : "Automatic";
            const selected = await ctx.ui.select(`Colab account · ${account() ?? automatic}`, [automatic, ...colab.accounts]);
            if (selected === undefined) return;
            pi.appendEntry(provider, selected === automatic ? null : selected);
            ctx.ui.notify(`Colab · ${selected}`, "info");
        },
    });

    const detach = async (preserveTurn = false) => {
        const current = held;
        held = undefined;
        if (!preserveTurn) inTurn = false;
        progress(context);
        if (current) await request(`${current.path}?holder=${holder}`, { method: "DELETE" }).catch(() => undefined);
    };

    const ensureReady = async (model: string, signal?: AbortSignal): Promise<LeaseReady> => {
        const selectedAccount = account();
        for (let attempt = 0; attempt < 4; attempt++) {
            signal?.throwIfAborted();
            const reusing = Boolean(held && held.model === model && held.account === selectedAccount);
            if (held && !reusing) await detach(true);
            try {
                let path = held?.path;
                if (!path) {
                    const response = await request("/colab/leases", {
                        method: "POST",
                        headers: json,
                        body: JSON.stringify({ model, account: selectedAccount, holder: inTurn ? holder : null }),
                        signal: signal ?? null,
                    });
                    const { id }: { id: string } = JSON.parse(await response.text());
                    path = `/colab/leases/${id}`;
                    if (inTurn) held = { path, model, account: selectedAccount };
                }
                return await ready(path, context, signal);
            } catch (error) {
                signal?.throwIfAborted();
                if (reusing && error instanceof LeaseError && (error.status === 404 || error.status === 410 || error.retryable)) {
                    held = undefined;
                    progress(context, "[colab] Reconnecting to Colab service…");
                    continue;
                }
                if (error instanceof LeaseError && error.retryable && attempt < 3) {
                    held = undefined;
                    progress(context, "[colab] Waiting for Colab service…");
                    await setTimeout(1000 * (attempt + 1), undefined, { signal });
                    continue;
                }
                held = undefined;
                throw error;
            }
        }
        throw new LeaseError("Colab service did not become ready after reconnecting.", 503, true);
    };

    pi.on("session_start", (_, ctx) => {
        context = ctx;
        if (background || (ctx.mode === "rpc" && forkedRpc) || ctx.model?.provider !== provider) return;
        const activeModel = ctx.model;
        void request("/")
            .then((response) => response.json())
            .then((status: { colab?: { leases?: (LeaseMetadata & { model: string; ready?: boolean })[] } }) => {
                const live = status.colab?.leases?.find((lease) => lease.model === activeModel.id && lease.ready && lease.contextWindow);
                if (!live) return;
                syncModel(activeModel, live);
                syncModel(ctx.modelRegistry.find(provider, activeModel.id), live);
            })
            .catch(() => undefined);
    });
    pi.on("agent_start", () => {
        inTurn = true;
    });
    pi.on("provider_stream_event", (event) => {
        const { data } = event;
        if (event.provider !== provider || !data || typeof data !== "object" || !("prompt_progress" in data)) return;
        const prompt = data.prompt_progress;
        if (prompt && typeof prompt === "object" && "processed" in prompt && "total" in prompt) {
            progress(context, `[colab] Processing prompt · ${prompt.processed} / ${prompt.total} tokens`);
        }
    });
    pi.on("agent_settled", () => detach());
    pi.on("session_shutdown", () => detach());

    pi.registerProvider(provider, {
        api: "openai-completions",
        streamSimple: (model, transcript, options) => {
            const signal = options?.signal;
            let waiting = true;
            return lazyStream(
                model,
                async () => {
                    if (background || (context?.mode === "rpc" && forkedRpc)) throw new Error("Colab opens for interactive turns only.");
                    signal?.throwIfAborted();
                    progress(context, "[colab] Looking for a runtime…");
                    const endpoint = await ensureReady(model.id, signal);
                    syncModel(model, endpoint);
                    syncModel(context?.model?.provider === provider && context.model.id === model.id ? context.model : undefined, endpoint);
                    syncModel(context?.modelRegistry.find(provider, model.id), endpoint);
                    progress(context, "[colab] Model ready · waiting for first token…");
                    return transport.streamSimple({ ...model, baseUrl: `${service}${endpoint.ready}` }, transcript, options);
                },
                {
                    onEvent: (event) => {
                        if (waiting && event.type !== "start") {
                            waiting = false;
                            progress(context);
                        }
                    },
                    onResult: () => progress(context),
                },
                signal,
            );
        },
    });
}
