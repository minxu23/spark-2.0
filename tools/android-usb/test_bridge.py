import unittest
import bridge


class FrameTest(unittest.TestCase):
    def test_packets(self):
        for length in range(1, bridge.LIMIT + 1):
            payload = bytes(length)
            frame = bridge.encode(bridge.DATA, 42, payload)
            self.assertNotEqual(len(frame) % 64, 0)
            self.assertEqual(bridge.decode(frame), (bridge.DATA, 42, payload))
        for kind in (bridge.OPEN, bridge.CLOSE):
            self.assertEqual(bridge.decode(bridge.encode(kind, 5)), (kind, 5, b""))

    def test_invalid(self):
        packet = bridge.encode(bridge.DATA, 42, bytes(57))
        for frame in (b"", packet[:-1], packet[:-1] + b"x", packet + packet,
                      bridge.encode(bridge.DATA, 1), bridge.encode(bridge.OPEN, 1, b"x"),
                      bridge.encode(4, 1), bridge.encode(bridge.DATA, 1, bytes(bridge.LIMIT + 1))):
            with self.assertRaises(ValueError):
                bridge.decode(frame)


if __name__ == "__main__":
    unittest.main()
