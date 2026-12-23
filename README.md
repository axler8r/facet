# `facet`

`facet` catalogues Linux regular files and typed metadata in
`.facet/catalogue.db` under a selected root.

## Build and Test

Use the Make targets, which invoke the project's Nix development shell:

```sh
make build
make test
make release
make test-existing
```

`test-existing` compiles and runs the regression suite without rebuilding the
application, so it can validate the release executable. Tests use disposable
roots, never the workspace catalogue. Permission-denied traversal coverage
requires a non-root test process. Individual tests can be selected with
`TEST_ARGS='"facet CLI::exact test name"'`.

## Commands and Paths

> [!NOTE]
>
> The following commands assume the `facet` executable is reachable via the
> `${PATH}` environment variable.

```sh
facet init /path/to/root
facet scan /path/to/root
facet scan --no-ignore /path/to/root
facet scan --ignore-file /path/to/extra.ignore --verbose-ignore /path/to/root
facet list /path/to/root
facet list --list-missing /path/to/root
facet untagged /path/to/root/subdir
facet tags /path/to/root/subdir
facet tags --output csv --no-header /path/to/root
facet taxonomy add note string /path/to/root
facet set a.file note 'hello world' /path/to/root
facet get a.file --json /path/to/root
facet history a.file /path/to/root
facet find 'note == "hello world"' /path/to/root
facet ignore a.file /path/to/root
```

With an explicit root, relative file paths are relative to that root. Without
one, paths are relative to the working directory and the catalogue root is
detected by searching upward. Absolute paths and lexical `./` forms work even
after a tracked file is removed. Literal backslashes remain Linux filename
characters. Paths outside the root and symlink paths are rejected.

`facet list [ROOT]` lists only PRESENT paths. Use
`facet list --list-missing [ROOT]` or `facet list -m [ROOT]` to list only
MISSING paths instead. Use `facet list --all [ROOT]` or `facet list -a [ROOT]`
to list both states. `--all` overrides missing-only selection when both flags
are supplied. Flags may appear before or after ROOT. Results are sorted by path
and reflect stored catalogue state, not a fresh filesystem check.

`facet untagged [PATH]` is read-only: it lists PRESENT catalogued files under
PATH (default: the working directory) that have no attribute value, so run
`facet scan` first or files added since the last scan are not seen. PATH is a
scope, not a root (a PATH that does not exist is an error); the catalogue root
is found by searching upward from it. Paths are root-relative and sorted like
`facet list`, MISSING files are excluded, and no matches produce empty output
with a successful exit status.

`facet tags [--output table|csv|json] [--no-header] [PATH]` is read-only. It
prints one row per PRESENT catalogued file under PATH (default: the working
directory): the file name, then one column per taxonomy attribute in
alphabetical order, with an empty cell where a file has no value. Scope, root
detection, sorting, and the need to run `facet scan` first are the same as for
`facet untagged`. The default `table` format right-aligns integer and real
columns and elides attribute values longer than 23 characters to their first 20
plus `...`; file names are never elided, and a line break or tab inside a value
shows as a space. `csv` uses RFC 4180 quoting and `json` writes an array of
objects with typed values and `null` for a missing value; neither elides.
`--no-header` omits the header row from `table` and `csv` and is an error with
`json`. `--output json` also fails if an attribute is named `file`, which would
collide with the file key.

Only `init` and `scan` create catalogues. Other commands require an existing
catalogue. `get`, `history`, and `unset` never register files; `set` can
register an in-root regular file before scanning. Value changes, registration,
and audit insertion share a transaction. Assigning the same canonical value adds
no audit event. New audit rows use SQL NULL for absent endpoints, distinct from
empty strings. The text history display retains its existing empty endpoint
format.

## Identity and Scanning

- Scans skip paths already recorded in the catalogue, even if their
  device/inode, size, or modification time changed. Their rows, metadata,
  history, timestamps, and state remain untouched; a MISSING row stays MISSING
  if its path reappears. Replacements and swaps at existing paths do not add
  rows or move metadata.
- A device/inode pair identifies one record. For paths not already recorded,
  scans add new identities or reconcile renames, preserving IDs and metadata. A
  record protected by an existing path is not moved through another alias.
  Explicit `set` registration still detects replacements and can create a new
  identity without inheriting the old metadata. Scans do not remove historical
  rows or repair duplicates already in the catalogue.
- Hard links share one record. Scans retain its canonical path while that link
  exists; otherwise they choose the lexicographically first in-root path.
  Existing noncanonical hard links can resolve metadata through their identity.
- Path lookups prefer PRESENT records, then the MISSING record with greatest
  `last_seen`, breaking ties by greatest ID. Older records are retained in
  SQLite by ID; path-based CLI commands do not expose every historical identity.
- Scan counters count identities, not hard-link directory entries. `Missing`
  counts new transitions only. Skipped identities count as `Unchanged`, without
  refreshing `last_seen` or verifying that stored file details are current.
- Scans exclude the root's entire `.facet` and `.git` trees and do not follow
  symlinks. Stable non-regular entries (FIFOs, sockets, etc.) present at
  discovery time are silently skipped, not tracked. If an accepted entry changes
  away from a regular file before reconciliation completes (e.g. it is replaced
  by a FIFO or symlink), the scan aborts rather than silently omitting or
  misclassifying it: this is not a filesystem-wide atomic snapshot.
  Traversal/stat failures likewise abort rather than infer removals.
  Reconciliation is transactional; existing paths are excluded from writes.

### Ignoring paths

- Every traversed directory's `.gitignore` and `.facetignore` are read and
  applied to its subtree, using full gitignore pattern syntax (wildcards, `**`,
  `!` negation, trailing `/` for directory-only, leading `/` anchoring). Later
  rules within a directory, and deeper directories, take precedence.
- `--no-ignore` disables this automatic `.gitignore`/`.facetignore` discovery;
  explicit `--ignore-file PATH` rules are still applied.
- `--ignore-file PATH` adds rules from PATH, applied repo-wide with the highest
  precedence (after discovered files). Repeat the flag to layer multiple files
  in order; PATH must exist or the scan fails.
- `--verbose-ignore` prints one `Ignored: PATH (matched PATTERN from SOURCE)`
  line per skipped path.
- `facet ignore PATH` untracks a currently tracked `PATH`: it appends a
  root-anchored, escaped literal-match rule for it to `.facetignore` (creating
  the file if needed), then deletes the file's catalogue row, attribute values,
  and history. Future scans exclude the path via that rule instead of re-adding
  it.

Pattern matching supports `*`, `?`, `[...]` bracket expressions (including POSIX
classes such as `[[:digit:]]`), `**` (including a trailing `foo/**`, which
matches only descendants of `foo`, not `foo` itself), anchoring, directory-only
patterns, and backslash-escaped `#`, `!`, and spaces, matching `git`'s behavior
for these constructs. Matching is byte-oriented under a `C` locale; it does not
implement Unicode-aware collation, global Git excludes, or Git's tracked-file
semantics.

Device/inode identity cannot distinguish inode recycling from reappearance.
Scanning is a filesystem snapshot, not a filesystem-wide lock; concurrent file
changes may require another scan. Reads reflect the catalogue until scanning or
explicit registration updates it.

## Catalogue Housekeeping

To remove existing duplicate paths, stop other processes writing to the
catalogue and run the executable POSIX `sh` script with `sqlite3` available
(SQLite 3.25 or newer):

```sh
bin/facet-housekeeping.sh /path/to/root/.facet/catalogue.db
```

Add `--remove-missing` (or `-r`) to also delete all remaining rows whose stored
state is MISSING, after duplicate cleanup:

```sh
bin/facet-housekeeping.sh --remove-missing /path/to/root/.facet/catalogue.db
bin/facet-housekeeping.sh -r /path/to/root/.facet/catalogue.db
```

The flag can appear before or after the database path. Without it, missing rows
are retained unless discarded as duplicates. Removal uses catalogue state only,
not a filesystem check; a reappeared file may still have a MISSING row under the
scan skip policy. The missing-row count excludes rows already removed as
duplicates. Both cleanup steps share one transaction and the same backup.

Without a database path it uses `.facet/catalogue.db` in the current directory.
In the project's Nix environment, use
`nix develop -c bin/facet-housekeeping.sh /path/to/root/.facet/catalogue.db`.

The script first creates a SQLite backup in a uniquely named directory beside
the database and prints its path. For each duplicate path it keeps the row
preferred by `facet` lookups: PRESENT first, then greatest `last_seen`, then
greatest ID. All fields of the surviving row are retained.

**Deleting duplicate or MISSING rows also deletes their attribute values and
history via foreign-key cascades.** Metadata from different identities is not
merged; the backup retains the discarded data. Taxonomy definitions and
surviving rows' metadata are unchanged. The script supports schema versions 1
through 3 without migrating them, checks database and foreign-key integrity
before and after deletion, and rolls back on failure. Repeating it removes zero
further rows.

## Schema and Compatibility

Version-1 catalogues migrate automatically to version 2 when opened, including
by a read command. The transaction preserves file IDs, metadata, history,
hashes, and foreign-key relationships, and validates foreign keys before
committing. Only PRESENT paths are unique; device/inode uniqueness remains.
Migration failures roll back; unsupported future versions are rejected. Back up
important catalogues before upgrading and do not use older executables after
migration.

Absent numeric bounds are stored as SQL NULL. Existing zero/zero definitions are
ambiguous and are **not** rewritten: inspect them explicitly and, where
intended, correct `min_value`/`max_value` in a backed-up catalogue to NULL.
Removing a taxonomy definition is not a repair method: it cascades to its
values/history. Historical empty audit endpoints are similarly left unchanged.

Catalogues at schema version 3 store `integer` attribute bounds as exact
`min_integer`/`max_integer` columns rather than `REAL`. Migrating from version 1
or 2 adds these columns without rewriting existing `min_value`/`max_value`
bounds on `integer` attributes created before the upgrade: those are compared
exactly against stored integers without ever rounding the integer to float.
`real` values and bounds must be finite; `nan`/`inf`/`-inf` are rejected and
never stored. `taxonomy add` for `enum` attributes rejects duplicate values and
never partially creates a definition: definition and enum-value rows are
inserted in a single transaction.

JSON preserves the existing field names and types: numeric `size` and
`modified`, string `path` and `state`, and string-valued `attributes`, now
correctly escaped.

Queries support `==`, `!=`, `<`, `<=`, `>`, `>=`, with AND precedence over OR
(case-insensitive connectives). Operators need not have surrounding spaces. Use
JSON-style double-quoted literals for whitespace, empty strings, or reserved
words; standard JSON escapes are supported. Attribute identifiers start with a
letter or underscore, followed by letters, digits, underscores, dots, or
hyphens. Equality retains string comparison semantics; ordering compares two
integer operands exactly via `int64`, an integer against a decimal/exponent
operand via exact-integer-to-float comparison (never rounding the integer), and
two non-integer operands via `float64`. Non-finite or unparsable ordering
operands never match. Missing attributes do not satisfy comparisons, including
`!=`. Malformed expressions are rejected; parentheses and other query features
are not supported.
