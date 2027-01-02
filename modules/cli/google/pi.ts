import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { lazyStream } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const service = "@service@";
const effortLevels = ["minimal", "low", "medium", "high", "xhigh", "max"];

type Lease = { ready: string; contextWindow: number; input: string[]; reasoningEfforts: string[] };
type LeaseEvent = { progress: string } | Lease | { error: string };

async function lease(progress: (text: string) => void, signal?: AbortSignal): Promise<Lease> {
    const response = await fetch(`${service}/colab/leases`, { method: "POST", signal: signal ?? null }).catch((error: unknown) => {
        signal?.throwIfAborted();
        throw new Error("Colab service temporarily unavailable", { cause: error });
    });
    if (!response.ok) {
        const { error } = await response.json().catch(() => ({ error: response.statusText }));
        throw new Error(`Colab HTTP ${response.status}: ${error}`);
    }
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

    pi.on("session_start", (_, ctx) => { context = ctx; });
    pi.on("provider_stream_event", ({ provider: active, data }) => {
        if (active !== provider || !data || typeof data !== "object" || !("prompt_progress" in data)) return;
        const prompt = data.prompt_progress;
        if (prompt && typeof prompt === "object" && "processed" in prompt && "total" in prompt) {
            progress(`[colab] Processing prompt · ${prompt.processed} / ${prompt.total} tokens`);
        }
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
                    const { ready, contextWindow, input, reasoningEfforts } = await lease(progress, signal);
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
