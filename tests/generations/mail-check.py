"""Check native local delivery, cron mail, queues and generation rollback."""

import grp
import os
import pwd
import shlex
import socket
import stat
import time
from pathlib import Path

from service_checks import check_service, eventually, process, run


def send(recipient="root", user="bestie", token=None, offline=False):
    token = token or "mail-test-" + str(time.monotonic_ns())
    run(
        "su",
        "-l",
        user,
        "-c",
        shlex.join(["/run/wrappers/bin/sendmail", "-i", recipient]),
        input=f"To: {recipient}\nSubject: {token}\n\n{token}\n",
        # OpenBSD deliberately reports EX_TEMPFAIL after successful offline queuing.
        exit_code=75 if offline else 0,
    )
    return token


def delivered(user, token, timeout=45):
    mailbox = Path("/var/mail") / user

    def check():
        assert token in mailbox.read_text(), (user, token)
        info = mailbox.stat()
        account = pwd.getpwnam(user)
        assert not mailbox.is_symlink()
        assert info.st_uid == account.pw_uid and info.st_gid == account.pw_gid
        assert stat.S_IMODE(info.st_mode) == 0o600

    eventually(check, timeout)


def check_generation(name):
    user = "bestie" if name == "a" else "mail-test"
    run("/etc/rc.d/smtpd", "check")
    run("smtpd", "-n", "-f", "/etc/mail/smtpd.conf")
    assert "root: " + user in Path("/etc/mail/aliases").read_text()
    for path, mode, owner, group in [
        ("/var/spool/smtpd", 0o711, "root", "root"),
        ("/var/spool/smtpd/offline", 0o770, "root", "_smtpq"),
        ("/var/spool/smtpd/queue", 0o700, "_smtpq", "root"),
    ]:
        info = Path(path).stat()
        assert stat.S_IMODE(info.st_mode) == mode, path
        assert (info.st_uid, info.st_gid) == (pwd.getpwnam(owner).pw_uid, grp.getgrnam(group).gr_gid)
    wrapper = Path("/run/wrappers/bin/sendmail").stat()
    assert wrapper.st_mode & stat.S_ISGID and wrapper.st_gid == grp.getgrnam("_smtpq").gr_gid
    lock = Path("/run/wrappers/bin/lockspool").stat()
    assert lock.st_uid == 0 and lock.st_mode & stat.S_ISUID
    # The default service accepts only local submission through its Unix socket.
    for host in ["127.0.0.1", "::1"]:
        try:
            connection = socket.create_connection((host, 25), timeout=1)
        except OSError:
            pass
        else:
            connection.close()
            raise AssertionError("Unexpected SMTP listener on " + host)
    token = send("postmaster")
    delivered(user, token)
    run("su", "-l", user, "-c", shlex.join(["head", "-n", "1", "/var/mail/" + user]))
    persistence = Path("/root/mail-persistence")
    if persistence.exists():
        delivered("bestie", persistence.read_text())
    queued = Path("/root/mail-queued")
    if queued.exists():
        # The envelope was expanded under A before rebooting into B.
        delivered("bestie", queued.read_text())
    print("PASS mail generation " + name, flush=True)


def live(systems):
    check_generation("a")
    run(
        "su",
        "-l",
        "bestie",
        "-c",
        "/run/wrappers/bin/sendmail nobody@example.invalid",
        input="Subject: relay rejection\n\nThis must stay local.\n",
        exit_code=os.EX_SOFTWARE,
    )
    cron = process("cron")
    ssh = process("sshd")
    pid = process("smtpd")
    systems.dry_activate()
    assert process("smtpd") == pid
    systems.test("a")
    assert process("smtpd") == pid
    delivered("bestie", "mail-cron-a", timeout=150)

    for failure in ["invalid", "failed-start", "failed-activation"]:
        pid = process("smtpd")
        systems.failed_switch(failure)
        check_generation("a")
        if failure == "invalid":
            assert process("smtpd") == pid
    systems.restore_boot()

    retained = send("postmaster")
    delivered("bestie", retained)
    systems.test("without-mail")
    run(systems.a / "etc/rc.d/smtpd", "check", exit_code=1)
    assert not Path("/run/wrappers/bin/sendmail").exists()
    assert not Path("/run/wrappers/bin/lockspool").exists()
    systems.test("a")
    check_generation("a")
    delivered("bestie", retained)

    # A regular user must be able to queue mail while the service is stopped.
    run("/etc/rc.d/smtpd", "stop")
    token = send(offline=True)
    assert any(Path("/var/spool/smtpd/offline").iterdir())
    systems.test("b")
    run("/etc/rc.d/smtpd", "check", exit_code=1)
    run("/etc/rc.d/smtpd", "start")
    delivered("mail-test", token)
    check_generation("b")
    assert process("cron") == cron and process("sshd") == ssh
    pid = process("smtpd")
    systems.test("b")
    assert process("smtpd") == pid
    delivered("mail-test", "mail-cron-b", timeout=150)
    systems.test("a")
    check_generation("a")
    systems.switch_and_rollback()
    check_generation("a")
    assert process("cron") == cron and process("sshd") == ssh
    token = send()
    delivered("bestie", token)
    Path("/root/mail-persistence").write_text(token)

    # Keep an accepted envelope on disk across the next reboot and ruleset change.
    run("smtpctl", "pause", "mda")
    queued = send()

    def queued_envelope():
        output = run("smtpctl", "show", "queue")
        assert output and "bestie" in output

    eventually(queued_envelope, timeout=45)
    Path("/root/mail-queued").write_text(queued)


if __name__ == "__main__":
    check_service("mail", live, check_generation)
