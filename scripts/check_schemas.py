#!/usr/bin/env python3
"""JSON Schema 検証・JSON 書式検査（2 スペース / lowerCamelCase）・Swift/Schema/Python 三者同期を検査する。"""

import ast
import json
import math
from pathlib import Path
import re
import sys

CAMEL_CASE_KEY = re.compile(r"^[a-z][a-zA-Z0-9]*$")
EXEMPT_MAP_PATHS = (
    ("glossary", "actionVerb"),
    ("variantRects",),
    ("variantInstructions",),
)

SWIFT_ENUM_HEADER = re.compile(r"\benum\s+([A-Z]\w*)\s*:\s*([^{]+)\{")
SWIFT_SCHEMA_VERSION = re.compile(r'static\s+let\s+currentSchemaVersion\s*=\s*"([^"]+)"')
PYTHON_MAX_SCHEMA_TUPLE = re.compile(
    r'tuple\(map\(int,\s*version\.split\("\."\)\)\)\s*<=\s*\((\d+),\s*(\d+),\s*(\d+)\)'
)

SWIFT_TO_SCHEMA_ENUMS = [
    ("PatchLens/Models/Annotation.swift", "AnnotationType", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/type/enum"),
    ("PatchLens/Models/Annotation.swift", "AnnotationType", "docs/schemas/manifest.schema.json", "#/properties/glossary/properties/type/required"),
    ("PatchLens/Models/Annotation.swift", "AnnotationPriority", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/priority/enum"),
    ("PatchLens/Models/Annotation.swift", "AnnotationPriority", "docs/schemas/project.schema.json", "#/properties/correspondences/items/properties/priority/enum"),
    ("PatchLens/Models/Annotation.swift", "AnnotationPriority", "docs/schemas/project.schema.json", "#/properties/directives/items/properties/priority/enum"),
    ("PatchLens/Models/Annotation.swift", "AnnotationStatus", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/status/enum"),
    ("PatchLens/Models/Annotation.swift", "AnnotationStatus", "docs/schemas/project.schema.json", "#/properties/diffGroups/items/properties/status/enum"),
    ("PatchLens/Models/Annotation.swift", "AnnotationShape", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/shape/enum"),
    ("PatchLens/Models/Annotation.swift", "ConstraintReason", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/constraintReason/enum"),
    ("PatchLens/Models/CodeHint.swift", "Kind", "docs/schemas/annotation.schema.json", "#/$defs/codeHints/items/properties/kind/enum"),
    ("PatchLens/Models/ConformanceVerdict.swift", "Verdict", "docs/schemas/verify_result.schema.json", "#/properties/verdicts/items/properties/verdict/enum"),
    ("PatchLens/Models/ConformanceVerdict.swift", "Verdict", "docs/schemas/project.schema.json", "#/properties/verdicts/items/properties/verdict/enum"),
    ("PatchLens/Models/ConformanceVerdict.swift", "Verdict", "docs/schemas/agent_report_check.schema.json", "#/properties/items/items/properties/verdict/enum"),
    ("PatchLens/Models/ConformanceVerdict.swift", "VerdictSource", "docs/schemas/verify_result.schema.json", "#/properties/verdicts/items/properties/source/enum"),
    ("PatchLens/Models/ConformanceVerdict.swift", "VerdictSource", "docs/schemas/project.schema.json", "#/properties/verdicts/items/properties/source/enum"),
    ("PatchLens/Models/Correspondence.swift", "ParityKind", "docs/schemas/project.schema.json", "#/properties/correspondences/items/properties/parity/enum"),
    ("PatchLens/Models/Correspondence.swift", "Kind", "docs/schemas/project.schema.json", "#/properties/correspondences/items/properties/reference/properties/imageRef/properties/kind/enum"),
    ("PatchLens/Models/Correspondence.swift", "Kind", "docs/schemas/manifest.schema.json", "#/$defs/sourceImageReference/properties/kind/enum"),
    ("PatchLens/Models/DesignDirective.swift", "DirectiveType", "docs/schemas/project.schema.json", "#/properties/directives/items/properties/type/enum"),
    ("PatchLens/Models/DesignDirective.swift", "DesignStylePreset", "docs/schemas/project.schema.json", "#/properties/directives/items/properties/referenceStyle/properties/named/enum"),
    ("PatchLens/Models/DesignDirective.swift", "Scope", "docs/schemas/project.schema.json", "#/properties/directives/items/properties/appliesTo/properties/scope/enum"),
    ("PatchLens/Models/ExportConfig.swift", "Template", "docs/schemas/export_config.schema.json", "#/properties/template/enum"),
    ("PatchLens/Models/ExportConfig.swift", "OutputQuality", "docs/schemas/export_config.schema.json", "#/properties/quality/enum"),
    ("PatchLens/Models/Geometry.swift", "Placement", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/destinationAnchor/properties/placement/enum"),
    ("PatchLens/Models/Geometry.swift", "Trigger", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/behaviorSpec/properties/trigger/enum"),
    ("PatchLens/Models/ImageAsset.swift", "Role", "docs/schemas/project.schema.json", "#/properties/images/items/properties/role/enum"),
    ("PatchLens/Models/ImageAsset.swift", "Role", "docs/schemas/project.schema.json", "#/properties/verifyImageRef/properties/role/enum"),
    ("PatchLens/Models/ImageAsset.swift", "Role", "docs/schemas/manifest.schema.json", "#/$defs/sourceImageReference/allOf/0/then/properties/value/enum"),
    ("PatchLens/Models/ProjectDocument.swift", "ProjectMode", "docs/schemas/project.schema.json", "#/properties/mode/enum"),
    ("PatchLens/Models/ProjectDocument.swift", "ProjectMode", "docs/schemas/annotation.schema.json", "#/$defs/annotationFields/properties/mode/enum"),
    ("PatchLens/Models/ProjectDocument.swift", "ProjectMode", "docs/schemas/manifest.schema.json", "#/properties/mode/enum"),
    ("PatchLens/Models/Redaction.swift", "RedactionStyle", "docs/schemas/project.schema.json", "#/properties/redactions/items/properties/style/enum"),
    ("PatchLens/Models/Relation.swift", "RelationKind", "docs/schemas/project.schema.json", "#/properties/relations/items/properties/kind/enum"),
    ("PatchLens/Models/Relation.swift", "RelationAxis", "docs/schemas/project.schema.json", "#/properties/relations/items/properties/axis/enum"),
    ("PatchLens/Services/AgentReportCheck.swift", "Role", "docs/schemas/agent_report_check.schema.json", "#/properties/items/items/properties/role/enum"),
    ("PatchLens/Services/AgentReportCheck.swift", "Claim", "docs/schemas/agent_report_check.schema.json", "#/properties/items/items/properties/claim/enum"),
    ("PatchLens/Services/AgentReportCheck.swift", "Issue", "docs/schemas/agent_report_check.schema.json", "#/properties/items/items/properties/issues/items/enum"),
    ("PatchLens/Services/AgentReportCheck.swift", "Kind", "docs/schemas/agent_report_check.schema.json", "#/properties/strayReferences/items/properties/kind/enum"),
]


def _resolve_pointer(document, pointer):
    if pointer in ("", "#"):
        return document
    if not pointer.startswith("#/"):
        raise KeyError(f"Unsupported JSON Pointer: {pointer}")
    node = document
    for raw_part in pointer[2:].split("/"):
        part = raw_part.replace("~1", "/").replace("~0", "~")
        if isinstance(node, list):
            node = node[int(part)]
        else:
            node = node[part]
    return node


def _matches_type(value, expected_type):
    if expected_type == "object":
        return isinstance(value, dict)
    if expected_type == "array":
        return isinstance(value, list)
    if expected_type == "string":
        return isinstance(value, str)
    if expected_type == "boolean":
        return isinstance(value, bool)
    if expected_type == "null":
        return value is None
    if expected_type == "integer":
        if isinstance(value, bool):
            return False
        if isinstance(value, int):
            return True
        return isinstance(value, float) and math.isfinite(value) and value.is_integer()
    if expected_type == "number":
        if isinstance(value, bool):
            return False
        return isinstance(value, (int, float)) and math.isfinite(value)
    return False


def _is_number(value):
    return not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)


def _json_equal(left, right):
    if isinstance(left, bool) != isinstance(right, bool):
        return False
    if type(left) is dict and type(right) is dict:
        return left.keys() == right.keys() and all(_json_equal(left[k], right[k]) for k in left)
    if type(left) is list and type(right) is list:
        return len(left) == len(right) and all(_json_equal(a, b) for a, b in zip(left, right))
    return left == right


class SchemaValidator:
    """Draft 2020-12 JSON Schema サブセットの標準ライブラリ実装。"""

    def __init__(self, schema_dir):
        self.schema_dir = Path(schema_dir)
        self._cache = {}

    def load_schema(self, schema_path):
        resolved = Path(schema_path).resolve()
        if resolved not in self._cache:
            self._cache[resolved] = json.loads(resolved.read_text(encoding="utf-8"))
        return self._cache[resolved], resolved

    def _resolve_ref(self, ref, current_doc, current_path):
        if "#" in ref:
            file_part, fragment = ref.split("#", 1)
            pointer = "#" + fragment if fragment else "#"
        else:
            file_part, pointer = ref, "#"

        if file_part:
            target_path = (current_path.parent / file_part).resolve()
            target_doc, target_path = self.load_schema(target_path)
        else:
            target_doc, target_path = current_doc, current_path

        return _resolve_pointer(target_doc, pointer), target_doc, target_path

    def validate(self, instance, schema_path, label="$"):
        schema_doc, resolved_path = self.load_schema(schema_path)
        return self._validate(instance, schema_doc, schema_doc, resolved_path, label)

    def _validate(self, instance, schema, root_doc, schema_path, path):
        if isinstance(schema, bool):
            return [] if schema else [f"{path}: schema is false"]

        errors = []
        if "$ref" in schema:
            try:
                ref_schema, ref_doc, ref_path = self._resolve_ref(schema["$ref"], root_doc, schema_path)
            except (KeyError, IndexError, OSError, ValueError) as error:
                return [f"{path}: failed to resolve $ref {schema['$ref']!r}: {error}"]
            errors.extend(self._validate(instance, ref_schema, ref_doc, ref_path, path))

        if "type" in schema:
            expected = schema["type"]
            allowed = expected if isinstance(expected, list) else [expected]
            if not any(_matches_type(instance, kind) for kind in allowed):
                errors.append(f"{path}: expected type {expected!r}, got {type(instance).__name__}")
                return errors

        if "const" in schema and not _json_equal(instance, schema["const"]):
            errors.append(f"{path}: expected const {schema['const']!r}, got {instance!r}")

        if "enum" in schema and not any(_json_equal(instance, choice) for choice in schema["enum"]):
            errors.append(f"{path}: {instance!r} is not in enum {schema['enum']!r}")

        if isinstance(instance, str):
            if "minLength" in schema and len(instance) < schema["minLength"]:
                errors.append(f"{path}: string length {len(instance)} < minLength {schema['minLength']}")
            if "maxLength" in schema and len(instance) > schema["maxLength"]:
                errors.append(f"{path}: string length {len(instance)} > maxLength {schema['maxLength']}")
            if "pattern" in schema and re.search(schema["pattern"], instance) is None:
                errors.append(f"{path}: string {instance!r} does not match pattern {schema['pattern']!r}")

        if _is_number(instance):
            if "minimum" in schema and instance < schema["minimum"]:
                errors.append(f"{path}: {instance} < minimum {schema['minimum']}")
            if "maximum" in schema and instance > schema["maximum"]:
                errors.append(f"{path}: {instance} > maximum {schema['maximum']}")
            if "exclusiveMinimum" in schema and instance <= schema["exclusiveMinimum"]:
                errors.append(f"{path}: {instance} <= exclusiveMinimum {schema['exclusiveMinimum']}")
            if "exclusiveMaximum" in schema and instance >= schema["exclusiveMaximum"]:
                errors.append(f"{path}: {instance} >= exclusiveMaximum {schema['exclusiveMaximum']}")

        if isinstance(instance, list):
            if "minItems" in schema and len(instance) < schema["minItems"]:
                errors.append(f"{path}: array length {len(instance)} < minItems {schema['minItems']}")
            if "maxItems" in schema and len(instance) > schema["maxItems"]:
                errors.append(f"{path}: array length {len(instance)} > maxItems {schema['maxItems']}")
            if schema.get("uniqueItems"):
                for i in range(len(instance)):
                    for j in range(i + 1, len(instance)):
                        if _json_equal(instance[i], instance[j]):
                            errors.append(f"{path}: duplicate array items at [{i}] and [{j}]")
                            break
            if "items" in schema:
                item_schema = schema["items"]
                for idx, item in enumerate(instance):
                    errors.extend(self._validate(item, item_schema, root_doc, schema_path, f"{path}[{idx}]"))

        if isinstance(instance, dict):
            for req in schema.get("required", []):
                if req not in instance:
                    errors.append(f"{path}: missing required property {req!r}")
            props = schema.get("properties", {})
            for key, subschema in props.items():
                if key in instance:
                    errors.extend(self._validate(instance[key], subschema, root_doc, schema_path, f"{path}.{key}"))
            if "additionalProperties" in schema:
                addl = schema["additionalProperties"]
                for key, value in instance.items():
                    if key in props:
                        continue
                    if addl is False:
                        errors.append(f"{path}: unexpected additional property {key!r}")
                    elif isinstance(addl, dict):
                        errors.extend(self._validate(value, addl, root_doc, schema_path, f"{path}.{key}"))

        if "allOf" in schema:
            for subschema in schema["allOf"]:
                errors.extend(self._validate(instance, subschema, root_doc, schema_path, path))

        if "anyOf" in schema:
            if not any(not self._validate(instance, sub, root_doc, schema_path, path) for sub in schema["anyOf"]):
                errors.append(f"{path}: value did not match anyOf schemas")

        if "oneOf" in schema:
            matches = sum(1 for sub in schema["oneOf"] if not self._validate(instance, sub, root_doc, schema_path, path))
            if matches != 1:
                errors.append(f"{path}: value matched {matches} schemas in oneOf (expected 1)")

        if "if" in schema:
            cond_ok = not self._validate(instance, schema["if"], root_doc, schema_path, path)
            if cond_ok and "then" in schema:
                errors.extend(self._validate(instance, schema["then"], root_doc, schema_path, path))
            elif not cond_ok and "else" in schema:
                errors.extend(self._validate(instance, schema["else"], root_doc, schema_path, path))

        return errors


def check_json_indentation(text, rel_path):
    """JSON が 2 スペースインデント（タブ禁止・ネスト段数 × 2）であることを検査する。"""
    problems = []
    depth = 0
    for lineno, line in enumerate(text.splitlines(), 1):
        stripped = line.strip()
        if not stripped:
            continue
        leading = line[: len(line) - len(line.lstrip())]
        if "\t" in leading:
            problems.append(f"format: {rel_path}:{lineno} uses tab indentation")
            continue
        expected_spaces = (depth - 1 if stripped[0] in "}]" else depth) * 2
        if len(leading) != expected_spaces:
            problems.append(
                f"format: {rel_path}:{lineno} has {len(leading)}-space indent (expected {expected_spaces})"
            )
        in_str = False
        escaped = False
        for ch in stripped:
            if escaped:
                escaped = False
            elif ch == "\\":
                if in_str:
                    escaped = True
            elif ch == '"':
                in_str = not in_str
            elif not in_str:
                if ch in "{[":
                    depth += 1
                elif ch in "}]":
                    depth -= 1
    return problems


def _is_exempt_key_parent(path_tuple):
    for suffix in EXEMPT_MAP_PATHS:
        if len(path_tuple) >= len(suffix) and path_tuple[-len(suffix) :] == suffix:
            return True
    return False


def check_camel_case_keys(data, rel_path, path_tuple=()):
    problems = []
    if isinstance(data, dict):
        exempt_children = _is_exempt_key_parent(path_tuple)
        for key, value in data.items():
            if not exempt_children and not key.startswith("$") and not CAMEL_CASE_KEY.match(key):
                loc = ".".join(path_tuple + (key,))
                problems.append(f"format: {rel_path} key {loc!r} is not lowerCamelCase")
            problems.extend(check_camel_case_keys(value, rel_path, path_tuple + (key,)))
    elif isinstance(data, list):
        for index, item in enumerate(data):
            problems.extend(check_camel_case_keys(item, rel_path, path_tuple + (f"[{index}]",)))
    return problems


def parse_swift_string_codable_enums(text):
    """Swift ソースから `enum <Name>: ... String, Codable ...` の全 case rawValue を抽出する。"""
    cleaned = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    cleaned = re.sub(r"//[^\n]*", "", cleaned)
    enums = {}
    for match in SWIFT_ENUM_HEADER.finditer(cleaned):
        name = match.group(1)
        bases = [part.strip() for part in match.group(2).split(",")]
        if "String" not in bases or "Codable" not in bases:
            continue
        depth = 1
        pos = match.end()
        while pos < len(cleaned) and depth > 0:
            if cleaned[pos] == "{":
                depth += 1
            elif cleaned[pos] == "}":
                depth -= 1
            pos += 1
        body = cleaned[match.end() : pos - 1]
        cases = []
        brace_depth = 0
        for line in body.splitlines():
            if brace_depth == 0:
                stripped = line.strip()
                if stripped.startswith("case "):
                    for part in stripped[5:].split(","):
                        part = part.strip()
                        if not part:
                            continue
                        assigned = re.match(r'([A-Za-z_]\w*)\s*=\s*"([^"]+)"', part)
                        if assigned:
                            cases.append(assigned.group(2))
                        else:
                            ident = re.match(r"([A-Za-z_]\w*)", part)
                            if ident:
                                cases.append(ident.group(1))
            brace_depth += line.count("{") - line.count("}")
        enums[name] = cases
    return enums


def _extract_python_constant(path, name):
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    for node in tree.body:
        if isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name) and target.id == name:
                    value = node.value
                    if (
                        isinstance(value, ast.Call)
                        and isinstance(value.func, ast.Name)
                        and value.func.id in ("frozenset", "set", "tuple", "list")
                        and len(value.args) == 1
                    ):
                        return ast.literal_eval(value.args[0])
                    return ast.literal_eval(value)
    return None


def _extract_validate_export_max_version(path):
    text = path.read_text(encoding="utf-8")
    match = PYTHON_MAX_SCHEMA_TUPLE.search(text)
    if not match:
        return None
    return ".".join(match.groups())


def check_json_files(root):
    problems = []
    schemas_dir = root / "docs/schemas"
    validator = SchemaValidator(schemas_dir)

    document_targets = [
        (root / "docs/examples/manifest.json", schemas_dir / "manifest.schema.json"),
        (root / "docs/examples/agent_report_check.json", schemas_dir / "agent_report_check.schema.json"),
        (root / "docs/examples/review_session.json", schemas_dir / "review_session.schema.json"),
    ]
    for sample in sorted((root / "samples").glob("*.patchlens/project.json")):
        document_targets.append((sample, schemas_dir / "project.schema.json"))
    for golden in sorted((root / "PatchLensTests/Fixtures/VerifyGoldenFixtures").glob("*.json")):
        document_targets.append((golden, schemas_dir / "verify_result.schema.json"))

    annotation_containers = sorted((root / "docs/examples").glob("*_annotations.json"))
    site_annotations = root / "site/first-contract/annotations.json"
    if site_annotations.is_file():
        annotation_containers.append(site_annotations)

    checked_formatting = set()

    def check_format_and_load(json_path):
        rel = json_path.relative_to(root).as_posix()
        if not json_path.is_file():
            problems.append(f"schema: missing JSON file {rel}")
            return None
        text = json_path.read_text(encoding="utf-8")
        try:
            data = json.loads(text)
        except ValueError as error:
            problems.append(f"schema: {rel} is invalid JSON: {error}")
            return None
        if rel not in checked_formatting:
            checked_formatting.add(rel)
            problems.extend(check_json_indentation(text, rel))
            problems.extend(check_camel_case_keys(data, rel))
        return data

    for json_path, schema_path in document_targets:
        data = check_format_and_load(json_path)
        if data is None:
            continue
        rel = json_path.relative_to(root).as_posix()
        for err in validator.validate(data, schema_path, label=rel):
            problems.append(f"schema: {err}")

    annotation_schema = schemas_dir / "annotation.schema.json"
    for container in annotation_containers:
        data = check_format_and_load(container)
        if data is None:
            continue
        rel = container.relative_to(root).as_posix()
        annotations = data.get("annotations")
        if not isinstance(annotations, list):
            problems.append(f"schema: {rel} has no annotations array")
            continue
        for idx, annotation in enumerate(annotations):
            for err in validator.validate(annotation, annotation_schema, label=f"{rel}.annotations[{idx}]"):
                problems.append(f"schema: {err}")

    return problems


def check_three_way_sync(root):
    problems = []
    swift_cache = {}
    schema_cache = {}

    def get_swift_enums(rel_swift):
        if rel_swift not in swift_cache:
            path = root / rel_swift
            if not path.is_file():
                swift_cache[rel_swift] = None
            else:
                swift_cache[rel_swift] = parse_swift_string_codable_enums(path.read_text(encoding="utf-8"))
        return swift_cache[rel_swift]

    def get_schema(rel_schema):
        if rel_schema not in schema_cache:
            path = root / rel_schema
            if not path.is_file():
                schema_cache[rel_schema] = None
            else:
                schema_cache[rel_schema] = json.loads(path.read_text(encoding="utf-8"))
        return schema_cache[rel_schema]

    for rel_swift, enum_name, rel_schema, pointer in SWIFT_TO_SCHEMA_ENUMS:
        enums = get_swift_enums(rel_swift)
        if enums is None or enum_name not in enums:
            problems.append(f"sync: Swift enum {enum_name} not found in {rel_swift}")
            continue
        schema_doc = get_schema(rel_schema)
        if schema_doc is None:
            problems.append(f"sync: schema file {rel_schema} not found")
            continue
        try:
            schema_values = _resolve_pointer(schema_doc, pointer)
        except (KeyError, IndexError) as error:
            problems.append(f"sync: pointer {pointer} not found in {rel_schema}: {error}")
            continue
        if enums[enum_name] != schema_values:
            problems.append(
                f"sync: Swift {rel_swift}:{enum_name} {enums[enum_name]!r} != "
                f"{rel_schema}{pointer} {schema_values!r}"
            )

    ann_enums = get_swift_enums("PatchLens/Models/Annotation.swift") or {}
    inst_val = root / "scripts/instruction_validation.py"
    if not inst_val.is_file():
        problems.append("sync: scripts/instruction_validation.py is missing")
    elif "AnnotationType" in ann_enums:
        py_types = _extract_python_constant(inst_val, "SUPPORTED_ANNOTATION_TYPES")
        if py_types is None or set(py_types) != set(ann_enums["AnnotationType"]):
            problems.append(
                f"sync: Swift AnnotationType {ann_enums['AnnotationType']!r} != "
                f"scripts/instruction_validation.py SUPPORTED_ANNOTATION_TYPES {py_types!r}"
            )

    doc_path = root / "PatchLens/Models/ProjectDocument.swift"
    doc_enums = get_swift_enums("PatchLens/Models/ProjectDocument.swift") or {}
    val_export = root / "scripts/validate_export.py"
    if not val_export.is_file():
        problems.append("sync: scripts/validate_export.py is missing")
    else:
        if "ProjectMode" in doc_enums:
            py_modes = _extract_python_constant(val_export, "MODES")
            if py_modes is None or list(py_modes) != doc_enums["ProjectMode"]:
                problems.append(
                    f"sync: Swift ProjectMode {doc_enums['ProjectMode']!r} != "
                    f"scripts/validate_export.py MODES {py_modes!r}"
                )
        if not doc_path.is_file():
            problems.append("sync: PatchLens/Models/ProjectDocument.swift is missing")
        else:
            swift_ver_match = SWIFT_SCHEMA_VERSION.search(doc_path.read_text(encoding="utf-8"))
            swift_ver = swift_ver_match.group(1) if swift_ver_match else None
            py_ver = _extract_validate_export_max_version(val_export)
            if swift_ver is None or py_ver is None or swift_ver != py_ver:
                problems.append(
                    f"sync: Swift ProjectDocument.currentSchemaVersion={swift_ver!r} != "
                    f"scripts/validate_export.py max schema version {py_ver!r}"
                )

    return problems


def check(root):
    root = Path(root)
    return check_json_files(root) + check_three_way_sync(root)


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path(__file__).resolve().parent.parent
    problems = check(root)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print(f"SCHEMA_CHECK: FAILED ({len(problems)})", file=sys.stderr)
        return 1
    print("SCHEMA_CHECK: SUCCESS")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
