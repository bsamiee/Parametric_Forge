import { spawn } from "node:child_process";
import { addAbortListener, once } from "node:events";
import { createInterface } from "node:readline";
import { isRetryableAssistantError, lazyStream, type AssistantMessageEvent } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const provider = "@provider@";
const localKey = "local";
const nativeWindow = Number("@window@");
const replyBudget = Number("@reply@");

function progress(context: ExtensionContext | undefined, message?: string): void {
    if (context?.mode === "rpc") context.ui.setStatus(provider, message);
    else context?.ui.setWorkingMessage(message);
}

function paidAttemptError(detail: string): string {
    // Pi treats billing errors as terminal. Replaying can start a second paid assignment.
    return `${detail}\nCheck the Colab assignment and billing before retrying.`;
}

async function* singleAttempt(events: AsyncIterable<AssistantMessageEvent>) {
    for await (const event of events) {
        yield event.type === "error" && isRetryableAssistantError(event.error)
            ? { ...event, error: { ...event.error, errorMessage: paidAttemptError(event.error.errorMessage ?? "Colab failed") } }
            : event;
    }
}

// T3 can terminate Pi's entire process group. A separate owner sees pipe EOF even on SIGKILL.
function connect(id: string, contextWindow: number, context: ExtensionContext | undefined, inTurn: () => boolean) {
    const owner = spawn("@runtime@", [id, String(contextWindow)], { detached: true });
    const { promise: address, resolve: announce } = Promise.withResolvers<string>();
    const closing = new AbortController();
    let diagnostic = "";
    let opened = false;
    let requestedRelease = false;
    let requests = 0;
    let busy = false;

    createInterface({ input: owner.stderr }).on("line", (line) => {
        diagnostic = (diagnostic + line + "\n").slice(-1600);
        if (/^(Requesting |Downloading |Loading |Ready |\[colab\])/.test(line)) progress(context, line);
    });

    const control = createInterface({ input: owner.stdout });
    const invalidate = () => closing.abort(new Error("The Colab runtime is closing"));
    control.on("line", (line) => {
        if (line === "closing") return invalidate();
        opened = true;
        return announce(line);
    });
    control.once("close", invalidate);
    owner.stdin.on("error", invalidate);

    const closed = once(owner, "close").then(
        ([code, signal]) => code === 0 ? undefined : diagnostic.trim() || `Colab exited with ${signal ?? code}`,
        (error: unknown) => error instanceof Error ? error.message : String(error),
    ).then((failure) => {
        invalidate();
        if (failure && (opened || requestedRelease)) {
            progress(context, failure.split("\n").at(-1));
            context?.ui.notify(failure, "error");
        } else {
            progress(context);
        }
        return failure;
    });
    const ready = Promise.race([
        address,
        closed.then((failure) => { throw new Error(paidAttemptError(failure ?? "The runtime ended during setup.")); }),
    ]);
    const close = () => {
        requestedRelease = true;
        invalidate();
        if (owner.stdin.writable) owner.stdin.end();
    };
    const activity = (next: boolean) => {
        if (busy === next || closing.signal.aborted) return;
        busy = next;
        owner.stdin.write(next ? "busy\n" : "idle\n");
    };
    const idle = () => {
        if (requests === 0 && !inTurn()) activity(false);
    };
    const retain = () => {
        requests += 1;
        return (aborted: boolean) => {
            requests -= 1;
            if (aborted && requests === 0) close();
            else idle();
        };
    };
    return { ready, closed, close, idle, retain, activity, signal: closing.signal };
}

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
    const interactive = !process.env.T3_PI_CACHE_SESSION_ID && !process.argv.some((arg) =>
        arg === "--no-extensions" || /\/t3-pi-(?:compaction-[^/]+\/compaction|suggestion-[^/]+\/suggestion-guard)\.ts$/.test(arg),
    );
    let context: ExtensionContext | undefined;
    let inTurn = false;
    let runtime: ReturnType<typeof connect> | undefined;

    const acquire = async (id: string, contextWindow: number, signal?: AbortSignal) => {
        if (runtime && !runtime.signal.aborted) return runtime;
        const failure = await runtime?.closed;
        signal?.throwIfAborted();
        if (failure) throw new Error(paidAttemptError(failure));
        if (runtime) return runtime;
        const active = connect(id, contextWindow, context, () => inTurn);
        runtime = active;
        void active.closed.then(() => { runtime = undefined; });
        return active;
    };

    const release = async () => {
        const active = runtime;
        active?.close();
        await active?.closed;
    };

    pi.on("session_start", (_, ctx) => { context = ctx; });
    pi.on("agent_start", () => { inTurn = true; });
    pi.on("agent_settled", ({ aborted }) => {
        inTurn = false;
        return aborted ? runtime?.close() : runtime?.idle();
    });
    pi.on("session_shutdown", release);
    pi.on("session_tree", release);
    pi.on("model_select", ({ model }) => model.provider === provider ? undefined : release());
    pi.on("session_compact", (event) => (event.reason === "manual" ? release() : undefined));
    pi.on("session_compact_failed", (event) => (event.reason === "manual" ? release() : undefined));

    pi.registerProvider(provider, {
        name: "Colab",
        api: "openai-completions",
        apiKey: localKey,
        baseUrl: "http://127.0.0.1",
        models: [
            {
                id: "@model@",
                name: "DeepSeek V4.1 Flash 1214 · Uncensored (abliterated)",
                // The OpenAI transport shares one output budget, which reasoning extends past a plain reply
                contextWindow: nativeWindow,
                maxTokens: Number("@reasoning@"),
                cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
                input: ["text", "image"],
                reasoning: true,
                // The chat template maps named budgets onto its 1-100 reasoning effort.
                thinkingLevelMap: { minimal: null, low: "low", medium: null, high: "high", max: "max" },
                compat: {
                    supportsReasoningEffort: false,
                    thinkingFormat: "chat-template",
                    chatTemplateKwargs: {
                        enable_thinking: { $var: "thinking.enabled" },
                        reasoning_effort: { $var: "thinking.effort" },
                    },
                },
            },
        ],
        streamSimple: (model, transcript, options) => {
            const signal = options?.signal;
            let finish: ((aborted: boolean) => void) | undefined;
            return lazyStream(
                model,
                async () => {
                    if (!interactive) throw new Error("Colab runs on interactive turns only");
                    signal?.throwIfAborted();
                    const active = await acquire(model.id, model.contextWindow, signal);
                    finish = active.retain();
                    const { promise: cancelled, reject } = Promise.withResolvers<never>();
                    const cancellation = signal && addAbortListener(signal, () => reject(signal.reason));
                    const requestSignal = signal ? AbortSignal.any([signal, active.signal]) : active.signal;
                    try {
                        const baseUrl = await Promise.race([active.ready, cancelled]);
                        requestSignal.throwIfAborted();
                        active.activity(true);
                        progress(context);
                        return singleAttempt(transport.streamSimple({ ...model, baseUrl }, transcript, {
                            ...options,
                            apiKey: localKey,
                            signal: requestSignal,
                            maxRetries: 0,
                            maxTokens: options?.maxTokens ?? (options?.reasoning ? model.maxTokens : replyBudget),
                        }));
                    } finally {
                        cancellation?.[Symbol.dispose]();
                    }
                },
                { onResult: () => finish?.(signal?.aborted ?? false) },
                signal,
            );
        },
    });
}
