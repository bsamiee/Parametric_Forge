import { spawn } from "node:child_process";
import { once } from "node:events";
import { createInterface } from "node:readline";
import { lazyStream } from "@earendil-works/pi-ai";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

// google.nix states the model's native window and the reasoning-off reply budget, which Pi's compaction settings also read
const nativeWindow = Number("@window@");
const replyBudget = Number("@reply@");

// T3 can terminate Pi's entire process group. A separate owner sees pipe EOF even on SIGKILL.
function connect(id: string, contextWindow: number, ui?: ExtensionContext["ui"]) {
    const owner = spawn("@runtime@", [id, String(contextWindow)], { detached: true });
    const closed = once(owner, "close");
    let diagnostic = "";
    const progress = createInterface({ input: owner.stderr });
    progress.on("line", (line) => {
        diagnostic = (diagnostic + line + "\n").slice(-1600);
        if (/^(Requesting |Waiting |Downloading |Loading |Ready |\[colab\])/.test(line)) ui?.setWorkingMessage(line);
    });
    const ready = createInterface({ input: owner.stdout })
        [Symbol.asyncIterator]()
        .next()
        .then(async (line) => {
            if (line.done) {
                await closed;
                throw new Error(diagnostic.trim() || "Colab stopped during setup");
            }
            return line.value;
        });
    const close = () => {
        owner.stdin.end();
    };
    return { ready, close, closed, error: () => diagnostic.trim() };
}

export default function colab(pi: ExtensionAPI) {
    const transport = openAICompletionsApi();
    let ui: ExtensionContext["ui"] | undefined;
    let runtime: ReturnType<typeof connect> | undefined;

    const open = (id: string, contextWindow: number) => {
        const next = connect(id, contextWindow, ui);
        // The runtime ends itself after its idle limit. The next request then starts a fresh one.
        void next.closed.then(() => {
            if (runtime === next) runtime = undefined;
        });
        return next;
    };

    const release = async () => {
        const current = runtime;
        if (!current) return;
        current.close();
        const [code] = await current.closed;
        if (code !== 0) ui?.notify(current.error() || "Colab stopped unexpectedly", "error");
        if (current === runtime) runtime = undefined;
        ui?.setWorkingMessage();
    };

    pi.on("session_start", async (_, ctx) => {
        ui = ctx.ui;
    });
    pi.on("session_shutdown", release);
    pi.on("session_tree", release);
    pi.on("session_compact", (event) => (event.reason === "manual" ? release() : undefined));
    pi.on("session_compact_failed", (event) => (event.reason === "manual" ? release() : undefined));

    pi.registerProvider("colab", {
        name: "Colab",
        api: "openai-completions",
        apiKey: "local",
        baseUrl: "http://127.0.0.1",
        models: [
            {
                id: "@model@",
                name: "DeepSeek V4.1 Flash 1214 · Uncensored (abliterated)",
                // The OpenAI transport shares one output budget, which reasoning extends past a plain reply
                contextWindow: nativeWindow,
                maxTokens: replyBudget + 131_072,
                cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
                input: ["text", "image"],
                reasoning: true,
                // The chat template maps named budgets onto its 1-100 reasoning effort.
                thinkingLevelMap: { minimal: null, low: "low", medium: "medium", high: "high", max: "max" },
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
        streamSimple: (model, context, options) =>
            lazyStream(
                model,
                async () => {
                    // Titles, background summaries and suggested prompts must not start paid assignments.
                    if (
                        process.env.T3_PI_CACHE_SESSION_ID ||
                        process.argv.includes("--no-extensions") ||
                        process.argv.some((arg) => arg.endsWith("/compaction.ts") && arg.includes("/t3-pi-compaction-"))
                    ) {
                        throw new Error("Colab runs on interactive turns only");
                    }
                    const signal = options?.signal;
                    signal?.throwIfAborted();
                    const active = (runtime ??= open(model.id, model.contextWindow));
                    signal?.addEventListener("abort", active.close, { once: true });
                    try {
                        const baseUrl = await active.ready;
                        signal?.throwIfAborted();
                        ui?.setWorkingMessage();
                        return transport.streamSimple({ ...model, baseUrl }, context, {
                            ...options,
                            maxTokens: options?.maxTokens ?? (options?.reasoning ? model.maxTokens : replyBudget),
                        });
                    } finally {
                        signal?.removeEventListener("abort", active.close);
                    }
                },
                undefined,
                options?.signal,
            ),
    });
}
