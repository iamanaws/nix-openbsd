"""Run native network scenarios on a private pair of OpenBSD guests."""

import json
import shlex
import socket
import sys
import tempfile
from contextlib import ExitStack
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import SOURCE, Guest, fixture_parser, install_guests, private_disk, qmp


def connect(roles, links):
    # UDP allows either peer to restart without reconnecting the other guest.
    flags = {role: [] for role in roles}
    with ExitStack() as sockets:
        for index, link in enumerate(links, 1):
            ports = []
            for _ in roles:
                endpoint = sockets.enter_context(socket.socket(type=socket.SOCK_DGRAM))
                endpoint.bind(("127.0.0.1", 0))
                ports.append(endpoint.getsockname()[1])
            for side, role in enumerate(roles):
                mac = f"52:54:00:12:{index:02x}:{side + 1:02x}"
                flags[role] += [
                    "-netdev",
                    f"socket,id=net{index},udp=127.0.0.1:{ports[1 - side]},localaddr=127.0.0.1:{ports[side]}",
                    "-device",
                    f"virtio-net-pci,netdev=net{index},id={link},mac={mac}",
                ]
    return flags


def autoconf(suite, boot, check, record, monitor, link):
    dhcp = suite == "dhcp"
    with boot("server") as server:
        check(server, "server")
        with boot("client") as client:
            check(client, "client")
            record("boot" if dhcp else "bootAndStaticExclusion")
            if not dhcp:
                check(server, "pause")
                check(client, "deprecated")
                record("preferredAddressLifetime")
                check(client, "expired")
                record("addressRouterAndDnsExpiry")
                check(server, "resume")
                check(client, "solicit")
                record("advertisementRecovery")

            check(server, "change")
            check(client, "renew")
            record("automaticRenewal" if dhcp else "prefixAndDnsChange")
            qmp(monitor, "set_link", {"name": link, "up": False})
            check(client, "disconnected")
            qmp(monitor, "set_link", {"name": link, "up": True})
            check(client, "recovered")
            record("carrierRecoveryAndDnsChange" if dhcp else "carrierRecovery")
            check(client, "restart")
            record("configurationChecksAndRestart" if dhcp else "serviceLifecycle")
        with boot("client", "-reboot" if dhcp else "-no-temporary") as client:
            check(client, "reboot")
            record("rebootPersistence" if dhcp else "rebootAndTemporaryAddressesDisabled")
        if not dhcp:
            with boot("client", "-explicit-static") as client:
                check(client, "explicit_static")
                record("explicitStaticOverride")


def routing(boot, check, record):
    guests = {}

    def launch(role, suffix=""):
        guest = boot(role, suffix, defer_login=True)
        guests[role] = stacks[role].enter_context(guest)

    def ready(role):
        guests[role].login()
        check(guests[role], "endpoint")

    def both(*action, timeout=240):
        for guest in guests.values():
            check(guest, *action, timeout=timeout)

    with ExitStack() as running:
        stacks = {role: running.enter_context(ExitStack()) for role in ("left", "right")}
        for role in stacks:
            launch(role)
        for role in stacks:
            ready(role)
        left, right = guests["left"], guests["right"]
        record("nativeBootAndIsolatedLanEndpoints")

        both("routed")
        both("traffic_policy")
        record("dualStackBgpTransitAndPfPolicy")
        for family in ("inet", "inet6"):
            check(left, "forwarding", family, "0")
            both("blocked", family)
            check(left, "forwarding", family, "1")
            both("transit")
        record("forwardingDisabledNegativeControls")
        both("repeat_startup")
        record("repeatNetworkStartup")
        check(left, "invalid_policy")
        record("invalidBgpRestartAndPfLoadPreserveTraffic")
        check(left, "stop_bgp")
        check(right, "withdrawn")
        check(left, "start_bgp")
        both("connected")
        record("bgpWithdrawalAndRestartRecovery")

        both("policy", "protected")
        both("blocked")
        both("start_ike")
        both("protected")
        record("dualStackIpsecAndPfPolicy")
        check(left, "capture")
        both("transit")
        check(left, "verify_capture")
        record("espOnWireWithoutLanCleartext")
        check(left, "restart_ike")
        both("transit")
        record("ikedRestartAndInvalidConfigRecovery")
        both("stop_ike")
        both("fail_closed")
        both("start_ike")
        both("transit")
        record("ipsecRemovedFailsClosedAndRecovers")

        for role, stack in stacks.items():
            stack.close()
            launch(role, "-reboot")
            ready(role)
            # A pending exchange can take five minutes to time out and retry.
            both("recovered", timeout=1200)
            record(role + "RebootRecovery")


def main():
    parser, suites = fixture_parser(__doc__, "network")
    args = parser.parse_args()
    suite = args.suite
    links = suites[suite]["links"]
    work = Path(tempfile.mkdtemp(prefix=f"nixopenbsd-{suite}."))
    print(f"{suite} tests: {work}", flush=True)
    roles = ("left", "right") if suite == "network" else ("server", "client")
    script = SOURCE / "tests" / suite / "check.sh"
    results = {}

    def check(guest, *action, timeout=240):
        guest.run(
            shlex.join(["bash", "-eEuo", "pipefail", str(script), str(args.fixtures), guest.state.name, *action]),
            timeout,
        )

    def record(name):
        results[name] = "passed"
        (work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        print("PASS " + name, flush=True)

    def boot(role, suffix="", *, defer_login=False):
        if role == "client":
            monitor.unlink(missing_ok=True)
        return Guest(
            args.launcher,
            states[role],
            work / (role + suffix + ".log"),
            extra_args=flags[role],
            defer_login=defer_login,
        )

    with ExitStack() as disks:
        states = {role: disks.enter_context(private_disk(args.vm_state, work / role, args.keep)) for role in roles}
        (work / "results.json").write_text("{}\n")
        with install_guests(args.launcher, states, work) as installers:
            for guest in installers.values():
                check(guest, "install")
        flags = connect(roles, links)
        if suite == "network":
            routing(boot, check, record)
        else:
            # Keep the QMP socket path short even with a long --work-dir.
            with tempfile.TemporaryDirectory(prefix="nixopenbsd-qmp.", dir="/tmp") as directory:
                monitor = Path(directory) / "client.qmp"
                flags["client"] += ["-qmp", f"unix:{monitor},server=on,wait=off"]
                autoconf(suite, boot, check, record, monitor, links[0])
        record("result")
        print(suite.upper() + "_RUNTIME_PASS", flush=True)


if __name__ == "__main__":
    main()
