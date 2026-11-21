#!/usr/bin/env python3
"""PatchLens の export 束を変更せず、消費契約とファイル間の参照を検査する。"""

import argparse
import json
import math
import os
from pathlib import Path, PurePosixPath, PureWindowsPath
import re
import stat
import sys


REPORT_VERSION = "1.0"
BATCH_REPORT_VERSION = "1.0"
MAX_JSON_BYTES = 16 * 1024 * 1024
JSON_READ_BYTES = 64 * 1024
MAX_JSON_DEPTH = 64
MAX_DIRECTORY_ENTRIES = 10000
MAX_ISSUES = 100
MAX_EXPORT_FOLDERS = 32
MAX_BATCH_DIAGNOSTIC_CHARS = 2048
MAX_IMAGE_FILES = 128
MAX_IMAGE_TOTAL_BYTES = 512 * 1024 * 1024
MAX_IMAGE_TOTAL_DECODED_BYTES = 2 * 1024 * 1024 * 1024
CORE_FILES = ("manifest.json", "instructions.md", "annotated.png", "annotations.json")
MODES = ("single", "beforeAfter", "variants")
RECT_FIELDS = ("rect", "beforeRect", "afterRect")
SURROGATE_ESCAPE = re.compile(rb"\\u[dD][89a-fA-F]")
SOURCE_IMAGE_PATH = re.compile(r"source-images/[^/\\\x00-\x1f\x7f]+\.png\Z")
COORD_MIN, COORD_MAX = -(2 ** 63), 2 ** 63 - 1024
LIMITATIONS = [
    "Checks file presence, JSON structure and cross-file references; not full JSON Schema validation.",
    "PNG format and decoding are not checked: existence/nonempty does not guarantee it can be displayed.",
    "Does not verify Markdown intent, rendered pixels, completed redaction, or authenticity.",
    "Legacy variants without panel metadata cannot have panel existence verified; this produces a warning.",
    "Validate a local folder that is not being modified during the check; no files are repaired or written.",
]


class InvalidExport(Exception):
    def __init__(self, code, path, message):
        self.code, self.path, self.message = code, path, message


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate JSON key")
        result[key] = value
    return result


def reject_constant(value):
    raise ValueError("Non-finite JSON number")


class Validator:
    def __init__(self, folder, *, check_images=False, check_instructions=False,
                 check_inventory=False, issue_text_limit=None):
        self.folder = Path(folder)
        self.root = None
        self.root_fd = None
        self.issues = []
        self.mode = None
        self.counts = {}
        self.visited_directories = set()
        self.directory_entries = 0
        self.check_images = check_images
        self.check_instructions = check_instructions
        self.instruction_checks = None
        self.check_inventory = check_inventory
        self.inventory_checks = None
        self.issue_text_limit = issue_text_limit
        self.visited_images = set()
        self.checked_image_metadata = {}
        self.image_checks = dict(checkedFiles=0, failedFiles=0, skippedFiles=0,
                                 aliasesSkipped=0, bytesRead=0, decodedBytesCharged=0, files=[])

    def issue(self, code, path, message, severity="error"):
        if len(self.issues) < MAX_ISSUES:
            if self.issue_text_limit is not None:
                marker = " ... [truncated]"
                limit = self.issue_text_limit
                path = path if len(path) <= limit else path[:limit - len(marker)] + marker
                message = message if len(message) <= limit else message[:limit - len(marker)] + marker
            self.issues.append(dict(code=code, path=path, message=message, severity=severity))
        elif len(self.issues) == MAX_ISSUES:
            self.issues.append(dict(code="issue_limit", path=".", severity="error",
                                    message="Further issues omitted; fix reported issues and run again."))

    def require(self, condition, code, path, message):
        if not condition:
            self.issue(code, path, message)
        return condition

    def obj(self, value, path):
        return value if self.require(type(value) is dict, "invalid_type", path, "Expected an object.") else {}

    def array(self, value, path):
        return value if self.require(type(value) is list, "invalid_type", path, "Expected an array.") else []

    def string(self, value, path, empty=False):
        valid = type(value) is str and (empty or bool(value.strip()))
        return value if self.require(valid, "invalid_type", path, "Expected a string" + ("." if empty else " that is not blank.")) else None

    def number(self, value, path, minimum=None, maximum=None, integer=False):
        valid = type(value) in (int, float)
        if valid and type(value) is float:
            valid = math.isfinite(value) and (not integer or value.is_integer())
        if valid:
            valid = (minimum is None or value >= minimum) and (maximum is None or value <= maximum)
        return value if self.require(valid, "invalid_number", path, "Expected a finite number in the supported range (not a boolean).") else None

    def index(self, value, path, key="id"):
        result = {}
        for i, item in enumerate(self.array(value, path)):
            location = f"{path}[{i}]"
            item = self.obj(item, location)
            identifier = self.string(item.get(key), f"{location}.{key}")
            if identifier is not None:
                if identifier in result:
                    self.issue("duplicate_id", f"{location}.{key}", f"Duplicate {key}: {identifier!r}.")
                else:
                    result[identifier] = (item, location)
        return result

    def rect(self, value, path):
        # Fast path for the common case: four in-range plain integers (bool is excluded by
        # `type(...) is int`). It accepts exactly what the general path below accepts for such
        # values, without building per-field paths. Anything else takes the general path.
        if type(value) is dict:
            x, y, width, height = value.get("x"), value.get("y"), value.get("width"), value.get("height")
            if (type(x) is int and type(y) is int and type(width) is int and type(height) is int
                    and COORD_MIN <= x <= COORD_MAX and COORD_MIN <= y <= COORD_MAX
                    and 0 <= width <= COORD_MAX and 0 <= height <= COORD_MAX):
                self.require(x + width <= COORD_MAX and y + height <= COORD_MAX,
                             "invalid_rect", path, "Rectangle edges exceed the supported coordinate range.")
                return (x, y, width, height)
        value = self.obj(value, path)
        numbers = [self.number(value.get(k), f"{path}.{k}",
                               0 if k in ("width", "height") else COORD_MIN, COORD_MAX)
                   for k in ("x", "y", "width", "height")]
        if None in numbers:
            return None
        x, y, width, height = numbers
        self.require(x + width <= COORD_MAX and y + height <= COORD_MAX,
                     "invalid_rect", path, "Rectangle edges exceed the supported coordinate range.")
        # Negative origins, zero sizes and off-image geometry are valid existing exports.
        return tuple(numbers)

    def code_hints(self, owner, location):
        """codeHints（file / component / selector / route）の形だけを検査する。未知のkindは将来の追加として許容する。"""
        if "codeHints" not in owner:
            return
        path = location + ".codeHints"
        hints = self.array(owner["codeHints"], path)
        self.require(bool(hints) or type(owner["codeHints"]) is not list, "invalid_type",
                     path, "Expected at least one hint when codeHints is present.")
        for index, hint in enumerate(hints):
            hint = self.obj(hint, f"{path}[{index}]")
            for key in ("kind", "value"):
                self.string(hint.get(key), f"{path}[{index}].{key}")

    def annotation_details(self, annotation, location):
        for key in ("before", "after", "reason"):
            if key in annotation:
                self.string(annotation[key], location + "." + key, empty=True)
        if "visibleText" in annotation:
            lines = self.array(annotation["visibleText"], location + ".visibleText")
            self.require(bool(lines) or type(annotation["visibleText"]) is not list, "invalid_type",
                         location + ".visibleText", "Expected at least one line when visibleText is present.")
            for index, line in enumerate(lines):
                self.string(line, f"{location}.visibleText[{index}]")
        self.code_hints(annotation, location)
        for key, strings, numbers in (
            ("numericDelta", ("property", "unit"), ("beforeValue", "afterValue")),
            ("moveDelta", (), ("dx", "dy")),
            ("destinationAnchor", ("relativeTo", "placement"), ()),
            ("behaviorSpec", ("trigger", "action"), ())):
            if key in annotation:
                value = self.obj(annotation[key], location + "." + key)
                for field in strings:
                    self.string(value.get(field), f"{location}.{key}.{field}", empty=True)
                for field in numbers:
                    self.number(value.get(field), f"{location}.{key}.{field}")
                if key == "behaviorSpec" and "condition" in value:
                    self.string(value["condition"], location + ".behaviorSpec.condition", empty=True)

    def open_entry(self, name, directory=False):
        """Resolve internal links, then open relative to pinned directories without following new links."""
        if (type(name) is not str or not name or "\\" in name
                or PurePosixPath(name).is_absolute() or PureWindowsPath(name).drive
                or any(p in ("", ".", "..") for p in name.rstrip("/").split("/"))
                or any(ord(c) < 32 for c in name)):
            raise InvalidExport("unsafe_path", "manifest.json.files", "Paths must be relative package paths without '..', drive names or control characters.")
        try:
            resolved = (self.root / name).resolve()
            relative = resolved.relative_to(self.root)
        except ValueError:
            raise InvalidExport("unsafe_path", name, "Path or symbolic link leaves the export folder.") from None
        except (OSError, RuntimeError):
            raise InvalidExport("unsafe_path", name, "Cannot safely resolve this path or symbolic link.") from None
        if not relative.parts:
            raise InvalidExport("unsafe_path", name, "A file entry cannot refer to the export root.")
        parent_fd = os.dup(self.root_fd)
        try:
            for component in relative.parts[:-1]:
                next_fd = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
                os.close(parent_fd)
                parent_fd = next_fd
            before = os.stat(relative.name, dir_fd=parent_fd, follow_symlinks=False)
            if not (stat.S_ISDIR(before.st_mode) if directory else stat.S_ISREG(before.st_mode)):
                raise InvalidExport("invalid_file_type", name, "Expected a directory." if directory else "Expected a regular file.")
            flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            fd = os.open(relative.name, flags | (os.O_DIRECTORY if directory else 0), dir_fd=parent_fd)
        except OSError as error:
            raise InvalidExport("unreadable_file", name, f"Cannot open package entry ({error.strerror}).") from None
        finally:
            os.close(parent_fd)
        info = os.fstat(fd)
        if not (stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode)):
            os.close(fd)
            raise InvalidExport("invalid_file_type", name, "Expected a directory." if directory else "Expected a regular file.")
        return fd, info

    def check_image(self, name, fd, info):
        # Import only on the opt-in path: normal consistency checks do not decode PNG data.
        from png_validation import MAX_DECODED_BYTES, MAX_PNG_BYTES, PNGValidationError, inspect_png

        identity = (info.st_dev, info.st_ino)
        if identity in self.visited_images:
            self.image_checks["aliasesSkipped"] += 1
            return
        if len(self.visited_images) >= MAX_IMAGE_FILES:
            self.image_checks["skippedFiles"] += 1
            self.issue("resource_limit", name, "PNG file count limit exceeded; this image was not checked.")
            return
        self.visited_images.add(identity)
        byte_budget = min(MAX_PNG_BYTES, MAX_IMAGE_TOTAL_BYTES - self.image_checks["bytesRead"])
        decoded_budget = min(MAX_DECODED_BYTES,
                             MAX_IMAGE_TOTAL_DECODED_BYTES - self.image_checks["decodedBytesCharged"])
        if info.st_size > byte_budget or byte_budget <= 0 or decoded_budget <= 0:
            self.image_checks["skippedFiles"] += 1
            self.issue("resource_limit", name, "PNG size or bundle processing budget exceeded; this image was not checked.")
            return
        try:
            # check_entry owns fd. The stream must not close it a second time.
            with os.fdopen(fd, "rb", closefd=False) as stream:
                metadata = inspect_png(stream, max_bytes=byte_budget, max_decoded_bytes=decoded_budget)
        except PNGValidationError as error:
            self.image_checks["failedFiles"] += 1
            self.image_checks["bytesRead"] += error.bytes_read
            # On failure the decoder conservatively charges the expected raster size.
            # This is a budget counter, not a claim about measured decompression work.
            self.image_checks["decodedBytesCharged"] += error.decoded_bytes
            self.issue(error.code, name, error.message)
        else:
            self.image_checks["checkedFiles"] += 1
            self.image_checks["bytesRead"] += metadata["bytes"]
            self.image_checks["decodedBytesCharged"] += metadata["decodedBytes"]
            self.image_checks["files"].append(dict(path=name, **metadata))
            self.checked_image_metadata[identity] = metadata

    def check_entry(self, name, directory=False):
        image_entry = self.check_images and not directory and type(name) is str and name.lower().endswith(".png")
        try:
            fd, info = self.open_entry(name, directory)
            try:
                if directory:
                    identity = (info.st_dev, info.st_ino)
                    if identity in self.visited_directories:
                        return
                    self.visited_directories.add(identity)
                    children = []
                    with os.scandir(fd) as entries:
                        for entry in entries:
                            self.directory_entries += 1
                            if self.directory_entries > MAX_DIRECTORY_ENTRIES:
                                raise InvalidExport("resource_limit", name, "Directory entry limit exceeded.")
                            children.append(entry.name)
                    if not children:
                        raise InvalidExport("empty_file", name, "Declared directory is empty.")
                    for child in sorted(children):
                        child_name = name.rstrip("/") + "/" + child
                        # The exporter writes flat source-images; do not traverse unknown directory trees.
                        self.check_entry(child_name)
                elif not info.st_size:
                    raise InvalidExport("empty_file", name, "File is empty.")
                elif image_entry:
                    self.check_image(name, fd, info)
            finally:
                os.close(fd)
        except InvalidExport as error:
            if image_entry:
                self.image_checks["failedFiles"] += 1
            self.issue(error.code, error.path, error.message)
        except OSError as error:
            if image_entry:
                self.image_checks["failedFiles"] += 1
            self.issue("unreadable_file", name, f"Cannot inspect package entry ({error.strerror}).")

    def load_json(self, name):
        try:
            fd, info = self.open_entry(name)
            with os.fdopen(fd, "rb") as stream:
                if info.st_size > MAX_JSON_BYTES:
                    raise InvalidExport("resource_limit", name, "JSON exceeds the 16 MiB size limit.")
                data = bytearray()
                while True:
                    # Read to EOF, not to the initial stat size: a growing file must not
                    # turn a valid prefix into an apparently successful complete JSON.
                    chunk = stream.read(min(JSON_READ_BYTES, MAX_JSON_BYTES - len(data) + 1))
                    if not chunk:
                        break
                    if len(data) + len(chunk) > MAX_JSON_BYTES:
                        raise InvalidExport("resource_limit", name, "JSON exceeds the 16 MiB size limit.")
                    data.extend(chunk)
            result = json.loads(data.decode("utf-8"), object_pairs_hook=unique_object, parse_constant=reject_constant)
            # Strict UTF-8 decoding above already rejects encoded surrogates, so an isolated
            # surrogate can only come from a \uD800-\uDFFF escape. Without one, every key and
            # string is encodable and the per-string check cannot fail.
            check_strings = SURROGATE_ESCAPE.search(data) is not None
            # Iterator stack keeps validation overhead proportional to depth, not array length.
            # Values are visited in the same depth-first order, so the first reported error is unchanged.
            pending = [(iter((result,)), 1)]
            while pending:
                values, depth = pending[-1]
                for value in values:
                    if depth > MAX_JSON_DEPTH:
                        raise InvalidExport("resource_limit", name, "JSON nesting exceeds 64 levels.")
                    kind = type(value)
                    if kind is dict:
                        pending.append((iter(value.values()), depth + 1))
                        if check_strings:
                            for key in value:
                                key.encode("utf-8")
                        break  # Descend now; this iterator resumes after the child is finished.
                    elif kind is list:
                        pending.append((iter(value), depth + 1))
                        break
                    elif kind is str:
                        if check_strings:
                            value.encode("utf-8")  # Reject isolated surrogate escapes before reporting any values.
                    elif kind is float and not math.isfinite(value):
                        raise ValueError("Non-finite JSON number")
                else:
                    pending.pop()
            return self.obj(result, name)
        except InvalidExport as error:
            self.issue(error.code, error.path, error.message)
        except RecursionError:
            self.issue("resource_limit", name, "JSON nesting exceeds the parser limit.")
        except (OSError, ValueError, UnicodeError) as error:
            self.issue("invalid_json", name, f"Cannot read valid UTF-8 JSON ({type(error).__name__}).")
        return None

    def manifest(self, data):
        for field, expected in (("schemaVersion", "1.0.0"), ("generator", "PatchLens"), ("kind", "ui-change-request")):
            self.require(data.get(field) == expected, "manifest_contract", f"manifest.json.{field}", f"Expected {expected!r}.")
        mode = self.string(data.get("mode"), "manifest.json.mode")
        if self.require(mode in MODES, "unsupported_mode", "manifest.json.mode", "Unsupported project mode."):
            self.mode = mode
        coordinate = self.obj(data.get("coordinateSystem"), "manifest.json.coordinateSystem")
        for key, expected in (("origin", "top-left"), ("unit", "image-pixel")):
            self.require(coordinate.get(key) == expected, "coordinate_system", f"manifest.json.coordinateSystem.{key}", f"Expected {expected!r}.")
        image = self.obj(data.get("image"), "manifest.json.image")
        for key in ("width", "height"):
            self.number(image.get(key), f"manifest.json.image.{key}", 0, COORD_MAX, integer=True)
        scale = self.number(image.get("scale"), "manifest.json.image.scale", 0)
        self.require(scale is None or scale > 0, "invalid_number", "manifest.json.image.scale", "Scale must be positive.")
        files = self.index(data.get("files"), "manifest.json.files", "name")
        self.counts["listedFiles"] = len(files)
        for name, (item, path) in files.items():
            self.string(item.get("role"), path + ".role")
            self.check_entry(name, name.endswith("/"))
        for name in CORE_FILES:
            self.require(name in files, "missing_manifest_entry", "manifest.json.files", f"Required entry is missing: {name}.")
        self.check_entry("README.md")  # README is required but deliberately not listed by ManifestRenderer.
        order = self.array(data.get("readOrder"), "manifest.json.readOrder")
        self.require(order[:4] == list(CORE_FILES), "read_order", "manifest.json.readOrder", "The first four entries must be manifest.json, instructions.md, annotated.png, annotations.json.")
        seen = set()
        for i, name in enumerate(order):
            name = self.string(name, f"manifest.json.readOrder[{i}]")
            if name is not None:
                self.require(name in files and not name.endswith("/"), "missing_reference", "manifest.json.readOrder", f"Read-order file is not listed: {name!r}.")
                self.require(name not in seen, "duplicate_reference", "manifest.json.readOrder", f"Repeated file: {name!r}.")
                seen.add(name)
        truth = self.obj(data.get("sourceOfTruth"), "manifest.json.sourceOfTruth")
        for key, expected in (("intent", "instructions.md"), ("geometry", "annotations.json"), ("visual", "annotated.png")):
            self.require(truth.get(key) == expected, "source_of_truth", f"manifest.json.sourceOfTruth.{key}", f"Expected {expected!r}.")
        if "note" in truth:
            self.string(truth["note"], "manifest.json.sourceOfTruth.note", empty=True)

    def check_source_image_file(self, name, width, height):
        """A mapped image must be a direct regular file, never a link or inferred alias.

        Generic legacy file declarations still support internal links. The explicit
        image contract is stricter: pin source-images itself and open its child
        without resolving links, including an ancestor swap after JSON validation.
        PNG bytes are only inspected by the existing opt-in image check.
        """
        directory_fd = fd = None
        try:
            directory_fd = os.open("source-images", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                                   dir_fd=self.root_fd)
            fd = os.open(name.split("/")[1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                         dir_fd=directory_fd)
            info = os.fstat(fd)
            if not self.require(stat.S_ISREG(info.st_mode), "invalid_source_image_file", name,
                                "A mapped source image must be a regular file, not a link or special file."):
                return
            self.require(info.st_size > 0, "empty_file", name, "Mapped source image is empty.")
            metadata = self.checked_image_metadata.get((info.st_dev, info.st_ino))
            if self.check_images and metadata is not None:
                self.require((width, height) == (metadata["width"], metadata["height"]),
                             "source_image_dimension_mismatch", name,
                             "Mapped source-image dimensions must match the inspected PNG.")
        except OSError:
            self.issue("invalid_source_image_file", name,
                       "Cannot open the mapped source image without following links; check its existence and type.")
        finally:
            if fd is not None:
                os.close(fd)
            if directory_fd is not None:
                os.close(directory_fd)

    def source_images(self, data, manifest, variants):
        """Validate the optional, authoritative image-reference-to-file mapping."""
        if "sourceImages" not in manifest:
            return  # Preserve the legacy contract and report for existing bundles.
        path = "manifest.json.sourceImages"
        images = self.array(manifest["sourceImages"], path)
        if not self.require(len(images) <= MAX_DIRECTORY_ENTRIES, "resource_limit", path,
                            "Source image mapping count limit exceeded."):
            return
        files = manifest.get("files")
        declared = type(files) is list and any(type(entry) is dict and entry.get("name") == "source-images/"
                                               for entry in files)
        if images:
            self.require(declared, "undeclared_source_images", path,
                         "Mapped source images require a source-images/ declaration in manifest.files.")
        seen_refs, seen_files = set(), set()
        for index, image in enumerate(images):
            location = f"{path}[{index}]"
            image = self.obj(image, location)
            fields_valid = self.require(not (image.keys() - {"imageRef", "file", "width", "height"}),
                                        "source_image_contract", location, "Unsupported source image fields.")
            reference = self.obj(image.get("imageRef"), location + ".imageRef")
            fields_valid = self.require(not (reference.keys() - {"kind", "value"}),
                                        "source_image_contract", location + ".imageRef",
                                        "Unsupported image reference fields.") and fields_valid
            kind = self.string(reference.get("kind"), location + ".imageRef.kind")
            value = self.string(reference.get("value"), location + ".imageRef.value")
            if self.mode == "variants":
                belongs = kind == "variant" and variants is not None and value in variants
            else:
                roles = ("source",) if self.mode == "single" else ("before", "after") if self.mode == "beforeAfter" else ()
                belongs = kind == "role" and value in roles
            reference_valid = self.require(belongs, "missing_image_reference", location + ".imageRef",
                                           "Source image reference must belong to this mode and its declared variants.")
            if kind is not None and value is not None:
                identity = (kind, value)
                reference_valid = self.require(identity not in seen_refs, "duplicate_source_image_reference",
                                               location + ".imageRef", "A source image reference must occur only once.") and reference_valid
                seen_refs.add(identity)

            filename = self.string(image.get("file"), location + ".file")
            safe_path = filename is not None and SOURCE_IMAGE_PATH.fullmatch(filename) is not None
            self.require(safe_path, "unsafe_source_image_path", location + ".file",
                         "Mapped files must be direct source-images/*.png paths without separators or control characters in the filename.")
            if filename is not None:
                identity = filename.casefold()
                safe_path = self.require(identity not in seen_files, "duplicate_source_image_file",
                                         location + ".file", "A source image filename must be unique ignoring case.") and safe_path
                seen_files.add(identity)

            width = self.number(image.get("width"), location + ".width", 1, COORD_MAX, integer=True)
            height = self.number(image.get("height"), location + ".height", 1, COORD_MAX, integer=True)
            expected = None
            if reference_valid and self.mode == "single":
                expected = (data.get("imageWidth"), data.get("imageHeight"))
            elif reference_valid and self.mode == "variants":
                variant = variants[value][0]
                expected = (variant.get("imageWidth"), variant.get("imageHeight"))
            if expected is not None and width is not None and height is not None:
                self.require((width, height) == expected, "source_image_dimension_mismatch", location,
                             "Source image dimensions must agree with its annotation image metadata.")
            if fields_valid and reference_valid and safe_path and declared and width is not None and height is not None:
                self.check_source_image_file(filename, width, height)

    def payload(self, data, manifest):
        path = "annotations.json"
        version = self.string(data.get("schemaVersion"), path + ".schemaVersion")
        valid_version = version is not None and len(version) <= 64 and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
        self.require(bool(valid_version) and tuple(map(int, version.split("."))) <= (1, 5, 0),
                     "unsupported_version", path + ".schemaVersion", "Supported numeric annotation schema versions are at most 1.5.0.")
        self.require(data.get("mode") == self.mode, "mode_mismatch", path + ".mode", "Mode must agree with manifest.json.")
        for key in ("screenName", "goal"):
            if key in data:
                self.string(data[key], path + "." + key, empty=True)
        self.code_hints(data, path)
        for key, source_key in (("imageWidth", "width"), ("imageHeight", "height")):
            number = self.number(data.get(key), path + "." + key, 0, COORD_MAX, integer=True)
            self.require(number == self.obj(manifest.get("image"), "manifest.json.image").get(source_key),
                         "dimension_mismatch", path + "." + key, "Image dimensions must agree with manifest.json.")
        indexes = {key: self.index(data.get(key, []), path + "." + key)
                   for key in ("excludedAnnotations", "relations", "directives", "correspondences")}
        indexes["annotations"] = self.index(data.get("annotations"), path + ".annotations")
        self.counts.update({key: len(value) for key, value in indexes.items()})
        active = indexes["annotations"]
        manifest_annotations = self.index(manifest.get("annotations"), "manifest.json.annotations")
        for identifier in (*active, *manifest_annotations):
            self.require(identifier in active and identifier in manifest_annotations, "annotation_id_mismatch",
                         path + ".annotations", f"ID {identifier!r} must occur in both annotation maps.")
        variants = None
        if "variants" in data:
            variants = self.index(data["variants"], path + ".variants", "key")
            for item, location in variants.values():
                self.string(item.get("label"), location + ".label", empty=True)
                for key in ("imageWidth", "imageHeight"):
                    self.number(item.get(key), location + "." + key, 0, COORD_MAX, integer=True)
        elif self.mode == "variants":
            self.issue("legacy_variant_metadata", path + ".variants", "Panel metadata is absent; panel existence and dimensions cannot be verified.", "warning")
        self.counts["variants"] = len(variants) if variants is not None else (None if self.mode == "variants" else 0)
        self.source_images(data, manifest, variants)
        for identifier, (annotation, location) in active.items():
            for key in ("type", "priority", "instruction"):
                self.string(annotation.get(key), location + "." + key, empty=(key == "instruction"))
            self.annotation_details(annotation, location)
            if "doNotChange" in annotation:
                self.require(type(annotation["doNotChange"]) is bool, "invalid_type", location + ".doNotChange", "Expected a boolean.")
            manifest_item, manifest_path = manifest_annotations.get(identifier, ({}, "manifest.json.annotations"))
            for key in RECT_FIELDS:
                rect = self.rect(annotation[key], location + "." + key) if key in annotation else None
                other = self.rect(manifest_item[key], manifest_path + "." + key) if key in manifest_item else None
                if identifier in manifest_annotations:
                    self.require((key in annotation) == (key in manifest_item) and rect == other,
                                 "geometry_mismatch", location + "." + key, "Geometry must agree with manifest.json.")
            if "destinationRect" in annotation:
                self.rect(annotation["destinationRect"], location + ".destinationRect")
            rects = self.index(annotation.get("variantRects", []), location + ".variantRects", "variantKey")
            for key, (item, rect_path) in rects.items():
                self.rect(item.get("rect"), rect_path + ".rect")
                self.require(self.mode == "variants", "unexpected_variant", rect_path, "Variant rectangles require variants mode.")
                if variants is not None:
                    self.require(key in variants, "missing_variant", rect_path + ".variantKey", f"Unknown variant {key!r}.")
            overrides = self.index(annotation.get("variantInstructions", []), location + ".variantInstructions", "variantKey")
            for key, (item, override_path) in overrides.items():
                self.string(item.get("instruction"), override_path + ".instruction")
                self.require(key in rects, "missing_variant_rect", override_path + ".variantKey", "Instruction override requires a rectangle on the same annotation.")
        for identifier, (item, location) in indexes["excludedAnnotations"].items():
            self.string(item.get("reason"), location + ".reason")
            self.require(identifier not in active, "conflicting_annotation_status", location + ".id", "An excluded ID cannot also be exported as a confirmed annotation.")
        for item, location in indexes["relations"].values():
            self.string(item.get("relation"), location + ".relation")
            for key in ("from", "to"):
                identifier = self.string(item.get(key), location + "." + key)
                self.require(identifier in active, "missing_annotation", location + "." + key, "Relation endpoints must reference confirmed annotations.")
        for item, location in indexes["directives"].values():
            for key in ("type", "appliesTo", "priority"):
                self.string(item.get(key), location + "." + key)
            if "regionRect" in item:
                self.rect(item["regionRect"], location + ".regionRect")
            for i, reference in enumerate(self.array(item.get("excludes", []), location + ".excludes")):
                identifier = self.string(reference, f"{location}.excludes[{i}]")
                if identifier is not None and identifier not in active and identifier not in indexes["excludedAnnotations"]:
                    self.issue("unresolved_directive_exclusion", f"{location}.excludes[{i}]", "May reference an unexported candidate or removed annotation; cannot verify from this export alone.", "warning")
        for item, location in indexes["correspondences"].values():
            for key in ("parity", "priority", "instruction"):
                self.string(item.get(key), location + "." + key, empty=(key == "instruction"))
            for endpoint in ("reference", "target"):
                endpoint_path = location + "." + endpoint
                end = self.obj(item.get(endpoint), endpoint_path)
                self.rect(end.get("rect"), endpoint_path + ".rect")
                ref = self.obj(end.get("imageRef"), endpoint_path + ".imageRef")
                kind = self.string(ref.get("kind"), endpoint_path + ".imageRef.kind")
                value = self.string(ref.get("value"), endpoint_path + ".imageRef.value")
                if self.mode == "variants":
                    valid = kind == "variant" and value is not None and (variants is None or value in variants)
                else:
                    valid = kind == "role" and value in (("source",) if self.mode == "single" else ("before", "after"))
                self.require(valid, "missing_image_reference", endpoint_path + ".imageRef", "Image reference does not belong to this mode or its declared variants.")

    def run(self):
        try:
            self.root = self.folder.resolve(strict=True)
            self.root_fd = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            manifest = self.load_json("manifest.json")
            annotations = self.load_json("annotations.json")
            if manifest is not None:
                self.manifest(manifest)
                if annotations is not None:
                    self.payload(annotations, manifest)
                    base_checks_passed = not any(i["severity"] == "error" for i in self.issues)
                    if self.check_instructions and base_checks_passed:
                        # Reuse the validated payload. Do not reopen files or run semantic
                        # rules on malformed/inconsistent data (including failed PNG checks).
                        from instruction_validation import inspect_instructions
                        self.instruction_checks = inspect_instructions(
                            annotations, mode=self.mode, emit=self.issue)
                    if self.check_inventory and base_checks_passed:
                        from inventory_validation import inspect_inventory

                        def emit_inventory_issue(code, path, message, severity):
                            recorded = len(self.issues) < MAX_ISSUES
                            self.issue(code, path, message, severity)
                            return recorded

                        self.inventory_checks = inspect_inventory(
                            self.root_fd, manifest["files"], emit=emit_inventory_issue)
        except (OSError, ValueError, RuntimeError) as error:
            self.issue("unreadable_folder", ".", f"Cannot inspect export folder ({type(error).__name__}).")
        finally:
            if self.root_fd is not None:
                os.close(self.root_fd)
        limitations = list(LIMITATIONS)
        if self.check_images:
            limitations[1] = ("Static PNG structure, CRC and compressed scanlines are checked with bounded resources; "
                              "pixel reconstruction, palette indices, colors and display are not checked.")
            limitations.extend([
                "APNG animation is unsupported and produces an error; ancillary chunk semantics are not verified.",
                "PNG dimensions need not match manifest.image, which describes the source image rather than the rendered sheet.",
                "decodedBytesCharged includes conservative failed-image budget charges, not only measured decoded bytes.",
            ])
        report = dict(reportVersion=REPORT_VERSION, valid=not any(i["severity"] == "error" for i in self.issues),
                      mode=self.mode, counts=self.counts, issues=self.issues, limitations=limitations)
        if self.check_images:
            report["imageChecks"] = self.image_checks
        if self.check_instructions:
            report["instructionChecks"] = self.instruction_checks if self.instruction_checks is not None else dict(
                checkVersion="1.0", completed=False, passed=False, checkedAnnotations=0,
                checkedCorrespondences=0, warningCount=0, errorCount=0,
                skipReason="Existing export checks failed; resolve the reported errors and run again.")
            limitations.extend([
                "Instruction checks cover structured text, regions and selected type-specific requirements; "
                "not Markdown meaning, visual layout, unexported drafts or implementation correctness.",
                "Move destination requirements are checked only in single mode; before/after and variant moves "
                "need mode-specific review. This is not the complete native Visual Preflight.",
            ])
        if self.check_inventory:
            report["inventoryChecks"] = self.inventory_checks if self.inventory_checks is not None else dict(
                checkVersion="1.0", completed=False, passed=False, checkedDirectories=0,
                checkedEntries=0, unlistedEntries=0, warningCount=0, errorCount=0,
                skipReason="Existing export checks failed; resolve the reported errors and run again.")
            limitations.extend([
                "Inventory checks compare the export root and parents of explicitly declared files; "
                "README.md is implicitly declared. Unlisted entries are warnings; use --strict to reject them.",
                "Declared directories include their contents as a group; individual contents are not matched to the manifest. "
                "Unlisted directories and symbolic links are not followed; required parent symbolic links make the check incomplete.",
                "Inventory counts cover successfully enumerated directories only. Resource or diagnostic limits make the check incomplete. "
                "This does not detect sensitive content, completed redaction, stale files inside declared directories, or authenticity.",
            ])
        return report


def validate_export(folder, *, check_images=False, check_instructions=False, check_inventory=False):
    return Validator(folder, check_images=check_images, check_instructions=check_instructions,
                     check_inventory=check_inventory).run()


def apply_policy(report, strict):
    passed = report["valid"] and (not strict or not any(i["severity"] == "warning" for i in report["issues"]))
    if strict:
        report["policy"] = dict(warningsAsErrors=True, passed=passed)
    return passed


def validate_batch(folders, *, check_images=False, check_instructions=False, check_inventory=False, strict=False):
    results = []
    for folder in folders:
        report = Validator(folder, check_images=check_images,
                           check_instructions=check_instructions,
                           check_inventory=check_inventory,
                           issue_text_limit=MAX_BATCH_DIAGNOSTIC_CHARS).run()
        apply_policy(report, strict)
        results.append(dict(folder=folder, report=report))
    valid = sum(item["report"]["valid"] for item in results)
    warnings = sum(any(i["severity"] == "warning" for i in item["report"]["issues"]) for item in results)
    passed = sum(item["report"].get("policy", {}).get("passed", item["report"]["valid"]) for item in results)
    report = dict(batchReportVersion=BATCH_REPORT_VERSION, valid=valid == len(results),
                  policyPassed=passed == len(results),
                  summary=dict(total=len(results), valid=valid, invalid=len(results) - valid,
                               withWarnings=warnings, policyPassed=passed, policyFailed=len(results) - passed),
                  results=results)
    if strict:
        report["policy"] = dict(warningsAsErrors=True, passed=report["policyPassed"])
    return report


def print_report(report):
    print("PASS: export consistency checks passed." if report["valid"] else "FAIL: export consistency checks failed.")
    print(f"Mode: {report['mode'] or 'unknown'}; counts: {json.dumps(report['counts'])}")
    if "policy" in report:
        result = "PASS" if report["policy"]["passed"] else "FAIL"
        print(f"Policy: {result} (strict: warnings are failures; consistency validity is unchanged).")
    if "imageChecks" in report:
        checks = report["imageChecks"]
        print(f"PNG checks: {checks['checkedFiles']} passed; {checks['failedFiles']} failed; "
              f"{checks['skippedFiles']} not checked; {checks['aliasesSkipped']} duplicate image references.")
    if "instructionChecks" in report:
        checks = report["instructionChecks"]
        if checks["completed"]:
            result = "PASS" if checks["passed"] else "ISSUES FOUND"
            print(f"Instruction checks: {result}; {checks['checkedAnnotations']} annotations; "
                  f"{checks['checkedCorrespondences']} correspondences; "
                  f"{checks['warningCount']} warnings; {checks['errorCount']} errors.")
        else:
            print("Instruction checks: NOT RUN (existing export checks failed; fix the errors and retry).")
    if "inventoryChecks" in report:
        checks = report["inventoryChecks"]
        if "skipReason" in checks:
            print("Inventory checks: NOT RUN (existing export checks failed; fix the errors and retry).")
        else:
            result = "PASS" if checks["passed"] else "ISSUES FOUND" if checks["completed"] else "INCOMPLETE"
            print(f"Inventory checks: {result}; {checks['checkedDirectories']} directories; "
                  f"{checks['checkedEntries']} entries; {checks['unlistedEntries']} unlisted; "
                  f"{checks['warningCount']} warnings; {checks['errorCount']} errors.")
    for item in report["issues"]:
        # ascii() also keeps hostile filesystem names from injecting terminal control sequences.
        print(f"[{item['severity']} {item['code']}] {ascii(item['path'])}: {ascii(item['message'])}")
    for limitation in report["limitations"]:
        print("Scope: " + limitation)


def escape_terminal_controls(value):
    """表示だけを安全化する。実際の引数やファイル名は変更しない。"""
    directional_and_line_controls = "\u061c\u200e\u200f\u2028\u2029\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069"
    return "".join(character.encode("unicode_escape").decode("ascii")
                   if (ord(character) < 32 or 127 <= ord(character) <= 159
                       or 0xD800 <= ord(character) <= 0xDFFF
                       or character in directional_and_line_controls)
                   else character for character in value)


class SafeArgumentParser(argparse.ArgumentParser):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.prog = escape_terminal_controls(self.prog)

    def error(self, message):
        super().error(escape_terminal_controls(message))


def main(argv=None):
    parser = SafeArgumentParser(description="PatchLens export 束の整合性を読み取り専用で検証します。",
        epilog="manifest 1.0.0 / annotation schema <= 1.5.0。旧版の省略された追加配列は空として扱います。"
               "JSON: 各16 MiB、最大64階層。宣言済みディレクトリ内は最大10,000項目。"
               "最大32束、入力順に逐次検査（重複も別結果）。batch診断は各field最大2,048文字。"
               "macOS/Linux、Python 3.9以降。終了コード: 0=全件policy合格、1=不整合/読込/policy失敗、2=引数誤り、130=中断。 "
               "既定検査（追加検査flagなし）の範囲: "
               + " ".join(LIMITATIONS))
    parser.add_argument("export_folder", metavar="export-folder", nargs="+", help="明示した1〜32個のexportフォルダ（.patchlensプロジェクトやZIPではありません）")
    parser.add_argument("--json", action="store_true", help="機械可読レポートだけを標準出力へ出す")
    parser.add_argument("--strict", action="store_true", help="警告でもexit 1にする（validとwarningの意味は変えずpolicyを追加）")
    parser.add_argument("--check-images", action="store_true", help="宣言された静止PNGの構造・CRC・圧縮行を資源上限付きで追加検査（APNG未対応、表示やマスク完了の保証なし）")
    parser.add_argument("--check-instructions", action="store_true", help="構造化指示の説明・対象領域・型別必須項目を追加検査（警告を不合格にするには --strict、文章の意味は対象外）")
    # inventory 追加前には instructions の一意な省略だったため、その意味を保つ。
    parser.add_argument("--check-in", action="store_true", dest="check_instructions", help=argparse.SUPPRESS)
    parser.add_argument("--check-inventory", action="store_true", help="共有フォルダのmanifest未記載entryを追加検査（READMEは許容、宣言directoryは内容を包括、警告の拒否には --strict）")
    args = parser.parse_args(argv)
    if len(args.export_folder) > MAX_EXPORT_FOLDERS:
        parser.error(f"at most {MAX_EXPORT_FOLDERS} export folders may be checked at once")
    try:
        batch = len(args.export_folder) > 1
        if batch:
            report = validate_batch(args.export_folder, check_images=args.check_images,
                                    check_instructions=args.check_instructions,
                                    check_inventory=args.check_inventory, strict=args.strict)
            passed = report["policyPassed"]
        else:
            report = validate_export(args.export_folder[0], check_images=args.check_images,
                                     check_instructions=args.check_instructions,
                                     check_inventory=args.check_inventory)
            passed = apply_policy(report, args.strict)
        # Wait for every result before emitting output. An interrupt never fabricates a completed batch.
        if args.json:
            print(json.dumps(report, ensure_ascii=True, indent=2))
        elif batch:
            print("PASS: all export folders passed policy." if passed else "FAIL: one or more export folders failed policy.")
            print("Summary: " + json.dumps(report["summary"]))
            for item in report["results"]:
                print("\nFolder: " + ascii(item["folder"]))
                print_report(item["report"])
        else:
            print_report(report)
        return 0 if passed else 1
    except KeyboardInterrupt:
        print("Validation interrupted; no completed report is available.", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
