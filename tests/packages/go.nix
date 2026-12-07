{
  runCommand,
  sql-migrate,
  sqlite,
}:
{
  sql-migrate =
    runCommand "openbsd-go-sql-migrate"
      {
        nativeBuildInputs = [
          sql-migrate
          sqlite
        ];
      }
      ''
        ln -s ${sql-migrate.src}/test-migrations test-migrations
        config=${sql-migrate.src}/test-integration/dbconfig.yml
        sql-migrate up -config="$config" -env=sqlite
        test "$(sqlite3 test.db 'SELECT id FROM people')" = 1
        sql-migrate down -config="$config" -env=sqlite -limit=1
        test "$(sqlite3 test.db 'SELECT count(*) FROM people')" = 0
        touch "$out"
      '';
}
