package silver.dbooyvol;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Plain self-test: there is no JUnit dependency in the sidecar. */
public final class SqlBinderTest {

    private static int passed = 0;

    public static void main(String[] args) throws Exception {
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT * FROM t WHERE a = :a AND b = :b",
                "SELECT * FROM t WHERE a = ? AND b = ?", "a", "b");
        check(SqlBinder.Dialect.POSTGRES,
                "-- :x\nSELECT :y",
                "-- :x\nSELECT ?", "y");
        check(SqlBinder.Dialect.MYSQL,
                "# :x\nSELECT :y",
                "# :x\nSELECT ?", "y");
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT 1 # 2, :x",
                "SELECT 1 # 2, ?", "x");
        check(SqlBinder.Dialect.MYSQL,
                "SELECT `a:x`, :y",
                "SELECT `a:x`, ?", "y");
        check(SqlBinder.Dialect.SQLSERVER,
                "SELECT [a:x], :y",
                "SELECT [a:x], ?", "y");
        check(SqlBinder.Dialect.SQLSERVER,
                "SELECT [a]]:x], :y",
                "SELECT [a]]:x], ?", "y");
        check(SqlBinder.Dialect.ORACLE,
                "SELECT q'[it's :x]', :y FROM dual",
                "SELECT q'[it's :x]', ? FROM dual", "y");
        check(SqlBinder.Dialect.ORACLE,
                "SELECT q'{a :x}', :y FROM dual",
                "SELECT q'{a :x}', ? FROM dual", "y");
        check(SqlBinder.Dialect.ORACLE,
                "SELECT N':x', :y FROM dual",
                "SELECT N':x', ? FROM dual", "y");
        check(SqlBinder.Dialect.POSTGRES,
                "/* a /* :x */ b :y */ SELECT :z",
                "/* a /* :x */ b :y */ SELECT ?", "z");
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT $$:x$$, :y",
                "SELECT $$:x$$, ?", "y");
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT $tag$:x$tag$, :y",
                "SELECT $tag$:x$tag$, ?", "y");
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT :x::int, v := :y",
                "SELECT ?::int, v := ?", "x", "y");
        check(SqlBinder.Dialect.MYSQL,
                "SELECT 1--2, :x",
                "SELECT 1--2, ?", "x");
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT arr[1:2], :x",
                "SELECT arr[1:2], ?", "x");
        check(SqlBinder.Dialect.POSTGRES,
                "SELECT E'a\\':x', :y",
                "SELECT E'a\\':x', ?", "y");
        check(SqlBinder.Dialect.MYSQL,
                "SELECT 'a\\':x', :y",
                "SELECT 'a\\':x', ?", "y");
        check(SqlBinder.Dialect.SQLITE,
                "SELECT ':x', :y",
                "SELECT ':x', ?", "y");
        check(SqlBinder.Dialect.GENERIC,
                "SELECT \":x\", :y",
                "SELECT \":x\", ?", "y");

        System.out.println("SqlBinderTest: " + passed + " checks passed");
    }

    private static void check(SqlBinder.Dialect dialect, String sql,
                              String expectedSql, String... expectedNames) throws Exception {
        Map<String, Object> values = new LinkedHashMap<>();
        for (String name : expectedNames) values.put(name, "v");
        SqlBinder.Bound bound = SqlBinder.bind(sql, values, dialect);
        if (!expectedSql.equals(bound.sql)) {
            throw new AssertionError("SQL for " + dialect + "\n  in:  " + sql
                    + "\n  got: " + bound.sql + "\n  exp: " + expectedSql);
        }
        List<String> names = bound.names;
        if (names.size() != expectedNames.length) {
            throw new AssertionError("names for " + dialect + " " + sql + ": " + names);
        }
        for (int i = 0; i < expectedNames.length; i++) {
            if (!expectedNames[i].equals(names.get(i))) {
                throw new AssertionError("names for " + dialect + " " + sql + ": " + names);
            }
        }
        passed++;
    }
}
