import { spawn } from "node:child_process";
import { addAbortListener, once } from "node:events";
import { readFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { lazyStream, type AssistantMessageEvent } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const localKey = "local";
const replyBudget = Number("@reply@");
const models: { id: string; name: string }[] = JSON.parse(readFileSync("@models@", "utf8"));

// --- [RUNTIME] ---------------------------------------------------------------------------

const progress = (context: ExtensionContext | undefined, message?: string) =>
    context?.mode === "rpc" ? context.ui.setStatus(provider, message) : context?.ui.setWorkingMessage(message);

const runtimeError = (detail: string) => new Error(`Colab runtime unavailable. Check the assignment and billing before retrying.\n${detail}`);

async function waitFor<T>(result: Promise<T>, signal?: AbortSignal): Promise<T> {
    signal?.throwIfAborted();
    if (!signal) return result;
    const { promise: interrupted, reject } = Promise.withResolvers<never>();
    using subscription = addAbortListener(signal, () => reject(signal.reason));
    return await Promise.race([result, interrupted]);
}

// The detached owner can finish releasing the GPU after Pi exits.
function connect(model: { id: string; contextWindow: number }, context: ExtensionContext | undefined, inTurn: () => boolean) {
    const owner = spawn("@runtime@", [model.id, String(model.contextWindow)], { detached: true });
    const { promise: address, resolve: announce } = Promise.withResolvers<string | Error>();
    const closing = new AbortController();
    let diagnostic = "";
    let opened = false;
    let releasing = false;
    let active = 0;
    let busy = false;

    const invalidate = () => closing.abort();
    const close = () => {
        releasing = true;
        invalidate();
        owner.stdin.end();
    };

    createInterface({ input: owner.stderr }).on("line", (line) => {
        diagnostic = `${diagnostic}\n${line}`.slice(-1600);
        if (!releasing && /^(Requesting |Downloading |Loading |Ready |\[colab\])/.test(line)) progress(context, line);
    });
    const control = createInterface({ input: owner.stdout });
    control.once("line", (url) => {
        if (!/^http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/v1$/.test(url)) {
            announce(runtimeError("The launcher returned an invalid loopback endpoint."));
            return close();
        }
        opened = true;
        control.once("line", invalidate);
        announce(url);
    });
    control.once("close", invalidate);
    owner.stdin.on("error", invalidate);

    const closed = once(owner, "close")
        .then(
            ([code, signal]) => (code === 0 ? undefined : diagnostic.trim() || `Colab exited with ${signal ?? code}`),
            (error: unknown) => (error instanceof Error ? error.message : String(error)),
        )
        .then((failure) => {
            invalidate();
            if (failure && (opened || releasing)) {
                progress(context, failure.split("\n").at(-1));
                context?.ui.notify(failure, "error");
            } else {
                progress(context);
            }
            return failure;
        });

    const ready = Promise.race([address, closed.then((failure) => runtimeError(failure ?? "The runtime ended during setup."))]);
    const activity = (next: boolean) => {
        if (!opened || busy === next || closing.signal.aborted) return;
        busy = next;
        owner.stdin.write(next ? "busy\n" : "idle\n");
    };
    const idle = () => {
        if (active === 0 && !inTurn()) activity(false);
    };
    const retain = () => {
        active += 1;
        return (aborted: boolean) => {
            active -= 1;
            if (aborted && active === 0) close();
            else idle();
        };
    };
    return { model: model.id, ready, closed, close, idle, retain, activity, signal: closing.signal };
}

async function* relay(
    events: AsyncIterable<AssistantMessageEvent>,
    runtime: ReturnType<typeof connect>,
    signal?: AbortSignal,
): AsyncGenerator<AssistantMessageEvent> {
    for await (const event of events) {
        if (event.type !== "error" || signal?.aborted || !runtime.signal.aborted) {
            yield event;
            continue;
        }
        const failure = await waitFor(runtime.closed, signal);
        yield {
            type: "error",
            reason: "error",
            error: {
                ...event.error,
                stopReason: "error",
                errorMessage: runtimeError(failure ?? "The runtime closed during inference.").message,
            },
        };
    }
}

// --- [PROVIDER] --------------------------------------------------------------------------

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
    const interactive =
        !process.env.T3_PI_CACHE_SESSION_ID &&
        !process.argv.some(
            (arg) => arg === "--no-extensions" || /\/t3-pi-(?:compaction-[^/]+\/compaction|suggestion-[^/]+\/suggestion-guard)\.ts$/.test(arg),
        );
    let context: ExtensionContext | undefined;
    let inTurn = false;
    let runtime: ReturnType<typeof connect> | undefined;

    const forget = (active: ReturnType<typeof connect>) => {
        if (runtime === active) runtime = undefined;
    };
    const acquire = async (model: Parameters<typeof connect>[0], signal?: AbortSignal) => {
        const prior = runtime;
        if (prior && !prior.signal.aborted) return prior;
        const failure = prior && (await waitFor(prior.closed, signal));
        signal?.throwIfAborted();
        if (failure) throw runtimeError(failure);
        if (runtime) return runtime;
        const active = connect(model, context, () => inTurn);
        runtime = active;
        // Pi may continue a failed run before it emits agent_settled.
        void active.closed.then((failure) => {
            if (!failure || !inTurn) forget(active);
        });
        return active;
    };
    const release = async () => {
        const active = runtime;
        active?.close();
        await active?.closed;
    };

    pi.on("session_start", (_, ctx) => {
        context = ctx;
    });
    pi.on("agent_start", () => {
        inTurn = true;
        runtime?.activity(true);
    });
    pi.on("agent_settled", ({ aborted }) => {
        inTurn = false;
        const active = runtime;
        if (active?.signal.aborted) {
            void active.closed.then(() => forget(active));
            return;
        }
        return aborted ? active?.close() : active?.idle();
    });
    pi.on("session_shutdown", release);
    pi.on("session_tree", release);
    pi.on("model_select", ({ model }) => (model.provider === provider && model.id === runtime?.model ? undefined : release()));
    pi.on("session_compact", ({ reason }) => (reason === "manual" ? release() : undefined));
    pi.on("session_compact_failed", ({ reason }) => (reason === "manual" ? release() : undefined));

    pi.registerProvider(provider, {
        name: "Colab",
        api: "openai-completions",
        apiKey: localKey,
        baseUrl: "http://127.0.0.1",
        models: models.map((model) => ({
            ...model,
            contextWindow: Number("@window@"),
            maxTokens: Number("@reasoning@"),
            cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
            input: ["text", "image"],
            reasoning: true,
            thinkingLevelMap: { minimal: null, low: "low", medium: null, high: "high", max: "max" },
            compat: {
                supportsReasoningEffort: false,
                thinkingFormat: "chat-template",
                chatTemplateKwargs: {
                    enable_thinking: { $var: "thinking.enabled" },
                    reasoning_effort: { $var: "thinking.effort" },
                },
            },
        })),
        streamSimple: (model, transcript, options) => {
            const signal = options?.signal;
            let finish: ((aborted: boolean) => void) | undefined;
            return lazyStream(
                model,
                async () => {
                    if (!interactive) throw new Error("Colab opens for interactive turns only.");
                    signal?.throwIfAborted();
                    const active = await acquire(model, signal);
                    finish = active.retain();
                    const baseUrl = await waitFor(active.ready, signal);
                    if (baseUrl instanceof Error) throw baseUrl;
                    if (active.signal.aborted) {
                        throw runtimeError((await waitFor(active.closed, signal)) ?? "The runtime closed before inference.");
                    }
                    active.activity(true);
                    progress(context);
                    const events = transport.streamSimple({ ...model, baseUrl }, transcript, {
                        ...options,
                        apiKey: localKey,
                        signal: signal ? AbortSignal.any([signal, active.signal]) : active.signal,
                        maxRetries: 0,
                        maxTokens: options?.maxTokens ?? (options?.reasoning ? model.maxTokens : replyBudget),
                    });
                    return relay(events, active, signal);
                },
                { onResult: () => finish?.(signal?.aborted ?? false) },
                signal,
            );
        },
    });
}
