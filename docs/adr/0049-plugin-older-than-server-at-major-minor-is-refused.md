# A Bridge plugin older than the server at major.minor is refused

Issue #201. Supersedes the "only a differing major version blocks" severity tier in ADR 0013.

The plugin is the enforcement point for Visibility and the raw-call block (ADR 0047). An old
plugin left in FH's Plugins folder (an old and a new `AI Connector*.fh_lua` both load) kept
serving requests with none of those protections, while the server's tool descriptions
claimed they were on. A warning note was too soft for a real protection gap.

## Decision

Versions are compared at `major.minor`, directionally:

- **Plugin older than the server:** `run_lua`, `undo_commits`, `install_fh_plugin` and the
  other Bridge-calling tools refuse, with a message that says where to download the new
  `.fh_lua` and to delete any older `AI Connector*.fh_lua`. A plugin too old to know the
  `VERSION` verb (the `"unsupported"` outcome) counts as older.
- **Plugin newer than the server:** warn only. The plugin enforces, so newer is safe.
  *Superseded by ADR 0051: a newer plugin is refused too, by both the Bridge and the server.*
- **Patch differences:** ignored.
- **`describe_project`:** always runs, with `bridgeState.versionStatus` `"block"` or
  `"unsupported"` and the same message appended, so the user can see why other tools refuse.
- Not tied to Visibility settings: an old plugin may not be able to report them.
- The Bridge dialog's status label shows the same refusal text (`versionCompare.lua` mirrors
  the server's `compareVersions`).

## Policy

A release that changes protection or the wire protocol bumps the minor version, not only the
patch, since a patch difference is ignored (`docs/release.md`).
