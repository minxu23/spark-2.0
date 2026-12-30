"""Developer preview: Android Open Accessory to the local Spark Personal TLS listener.
Does not inspect TLS payloads, manage pairing credentials or use ADB.
"""
import argparse
import socket
import struct
import threading
import time

import libusb_package
import usb.core
import usb.util

HEADER = struct.Struct(">BIH")
OPEN, DATA, CLOSE = 1, 2, 3
LIMIT = 15 * 1024


def encode(kind, channel, data=b""):
    raw = HEADER.pack(kind, channel, len(data)) + data
    return raw + (b"\0" if len(raw) % 64 == 0 else b"")


def decode(packet):
    if len(packet) < HEADER.size:
        raise ValueError("short USB packet")
    kind, channel, size = HEADER.unpack_from(packet)
    data = packet[HEADER.size:HEADER.size + size]
    if (kind not in (OPEN, DATA, CLOSE) or size > LIMIT or (kind == DATA) != bool(size)
            or encode(kind, channel, data) != packet):
        raise ValueError("malformed USB packet")
    return kind, channel, data


def find(vendor, products):
    backend = libusb_package.get_libusb1_backend()
    if backend is None:
        raise RuntimeError("libusb unavailable")
    devices = [d for d in usb.core.find(find_all=True, idVendor=vendor, backend=backend) if d.idProduct in products]
    if len(devices) > 1:
        raise RuntimeError("Connect only one test phone")
    return devices[0] if devices else None


def accessory(switch):
    dev = find(0x18D1, (0x2D00, 0x2D01))
    if switch:
        if dev is not None:
            raise RuntimeError("Already in accessory mode. Omit --switch-fold7")
        phone = find(0x04E8, (0x6860,))
        if phone is None:
            raise RuntimeError("Samsung MTP device not found")
        location = phone.bus, phone.port_numbers
        version = int.from_bytes(phone.ctrl_transfer(0xc0, 51, 0, 0, 2, timeout=1500), "little")
        if version not in (1, 2):
            raise RuntimeError("Unsupported AOA protocol")
        for i, text in enumerate(["Spark", "Spark Personal", "Spark USB sync", "1"]):
            raw = text.encode("ascii") + b"\0"
            if phone.ctrl_transfer(0x40, 52, 0, i, raw, timeout=1500) != len(raw):
                raise RuntimeError("Failed to configure USB")
        phone.ctrl_transfer(0x40, 53, 0, 0, b"", timeout=1500)
        usb.util.dispose_resources(phone)
        for _ in range(60):
            time.sleep(.25)
            dev = find(0x18D1, (0x2D00, 0x2D01))
            if dev is not None:
                if location != (dev.bus, dev.port_numbers):
                    raise RuntimeError("Unexpected USB port")
                break
    if dev is None:
        raise RuntimeError("No Android accessory attached")
    if dev.product != "SAMSUNG_Android":
        raise RuntimeError("Unexpected USB product")
    return dev


def exchange(dev, port):
    interface = dev.get_active_configuration()[(0, 0)]
    usb.util.claim_interface(dev, 0)
    endpoints = {usb.util.endpoint_direction(e.bEndpointAddress): e for e in interface
                 if usb.util.endpoint_type(e.bmAttributes) == usb.util.ENDPOINT_TYPE_BULK}
    incoming = endpoints[usb.util.ENDPOINT_IN]
    outgoing = endpoints[usb.util.ENDPOINT_OUT]
    lock = threading.Lock()
    totals = [0, 0, 0]

    def write(kind, channel, payload=b""):
        packet = encode(kind, channel, payload)
        with lock:
            if outgoing.write(packet, timeout=8000) != len(packet):
                raise IOError("short USB write")
            totals[1] += len(payload)

    def disconnect(client):
        if client is not None:
            try:
                client.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            client.close()

    def receive(client, channel):
        try:
            while True:
                data = client.recv(LIMIT)
                if not data:
                    break
                write(DATA, channel, data)
        except OSError:
            pass
        finally:
            client.close()
            try:
                write(CLOSE, channel)
            except OSError:
                pass

    active = None
    client = None
    print("AOA ready", flush=True)
    try:
        while True:
            try:
                packet = bytes(incoming.read(16384, timeout=1000))
            except usb.core.USBTimeoutError:
                continue
            kind, channel, data = decode(packet)
            if kind == OPEN:
                disconnect(client)
                active = channel
                try:
                    client = socket.create_connection(("127.0.0.1", port), timeout=5)
                except OSError:
                    write(CLOSE, channel)
                    client = None
                    continue
                client.settimeout(180)
                totals[2] += 1
                threading.Thread(target=receive, args=(client, channel), daemon=True).start()
            elif channel == active and client:
                if kind == DATA:
                    try:
                        client.sendall(data)
                        totals[0] += len(data)
                    except OSError:
                        disconnect(client)
                        client = None
                else:
                    disconnect(client)
                    client = None
                    print("USB bytes up/down, sessions:", *totals, flush=True)
    finally:
        disconnect(client)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--switch-fold7", action="store_true", help="switch the single attached Samsung MTP phone to AOA")
    parser.add_argument("--fixture-port", type=int, default=18764, help="loopback port of the isolated Spark fixture")
    args = parser.parse_args()
    device = accessory(args.switch_fold7)
    try:
        exchange(device, args.fixture_port)
    finally:
        usb.util.dispose_resources(device)
