"""読み取り専用の、資源を制限した PNG 構造・画像ストリーム検査。

呼び出し側が安全に開いたバイナリ stream だけを受け取り、パスは開かない。
画素の unfilter、色変換、描画、palette index、ancillary chunk の意味は
検査しない。PNG 全仕様への適合や、表示・マスクの正しさを保証するものではない。

形式の根拠: https://www.w3.org/TR/2025/REC-png-3-20250624/
"""

import struct
import zlib


PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
BUFFER_BYTES = 64 * 1024
MAX_PNG_BYTES = 128 * 1024 * 1024
MAX_DECODED_BYTES = 512 * 1024 * 1024
MAX_DIMENSION = 65536
MAX_PIXELS = 100_000_000
MAX_CHUNKS = 100_000

_BIT_DEPTHS = {0: (1, 2, 4, 8, 16), 2: (8, 16), 3: (1, 2, 4, 8),
               4: (8, 16), 6: (8, 16)}
_SAMPLES = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
_ADAM7 = ((0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4),
          (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2))


class PNGValidationError(Exception):
    """診断と失敗途中の資源予算。decoded_bytes は実測値とは限らない。

    zlib が例外を投げると内部の展開量は取得できないため、IHDR を受理した
    後の失敗には期待展開量を保守的に課金する。成功結果の decodedBytes は
    実際に確認した scanline byte 数に一致する。
    """

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message
        self.bytes_read = 0
        self.decoded_bytes = 0


class _Reader:
    def __init__(self, stream, limit):
        self.stream = stream
        self.limit = min(limit, MAX_PNG_BYTES)
        self.bytes_read = 0

    def exact(self, count):
        if self.bytes_read + count > self.limit:
            raise PNGValidationError("resource_limit", "PNG exceeds the permitted file byte budget.")
        data = bytearray()
        while len(data) < count:
            part = self.stream.read(min(BUFFER_BYTES, count - len(data)))
            self.bytes_read += len(part)
            if not part:
                raise PNGValidationError("invalid_png_structure", "PNG is truncated before its IEND chunk.")
            data.extend(part)
        return bytes(data)

    def end(self):
        # 上限ちょうどのファイルでも EOF を確認する。追加読取は最大 1 byte。
        extra = self.stream.read(1)
        self.bytes_read += len(extra)
        if extra:
            raise PNGValidationError("invalid_png_structure", "PNG contains bytes after IEND.")


class _Scanlines:
    def __init__(self, width, height, bit_depth, color_type, interlace, limit):
        bits_per_pixel = bit_depth * _SAMPLES[color_type]
        dimensions = [(width, height)]
        if interlace:
            dimensions = []
            for x, y, dx, dy in _ADAM7:
                columns = max(0, (width - x + dx - 1) // dx)
                rows = max(0, (height - y + dy - 1) // dy)
                # 空の pass には filter byte も存在しない。
                if columns and rows:
                    dimensions.append((columns, rows))
        self.passes = [((columns * bits_per_pixel + 7) // 8, rows)
                       for columns, rows in dimensions]
        self.expected = sum((row_bytes + 1) * rows for row_bytes, rows in self.passes)
        if self.expected > min(limit, MAX_DECODED_BYTES):
            raise PNGValidationError("resource_limit", "PNG scanlines exceed the permitted expanded byte budget.")
        self.received = 0
        self.pass_index = 0
        self.row_bytes, self.rows_left = self.passes[0]
        self.row_remaining = 0

    def consume(self, data):
        self.received += len(data)
        if self.received > self.expected:
            raise PNGValidationError("resource_limit", "Expanded PNG data exceeds its IHDR scanline byte bound.")
        position = 0
        size = len(data)
        while position < size:
            if self.row_remaining:
                # 前回の呼び出しから続く行の残り。
                consumed = min(self.row_remaining, size - position)
                position += consumed
                self.row_remaining -= consumed
                if self.row_remaining == 0:
                    self._finish_rows(1)
                continue
            # 行頭。この pass 内で filter byte が data に含まれる行をまとめて扱い、
            # filter byte を stride 付き slice で一括検査する（行ごとの Python ループを避ける）。
            # 検査対象・受理条件・診断は 1 行ずつ処理した場合と同一。
            stride = self.row_bytes + 1
            rows = min(self.rows_left, (size - position + stride - 1) // stride)
            end = position + rows * stride
            if max(data[position:end:stride]) > 4:
                raise PNGValidationError("invalid_png_scanlines", "PNG contains an invalid scanline filter byte.")
            if end <= size:
                position = end
                self._finish_rows(rows)
            else:
                # 最後の行は filter byte を含む途中までしか届いていない。
                self._finish_rows(rows - 1)
                self.row_remaining = end - size
                position = size

    def _finish_rows(self, count):
        self.rows_left -= count
        if self.rows_left == 0:
            self.pass_index += 1
            if self.pass_index < len(self.passes):
                self.row_bytes, self.rows_left = self.passes[self.pass_index]

    def finish(self):
        if self.received != self.expected or self.pass_index != len(self.passes):
            raise PNGValidationError("invalid_png_scanlines", "PNG image data is shorter than its IHDR scanlines require.")


class _ImageData:
    def __init__(self, scanlines):
        self.scanlines = scanlines
        self.decoder = zlib.decompressobj()

    def consume(self, data):
        if self.decoder.eof:
            if data:
                raise PNGValidationError("invalid_png_compression", "PNG IDAT contains data after the zlib stream.")
            return
        while True:
            # 宣言量を超えるストリームも、超過の 1 byte だけで拒否する。
            limit = min(BUFFER_BYTES, self.scanlines.expected - self.scanlines.received + 1)
            try:
                output = self.decoder.decompress(data, limit)
            except zlib.error:
                raise PNGValidationError("invalid_png_compression", "PNG IDAT has an invalid zlib stream or checksum.") from None
            self.scanlines.consume(output)
            if self.decoder.unused_data:
                raise PNGValidationError("invalid_png_compression", "PNG IDAT contains data after the zlib stream.")
            # eof 後の unconsumed_tail 再投入は同じ末尾を繰り返す場合がある。
            if self.decoder.eof:
                return
            remaining = self.decoder.unconsumed_tail
            if remaining:
                if not output and remaining == data:
                    raise PNGValidationError("invalid_png_compression", "PNG zlib stream cannot make progress.")
                data = remaining
            elif len(output) == limit:
                data = b""  # zlib 内部に残った出力も同じ上限で取り出す。
            else:
                return

    def finish(self):
        self.consume(b"")
        if not self.decoder.eof:
            raise PNGValidationError("invalid_png_compression", "PNG IDAT zlib stream is incomplete.")
        self.scanlines.finish()


def _header(data):
    width, height, depth, color, compression, filtering, interlace = struct.unpack(">IIBBBBB", data)
    if (not 0 < width < 2 ** 31 or not 0 < height < 2 ** 31
            or depth not in _BIT_DEPTHS.get(color, ())
            or compression != 0 or filtering != 0 or interlace not in (0, 1)):
        raise PNGValidationError("invalid_png_header", "PNG IHDR contains unsupported or invalid image parameters.")
    if width > MAX_DIMENSION or height > MAX_DIMENSION or width * height > MAX_PIXELS:
        raise PNGValidationError("resource_limit", "PNG exceeds the dimension or pixel count limit.")
    return dict(width=width, height=height, bitDepth=depth, colorType=color, interlaced=bool(interlace))


def inspect_png(stream, *, max_bytes=MAX_PNG_BYTES, max_decoded_bytes=MAX_DECODED_BYTES):
    """PNG の構造と既定画像ストリームを検査し、寸法と検査量を返す。

    stream は先頭に位置したバイナリ読み取り stream。閉じる責務は呼び出し側。
    予算は既定上限以下へ絞れる。失敗時も PNGValidationError の予算値を合算し、
    複数の壊れた画像による累計上限の迂回を防ぐこと。
    APNG は追加フレーム未検査のまま成功扱いにせず、明示的に未対応とする。
    """
    reader = _Reader(stream, max_bytes)
    scanlines = None
    try:
        if reader.exact(8) != PNG_SIGNATURE:
            raise PNGValidationError("invalid_png_signature", "File does not have a PNG signature.")
        metadata = None
        image_data = None
        seen_palette = False
        seen_idat = False
        idat_closed = False
        chunk_count = 0
        while True:
            if chunk_count >= MAX_CHUNKS:
                raise PNGValidationError("resource_limit", "PNG exceeds the chunk count limit.")
            length, kind = struct.unpack(">I4s", reader.exact(8))
            chunk_count += 1
            if length > 2 ** 31 - 1 or any(not (65 <= c <= 90 or 97 <= c <= 122) for c in kind):
                raise PNGValidationError("invalid_png_structure", "PNG has an invalid chunk length or type.")
            if reader.bytes_read + length + 4 > reader.limit:
                raise PNGValidationError("resource_limit", "PNG chunk exceeds the permitted file byte budget.")
            if metadata is None and kind != b"IHDR":
                raise PNGValidationError("invalid_png_structure", "PNG must begin with IHDR.")
            if kind == b"IHDR":
                if metadata is not None or length != 13:
                    raise PNGValidationError("invalid_png_header", "PNG must have exactly one 13-byte IHDR.")
            elif kind in (b"acTL", b"fcTL", b"fdAT"):
                raise PNGValidationError("unsupported_png_animation", "APNG animation is not supported by this PNG check.")
            elif kind == b"PLTE":
                if (seen_palette or seen_idat or metadata["colorType"] in (0, 4)
                        or length == 0 or length > 768 or length % 3
                        or (metadata["colorType"] == 3 and length // 3 > 2 ** metadata["bitDepth"])):
                    raise PNGValidationError("invalid_png_palette", "PNG PLTE has invalid length, placement or palette size.")
                seen_palette = True
            elif kind == b"IDAT":
                if idat_closed:
                    raise PNGValidationError("invalid_png_structure", "PNG IDAT chunks must be consecutive.")
                if metadata["colorType"] == 3 and not seen_palette:
                    raise PNGValidationError("invalid_png_palette", "Indexed-color PNG requires PLTE before IDAT.")
                seen_idat = True
                if image_data is None:
                    image_data = _ImageData(scanlines)
            elif kind == b"IEND":
                if length != 0 or not seen_idat:
                    raise PNGValidationError("invalid_png_structure", "PNG needs IDAT followed by an empty IEND.")
            elif kind[0] & 0x20 == 0:
                raise PNGValidationError("unsupported_png_critical", "PNG contains an unsupported critical chunk.")
            # 未知 ancillary の意味は解釈しないが、その bytes と CRC は検査する。
            if seen_idat and kind != b"IDAT":
                idat_closed = True
            crc = zlib.crc32(kind)
            remaining = length
            header_data = b""
            while remaining:
                data = reader.exact(min(BUFFER_BYTES, remaining))
                remaining -= len(data)
                crc = zlib.crc32(data, crc)
                if kind == b"IHDR":
                    header_data = data
                elif kind == b"IDAT":
                    image_data.consume(data)
            stored_crc, = struct.unpack(">I", reader.exact(4))
            if crc != stored_crc:
                raise PNGValidationError("png_crc_mismatch", "PNG chunk CRC does not match its content.")
            if kind == b"IHDR":
                metadata = _header(header_data)
                scanlines = _Scanlines(metadata["width"], metadata["height"], metadata["bitDepth"],
                                       metadata["colorType"], metadata["interlaced"], max_decoded_bytes)
            if kind == b"IEND":
                image_data.finish()
                reader.end()
                return {**metadata, "bytes": reader.bytes_read, "decodedBytes": scanlines.received,
                        "chunks": chunk_count}
    except OSError:
        error = PNGValidationError("unreadable_file", "Cannot read PNG data.")
        error.bytes_read = reader.bytes_read
        error.decoded_bytes = max(scanlines.expected, scanlines.received) if scanlines else 0
        raise error from None
    except PNGValidationError as error:
        error.bytes_read = reader.bytes_read
        error.decoded_bytes = max(scanlines.expected, scanlines.received) if scanlines else 0
        raise
