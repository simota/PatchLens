#!/usr/bin/env python3
"""既存のPatchLens exportから、通信不要のレビュー画面を生成する。"""

import base64
import hashlib
import html
import io
import json
import math
import os
from pathlib import Path
import re
import secrets
import stat
import sys

from png_validation import PNGValidationError, inspect_png
from validate_export import (MAX_JSON_BYTES, MAX_JSON_DEPTH, SURROGATE_ESCAPE, InvalidExport,
                             SafeArgumentParser, Validator, escape_terminal_controls,
                             reject_constant, unique_object)


REVIEW_VERSION = "1.0"
MAX_REVIEW_ITEMS = 5000
MAX_TEXT_BYTES = 4 * 1024 * 1024
MAX_IMAGE_BYTES = 16 * 1024 * 1024
MAX_IMAGE_TOTAL_BYTES = 48 * 1024 * 1024
MAX_IMAGE_DECODED_BYTES = 128 * 1024 * 1024
MAX_TOTAL_DECODED_BYTES = 256 * 1024 * 1024
MAX_PANELS = 32
MAX_MODEL_BYTES = 32 * 1024 * 1024
MAX_ITEM_KEY_BYTES = 256
MAX_SAFE_INTEGER = 2 ** 53 - 1
READ_CHUNK = 64 * 1024
ASSET_DIRECTORY = Path(__file__).resolve().parent / "review_assets"
SAFE_VARIANT_KEY = re.compile(r"[A-Za-z0-9_]+(?:-[A-Za-z0-9_]+)*\Z")


class ReviewError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code, self.message = code, message


def _json_text(value):
    return json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False)


def _display(value):
    if isinstance(value, list) and value and all(isinstance(item, str) for item in value):
        return "\n".join(value)  # visibleText: one displayed line per item
    if isinstance(value, list) and value and all(
            isinstance(item, dict) and set(item) == {"kind", "value"}
            and all(isinstance(part, str) for part in item.values()) for item in value):
        return "\n".join(f"{item['kind']}: {item['value']}" for item in value)  # codeHints
    return value if isinstance(value, str) else _json_text(value)


def _has_exif_chunk(data):
    """Inspect chunk names only after inspect_png has validated every boundary and CRC."""
    offset = 8  # PNG signature
    while offset < len(data):
        if data[offset + 4:offset + 8] == b"eXIf":
            return True
        offset += int.from_bytes(data[offset:offset + 4], "big") + 12
    return False


def _fingerprint(contents):
    """Names and bytes, not absolute paths or timestamps, identify this review's contract."""
    digest = hashlib.sha256(b"PatchLens offline review 1.0\0")
    for name in sorted(contents):
        encoded = name.encode("utf-8")
        data = contents[name]
        digest.update(len(encoded).to_bytes(8, "big"))
        digest.update(encoded)
        digest.update(len(data).to_bytes(8, "big"))
        digest.update(data)
    return "sha256:" + digest.hexdigest()


class ReviewValidator(Validator):
    """Reuse the export contract while retaining the exact validated JSON and displayed bytes.

    The inherited validator owns a pinned root directory for the entire operation.
    This reader deliberately rejects even internal symbolic links for embedded files.
    No original project image paths, unknown attachments or undeclared images are read.
    """

    def __init__(self, folder):
        super().__init__(folder, check_instructions=True, issue_text_limit=2048)
        self.documents = {}
        self.contents = {}
        self.panels = []
        self.overview = None
        self.instructions = ""
        self.review_warnings = []
        self.image_bytes = 0
        self.decoded_bytes = 0
        self.images = {}
        self.images_with_exif = set()
        self.review_error = None

    def read_regular(self, name, maximum):
        if (not name or "\\" in name or name.startswith("/")
                or any(part in ("", ".", "..") for part in name.split("/"))):
            raise ReviewError("unsafe_path", "埋め込みファイルのパスが不正です。")
        parent_fd = os.dup(self.root_fd)
        fd = None
        try:
            components = name.split("/")
            for component in components[:-1]:
                next_fd = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                                  dir_fd=parent_fd)
                os.close(parent_fd)
                parent_fd = next_fd
            fd = os.open(components[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                         dir_fd=parent_fd)
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                raise ReviewError("invalid_file_type", f"通常ファイルが必要です: {name}")
            if info.st_size > maximum:
                raise ReviewError("resource_limit", f"ファイルのサイズ上限を超えています: {name}")
            with os.fdopen(fd, "rb") as stream:
                fd = None
                chunks, total = [], 0
                while True:
                    chunk = stream.read(min(READ_CHUNK, maximum - total + 1))
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > maximum:
                        raise ReviewError("resource_limit", f"読込中にサイズ上限を超えました: {name}")
                    chunks.append(chunk)
                final = os.fstat(stream.fileno())
            if (info.st_size, info.st_mtime_ns, info.st_ctime_ns) != (
                    final.st_size, final.st_mtime_ns, final.st_ctime_ns):
                raise ReviewError("input_changed", f"読込中にファイルが変更されました: {name}")
            data = b"".join(chunks)
            self.contents[name] = data
            return data
        except FileNotFoundError:
            raise
        except OSError as error:
            raise ReviewError("unsafe_or_unreadable_file",
                              f"リンク・特殊ファイル、または読取不能なファイルです: {name} ({error.strerror})") from None
        finally:
            if fd is not None:
                os.close(fd)
            os.close(parent_fd)

    def load_json(self, name):
        # Validate the same immutable bytes that are bound to the saved review.
        try:
            data = self.read_regular(name, MAX_JSON_BYTES)
            value = json.loads(data.decode("utf-8"), object_pairs_hook=unique_object,
                               parse_constant=reject_constant)
            # Same depth-first order as the export validator, so the first error is unchanged.
            # Isolated surrogates can only come from \uD800-\uDFFF escapes (see validate_export).
            check_strings = SURROGATE_ESCAPE.search(data) is not None
            pending = [(iter((value,)), 1)]
            while pending:
                values, depth = pending[-1]
                for item in values:
                    if depth > MAX_JSON_DEPTH:
                        raise ReviewError("resource_limit", "JSONの階層上限を超えています。")
                    kind = type(item)
                    if kind is dict:
                        if check_strings:
                            for key in item:
                                key.encode("utf-8")
                        pending.append((iter(item.values()), depth + 1))
                        break  # Descend now; this iterator resumes after the child is finished.
                    elif kind is list:
                        pending.append((iter(item), depth + 1))
                        break
                    elif kind is str:
                        if check_strings:
                            item.encode("utf-8")
                    elif kind is float and not math.isfinite(item):
                        raise ValueError("Non-finite JSON number")
                    elif (kind is int or (kind is float and item.is_integer())) and abs(item) > MAX_SAFE_INTEGER:
                        raise ReviewError("unsafe_number", "ブラウザで正確に扱えない巨大な整数が含まれています。元のJSONを確認してください。")
                else:
                    pending.pop()
            result = self.obj(value, name)
            self.documents[name] = result
            return result
        except ReviewError as error:
            self.issue(error.code, name, error.message)
        except (OSError, ValueError, UnicodeError, RecursionError) as error:
            self.issue("invalid_json", name, f"有効なUTF-8 JSONを読み込めません ({type(error).__name__})。")
        return None

    def warning(self, code, path, message):
        self.review_warnings.append(dict(code=code, path=path, message=message, severity="warning"))

    def read_image(self, name):
        if name in self.images:
            return self.images[name]
        remaining = MAX_IMAGE_TOTAL_BYTES - self.image_bytes
        if remaining <= 0:
            raise ReviewError("resource_limit", "埋め込むPNGの合計サイズ上限を超えています。")
        raw = self.read_regular(name, min(MAX_IMAGE_BYTES, remaining))
        if self.decoded_bytes >= MAX_TOTAL_DECODED_BYTES:
            raise ReviewError("resource_limit", "PNG展開量の合計上限を超えています。")
        try:
            metadata = inspect_png(io.BytesIO(raw), max_bytes=min(MAX_IMAGE_BYTES, remaining),
                                   max_decoded_bytes=min(MAX_IMAGE_DECODED_BYTES,
                                                         MAX_TOTAL_DECODED_BYTES - self.decoded_bytes))
        except PNGValidationError as error:
            raise ReviewError(error.code, f"表示用PNGを検査できません: {name}: {error.message}") from None
        # A 1-bit PNG has small scanlines but still expands to a full browser raster.
        # Account for at least RGBA8 as well as the actual PNG sample layout.
        decoded_charge = max(metadata["decodedBytes"], metadata["width"] * metadata["height"] * 4)
        if decoded_charge > min(MAX_IMAGE_DECODED_BYTES, MAX_TOTAL_DECODED_BYTES - self.decoded_bytes):
            raise ReviewError("resource_limit", f"表示用PNGの画素展開量が上限を超えています: {name}")
        self.image_bytes += len(raw)
        self.decoded_bytes += decoded_charge
        if _has_exif_chunk(raw):
            self.images_with_exif.add(name)
        result = dict(src="data:image/png;base64," + base64.b64encode(raw).decode("ascii"),
                      width=metadata["width"], height=metadata["height"], label=name)
        self.images[name] = result
        return result

    def payload(self, data, manifest):
        super().payload(data, manifest)
        if any(issue["severity"] == "error" for issue in self.issues):
            return
        try:
            count = sum(len(data.get(key, [])) for key in ("annotations", "correspondences", "directives"))
            if count > MAX_REVIEW_ITEMS:
                raise ReviewError("resource_limit", f"レビュー項目は最大{MAX_REVIEW_ITEMS}件です。")
            if len(data.get("variants", [])) > MAX_PANELS:
                raise ReviewError("resource_limit", f"画像パネルは最大{MAX_PANELS}枚です。")
            self.instructions = self.read_regular("instructions.md", MAX_TEXT_BYTES).decode("utf-8")
            self.overview = self.read_image("annotated.png")
            declared = {entry["name"] for entry in manifest["files"]}
            self.capture_panels(data, source_declared="source-images/" in declared,
                                source_images=manifest.get("sourceImages"))
        except (ReviewError, FileNotFoundError, UnicodeError) as error:
            if not isinstance(error, ReviewError):
                error = ReviewError("unreadable_input", "必須ファイルをUTF-8/PNGとして読み込めません。")
            self.review_error = error
            self.issue(error.code, ".", error.message)

    def capture_panels(self, data, *, source_declared, source_images=None):
        mode = data["mode"]
        # Presence is authoritative, including [] or a partial export. Only old
        # bundles without this field may use the deliberately narrow filename fallback.
        mapping = (None if source_images is None else {
            image["imageRef"]["kind"] + ":" + image["imageRef"]["value"]: image
            for image in source_images
        })
        ambiguous = False
        if mode == "variants":
            variants = data.get("variants", [])
            keys = [variant["key"] for variant in variants]
            ambiguous = mapping is None and (not variants or any(SAFE_VARIANT_KEY.fullmatch(key) is None for key in keys)
                                            or len({key.casefold() for key in keys}) != len(keys))
            if not variants:
                self.warning("missing_panel_metadata", "annotations.json.variants",
                             "旧形式で版の画像情報がないため、全体図と元の座標を表示します。")
            descriptors = [("variant:" + variant["key"], variant["label"] or variant["key"],
                            f"source-images/variant-{variant['key']}.png",
                            variant["imageWidth"], variant["imageHeight"])
                           for variant in variants]
        elif mode == "beforeAfter":
            # The manifest describes one reference size, not the size of both images.
            descriptors = [("role:before", "Before", "source-images/before.png", 0, 0),
                           ("role:after", "After", "source-images/after.png", 0, 0)]
        else:
            descriptors = [("role:source", "元画像", "source-images/source.png",
                            data["imageWidth"], data["imageHeight"])]

        for panel_id, label, filename, width, height in descriptors:
            mapped_image = mapping.get(panel_id) if mapping is not None else None
            if mapped_image is not None:
                filename, width, height = (mapped_image["file"], mapped_image["width"], mapped_image["height"])
            panel = dict(id=panel_id, label=label, width=width, height=height,
                         filename=None, src=None, unavailableReason=None)
            reason, code = None, None
            if not source_declared:
                code, reason = "source_images_not_included", "元画像は同梱されていません。全体図と座標を確認してください。"
            elif mapping is not None and mapped_image is None:
                code, reason = "source_image_not_mapped", "この画像の対応情報は書き出しに含まれていません。全体図と座標を確認してください。"
            elif ambiguous:
                code, reason = "ambiguous_source_mapping", "版キーの変換や同名衝突で画像の対応を確定できません。全体図と座標を確認してください。"
            else:
                try:
                    image = self.read_image(filename)
                except FileNotFoundError:
                    code, reason = "source_image_missing", "対応する元画像がありません。全体図と座標を確認してください。"
                else:
                    if filename in self.images_with_exif:
                        code, reason = "source_orientation_unverified", "元画像にEXIFメタデータがあり、表示時の向きと元座標の対応を確定できません。全体図と元の座標を確認してください。"
                    elif (mapping is not None or mode != "beforeAfter") and (width <= 0 or height <= 0
                            or (width, height) != (image["width"], image["height"])):
                        code, reason = "source_dimension_mismatch", "元画像と注釈の寸法を一致させられません。座標の重ね描画を無効にしました。"
                    else:
                        panel.update(src=image["src"], width=image["width"], height=image["height"], filename=filename)
            if reason:
                panel["unavailableReason"] = reason
                self.warning(code, panel_id, reason)
            self.panels.append(panel)


def _fields(record, labels):
    return [dict(label=label, value=_display(record[key])) for key, label in labels if key in record]


def _target(panel_id, label, rect):
    return dict(panelId=panel_id, label=label, rect=rect)


def _items(payload):
    mode = payload["mode"]
    items = []
    for annotation in payload["annotations"]:
        targets = []
        if mode == "single":
            for key, label in (("rect", "対象"), ("destinationRect", "移動先")):
                if key in annotation:
                    targets.append(_target("role:source", label, annotation[key]))
        elif mode == "beforeAfter":
            for key, role in (("beforeRect", "before"), ("afterRect", "after")):
                if key in annotation:
                    targets.append(_target("role:" + role, role, annotation[key]))
        else:
            targets = [_target("variant:" + region["variantKey"], region["variantKey"], region["rect"])
                       for region in annotation.get("variantRects", [])]
        panel_ids = {target["panelId"] for target in targets}
        if mode == "variants":
            panel_ids.update("variant:" + instruction["variantKey"]
                             for instruction in annotation.get("variantInstructions", []))
        fields = _fields(annotation, (
            ("before", "変更前"), ("after", "変更後"), ("visibleText", "画面上の文字"),
            ("codeHints", "コード上の手がかり"), ("reason", "保護理由"),
            ("numericDelta", "数値指定"), ("behaviorSpec", "動作指定"),
            ("destinationAnchor", "移動先の基準"), ("moveDelta", "移動量"),
            ("variantInstructions", "版ごとの指示（共通指示より優先）"),
            ("rect", "元の対象座標"), ("beforeRect", "Before座標"), ("afterRect", "After座標"),
            ("destinationRect", "移動先座標"), ("variantRects", "版ごとの座標")))
        items.append(dict(key="annotation:" + annotation["id"], kind="annotation", id=annotation["id"],
                          type=annotation["type"], priority=annotation["priority"],
                          instruction=annotation["instruction"],
                          protected=annotation.get("doNotChange", False),
                          panelIds=sorted(panel_ids), targets=targets, fields=fields, data=annotation))
    for correspondence in payload.get("correspondences", []):
        targets = []
        for endpoint, label in (("reference", "基準"), ("target", "対象")):
            source = correspondence[endpoint]
            ref = source["imageRef"]
            targets.append(_target(ref["kind"] + ":" + ref["value"], label, source["rect"]))
        items.append(dict(key="correspondence:" + correspondence["id"], kind="correspondence",
                          id=correspondence["id"], type=correspondence["parity"],
                          priority=correspondence["priority"], instruction=correspondence["instruction"],
                          protected=False, panelIds=sorted({target["panelId"] for target in targets}),
                          targets=targets, fields=_fields(correspondence, (("reference", "基準"), ("target", "対象"))),
                          data=correspondence))
    for directive in payload.get("directives", []):
        # The legacy contract has no image reference for regionRect in multi-image modes.
        targets = ([_target("role:source", "方針の適用領域", directive["regionRect"])]
                   if mode == "single" and "regionRect" in directive else [])
        items.append(dict(key="directive:" + directive["id"], kind="directive", id=directive["id"],
                          type=directive["type"], priority=directive["priority"],
                          instruction=_display(directive.get("note", directive["type"])), protected=False,
                          panelIds=[], targets=targets, fields=_fields(directive, (
                              ("appliesTo", "適用範囲"), ("regionRect", "適用領域の座標"),
                              ("referenceStyle", "参照スタイル"), ("tokenIntents", "デザイントークンの意図"),
                              ("excludes", "対象外の注釈"), ("doNot", "禁止事項"),
                              ("acceptanceCriteria", "受入条件"))), data=directive))
    return items


def build_review_data(folder):
    validator = ReviewValidator(folder)
    try:
        report = validator.run()
    except (InvalidExport, OSError, ValueError, RecursionError) as error:
        raise ReviewError("invalid_export", f"書き出し束を検査できません ({type(error).__name__})。") from None
    if not report["valid"]:
        if validator.review_error:
            raise validator.review_error
        issues = [issue for issue in report["issues"] if issue["severity"] == "error"]
        details = "; ".join(f"{issue['code']}: {issue['path']}: {issue['message']}" for issue in issues[:5])
        raise ReviewError("invalid_export", "書き出し束の検査に失敗しました。" + details)
    payload = validator.documents["annotations.json"]
    manifest = validator.documents["manifest.json"]
    items = _items(payload)
    if any(len(item["key"].encode("utf-8")) > MAX_ITEM_KEY_BYTES for item in items):
        raise ReviewError("resource_limit", f"項目の種類とIDは合計{MAX_ITEM_KEY_BYTES} UTF-8バイト以内で指定してください。")
    result = dict(version=REVIEW_VERSION, bundleFingerprint=_fingerprint(validator.contents),
                  screenName=payload.get("screenName", ""), goal=payload.get("goal", ""),
                  codeHints=payload.get("codeHints", []), mode=payload["mode"],
                  instructions=validator.instructions, overview=validator.overview,
                  panels=validator.panels, items=items,
                  relations=payload.get("relations", []), excludedAnnotations=payload.get("excludedAnnotations", []),
                  warnings=report["issues"] + validator.review_warnings, sourceOfTruth=manifest["sourceOfTruth"])
    # Large source PNGs have separate limits. Bound the model before duplicating it into HTML.
    without_images = {key: value for key, value in result.items() if key not in ("overview", "panels")}
    if len(_json_text(without_images).encode("utf-8")) > MAX_MODEL_BYTES:
        raise ReviewError("resource_limit", "レビュー用テキストデータの合計上限を超えています。")
    return result


def _script_json(value):
    # A JSON script is still parsed by the HTML tokenizer before JSON.parse sees it.
    return json.dumps(value, ensure_ascii=True, separators=(",", ":"), allow_nan=False).replace("<", "\\u003c").replace(
        ">", "\\u003e").replace("&", "\\u0026")


def render_html(model):
    try:
        template = (ASSET_DIRECTORY / "review.html").read_text(encoding="utf-8")
        css = (ASSET_DIRECTORY / "review.css").read_text(encoding="utf-8")
        core = (ASSET_DIRECTORY / "review_core.js").read_text(encoding="utf-8")
        app = (ASSET_DIRECTORY / "review_ui.js").read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        raise ReviewError("missing_runtime", "scripts/review_assetsの画面ファイルを読み込めません。") from None

    def digest(text):
        return "'sha256-" + base64.b64encode(hashlib.sha256(text.encode("utf-8")).digest()).decode("ascii") + "'"

    # Hashes permit only these two exact programs. Data, fonts and images cannot execute code.
    csp = ("default-src 'none'; script-src " + digest(core) + " " + digest(app)
           + "; style-src " + digest(css)
           + "; img-src data:; connect-src 'none'; font-src 'none'; object-src 'none';"
             " base-uri 'none'; form-action 'none'; media-src 'none'")
    substitutions = {"TITLE": html.escape((model["screenName"] or "PatchLens") + " — レビュー"),
                     "STYLE": css, "DATA": _script_json(model), "CORE": core, "APP": app,
                     "CSP": html.escape(csp, quote=True)}
    for key in substitutions:
        if template.count("@@" + key + "@@") != 1:
            raise ReviewError("invalid_runtime", f"画面テンプレートの構成が不正です: {key}")
    # One pass: user text containing a marker must never trigger a second replacement.
    return re.sub(r"@@(TITLE|STYLE|DATA|CORE|APP|CSP)@@", lambda match: substitutions[match[1]], template)


def _output_path(folder, output):
    try:
        root = Path(folder).resolve(strict=True)
        requested = Path(output)
        parent = requested.parent.resolve(strict=True)
        destination = parent / requested.name
    except (OSError, ValueError, RuntimeError):
        raise ReviewError("invalid_output", "入力または出力先の親フォルダを確認してください。") from None
    if requested.suffix.lower() != ".html":
        raise ReviewError("invalid_output", "出力先には.htmlファイルを指定してください。")
    try:
        destination.relative_to(root)
    except ValueError:
        pass
    else:
        raise ReviewError("output_inside_bundle", "出力先は元の書き出しフォルダの外へ指定してください。")
    if os.path.lexists(destination):
        raise ReviewError("output_exists", "出力先は既に存在します。別のファイル名を指定してください。")
    return destination


def write_review(folder, output):
    destination = _output_path(folder, output)
    directory_fd = None
    temporary = ".patchlens-review-" + secrets.token_hex(16) + ".tmp"
    temporary_created = False
    try:
        # Pin the chosen parent before reading/rendering. Walking every resolved
        # component prevents an ancestor-link swap from redirecting writes into
        # the input bundle between the initial path check and the final publish.
        directory_fd = os.open(destination.anchor, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        for component in destination.parent.parts[1:]:
            next_fd = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                              dir_fd=directory_fd)
            os.close(directory_fd)
            directory_fd = next_fd
        model = build_review_data(folder)
        rendered = render_html(model).encode("utf-8")
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                     0o600, dir_fd=directory_fd)
        temporary_created = True
        with os.fdopen(fd, "wb") as stream:
            stream.write(rendered)
            stream.flush()
            os.fsync(stream.fileno())
        # link() creates the final name atomically and never replaces an existing file or link.
        os.link(temporary, destination.name, src_dir_fd=directory_fd,
                dst_dir_fd=directory_fd, follow_symlinks=False)
    except FileExistsError:
        raise ReviewError("output_exists", "出力先は既に存在します。上書きしませんでした。") from None
    except OSError as error:
        raise ReviewError("output_failed", f"レビュー画面を書き込めません ({error.strerror})。") from None
    finally:
        if directory_fd is not None:
            try:
                if temporary_created:
                    os.unlink(temporary, dir_fd=directory_fd)
            finally:
                os.close(directory_fd)
    return model


def main(argv=None):
    parser = SafeArgumentParser(description="PatchLens exportからオフラインのレビューHTMLを生成します。",
        epilog="macOS/Linux、Python 3.9以降。生成したHTMLはブラウザで直接開けます。"
               "元のファイルや既存の出力は変更しません。終了コード: 0=成功、1=入力/出力エラー、2=引数誤り、130=中断。")
    parser.add_argument("export_folder", metavar="export-folder", help="manifest.jsonのある書き出しフォルダ")
    parser.add_argument("--output", required=True, metavar="review.html", help="束の外に新規作成するHTMLファイル")
    parser.add_argument("--json", action="store_true", help="結果だけをJSONで標準出力へ出す")
    args = parser.parse_args(argv)
    try:
        model = write_review(args.export_folder, args.output)
        report = dict(reviewVersion=REVIEW_VERSION, bundleFingerprint=model["bundleFingerprint"],
                      counts=dict(items=len(model["items"]), panels=len(model["panels"]),
                                  embeddedPanels=sum(panel["src"] is not None for panel in model["panels"])),
                      warnings=model["warnings"])
        if args.json:
            print(json.dumps(report, ensure_ascii=True, indent=2))
        else:
            print("レビューHTMLを作成しました: " + escape_terminal_controls(args.output))
            print(f"{report['counts']['items']}項目 / {report['counts']['embeddedPanels']}枚の元画像。ブラウザで開いて確認できます。")
            for warning in model["warnings"]:
                print("警告: " + escape_terminal_controls(warning["message"]))
        return 0
    except ReviewError as error:
        if args.json:
            print(json.dumps(dict(error=dict(code=error.code, message=error.message)), ensure_ascii=True, indent=2))
        else:
            print(escape_terminal_controls(f"{error.code}: {error.message}"), file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("レビュー画面の生成を中断しました。", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
