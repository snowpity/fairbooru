# Tasks: [Feature]

**Input**: `spec.md`, `plan.md` and the applicable feature contracts. Replace the examples below with executable tasks; do not keep empty phases.

Each task has one observable result and a real repo-relative path. Use sequential IDs, `[P]` only for truly independent work, and `[US1]` etc. for story tasks. Name the requirement or contract it verifies. Keep shared setup and prerequisites free of story labels.

## Phase 1: Setup

- [ ] T001 [Name the necessary setup or fixture and its path. Omit if none.]

## Phase 2: Foundational prerequisites

- [ ] T002 [Name the blocking compatibility, migration or shared interface work and its path. Omit if none.]

## Phase 3: User Story 1 - [Outcome] (Priority: P1)

**Independent test**: [Given a synthetic starting state, what action and observable result prove this story without another story?]

- [ ] T003 [US1] [Capture FR-001 at the owning boundary in a specific test file, including the relevant denied or failure case.]
- [ ] T004 [US1] [Implement the FR-001 behavior at the owning context, UI or worker path.]
- [ ] T005 [US1] [Verify the consumer-facing contract. Name the focused command and expected result.]

Repeat the story phase only when the spec contains another independently deliverable story.

## Final phase: Cross-cutting verification

- [ ] T006 [Close any outstanding contract, documentation, rollout or recovery check at its actual path. Record what was verified and any remaining limits.]

## Dependencies & Execution Order

[Name actual prerequisite task IDs and why. Identify the first deliverable slice and any parallel work on separate files. SQL changes and index rebuilds are distinct; do not make an archive reset a test prerequisite.]
