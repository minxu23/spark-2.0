"""Plain HTTP is restricted to loopback. Never fall back from TLS."""
import ssl
from http.server import ThreadingHTTPServer

from packages.foundation.workspace import require


class Listener(ThreadingHTTPServer):
    daemon_threads = False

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
