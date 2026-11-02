# Family Historian Query File Format (`.fhqx`)

**Audience:** Claude (for use as a skill, in particular with the AI Connector). This is a working reference for reading, writing and reasoning about Family Historian (FH) query files. It is not user documentation.

**Applies to:** Family Historian 8 (query file `version` 6, the current version).

**Sources:** the FH8 C++ source (`Query\FhQuery.cpp`, `FhQueryCol.cpp`, `FhFilter*.cpp`, `TDS\G_typ.cpp`, `TDS\FhVar.cpp`, `Json\UtJson.cpp`) and the 65 shipped standard queries (FH 8.0.4.0). Statements marked **[inferred]** are my reading of the code or samples rather than something stated in the source. Statements marked **[unverified]** were not checked.

See also: `Folder Set File Format.md` (`.fhsf`). A folder set embeds the same *query object* described here (see §10).

---

## 1. What a query file is

A query is a saved definition of a table of results over one record type (or over "facts", citations or witnesses). It has:

- a **query type** (what each result row is: an individual, a family, a fact, ...);
- ordered **columns** (what to show/sort/group by);
- a tree of **filters** (which rows to keep), optionally with **parameters** that FH prompts the user for when the query is run.

A `.fhqx` file holds exactly one query as a single JSON object. The query's **name is the file name** (minus `.fhqx`), not a field in the file (§3).

## 2. File-level facts

| Item | Value |
|---|---|
| Suffix | `.fhqx` (the older UTF-16LE line-based `.fhq` format is legacy; see §12) |
| Encoding | **UTF-8 with BOM** (`EF BB BF`). FH writes the BOM and the shipped files have it. Always write a BOM. |
| Line endings | Files FH writes use CRLF between the members (see layout below); the file has no trailing newline (it ends `}`). Embedded line breaks inside strings are JSON escapes (`\r\n`), never raw. |
| Format | JSON (one object). FH reads it with its own JSON reader (`CJsonObj`). FH-written files are the safe model to imitate. Ordinary JSON whitespace should be accepted **[unverified]**. |
| Location (installed) | Standard queries: `<CommonAppData>\Queries\Standard\` Custom (user) queries: `<CommonAppData>\Queries\Custom\`. FH can only write to the Custom folder. In the source tree the shipped ones live under `Source Files\fh\Queries\`. |
| File name rules | `<query name>.fhqx`. Name is case-insensitive on Windows. Avoid characters illegal in Windows file names. |

### 2.1 How FH lays out the text

FH does not use a generic JSON serializer. It concatenates strings, so every file looks like this (one member per line, each continuation line starting with a comma):

```
{"type":"query"
,"version":6
,"name":"Individual Records with Flag"
,"query-type":"INDI"
,"description":"Returns all Individual records that have a given record flag."
,"title":"Individual Records with Flag"
,"subtitle":"%#x"
,"print-orientation":"landscape"
,"multi-page-handling":"down-then-across"
,"menu-groups":["Flags and Named Lists","",""]
,"columns":[{"type":"column",...},{"type":"column",...}]
,"filters":[{"filter-type":"GEN",...}]}
```

Columns and filters are written on a single line each, objects separated by commas. When you generate a file, reproduce this layout; it is not required but makes diffs against FH-written files trivial.

### 2.2 String escaping (`UtJson_Encode`)

All string values are escaped as: `"` → `\"`, `\` → `\\`, **`/` → `\/`** (FH always escapes forward slashes, e.g. `"Latitude\/Longitude"`, `"null\/empty"`), backspace/formfeed/newline/CR/tab → `\b \f \n \r \t`, any other character below U+0020 → `\uXXXX` (upper-case hex). Everything else, including non-ASCII, is written literally (not `\u`-escaped). `>` and `<` are written literally (`"operator":">"`). The reader accepts all standard JSON escapes including `\/` and `\uXXXX`.

---

## 3. Top-level object

All members except those marked required are optional on load. "Written when" describes what FH itself writes.

| Key | Type | Req. | Meaning |
|---|---|---|---|
| `type` | string | **yes** | Must be `"query"` (case-insensitive). |
| `version` | int | no | Current version is `6`. Missing/0 is treated as 5. `<5` or `>6` is rejected. **Always write `6`.** |
| `name` | string | no | Informational. **Ignored on load for version 6**: the query's name is taken from the file name. Keep it equal to the file name. In an embedded query (folder set) it is `""`. |
| `query-type` | string | **yes** | The row type. See §4. |
| `read-only` | int `1` | no | Written only when set. Marks a protected/system query. Omit for user queries. |
| `ungrouped-filters` | string | no | Only value used is `"or"`: top-level filters (those not inside a `GRP` filter) are OR-ed. Absent = AND (the default). Written only when OR. |
| `description` | string | no | Free text shown to the user. Always written (may be `""`). |
| `title` | string | no | Report/print title. Plain text, optionally with embedded `=Function(...)` expressions that are evaluated when printed (e.g. `"Relations of =Name([\"Starting Person\"])"`). |
| `subtitle` | string | no | Print subtitle. In every shipped file this is `"%#x"` (the long date format, C `strftime`-style). Other date codes seen in the source: `%x` (short date), `%#c` (long date and time), `%c` (short date and time). |
| `print-orientation` | string | no | `"landscape"` or `"portrait"`. |
| `multi-page-handling` | string | no | `"down-then-across"` (default), `"across-then-down"`, `"across-one-max"` (at most one page across). |
| `menu-groups` | array of 3 strings | no | Where the query appears in FH's query menu. Up to 3 entries (`FH_MAX_QUERY_GROUPS = 3`), unused ones are `""`. Written only if at least one is non-empty. A group may contain a `" | "`-separated path for a sub-menu (e.g. `"Facts and Events | Deaths"`). Shipped top-level groups: *Ages and Birthdays*, *DNA*, *Dates, Timelines and Living*, *Facts and Events*, *Flags and Named Lists*, *Miscellaneous*, *Relatives and Relationships*, *Research Notes (logs, tasks, plans, etc)*, *Sources and Citations*. Custom text is allowed. |
| `columns` | array | no* | Column objects (§5). Written only if there is at least one. *A useful query always has columns. |
| `filters` | array | no | Filter objects (§6). Written only if there is at least one. |

`title`, `subtitle`, `print-orientation` and `multi-page-handling` are written **only for standalone `.fhqx` files**. In a query embedded in a folder set (§10) they are omitted.

### 3.1 Minimum viable file

```json
{"type":"query"
,"version":6
,"query-type":"INDI"
,"description":""
,"columns":[{"type":"column","width":165,"heading":"Individual","expression":"INDI","column-type":"normal","enabled":1,"align":"left"}]}
```

Add `title`/`subtitle`/`print-orientation`/`multi-page-handling`/`menu-groups` for a polished standalone query.

---

## 4. Query types (`query-type`)

The value is the GEDCOM-style record tag as FH knows it, or one of three FH-specific pseudo types. Comparison is case-insensitive.

| `query-type` | Rows are | Notes |
|---|---|---|
| `INDI` | Individual records | The only type that supports `REL` (relationship) filters. |
| `FAM` | Family records | |
| `NOTE` | Note records | |
| `OBJE` | Media (multimedia) records | |
| `REPO` | Repository records | |
| `SOUR` | Source records | |
| `SUBM` | Submitter records | Valid per the FH help (12 record types + 3 non-record types = 15); no shipped query or folder set uses it. |
| `SUBN` | Submission records | As `SUBM`. |
| `_SRCT` | Source Template records | |
| `_PLAC` | Place records | |
| `_ADDR` | Address records | |
| `_RNOT` | Research Note records | |
| `FACT` | Facts (events and attributes), across individuals and families | Not a record type. |
| `~SOUR` | Source citations | Not a record type. |
| `~_SHAR` | Witnesses (shared-event participants) | Not a record type. |

Eleven of these (all except `SUBM`/`SUBN`) are seen in the shipped queries and folder sets. The Header record (`HEAD`) has no query type. `SUBM`/`SUBN` come from the FH help and the record-type table in `TDS\G_ged.cpp` (`HEAD, FAM, INDI, OBJE, NOTE, REPO, SOUR, SUBM, SUBN, _PLAC, _ADDR, _RNOT, _SRCT`). Note the query loader compares `FACT`/`~SOUR`/`~_SHAR` case-insensitively, but the *folder set* loader (`GetRecIndexForQueryTypeTag`) compares them case-sensitively, so always write the tags exactly as shown.

---

## 5. Columns

`columns` is an ordered array. Order matters: it is the display order, and the order of sort keys (see `sort`).

```json
{"type":"column","width":165,"heading":"Individual","expression":"INDI","sort":"asc","column-type":"normal","enabled":1,"align":"left"}
```

| Key | Type | Req. | Meaning |
|---|---|---|---|
| `type` | string | **yes** | Must be `"column"`. |
| `width` | int | **yes** | Column width in **quarter-characters** (units of 1/4 of the average character width of the font, so 80 = 20 characters; 80 is the most common value in the shipped files). Printing rescales this. |
| `heading` | string | **yes** | Column heading text. Group-by columns sometimes use `"-"` as their heading. |
| `expression` | string | **yes** | What the column evaluates. See §5.1. An empty/unparseable expression is accepted but the column is treated specially (see note below). |
| `sort` | string | no | `"asc"` or `"desc"`. Omitted = not a sort key. Several columns may be sort keys; **they are applied in column order** **[inferred]**. |
| `column-type` | string | **yes** | `normal`, `hidden`, `buddy` or `group-by`. See below. |
| `enabled` | int | **yes** | `1` or `0`. A disabled column is kept in the file but not used. |
| `align` | string | **yes** | `"left"`, `"centre"` (British spelling), `"right"`. |

A column missing any of the required keys makes the **whole query fail to load**.

### Column types

| `column-type` | Meaning |
|---|---|
| `normal` | Ordinary visible column. |
| `hidden` | Evaluated (for sorting) but not shown. Typically carries a `sort`. |
| `buddy` | A companion to the column before it. It supplies the underlying record/link for that column (e.g. a column that shows text, followed by a buddy that yields the item itself, so the row can open it). Not displayed. **[inferred from `Cited Item (buddy)` in the source-citation queries]** |
| `group-by` | A grouping level. Rows are grouped into a tree by this column's value; the values become folder/branch names. Several group-by columns give nested levels in column order. `sort` is forced to `asc` if absent. In a folder set, group-by values become sub-folders and are matched by `GBY` filters (§6.5). |

Note: the loader sets `enabled` to *true* whenever the expression fails to parse (`m_bEnabled = bForceDisabled || (enabled==1)`). Given the intent of the variable name this looks like it may be a bug; do not rely on a column with an invalid expression being disabled. **[observation, not confirmed]**

### 5.1 Column expressions

An expression is one of:

1. **A tag address**, e.g. `INDI`, `INDI.BIRT.DATE:COMPACT`, `FACT.PLAC`, `_ADDR._PLAC>`, `INDI.~FATH>`, `INDI.NAME[2]`, `INDI.BIRT[preferred].PLAC`.
   - First segment is the query's record tag (or `FACT` for fact queries).
   - Segments are separated by `.`; `~` prefix is a derived/virtual shortcut child (`~FATH` father, `~MOTH` mother, `~SPOU` spouse, `~CHIL` child, `~SHAR` witnessed event; INDI context only, e.g. `INDI.~SPOU[2]>BIRT.DATE`).
   - A trailing `>` follows a link to the record it points to (`PLAC>` is the Place record, plain `PLAC` is the place text).
   - `:QUALIFIER` selects a display/sort/filter variant, e.g. `:COMPACT` (§5.2).
   - `[n]` selects the nth occurrence; `[preferred]` selects the preferred occurrence.
2. **A function call starting with `=`**, e.g. `=RecordId()`, `=LifeDates(,STD)`, `=FactLabel(%FACT%)`, `=Relationship(["Starting Person"],,TEXT,1)`.
   - Inside a function argument list a tag address is wrapped in `%...%` (`%FACT.PLAC>LATLONG%`, `%~SOUR>%`).
   - Empty arguments are allowed and mean "use the default/current row" (`=RecordId()`, `=Footnote(,)`).
   - Arguments may be literals: numbers, `"quoted text"`, bare keywords (`STD`, `EXT`, `TEXT`, `MALES_FIRST`, `MILES`, `GENERATION`).
   - The expression language, its function library and keywords are defined by FH (not by this file format). To find a function's signature use the FH help (`search_fh_help` / `grep_fh_help` in the Bridge) instead of guessing.
3. **A parameter reference** inside a function: `["Label"]` or `[Noun: "Label"]` (§7).

When writing JSON, every `"` inside an expression must be escaped (`\"`) and every `/` written as `\/`.

### 5.2 Qualifiers (the part after `:`)

Qualifiers change how a tag value is shown, sorted and filtered. Names from the source's qualifier table (`g_QualArr`):

| Applies to | Qualifiers |
|---|---|
| Dates | `DAY`, `DAY_OF_WEEK`, `MONTH_NUMBER`, `MONTH_NAME`, `MONTH_AND_DAY`, `YEAR`, `LONG`, `COMPACT` (alias `SHORT`), `ABBREV` (alias `MEDIUM`), `ABBREV2`, `ABBREV3`, `ABBREV4`, `XDATE1`, `XDATE2`, `XDATETYPE` |
| Names | `SURNAME`, `FIRST`, `GIVEN`, `GIVEN_ALL`, `MIDDLE`, `FULL`, `SURNAME_FIRST`, `PREFERRED`, `ADORNED`, `PREFIXED`, `SUFFIXED`, `ADORNED_FULL`, `PREFIXED_FULL`, `SUFFIXED_FULL`, `STORED`, `SOUNDEX` |
| Individual dates | `AGE_AT` (individual records only) |
| Family dates | `HUSBAND_AGE_AT`, `WIFE_AGE_AT` (family records only) |
| Custom attribute values | `NUMERIC` (individual/family) |
| Places (place text via an event) | `TIDY`, `SHORT`, `MEDIUM`, `FULL` |
| Places (place record) | `TIDY`, `SHORT`, `MEDIUM`, `FULL` |
| Latitude/longitude | `DMS`, `DEGREES`, `NUMERIC`, `LAT_DMS`, `LAT_DEGREES`, `LAT_NUMERIC`, `LONG_DMS`, `LONG_DEGREES`, `LONG_NUMERIC` |

A qualifier also determines which filter operators/value type apply to that expression (e.g. `DATE:MONTH_NAME` is text-valued, `DATE:DAY` is number-valued, `DATE:COMPACT` is date-valued).

### 5.3 First-column rule (folder-set context only)

Inside a folder set for a *record* type, the first visible (non-hidden, non-group-by) column of every embedded query must be the bare record tag (`INDI`, `FAM`, ...). FH forces it enabled if present, or inserts a default one at position 0 if missing. Standalone `.fhqx` files do not have this requirement, but every shipped one starts with the record column anyway (`"expression":"INDI"`, heading e.g. "Individual").

---

## 6. Filters

`filters` is an ordered array of filter objects. Without `ungrouped-filters:"or"`, the top-level filters are combined with **AND**. Filters inside a `GRP` filter are combined by that group's `group-type`. `enabled` defaults to `1`; a disabled filter is ignored.

Every filter has `filter-type`, one of:

| `filter-type` | Meaning | Allowed where |
|---|---|---|
| `GEN` | General: *expression* **operator** *value* | Top level and inside `GRP` |
| `REL` | Relationship (ancestors / descendants / spouses) | Top level and inside `GRP` |
| `LST` | Membership of a named list | Top level and inside `GRP` |
| `GRP` | A group of child filters, AND or OR | Top level and inside `GRP` (nestable) |
| `GBY` | Group-by value selector | **Top level only, and only in column-set queries** (§10) |

Unknown `filter-type` values are counted as errors and skipped.

All of `inverse`, `match-case`, `prompt`, `enabled` are written as `0`/`1`, not `true`/`false`.

### 6.1 `GEN` — general filter

```json
{"filter-type":"GEN","description":"person is male","expression":"INDI.SEX","operator":"=","inverse":0,"match-case":0,"value":"ENUM,\"M\"","enabled":1}
```

| Key | Type | Meaning |
|---|---|---|
| `description` | string | Human-readable summary of the filter, shown to the user. Write a sensible one, with parameters shown as `[\"Label\"]`. |
| `expression` | string | A tag address or `=`function expression (same grammar as §5.1). |
| `operator` | string | One of the file operators in §6.1.1. Missing/unknown ⇒ filter loads **disabled**. |
| `inverse` | 0/1 | `1` negates the test (e.g. `=` with `inverse:1` means "does not equal"). |
| `match-case` | 0/1 | Case sensitivity for text comparisons (`0` = ignore case). Written always. |
| `value` | string | The comparison value in `TYPE,payload` form (§6.1.2). Omitted for operators needing no value (`true`, `null`, `null/empty`, `exists`) — though FH may still write one, e.g. `"BOOL,True"`. If unparseable it is dropped. |
| `prompt` | 1 | Present only when this filter is a **parameter**: FH asks the user for the value at run time. See §7. |
| `prompt-label` | string | The prompt text (and the name used to refer to the parameter in expressions). Required when `prompt` is `1`. |
| `use-list-values` | 0/1 | Parameter only, written only if `list-values` is non-empty. `1` = the prompt offers the list of values rather than free entry. |
| `list-values` | array | Parameter only. Items `{"match":"text"|"all"|"none","text":"..."}`. See below. |
| `enabled` | 0/1 | Default `1`. A filter is also loaded disabled if its expression doesn't parse or its operator is unknown. |

Key order FH writes: `filter-type, description, expression, operator, inverse, match-case, value, prompt, prompt-label, use-list-values, list-values, enabled`.

**`list-values` items:** `match:"text"` is an ordinary value to pick (`text` is the value). `match:"all"` is the special entry that matches every row (shown as e.g. "All"; text is its caption). `match:"none"` matches no row. For an "All" entry to work the filter's operator is normally text-based and the stored `value` may be `ALL,` (see below) or a literal.

#### 6.1.1 Operators (the strings stored in the file)

| `operator` | Typical reading | Value needed |
|---|---|---|
| `=` | equals / matches (text, number, date, enum). For dates: the same date. | yes |
| `>` | greater than; text: comes after; date: later than | yes |
| `>=` | greater or equal; text: matches or comes after; date: matches or is later than | yes |
| `<` | less than; text: comes before; date: earlier than | yes |
| `<=` | less or equal; text: matches or comes before; date: matches or is earlier than | yes |
| `begins` | text begins with | yes |
| `ends` | text ends with | yes |
| `contains` | text contains | yes |
| `null` | has no value | no |
| `null/empty` | has no value or an empty value | no |
| `exists` | the item/record exists | no |
| `true` | boolean expression is true | no (may carry `BOOL,True`) |
| `is` | identity of data node/record (rare; 1 shipped use) **[inferred]** | usually no |

Counts across the shipped files: `=` 36, `true` 22, `>` 11, `null` 9, `null/empty` 8, `contains` 7, `exists` 6, `<=` 5, `is` 1, `<` 1. The UI shows friendlier wording ("comes after", "is not greater than"...), but those labels are **never stored**. Negation is always expressed by `inverse:1`. Beware the negated forms: `<=` with `inverse:1` means "not earlier than" (i.e. `>`), as in the *Estimated Alive At* query.

#### 6.1.2 `value` formats

`value` is a string `TYPE,payload`. `TYPE` (case-insensitive) selects the payload syntax:

| `TYPE` | Payload | Example |
|---|---|---|
| `TEXT` | `"` text `"` with embedded `"` doubled | `TEXT,"Open"` → JSON `"value":"TEXT,\"Open\""` |
| `DATE` | `"` date in GEDCOM date syntax `"` | `DATE,"1987"`, `DATE,"BET 1900 AND 1910"` |
| `NUMBER` | integer | `NUMBER,0` |
| `FLOAT` | decimal (6 places) | `FLOAT,1.500000` |
| `ENUM` | `"` the **GEDCOM value** of the enumeration `"` | `ENUM,"M"`, `ENUM,"F"` |
| `BOOL` | `True` or `False` | `BOOL,True` |
| `MMDD` | `d/m` | `MMDD,14/9` |
| `SPAN` | `years:months:days` | `SPAN,5:0:0` |
| `TAGADDR` | a tag address | |
| `ALL` | nothing | `ALL,` — "matches any value" (used for the "All" entry) |
| `NO-VALUE` | nothing | `NO-VALUE,` — "matches nothing" |

Record-valued values are **never saved** (`RECORD`, `DATANODE`, `TIME` are not supported). The value type must suit the expression's end type and the operator (text for text, `NUMBER` for counts/numbers, `ENUM` for enumerated tags such as `INDI.SEX`, `DATE` for dates). An `ENUM` whose GEDCOM value is not valid for that tag is dropped on load.

When the filter is a parameter (`prompt:1`) the stored `value` is the default offered to the user.

### 6.2 `REL` — relationship filter

```json
{"filter-type":"REL","rel-type":"DESC","inverse":0,"max-gens":0,"inc-original":1,"inc-spouses":0,"prompt":1,"prompt-label":"Starting Person","enabled":1}
```

| Key | Type | Meaning |
|---|---|---|
| `rel-type` | `ANC` \| `DESC` \| `SPOUSE` | Ancestors of / descendants of / spouses of. Unknown ⇒ `ANC`. |
| `inverse` | 0/1 | `1` = individuals who are **not** such relatives. |
| `max-gens` | int | Maximum generations (`0` = unlimited; always `0` for `SPOUSE`). Negative is written as 0. |
| `inc-original` | 0/1 | Include the starting person themself. Only meaningful when the filter prompts for a person. |
| `inc-spouses` | 0/1 | Also include the spouses of everyone found. |
| `prompt` / `prompt-label` | 1 / string | Present ⇒ the starting person is chosen by the user, referred to as `["Starting Person"]`. **Absent ⇒ "relatives of the rows matched so far"** (the filter works on the current result set, shown by FH as "any of the above"). |
| `enabled` | 0/1 | Default `1`. |

Only meaningful for `INDI` queries. Several `REL` filters are normally combined with `ungrouped-filters:"or"` to build "relatives of X" lists: shipped *Relations and Nearest Relationship* uses `SPOUSE` (with `inc-original:1`, prompting), then `ANC`, `DESC` and `SPOUSE` filters acting on the current set, all OR-ed.

### 6.3 `LST` — named list filter

```json
{"filter-type":"LST","inverse":0,"list":"Key Individuals","enabled":1}
```

`list` is the name of a Named List in the project (resolved at run time; a missing list is not an error at load). The filter keeps records in the list (`inverse:1` = not in the list). Supported for **record-type queries** (any record type: the shipped *Media in Named List* is an `OBJE` query using it), but not for the non-record types `FACT`, `~SOUR`, `~_SHAR` (FH help, Filters tab). Lists never take parameters.

### 6.4 `GRP` — group

```json
{"filter-type":"GRP","group-type":"or","child-filters":[ ...filters... ],"enabled":1}
```

`group-type` is `"and"` or `"or"` (anything other than `or` is `and`). `child-filters` holds `GEN`, `REL`, `LST` and nested `GRP` filters but **never** `GBY`. The group is true when all (`and`) or any (`or`) of its enabled children are true.

### 6.5 `GBY` — group-by selector

```json
{"filter-type":"GBY","value":"Adoption"}
```

Only appears in queries embedded in `column-set` folders of a folder set. `value` is the group-by value (the display name of the group-by folder at that branch) for which this column set applies. Such a query contains *only* `GBY` filters; conversely `GBY` filters appear in no other kind of query.

**Multiple levels (confirmed from `FhSmartFolderWnd.cpp`, `GetFirstMatchingColSetVar`):** a column-set query has **one `GBY` filter per group-by level it targets, in level order** (first `GBY` = outermost group-by level). The number of `GBY` filters N says which depth it applies to: it is considered for a folder at depth N (1-based, counting group-by levels from the owning folder), and it matches only if **all N** filters equal, case-insensitively, the display names of that folder and its N-1 ancestor group folders. Folders deeper than N inherit it unless a deeper (more `GBY`) column set also matches, which takes precedence. Shipped sets only have N=1 examples. (FH's own *Source & Citation Wizard* generates N=3 column sets: template collection / category-subcategory / template name.) Empty `value` (`""`) is what the designer inserts initially; it only matches a folder with an empty name.

---

## 7. Parameters (prompts)

A filter with `"prompt":1` turns the query into a parameterised query: when run, FH asks the user for each parameter. Rules:

- `prompt-label` is the parameter's name and the prompt text. Two filters with the same label share one prompt.
- The parameter can also be used **anywhere in an expression**, including column expressions, titles and filters, using:
  - `["Label"]` — the value; its type is inferred from context;
  - `[Noun: "Label"]` — a record picker where `Noun` is the record-type noun: `Individual`, `Place`, `Address`, `Source`, `Repository`, `Media` are the ones used by shipped queries (e.g. `[Place: "Place"]`, `[Individual: "Individual"]`). Embedded `"` in a label are doubled.
- Inside the JSON string the quotes are escaped, e.g. `"expression":"=Relationship([\"Starting Person\"],,TEXT,1)"` and `"title":"Relations of =Name([\"Starting Person\"])"`.
- For `GEN` filters the stored `value` is the default; with `use-list-values:1` + `list-values` the user picks from a list (§6.1).
- For `REL` filters the parameter is the starting individual (§6.2).
- `LST` and `GRP` filters never take parameters.

A parameter label must be non-empty (FH reports "missing prompt label" as an invalid filter).

---

## 8. Complete annotated example

*Individuals born in the chosen month* (illustrative; modelled on the shipped *Birthdays (for given month)*, whose filter is reproduced faithfully but with a shortened month list and an added hidden sort column):

```json
{"type":"query"
,"version":6
,"name":"Birthdays (for given month)"
,"query-type":"INDI"
,"description":"Lists individuals whose birth month matches the one chosen."
,"title":"Birthdays"
,"subtitle":"%#x"
,"print-orientation":"landscape"
,"multi-page-handling":"down-then-across"
,"menu-groups":["Ages and Birthdays","",""]
,"columns":[{"type":"column","width":165,"heading":"Individual","expression":"INDI","column-type":"normal","enabled":1,"align":"left"},{"type":"column","width":50,"heading":"Birth Date","expression":"INDI.BIRT.DATE:COMPACT","column-type":"normal","enabled":1,"align":"left"},{"type":"column","width":30,"heading":"Day","expression":"INDI.BIRT.DATE:DAY","sort":"asc","column-type":"hidden","enabled":1,"align":"left"}]
,"filters":[{"filter-type":"GEN","description":"birth month = [\"Month\"]","expression":"INDI.BIRT.DATE:MONTH_NAME","operator":"=","inverse":0,"match-case":0,"value":"TEXT,\"January\"","prompt":1,"prompt-label":"Month","use-list-values":1,"list-values":[{"match":"text","text":"January"},{"match":"text","text":"February"}],"enabled":1}]}
```

More compact filter patterns from the shipped files:

```text
Flag test (function + bool operator):
 {"filter-type":"GEN","description":"person has record flag [\"Flag\"]","expression":"=HasFlag(,[\"Flag\"])","operator":"true","inverse":0,"match-case":0,"enabled":1}
Number test:
 {"filter-type":"GEN","description":"it has media","expression":"=MediaCount()","operator":">","inverse":0,"match-case":0,"value":"NUMBER,0","enabled":1}
Empty/not-empty test (negated):
 {"filter-type":"GEN","description":"it has a note","expression":"_ADDR.NOTE2","operator":"null/empty","inverse":1,"match-case":0,"enabled":1}
Date with prompt:
 {"filter-type":"GEN","description":"...","expression":"=EstimatedBirthDate(,EARLIEST,2)","operator":"<=","inverse":0,"match-case":0,"value":"DATE,\"1987\"","prompt":1,"prompt-label":"Date","enabled":1}
```

---

## 9. Reading and loading behaviour (how FH treats a file)

1. File read as UTF-8 (BOM allowed), parsed as JSON. Failure ⇒ "Unable to open query '<name>'." / "File is not a valid query file".
2. `type` must be `query`; `version` 5 uses a legacy loader (§12), 6 the normal loader; others rejected.
3. `query-type` must map to a known type, else load fails.
4. Each column is loaded; any column missing a required key aborts the load. Columns whose expression fails to parse are kept (see §5 note).
5. Each filter is loaded individually; a bad filter is skipped (counted as an error) rather than aborting the load. `GEN` filters with bad expression/operator load disabled.
6. Unrecognised members are ignored.

## 10. Embedding in a folder set

A folder set (`.fhsf`) embeds queries as JSON objects with the **same structure** under each stored-query folder's `"query"` key. Differences from a standalone file:

- `name` is `""`.
- `title`, `subtitle`, `print-orientation`, `multi-page-handling` are not written. `menu-groups` is normally absent. `description` is `""`.
- `query-type` must match the folder set's `tag-type` (loading rejects an incompatible type).
- Record-type sets apply the first-column rule (§5.3).
- `column-set` folders' queries contain only `GBY` filters; all other folder queries contain no `GBY`.

See `Folder Set File Format.md`.

## 11. Authoring checklist (for generating/editing a query)

1. Choose `query-type` (§4); make column 1 the bare record tag (`INDI`, `FAM`, ...), `normal`, `enabled:1`.
2. Every column needs all of `type,width,heading,expression,column-type,enabled,align`. Widths in quarter-characters (≈80 per 20 characters).
3. Use `hidden` for sort-only keys, `group-by` for grouping levels, with `sort`.
4. Expressions: tag addresses for plain fields; `=Function(...)` for computed ones. Verify function names/arguments against FH help; do not invent functions.
5. Each filter needs `filter-type`, and for `GEN`: `expression`, `operator`, `inverse`, `match-case`, plus `value` where the operator needs one. `description` should explain it in words.
6. Use `inverse:1` for negation; never invent operator strings.
7. For parameters, add `prompt:1` and a non-empty `prompt-label`, and reference it in expressions as `["Label"]`.
8. Several top-level filters ⇒ AND; use `"ungrouped-filters":"or"` or a `GRP` for OR logic.
9. Escape: `"` → `\"`, `\` → `\\`, `/` → `\/`, newlines `\r\n`; write the file as UTF-8 **with BOM**; name it `<query name>.fhqx` and put it in `Queries\Custom` (never `Standard`).
10. Keep `name` equal to the file name and `version` at `6`.

## 12. Legacy formats (read-only knowledge)

- **`.fhq`** — FH7-era query files: UTF-16LE, line-based `[Family Historian Query]` / `VERSION=` / `TYPE=` / `TAG=` / `FILTER=` text. FH8 converts these on load/restore into `.fhqx`; do not generate them.
- **Version 5 JSON** — `"version"` stored as a string (e.g. `"5.0"`), with `"column-count"`. Still readable. Do not generate; always write version 6.
