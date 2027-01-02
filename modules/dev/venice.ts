import { readFileSync, statSync } from "node:fs";
import { mkdir, rename, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { openAICompletionsApi } from "@earendil-works/pi-ai/compat";
import { getAgentDir, type ExtensionAPI, type ProviderModelConfig } from "@earendil-works/pi-coding-agent";

// --- [CATALOG] -------------------------------------------------------------------------

const provider = "venice";
const baseUrl = "https://api.venice.ai/api/v1";
const variant = /obliteratus|unrestricted|uncensored|abliterated/i;
const excluded = /(?:^|-)(?:e2ee|abliteration-abliterated-model|role-?play|legacy|small|mini|nano|tiny|lite|\d{1,2}b)(?:-|$)/i;
const flash = /(?:^|-)flash(?:-|$)/i;

interface Model {
    id: string;
    created: number;
    type: string;
    model_spec: {
        name: string;
        availableContextTokens: number;
        maxCompletionTokens: number;
        offline: boolean;
        deprecation?: unknown;
        traits: string[];
        pricing: {
            input: { usd: number };
            output: { usd: number };
            cache_input?: { usd: number };
            cache_write?: { usd: number };
        };
        capabilities: {
            supportsFunctionCalling: boolean;
            supportsReasoning: boolean;
            supportsReasoningEffort: boolean;
            reasoningEffortOptions?: string[];
            supportsVision: boolean;
        };
    };
}

const eligible = ({ id, type, model_spec }: Model) =>
    type === "text" &&
    variant.test(id) &&
    !excluded.test(id) &&
    !model_spec.offline &&
    !model_spec.deprecation &&
    model_spec.capabilities.supportsFunctionCalling &&
    model_spec.capabilities.supportsReasoning &&
    model_spec.availableContextTokens >= 256_000 &&
    model_spec.maxCompletionTokens >= 65_536;

const family = ({ id }: Model) =>
    id
        .replace(variant, "")
        .match(/[a-z]+/i)?.[0]
        .toLowerCase() ?? id;
const recommended = ({ model_spec }: Model) => model_spec.traits.includes("default");

function strongest(releases: Model[]) {
    const flagshipFlash = releases.some((release) => flash.test(release.id) && recommended(release));
    return releases
        .filter(({ id }) => flagshipFlash || !flash.test(id))
        .toSorted((a, b) => Number(flash.test(a.id)) - Number(flash.test(b.id)) || b.created - a.created)
        .slice(0, 1);
}

function model({ id, model_spec }: Model): ProviderModelConfig {
    const { name, capabilities, pricing, availableContextTokens, maxCompletionTokens } = model_spec;
    const efforts = capabilities.reasoningEffortOptions;
    return {
        id,
        name,
        contextWindow: availableContextTokens,
        maxTokens: maxCompletionTokens,
        reasoning: capabilities.supportsReasoning,
        input: capabilities.supportsVision ? ["text", "image"] : ["text"],
        compat: { supportsReasoningEffort: capabilities.supportsReasoningEffort },
        thinkingLevelMap:
            efforts &&
            Object.fromEntries(
                ["off", "minimal", "low", "medium", "high", "xhigh", "max"].map((level) => {
                    const effort = level === "off" ? "none" : level;
                    return [level, efforts.includes(effort) ? effort : null];
                }),
            ),
        cost: {
            input: pricing.input.usd,
            output: pricing.output.usd,
            cacheRead: pricing.cache_input?.usd ?? 0,
            cacheWrite: pricing.cache_write?.usd ?? 0,
        },
    };
}

function select(catalog: string) {
    const { data }: { data: Model[] } = JSON.parse(catalog);
    return [...Map.groupBy(data.filter(eligible), family).values()]
        .flatMap(strongest)
        .sort((a, b) => Number(recommended(b)) - Number(recommended(a)) || a.model_spec.pricing.input.usd - b.model_spec.pricing.input.usd)
        .map(model);
}

// --- [FILES] ---------------------------------------------------------------------------

function read<T>(path: string, parse: (contents: string) => T) {
    try {
        return parse(readFileSync(path, "utf8"));
    } catch {
        return undefined;
    }
}

async function persist(path: string, catalog: string) {
    const pending = `${path}.${process.pid}`;
    await mkdir(dirname(path), { recursive: true });
    await writeFile(pending, catalog);
    await rename(pending, path);
}

async function refresh(path: string, response: Response) {
    const catalog = await response.text();
    const models = select(catalog);
    await persist(path, catalog).catch(() => undefined);
    return models;
}

function discover() {
    const path = join(getAgentDir(), "cache", "venice-models.json");
    const cached = read(path, (catalog) => ({
        models: select(catalog),
        fresh: Date.now() - statSync(path).mtimeMs < 6 * 60 * 60 * 1000,
    }));
    const models = cached?.models ?? [];
    return cached?.fresh
        ? cached.models
        : fetch(`${baseUrl}/models?type=text`, { signal: AbortSignal.timeout(2000) })
              .then((response) => (response.ok ? refresh(path, response) : models))
              .catch(() => models);
}

// --- [PROVIDER] ------------------------------------------------------------------------

function register(pi: ExtensionAPI, models: ProviderModelConfig[]) {
    const hideOthers = (names: string[]) =>
        new Set(names.filter((name) => name !== provider)).forEach((name) => pi.registerProvider(name, { models: [] }));
    const configured = read(join(getAgentDir(), "models.json"), (json) => Object.keys(JSON.parse(json).providers));
    hideOthers(configured ?? []);
    pi.on("session_start", (_, { modelRegistry }) => hideOthers(modelRegistry.getAvailable().map((entry) => entry.provider)));
    pi.registerProvider(provider, {
        name: "Venice",
        baseUrl,
        api: provider,
        streamSimple: openAICompletionsApi().streamSimple,
        apiKey: "$VENICE_API_KEY",
        models,
        getDefaultModelId: () => models[0]?.id,
    });
}

export default async function venice(pi: ExtensionAPI) {
    return process.argv.includes(`${provider}/*`) ? register(pi, await discover()) : undefined;
}
