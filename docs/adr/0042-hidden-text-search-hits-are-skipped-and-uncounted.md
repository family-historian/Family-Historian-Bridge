# findText skips hidden hits silently and does not count them

Issue #181. `findText` searches note, research-note, transcription and source-title text
project-wide, so a hit can sit on a record the Session's Visibility settings hide.

Decisions:

1. **Hidden hits are skipped, not errored.** A hit is hidden when its Individual is below
   `all`, or its Family has any spouse below `all`. `getPersonEvents` errors because the
   caller named one subject; a project-wide search names none, so an error would abort the
   whole call over one record.
2. **Hidden hits are not counted in `totalMatches`.** A count including them would reveal
   that hidden text matching the phrase exists.
3. **Shared Note and Research Note records** return one match with `linkedFrom` listing
   visible owners only. Skipped if linked owners exist but none are visible; visible if none
   are linked. Transcriptions are returned once per citation. Source titles are always
   visible (as `findSources`' `citedBy`).
4. **`[[private]]` spans** are excluded from matching and excerpts while Private visibility
   is restricted.
5. `scope.fields` echoes the fields searched so an empty result is not read as "nowhere in
   the project".

Rejected: erroring on any hidden hit (one hidden record would block the whole search);
counting hidden hits (leaks existence).
