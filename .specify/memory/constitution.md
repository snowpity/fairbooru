# Fairbooru development constitution

This is the working agreement for specifying changes to Mare Fair's Philomena-based art archive. The [architecture map](../../docs/architecture.md) describes the inherited system; this document governs changes to it. It is not a production access policy.

## Core principles

### I. Specify the change, not the aspiration

A spec MUST distinguish current behavior (with a source or characterization test) from the requested outcome. Name the actor, at least one observable acceptance case and what stays unchanged. “Internal use” is not a requirement for SSO, invitation-only registration, private files, immutable originals, a retention period or a tag taxonomy. Record material unknowns as decisions rather than implementing a guessed policy.

### II. Identify the caller and the actual access boundary

For a change to access or visibility, the spec MUST state who may do what, on which surface, and what a denied caller observes. Browser sessions, API keys, the actor's resource grant, viewer filters and direct media requests are different mechanisms. Trace the relevant paths, including full-size and derived files if bytes are affected. Hiding a link or excluding a search result MUST NOT be presented as enforcing access to its target.

### III. Put the rule where all relevant callers meet

Follow [CONTEXT_STYLE.md](../../CONTEXT_STYLE.md): HTTP adapters unwrap and render; the owning context coordinates the operation, authorization and transaction; changesets validate inputs. Plans MUST name the owning module and any other callers affected, including workers. Prefer a change inside an existing boundary over a parallel domain API for Fairbooru. Changes to the public JSON surface MUST update [openapi.yaml](../../openapi.yaml) and cover the affected response, including failure behavior.

### IV. Account for each copy of the data

PostgreSQL owns relational state; S3-compatible storage owns media bytes; OpenSearch serves derived search documents; Valkey/Exq coordinates asynchronous work. A plan that changes a stored or indexed value MUST name the authoritative write, effects after commit, and what readers see before background work finishes or if it fails. For SQL schema changes, include the Ecto migration and matching `priv/repo/structure.sql`. For changes to media keys, derivatives, tag relationships or mappings, address existing assets, repair/reindex needs and rollback limits. Do not equate `full` with an immutable submitted original.

### V. Demonstrate observable behavior without using archive data

Tasks MUST connect changed requirements to focused, repeatable evidence in the appropriate layer. Include a relevant denied, invalid or partial-completion case for changes to access, writes or background work. Follow [test/CONVENTIONS.md](../../test/CONVENTIONS.md) and [AGENTS.md](../../AGENTS.md) for role fixtures, search setup, stubs and Compose commands. Use synthetic fixtures and isolated test services; never put real artwork, API keys or personal attribution in specs, examples or tests. Distinguish a passing stubbed test from verification of a deployed CDN, bucket or backup.

## Applying and changing the agreement

The feature plan's **Constitution Check** records evidence for affected principles or a short reason a boundary does not apply. If the requested outcome conflicts with a principle, record the conflict and resolve it with the team before implementation; do not silently make an exception. Update the [team guide](../../docs/spec-kit.md), the architecture map and the affected [template overrides](../templates/overrides) when a change makes them inaccurate. Treat changes to this agreement like code: include the rationale and effect on existing plans. Major versions change a governing rule incompatibly, minor versions add a rule, and patches clarify wording.

**Version**: 1.0.0 | **Initial baseline**: 2026-12-08 | **Last amended**: 2026-12-08
