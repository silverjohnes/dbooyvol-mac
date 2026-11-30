package silver.dbooyvol;

import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Rewrites named parameters (`:name`) to JDBC placeholders without touching
 * text that only looks like a parameter: string literals, quoted identifiers,
 * comments, Oracle q-quotes and PostgreSQL dollar-quotes.
 *
 * <p>The SQL dialects differ in exactly the places where a colon can appear,
 * so the scanner is dialect-aware. For example, `#` starts a comment only in
 * MySQL, `[ ... ]` quotes an identifier only in SQL Server, and a PostgreSQL
 * array slice `arr[1:2]` is ordinary SQL rather than a parameter.
 */
public final class SqlBinder {

    public enum Dialect {
        POSTGRES, ORACLE, SQLITE, CLICKHOUSE, MYSQL, SQLSERVER, GENERIC
    }

    /** SQL with named parameters rewritten to `?`, and the names in order. */
    public static final class Bound {
        public final String sql;
        public final List<String> names;

        Bound(String sql, List<String> names) {
            this.sql = sql;
            this.names = names;
        }
    }

    /** Marker for a parameter the caller did not supply. */
    private static final Object MISSING = new Object();

    private SqlBinder() { }

    /** A JDBC URL is more specific than the profile kind: a custom URL can
     *  point at MySQL or SQL Server even when the profile was created as
     *  PostgreSQL. */
    public static Dialect dialectFor(String kind, String url) {
        String u = url == null ? "" : url.trim().toLowerCase(Locale.ROOT);
        if (u.startsWith("jdbc:mysql:") || u.startsWith("jdbc:mariadb:")) return Dialect.MYSQL;
        if (u.startsWith("jdbc:sqlserver:")) return Dialect.SQLSERVER;
        if (u.startsWith("jdbc:postgresql:")) return Dialect.POSTGRES;
        if (u.startsWith("jdbc:oracle:")) return Dialect.ORACLE;
        if (u.startsWith("jdbc:sqlite:")) return Dialect.SQLITE;
        if (u.startsWith("jdbc:clickhouse:")) return Dialect.CLICKHOUSE;
        if ("postgres".equals(kind)) return Dialect.POSTGRES;
        if ("oracle".equals(kind)) return Dialect.ORACLE;
        if ("sqlite".equals(kind)) return Dialect.SQLITE;
        if ("clickhouse".equals(kind)) return Dialect.CLICKHOUSE;
        return Dialect.GENERIC;
    }

    public static Bound bind(String sql, Map<String, Object> values, Dialect dialect)
            throws SQLException {
        StringBuilder out = new StringBuilder(sql.length() + 8);
        List<String> names = new ArrayList<>();
        int n = sql.length();
        int i = 0;
        while (i < n) {
            char c = sql.charAt(i);

            if (c == '-' && i + 1 < n && sql.charAt(i + 1) == '-'
                    && dashStartsComment(sql, i, dialect)) {
                int end = sql.indexOf('\n', i);
                if (end < 0) end = n;
                out.append(sql, i, end);
                i = end;
                continue;
            }
            if (c == '#' && dialect == Dialect.MYSQL) {
                int end = sql.indexOf('\n', i);
                if (end < 0) end = n;
                out.append(sql, i, end);
                i = end;
                continue;
            }
            if (c == '/' && i + 1 < n && sql.charAt(i + 1) == '*') {
                int end = blockCommentEnd(sql, i);
                out.append(sql, i, end);
                i = end;
                continue;
            }

            // Oracle alternative quoting: q'[...]', q'{...}', q'(...)',
            // q'<...>' and q'X...X' (with any non-paired delimiter).
            if (dialect == Dialect.ORACLE && (c == 'q' || c == 'Q')
                    && i + 2 < n && sql.charAt(i + 1) == '\''
                    && !isWordPart(i > 0 ? sql.charAt(i - 1) : '\0')) {
                int end = oracleQuoteEnd(sql, i);
                if (end > i) {
                    out.append(sql, i, end);
                    i = end;
                    continue;
                }
            }
            // Oracle national string N'...'.
            if (dialect == Dialect.ORACLE && (c == 'n' || c == 'N')
                    && i + 1 < n && sql.charAt(i + 1) == '\''
                    && !isWordPart(i > 0 ? sql.charAt(i - 1) : '\0')) {
                int end = quotedEnd(sql, i + 1, '\'', false);
                out.append(sql, i, end);
                i = end;
                continue;
            }
            // PostgreSQL escape string E'...' (backslash escapes are active).
            if (dialect == Dialect.POSTGRES && (c == 'e' || c == 'E')
                    && i + 1 < n && sql.charAt(i + 1) == '\''
                    && !isWordPart(i > 0 ? sql.charAt(i - 1) : '\0')) {
                int end = quotedEnd(sql, i + 1, '\'', true);
                out.append(sql, i, end);
                i = end;
                continue;
            }

            if (c == '\'' || c == '"') {
                boolean backslash = dialect == Dialect.MYSQL;
                int end = quotedEnd(sql, i, c, backslash);
                out.append(sql, i, end);
                i = end;
                continue;
            }
            if (c == '`' && dialect == Dialect.MYSQL) {
                int end = quotedEnd(sql, i, '`', false);
                out.append(sql, i, end);
                i = end;
                continue;
            }
            if (c == '[' && dialect == Dialect.SQLSERVER) {
                int end = bracketEnd(sql, i);
                out.append(sql, i, end);
                i = end;
                continue;
            }
            if (c == '$' && dialect == Dialect.POSTGRES) {
                int end = dollarQuoteEnd(sql, i);
                if (end > i) {
                    out.append(sql, i, end);
                    i = end;
                    continue;
                }
            }

            if (c == ':') {
                if (i + 1 < n && (sql.charAt(i + 1) == ':' || sql.charAt(i + 1) == '=')) {
                    out.append(sql, i, i + 2);
                    i += 2;
                    continue;
                }
                int j = i + 1;
                if (j < n && (Character.isLetter(sql.charAt(j)) || sql.charAt(j) == '_')) {
                    int k = j + 1;
                    while (k < n) {
                        char d = sql.charAt(k);
                        if (!(Character.isLetterOrDigit(d) || d == '_' || d == '$' || d == '#')) break;
                        k++;
                    }
                    String name = sql.substring(j, k);
                    if (lookup(values, name) == MISSING) {
                        throw new SQLException("Не задано значение параметра :" + name);
                    }
                    out.append('?');
                    names.add(name);
                    i = k;
                    continue;
                }
            }

            out.append(c);
            i++;
        }
        return new Bound(out.toString(), names);
    }

    private static boolean dashStartsComment(String sql, int i, Dialect dialect) {
        // MySQL treats `--` as a comment only when whitespace or a control
        // character follows; `a--b` is two minus operators there.
        if (dialect != Dialect.MYSQL) return true;
        if (i + 2 >= sql.length()) return true;
        char after = sql.charAt(i + 2);
        return Character.isWhitespace(after) || Character.isISOControl(after);
    }

    /** Index just past the closing `*&#47;`, honouring nested comments. */
    private static int blockCommentEnd(String sql, int start) {
        int n = sql.length();
        int depth = 1;
        int i = start + 2;
        while (i < n) {
            if (i + 1 < n && sql.charAt(i) == '/' && sql.charAt(i + 1) == '*') {
                depth++;
                i += 2;
            } else if (i + 1 < n && sql.charAt(i) == '*' && sql.charAt(i + 1) == '/') {
                depth--;
                i += 2;
                if (depth == 0) return i;
            } else {
                i++;
            }
        }
        return n;
    }

    private static int quotedEnd(String sql, int start, char quote, boolean backslash) {
        int n = sql.length();
        int i = start + 1;
        while (i < n) {
            char c = sql.charAt(i);
            if (backslash && c == '\\') {
                i += 2;
                continue;
            }
            if (c == quote) {
                if (i + 1 < n && sql.charAt(i + 1) == quote) {
                    i += 2;
                    continue;
                }
                return i + 1;
            }
            i++;
        }
        return n;
    }

    private static int bracketEnd(String sql, int start) {
        int n = sql.length();
        int i = start + 1;
        while (i < n) {
            if (sql.charAt(i) == ']') {
                if (i + 1 < n && sql.charAt(i + 1) == ']') {
                    i += 2;
                    continue;
                }
                return i + 1;
            }
            i++;
        }
        return n;
    }

    private static int oracleQuoteEnd(String sql, int start) {
        int n = sql.length();
        char open = sql.charAt(start + 2);
        char close;
        switch (open) {
            case '[': close = ']'; break;
            case '{': close = '}'; break;
            case '(': close = ')'; break;
            case '<': close = '>'; break;
            default: close = open; break;
        }
        String terminator = String.valueOf(close) + "'";
        int end = sql.indexOf(terminator, start + 3);
        return end < 0 ? n : end + terminator.length();
    }

    private static int dollarQuoteEnd(String sql, int start) {
        int n = sql.length();
        int tagEnd = start + 1;
        while (tagEnd < n) {
            char c = sql.charAt(tagEnd);
            if (!(Character.isLetterOrDigit(c) || c == '_')) break;
            tagEnd++;
        }
        if (tagEnd >= n || sql.charAt(tagEnd) != '$') return start;
        String tag = sql.substring(start, tagEnd + 1);
        int end = sql.indexOf(tag, tagEnd + 1);
        return end < 0 ? n : end + tag.length();
    }

    private static boolean isWordPart(char c) {
        return Character.isLetterOrDigit(c) || c == '_' || c == '$' || c == '#';
    }

    private static Object lookup(Map<String, Object> values, String name) {
        if (values.containsKey(name)) return values.get(name);
        // Oracle bind names are case-insensitive; so is the prompt.
        for (Map.Entry<String, Object> e : values.entrySet()) {
            if (e.getKey().equalsIgnoreCase(name)) return e.getValue();
        }
        return MISSING;
    }
}
