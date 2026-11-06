"""PNG 形式の実例と合成した境界入力で、読取専用検査の契約を確認する。"""

import hashlib
import io
from pathlib import Path
import struct
import unittest
from unittest.mock import patch
import zlib

from png_validation import BUFFER_BYTES, PNG_SIGNATURE, PNGValidationError, inspect_png


def chunk(kind, data=b""):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def ihdr(width=1, height=1, depth=8, color=6, compression=0, filtering=0, interlace=0):
    return chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, depth, color, compression, filtering, interlace))


def png(raw=b"\0\xff\0\0\xff", *, header=None, palette=None, compressed=None,
        before=(), after=(), split=False):
    pieces = [PNG_SIGNATURE, header if header is not None else ihdr()]
    if palette is not None:
        pieces.append(chunk(b"PLTE", palette))
    pieces.extend(before)
    data = zlib.compress(raw) if compressed is None else compressed
    if split:
        pieces.append(chunk(b"IDAT"))
        for byte in data:
            pieces.extend((chunk(b"IDAT", bytes((byte,))), chunk(b"IDAT")))
    else:
        pieces.append(chunk(b"IDAT", data))
    pieces.extend(after)
    pieces.append(chunk(b"IEND"))
    return b"".join(pieces)


# W3C PNG 3 §8.1 の 8×8 pass pattern を用いた、小画像 fixture 用の独立生成器。
# production の pass 起点/stride や行長計算ヘルパーは呼び出さない。
ADAM7_PATTERN = (
    (1, 6, 4, 6, 2, 6, 4, 6),
    (7, 7, 7, 7, 7, 7, 7, 7),
    (5, 6, 5, 6, 5, 6, 5, 6),
    (7, 7, 7, 7, 7, 7, 7, 7),
    (3, 6, 4, 6, 3, 6, 4, 6),
    (7, 7, 7, 7, 7, 7, 7, 7),
    (5, 6, 5, 6, 5, 6, 5, 6),
    (7, 7, 7, 7, 7, 7, 7, 7),
)


def interlaced_scanlines(width, height, bits_per_pixel):
    data = bytearray()
    for pass_number in range(1, 8):
        for y in range(height):
            columns = sum(ADAM7_PATTERN[y % 8][x % 8] == pass_number for x in range(width))
            if columns:
                data.append((pass_number + y) % 5)
                data.extend(bytes((columns * bits_per_pixel + 7) // 8))
    return bytes(data)


class TrackedStream(io.BytesIO):
    def __init__(self, data, short_reads=None, fail_at=None):
        super().__init__(data)
        self.requests = []
        self.short_reads = short_reads
        self.fail_at = fail_at

    def read(self, count=-1):
        self.requests.append(count)
        if self.fail_at is not None and self.tell() >= self.fail_at:
            raise OSError("synthetic read failure")
        if self.short_reads is not None:
            count = min(count, self.short_reads)
        return super().read(count)


class PNGValidationTests(unittest.TestCase):
    def inspect(self, data, **options):
        return inspect_png(io.BytesIO(data), **options)

    def assert_rejected(self, data, code=None, **options):
        with self.assertRaises(PNGValidationError) as caught:
            self.inspect(data, **options)
        error = caught.exception
        if code is not None:
            self.assertEqual(error.code, code)
        self.assertGreaterEqual(error.bytes_read, 0)
        self.assertGreaterEqual(error.decoded_bytes, 0)
        self.assertTrue(error.message)
        return error

    def test_metadata_for_a_valid_rgba_png(self):
        data = png()
        self.assertEqual(self.inspect(data), dict(width=1, height=1, bitDepth=8, colorType=6,
                         interlaced=False, bytes=len(data), decodedBytes=5, chunks=3))

    def test_all_legal_color_depth_combinations(self):
        # width=9 の row bytes を固定し、sub-byte packing と 16-bit sample を確認する。
        cases = ((0, 1, 2), (0, 2, 3), (0, 4, 5), (0, 8, 9), (0, 16, 18),
                 (2, 8, 27), (2, 16, 54), (3, 1, 2), (3, 2, 3), (3, 4, 5),
                 (3, 8, 9), (4, 8, 18), (4, 16, 36), (6, 8, 36), (6, 16, 72))
        for color, depth, row_bytes in cases:
            with self.subTest(color=color, depth=depth):
                raw = b"".join(bytes((filter_type,)) + bytes(row_bytes) for filter_type in range(5))
                result = self.inspect(png(raw, header=ihdr(9, 5, depth, color),
                                          palette=bytes(3) if color == 3 else None))
                self.assertEqual(result["decodedBytes"], len(raw))
                self.assertEqual((result["colorType"], result["bitDepth"]), (color, depth))

    def test_adam7_with_empty_and_partial_passes(self):
        for width, height in ((1, 1), (1, 9), (9, 1), (2, 2), (4, 3), (5, 5), (8, 8), (9, 9), (16, 16)):
            for depth, color, bits_per_pixel in ((1, 0, 1), (2, 3, 2), (8, 0, 8), (16, 6, 64)):
                with self.subTest(size=(width, height), depth=depth, color=color):
                    raw = interlaced_scanlines(width, height, bits_per_pixel)
                    data = png(raw, header=ihdr(width, height, depth, color, interlace=1),
                               palette=bytes(3) if color == 3 else None, split=True)
                    result = self.inspect(data)
                    self.assertTrue(result["interlaced"])
                    self.assertEqual(result["decodedBytes"], len(raw))

    def test_idat_can_split_header_payload_and_adler_at_every_byte(self):
        data = png(split=True)
        result = self.inspect(data)
        self.assertGreater(result["chunks"], 10)
        self.assertEqual(result["decodedBytes"], 5)

    def test_multiple_empty_idat_chunks_after_complete_stream(self):
        result = self.inspect(png(after=(chunk(b"IDAT"), chunk(b"IDAT"))))
        self.assertEqual(result["chunks"], 5)

    def test_filter_byte_at_output_buffer_boundary(self):
        # 第一行65535byteの次のfilter byteが、最初の64KiB出力の最後になる。
        raw = b"\0" + bytes(65534) + b"\4" + bytes(65534)
        result = self.inspect(png(raw, header=ihdr(32767, 2, 8, 4)))
        self.assertEqual(result["decodedBytes"], 131070)

    def test_exact_output_buffer_then_eof_and_empty_idat(self):
        raw = bytes(BUFFER_BYTES)
        result = self.inspect(png(raw, header=ihdr(65535, 1, 8, 0),
                                  after=(chunk(b"IDAT"), chunk(b"IDAT"))))
        self.assertEqual(result["decodedBytes"], BUFFER_BYTES)

    def test_unknown_ancillary_and_optional_truecolor_palette(self):
        for color, raw in ((2, b"\0\xff\0\0"), (6, b"\0\xff\0\0\xff")):
            with self.subTest(color=color):
                data = png(raw, header=ihdr(color=color), palette=b"\xff\0\0",
                           before=(chunk(b"ruSt", b"private metadata"),),
                           after=(chunk(b"tEXt", b"Comment\0synthetic"),))
                self.assertEqual(self.inspect(data)["colorType"], color)

    def test_input_reads_are_bounded_even_for_large_ancillary_chunks(self):
        data = png(before=(chunk(b"ruSt", bytes(BUFFER_BYTES * 3 + 7)),))
        stream = TrackedStream(data)
        result = inspect_png(stream)
        self.assertEqual(result["bytes"], len(data))
        self.assertLessEqual(max(stream.requests), BUFFER_BYTES)
        self.assertGreater(min(stream.requests), 0)

    def test_short_stream_reads_are_supported(self):
        data = png(split=True)
        self.assertEqual(inspect_png(TrackedStream(data, short_reads=3))["decodedBytes"], 5)

    def test_caller_keeps_stream_ownership(self):
        for data in (png(), b"not PNG!"):
            stream = io.BytesIO(data)
            try:
                inspect_png(stream)
            except PNGValidationError:
                pass
            self.assertFalse(stream.closed)
            stream.close()

    def test_production_export_dimensions_and_bytes_are_unchanged(self):
        path = Path(__file__).resolve().parents[1] / "artifacts/promo/assets/export/annotated.png"
        before = hashlib.sha256(path.read_bytes()).hexdigest()
        with path.open("rb") as stream:
            result = inspect_png(stream)
        self.assertEqual((result["width"], result["height"]), (2600, 2748))
        self.assertEqual(result["decodedBytes"], (2600 * 4 + 1) * 2748)
        self.assertEqual(before, hashlib.sha256(path.read_bytes()).hexdigest())

    def test_non_png_signature_is_rejected(self):
        self.assert_rejected(b"not PNG!" + bytes(80), "invalid_png_signature")

    def test_all_truncation_points_are_rejected(self):
        data = png()
        for length in range(len(data)):
            with self.subTest(length=length):
                self.assert_rejected(data[:length])

    def test_crc_mismatches_in_each_critical_chunk(self):
        parts = (ihdr(), chunk(b"IDAT", zlib.compress(b"\0\xff\0\0\xff")), chunk(b"IEND"))
        for index in range(3):
            with self.subTest(chunk=index):
                changed = list(parts)
                part = bytearray(changed[index])
                part[-1] ^= 1
                changed[index] = bytes(part)
                self.assert_rejected(PNG_SIGNATURE + b"".join(changed), "png_crc_mismatch")

    def test_crc_mismatch_in_ancillary_chunk_is_not_ignored(self):
        bad = bytearray(chunk(b"ruSt", b"metadata"))
        bad[-1] ^= 1
        self.assert_rejected(png(before=(bytes(bad),)), "png_crc_mismatch")

    def test_ihdr_must_be_first_and_unique_and_have_correct_length(self):
        self.assert_rejected(PNG_SIGNATURE + chunk(b"ruSt") + png()[8:], "invalid_png_structure")
        self.assert_rejected(png(before=(ihdr(),)), "invalid_png_header")
        for length in (0, 12, 14):
            with self.subTest(length=length):
                self.assert_rejected(png(header=chunk(b"IHDR", bytes(length))), "invalid_png_header")

    def test_invalid_header_combinations_are_rejected(self):
        cases = (dict(width=0), dict(height=0), dict(width=2 ** 31), dict(height=2 ** 31),
                 dict(depth=0), dict(depth=3), dict(depth=4, color=2), dict(depth=16, color=3),
                 dict(color=1), dict(color=5), dict(color=7), dict(compression=1),
                 dict(filtering=1), dict(interlace=2))
        for options in cases:
            with self.subTest(options=options):
                self.assert_rejected(png(header=ihdr(**options)), "invalid_png_header")

    def test_dimension_and_pixel_limits_are_not_called_corruption(self):
        for width, height in ((65537, 1), (1, 65537), (10001, 10000)):
            with self.subTest(size=(width, height)):
                self.assert_rejected(png(header=ihdr(width, height)), "resource_limit")

    def test_palette_is_required_for_indexed_color(self):
        self.assert_rejected(png(b"\0\0", header=ihdr(color=3)), "invalid_png_palette")

    def test_palette_lengths_and_entry_count_are_validated(self):
        for palette in (b"", bytes(4), bytes(771), bytes(9)):
            with self.subTest(palette_bytes=len(palette)):
                self.assert_rejected(png(b"\0\0", header=ihdr(depth=1, color=3), palette=palette),
                                     "invalid_png_palette")

    def test_palette_order_duplicates_and_grayscale_prohibition(self):
        self.assert_rejected(png(palette=bytes(3), before=(chunk(b"PLTE", bytes(3)),)), "invalid_png_palette")
        self.assert_rejected(png(after=(chunk(b"PLTE", bytes(3)),)), "invalid_png_palette")
        for color in (0, 4):
            with self.subTest(color=color):
                self.assert_rejected(png(header=ihdr(color=color), palette=bytes(3)), "invalid_png_palette")

    def test_unknown_critical_chunks_are_explicitly_unsupported(self):
        self.assert_rejected(png(before=(chunk(b"ABCD", b"unknown"),)), "unsupported_png_critical")

    def test_invalid_chunk_type_and_length_are_rejected(self):
        for kind in (b"12AB", b"a\x00BC", b"a\xffBC"):
            with self.subTest(kind=kind):
                self.assert_rejected(png(before=(chunk(kind),)), "invalid_png_structure")
        self.assert_rejected(PNG_SIGNATURE + ihdr() + struct.pack(">I4s", 2 ** 31, b"ruSt"),
                             "invalid_png_structure")

    def test_nonconsecutive_idat_is_rejected(self):
        compressed = zlib.compress(b"\0\xff\0\0\xff")
        data = (PNG_SIGNATURE + ihdr() + chunk(b"IDAT", compressed[:4]) + chunk(b"ruSt")
                + chunk(b"IDAT", compressed[4:]) + chunk(b"IEND"))
        self.assert_rejected(data, "invalid_png_structure")

    def test_idat_and_empty_iend_are_required(self):
        self.assert_rejected(PNG_SIGNATURE + ihdr() + chunk(b"IEND"), "invalid_png_structure")
        self.assert_rejected(png()[:-12], "invalid_png_structure")
        self.assert_rejected(png()[:-12] + chunk(b"IEND", b"x"), "invalid_png_structure")

    def test_extra_bytes_and_second_image_after_iend_are_rejected(self):
        for suffix in (b"x", png(), chunk(b"IEND")):
            with self.subTest(suffix_length=len(suffix)):
                self.assert_rejected(png() + suffix, "invalid_png_structure")

    def test_apng_control_or_frame_chunks_are_explicitly_unsupported(self):
        for kind, payload in ((b"acTL", struct.pack(">II", 1, 0)),
                              (b"fcTL", bytes(26)), (b"fdAT", bytes(4))):
            for placement in ("before", "after"):
                with self.subTest(kind=kind, placement=placement):
                    self.assert_rejected(png(**{placement: (chunk(kind, payload),)}),
                                         "unsupported_png_animation")

    def test_invalid_zlib_and_checksum_are_rejected(self):
        self.assert_rejected(png(compressed=b"not zlib"), "invalid_png_compression")
        data = bytearray(zlib.compress(b"\0\xff\0\0\xff"))
        data[-1] ^= 1
        self.assert_rejected(png(compressed=bytes(data)), "invalid_png_compression")

    def test_zlib_must_end_even_if_all_scanline_bytes_are_present(self):
        compressed = zlib.compress(b"\0\xff\0\0\xff")
        for missing in (1, 2, 3, 4):
            with self.subTest(missing=missing):
                self.assert_rejected(png(compressed=compressed[:-missing]), "invalid_png_compression")

    def test_unused_data_after_zlib_and_a_second_zlib_stream_are_rejected(self):
        for suffix in (b"x", zlib.compress(b"")):
            with self.subTest(suffix_length=len(suffix)):
                self.assert_rejected(png(compressed=zlib.compress(b"\0\xff\0\0\xff") + suffix),
                                     "invalid_png_compression")

    def test_zlib_trailing_data_after_multiple_output_buffers_terminates(self):
        raw = (b"\0" + bytes(256 * 4)) * 256
        compressed = zlib.compress(raw) + b"extra bytes"
        self.assert_rejected(png(header=ihdr(256, 256), compressed=compressed), "invalid_png_compression")

    def test_short_scanlines_and_invalid_filters_are_rejected(self):
        for raw in (b"", b"\0", b"\0\xff\0\0"):
            with self.subTest(length=len(raw)):
                self.assert_rejected(png(raw), "invalid_png_scanlines")
        for filtering in (5, 255):
            with self.subTest(filter=filtering):
                self.assert_rejected(png(bytes((filtering,)) + bytes(4)), "invalid_png_scanlines")

    def test_invalid_filter_at_buffer_boundary_is_rejected(self):
        raw = b"\0" + bytes(65534) + b"\5" + bytes(65534)
        self.assert_rejected(png(raw, header=ihdr(32767, 2, 8, 4)), "invalid_png_scanlines")

    def test_many_short_rows_per_output_buffer_check_every_filter_byte(self):
        # 1 出力 buffer に多数の行が入る場合も、全行の filter byte を検査する。
        # 行長 9 byte は 64KiB と割り切れないため、buffer 境界で行が分断される。
        height = 20000
        valid = b"".join(bytes((row % 5,)) + bytes(8) for row in range(height))
        result = self.inspect(png(valid, header=ihdr(64, height, 1, 0)))
        self.assertEqual(result["decodedBytes"], len(valid))
        for row in (0, 1, 7281, 7282, height - 1):
            with self.subTest(row=row):
                raw = bytearray(valid)
                raw[row * 9] = 5
                self.assert_rejected(png(bytes(raw), header=ihdr(64, height, 1, 0)), "invalid_png_scanlines")

    def test_interlaced_rows_split_at_every_byte_keep_pass_boundaries(self):
        raw = interlaced_scanlines(13, 11, 8)
        header = ihdr(13, 11, 8, 0, interlace=1)
        self.assertEqual(self.inspect(png(raw, header=header))["decodedBytes"], len(raw))
        self.assertEqual(self.inspect(png(raw, header=header, split=True))["decodedBytes"], len(raw))
        # 最終 pass の最終行 filter byte だけを壊しても検出する。
        last_filter = len(raw) - 1 - 13
        broken = raw[:last_filter] + b"\5" + raw[last_filter + 1:]
        self.assert_rejected(png(broken, header=header), "invalid_png_scanlines")

    def test_decompression_bomb_stops_at_expected_bytes_plus_one(self):
        # 圧縮前1MiBでも、1×1 RGBAの宣言量5byteを超えた1byteで停止する。
        data = png(compressed=zlib.compress(bytes(1024 * 1024)))
        error = self.assert_rejected(data, "resource_limit")
        self.assertEqual(error.decoded_bytes, 6)

    def test_file_budget_includes_chunk_content_and_crc(self):
        data = png()
        self.assertEqual(self.inspect(data, max_bytes=len(data))["bytes"], len(data))
        self.assert_rejected(data, "resource_limit", max_bytes=len(data) - 1)
        self.assert_rejected(PNG_SIGNATURE + ihdr() + struct.pack(">I4s", 1024, b"ruSt"),
                             "resource_limit", max_bytes=100)

    def test_expanded_byte_budget_is_checked_before_decompressing(self):
        self.assertEqual(self.inspect(png(), max_decoded_bytes=5)["decodedBytes"], 5)
        error = self.assert_rejected(png(), "resource_limit", max_decoded_bytes=4)
        self.assertEqual(error.bytes_read, 33)
        self.assertEqual(error.decoded_bytes, 0)

    def test_chunk_count_budget_accepts_exact_limit(self):
        with patch("png_validation.MAX_CHUNKS", 3):
            self.assertEqual(self.inspect(png())["chunks"], 3)
        with patch("png_validation.MAX_CHUNKS", 2):
            self.assert_rejected(png(), "resource_limit")

    def test_failed_images_still_charge_expanded_budget(self):
        data = bytearray(png())
        data[-1] ^= 1  # IEND CRC: 画像展開が済んだ後の失敗。
        error = self.assert_rejected(bytes(data), "png_crc_mismatch")
        self.assertEqual((error.bytes_read, error.decoded_bytes), (len(data), 5))
        raw = (b"\0" + bytes(20 * 4)) * 20
        error = self.assert_rejected(png(header=ihdr(20, 20), compressed=b"bad zlib"),
                                     "invalid_png_compression")
        self.assertEqual(error.decoded_bytes, len(raw))

    def test_read_failure_has_diagnostic_and_failure_budget(self):
        stream = TrackedStream(png(), fail_at=33)
        with self.assertRaises(PNGValidationError) as caught:
            inspect_png(stream)
        error = caught.exception
        self.assertEqual(error.code, "unreadable_file")
        self.assertEqual((error.bytes_read, error.decoded_bytes), (33, 5))
        self.assertFalse(stream.closed)


if __name__ == "__main__":
    unittest.main()
