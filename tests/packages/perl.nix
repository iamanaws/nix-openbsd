{ runCommand, perl5 }:
{
  dbd-sqlite =
    runCommand "openbsd-perl-dbd-sqlite"
      { nativeBuildInputs = [ (perl5.withPackages (ps: [ ps.DBDSQLite ])) ]; }
      ''
        perl -MDBI <<'PERL'
        use strict;
        use warnings;
        my $db = DBI->connect("dbi:SQLite:dbname=test.db", "", "", { RaiseError => 1 });
        $db->do("CREATE TABLE records (name TEXT)");
        my $insert = $db->prepare("INSERT INTO records VALUES (?)");
        $insert->execute("committed");
        $db->begin_work;
        $insert->execute("rolled back");
        $db->rollback;
        my $rows = $db->selectcol_arrayref("SELECT name FROM records");
        die "unexpected transaction result" unless @$rows == 1 && $rows->[0] eq "committed";
        PERL
        touch "$out"
      '';
}
