# Family Historian Folder Set File Format (`.fhsf`)

**Audience:** Claude (for use as a skill, in particular with the AI Connector). Working reference for reading, writing and reasoning about Family Historian (FH) folder set files. Not user documentation.

**Applies to:** Family Historian 8.

**Terminology:** the file suffix `.fhsf` stands for *Smart Folder Set*. FH's UI calls the files **folder sets** and the things inside them **smart folders** (or just folders). The source code uses `CFhSmartFolderSet` / `CFhSmartFolder`. Same thing.

**Sources:** the FH8 C++ source (`Query\FhSmartFolderSet.cpp`, `FhSmartFolder.cpp/.h`, `FhQuery.cpp`, `TDS\G_typ.cpp`) and the 13 shipped standard folder sets (FH 8.0.4.0). **[inferred]** marks my reading of code/samples rather than something stated in the source; **[unverified]** marks things I did not check.

**Prerequisite:** `Query File Format.md`. A folder set embeds the *query object* of that spec (columns, filters, parameters, expressions, operators and values are all defined there and not repeated here).

---

## 1. What a folder set is

In FH's Records Window each record type (Individuals, Families, Sources, ...) can be browsed through a **tree of smart folders**. A folder set defines that tree for one record type: what folders exist, how they nest, which rows each folder shows, how rows are grouped, and which columns are displayed.

- One `.fhsf` file = one folder set = one record type (`tag-type`).
- The set's **name is the file name** (minus `.fhsf`).
- The file is a single JSON object holding a tree of **folder objects**.
- Many folders carry an embedded **query** (the same structure as a `.fhqx` file, with a few omissions: §6).
- Some folders are driven by an embedded **Lua plugin script** instead of (or as well as) a query.

## 2. File-level facts

| Item | Value |
|---|---|
| Suffix | `.fhsf` (file-dialog description: "Family Historian Smart Folder Sets") |
| Encoding | **UTF-8 with BOM** (`EF BB BF`). Always write a BOM. When reading with a standard JSON library, strip the BOM first (e.g. Python `encoding="utf-8-sig"`; PowerShell `.TrimStart([char]0xFEFF)`). |
| Format | JSON, one object. FH reads it with its own reader (`CJsonObj`); files FH writes are the safe model to imitate. Standard JSON whitespace should be accepted **[unverified]**. |
| Line endings / layout | FH concatenates strings rather than serializing: members are written one per line, each continuation line starting with a comma, CRLF line breaks, no trailing newline (§2.1). |
| Location (installed) | Standard sets: `<CommonAppData>\Smart Folders\Standard\` Custom (user) sets: `<CommonAppData>\Smart Folders\Custom\`, where `<CommonAppData>` is `C:\ProgramData\Calico Pie\Family Historian 8\` on a default install (`fh.cpp`: `m_sCommonAppDataPath + L"Smart Folders\\Custom"`). Sets can also be imported/exported from the Manage Folder Sets dialog; an exported file is the same format. FH only ever **saves** to `Custom`; a standard set can't be saved over. In the source tree the shipped ones are in `Source Files\fh\Smart Folders\`. |
| File name | `<set name>.fhsf`. Windows file-name rules apply. |
| String escaping | Same as query files: `"`→`\"`, `\`→`\\`, **`/`→`\/`**, control chars as `\b \f \n \r \t` or `\uXXXX`; non-ASCII written literally; `<`, `>` written literally. |

### 2.1 Layout FH writes

```
{"type":"folder-set"
,"tag-type":"_ADDR"
,"desc":"Shows addresses grouped by the places that they are associated with."
,"folders":[{"type":"folder"
,"name":"All Addresses"
,"subtype":"std"
,"auto-template":false},{"type":"folder"
,"name":"Places"
,"subtype":"query-ex-cols"
,"auto-template":false
,"query":{"type":"query"
,"version":6
,...}}]}
```

Child folders (`children`) additionally start each element on a new line. A query embedded in a folder is written with the same line-per-member layout as in a `.fhqx` file, with `columns` and `filters` each on one line.

---

## 3. Top-level object

| Key | Type | Req. | Meaning |
|---|---|---|---|
| `type` | string | by convention | `"folder-set"`. (The set loader does not check it, but always write it.) |
| `tag-type` | string | **yes** | The record/query type this set browses. Same vocabulary as a query's `query-type` (§4). Unknown value ⇒ "Invalid folder set type". |
| `desc` | string | no | Description shown to the user in the folder-set list. Always written by FH (may be `""`). Long text with `\r\n` line breaks is normal. (Some shipped descriptions contain runs of stray `\r` characters, an artefact of repeated save/load; write clean `\r\n` and don't copy that.) |
| `folders` | array | no | The **top-level folder objects** in display order. Written only if there is at least one. A set with no folders loads but is useless. |

Unknown members are ignored **[inferred]**.

Note: the "copy branch" feature in FH's folder designer puts the same JSON shape on the clipboard (`type`, `tag-type`, `folders` only — no `desc`) for pasting one or more folders into another set. The pasted form is a valid minimal folder set.

## 4. Set types (`tag-type`)

Identical to the query types:

| `tag-type` | Records browsed | Shipped set |
|---|---|---|
| `INDI` | Individuals | Individuals |
| `FAM` | Families | Families |
| `NOTE` | Note records | Note Records |
| `OBJE` | Media | Media |
| `REPO` | Repositories | Repositories |
| `SOUR` | Sources | Sources |
| `_SRCT` | Source Templates | Source Templates |
| `_PLAC` | Places | Places |
| `_ADDR` | Addresses | Addresses |
| `_RNOT` | Research Notes | Research Notes |
| `FACT` | Facts (events + attributes) | Facts |
| `~SOUR` | Source citations | Source Citations |
| `~_SHAR` | Witnesses | Witnesses |

`FACT`, `~SOUR` and `~_SHAR` are *non-record* types. The other ten are *record* types. This difference matters for the first-column rule (§6.2).

The FH help says there are 15 folder set types (as for queries): the 13 above plus `SUBM` (Submitters) and `SUBN` (Submissions); no shipped set uses those two. The Header record has no folder set. Write tags exactly as shown: the folder-set loader compares `FACT`, `~SOUR` and `~_SHAR` **case-sensitively**.

Folder sets of the non-record types (`FACT`, `~SOUR`, `~_SHAR`) can only be viewed in the Query Window; record-type sets can also be viewed in the Records Window and in record selector dialogs.

All queries embedded in a set must have a `query-type` valid for the set's `tag-type`; otherwise loading that folder fails.

---

## 5. Folder objects

```json
{"type":"folder"
,"name":"Events"
,"subtype":"query"
,"auto-template":false
,"query":{ ...query object... }
,"plugin-script":"...Lua source..."
,"children":[ ...folder objects... ]}
```

| Key | Type | Req. | Meaning |
|---|---|---|---|
| `type` | string | **yes** | Must be `"folder"`. |
| `name` | string | **yes** | Folder name as shown in the tree. `""` for `column-set` folders (they aren't visible folders). Name must be present (empty is allowed). |
| `subtype` | string | **yes** | One of the six subtypes in §5.1 (plus two deprecated aliases). Unknown ⇒ the load fails. |
| `auto-template` | bool (`true`/`false`) | no | Default `false`. See §5.4. Written as a JSON bool, **not** `0`/`1` (unlike flags inside queries). |
| `query` | object | per subtype | The embedded query (§6). Present for `query`, `query-ex-cols`, `plugin-query`, `column-set`. Absent for `std` and `plugin`. |
| `plugin-script` | string | no | Lua source of a plugin. Only for `plugin` and `plugin-query` (§7). |
| `children` | array | no | Child folder objects, in order. Written only when there are children. |

FH writes the members in the order `type, name, subtype, auto-template, query, plugin-script, children`.

### 5.1 Subtypes

| `subtype` | Where | Has `query`? | What it is |
|---|---|---|---|
| `std` | Top level, or nested | no | **Top level:** a *record list* folder: shows all records of the set's type using FH's default record-window columns (generated by FH, never stored). Typically named "All &lt;Records&gt;". It may still have children that subdivide it. **Nested:** a plain container ("Simple" folder in the UI): no filtering and no columns of its own; it shows exactly the items its parent shows and uses its parent's columns (FH help: "inherits both the set of items that the parent displays and whatever set of columns its parent folder uses"). Used just to group other sub-folders (e.g. "Names", "Dates" in the Individuals set). In the UI these are the "Simple" smart folders. |
| `query` | Top level or nested | **yes** | The folder shows the rows selected by its query's filters, displayed using **the query's columns** and grouped by its `group-by` columns. Each distinct group-by value becomes a sub-folder (nesting one level per group-by column). |
| `query-ex-cols` | Top level or nested | **yes** | Like `query` for **selection and grouping** (filters, `group-by` and sort columns), but it does **not** set the display columns: those are inherited from the record-list defaults (nearest folder that sets them) **[inferred from the source's `SetsDisplayCols()`, which is false for this subtype]**. Most shipped sets use this for simple "group by X" folders. Normal columns in its query are present but not used for display. |
| `plugin` | Top level or nested | no | Folder contents are computed by a Lua script (`plugin-script`). The plugin supplies both the grouping and the records; display columns are the defaults. No stored query. |
| `plugin-query` | Top level or nested | **yes** | As `plugin`, plus a stored query whose **columns** define the display columns (`SetsDisplayCols()` is true). In the shipped sets the query has columns and no group-by columns; 7 of the 8 have no filters (the exception, *Nicknames*, has a `GEN` filter `INDI.NAME.NICK` "null" with `inverse:1`, i.e. has a nickname). |
| `column-set` | **Child** of a folder that groups (see below) | **yes** | *Not a visible folder.* Overrides the display columns for **one group-by value**. `name` is `""`. Its query has the alternative columns and a single `GBY` filter naming the group value. |
| `record-list` | top level | — | **Deprecated alias** for top-level `std`. Accepted on load; write `std`. |
| `query-mod` | child | — | **Deprecated alias** for `column-set`. Accepted on load; write `column-set`. |

Rules from the loader and class comments:

- A `std` folder written at top level is a record list; the same text nested is the plain container. The loader decides from position.
- A `column-set` folder can only be a child of a folder that does row filtering and is not the top-level record list and is not an auto-template: i.e. the parent is `query`, `query-ex-cols`, `plugin` or `plugin-query`. In practice the parent also has group-by columns (query types) or yields named groups (plugin types) whose value the `GBY` filter refers to.
- Subtypes that must carry a `query`: `query`, `query-ex-cols`, `plugin-query`, `column-set`. If it is missing the folder fails to load, **unless** `auto-template` is `true` (§5.4).
- Subtypes with no stored query (`std`, `plugin`) never have `query`; FH generates what it needs. (If one is present it's ignored/not written **[inferred]**.)

### 5.2 Nesting

`children` can nest to any depth. Each child is a complete folder object. Typical shapes in the shipped sets:

```
All Individuals                  std          (top-level record list)
Names                            std          (top-level container)
  Surnames (all)                 plugin-query
  First Names                    query
  Given Names Used               query
  Nicknames                      plugin-query
Occupations                      plugin-query
More Events & Attributes         plugin-query
   (column-set, GBY="Will")      column-set   (child of a grouping folder)
   (column-set, GBY="Census")    column-set
Dates                            std
  Birth (estimated)              query-ex-cols
Record Flags                     plugin
   (column-set, GBY="Living")    column-set
```

Top-level folders of the shipped sets use these subtypes: `std` (16 uses), `query-ex-cols` (16), `query` (6), `plugin-query` (6), `plugin` (2). Folders in the other 8 `query`, 1 `query-ex-cols` and 2 `plugin-query` cases are nested. The class header comment says top level may only be record-list/query/query-ex-cols, but shipped sets also use `plugin` and `plugin-query` at top level, so those are accepted.

### 5.2a Mapping to the "Edit Smart Folder" dialog (FH help)

| UI "Folder Type" (+ option) | `subtype` | `query` stored? |
|---|---|---|
| Simple | `std` | no |
| Query, "Query specifies display columns" **not** ticked | `query-ex-cols` | yes (filters + group-by only; non-group-by columns are ignored; display columns are inherited from the parent folder, or the default columns if top level) |
| Query, "Query specifies display columns" ticked | `query` | yes |
| Plugin, option not ticked | `plugin` | no |
| Plugin, option ticked | `plugin-query` | yes (columns only: no General/Filters tabs; `group-by` columns are ignored; its sort columns override the plugin's output order) |
| Auto (Sources / Source Citations sets only) | `query` with `auto-template:true` | no |
| Column set variant | `column-set` | yes |

How data flows: a `query`/`query-ex-cols`/`plugin` folder with a parent takes **the parent's item set as input** (so sub-folders refine their parent); a top-level one takes all items of the set's type. Each folder can filter (query filters or plugin code), group (query `group-by` columns, or plugin-returned tables) and optionally set columns. In the UI, a single stored folder can expand into a whole tree of display folders (one per distinct group value); only `std` folders map one-to-one to a displayed folder.

### 5.3 Column sets and `GBY` — how they pair

A folder that **groups** produces named sub-groups ("Adoption", "Baptism", "Census", ...):

- a `query` / `query-ex-cols` folder groups by its `group-by` columns; the group names are the column's values;
- a `plugin` / `plugin-query` folder groups by the names of the tables its script returns (§7).

To show different columns for a particular group, add a `column-set` child whose query's `filters` is `[{"filter-type":"GBY","value":"<group name>"}]` (exact group text) and whose `columns` are the columns to display for that group. Groups with no matching `column-set` use the parent's columns. Example (from the shipped Facts set): the *Events* folder groups by `=FactLabel(%FACT%)`; its children are `column-set` folders, one per event type that needs special columns — "Adoption" (columns "Person Adopted", "Adoptive Father", ...), "Baptism", "Census", "Marriage", "Will", "Christening".

**Multi-level matching (confirmed from `FhSmartFolderWnd.cpp`):** a column-set query has one `GBY` filter **per group level it targets**, in level order (first `GBY` = outermost group level of the parent folder). With N `GBY` filters it is considered for a display folder at group depth N and matches only if all N values equal (case-insensitively) the names of that folder and its N-1 ancestor group folders. A shallower column set (fewer `GBY`s) also applies to the folders beneath it unless a deeper matching column set overrides it. The first matching column set found (in `children` order) wins among equals. For `plugin`/`plugin-query` parents the levels are the nested tables the script returned (the same name-matching rule, using the display folder names). FH's Source & Citation Wizard generates sets with N=3 `GBY` filters (collection / category-subcategory / template name). Column sets can only be children of folders that filter or group (`query`, `query-ex-cols`, `plugin`, `plugin-query`): **not** of `std` or auto-template folders. Their query's `Filters` UI shows a single filter type "'Group By' Column Test".

Apart from that matching, the order of `column-set` folders among their siblings is not significant.

### 5.4 Auto-templates

`"auto-template":true` is valid only when **all** are true:

1. the folder's `subtype` is `query` (not `query-ex-cols`);
2. the set's `tag-type` is `SOUR` (Source records) or `~SOUR` (citations);
3. the folder has **no** `query` member.

FH then generates the folder's query itself, on load and on refresh, from the source templates in the project (one group/columns per Source Template). The only shipped use is the "Templated" folder under "Record Subtypes" in the Sources and Source Citations sets (siblings "Generic" and "Free Form" are ordinary `query` folders). An auto-template folder can't have `column-set` children. Never set `auto-template` on any other folder.

---

## 6. Embedded queries

The `query` member is a query object exactly as defined in `Query File Format.md`, with these conventions for folders:

| Aspect | Rule in a folder |
|---|---|
| `type`, `version` | `"query"`, `6`. |
| `name` | `""` (the folder's own `name` is what's shown). |
| `query-type` | Must equal / be valid for the set's `tag-type`. Same value as the set in practice (`"INDI"` in an `INDI` set). |
| `description` | `""`. |
| `title`, `subtitle`, `print-orientation`, `multi-page-handling`, `menu-groups`, `read-only` | **Omitted** (FH doesn't write them for folder queries). |
| `ungrouped-filters` | May appear (`"or"`). |
| `columns` | Full column objects. `group-by` columns define the grouping levels (§5.1). `hidden` columns are sort keys. |
| `filters` | `GEN`/`REL`/`LST`/`GRP` filters for `query`, `query-ex-cols`, `plugin-query`. For **`column-set`** queries: only `GBY` filters (one per query in the shipped sets). `GBY` appears nowhere else. |

### 6.1 Parameters in folder queries

Parameter filters (`prompt:1`) are allowed by the format in folder queries (the query-file loader is shared), but no shipped set uses them **[unverified how FH prompts in a folder context]**. Prefer non-parameterised filters inside folder sets.

### 6.2 First-column rule (record-type sets)

For `tag-type` of a *record* type (`INDI`, `FAM`, `NOTE`, `OBJE`, `REPO`, `SOUR`, `_SRCT`, `_PLAC`, `_ADDR`, `_RNOT`), FH requires that in **every** embedded query the first visible column (the first column that is not `hidden` and not `group-by`) is the bare record tag, e.g. `"expression":"INDI"`. On load FH enables that column if it exists, or inserts a default one (heading "&lt;Noun&gt; Records", width 120) at position 0 if it doesn't. Write it explicitly so the file round-trips unchanged.

For non-record types (`FACT`, `~SOUR`, `~_SHAR`) there's no such rule; the shipped *Facts* queries start with a `group-by` column or `FACT.DATE:COMPACT`.

(The check is applied while loading, so FH can silently modify what it loads. Don't assume a loaded-and-saved set is byte-identical to what you wrote.)

---

## 7. Plugin folders (`plugin`, `plugin-query`)

`plugin-script` holds a complete **Lua** script as a single JSON string (so every `"`, `\` and `/` is escaped and line breaks are `\n`/`\r\n`). It uses the Family Historian Lua plugin API (`fhInitialise(8)`, `fhNewItemPtr()`, `fhGetItemText(...)`, `fhGetNamedList(...)`, item-pointer methods such as `MoveTo`, `MoveNext`, `Clone`, ...). For API details use the FH help / the Bridge's help search; they are not defined here.

**Contract** (from the shipped scripts):

- The script must define a global entry-point function **`FH_GetSmartFolderData(tblItems)`**.
  - `tblItems` is a Lua array of item pointers: the records the folder is being asked to group (for a top-level folder, all records of the set's type; for nested folders, the records of the parent group) **[inferred]**. A script may ignore it (the shipped *Relations of Key Individuals* drives itself from a named list instead).
- It returns a Lua array of **group tables**. Each group table has:
  - a string field **`name`** (the folder name shown), and
  - an array part of the **item pointers** (use `ptr:Clone()`) belonging to that group, and/or **nested group tables** (which become sub-folders). E.g. a key person's table holds two nested tables, "Ancestors" and "Descendants".
- Records appearing in several groups are simply inserted in each group.
- The returned top-level array is usually sorted by `name` in the script (case-insensitive `string.lower` compare).
- Typical file boilerplate: a leading `--[[ @Title ... @Type: Smart Folder ... @Author ... @Version ... @Licence ... ]]` header comment block with `@Type: Smart Folder`, then `fhInitialise(8)`, helper functions, `FH_GetSmartFolderData`, and a `main()` that only does anything in `DEBUG_MODE`.

`plugin` folders have no `query`: the display columns are the defaults. `plugin-query` folders add a `query` purely to specify the display columns (and it is the one whose columns the folder shows). `column-set` children, keyed by the group `name` through `GBY`, may override columns per group (e.g. shipped *Record Flags*: group "Living").

**More detail from the FH Plugin Help (Smart Folder Plugins / `FH_GetSmartFolderData`):**

- FH loads and runs the whole script, then calls `FH_GetSmartFolderData` exactly **once** (again only on refresh or re-open of the pane). The script's top-level code therefore runs first; the usual `main()` is a no-op unless `DEBUG_MODE`.
- Input `tblItems`: an array of item pointers of the folder set's type (e.g. all `INDI` records for an Individuals set; fact items for a Facts set). It may be a subset (parent folders filter) and may be empty: always cope with empty input. Duplicates are not present.
- Output: an array of group tables. The returned top-level table has **no `name`** (the displayed folder takes the smart folder's own `name`). Every nested table must have a `name`. **Tip tables** hold an array of item pointers; **branch tables** hold an array of tables; nesting depth is unlimited, and the last level must always be item pointers of the correct type. Duplicates within a tip table are removed before display; selecting a branch folder shows the union (de-duplicated) of all tips beneath it. Returning items that were not in the input is allowed but considered bad practice.
- Rows are shown in script output order unless the folder is `plugin-query` and its query specifies sorts, which override.
- Smart folder plugins are **read-only**: they must not call `fhSetValue...`, `fhMoveItemBefore/After`, `fhCreateItem` or `fhDeleteItem` (error), and `fhInitialise`'s 4th parameter must be blank. Other API calls (including `fhCallBuiltInFunction`, `fhSetIniFileValue`) are allowed.
- Smart folder plugins are authored/tested in FH's Plugins window (copied in and out of the folder via the Edit Smart Folder dialog's "Edit Plugin..." button); in the file it is just the one `plugin-script` string.
- Design advice from the help: avoid user prompts (no IUP dialogs) in smart folder plugins/queries, since FH runs them automatically, possibly several at a time.

Plugin scripts embedded in folder sets are executed by FH. When generating or editing a file, treat `plugin-script` as code that will run on the user's data: write only what is needed, don't make external calls or modify records, and tell the user what the script does.

---

## 8. Loading and validation behaviour

1. FH reads the file as UTF-8, parses the JSON (failure ⇒ "Unable to open folder set '<name>'.").
2. `tag-type` is looked up (failure ⇒ "Invalid folder set type").
3. Each element of `folders` is loaded as a top-level folder. For each folder (recursively): `type` must be `folder`; `name` and `subtype` must be present; `subtype` must be recognised; for query-bearing subtypes the `query` is loaded with the query rules (and its type must be valid for the set) — **a failing folder makes the whole set report failure**. Remaining folders are still processed but the set is reported as not loaded OK **[inferred from `bOK = false` and continue]**.
4. Children are loaded recursively; a child failing fails its parent.
5. `std` / `plugin` top-level folders get an auto-generated record-list query.
6. For record-type sets the first-column rule is applied to every embedded query (§6.2).

So: **one bad folder spoils the file.** Validate carefully before handing a generated file to the user.

---

## 9. Shipped sets (FH 8.0.4.0) — structure at a glance

| Set (`tag-type`) | Top-level folders (name / subtype) |
|---|---|
| Addresses (`_ADDR`) | All Addresses / std; Places / query-ex-cols (3 group-by levels: place components) |
| Facts (`FACT`) | All Facts (events and attributes) / std; Attributes / query; Events / query (+6 `column-set` children); Censuses by Date / query |
| Families (`FAM`) | All Families / std; Husbands, Wives, Marriage Status, Parent/Spouse Pairings, Child Count / query-ex-cols |
| Individuals (`INDI`) | All Individuals / std; Names / std (4 children); Occupations, Residences, Religions, Causes of Death, More Events & Attributes, Relations of Key Individuals / plugin-query; Dates / std (child Birth (estimated) / query-ex-cols); Record Flags / plugin |
| Media (`OBJE`) | All Media / std; Media Type / query-ex-cols; Keywords / plugin; File Location / query-ex-cols; File Size / query |
| Note Records (`NOTE`) | All Note Records / std; Note Records By Size / query |
| Places (`_PLAC`) | All Places / std; Regions / query-ex-cols |
| Repositories (`REPO`) | All Repositories / std; By Region / query-ex-cols |
| Research Notes (`_RNOT`) | All Research Notes / std; Open, Closed, 3rd Status / query-ex-cols |
| Source Citations (`~SOUR`) | All Source Citations / std; Source Record Subtypes / std (children Generic / query, Free Form / query, Templated / query + auto-template) |
| Source Templates (`_SRCT`) | All Source Templates / std; Collections & Categories / query-ex-cols |
| Sources (`SOUR`) | All Sources / std; Record Subtypes / std (children as Source Citations) |
| Witnesses (`~_SHAR`) | All Witnesses / query-ex-cols; Shared Events / query-ex-cols; Roles / query |

In every set the first top-level folder is the record list ("All …"). Subtype counts across all folders in the 13 sets: `query-ex-cols` 17, `std` 16, `query` 14, `column-set` 9, `plugin-query` 8, `plugin` 2 (every `std` is top level; `column-set` folders appear only under *Facts → Events* (6), *Individuals → More Events & Attributes* (2) and *Individuals → Record Flags* (1)).

---

## 10. Examples

### 10.1 Minimal set (record list only)

```json
{"type":"folder-set"
,"tag-type":"REPO"
,"desc":"Shows all repositories."
,"folders":[{"type":"folder"
,"name":"All Repositories"
,"subtype":"std"
,"auto-template":false}]}
```

### 10.2 A grouping folder using `query-ex-cols` (shape of the shipped Addresses set)

```json
{"type":"folder-set"
,"tag-type":"_ADDR"
,"desc":"Shows addresses grouped by place."
,"folders":[{"type":"folder"
,"name":"All Addresses"
,"subtype":"std"
,"auto-template":false},{"type":"folder"
,"name":"Places"
,"subtype":"query-ex-cols"
,"auto-template":false
,"query":{"type":"query"
,"version":6
,"name":""
,"query-type":"_ADDR"
,"description":""
,"columns":[{"type":"column","width":80,"heading":"Place","expression":"=TextIfAny(TextPart(%_ADDR._PLAC>%,-1,1,STD),\"-\")","sort":"asc","column-type":"group-by","enabled":1,"align":"left"},{"type":"column","width":120,"heading":"Address","expression":"_ADDR","column-type":"normal","enabled":1,"align":"left"}]}}]}
```

(Abridged: the shipped one groups by three place levels and lists more columns. The first visible, non-group-by column is the record tag `_ADDR`, satisfying §6.2.)

### 10.3 Group-by with a column-set override (shape of shipped Facts → Events)

```json
{"type":"folder"
,"name":"Events"
,"subtype":"query"
,"auto-template":false
,"query":{"type":"query","version":6,"name":"","query-type":"FACT","description":""
,"columns":[{"type":"column","width":80,"heading":"Event","expression":"=FactLabel(%FACT%)","sort":"asc","column-type":"group-by","enabled":1,"align":"left"},{"type":"column","width":80,"heading":"Date","expression":"FACT.DATE:COMPACT","sort":"desc","column-type":"normal","enabled":1,"align":"left"}]
,"filters":[{"filter-type":"GEN","description":"is event","expression":"=IsAttribute(%FACT%)","operator":"true","inverse":1,"match-case":0,"enabled":1}]}
,"children":[
{"type":"folder"
,"name":""
,"subtype":"column-set"
,"auto-template":false
,"query":{"type":"query","version":6,"name":"","query-type":"FACT","description":""
,"columns":[{"type":"column","width":80,"heading":"Date","expression":"FACT.DATE:COMPACT","sort":"desc","column-type":"normal","enabled":1,"align":"left"},{"type":"column","width":172,"heading":"Person Adopted","expression":"=FactOwner(%FACT%,1,MALES_FIRST)","column-type":"normal","enabled":1,"align":"left"}]
,"filters":[{"filter-type":"GBY","value":"Adoption"}]}}]}
```

(The `children` array here, and its single `column-set`, would sit inside the set's `folders` array.)

---

## 11. Authoring checklist

1. Pick `tag-type` (§4). Name the file `<set name>.fhsf`; save under `Smart Folders\Custom`, never `Standard`.
2. First top-level folder: a `std` record list ("All &lt;Records&gt;"), no `query`.
3. For each further folder choose the subtype by what it needs:
   - simple "group by X": `query-ex-cols` with a `group-by` column;
   - choose which columns show: `query`;
   - computed groups: `plugin` / `plugin-query` with a Lua `plugin-script`;
   - per-group column overrides: add `column-set` children with a `GBY` filter;
   - source templates: `auto-template:true`, no `query` (only in `SOUR` / `~SOUR` sets).
4. Every stored query: `"version":6`, `"name":""`, `query-type` = set's `tag-type`, `"description":""`; all column keys present; record-type sets start the visible columns with the bare record tag.
5. `column-set` queries: only `GBY` filters; no other folder has `GBY`.
6. `auto-template` is a JSON `true`/`false`; flags inside queries are `0`/`1`.
7. Escape strings as per §2 (`/` → `\/`). `plugin-script` newlines as `\r\n` or `\n`.
8. Write UTF-8 **with BOM**; CRLF between members, no trailing newline, mirroring FH's layout.
9. Re-parse the finished file (strip the BOM) as JSON and check: every folder has `type/name/subtype`; every query-bearing folder has a `query`; every `column-set` has a grouping parent and one `GBY`; no `GBY` elsewhere.
10. Tell the user what was created and where; for plugin folders also say what the script does.

## 12. Open questions (not established from source/samples)

- How FH prompts for parameter filters in a folder context (none shipped; the help advises against prompts in folders).
- Which record-type tags beyond the 15 types in §4 FH would accept (none expected).

Resolved since the first draft (from FH help and `FhSmartFolderWnd.cpp`): a nested `std` folder is a pure container that inherits its parent's items and columns; sub-folders take their parent's item set as input (they refine it); a multi-level `column-set` uses several `GBY` filters, one per level (§5.3).
