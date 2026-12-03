---
status: accepted
---

# Candidate search is a separate function with match/unknown/conflict criteria

Issue #180 asked `findByNames` to also filter by dates, places, spouse and parents. ADR 0037 made it a name-resolution call, so combined criteria go in a separate `fhBridge.findCandidates`, and `findByNames` stays name-only. A name-only call has a simple, predictable shape; folding in criteria would change its meaning for every existing caller.

**Each criterion reports `match`, `unknown` or `conflict`, and only `conflict` eliminates.** Missing data must never look like contradicting data: a person with no recorded birth date stays a candidate. Every result lists each criterion's status, so the agent sees why a person came back.

**Place and dates scan every fact on the person**, plus facts of families where they are a spouse, not just birth and death. A census or residence is often the only place recorded. Each result returns the triggering facts (`matchedFacts`) and the agent decides whether they are the right person; the function ranks and reports, and never claims identity.

**Considered:** per-fact criteria (`born.place`, `died.place`), rejected because they miss people whose only place is a census or address. Treating missing data as non-matching, rejected because it hides real candidates.

**Consequence:** a place `conflict` is weak evidence, because people move. The result lists the places that were recorded so the agent can judge.
