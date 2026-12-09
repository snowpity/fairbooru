# Feature Specification: [Outcome]

**Feature directory**: `specs/[NNN-short-name]` | **Created**: [DATE] | **Status**: Draft

**Input**: [Requested outcome and audience, in their words]

## Baseline and scope

- **Today:** [What a caller observes; cite a real path/test from this checkout. See `docs/architecture.md`.]
- **Change:** [What becomes possible, for whom, and why it matters for Mare Fair.]
- **Unchanged:** [Adjacent behavior deliberately out of scope; distinguish policy proposals from existing guarantees.]

## User Scenarios & Testing (mandatory)

### User Story 1 - [Outcome] (Priority: P1)

[An independently useful user journey, why it is first, and how to verify it on its own. Add another prioritized story only for a distinct outcome.]

**Acceptance scenarios:**

1. **Given** [actor, asset state and surface], **when** [action], **then** [observable result].
2. **Given** [a relevant denied, invalid or not-yet-ready case], **when** [action], **then** [result and what must not change or be disclosed].

### Edge cases

[Which distinctions matter here: browser vs API, hidden vs filtered, full-size vs thumbnail, committed vs processed/indexed, alias vs canonical tag, new vs existing assets? Drop irrelevant ones.]

## Requirements (mandatory)

- **FR-001:** [An observable behavior or compatibility guarantee linked to the story.]

### Key entities (if applicable)

[Terms users will encounter and how they relate; leave schema and implementation decisions to the plan.]

## Success Criteria (mandatory)

- **SC-001:** [A repeatable pass/fail outcome. Identify the actor, starting state and expected result; do not invent performance targets.]

## Assumptions and open decisions

[Separate confirmed facts from assumptions. Mark consequential unknowns `NEEDS CLARIFICATION`, e.g. who can fetch which representation, or whether original bytes must survive processing. Resolve them before planning the affected scope.]
