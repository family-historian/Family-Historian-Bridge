# Help corpus downloads on first use into a per-user data folder

The Claude Directory holds for manual review any non-image file over 256 KiB, and
`fh-help-corpus.jsonl` is about 3 MB. A Claude plugin update also replaces the plugin folder,
which would wipe files the help-update check writes into `server/data`. So the server keeps
its writable files in a per-user data folder shared by the Claude plugin and the `.mcpb`
extension:

- Windows: `%LOCALAPPDATA%\Family Historian Bridge\`
- macOS: `~/Library/Application Support/Family Historian Bridge/`

The help corpus, its `.meta.json` and `update-check.json` live there. The server reads the
corpus from the data folder first, then from a bundled copy (the `.mcpb` keeps one; the
Claude plugin ships none). If neither exists, it downloads the corpus into the data folder
from the URL the update check uses, the first time it's needed. The GEDCOM corpus, at
188 KB, stays bundled.

## Consequences

- With no internet on first use, `search_fh_help` and `grep_fh_help` return an error saying
  the help isn't downloaded yet. The next call retries. Other tools are unaffected, and a
  failed download leaves no partial file.
- Files in an existing install's `server/data` are not migrated. Users start fresh in the
  new folder, and the update check runs again.
