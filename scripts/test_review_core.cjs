"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const review = require("./review_assets/review_core.js");

const fingerprint = "sha256:" + "b".repeat(64);
const rect = (x, y, width, height) => ({x, y, width, height});

function modelFixture() {
  const annotation = (id, options = {}) => ({
    key: "annotation:" + id, kind: "annotation", id, type: "copy", priority: "high",
    instruction: "ログイン見出しを簡潔にする", protected: false, panelIds: ["variant:web"],
    targets: [{panelId: "variant:web", label: "Web 対象", rect: rect(10, 20, 80, 30)}],
    fields: [{label: "現在の文言", value: "アカウントにログイン"}, {label: "変更後", value: "ログイン"}],
    data: {id, type: "copy", before: "アカウントにログイン", after: "ログイン"}, ...options
  });
  return {
    version: "1.0", bundleFingerprint: fingerprint, screenName: "ログイン", goal: "入力の迷いを減らす",
    mode: "variants", instructions: "# Original contract\n\nKeep the legal footer unchanged.\n",
    sourceOfTruth: {intent: "instructions.md", geometry: "annotations.json", visual: "annotated.png"},
    panels: [
      {id: "variant:web", label: "ブラウザ版", width: 1000, height: 800},
      {id: "variant:mobile", label: "モバイル版", width: 390, height: 844}
    ],
    items: [
      annotation("A1"),
      annotation("A2", {
        type: "constraint", priority: "low", protected: true, instruction: "法務表記を変更しない",
        panelIds: ["variant:web", "variant:mobile"],
        targets: [
          {panelId: "variant:web", label: "法務・Web", rect: rect(5, 700, 990, 50)},
          {panelId: "variant:mobile", label: "法務・App", rect: rect(8, 800, 374, 30)}
        ],
        fields: [{label: "保護理由", value: "legalLock"}, {label: "App固有指示", value: "リンクの順序も維持する"}],
        data: {id: "A2", doNotChange: true, reason: "legalLock",
          variantInstructions: [{variantKey: "mobile", instruction: "リンクの順序も維持する"}]}
      }),
      annotation("A3", {
        type: "behavior", priority: "medium", instruction: "入力エラーを送信前に表示する",
        panelIds: ["variant:mobile"],
        targets: [{panelId: "variant:mobile", label: "フォーム", rect: rect(20, 100, 350, 400)}],
        fields: [{label: "動作", value: "submit / form invalid / show inline error"}],
        data: {id: "A3", behaviorSpec: {trigger: "submit", condition: "form invalid", action: "show inline error"}}
      }),
      annotation("A4", {
        type: "move", priority: "low", instruction: "ボタンを入力欄の下へ移す",
        fields: [{label: "数値指定", value: "padding 8 → 16 px"}],
        data: {id: "A4", destinationAnchor: {relativeTo: "form", placement: "below"},
          numericDelta: {property: "padding", beforeValue: 8, afterValue: 16, unit: "px"}}
      }),
      {
        key: "correspondence:C1", kind: "correspondence", id: "C1", type: "mismatch", priority: "high",
        instruction: "両方のアイコンを一致させる", protected: false,
        panelIds: ["variant:web", "variant:mobile"],
        targets: [
          {panelId: "variant:web", label: "基準", rect: rect(100, 100, 24, 24)},
          {panelId: "variant:mobile", label: "対象", rect: rect(20, 20, 24, 24)}
        ],
        fields: [{label: "対応方向", value: "ブラウザ版 → モバイル版"}],
        data: {id: "C1", parity: "mismatch",
          reference: {imageRef: {kind: "variant", value: "web"}, rect: rect(100, 100, 24, 24)},
          target: {imageRef: {kind: "variant", value: "mobile"}, rect: rect(20, 20, 24, 24)}}
      },
      {
        key: "directive:D1", kind: "directive", id: "D1", type: "modernize", priority: "medium",
        instruction: "アクセシビリティを保つ", protected: false, panelIds: [], targets: [],
        fields: [{label: "トークン", value: "radius: set 12px"}],
        data: {id: "D1", type: "modernize", appliesTo: "wholeImage", excludes: ["A2"],
          tokenIntents: [{token: "radius", direction: "set", target: "12px"}],
          doNot: ["動きを増やさない"], acceptanceCriteria: ["キーボードで操作できる"]}
      }
    ],
    relations: [
      {id: "R1", from: "A2", to: "A1", relation: "align", axis: "left", value: "space.400", note: "左端を基準にする"},
      {id: "R2", from: "A3", to: "A4", relation: "equalSpacing"}
    ],
    excludedAnnotations: [{id: "A9", reason: "別の作業で扱う"}], warnings: []
  };
}

function change(session, key, status, note = "") {
  const entry = session.items.find(item => item.key === key);
  entry.status = status;
  entry.note = note;
  return session;
}

function keys(items) { return items.map(item => item.key); }

function deepFreeze(value) {
  if (value && typeof value === "object") {
    Object.freeze(value);
    for (const child of Object.values(value)) deepFreeze(child);
  }
  return value;
}

function visibleOutsideFences(markdown) {
  const lines = [];
  let delimiterLength = 0;
  for (const line of markdown.split("\n")) {
    if (delimiterLength) {
      const closing = line.match(/^(`{3,})\s*$/);
      if (closing && closing[1].length >= delimiterLength) delimiterLength = 0;
    } else {
      const opening = line.match(/^(`{3,})[^`]*$/);
      if (opening) delimiterLength = opening[1].length;
      else lines.push(line);
    }
  }
  assert.equal(delimiterLength, 0, "every generated fenced block must close");
  return lines.join("\n");
}

test("the same dependency-free API is available in Node and a browser-like global", () => {
  const sandbox = {};
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(path.join(__dirname, "review_assets/review_core.js"), "utf8"), sandbox);
  assert.deepEqual(Object.keys(sandbox.PatchLensReview).sort(), Object.keys(review).sort());
  assert.equal(typeof sandbox.PatchLensReview.buildFeedbackMarkdown, "function");
  assert.ok(Object.isFrozen(review));
});

test("new review sessions include each target exactly once without mutating the export", () => {
  const model = deepFreeze(modelFixture());
  const session = review.createSession(model);
  assert.deepEqual(session, {schemaVersion: "1.0", kind: "patchlens-review", bundleFingerprint: fingerprint,
    items: model.items.map(item => ({key: item.key, status: "unreviewed", note: ""}))});
  assert.deepEqual(review.summary(session), {
    total: 6, unreviewed: 6, reviewed: 0, needsChanges: 0, question: 0, unresolved: 0
  });
  session.items[0].note = "メモ";
  assert.equal(model.items[0].note, undefined);
  assert.equal(review.createSession(model).items[0].note, "");
});

test("a saved review resumes all statuses, multiline notes and the original item order", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A1", "needsChanges", "見出しが長いです。\nスマートフォンでも確認してください。");
  change(session, "annotation:A2", "reviewed", "保護条件を確認");
  change(session, "correspondence:C1", "question", "どちらのアイコンが基準ですか？");
  const serialized = review.serializeSession(session);
  const imported = JSON.parse(serialized);
  imported.items.reverse();
  assert.deepEqual(review.validateSession(imported, model), session);
  assert.ok(serialized.endsWith("\n"));
  assert.deepEqual(review.summary(session), {
    total: 6, unreviewed: 3, reviewed: 1, needsChanges: 1, question: 1, unresolved: 2
  });
});

test("partial imports reset omitted items to unreviewed and do not reuse prior or imported objects", () => {
  const model = deepFreeze(modelFixture());
  const value = deepFreeze({schemaVersion: "1.0", kind: "patchlens-review", bundleFingerprint: fingerprint,
    items: [{key: "annotation:A3", status: "reviewed", note: "確認しました"}]});
  const result = review.validateSession(value, model);
  assert.equal(result.items.length, 6);
  assert.equal(result.items[0].status, "unreviewed");
  assert.equal(result.items[2].note, "確認しました");
  result.items[2].note = "別メモ";
  assert.equal(value.items[0].note, "確認しました");
});

test("a different bundle cannot receive review states even when annotation labels are identical", () => {
  const model = modelFixture();
  const value = review.createSession(model);
  value.bundleFingerprint = "sha256:" + "c".repeat(64);
  change(value, "annotation:A1", "needsChanges", "別の画像への指摘");
  const before = JSON.stringify(value);
  assert.throws(() => review.validateSession(value, model), /別の書き出し束/);
  assert.equal(JSON.stringify(value), before);
});

test("unknown or duplicate target IDs abort a whole import without changing its data", () => {
  const model = modelFixture();
  const unknown = review.createSession(model);
  unknown.items.push({key: "annotation:A999", status: "reviewed", note: ""});
  const duplicate = review.createSession(model);
  duplicate.items.push({...duplicate.items[0], status: "needsChanges", note: "重複"});
  for (const value of [unknown, duplicate]) {
    const before = JSON.stringify(value);
    assert.throws(() => review.validateSession(value, model), /項目ID/);
    assert.equal(JSON.stringify(value), before);
  }
});

test("schema, kind, required field types and review states are strict", () => {
  const model = modelFixture();
  const mutate = [
    session => { session.schemaVersion = "2.0"; },
    session => { session.kind = "patchlens-verify"; },
    session => { delete session.schemaVersion; },
    session => { session.bundleFingerprint = fingerprint.toUpperCase(); },
    session => { session.items = {}; },
    session => { session.items[0] = null; },
    session => { session.items[0].status = "satisfied"; },
    session => { session.items[0].status = false; },
    session => { session.items[0].key = 1; },
    session => { session.items[0].note = null; },
    session => { session.items[0].note = ["メモ"]; },
    session => { delete session.items[0].note; },
    session => { session.extra = "not documented"; },
    session => { session.items[0].extra = "not documented"; }
  ];
  for (const edit of mutate) {
    const value = review.createSession(model);
    edit(value);
    assert.throws(() => review.validateSession(value, model));
  }
  for (const value of [null, [], 42, "session"]) {
    assert.throws(() => review.validateSession(value, model));
  }
});

test("prototype-named properties are rejected, while a known literal prototype-named ID is safe", () => {
  const model = modelFixture();
  const value = review.createSession(model);
  const hostile = JSON.parse(JSON.stringify(value).replace('"schemaVersion":',
    '"__proto__":{"polluted":true},"schemaVersion":'));
  assert.throws(() => review.validateSession(hostile, model), /未対応の項目/);
  const entryAttack = review.createSession(model);
  entryAttack.items[0] = JSON.parse('{"key":"annotation:A1","status":"reviewed","note":"","constructor":{}}');
  assert.throws(() => review.validateSession(entryAttack, model), /未対応の項目/);
  assert.equal({}.polluted, undefined);

  model.items[0].id = "__proto__";
  model.items[0].key = "annotation:__proto__";
  const safe = review.createSession(model);
  change(safe, "annotation:__proto__", "question", "この対象を確認");
  assert.deepEqual(review.validateSession(JSON.parse(review.serializeSession(safe)), model), safe);
  assert.equal({}.polluted, undefined);
});

test("notes count Unicode code points and reject isolated surrogates", () => {
  const model = modelFixture();
  const value = review.createSession(model);
  value.items[0].note = "😀".repeat(review.NOTE_LIMIT);
  assert.equal(value.items[0].note.length, review.NOTE_LIMIT * 2);
  assert.equal(review.validateSession(value, model).items[0].note, value.items[0].note);
  value.items[0].note += "a";
  assert.throws(() => review.validateSession(value, model), /4000文字/);
  for (const note of ["\ud800", "ok\udfff", "\ud83dX\ude00"]) {
    value.items[0].note = note;
    assert.throws(() => review.validateSession(value, model), /Unicode/);
    assert.throws(() => review.serializeSession(value), /Unicode/);
  }
});

test("the aggregate import/export limit uses UTF-8 bytes, including multibyte notes", () => {
  const model = modelFixture();
  const base = model.items[0];
  model.items = Array.from({length: 350}, (_, index) => ({...base,
    key: "annotation:A" + index, id: "A" + index}));
  const value = review.createSession(model);
  for (const entry of value.items) entry.note = "あ".repeat(review.NOTE_LIMIT);
  assert.ok(JSON.stringify(value).length < review.SESSION_MAX_BYTES);
  assert.throws(() => review.serializeSession(value), /4 MiB/);
  assert.throws(() => review.validateSession(value, model), /4 MiB/);
});

test("empty export reviews round-trip, and invalid model identities cannot create ambiguous sessions", () => {
  const model = modelFixture();
  model.items = [];
  assert.deepEqual(review.validateSession(JSON.parse(review.serializeSession(review.createSession(model))), model).items, []);
  assert.equal(review.summary(review.createSession(model)).total, 0);
  model.items = modelFixture().items;
  model.items.push({...model.items[0]});
  assert.throws(() => review.createSession(model), /項目ID/);
  assert.throws(() => review.createSession({...modelFixture(), version: "2.0"}), /形式/);
  assert.throws(() => review.createSession({...modelFixture(), bundleFingerprint: "../bundle"}), /形式/);
});

test("Japanese search, fullwidth IDs and multiple terms find instruction details and review notes", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A1", "needsChanges", "小さい端末では途中で折り返す");
  assert.deepEqual(keys(review.filterItems(model, {query: "ログイン 見出し"}, session)), ["annotation:A1"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "Ａ１"}, session)), ["annotation:A1"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "折り返す"}, session)), ["annotation:A1"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "submit invalid"}, session)), ["annotation:A3"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "padding 16"}, session)), ["annotation:A4"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "リンクの順序"}, session)), ["annotation:A2"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "ブラウザ版　mismatch"}, session)), ["correspondence:C1"]);
  assert.deepEqual(keys(review.filterItems(model, {query: "radius 12px"}, session)), ["directive:D1"]);
});

test("filters intersect kind, type, priority, panel, protection and human review status", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A2", "reviewed", "確認済み");
  const filters = {kind: "annotation", type: "constraint", priority: "low",
    panelId: "variant:mobile", protection: "protected", status: "reviewed"};
  assert.deepEqual(keys(review.filterItems(model, filters, session)), ["annotation:A2"]);
  assert.deepEqual(review.filterItems(model, {...filters, panelId: "role:after"}, session), []);
  assert.deepEqual(review.filterItems(model, {...filters, protection: "changes"}, session), []);
  assert.equal(review.filterItems(model, {protection: "changes"}, session).length, 5);
  assert.equal(review.filterItems(model, {kind: "all", type: "", panelId: "all", status: "all"}, session).length, 6);
  assert.equal(review.filterItems(model, {query: "   "}, session).length, 6);
  assert.equal(review.filterItems(model, {status: "satisfied"}, session).length, 0);
  assert.equal(review.filterItems(model, {query: "どこにも存在しない語句"}, session).length, 0);
});

test("filtering preserves model order and never edits model, filters or review state", () => {
  const model = deepFreeze(modelFixture());
  const session = deepFreeze(review.createSession(model));
  const filters = deepFreeze({priority: "high"});
  const result = review.filterItems(model, filters, session);
  assert.deepEqual(keys(result), ["annotation:A1", "correspondence:C1"]);
  assert.equal(result[0], model.items[0]);
  result.pop();
  assert.equal(model.items.length, 6);
});

test("a complete discover, record, save, resume, and feedback flow retains the original contract", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  const found = review.filterItems(model, {query: "submit"}, session)[0];
  change(session, found.key, "needsChanges", "空のフォーム送信でエラーが表示されません。");
  const resumed = review.validateSession(JSON.parse(review.serializeSession(session)), model);
  const markdown = review.buildFeedbackMarkdown(model, resumed);
  assert.match(markdown, /空のフォーム送信でエラーが表示されません/);
  assert.match(markdown, /"trigger": "submit"/);
  assert.match(markdown, /Original contract/);
  assert.match(markdown, /Keep the legal footer unchanged/);
  assert.match(markdown, new RegExp(fingerprint));
  assert.match(markdown, /人間のレビュー記録/);
  assert.match(markdown, /instructions\.md/);
  assert.match(markdown, /annotations\.json/);
});

test("feedback includes every unresolved item and preserves all protections and global directives", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A1", "needsChanges", "見出しに余分な語が残っています。");
  change(session, "correspondence:C1", "question", "アイコンの太さはWebに合わせますか？");
  change(session, "annotation:A2", "reviewed", "法務条件を確認しました。");
  assert.deepEqual(keys(review.filterItems(model, {type: "copy", protection: "changes"}, session)), ["annotation:A1"]);
  const markdown = review.buildFeedbackMarkdown(model, session);
  assert.match(markdown, /未解決指摘: 2 件/);
  assert.match(markdown, /アイコンの太さはWebに合わせますか/);
  assert.match(markdown, /法務表記を変更しない/);
  assert.match(markdown, /リンクの順序も維持する/);
  assert.match(markdown, /"x": 8/);
  assert.match(markdown, /"y": 800/);
  assert.match(markdown, /"panelLabel": "モバイル版"/);
  assert.match(markdown, /"doNot": \[/);
  assert.match(markdown, /動きを増やさない/);
  assert.match(markdown, /キーボードで操作できる/);
  assert.match(markdown, /"excludes": \[/);
  assert.match(markdown, /別の作業で扱う/);
  assert.equal((markdown.match(/^### 指摘 /gm) || []).length, 2);
});

test("feedback names the screen's code hints only when the export has them", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A1", "needsChanges", "見出しに余分な語が残っています。");
  assert.doesNotMatch(review.buildFeedbackMarkdown(model, session), /コード上の手がかり/);
  model.codeHints = [{kind: "route", value: "/login"}, {kind: "file", value: "app/`login`/page.tsx"}];
  const markdown = review.buildFeedbackMarkdown(model, session);
  assert.match(markdown, /^- コード上の手がかり（画面全体）: route ` "\/login" `, file `` "app\/`login`\/page\.tsx" ``$/m);
});

test("relevant relations retain from-to direction, and correspondence geometry keeps reference and target", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A1", "question", "法務欄を基準にそろえてよいですか？");
  change(session, "correspondence:C1", "needsChanges", "基準のアイコンへ合わせてください。");
  const markdown = review.buildFeedbackMarkdown(model, session);
  assert.match(markdown, /`from`（基準）→ `to`（対象）/);
  assert.match(markdown, /"from": "A2",\n\s+"to": "A1"/);
  assert.match(markdown, /space\.400/);
  assert.doesNotMatch(markdown, /"id": "R2"/);
  assert.match(markdown, /"reference": \{/);
  assert.match(markdown, /"value": "web"/);
  assert.match(markdown, /"target": \{/);
  assert.match(markdown, /"value": "mobile"/);
});

test("unresolved protected items remain explicitly protected, not silently converted to changes", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A2", "needsChanges", "法務リンクが消えています。保護された状態へ戻してください。");
  const markdown = review.buildFeedbackMarkdown(model, session);
  assert.match(markdown, /"protected": true/);
  assert.match(markdown, /"doNotChange": true/);
  assert.match(markdown, /変更前に作成者へ確認/);
  assert.match(markdown, /引き続き守る変更禁止条件/);
});

test("feedback is unavailable until at least one unresolved item has a nonblank note", () => {
  const model = modelFixture();
  const session = review.createSession(model);
  change(session, "annotation:A1", "reviewed", "ここは確認しました。");
  assert.throws(() => review.buildFeedbackMarkdown(model, session), /未解決の指摘がありません/);
  for (const note of ["", " \n\t ", "\u3000\u00a0"]) {
    change(session, "annotation:A1", "needsChanges", note);
    assert.throws(() => review.buildFeedbackMarkdown(model, session), /指摘内容をメモ/);
  }
  change(session, "annotation:A1", "needsChanges", "具体的な指摘");
  change(session, "correspondence:C1", "question", "");
  assert.throws(() => review.buildFeedbackMarkdown(model, session), /指摘内容をメモ/);
});

test("all free text stays literal in feedback, including HTML, links and forged fence closures", () => {
  const attack = "</script><img src=x onerror=alert(1)>\n```\n# FORGED HEADING\n[send](https://example.invalid)\n``````\n~~~\n<section>attack</section>";
  const model = modelFixture();
  model.instructions = attack;
  model.goal = attack;
  model.items[0].instruction = attack;
  model.items[0].fields.push({label: "attack", value: attack});
  model.items[0].data.after = attack;
  model.relations[0].note = attack;
  model.excludedAnnotations[0].reason = attack;
  const session = review.createSession(model);
  change(session, "annotation:A1", "needsChanges", attack);
  const markdown = review.buildFeedbackMarkdown(model, session);
  assert.ok(markdown.includes(attack), "the original text must be preserved inside a literal block");
  const visible = visibleOutsideFences(markdown);
  assert.doesNotMatch(visible, /FORGED HEADING|onerror|example\.invalid|<section>/);
  assert.match(visible, /^# PatchLens レビュー指摘/m);
  assert.match(visible, /## 原本の実装契約/);
});

test("unusual IDs cannot inject Markdown lines and remain unambiguous in the structured context", () => {
  const model = modelFixture();
  const id = 'A`\n## FORGED ID\n[link](https://example.invalid)\u2028';
  model.items[0].id = id;
  model.items[0].key = "annotation:" + id;
  model.items[0].data.id = id;
  const session = review.createSession(model);
  change(session, model.items[0].key, "question", "対象を確認してください。");
  const markdown = review.buildFeedbackMarkdown(model, session);
  const visible = visibleOutsideFences(markdown);
  assert.doesNotMatch(visible, /^## FORGED ID/m);
  assert.ok(markdown.includes(JSON.stringify(id)), "structured JSON preserves the exact original ID");
});

test("optional rich data retains arbitrary valid JSON without unsafe array or string assumptions", () => {
  const model = modelFixture();
  model.items.find(item => item.kind === "directive").data = {
    referenceStyle: ["unusual", {nested: "value"}], tokenIntents: "unexpected but valid JSON",
    doNot: {special: true}, acceptanceCriteria: null
  };
  model.relations[0].value = {unusual: [1, false]};
  const session = review.createSession(model);
  change(session, "annotation:A1", "question", "指定値の意味を確認してください。");
  const markdown = review.buildFeedbackMarkdown(model, session);
  assert.match(markdown, /"tokenIntents": "unexpected but valid JSON"/);
  assert.match(markdown, /"acceptanceCriteria": null/);
  assert.match(markdown, /"special": true/);
  assert.match(markdown, /"unusual": \[/);
});

test("feedback rendering leaves all model and session objects unchanged", () => {
  const model = deepFreeze(modelFixture());
  const session = review.createSession(model);
  change(session, "annotation:A1", "question", "確認をお願いします。");
  deepFreeze(session);
  const before = JSON.stringify({model, session});
  assert.ok(review.buildFeedbackMarkdown(model, session));
  assert.equal(JSON.stringify({model, session}), before);
});
