import functools
import operator
import struct
import tempfile
import unittest
import uuid
from pathlib import Path

from disklabel import patch


class DisklabelTest(unittest.TestCase):
    def image(self, path, root_first):
        data = bytearray(512 * 256)
        data[512:520] = b"EFI PART"
        struct.pack_into("<QII", data, 512 + 72, 2, 2, 128)
        root = (34, 199) if root_first else (74, 239)
        efi = (200, 239) if root_first else (34, 73)
        for index, (kind, bounds) in enumerate([
            ("824cc7a0-36a8-11e3-890a-952519ad3f61", root),
            ("c12a7328-f81f-11d2-ba4b-00a0c93ec93b", efi),
        ]):
            offset = 1024 + index * 128
            data[offset:offset + 16] = uuid.UUID(kind).bytes_le
            struct.pack_into("<QQ", data, offset + 32, *bounds)
        offset = (root[0] + 1) * 512
        for position in (0, 132):
            struct.pack_into("<I", data, offset + position, 0x82564557)
        struct.pack_into("<H", data, offset + 114, 1)
        struct.pack_into("<IIHHBBH", data, offset + 148, 150, 16, 0, 0, 7, 0, 0)
        struct.pack_into("<IIHHBBH", data, offset + 180, 166, 0, 0, 0, 0, 0, 0)
        path.write_bytes(data)
        return data, offset, root, efi

    def test_efi_entry_disk_id_and_checksum(self):
        for root_first, disk_id, initial_id in [
            (root_first, disk_id, initial_id)
            for root_first in [True, False]
            for disk_id, initial_id in [
            (None, "0000000000000000"),
            (None, "1020304050607080"),
            ("0123456789abcdef", "0000000000000000"),
            ("FEDCBA9876543210", "0000000000000000"),
            ]
        ]:
            with self.subTest(root_first=root_first, disk_id=disk_id, initial_id=initial_id), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "disk.img"
                data, offset, root, efi = self.image(path, root_first)
                data[offset + 64:offset + 72] = bytes.fromhex(initial_id)
                path.write_bytes(data)
                patch(path, disk_id)
                result = path.read_bytes()
                label = result[offset:offset + 512]
                self.assertEqual(struct.unpack_from("<IIHHBBH", label, 276),
                                 (40, efi[0], 0, 0, 8, 0, 0))
                self.assertEqual(struct.unpack_from("<IIHHBBH", label, 148),
                                 (150, root[0] + 16, 0, 0, 7, 0, 0))
                self.assertEqual(struct.unpack_from("<IIHH", label, 180),
                                 (256, 0, 0, 0))
                self.assertEqual(struct.unpack_from("<I", label, 60)[0], 256)
                self.assertEqual(struct.unpack_from("<HHII", label, 76),
                                 (0, 0, root[0], root[1] + 1))
                self.assertEqual(label[64:72], bytes.fromhex(disk_id or initial_id))
                self.assertEqual(functools.reduce(operator.xor,
                                 struct.unpack("<202H", label[:404])), 0)
                self.assertEqual(result[:offset], data[:offset])
                self.assertEqual(result[offset + 512:], data[offset + 512:])
                with self.assertRaisesRegex(ValueError, "already occupied"):
                    patch(path)
                self.assertEqual(path.read_bytes(), result)

    def test_rejects_overlaps_and_outside_root_without_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "disk.img"
            for position, value, message in [
                (1024 + 128 + 40, 100, "partition bounds"),
                (75 * 512 + 148, 151, "nested partition"),
                (75 * 512 + 152, 1, "nested partition"),
            ]:
                data, _, _, _ = self.image(path, False)
                struct.pack_into("<I", data, position, value)
                path.write_bytes(data)
                with self.subTest(position=position), self.assertRaisesRegex(ValueError, message):
                    patch(path)
                self.assertEqual(path.read_bytes(), data)

    def test_rejects_invalid_disk_ids_without_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "disk.img"
            data = bytes(1024)
            path.write_bytes(data)
            for disk_id in ["", "0000000000000000", "123", "g123456789abcdef", "0" * 17]:
                with self.subTest(disk_id=disk_id), self.assertRaisesRegex(ValueError, "disk ID"):
                    patch(path, disk_id)
                self.assertEqual(path.read_bytes(), data)

    def test_rejects_non_gpt_without_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "disk.img"
            path.write_bytes(bytes(1024))
            with self.assertRaisesRegex(ValueError, "missing GPT"):
                patch(path)
            self.assertEqual(path.read_bytes(), bytes(1024))


if __name__ == "__main__":
    unittest.main()
