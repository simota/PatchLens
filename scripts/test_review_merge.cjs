"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const review = require("./review_assets/review_core.js");

const fingerprint = "sha256:" + "d".repeat(64);

function modelFixture(mode = "variants") {
  const item = (kind, id, instruction, extra = {}) => ({
    kind, id, key: kind + ":" + id, type: "layout", priority: "medium", instruction,
    protected: false, panelIds: [], targets: [], fields: [], data: {id, instruction}, ...extra
  });
  return {
    version: "1.0", bundleFingerprint: fingerprint, mode, screenName: "設定画面",
    goal: "修正依頼をまとめる", instructions: "# Original contract\nKeep the legal notice unchanged.\n",
    panels: [], relations: [], excludedAnnotations: [],
    items: [
      item("annotation", "A1", "主ボタンを入力欄にそろえる"),
      item("annotation", "A2", "法務表記を変更しない", {
        protected: true, type: "constraint", data: {id: "A2", doNotChange: true}
      }),
      item("annotation", "A3", "補足文の余白を広げる"),
      item("correspondence", "C1", "基準画像のアイコンに合わせる"),
      item("directive", "D1", "キーボード操作を維持する", {
        data: {id: "D1", doNot: ["フォーカス表示を消さない"], acceptanceCriteria: ["Tabで移動できる"]}
      })
    ]
  };
}

function partial(model, items) {
  return {schemaVersion: "1.0", kind: "patchlens-review", bundleFingerprint: model.bundleFingerprint, items};
}

function entry(key, status, note = "") { return {key, status, note}; }
function source(label, session) { return {label, session}; }
function state(session, key) { return session.items.find(item => item.key === key); }
function clone(value) { return JSON.parse(JSON.stringify(value)); }
function deepFreeze(value) {
  if (value && typeof value === "object") {
    for (const child of Object.values(value)) deepFreeze(child);
    Object.freeze(value);
  }
  return value;
}

test("disjoint partial reviews merge in model order and retain the current notes", () => {
  const model = deepFreeze(modelFixture());
  const current = deepFreeze(partial(model, [entry("annotation:A2", "reviewed", "保護条件を確認")]));
  const incoming = deepFreeze([
    source("1: design.json", partial(model, [entry("directive:D1", "question", "フォーカス色を確認") ])),
    source("2: implementation.json", partial(model, [entry("annotation:A1", "needsChanges", "左端がずれています")]))
  ]);
  const plan = review.planSessionMerge(model, current, incoming);
  assert.deepEqual(plan.conflicts, []);
  assert.deepEqual(plan.counts, {total: 5, incoming: 2, unchanged: 3, added: 2, duplicates: 0, conflicts: 0});
  const result = review.applySessionMerge(plan, {}, model);
  assert.deepEqual(result.items.map(item => item.key), model.items.map(item => item.key));
  assert.deepEqual(state(result, "annotation:A2"), current.items[0]);
  assert.equal(state(result, "directive:D1").note, "フォーカス色を確認");
  assert.equal(state(result, "annotation:A1").status, "needsChanges");
  assert.deepEqual(state(result, "annotation:A3"), entry("annotation:A3", "unreviewed"));
  result.items[1].note = "統合後の追記";
  assert.equal(current.items[0].note, "保護条件を確認");
  assert.equal(plan.baseSession.items[1].note, "保護条件を確認");
});

test("only the exact initial state is ignored; status-only and note-only records remain meaningful", () => {
  const model = modelFixture();
  const current = review.createSession(model);
  const incoming = partial(model, [
    entry("annotation:A1", "reviewed"),
    entry("annotation:A2", "unreviewed", "まだ状態は決めていません"),
    entry("annotation:A3", "unreviewed", " \n ")
  ]);
  const plan = review.planSessionMerge(model, current, [source("確認途中.json", incoming)]);
  assert.equal(plan.counts.added, 3);
  assert.equal(plan.items[3].candidates.length, 0);
  const result = review.applySessionMerge(plan, {}, model);
  for (const record of incoming.items) assert.deepEqual(state(result, record.key), record);
});

test("exact status and note duplicates collapse to one choice while every source remains visible", () => {
  const model = modelFixture();
  const record = entry("annotation:A1", "needsChanges", "改行と絵文字\n😀を保持");
  const current = partial(model, [record]);
  const plan = review.planSessionMerge(model, current, [
    source("一人目.json", partial(model, [clone(record)])),
    source("二人目.json", partial(model, [clone(record)]))
  ]);
  assert.deepEqual(plan.items[0].candidates, [{status: record.status, note: record.note,
    sources: [review.CURRENT_REVIEW_LABEL, "一人目.json", "二人目.json"]}]);
  assert.equal(plan.counts.duplicates, 2);
  assert.equal(plan.counts.conflicts, 0);
  assert.equal(plan.counts.unchanged, 5);
  assert.deepEqual(state(review.applySessionMerge(plan, {}, model), record.key), record);
});

test("different states, different notes, and note-only differences all require an explicit choice", () => {
  const model = modelFixture();
  const current = partial(model, [
    entry("annotation:A1", "reviewed", "同じメモ"),
    entry("annotation:A2", "question", "一つ目の質問"),
    entry("annotation:A3", "unreviewed", "進行中のメモ")
  ]);
  const incoming = partial(model, [
    entry("annotation:A1", "needsChanges", "同じメモ"),
    entry("annotation:A2", "question", "別の質問"),
    entry("annotation:A3", "unreviewed", "別の進行メモ")
  ]);
  const before = JSON.stringify([current, incoming]);
  const plan = review.planSessionMerge(model, current, [source("追加レビュー.json", incoming)]);
  assert.deepEqual(plan.conflicts, ["annotation:A1", "annotation:A2", "annotation:A3"]);
  assert.throws(() => review.applySessionMerge(plan, {}, model), /未解決/);
  assert.throws(() => review.applySessionMerge(plan, {"annotation:A1": {candidate: 1}}, model), /未解決/);
  const result = review.applySessionMerge(plan, {
    "annotation:A1": {candidate: 1}, "annotation:A2": {candidate: 0},
    "annotation:A3": {status: "question", note: "両方の観点を確認します"}
  }, model);
  assert.equal(state(result, "annotation:A1").status, "needsChanges");
  assert.equal(state(result, "annotation:A2").note, "一つ目の質問");
  assert.equal(state(result, "annotation:A3").note, "両方の観点を確認します");
  assert.equal(JSON.stringify([current, incoming]), before);
});

test("conflicting incoming reviewers also need resolution when the current review is empty", () => {
  const model = modelFixture();
  const plan = review.planSessionMerge(model, review.createSession(model), [
    source("レビュー1", partial(model, [entry("annotation:A1", "reviewed")])),
    source("レビュー2", partial(model, [entry("annotation:A1", "question", "幅が不足していませんか？")])),
    source("レビュー3", partial(model, [entry("annotation:A1", "reviewed")]))
  ]);
  assert.deepEqual(plan.conflicts, ["annotation:A1"]);
  assert.deepEqual(plan.items[0].candidates[0].sources, ["レビュー1", "レビュー3"]);
  assert.equal(plan.counts.duplicates, 1);
  assert.equal(plan.counts.added, 0);
  const result = review.applySessionMerge(plan, {"annotation:A1": {candidate: 1}}, model);
  assert.equal(state(result, "annotation:A1").status, "question");
});

test("Unicode notes are compared exactly without trimming or normalizing away review evidence", () => {
  const model = modelFixture();
  const plan = review.planSessionMerge(model, partial(model, [entry("annotation:A1", "question", "é")]), [
    source("違う表記", partial(model, [entry("annotation:A1", "question", "e\u0301")])),
    source("末尾の空白", partial(model, [entry("annotation:A1", "question", "é ")]))
  ]);
  assert.equal(plan.items[0].candidates.length, 3);
  assert.equal(plan.counts.conflicts, 1);
});

test("all input files validate before a plan is returned and source data stays unchanged on failure", () => {
  const model = modelFixture();
  const current = review.createSession(model);
  const good = partial(model, [entry("annotation:A1", "needsChanges", "有効な指摘")]);
  const invalid = [
    {...good, bundleFingerprint: "sha256:" + "e".repeat(64)},
    partial(model, [entry("annotation:missing", "reviewed")]),
    partial(model, [entry("annotation:A1", "reviewed"), entry("annotation:A1", "question", "重複")]),
    partial(model, [entry("annotation:A1", "satisfied")]),
    partial(model, [entry("annotation:A1", "question", "\ud800")]),
    partial(model, [entry("annotation:A1", "question", "あ".repeat(review.NOTE_LIMIT + 1))]),
    {...good, schemaVersion: "2.0"},
    {...good, extra: true},
    partial(model, [{...entry("annotation:A1", "reviewed"), unknown: 1}])
  ];
  for (const bad of invalid) {
    const sources = [source("有効.json", good), source("不正.json", bad)];
    const before = JSON.stringify([current, sources]);
    assert.throws(() => review.planSessionMerge(model, current, sources));
    assert.equal(JSON.stringify([current, sources]), before);
  }
  assert.throws(() => review.planSessionMerge(model, invalid[0], [source("有効.json", good)]), /別の書き出し束/);
});

test("merge inputs are bounded and labels are unambiguous without limiting Japanese filenames", () => {
  const model = modelFixture();
  const current = review.createSession(model);
  const valid = source("日本語のレビュー.json", current);
  for (const inputs of [null, {}, [], new Array(review.MERGE_INPUT_LIMIT + 1).fill(valid),
    [null], [{label: "test"}], [{...valid, unexpected: 1}]]) {
    assert.throws(() => review.planSessionMerge(model, current, inputs));
  }
  for (const label of ["", " \t", 42, "x\ny", "x\u0000y", "x\u202ey", "x\u2028y", "\ud800",
    "あ".repeat(review.MERGE_LABEL_LIMIT + 1), review.CURRENT_REVIEW_LABEL]) {
    assert.throws(() => review.planSessionMerge(model, current, [source(label, current)]));
  }
  assert.throws(() => review.planSessionMerge(model, current, [valid, valid]), /重複/);
  const inputs = Array.from({length: review.MERGE_INPUT_LIMIT}, (_, index) => source(index + ": review.json", current));
  const plan = review.planSessionMerge(model, current, inputs);
  assert.equal(plan.counts.incoming, review.MERGE_INPUT_LIMIT);
  assert.equal(plan.counts.unchanged, model.items.length);
  assert.equal(review.planSessionMerge(model, current, [source("😀".repeat(review.MERGE_LABEL_LIMIT), current)])
    .counts.incoming, 1);
});

test("5000 items and 256-byte identity keys obey the same generation and merge limits", () => {
  const model = modelFixture();
  const base = model.items[0];
  model.items = Array.from({length: review.REVIEW_ITEM_LIMIT}, (_, index) => ({...base,
    id: "A" + index, key: "annotation:A" + index}));
  const current = review.createSession(model);
  const plan = review.planSessionMerge(model, current, [source("空の記録", partial(model, []))]);
  assert.equal(review.applySessionMerge(plan, {}, model).items.length, 5000);
  const tooMany = {...model, items: [...model.items, {...base, id: "overflow", key: "annotation:overflow"}]};
  assert.throws(() => review.createSession(tooMany), /5000/);
  assert.throws(() => review.planSessionMerge(model, current, [source("過大", {
    ...current, items: [...current.items, entry("annotation:overflow", "reviewed")]
  })]), /5000/);

  const id = "あ".repeat(81) + "ab";
  model.items = [{...base, id, key: "annotation:" + id}];
  assert.equal(Buffer.byteLength(model.items[0].key), 256);
  const boundary = review.createSession(model);
  assert.equal(review.planSessionMerge(model, boundary, [source("boundary", boundary)]).items.length, 1);
  model.items[0].id += "x";
  model.items[0].key += "x";
  assert.throws(() => review.createSession(model), /256/);
});

test("over-limit individual review files are rejected even when their notes would all duplicate", () => {
  const model = modelFixture();
  const base = model.items[0];
  model.items = Array.from({length: 350}, (_, index) => ({...base,
    id: "A" + index, key: "annotation:A" + index}));
  const current = review.createSession(model);
  const large = clone(current);
  large.items.forEach(item => { item.note = "あ".repeat(review.NOTE_LIMIT); });
  assert.throws(() => review.planSessionMerge(model, current, [source("too-large", large)]), /4 MiB/);
});

test("a union exceeding 4 MiB fails atomically even when every incoming file fits", () => {
  const model = modelFixture();
  const base = model.items[0];
  model.items = Array.from({length: 600}, (_, index) => ({...base,
    id: "A" + index, key: "annotation:A" + index}));
  const current = review.createSession(model);
  const incoming = review.createSession(model);
  current.items.slice(0, 300).forEach(item => { item.note = "あ".repeat(review.NOTE_LIMIT); });
  incoming.items.slice(300).forEach(item => { item.note = "い".repeat(review.NOTE_LIMIT); });
  assert.ok(Buffer.byteLength(review.serializeSession(current)) <= review.SESSION_MAX_BYTES);
  assert.ok(Buffer.byteLength(review.serializeSession(incoming)) <= review.SESSION_MAX_BYTES);
  const before = JSON.stringify([current, incoming]);
  const plan = review.planSessionMerge(model, current, [source("残りの指摘", incoming)]);
  assert.equal(plan.conflicts.length, 0);
  assert.throws(() => review.applySessionMerge(plan, {}, model), /4 MiB/);
  assert.equal(JSON.stringify([current, incoming]), before);
});

test("plans are immutable and cannot be forged, cloned, reordered, or applied to another bundle", () => {
  const model = modelFixture();
  const current = partial(model, [entry("annotation:A1", "reviewed")]);
  const plan = review.planSessionMerge(model, current, [source("新しい意見", partial(model,
    [entry("annotation:A1", "question", "再確認をお願いします")]))]);
  assert.ok(Object.isFrozen(plan));
  assert.ok(Object.isFrozen(plan.baseSession.items[0]));
  assert.ok(Object.isFrozen(plan.items[0].candidates[0].sources));
  assert.throws(() => { plan.items[0].conflict = false; }, TypeError);
  assert.throws(() => { plan.conflicts.length = 0; }, TypeError);
  const selection = {"annotation:A1": {candidate: 1}};
  assert.throws(() => review.applySessionMerge(clone(plan), selection, model), /プレビューが不正/);
  assert.throws(() => review.applySessionMerge({...plan, conflicts: []}, {}, model), /プレビューが不正/);
  assert.throws(() => review.applySessionMerge(plan, selection,
    {...model, bundleFingerprint: "sha256:" + "f".repeat(64)}), /一致しません/);
  assert.throws(() => review.applySessionMerge(plan, selection, {...model, items: [...model.items].reverse()}), /一致しません/);
  const sameSizeDifferentKeys = clone(model);
  sameSizeDifferentKeys.items[0].id = "different";
  sameSizeDifferentKeys.items[0].key = "annotation:different";
  assert.throws(() => review.applySessionMerge(plan, selection, sameSizeDifferentKeys), /一致しません/);
  current.items[0].note = "プレビュー後の元オブジェクトの編集";
  assert.equal(plan.baseSession.items[0].note, "");
  assert.equal(review.applySessionMerge(plan, selection, model).items[0].note, "再確認をお願いします");
});

test("every resolution is validated; unexpected keys and malformed candidate or custom choices fail", () => {
  const model = modelFixture();
  const plan = review.planSessionMerge(model, partial(model, [entry("annotation:A1", "reviewed")]), [
    source("質問", partial(model, [entry("annotation:A1", "question", "対象を確認")]))
  ]);
  for (const resolution of [null, [], {}, {candidate: -1}, {candidate: 2}, {candidate: 0.5},
    {candidate: "0"}, {candidate: NaN}, {candidate: Infinity}, {candidate: 0, note: "上書き"},
    {status: "satisfied", note: ""}, {status: "question"}, {status: "question", note: false},
    {status: "question", note: "\udfff"}, {status: "question", note: "😀".repeat(4001)},
    {status: "question", note: "有効", extra: 1}]) {
    assert.throws(() => review.applySessionMerge(plan, {"annotation:A1": resolution}, model));
  }
  for (const resolutions of [null, [], "", {"annotation:A1": {candidate: 0}, "annotation:A2": {candidate: 0}},
    JSON.parse('{"__proto__":{"candidate":0},"annotation:A1":{"candidate":0}}')]) {
    assert.throws(() => review.applySessionMerge(plan, resolutions, model));
  }
  const custom = {"annotation:A1": {status: "question", note: "😀".repeat(review.NOTE_LIMIT)}};
  assert.equal(state(review.applySessionMerge(plan, custom, model), "annotation:A1").note, custom["annotation:A1"].note);
  const reset = review.applySessionMerge(plan, {"annotation:A1": {status: "unreviewed", note: ""}}, model);
  assert.deepEqual(state(reset, "annotation:A1"), entry("annotation:A1", "unreviewed"));
});

test("all item kinds and prototype-named IDs remain distinct through merge and conflict resolution", () => {
  const model = modelFixture();
  model.items = ["annotation", "correspondence", "directive"].map(kind => ({
    kind, id: "__proto__", key: kind + ":__proto__"
  }));
  const current = partial(model, model.items.map(item => entry(item.key, "reviewed")));
  const incoming = partial(model, model.items.map(item => entry(item.key, "question", item.kind + "の質問")));
  const plan = review.planSessionMerge(model, current, [source("別担当", incoming)]);
  const resolutions = Object.create(null);
  plan.conflicts.forEach(key => { resolutions[key] = {candidate: 1}; });
  const result = review.applySessionMerge(plan, resolutions, model);
  assert.deepEqual(result.items, incoming.items);
  assert.equal({}.polluted, undefined);
});

test("combining notes retains every source, status and exact note as editable literal text", () => {
  const model = modelFixture();
  const leftNote = "余白を確認\n```html\n</script><img src=x onerror=alert(1)>\n```";
  const rightNote = "両方の画像\n\"引用\"と😀を確認";
  const plan = review.planSessionMerge(model, partial(model, [entry("annotation:A1", "needsChanges", leftNote)]), [
    source('質問".json', partial(model, [entry("annotation:A1", "question", rightNote)])),
    source("再確認.json", partial(model, [entry("annotation:A1", "reviewed")]))
  ]);
  const note = review.composeConflictNotes(plan.items[0]);
  assert.ok(note.includes(leftNote));
  assert.ok(note.includes(rightNote));
  assert.ok(note.includes(JSON.stringify(['質問".json'])));
  assert.ok(note.includes(review.CURRENT_REVIEW_LABEL));
  assert.match(note, /状態: 要対応/);
  assert.match(note, /状態: 質問/);
  assert.match(note, /状態: 確認済み/);
  assert.equal((note.match(/^--- 記録 [123] ---$/gm) || []).length, 3);
  const result = review.applySessionMerge(plan, {"annotation:A1": {status: "needsChanges", note}}, model);
  const markdown = review.buildFeedbackMarkdown(model, result);
  assert.ok(markdown.includes(note));
  assert.match(markdown, /````text\n--- 記録 1 ---/);
  assert.throws(() => review.composeConflictNotes(clone(plan.items[0])), /プレビュー/);
  assert.throws(() => review.composeConflictNotes(plan.items[1]), /競合項目/);
});

test("oversized combined notes fail without truncating or discarding either review", () => {
  const model = modelFixture();
  const left = partial(model, [entry("annotation:A1", "needsChanges", "あ".repeat(2100))]);
  const right = partial(model, [entry("annotation:A1", "question", "い".repeat(2100))]);
  const plan = review.planSessionMerge(model, left, [source("追加", right)]);
  const before = JSON.stringify(plan);
  assert.throws(() => review.composeConflictNotes(plan.items[0]), /4000文字/);
  assert.equal(JSON.stringify(plan), before);
  assert.equal(left.items[0].note.length, 2100);
  assert.equal(right.items[0].note.length, 2100);
  assert.equal(review.applySessionMerge(plan, {"annotation:A1": {candidate: 1}}, model).items[0].note.length, 2100);
});

test("empty projects and all-empty incoming reviews produce a valid unchanged session", () => {
  const model = {...modelFixture(), items: []};
  const current = review.createSession(model);
  const plan = review.planSessionMerge(model, current, [source("空の記録", current)]);
  assert.deepEqual(plan.counts, {total: 0, incoming: 1, unchanged: 0, added: 0, duplicates: 0, conflicts: 0});
  assert.deepEqual(review.applySessionMerge(plan, {}, model), current);
  assert.equal(review.serializeSession(review.applySessionMerge(plan, {}, model)), review.serializeSession(current));
});

for (const mode of ["single", "beforeAfter", "variants"]) {
  test(mode + ": merge, resolve, save, resume and return feedback without changing the original contract", () => {
    const model = deepFreeze(modelFixture(mode));
    const current = partial(model, [entry("annotation:A1", "needsChanges", "まだ左端がずれています")]);
    const incoming = [
      source("design.json", partial(model, [entry("annotation:A1", "question", "基準線を確認してください"),
        entry("directive:D1", "reviewed", "キーボード操作を確認しました")])),
      source("development.json", partial(model, [entry("correspondence:C1", "needsChanges", "アイコンが一致しません"),
        entry("annotation:A2", "reviewed", "保護された法務表記を確認しました")]))
    ];
    const plan = review.planSessionMerge(model, current, incoming);
    const combinedNote = review.composeConflictNotes(plan.items[0]);
    const merged = review.applySessionMerge(plan, {"annotation:A1": {status: "needsChanges", note: combinedNote}}, model);
    const serialized = review.serializeSession(merged);
    const restored = review.validateSession(JSON.parse(serialized), model);
    assert.deepEqual(restored, merged);
    assert.equal(JSON.parse(serialized).schemaVersion, "1.0");
    assert.deepEqual(Object.keys(JSON.parse(serialized)).sort(), ["bundleFingerprint", "items", "kind", "schemaVersion"]);
    assert.deepEqual(review.summary(restored), {total: 5, unreviewed: 1, reviewed: 2,
      needsChanges: 2, question: 0, unresolved: 2});
    const filtered = review.filterItems(model, {kind: "directive"}, restored);
    assert.equal(filtered.length, 1);
    const markdown = review.buildFeedbackMarkdown(model, restored);
    for (const text of ["まだ左端がずれています", "基準線を確認してください", "アイコンが一致しません",
      "法務表記を変更しない", "フォーカス表示を消さない", "Tabで移動できる", "Original contract", model.instructions]) {
      assert.ok(markdown.includes(text), "feedback must preserve " + text);
    }
    assert.match(markdown, /未解決指摘: 2 件/);
    assert.match(markdown, /"protected": true/);
    assert.deepEqual(model.items[1].data, {id: "A2", doNotChange: true});
  });
}
