import std/[options, tables]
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
