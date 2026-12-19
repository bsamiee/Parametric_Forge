import { readFileSync } from "node:fs";
import { addAbortListener } from "node:events";
import { createInterface } from "node:readline";
import { Readable } from "node:stream";
import { lazyStream, type AssistantMessageEvent } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const service = "@service@";
const catalog: { id: string; reply: number }[] = JSON.parse(readFileSync("@models@", "utf8"));
const replies = new Map(catalog.map((model) => [model.id, model.reply]));
const json = { "content-type": "application/json" };

// --- [LEASE] ---------------------------------------------------------------------------

type LeaseEvent = { status?: string; ready?: string; error?: string };

const progress = (context: ExtensionContext | undefined, message?: string) =>
    context?.mode === "rpc" ? context.ui.setStatus(provider, message) : context?.ui.setWorkingMessage(message);

const failure = (detail: string) => new Error(`Colab runtime unavailable. Check the assignment and billing before retrying.\n${detail}`);

async function request(path: string, init?: RequestInit): Promise<Response> {
    try {
        return await fetch(`${service}${path}`, init);
    } catch (error) {
        throw failure(`The Google service at ${service} did not answer: ${error instanceof Error ? String(error.cause ?? error.message) : String(error)}`);
    }
}

async function refusal(response: Response): Promise<Error> {
    const body = await response.text();
    return failure(body.startsWith("{") ? (JSON.parse(body) as LeaseEvent).error ?? body : body);
}

async function waitFor<T>(result: Promise<T>, signal?: AbortSignal): Promise<T> {
    signal?.throwIfAborted();
    if (!signal) return result;
    const { promise: interrupted, reject } = Promise.withResolvers<never>();
    using subscription = addAbortListener(signal, () => reject(signal.reason));
    return await Promise.race([result, interrupted]);
}

function lease(model: string, context: ExtensionContext | undefined) {
    const state = { ended: false, busy: false };
    const id = request("/colab/leases", { method: "POST", headers: json, body: JSON.stringify({ model, account: process.env.GOOGLE_ACCOUNT ?? null }) }).then(
        async (response) => (response.ok ? ((await response.json()) as { id: string }).id : Promise.reject(await refusal(response))),
    );
    const ready = id.then(async (key) => {
        const response = await request(`/colab/leases/${key}`);
        if (!response.ok || !response.body) throw await refusal(response);
        for await (const line of createInterface({ input: Readable.fromWeb(response.body) })) {
            const event = JSON.parse(line) as LeaseEvent;
            if (event.ready) return `${service}${event.ready}`;
            if (event.error) throw failure(event.error);
            if (event.status && /^(Requesting |Downloading |Loading |Ready |\[colab\])/.test(event.status)) progress(context, event.status);
        }
        throw failure("The service closed the lease before it was ready.");
    });
    void ready.then(
        () => progress(context),
        () => {
            state.ended = true;
            progress(context);
        },
    );
    const send = (method: string, body?: object) =>
        id.then((key) => request(`/colab/leases/${key}`, { method, headers: json, body: body && JSON.stringify(body) })).catch(() => undefined);
    return {
        model,
        ready,
        state,
        activity: (busy: boolean) => {
            if (state.ended || state.busy === busy) return;
            state.busy = busy;
            void send("PATCH", { busy });
        },
        close: async () => {
            state.ended = true;
            await send("DELETE");
            progress(context);
        },
        check: async (): Promise<Error | undefined> => {
            const key = await id.catch(() => undefined);
            const response = key === undefined ? undefined : await request(`/colab/leases/${key}`).catch((error: Error) => error);
            if (response instanceof Response && response.status !== 404) return void (await response.body?.cancel());
            state.ended = true;
            return response instanceof Response ? await refusal(response) : (response ?? failure("The lease never started."));
        },
    };
}

async function* relay(events: AsyncIterable<AssistantMessageEvent>, active: ReturnType<typeof lease>, signal?: AbortSignal): AsyncGenerator<AssistantMessageEvent> {
    for await (const event of events) {
        const ended = event.type === "error" && !signal?.aborted ? await active.check() : undefined;
        yield event.type === "error" && ended ? { type: "error", reason: "error", error: { ...event.error, stopReason: "error", errorMessage: ended.message } } : event;
    }
}

// --- [PROVIDER] ------------------------------------------------------------------------

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
    const interactive =
        !process.env.T3_PI_CACHE_SESSION_ID &&
        !process.argv.some(
            (arg) => arg === "--no-extensions" || /\/t3-pi-(?:compaction-[^/]+\/compaction|suggestion-[^/]+\/suggestion-guard)\.ts$/.test(arg),
        );
    let context: ExtensionContext | undefined;
    let inTurn = false;
    let runtime: ReturnType<typeof lease> | undefined;

    const acquire = (model: string) => {
        if (runtime?.model === model && !runtime.state.ended) return runtime;
        void runtime?.close();
        runtime = lease(model, context);
        if (inTurn) runtime.activity(true);
        return runtime;
    };
    const release = async () => {
        const active = runtime;
        runtime = undefined;
        await active?.close();
    };

    pi.on("session_start", (_, ctx) => {
        context = ctx;
    });
    pi.on("agent_start", () => {
        inTurn = true;
        runtime?.activity(true);
    });
    pi.on("agent_settled", () => {
        inTurn = false;
        runtime?.activity(false);
    });
    pi.on("session_shutdown", release);
    pi.on("session_tree", release);
    pi.on("model_select", ({ model }) => (model.provider === provider && model.id === runtime?.model ? undefined : release()));
    pi.on("session_compact", ({ reason }) => (reason === "manual" ? release() : undefined));
    pi.on("session_compact_failed", ({ reason }) => (reason === "manual" ? release() : undefined));

    pi.registerProvider(provider, {
        api: "openai-completions",
        streamSimple: (model, transcript, options) => {
            const signal = options?.signal;
            return lazyStream(
                model,
                async () => {
                    if (!interactive) throw new Error("Colab opens for interactive turns only.");
                    const active = acquire(model.id);
                    const baseUrl = await waitFor(active.ready, signal);
                    const events = transport.streamSimple({ ...model, baseUrl }, transcript, {
                        ...options,
                        maxRetries: 0,
                        maxTokens: options?.maxTokens ?? (options?.reasoning ? model.maxTokens : (replies.get(model.id) ?? model.maxTokens)),
                    });
                    return relay(events, active, signal);
                },
                undefined,
                signal,
            );
        },
    });
}
