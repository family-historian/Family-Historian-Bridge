---
status: accepted
---

# Session settings: split into a per-project record and a per-machine record

The AI Connector used to remember all its Session settings in one `LOCAL_MACHINE` record
shared by every project and every running Instance. After one Instance was Exited and
relaunched, it reloaded whatever Privacy levels another project's Instance had saved last.
A project the user had set to Hidden completely could come back at Full access without any
warning. Issue #223.

Decided:

- **Two records.** Privacy levels, Access mode and Debug logging are choices about one tree,
  so they are stored in the project's own plugin data (`fhu.saveOptions`/`loadOptions` with
  `CURRENT_PROJECT` scope). Idle timeout and AI client describe the user and the machine, so
  they stay in `LOCAL_MACHINE`. Storing the project values in the machine record under a
  project-name key was rejected: renaming or moving a project would break it, and a project
  copied or synced to another PC would arrive without its settings.
- **Same project in two Instances.** Both share the one project record, and the last save
  wins. That is the same tree, so it is accepted.
- **Fail closed on a damaged record.** If the project has no record and no old machine-wide
  record exists, the levels start at Full access, as on a first run today. If a record (the
  project's own or the old machine-wide fallback) exists but can't be read, or holds a level
  that isn't recognised, that level is Hidden completely and the dialog says why. A
  restriction that can't be read is never treated as Full access.
- **Migration.** Any project without its own record falls back to the old machine-wide
  record's Privacy levels, Access mode and Debug logging. That way an upgrade doesn't loosen
  a restriction the user had set. Once a project has saved its own record, it no longer reads
  them. FH keeps one plugin-data file per scope, so the per-machine record and the old record
  are the same file: saving it keeps those fields frozen at their pre-upgrade values, so a
  project's levels are never written there. If that file can't be read when saving, the
  frozen levels are written as Hidden completely.
- **When to save.** The project record is saved when the Settings popup closes (OK or X) as
  well as at Start, so a level tightened before Exit is still remembered. Settings stays
  disabled while a Session runs, so the levels can't change during a Session.
- **GEDCOM mode.** With a GEDCOM file open and no project, there is no project record. The
  per-project fields are read from the old machine-wide copies (or the first-run values) and
  are never saved, and the dialog says so. Saving them to the machine record was rejected
  because it would bring the leak back.
- **Write failure.** If the project record can't be written (for example, the project folder
  is read-only), the dialog shows a one-line warning and Start still works.
