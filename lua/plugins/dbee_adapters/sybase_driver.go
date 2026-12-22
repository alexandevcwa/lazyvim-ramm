package adapters

import (
	"context"
	"database/sql"
	"fmt"
	nurl "net/url"
	"strings"
	"time"

	"github.com/kndndrj/nvim-dbee/dbee/core"
	"github.com/kndndrj/nvim-dbee/dbee/core/builders"
)

var (
	_ core.Driver           = (*sybaseDriver)(nil)
	_ core.DatabaseSwitcher = (*sybaseDriver)(nil)
)

type sybaseDriver struct {
	c   *builders.Client
	url *nurl.URL
}

// isPureSybaseExecStatement returns true for single DML/DDL statements that do not
// return tabular result sets in TDS 5.0, allowing ExecContext to capture RowsAffected accurately.
func isPureSybaseExecStatement(query string) bool {
	trimmed := strings.TrimSpace(query)
	if trimmed == "" {
		return false
	}
	fields := strings.Fields(trimmed)
	if len(fields) == 0 {
		return false
	}
	first := strings.ToLower(fields[0])
	switch first {
	case "insert", "update", "delete", "create", "alter", "drop", "truncate", "grant", "revoke":
		// If it's a multi-batch script containing SELECT or EXEC, let QueryUntilNotEmpty handle it
		lower := strings.ToLower(trimmed)
		if strings.Contains(lower, "\nselect ") || strings.Contains(lower, "\nexec ") || strings.Contains(lower, "\nexecute ") {
			return false
		}
		return true
	default:
		return false
	}
}

func (c *sybaseDriver) Query(ctx context.Context, query string) (core.ResultStream, error) {
	if isPureSybaseExecStatement(query) {
		return c.c.Exec(ctx, query)
	}
	return c.c.QueryUntilNotEmpty(ctx, query, "SELECT @@rowcount AS 'Rows Affected'")
}

func (c *sybaseDriver) Columns(opts *core.TableOptions) ([]*core.Column, error) {
	schema := opts.Schema
	if schema == "" {
		schema = "dbo"
	}

	return c.c.ColumnsFromQuery(`
		SELECT
			CONVERT(varchar(255), c.name) AS column_name,
			CONVERT(varchar(255),
				t.name +
				CASE
					WHEN t.name IN ('varchar', 'char', 'nvarchar', 'nchar', 'univarchar', 'unichar', 'varbinary', 'binary')
						THEN '(' + CONVERT(varchar(16), c.length) + ')'
					WHEN t.name IN ('numeric', 'decimal')
						THEN '(' + CONVERT(varchar(16), ISNULL(c.prec, c.length)) + ',' + CONVERT(varchar(16), ISNULL(c.scale, 0)) + ')'
					ELSE ''
				END
			) AS data_type
		FROM syscolumns c
		INNER JOIN sysobjects o ON c.id = o.id
		INNER JOIN sysusers u ON o.uid = u.uid
		INNER JOIN systypes t ON c.usertype = t.usertype
		WHERE o.name = '%s'
		  AND u.name = '%s'
		ORDER BY c.colid`,
		escapeSybaseLiteral(opts.Table),
		escapeSybaseLiteral(schema),
	)
}

func getSybaseStructureType(typ string) core.StructureType {
	switch strings.ToUpper(strings.TrimSpace(typ)) {
	case "TABLE", "U", "S":
		return core.StructureTypeTable
	case "VIEW", "V":
		return core.StructureTypeView
	default:
		return core.StructureTypeNone
	}
}

func (c *sybaseDriver) Structure() ([]*core.Structure, error) {
	// SAP Sybase ASE 16 native catalog introspection via sysobjects + sysusers
	query := `
		SELECT
			CONVERT(varchar(255), u.name) AS table_schema,
			CONVERT(varchar(255), o.name) AS table_name,
			CASE
				WHEN RTRIM(o.type) = 'V' THEN 'VIEW'
				ELSE 'TABLE'
			END AS table_type
		FROM sysobjects o
		INNER JOIN sysusers u ON o.uid = u.uid
		WHERE o.type IN ('U', 'V')
		ORDER BY u.name, o.name`

	rows, err := c.Query(context.TODO(), query)
	if err != nil {
		return nil, err
	}

	return core.GetGenericStructure(rows, getSybaseStructureType)
}

func (c *sybaseDriver) Close() {
	c.c.Close()
}

func (c *sybaseDriver) ListDatabases() (current string, available []string, err error) {
	query := `
		SELECT
			CONVERT(varchar(255), DB_NAME()) AS current_db,
			CONVERT(varchar(255), name) AS db_name
		FROM master..sysdatabases
		WHERE name != DB_NAME()
		ORDER BY name`

	rows, err := c.Query(context.TODO(), query)
	if err != nil {
		return "", nil, err
	}
	defer rows.Close()

	for rows.HasNext() {
		row, err := rows.Next()
		if err != nil {
			return "", nil, err
		}
		if len(row) >= 2 {
			if cur, ok := row[0].(string); ok {
				current = cur
			}
			if dbName, ok := row[1].(string); ok {
				available = append(available, dbName)
			}
		}
	}

	if current == "" && c.url != nil {
		current = strings.TrimPrefix(c.url.Path, "/")
	}

	return current, available, nil
}

func (c *sybaseDriver) SelectDatabase(name string) error {
	nextURL := *c.url
	nextURL.Path = "/" + strings.TrimPrefix(name, "/")

	db, err := sql.Open("tds", nextURL.String())
	if err != nil {
		return fmt.Errorf("unable to switch sybase databases: %w", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()

	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return fmt.Errorf("unable to connect to sybase database %q: %w", name, err)
	}

	c.url = &nextURL
	c.c.Swap(db)

	return nil
}
