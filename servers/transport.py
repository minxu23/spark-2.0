"""Plain HTTP is restricted to loopback. Never fall back from TLS."""
import hashlib
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
from pathlib import Path
from http.server import ThreadingHTTPServer

from packages.foundation.workspace import require


class Listener(ThreadingHTTPServer):
    daemon_threads = False
    # Requests that arrive together wait to be accepted. With the usual five, the next ones are turned away.
    request_queue_size = 128
    # Tells a paired page how phones reach this service. Only Team on a local network sets it.
    phone_entry = None

    def finish_request(self, request, address):
        try:
            if self.context is None:
                return super().finish_request(request, address)
            # Do the TLS handshake in the request thread with a deadline.
            request.settimeout(10)
            with self.context.wrap_socket(request, server_side=True) as tls:
                super().finish_request(tls, address)
        except (ssl.SSLError, TimeoutError, ConnectionError):
            # The client can disconnect after the operation has committed.
            return


def create(space, handler, port, host="127.0.0.1", cert=None, key=None):
    require(space.mode != "local", 403, "local_only")
    require((host == "127.0.0.1" and not cert and not key) or (cert and key), 400, "tls_required")
    context = None
    if cert:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(cert, key, password=lambda: b"")
    server = Listener((host, port), handler)
    server.space = space
    server.context = context
    return server


def phone_certificate(root):
    """Return the certificate, key and fingerprint of the local network entry, creating them once.

    Phones trust exactly this certificate, so removing the two files makes every phone pair again.
    """
    cert, key = Path(root) / "phone.crt", Path(root) / "phone.key"
    require(cert.exists() == key.exists() and not cert.is_symlink() and not key.is_symlink(), 409, "phone_certificate")
    if not cert.exists():
        # Prefer the system tool, because a package manager's copy may need a configuration file.
        tool = "/usr/bin/openssl" if os.access("/usr/bin/openssl", os.X_OK) else shutil.which("openssl")
        require(tool, 503, "phone_certificate")
        with tempfile.TemporaryDirectory(dir=root) as draft:
            made = [Path(draft) / path.name for path in (cert, key)]
            subprocess.run([tool, "req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "3650",
                            "-subj", "/CN=Spark Team", "-out", made[0], "-keyout", made[1]],
                           check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=60)
            for path in made:
                path.chmod(0o600)
            # The key goes first: a lone key is refused above instead of being paired with a new certificate.
            made[1].replace(key)
            made[0].replace(cert)
    require(key.stat().st_uid == os.getuid() and not key.stat().st_mode & 0o077, 403, "phone_certificate")
    try:
        der = ssl.PEM_cert_to_DER_cert(cert.read_text())
    except ValueError:
        require(False, 409, "phone_certificate")
    return cert, key, hashlib.sha256(der).hexdigest()


def _output(*command):
    try:
        return subprocess.run(command, capture_output=True, text=True, timeout=2).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def local_addresses(port):
    """At most four addresses, the stable Bonjour name first. Asked each time, because Wi-Fi addresses change."""
    hosts = []
    if sys.platform == "darwin":
        name = _output("/usr/sbin/scutil", "--get", "LocalHostName")
        if re.fullmatch(r"[A-Za-z0-9-]{1,63}", name):
            hosts.append(name + ".local")
        for _, interface in socket.if_nameindex():
            # Physical and Wi-Fi adapters only. Phones cannot reach a VPN or a virtual machine's network.
            if re.fullmatch(r"en\d+", interface):
                hosts.append(_output("/usr/sbin/ipconfig", "getifaddr", interface))
    else:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            try:
                probe.connect(("192.0.2.1", 9))  # Picks the outgoing address. Nothing is sent.
                hosts.append(probe.getsockname()[0])
            except OSError:
                pass
    found = [host for host in dict.fromkeys(hosts) if host and not host.startswith(("127.", "169.254."))]
    return [f"https://{host}:{port}" for host in found[:4]]
