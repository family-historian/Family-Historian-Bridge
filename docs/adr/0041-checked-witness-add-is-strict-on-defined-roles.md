# Checked witness add is strict on defined roles; defined and used roles are separate reads

Issue #183. `fhu.addWitness` writes any role string with no checks. FH's `ROLE` is free
text, but a fact type can have defined roles (`fhGetFactTypeInfo(tag, kind, "roles")`).

Decisions:

1. **Two separate read helpers**: `getDefinedRoles` (the defined list, preferred when
   adding) and `getUsedRoles` (project-wide scan of `ROLE` text, for data cleanup only).
   No FH API lists used roles, so that one is a scan; keeping it separate keeps the
   common path to a single API call.
2. **`addWitnessChecked` is strict where roles are defined**: the role must match a
   defined role case-insensitively and is stored in the canonical spelling; a miss is
   refused with the defined list. `allowUndefinedRole: true` overrides. A fact type with
   no defined roles accepts any non-empty role.
3. **Existing participation**: same person (or name-only text) with the same role is a
   no-op returning the existing link; a different role is refused. Changing a role is #161.
4. **Verified**: re-reads the new link and returns `verified`; a failed check does not roll
   back.
5. Raw `fhu.addWitness` stays in `run_lua`; the corpus write-helpers entry promotes the checked helper;
   `RUN_LUA_DESCRIPTION` is unchanged to keep its byte budget (ADR 0036).

Rejected: warn-only on undefined roles. Free-text drift ("Godparent" / "God parent") is
the problem the defined list exists to prevent, and the flag keeps free text possible.
