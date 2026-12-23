import std/[json, options, sequtils, strutils, tables, unicode]
import nim_sqlite
import ./database
import ./metadata
import ./taxonomy

type
  TagColumn* = object
    name*: string
    kind*: AttributeKind

  TagRow* = object
    path*: string
    cells*: seq[Option[AttributeValue]] ## Parallel to `TagTable.columns`.

  TagTable* = object
    columns*: seq[TagColumn]
    rows*: seq[TagRow]

proc loadTags*(db: DbConn, scope: string): TagTable =
  ## PRESENT files under `scope` (see `scopePredicateSql`), sorted by path, each
  ## with one cell per taxonomy attribute; attributes are sorted by name.
  var columnIndex = initTable[int, int]()
  db.transaction:
    for row in db.iterate(
      "SELECT id, name, type FROM attribute_definitions ORDER BY name"
    ):
      columnIndex[row[0].fromDb(int)] = result.columns.len
      result.columns.add TagColumn(
        name: row[1].fromDb(string), kind: parseAttributeKind(row[2].fromDb(string))
      )
    var rowIndex = initTable[int, int]()
    for row in db.iterate(
      "SELECT id, path FROM files WHERE state = 'PRESENT' AND " & scopePredicateSql &
        " ORDER BY path",
      scope,
      scope,
      scope,
      scope,
    ):
      rowIndex[row[0].fromDb(int)] = result.rows.len
      result.rows.add TagRow(
        path: row[1].fromDb(string),
        cells: newSeq[Option[AttributeValue]](result.columns.len),
      )
    for row in db.iterate(
      "SELECT file_id, attribute_id, value_text, value_integer, value_real, value_boolean FROM attribute_values"
    ):
      let fileId = row[0].fromDb(int)
      if fileId notin rowIndex:
        continue
      let column = columnIndex[row[1].fromDb(int)]
      let columns: AttributeColumns = (row[2], row[3], row[4], row[5])
      result.rows[rowIndex[fileId]].cells[column] =
        decodeAttributeValue(result.columns[column].kind, columns)

const
  elideLimit = 23
  elideKeep = 20

func oneLine(text: string): string =
  ## A table row is one line, so line breaks and tabs become spaces.
  result = text
  for ch in result.mitems:
    if ch in {'\n', '\r', '\t'}:
      ch = ' '

func elide(text: string): string =
  if text.runeLen > elideLimit:
    text.runeSubStr(0, elideKeep) & "..."
  else:
    text

func isNumeric(kind: AttributeKind): bool =
  kind in {akInteger, akReal}

proc renderTable*(table: TagTable, header: bool): string =
  ## Aligned text table: one line per file, cells separated by two spaces.
  ## Attribute values longer than 23 characters are elided; file names and
  ## headers never are. Every line ends in a newline; no lines gives "".
  var lines: seq[seq[string]]
  if header:
    var names = @["file"]
    for column in table.columns:
      names.add oneLine(column.name)
    lines.add names
  for row in table.rows:
    var cells = @[oneLine(row.path)]
    for cell in row.cells:
      cells.add(
        if cell.isSome:
          elide(oneLine(canonicalText(cell.get)))
        else:
          ""
      )
    lines.add cells
  var widths = newSeq[int](table.columns.len + 1)
  for line in lines:
    for i, text in line:
      widths[i] = max(widths[i], text.runeLen)
  for line in lines:
    var rendered = ""
    for i, text in line:
      if i > 0:
        rendered.add "  "
      let padding = repeat(' ', widths[i] - text.runeLen)
      if i > 0 and table.columns[i - 1].kind.isNumeric:
        rendered.add padding & text
      else:
        rendered.add text & padding
    result.add rendered.strip(leading = false) & "\n"

func csvField(text: string): string =
  if text.anyIt(it in {',', '"', '\r', '\n'}):
    "\"" & text.replace("\"", "\"\"") & "\""
  else:
    text

proc renderCsv*(table: TagTable, header: bool): string =
  ## RFC 4180 CSV with full values: one line per file, `\n` terminated, an
  ## empty field for a missing value. No lines gives "".
  if header:
    var names = @["file"]
    for column in table.columns:
      names.add column.name
    result.add names.map(csvField).join(",") & "\n"
  for row in table.rows:
    var fields = @[row.path]
    for cell in row.cells:
      fields.add(
        if cell.isSome:
          canonicalText(cell.get)
        else:
          ""
      )
    result.add fields.map(csvField).join(",") & "\n"

proc jsonValue(value: AttributeValue): JsonNode =
  case value.kind
  of akString, akEnum:
    %value.text
  of akInteger:
    %value.integer
  of akReal:
    %value.real
  of akBoolean:
    %value.boolean

proc renderJson*(table: TagTable): string =
  ## A JSON array with one object per file: `file`, then each attribute in
  ## column order, typed, with `null` for a missing value. Raises ValueError if
  ## an attribute is named `file`, whose key would collide with the path.
  for column in table.columns:
    if column.name == "file":
      raise newException(
        ValueError, "attribute name collides with the file column in JSON: file"
      )
  var rows = newJArray()
  for row in table.rows:
    var item = newJObject()
    item["file"] = %row.path
    for i, column in table.columns:
      item[column.name] =
        if row.cells[i].isSome:
          jsonValue(row.cells[i].get)
        else:
          newJNull()
    rows.add item
  $rows & "\n"
