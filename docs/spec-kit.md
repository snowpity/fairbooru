# Working on Fairbooru with Spec Kit

Use Spec Kit for a change that needs a shared description of the outcome: a feature, a cross-boundary change, or a decision about the archive. Start with one independently useful slice, not a retroactive specification of Philomena. A spelling fix does not need a feature dossier.

Read the [architecture map](architecture.md) for what exists and the [constitution](../.specify/memory/constitution.md) for what a change must account for. Keep using [AGENTS.md](../AGENTS.md) for commands, [CONTEXT_STYLE.md](../CONTEXT_STYLE.md) for domain APIs, [test/CONVENTIONS.md](../test/CONVENTIONS.md) for tests and [openapi.yaml](../openapi.yaml) for the public JSON contract. None of these is replaced by a feature plan.

## Start in a teammate's clone

Open the **repository root** in a GitHub Copilot client with repository skills enabled (Copilot CLI or a supporting IDE). Start a new chat after pulling the skills. They are already under [`.github/skills/`](../.github/skills); **do not run `specify init` again**. The helpers use Python 3.11+ (`python3`, or the equivalent `py -3` on Windows). This is contributor tooling, not an application dependency.

For CLI inspection or maintenance, install the matching [official release v1.4.8](https://github.com/github/spec-kit/releases/tag/v1.4.8) in a tool environment, then check the checkout (if you use a Python virtual environment rather than `uv`, install the same pin with `python -m pip install "specify-cli==1.4.8"`):

```shell
uv tool install "specify-cli==1.4.8"
specify integration status
specify workflow info speckit
```

Expect the `copilot` integration, Python scripts and nine `speckit-*` core skills. The **slash commands below run in Copilot chat**, not in a shell. No optional Git extension or runtime event hook is enabled: creating a specification does not require the agent to create a branch, commit or push.

## Take one change through the workflow

| In Copilot chat, one step at a time                                                  | What the next teammate should find                                                                                                                                                                                                                                                                                          |
| ------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/speckit-specify` followed by the outcome, audience, non-goals and success examples | `specs/NNN-short-name/spec.md` with prioritized user stories, acceptance scenarios, the inherited baseline and any policy decisions still needed. The command also creates a requirements checklist.                                                                                                                        |
| `/speckit-clarify` when a decision changes observable behavior                       | Record the answer in the spec. For example, “staff only” does not say whether logged-out viewers may fetch a thumbnail or whether existing links continue to work. A material unanswered policy question blocks that part of the change.                                                                                    |
| `/speckit-plan` with the context boundaries and compatibility constraints            | `plan.md` names the affected source paths and applies the constitution check. Use `research.md` for decisions, `data-model.md` for changed data, `contracts/` for changed interfaces, and `quickstart.md` for a repeatable verification path. Link the authoritative OpenAPI operation rather than forking the full schema. |
| `/speckit-tasks`, then `/speckit-analyze`                                            | `tasks.md` links tasks to independently testable stories, actual files and verification. Analyze checks spec/plan/task consistency; resolve any consequential differences before editing code.                                                                                                                              |
| `/speckit-implement`, then `/speckit-converge`                                       | Implement the selected tasks, run the focused checks, and capture what passed or remains unverified. If convergence adds work, repeat these steps. Review the implementation and feature artifacts together.                                                                                                                |

Example **prompt**, not an approved feature:

> `/speckit-specify` Let someone viewing a visible image copy its displayed tag names for an asset brief. Copy only what that viewer can already see. Do not change tags, search, downloads or the JSON API. Include a success case and a case where tags are not visible.

The resulting plan should point to the existing image view/template and relevant frontend code, not propose a new database or API. In contrast, a proposal to preserve the **exact submitted file** needs a storage contract, compatibility for existing assets and a byte-for-byte retrieval check. Similar user language can lead to very different work.

**Team handoff:** share the feature directory with the change, not the ignored `.specify/feature.json` pointer. On another clone or after switching features, set `SPECIFY_FEATURE_DIRECTORY` to the intended repo-relative directory **in the environment that launches Copilot** (e.g. `$env:SPECIFY_FEATURE_DIRECTORY = 'specs/003-example'` in PowerShell, or `export SPECIFY_FEATURE_DIRECTORY=specs/003-example` in a POSIX shell). Clear it before starting a new feature. Check the directory before generating tasks; a Git branch alone does not select it.

## Maintaining this setup

The supported [Copilot integration](https://github.com/github/spec-kit/blob/v1.4.8/docs/integrations/copilot.md) was scaffolded with `specify init <empty-directory> --integration copilot --script py --integration-options="--events false"`. The bundled skills, helpers, manifests and workflow are upstream assets ([license](../.specify/LICENSE)). Fairbooru owns the constitution, these docs and the [project-local template overrides](../.specify/templates/overrides). Change the overrides, not generated skills or core templates.

To upgrade, choose a release, update your isolated CLI, run `specify integration status` and follow the [official upgrade guide](https://github.com/github/spec-kit/blob/v1.4.8/docs/upgrade.md) (`specify integration upgrade copilot`). Inspect the managed diff, reconcile the local overrides with upstream, and update the pin here. Do not force through local file conflicts.

To check a template without creating a feature, run `python3 .specify/scripts/python/resolve_template.py plan-template --json` from the root and look for the Fairbooru change contracts in `TEMPLATE_CONTENT`. To smoke-test a handoff, copy `.specify/` to a new temporary directory **outside the checkout**, open a fresh shell there with no `SPECIFY_*` feature overrides, and run:

```shell
python3 .specify/scripts/python/create_new_feature.py --json --short-name handoff-check "Check the team workflow"
python3 .specify/scripts/python/setup_plan.py --json
python3 .specify/scripts/python/setup_tasks.py --json
```

The first two helpers create `spec.md` and `plan.md` in the same disposable `specs/001-handoff-check/` directory; the third returns `TASKS_TEMPLATE_CONTENT` for Copilot to turn into `tasks.md`, not a finished task list. Once `tasks.md` exists, `python3 .specify/scripts/python/check_prerequisites.py --json --require-spec --require-tasks --include-tasks` checks the implementation handoff. Discard the temporary directory. No application services, live art, model call or Git branch are needed for this check.
