package adapters

import (
	"database/sql"
	"fmt"
	nurl "net/url"
	"strings"

	_ "github.com/thda/tds"

	"github.com/kndndrj/nvim-dbee/dbee/core"
	"github.com/kndndrj/nvim-dbee/dbee/core/builders"
)

// Register SAP Sybase ASE 16 (TDS 5.0) adapter under aliases: "sybase", "ase", "tds".
func init() {
	_ = register(&Sybase{}, "sybase", "ase", "tds")
}

var _ core.Adapter = (*Sybase)(nil)

// Sybase implements core.Adapter for SAP Sybase Adaptive Server Enterprise (ASE 15.5 / 16+)
// over native TDS 5.0 using the pure-Go github.com/thda/tds driver.
type Sybase struct{}

// normalizeSybaseURL ensures a valid tds:// URL with safe Sybase ASE 16 defaults
// (port 5000, charset=utf8, encryptPassword=try for ASE 16 RSA password handshake,
// and applicationName=nvim-dbee).
func normalizeSybaseURL(rawURL string) (*nurl.URL, error) {
	trimmed := strings.TrimSpace(rawURL)
	if trimmed == "" {
		return nil, fmt.Errorf("empty sybase connection URL")
	}

	lower := strings.ToLower(trimmed)
	switch {
	case strings.HasPrefix(lower, "sybase://"):
		trimmed = "tds://" + trimmed[len("sybase://"):]
	case strings.HasPrefix(lower, "ase://"):
		trimmed = "tds://" + trimmed[len("ase://"):]
	case !strings.Contains(trimmed, "://"):
		trimmed = "tds://" + trimmed
	}

	u, err := nurl.Parse(trimmed)
	if err != nil {
		return nil, fmt.Errorf("could not parse sybase connection URL: %w", err)
	}
	u.Scheme = "tds"

	if u.Host != "" && u.Port() == "" {
		u.Host = u.Host + ":5000"
	}

	q := u.Query()
	if q.Get("charset") == "" {
		q.Set("charset", "utf8")
	}
	if q.Get("encryptPassword") == "" {
		// ASE 15.5 / 16+ RSA password encryption negotiation with transparent fallback
		q.Set("encryptPassword", "try")
	}
	if q.Get("applicationName") == "" {
		q.Set("applicationName", "nvim-dbee")
	}
	u.RawQuery = q.Encode()

	return u, nil
}

func escapeSybaseLiteral(s string) string {
	return strings.ReplaceAll(s, "'", "''")
}

func bracketSybaseIdent(s string) string {
	return "[" + strings.ReplaceAll(s, "]", "]]") + "]"
}

func (s *Sybase) Connect(rawURL string) (core.Driver, error) {
	u, err := normalizeSybaseURL(rawURL)
	if err != nil {
		return nil, err
	}

	db, err := sql.Open("tds", u.String())
	if err != nil {
		return nil, fmt.Errorf("unable to connect to sybase ase database: %w", err)
	}

	return &sybaseDriver{
		c:   builders.NewClient(db),
		url: u,
	}, nil
}

func (*Sybase) GetHelpers(opts *core.TableOptions) map[string]string {
	schema := opts.Schema
	if schema == "" {
		schema = "dbo"
	}

	qualifiedBracket := fmt.Sprintf("%s.%s", bracketSybaseIdent(schema), bracketSybaseIdent(opts.Table))
	escSchema := escapeSybaseLiteral(schema)
	escTable := escapeSybaseLiteral(opts.Table)
	escQualified := fmt.Sprintf("%s.%s", escSchema, escTable)

	columnsQuery := fmt.Sprintf(`SELECT
    c.colid AS '#'
  , CONVERT(varchar(255), c.name) AS column_name
  , CONVERT(varchar(255),
      t.name +
      CASE
        WHEN t.name IN ('varchar', 'char', 'nvarchar', 'nchar', 'univarchar', 'unichar', 'varbinary', 'binary')
          THEN '(' + CONVERT(varchar(16), c.length) + ')'
        WHEN t.name IN ('numeric', 'decimal')
          THEN '(' + CONVERT(varchar(16), ISNULL(c.prec, c.length)) + ',' + CONVERT(varchar(16), ISNULL(c.scale, 0)) + ')'
        ELSE ''
      END
    ) AS data_type
  , CASE WHEN (c.status & 8) = 8 THEN 'YES' ELSE 'NO' END AS is_nullable
  , CASE WHEN (c.status & 128) = 128 THEN 'YES' ELSE 'NO' END AS is_identity
FROM syscolumns c
INNER JOIN sysobjects o ON c.id = o.id
INNER JOIN sysusers u ON o.uid = u.uid
INNER JOIN systypes t ON c.usertype = t.usertype
WHERE o.name = '%s'
  AND u.name = '%s'
ORDER BY c.colid`, escTable, escSchema)

	return map[string]string{
		"List":         fmt.Sprintf("SELECT TOP 200 * FROM %s", qualifiedBracket),
		"Columns":      columnsQuery,
		"Describe":     fmt.Sprintf("EXEC sp_help '%s'", escQualified),
		"Indexes":      fmt.Sprintf("EXEC sp_helpindex '%s'", escQualified),
		"Constraints":  fmt.Sprintf("EXEC sp_helpconstraint '%s'", escQualified),
		"Primary Keys": fmt.Sprintf("EXEC sp_pkeys '%s', '%s'", escTable, escSchema),
		"Foreign Keys": fmt.Sprintf("EXEC sp_fkeys @fktable_name = '%s', @fktable_owner = '%s'", escTable, escSchema),
		"References":   fmt.Sprintf("EXEC sp_fkeys @pktable_name = '%s', @pktable_owner = '%s'", escTable, escSchema),
		"Space Used":   fmt.Sprintf("EXEC sp_spaceused '%s'", escQualified),
	}
}
