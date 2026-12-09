# Implementation Plan: [Feature]

**Date**: [DATE] | **Spec**: [spec.md](spec.md) | **Feature directory**: `specs/[NNN-short-name]`

## Summary

[Identify the story/requirement, the approach and what remains unchanged.]

## Technical Context

[Use `docs/architecture.md` to trace the actual entry point, owning context, readers and workers. Name the dependencies, storage and testing surfaces this change uses. Mark unresolved technical questions `NEEDS CLARIFICATION`.]

## Constitution Check

Apply `.specify/memory/constitution.md` before design and again after the contracts are written. For each affected row below, record evidence or the specific design decision. Collapse unaffected rows to a single reasoned N/A statement.

### Fairbooru change contracts

| Boundary                | What the plan must establish if touched                                                                                                                                                                              |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Actor and visibility    | Which callers, grants and resource states differ? Compare browser session, API key and direct file reads as applicable. Separate presentation filtering from access enforcement. Name an allowed and denied outcome. |
| Context and interface   | Name the public context operation, input, result/error and consuming adapter(s); follow `CONTEXT_STYLE.md`. For JSON, identify the route, status, response fields and `openapi.yaml` operation.                      |
| SQL and existing assets | Name schema/constraints, migration plus `priv/repo/structure.sql`, impact on existing rows, rollout/backfill and rollback limits. No migration needed is a valid conclusion.                                         |
| Media lifecycle         | Distinguish submitted bytes, stored `full`, derivatives and metadata. Name sync vs queued work, failure/retry behavior, serving boundary, cache/purge implications and how existing keys continue to work.           |
| Tags and discovery      | State the authoritative membership, alias/implication/lock/history effects if relevant; name mapping/query/filter changes and how existing documents converge after commit.                                          |
| Verification            | Give a fixture, action, expected result and exact focused check for each changed contract; use `test/CONVENTIONS.md`. State what needs deployment evidence rather than a test stub.                                  |

## Project Structure

[List just the real repository paths that change, their owners by module, and their tests. Include shared dependencies only when the change crosses them.]

## Design and verification artifacts

Record resolved unknowns, alternatives and rationale in `research.md`. Describe changed entities/transitions in `data-model.md` when relevant. Put changed interface examples under `contracts/` and point to canonical source contracts instead of copying them. `quickstart.md` should let another contributor verify the story on isolated fixtures. Identify any sequencing constraints that must become tasks.

## Complexity Tracking

[Only if needed: name any conflict with the constitution, the simpler alternative considered, and the decision required to proceed.]
