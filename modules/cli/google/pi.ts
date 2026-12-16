import { spawn } from "node:child_process";
import { addAbortListener, once } from "node:events";
import { readFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { lazyStream, type AssistantMessageEvent } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const catalog: { id: string; reply: number }[] = JSON.parse(readFileSync("@models@", "utf8"));
const replies = new Map(catalog.map((model) => [model.id, model.reply]));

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
function connect(model: string, context: ExtensionContext | undefined, inTurn: () => boolean) {
    const owner = spawn("@runtime@", [model], { detached: true });
    const { promise: address, resolve: announce } = Promise.withResolvers<string | Error>();
    const closing = new AbortController();
    let diagnostic = "";
    let refusal: Error | undefined;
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
    control.once("line", (line) => {
        if (line.startsWith("error ")) {
            refusal = new Error(line.slice(6));
            invalidate();
            return announce(refusal);
        }
        if (!/^http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/v1$/.test(line)) {
            announce(runtimeError("The launcher returned an invalid loopback endpoint."));
            return close();
        }
        opened = true;
        control.once("line", invalidate);
        announce(line);
    });
    control.once("close", invalidate);
    owner.stdin.on("error", invalidate);

    const closed = once(owner, "close")
        .then(
            ([code, signal]) =>
                refusal ?? (code === 0 ? undefined : runtimeError(diagnostic.trim() || `Colab exited with ${signal ?? code}`)),
            (error: unknown) => (error instanceof Error ? error : runtimeError(String(error))),
        )
        .then((failure) => {
            invalidate();
            if (failure && (opened || releasing)) {
                progress(context, failure.message.split("\n").at(-1));
                context?.ui.notify(failure.message, "error");
            } else {
                progress(context);
            }
            return failure;
        });

    const ready = Promise.race([address, closed.then((failure) => failure ?? runtimeError("The runtime ended during setup."))]);
    const activity = (next: boolean) => {
        if (!opened || busy === next || closing.signal.aborted) return;
        busy = next;
        owner.stdin.write(next ? "busy\n" : "idle\n");
    };
    const idle = () => {
        if (active === 0 && !inTurn()) activity(false);
    };
    // A stopped turn keeps the machine for its idle window, since Colab may not grant the same GPU twice
    const retain = () => {
        active += 1;
        return () => {
            active -= 1;
            idle();
        };
    };
    return { model, ready, closed, close, idle, retain, activity, signal: closing.signal };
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
                errorMessage: (failure ?? runtimeError("The runtime closed during inference.")).message,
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
    const acquire = async (model: string, signal?: AbortSignal) => {
        const prior = runtime;
        if (prior && prior.model === model && !prior.signal.aborted) return prior;
        if (prior && prior.model !== model) prior.close();
        const failure = prior && (await waitFor(prior.closed, signal));
        signal?.throwIfAborted();
        if (failure && prior.model === model) throw failure;
        if (runtime && runtime.model === model) return runtime;
        const active = connect(model, context, () => inTurn);
        runtime = active;
        // Pi may continue a failed run before it emits agent_settled.
        void active.closed.then((closedFailure) => {
            if (!closedFailure || !inTurn) forget(active);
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
        return active?.idle();
    });
    pi.on("session_shutdown", release);
    pi.on("session_tree", release);
    pi.on("model_select", ({ model }) => (model.provider === provider && model.id === runtime?.model ? undefined : release()));
    pi.on("session_compact", ({ reason }) => (reason === "manual" ? release() : undefined));
    pi.on("session_compact_failed", ({ reason }) => (reason === "manual" ? release() : undefined));

    // Models, auth, compat and thinking effort maps live in ~/.pi/agent/models.json; this extension supplies the ephemeral runtime and plain-reply cap.
    pi.registerProvider(provider, {
        api: "openai-completions",
        streamSimple: (model, transcript, options) => {
            const signal = options?.signal;
            let finish: (() => void) | undefined;
            return lazyStream(
                model,
                async () => {
                    if (!interactive) throw new Error("Colab opens for interactive turns only.");
                    signal?.throwIfAborted();
                    const active = await acquire(model.id, signal);
                    finish = active.retain();
                    const baseUrl = await waitFor(active.ready, signal);
                    if (baseUrl instanceof Error) throw baseUrl;
                    if (active.signal.aborted) {
                        throw (await waitFor(active.closed, signal)) ?? runtimeError("The runtime closed before inference.");
                    }
                    active.activity(true);
                    progress(context);
                    const events = transport.streamSimple({ ...model, baseUrl }, transcript, {
                        ...options,
                        signal: signal ? AbortSignal.any([signal, active.signal]) : active.signal,
                        maxRetries: 0,
                        maxTokens: options?.maxTokens ?? (options?.reasoning ? model.maxTokens : (replies.get(model.id) ?? model.maxTokens)),
                    });
                    return relay(events, active, signal);
                },
                { onResult: () => finish?.() },
                signal,
            );
        },
    });
}
