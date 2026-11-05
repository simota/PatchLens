/* Exercise the generated HTML's real model through save/resume/feedback, without a browser. */
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const {spawnSync} = require("node:child_process");
const core = require("./review_assets/review_core.js");

const repository = path.resolve(__dirname, "..");
const python = process.env.PYTHON || "python3";

function runPython(code, args) {
  const result = spawnSync(python, ["-B", "-c", code, ...args], {
    cwd: repository, encoding: "utf8", timeout: 30000, maxBuffer: 2 * 1024 * 1024
  });
  assert.equal(result.error, undefined);
  assert.equal(result.status, 0, result.stderr || result.stdout);
  return result.stdout;
}

function modelFromHTML(file) {
  const text = fs.readFileSync(file, "utf8");
  const match = text.match(/<script id="review-data" type="application\/json">([\s\S]*?)<\/script>/);
  assert.ok(match, "The real standalone page must contain its data model");
  return JSON.parse(match[1]);
}

for (const mode of ["single", "beforeAfter", "variants"]) {
  test(`generated ${mode} contract can be reviewed, moved, resumed and returned`, () => {
    const temporary = fs.mkdtempSync(path.join(process.cwd(), "patchlens-review-workflow-"));
    try {
      runPython(
        "import sys\nfrom pathlib import Path\nsys.path.insert(0, 'scripts')\n" +
        "from review_test_fixtures import make_review_bundle, add_context, write_documents\n" +
        "from review_export import write_review\n" +
        "root=Path(sys.argv[1])\nfolder,manifest,payload=make_review_bundle(root,sys.argv[2])\n" +
        "add_context(manifest,payload)\nwrite_documents(folder,manifest,payload)\n" +
        "write_review(folder,root/'review.html')\n", [temporary, mode]);
      const model = modelFromHTML(path.join(temporary, "review.html"));
      assert.equal(model.mode, mode);
      assert.equal(model.items.length, 5);
      assert.ok(model.panels.every(panel => panel.src.startsWith("data:image/png;base64,")));
      const session = core.createSession(model);
      const change = session.items.find(entry => entry.key === "annotation:A1");
      change.status = "needsChanges";
      change.note = "余白と配置を確認してください。\n<script>alert('literal')</script> `literal`";
      const question = session.items.find(entry => entry.key === "correspondence:C1");
      question.status = "question";
      question.note = "基準から対象へ合わせる理解でよいですか？";
      session.items.find(entry => entry.key === "annotation:A3").status = "reviewed";

      const serialized = core.serializeSession(session);
      fs.writeFileSync(path.join(temporary, "review.json"), serialized, {mode: 0o600});
      // Moving the export and standalone page must not invalidate the review record.
      fs.renameSync(path.join(temporary, "bundle"), path.join(temporary, "moved export"));
      runPython("import sys\nsys.path.insert(0,'scripts')\nfrom review_export import write_review\n" +
        "write_review(sys.argv[1],sys.argv[2])\n", [path.join(temporary, "moved export"), path.join(temporary, "moved.html")]);
      const moved = modelFromHTML(path.join(temporary, "moved.html"));
      assert.equal(moved.bundleFingerprint, model.bundleFingerprint);
      const resumed = core.validateSession(JSON.parse(fs.readFileSync(path.join(temporary, "review.json"), "utf8")), moved);
      assert.deepEqual(resumed, session);
      assert.equal(core.filterItems(moved, {query: "余白", status: "needsChanges"}, resumed).length, 1);
      const feedback = core.buildFeedbackMarkdown(moved, resumed);
      assert.ok(feedback.includes(model.bundleFingerprint));
      assert.ok(feedback.includes(change.note));
      assert.ok(feedback.includes("Keep the logo and its spacing unchanged."));
      assert.ok(feedback.includes("Do not move the logo."));
      assert.ok(feedback.includes("instructions.md"));
      assert.ok(feedback.includes("C1"));
      assert.ok(feedback.includes(model.instructions));
      if (mode === "variants") assert.ok(feedback.includes("アプリ版だけの指示"));

      // The same display labels in a changed intent must never accept old notes.
      fs.appendFileSync(path.join(temporary, "moved export", "instructions.md"), "\nA new contract revision.\n");
      runPython("import sys\nsys.path.insert(0,'scripts')\nfrom review_export import write_review\n" +
        "write_review(sys.argv[1],sys.argv[2])\n", [path.join(temporary, "moved export"), path.join(temporary, "changed.html")]);
      const changed = modelFromHTML(path.join(temporary, "changed.html"));
      assert.throws(() => core.validateSession(JSON.parse(serialized), changed), /別の書き出し束/);
      assert.deepEqual(core.validateSession(JSON.parse(serialized), moved), resumed);
    } finally {
      fs.rmSync(temporary, {recursive: true, force: true});
    }
  });
}
