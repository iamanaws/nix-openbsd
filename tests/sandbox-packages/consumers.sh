# Run as the regular user against the outputs from this build.
set -euo pipefail
fixtures=$1
outputs=$2
site=$3
cd "$outputs/consumers"
python=$fixtures/python3/bin/python3

if [[ $4 == full ]]; then
    export PATH="$fixtures/sqlite/bin:$PATH"
    "$outputs/hello/bin/hello" | grep -Fx 'Hello, world!'
    printf 'echo   hello\n' | "$outputs/shfmt/bin/shfmt" -ln posix | grep -Fx 'echo hello'
    PYTHONPATH="$outputs/markupsafe/$site" "$python" -c \
        'import markupsafe._speedups; from markupsafe import escape; assert str(escape("<native>")) == "&lt;native&gt;"'

    cxxlib=$(readlink -f "$fixtures/libcxx")/lib
    cat > fmt.cc <<'EOF_CPP'
#include <fmt/format.h>
int main() { fmt::print("native fmt: {}\n", 42); }
EOF_CPP
    "$fixtures/cc/bin/c++" fmt.cc -I"$outputs/fmt-dev/include" -L"$outputs/fmt/lib" \
        -Wl,-rpath,"$outputs/fmt/lib" -L"$cxxlib" -Wl,-rpath,"$cxxlib" -lfmt -o fmt
    ./fmt | grep -Fx 'native fmt: 42'

    cat > inih.c <<'EOF_C'
#include <ini.h>
#include <stdlib.h>
#include <string.h>
static int handler(void *p, const char *section, const char *name, const char *value) {
    if (strcmp(section, "native") || strcmp(name, "answer")) return 0;
    *(int *)p = atoi(value);
    return 1;
}
int main(void) {
    int answer = 0;
    return ini_parse_string("[native]\nanswer=42\n", handler, &answer) || answer != 42;
}
EOF_C
    "$fixtures/cc/bin/cc" inih.c -I"$outputs/inih-dev/include" -L"$outputs/inih/lib" \
        -Wl,-rpath,"$outputs/inih/lib" -linih -o inih
    ./inih

    mkdir migrations
    cat > migrations/20260101000000_notes.sql <<'EOF_SQL'
-- migrate:up
CREATE TABLE notes (body TEXT);
INSERT INTO notes VALUES ('native sandbox');
-- migrate:down
DROP TABLE notes;
EOF_SQL
    migrate=("$outputs/dbmate/bin/dbmate" --url "sqlite:$PWD/test.sqlite"
             --migrations-dir "$PWD/migrations" --schema-file "$PWD/schema.sql")
    "${migrate[@]}" up
    test "$(sqlite3 test.sqlite 'SELECT body FROM notes;')" = 'native sandbox'
    "${migrate[@]}" rollback
    test "$(sqlite3 test.sqlite "SELECT count(*) FROM sqlite_master WHERE name='notes';")" = 0
fi

PYTHONPATH="$outputs/workflow-python/$site" "$python" -c 'import sandbox_probe; assert sandbox_probe.answer() == 42'
for name in tools autotools cmake meson; do
    test "$("$outputs/workflow-$name/bin/answer")" = 42
done
echo SANDBOX_PACKAGE_CONSUMERS_PASS
