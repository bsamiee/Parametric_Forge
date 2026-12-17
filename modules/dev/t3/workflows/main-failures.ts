// --- [IMPORTS] -------------------------------------------------------------------------

import { execFile } from "node:child_process";
import { glob, readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { env } from "node:process";
import { promisify } from "node:util";

const { agent, every, runs, skip, start, step, subject, Tick, title, within, workflow } = T3;

// --- [MODELS] --------------------------------------------------------------------------

const Failure = Schema.Struct({
    project: Schema.String,
    repository: Schema.String,
    branch: Schema.String,
    workflow: Schema.String,
    run: Schema.Number,
    url: Schema.String,
});
const Repository = Schema.Struct({
    nameWithOwner: Schema.String,
    defaultBranchRef: Schema.Struct({ name: Schema.String }),
});
const Run = Schema.Struct({
    databaseId: Schema.Number,
    workflowName: Schema.String,
    conclusion: Schema.String,
    url: Schema.String,
});
const Settings = Schema.Struct({ addProjectBaseDirectory: Schema.String });

// --- [OPERATIONS] ----------------------------------------------------------------------

const exec = promisify(execFile);
const decode = <S extends Schema.Top>(schema: S) => Schema.decodeUnknownEffect(Schema.fromJsonString(schema));
// gh prints the fields a struct declares, so each schema names its own query.
const gh = <S extends Schema.Top>(schema: S, shape: { readonly fields: object }, cwd: string, ...args: ReadonlyArray<string>) =>
    Effect.tryPromise(() => exec("gh", [...args, "--json", Object.keys(shape.fields).join(",")], { cwd })).pipe(
        Effect.flatMap(({ stdout }) => decode(schema)(stdout)),
    );
const completed = (failure: Pick<typeof Failure.Type, "project" | "branch">, ...args: ReadonlyArray<string>) =>
    gh(Schema.Array(Run), Run, failure.project, "run", "list", "--branch", failure.branch, "--status", "completed", ...args);
const keyOf = (failure: typeof Failure.Type) => `${failure.repository}/${failure.workflow}/${failure.run}/`;

// Every checkout below the folder T3 adds projects from, as T3's own settings name it.
const checkouts = Effect.tryPromise(() => readFile(join(env.T3CODE_HOME!, "userdata", "settings.json"), "utf8")).pipe(
    Effect.flatMap(decode(Settings)),
    Effect.flatMap(({ addProjectBaseDirectory: root }) =>
        Effect.tryPromise(() => Array.fromAsync(glob("*/.git", { cwd: root }), (git) => join(root, dirname(git)))),
    ),
);

// The newest completed run of each workflow on a repository's default branch, where it failed.
const failures = (project: string) =>
    gh(Repository, Repository, project, "repo", "view").pipe(
        Effect.flatMap(({ nameWithOwner: repository, defaultBranchRef: { name: branch } }) =>
            completed({ project, branch }).pipe(
                Effect.map((finished) =>
                    Object.values(Object.groupBy(finished, ({ workflowName }) => workflowName)).flatMap(([newest]) =>
                        newest.conclusion === "failure"
                            ? [{ project, repository, branch, workflow: newest.workflowName, run: newest.databaseId, url: newest.url }]
                            : [],
                    ),
                ),
            ),
        ),
    );

// --- [WORKFLOWS] -----------------------------------------------------------------------

// One fix at a time per repository; a fix queued behind a newer failure of its workflow steps aside.
const fix = workflow(
    "main-fix",
    { version: 1, payload: Failure },
    Effect.fn(function* (failure) {
        yield* title(`${failure.repository} ${failure.workflow}`);
        yield* subject(failure.url);
        yield* within(
            failure.repository,
            { limit: 1 },
            Effect.gen(function* () {
                const newest = yield* step(
                    "newest",
                    { returns: Schema.Boolean },
                    completed(failure, "--workflow", failure.workflow, "--limit", "1").pipe(
                        Effect.map(([run]) => run?.databaseId === failure.run && run.conclusion === "failure"),
                    ),
                );
                yield* newest ? Effect.void : skip(`a newer ${failure.workflow} run superseded ${failure.url}`);
                yield* agent("fix", {
                    project: failure.project,
                    workspace: { type: "worktree", baseRef: failure.branch },
                    timeout: "3 hours",
                    brief: [
                        `The ${failure.workflow} run on ${failure.branch} of ${failure.repository} failed: ${failure.url}.`,
                        `Read \`gh run view ${failure.run} --log-failed\`, fix the cause in this worktree and push the fix to ${failure.branch}.`,
                        "Hand a failure that only another linked environment's operating system reproduces to that environment through delegate_task.",
                    ].join(" "),
                });
            }),
        );
    }),
);

workflow(
    "main-failures",
    { version: 1, payload: Tick, triggers: [every("10 minutes")] },
    Effect.fn(function* () {
        const fresh = yield* step(
            "failures",
            { returns: Schema.Array(Failure) },
            checkouts.pipe(
                Effect.flatMap((projects) => Effect.forEach(projects, failures, { concurrency: "unbounded" })),
                Effect.flatMap((found) =>
                    Effect.forEach(found.flat(), (failure) =>
                        runs({ workflow: fix, keyPrefix: keyOf(failure), limit: 1 }).pipe(
                            Effect.map((started) => (started.length === 0 ? [failure] : [])),
                        ),
                    ),
                ),
                Effect.map((unseen) => unseen.flat()),
            ),
        );
        yield* fresh.length === 0
            ? skip("no new failure on a default branch")
            : step(
                  "start",
                  { returns: Schema.Void },
                  Effect.forEach(fresh, (failure) => start(fix, failure, { key: keyOf(failure), subject: failure.url }), {
                      discard: true,
                  }),
              );
    }),
);
