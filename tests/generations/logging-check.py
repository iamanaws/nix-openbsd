"""Check native log delivery, rotation and recovery during configuration changes."""

import grp
import pwd
import stat
import subprocess
import syslog
import time
from pathlib import Path

from service_checks import check_service, eventually, process, run


def emit(name):
    message = "logging-" + name + "-" + str(time.monotonic_ns())
    syslog.openlog("generation-test")
    syslog.syslog(syslog.LOG_LOCAL0 | syslog.LOG_NOTICE, message)
    path = Path("/var/log/logging-" + name)

    def delivered():
        assert message in path.read_text()

    eventually(delivered)
    return message


def check_permissions(path):
    info = path.stat()
    assert not path.is_symlink()
    assert stat.S_IMODE(info.st_mode) == 0o640
    assert (info.st_uid, info.st_gid) == (pwd.getpwnam("root").pw_uid, grp.getgrnam("wheel").gr_gid)


def check_generation(name):
    run("/etc/rc.d/syslogd", "check")
    assert "local0.notice /var/log/logging-" + name in Path("/etc/syslog.conf").read_text()
    count = "1" if name == "a" else "2"
    assert "640 " + count + " 1 *" in Path("/etc/newsyslog.conf").read_text()
    run("newsyslog", "-n", "-f", "/etc/newsyslog.conf")
    path = Path("/var/log/logging-" + name)
    check_permissions(path)
    emit(name)
    persistence = Path("/root/logging-persistence")
    if persistence.exists():
        assert any(persistence.read_text() in p.read_text() for p in Path("/var/log").glob("logging-a*"))


def rotate(name):
    path = Path("/var/log/logging-" + name)
    before = emit(name)
    contents = path.read_bytes()
    run("newsyslog", "-nF", "-f", "/etc/newsyslog.conf", path)
    assert path.read_bytes() == contents
    run("newsyslog", "-F", "-f", "/etc/newsyslog.conf", path)
    archive = Path(str(path) + ".0")
    assert before in archive.read_text()
    check_permissions(archive)
    after = emit(name)
    assert before not in path.read_text() and after not in archive.read_text()


def live(systems):
    check_generation("a")
    # Equal-size immutable configs also have equal mtimes; a HUP can miss this change.
    a, b = ((system / "etc/syslog.conf").stat() for system in (systems.a, systems.b))
    assert a.st_size == b.st_size
    assert a.st_mtime_ns == b.st_mtime_ns
    pid = process("syslogd-parent")
    cron = process("cron")
    systems.dry_activate()
    assert not Path("/var/log/logging-b").exists()
    systems.test("a")
    assert process("syslogd-parent") == pid
    rotate("a")

    for failure in ["invalid", "failed-start", "failed-activation"]:
        pid = process("syslogd-parent")
        systems.failed_switch(failure)
        check_generation("a")
        if failure == "invalid":
            assert process("syslogd-parent") == pid
    systems.restore_boot()

    pid = process("syslogd-parent")
    preserved = Path("/var/log/logging-a").read_bytes()
    systems.test("rotation")
    assert process("syslogd-parent") == pid
    assert Path("/var/log/logging-a").read_bytes() == preserved
    created = Path("/var/log/logging-new")
    check_permissions(created)
    created.write_text("preserved across activation\n")
    systems.test("a")
    assert created.read_text() == "preserved across activation\n"
    assert process("syslogd-parent") == pid

    systems.test("without-rotation")
    assert not Path("/etc/newsyslog.conf").exists()
    assert not Path("/etc/rc.d/newsyslog_check").exists()
    emit("a")
    assert process("cron") == cron
    systems.test("a")
    check_generation("a")
    assert process("cron") == cron
    pid = process("syslogd-parent")

    systems.test("b")
    check_generation("b")
    assert process("syslogd-parent") != pid
    assert process("cron") == cron
    pid = process("syslogd-parent")
    systems.test("b")
    assert process("syslogd-parent") == pid
    rotate("b")
    rotate("b")
    assert Path("/var/log/logging-b.1").exists()

    run("/etc/rc.d/syslogd", "stop")
    systems.test("a")
    run("/etc/rc.d/syslogd", "check", exit_code=1)
    rows = subprocess.check_output(["ps", "-ax", "-o", "comm="], text=True).split()
    assert "syslogd" not in rows and "syslogd-parent" not in rows
    run("/etc/rc.d/syslogd", "start")
    check_generation("a")
    systems.switch_and_rollback(check_generation)
    assert process("cron") == cron
    Path("/root/logging-persistence").write_text(emit("a"))


if __name__ == "__main__":
    check_service("logging", live, check_generation)
