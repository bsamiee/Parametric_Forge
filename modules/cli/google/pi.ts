import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { lazyStream } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const service = "@service@";
const reply = Number("@reply@");
const json = { "content-type": "application/json" };

// --- [LEASE] ---------------------------------------------------------------------------

type LeaseEvent = { progress: string } | { log: string } | { ready: string; contextWindow: number } | { error: string } | { ping: true };

const progress = (context: ExtensionContext | undefined, message?: string) =>
    context?.mode === "rpc" ? context.ui.setStatus(provider, message) : context?.ui.setWorkingMessage(message);

const failure = (detail: string) => new Error(`Colab runtime unavailable.\n${detail}`);

async function request(path: string, init?: RequestInit): Promise<Response> {
    const response = await fetch(`${service}${path}`, init).catch((error: Error) => {
        init?.signal?.throwIfAborted();
        throw failure(`The Colab service at ${service} did not answer: ${String(error.cause ?? error.message)}`);
    });
    if (response.ok) return response;
    const detail = await response.json().catch(() => undefined);
    throw failure(detail && typeof detail === "object" && "error" in detail ? String(detail.error) : response.statusText);
}

async function ready(path: string, context: ExtensionContext | undefined, signal?: AbortSignal) {
    const response = await request(path, { signal: signal ?? null });
    if (!response.body) throw failure("The service returned no lease events.");
    for await (const line of createInterface({ input: Readable.fromWeb(response.body) })) {
        const event: LeaseEvent = JSON.parse(line);
        if ("ready" in event) return event;
        if ("error" in event) throw failure(event.error);
        if ("progress" in event) progress(context, event.progress);
    }
    throw failure("The service closed the lease before it was ready.");
}

// --- [PROVIDER] ------------------------------------------------------------------------

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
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
        if (current) await request(current.path, { method: "DELETE" }).catch(() => undefined);
    };
    const acquire = async (model: string) => {
        const selectedAccount = account();
        if (held && held.model === model && held.account === selectedAccount) return held.path;
        if (held) await detach(true);
        const response = await request("/colab/leases", {
            method: "POST",
            headers: json,
            body: JSON.stringify({ model, account: selectedAccount }),
        });
        const { id }: { id: string } = JSON.parse(await response.text());
        const path = `/colab/leases/${id}`;
        if (inTurn) {
            held = { path, model, account: selectedAccount };
            await request(path, { method: "PATCH", headers: json, body: JSON.stringify({ busy: true }) });
        }
        return path;
    };

    pi.on("session_start", (_, ctx) => {
        context = ctx;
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
                    const endpoint = await ready(await acquire(model.id), context, signal);
                    model.contextWindow = endpoint.contextWindow;
                    progress(context, "[colab] Model ready · waiting for first token…");
                    return transport.streamSimple({ ...model, baseUrl: `${service}${endpoint.ready}` }, transcript, {
                        ...options,
                        maxTokens: Math.min(model.contextWindow, options?.maxTokens ?? (options?.reasoning ? model.maxTokens : reply)),
                    });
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
