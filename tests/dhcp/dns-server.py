"""Answer the DHCP fixture's resolver queries using the existing DNS test data."""
from contextlib import ExitStack
from importlib import import_module
from pathlib import Path
import socketserver
import sys
import threading

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'generations'))
responder = import_module('dns-check').TestDNS()


class Answer(socketserver.BaseRequestHandler):
    def handle(self):
        packet, sock = self.request
        sock.sendto(responder.answer(packet), self.client_address)


# Binding each address keeps replies sourced from the queried DNS server.
with ExitStack() as stack:
    servers = [stack.enter_context(socketserver.UDPServer((address, 53), Answer))
               for address in ['192.0.2.1', '192.0.2.254']]
    threading.Thread(target=servers[0].serve_forever, daemon=True).start()
    servers[1].serve_forever()
