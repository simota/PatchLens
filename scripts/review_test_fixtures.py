"""Small synthetic export bundles for offline-review acceptance tests.

These fixtures model the public export payload, not the differently shaped
project.json format. Existing production-export and PNG tests supply the base
contracts; no screenshot from a real user is used.
"""

from copy import deepcopy
import hashlib
import json
from pathlib import Path
import stat

from test_export_validation import correspondence, export_documents, static_png


def write_documents(folder, manifest, payload):
    folder = Path(folder)
    (folder / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
    (folder / "annotations.json").write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")


def make_review_bundle(parent, mode="single", *, name="bundle", sources=True, count=3):
    folder = Path(parent) / name
    folder.mkdir()
    manifest, payload = export_documents(mode, count=count)
    manifest["image"].update(width=64, height=48)
    payload.update(imageWidth=64, imageHeight=48, screenName="設定 / Settings", goal="Align the controls; preserve the logo.")
    rect = dict(x=4, y=6, width=20, height=12)
    for index, (annotation, mapped) in enumerate(zip(payload["annotations"], manifest["annotations"])):
        target = {**rect, "y": 6 + index * 6}
        annotation["priority"] = ("high", "medium", "low")[index % 3]
        annotation["instruction"] = f"Review control {index + 1}. 日本語の指示。"
        if mode == "single":
            annotation["rect"] = deepcopy(target)
            mapped["rect"] = deepcopy(target)
        elif mode == "beforeAfter":
            annotation["beforeRect"] = deepcopy(target)
            annotation["afterRect"] = {**target, "x": 10}
            mapped["beforeRect"] = deepcopy(annotation["beforeRect"])
            mapped["afterRect"] = deepcopy(annotation["afterRect"])
        else:
            annotation["variantRects"] = [dict(variantKey="web", rect=deepcopy(target)),
                                          dict(variantKey="app", rect={**target, "x": 2})]
            annotation["variantInstructions"] = [dict(variantKey="app", instruction="アプリ版だけの指示")]
    if count > 1:
        payload["annotations"][1].update(type="constraint", doNotChange=True,
                                         instruction="Keep the logo and its spacing unchanged.", reason="brandLock")
    if mode == "variants":
        payload["variants"] = [dict(key="web", label="Web", imageWidth=64, imageHeight=48),
                               dict(key="app", label="App", imageWidth=32, imageHeight=64)]

    (folder / "README.md").write_text("Read manifest.json and instructions.md.\n", encoding="utf-8")
    (folder / "instructions.md").write_text("# UI change contract\n\nKeep protected areas unchanged.\n", encoding="utf-8")
    # A rendered overview has a different coordinate system from source images.
    (folder / "annotated.png").write_bytes(static_png(96, 72))
    if sources:
        directory = folder / "source-images"
        directory.mkdir()
        manifest["files"].append(dict(name="source-images/", role="source screenshots"))
        if mode == "single":
            files = [("source.png", 64, 48)]
        elif mode == "beforeAfter":
            files = [("before.png", 64, 48), ("after.png", 80, 60)]
        else:
            files = [("variant-web.png", 64, 48), ("variant-app.png", 32, 64)]
        for filename, width, height in files:
            (directory / filename).write_bytes(static_png(width, height))
    write_documents(folder, manifest, payload)
    return folder, manifest, payload


def add_context(manifest, payload):
    """Add each existing contextual primitive without adding a new export schema."""
    mode = payload["mode"]
    link = correspondence(mode)
    link["reference"]["rect"] = dict(x=2, y=3, width=12, height=8)
    link["target"]["rect"] = dict(x=4, y=5, width=14, height=10)
    payload["correspondences"] = [link]
    payload["relations"] = [dict(id="R1", **{"from": "A1", "to": "A3"},
                                relation="align", axis="left", value="24px", note="Keep this alignment.")]
    payload["directives"] = [dict(id="D1", type="restyle", appliesTo="wholeImage", priority="high",
                                 referenceStyle=dict(preset="minimal", note="Retain the brand."),
                                 tokenIntents=[dict(token="spacing", direction="increase", target="24px")],
                                 excludes=["A3"], doNot=["Do not move the logo."],
                                 acceptanceCriteria=["Readable controls."], note="全体の方針")]


def snapshot(folder):
    """Snapshot bytes and names without following a symbolic link into other data."""
    result = {}
    folder = Path(folder)
    for path in sorted(folder.rglob("*")):
        relative = str(path.relative_to(folder))
        mode = path.lstat().st_mode
        if stat.S_ISLNK(mode):
            result[relative] = ("symlink", str(path.readlink()))
        elif stat.S_ISREG(mode):
            result[relative] = ("file", hashlib.sha256(path.read_bytes()).hexdigest())
        elif stat.S_ISDIR(mode):
            result[relative] = ("directory", None)
        else:
            result[relative] = ("special", stat.S_IFMT(mode))
    return result
