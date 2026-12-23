import std/[options, strutils, tables, unicode]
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
    for row in db.iterate("SELECT id, name, type FROM attribute_definitions ORDER BY name"):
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
