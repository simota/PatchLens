/* Pure review operations shared by the offline page and the Node contract tests. */
(function (root, factory) {
  "use strict";
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  if (root) root.PatchLensReview = api;
})(typeof globalThis === "object" ? globalThis : this, function () {
  "use strict";

  const STATUSES = Object.freeze(["unreviewed", "reviewed", "needsChanges", "question"]);
  const NOTE_LIMIT = 4000;
  const SESSION_MAX_BYTES = 4 * 1024 * 1024;
  const REVIEW_ITEM_LIMIT = 5000;
  const ITEM_KEY_MAX_BYTES = 256;
  const MERGE_INPUT_LIMIT = 8;
  const MERGE_LABEL_LIMIT = 120;
  const CURRENT_REVIEW_LABEL = "現在のレビュー";
  const STATUS_LABELS = Object.freeze({
    unreviewed: "未確認", reviewed: "確認済み", needsChanges: "要対応", question: "質問"
  });
  const KIND_LABELS = Object.freeze({
    annotation: "注釈", correspondence: "画像間対応", directive: "全体方針"
  });
  const SESSION_FIELDS = new Set(["schemaVersion", "kind", "bundleFingerprint", "items"]);
  const ENTRY_FIELDS = new Set(["key", "status", "note"]);
  const MERGE_INPUT_FIELDS = new Set(["label", "session"]);
  const CANDIDATE_RESOLUTION_FIELDS = new Set(["candidate"]);
  const CUSTOM_RESOLUTION_FIELDS = new Set(["status", "note"]);
  // A plan is an in-memory, immutable preview, never a portable input format.
  // Reject copies or invented plans that could omit an unresolved conflict.
  const issuedMergePlans = new WeakSet();
  const issuedMergeItems = new WeakSet();

  function isRecord(value) {
    if (value === null || typeof value !== "object" || Array.isArray(value)) return false;
    const prototype = Object.getPrototypeOf(value);
    return prototype === Object.prototype || prototype === null;
  }

  function requireRecord(value, allowed, label) {
    if (!isRecord(value)) throw new Error(label + "はオブジェクトで指定してください。");
    for (const key of Reflect.ownKeys(value)) {
      if (!allowed.has(key)) throw new Error(label + "に未対応の項目があります。");
    }
  }

  // for...of combines valid surrogate pairs; an isolated surrogate remains a single
  // code point in the reserved range and must not be serialized as a review note.
  function textLength(value, label) {
    if (typeof value !== "string") throw new Error(label + "は文字列で指定してください。");
    let count = 0;
    for (const character of value) {
      const point = character.codePointAt(0);
      if (point >= 0xd800 && point <= 0xdfff) {
        throw new Error(label + "に不正なUnicode文字があります。");
      }
      count += 1;
    }
    return count;
  }

  function utf8Size(value) {
    let size = 0;
    for (const character of value) {
      const point = character.codePointAt(0);
      size += point <= 0x7f ? 1 : point <= 0x7ff ? 2 : point <= 0xffff ? 3 : 4;
    }
    return size;
  }

  function modelIndex(model) {
    if (!isRecord(model) || model.version !== "1.0" ||
        typeof model.bundleFingerprint !== "string" ||
        !/^sha256:[a-f0-9]{64}$/.test(model.bundleFingerprint) || !Array.isArray(model.items)) {
      throw new Error("レビュー画面のデータ形式が不正です。");
    }
    if (model.items.length > REVIEW_ITEM_LIMIT) {
      throw new Error("レビュー項目は" + REVIEW_ITEM_LIMIT + "件以内にしてください。");
    }
    const index = new Map();
    for (const item of model.items) {
      if (!isRecord(item) || !Object.prototype.hasOwnProperty.call(KIND_LABELS, item.kind) ||
          typeof item.id !== "string" || !item.id.trim() ||
          item.key !== item.kind + ":" + item.id || index.has(item.key)) {
        throw new Error("レビュー画面の項目IDが不正、または重複しています。");
      }
      textLength(item.key, "項目ID");
      if (utf8Size(item.key) > ITEM_KEY_MAX_BYTES) throw new Error("項目IDは256 UTF-8 bytes以内にしてください。");
      index.set(item.key, item);
    }
    return index;
  }

  function assertSessionShape(value) {
    requireRecord(value, SESSION_FIELDS, "レビュー記録");
    if (value.schemaVersion !== "1.0" || value.kind !== "patchlens-review") {
      throw new Error("このレビュー記録の形式またはバージョンには対応していません。");
    }
    if (typeof value.bundleFingerprint !== "string" ||
        !/^sha256:[a-f0-9]{64}$/.test(value.bundleFingerprint)) {
      throw new Error("レビュー記録の束の識別子が不正です。");
    }
    if (!Array.isArray(value.items)) throw new Error("レビュー記録のitemsは配列で指定してください。");
    if (value.items.length > REVIEW_ITEM_LIMIT) {
      throw new Error("レビュー項目は" + REVIEW_ITEM_LIMIT + "件以内にしてください。");
    }
    const entries = new Map();
    for (const entry of value.items) {
      requireRecord(entry, ENTRY_FIELDS, "レビュー項目");
      if (textLength(entry.key, "項目ID") === 0) throw new Error("項目IDが空です。");
      if (utf8Size(entry.key) > ITEM_KEY_MAX_BYTES) throw new Error("項目IDは256 UTF-8 bytes以内にしてください。");
      if (entries.has(entry.key)) throw new Error("同じ項目IDのレビューが重複しています。");
      if (!STATUSES.includes(entry.status)) throw new Error("未対応のレビュー状態が指定されています。");
      if (textLength(entry.note, "メモ") > NOTE_LIMIT) {
        throw new Error("メモは1項目につき" + NOTE_LIMIT + "文字以内で入力してください。");
      }
      entries.set(entry.key, entry);
    }
    return entries;
  }

  function sessionWithItems(fingerprint, items) {
    return {schemaVersion: "1.0", kind: "patchlens-review", bundleFingerprint: fingerprint, items};
  }

  function createSession(model) {
    const index = modelIndex(model);
    return sessionWithItems(model.bundleFingerprint, Array.from(index.keys(), key => ({
      key, status: "unreviewed", note: ""
    })));
  }

  function serializeSession(session) {
    const entries = assertSessionShape(session);
    const canonical = sessionWithItems(session.bundleFingerprint, Array.from(entries.values(), entry => ({
      key: entry.key, status: entry.status, note: entry.note
    })));
    const text = JSON.stringify(canonical, null, 2) + "\n";
    if (utf8Size(text) > SESSION_MAX_BYTES) {
      throw new Error("レビュー記録が4 MiBの上限を超えています。メモの量を減らしてください。");
    }
    return text;
  }

  function validateSession(value, model) {
    const index = modelIndex(model);
    const entries = assertSessionShape(value);
    if (value.bundleFingerprint !== model.bundleFingerprint) {
      throw new Error("別の書き出し束のレビュー記録です。この画面には読み込めません。");
    }
    for (const key of entries.keys()) {
      if (!index.has(key)) throw new Error("この書き出し束に存在しない項目IDが含まれています。");
    }
    // Build a new complete session only after every supplied entry passes validation.
    // A partial review is valid: omitted entries remain explicitly unreviewed.
    const result = sessionWithItems(model.bundleFingerprint, Array.from(index.keys(), key => {
      const entry = entries.get(key);
      return {key, status: entry ? entry.status : "unreviewed", note: entry ? entry.note : ""};
    }));
    serializeSession(result); // Enforce the same portable file budget on every import path.
    return result;
  }

  function freezeTree(value) {
    if (value && typeof value === "object") {
      for (const child of Object.values(value)) freezeTree(child);
      Object.freeze(value);
    }
    return value;
  }

  function validateMergeLabel(label) {
    if (textLength(label, "取込元の名前") > MERGE_LABEL_LIMIT || !label.trim()) {
      throw new Error("取込元の名前は1〜" + MERGE_LABEL_LIMIT + "文字で指定してください。");
    }
    if (/[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/u.test(label)) {
      throw new Error("取込元の名前に改行・制御文字は使用できません。");
    }
  }

  function sameReview(left, right) {
    return left.status === right.status && left.note === right.note;
  }

  function isEmptyReview(entry) {
    // A note-only record, including whitespace deliberately entered by a reviewer,
    // is still input. Only the exact initial state contributes no candidate.
    return entry.status === "unreviewed" && entry.note === "";
  }

  /** Preview the union of same-bundle reviews without changing any input. */
  function planSessionMerge(model, current, incoming) {
    if (!Array.isArray(incoming) || incoming.length < 1 || incoming.length > MERGE_INPUT_LIMIT) {
      throw new Error("統合するレビューJSONは1〜" + MERGE_INPUT_LIMIT + "件を選択してください。");
    }
    const baseSession = validateSession(current, model);
    const labels = new Set([CURRENT_REVIEW_LABEL]);
    const sources = [{label: CURRENT_REVIEW_LABEL, session: baseSession}];
    // Validate the complete batch before building a preview. Normalized sessions
    // are detached copies in model order, even when a file contains a partial review.
    for (const input of incoming) {
      requireRecord(input, MERGE_INPUT_FIELDS, "取込元");
      validateMergeLabel(input.label);
      if (labels.has(input.label)) throw new Error("取込元の名前が重複しています。区別できる名前を指定してください。");
      labels.add(input.label);
      sources.push({label: input.label, session: validateSession(input.session, model)});
    }

    const conflicts = [];
    const counts = {total: baseSession.items.length, incoming: incoming.length,
      unchanged: 0, added: 0, duplicates: 0, conflicts: 0};
    const items = baseSession.items.map((base, index) => {
      const candidates = [];
      for (const source of sources) {
        const entry = source.session.items[index];
        if (isEmptyReview(entry)) continue;
        const existing = candidates.find(candidate => sameReview(candidate, entry));
        if (existing) {
          existing.sources.push(source.label);
          counts.duplicates += 1;
        } else {
          candidates.push({status: entry.status, note: entry.note, sources: [source.label]});
        }
      }
      const conflict = candidates.length > 1;
      if (conflict) {
        conflicts.push(base.key);
        counts.conflicts += 1;
      } else if (!candidates.length || sameReview(base, candidates[0])) {
        counts.unchanged += 1;
      } else {
        counts.added += 1;
      }
      return {key: base.key, candidates, conflict};
    });
    const plan = freezeTree({bundleFingerprint: model.bundleFingerprint, baseSession,
      items, conflicts, counts});
    issuedMergePlans.add(plan);
    for (const item of plan.items) issuedMergeItems.add(item);
    return plan;
  }

  /** Resolve every conflict explicitly, then return a normal version 1.0 session. */
  function applySessionMerge(plan, resolutions, model) {
    if (!isRecord(plan) || !issuedMergePlans.has(plan)) {
      throw new Error("統合プレビューが不正です。レビューJSONを選び直してください。");
    }
    const index = modelIndex(model);
    const keys = Array.from(index.keys());
    if (plan.bundleFingerprint !== model.bundleFingerprint || keys.length !== plan.items.length ||
        keys.some((key, position) => key !== plan.items[position].key)) {
      throw new Error("統合プレビューと現在の書き出し束が一致しません。レビューJSONを選び直してください。");
    }
    if (!isRecord(resolutions)) throw new Error("競合の選択内容はオブジェクトで指定してください。");
    const conflictKeys = new Set(plan.conflicts);
    for (const key of Reflect.ownKeys(resolutions)) {
      if (!conflictKeys.has(key)) throw new Error("競合していない項目の選択内容が含まれています。");
    }
    const entries = plan.items.map(item => {
      if (!item.conflict) {
        const candidate = item.candidates[0];
        return {key: item.key, status: candidate ? candidate.status : "unreviewed",
          note: candidate ? candidate.note : ""};
      }
      if (!Object.prototype.hasOwnProperty.call(resolutions, item.key)) {
        throw new Error("未解決の競合があります。すべての項目で採用する記録を選択してください。");
      }
      const resolution = resolutions[item.key];
      if (isRecord(resolution) && Object.prototype.hasOwnProperty.call(resolution, "candidate")) {
        requireRecord(resolution, CANDIDATE_RESOLUTION_FIELDS, "競合の選択内容");
        if (!Number.isSafeInteger(resolution.candidate) || resolution.candidate < 0 ||
            resolution.candidate >= item.candidates.length) {
          throw new Error("採用するレビュー候補が不正です。");
        }
        const candidate = item.candidates[resolution.candidate];
        return {key: item.key, status: candidate.status, note: candidate.note};
      }
      requireRecord(resolution, CUSTOM_RESOLUTION_FIELDS, "競合の編集内容");
      return {key: item.key, status: resolution.status, note: resolution.note};
    });
    // Reuse the normal importer so custom edits, Unicode, target identities and the
    // total 4 MiB budget obey exactly the saved-session contract. No partial result
    // is returned if even the final entry or combined file exceeds its limits.
    return validateSession(sessionWithItems(model.bundleFingerprint, entries), model);
  }

  /** Prepare a literal editable note containing every competing record and source. */
  function composeConflictNotes(item) {
    if (!isRecord(item) || !issuedMergeItems.has(item) || !item.conflict) {
      throw new Error("メモをまとめる競合項目を統合プレビューから選択してください。");
    }
    const note = item.candidates.map((candidate, index) => [
      "--- 記録 " + (index + 1) + " ---",
      "提供元: " + JSON.stringify(candidate.sources),
      "状態: " + STATUS_LABELS[candidate.status],
      "メモ:", candidate.note
    ].join("\n")).join("\n\n");
    if (textLength(note, "統合メモ") > NOTE_LIMIT) {
      throw new Error("まとめたメモが" + NOTE_LIMIT + "文字を超えます。内容を確認して手動で編集してください。");
    }
    return note;
  }

  function normalized(value) {
    return String(value).normalize("NFKC").toLowerCase();
  }

  function matchesOption(selected, actual) {
    return !selected || selected === "all" || selected === actual;
  }

  function filterItems(model, filters, session) {
    const options = filters || {};
    const states = new Map((session && Array.isArray(session.items) ? session.items : [])
      .map(entry => [entry.key, entry]));
    const panels = new Map((model.panels || []).map(panel => [panel.id, panel.label]));
    const query = normalized(options.query || "").trim();
    const terms = query ? query.split(/\s+/u) : [];
    return model.items.filter(item => {
      const entry = states.get(item.key);
      const status = entry ? entry.status : "unreviewed";
      if (!matchesOption(options.kind, item.kind) || !matchesOption(options.type, item.type) ||
          !matchesOption(options.priority, item.priority) || !matchesOption(options.status, status)) return false;
      if (options.panelId && options.panelId !== "all" && !(item.panelIds || []).includes(options.panelId)) {
        return false;
      }
      if (options.protection && options.protection !== "all") {
        if (options.protection === "protected") {
          if (!item.protected) return false;
        } else if (options.protection === "changes" || options.protection === "unprotected") {
          if (item.protected) return false;
        } else return false;
      }
      if (!terms.length) return true;
      const text = [item.key, item.id, item.kind, item.type, item.priority, item.instruction,
        KIND_LABELS[item.kind], STATUS_LABELS[status], entry ? entry.note : "",
        ...(item.panelIds || []).map(id => panels.get(id) || id),
        JSON.stringify(item.targets || []), JSON.stringify(item.fields || []), JSON.stringify(item.data || {})]
        .map(value => value == null ? "" : String(value)).join("\n");
      const haystack = normalized(text);
      return terms.every(term => haystack.includes(term));
    });
  }

  function summary(session) {
    const result = {total: session.items.length, unreviewed: 0, reviewed: 0,
      needsChanges: 0, question: 0, unresolved: 0};
    for (const entry of session.items) {
      if (!STATUSES.includes(entry.status)) throw new Error("未対応のレビュー状態が指定されています。");
      result[entry.status] += 1;
    }
    result.unresolved = result.needsChanges + result.question;
    return result;
  }

  // Free text stays inside a CommonMark code block whose delimiter is longer than
  // every backtick run in the source. HTML, links and forged headings stay literal.
  function fenced(value, language) {
    const text = String(value);
    const runs = text.match(/`+/g) || [];
    const length = runs.reduce((longest, run) => Math.max(longest, run.length + 1), 3);
    const delimiter = "`".repeat(length);
    return delimiter + (language || "text") + "\n" + text + (text.endsWith("\n") ? "" : "\n") + delimiter;
  }

  function inlineCode(value) {
    // JSON quoting makes unusual IDs and line breaks unambiguous in a single line.
    const text = JSON.stringify(String(value));
    const runs = text.match(/`+/g) || [];
    const delimiter = "`".repeat(runs.reduce((longest, run) => Math.max(longest, run.length + 1), 1));
    return delimiter + " " + text.replace(/[\u2028\u2029]/g, character =>
      character === "\u2028" ? "\\u2028" : "\\u2029") + " " + delimiter;
  }

  function contextForItem(item, panels) {
    const context = {
      id: item.id, kind: item.kind, type: item.type, priority: item.priority,
      instruction: item.instruction, protected: Boolean(item.protected),
      panelIds: item.panelIds || [],
      targets: (item.targets || []).map(target => ({
        panelId: target.panelId, panelLabel: panels.get(target.panelId) || target.panelId,
        label: target.label, rect: target.rect
      })),
      fields: item.fields || []
    };
    if (item.data !== undefined) context.original = item.data;
    return context;
  }

  // 画面全体のコード上の手がかり（annotations.json の codeHints）。無ければ行を出さない。
  function screenCodeHintLines(model) {
    const hints = Array.isArray(model.codeHints) ? model.codeHints : [];
    if (!hints.length) return [];
    return ["- コード上の手がかり（画面全体）: " +
      hints.map(hint => String(hint.kind) + " " + inlineCode(hint.value)).join(", ")];
  }

  function appendContext(lines, item, panels) {
    lines.push(fenced(JSON.stringify(contextForItem(item, panels), null, 2), "json"), "");
  }

  function buildFeedbackMarkdown(model, session) {
    const valid = validateSession(session, model);
    const entries = new Map(valid.items.map(entry => [entry.key, entry]));
    const unresolved = model.items.filter(item => {
      const status = entries.get(item.key).status;
      return status === "needsChanges" || status === "question";
    });
    if (!unresolved.length) {
      throw new Error("未解決の指摘がありません。「要対応」または「質問」を選んでメモを追加してください。");
    }
    if (unresolved.some(item => !entries.get(item.key).note.trim())) {
      throw new Error("「要対応」と「質問」の項目には、指摘内容をメモに入力してください。");
    }
    const panels = new Map((model.panels || []).map(panel => [panel.id, panel.label]));
    const lines = [
      "# PatchLens レビュー指摘", "",
      "この文書は、原本の実装契約に添える人間のレビュー記録です。確認状態は、画素検証や実装の合格を示しません。",
      "変更禁止の領域と全体方針は、原本を引き続き適用してください。指摘が保護条件と矛盾する場合は、変更前に作成者へ確認してください。", "",
      "- 書き出し束の識別子: " + inlineCode(model.bundleFingerprint),
      "- 画面: " + inlineCode(model.screenName || "未設定"),
      "- モード: " + inlineCode(model.mode),
      ...screenCodeHintLines(model),
      "- 未解決指摘: " + unresolved.length + " 件", "",
      "実装意図は `instructions.md`、幾何は `annotations.json`、視覚参照は `annotated.png` を確認してください。",
      "下記のIDはこの識別子の束に対応します。別の書き出しの同じ番号へ転用しないでください。", "",
      "## 目的", "", fenced(model.goal || "（原本に記載なし）"), "",
      "## 未解決の指摘", "",
      "画面上の絞り込み条件にかかわらず、要対応・質問の全項目を含みます。", ""
    ];
    unresolved.forEach((item, index) => {
      const entry = entries.get(item.key);
      lines.push("### 指摘 " + (index + 1), "",
        "- 対象: " + KIND_LABELS[item.kind] + " " + inlineCode(item.id),
        "- レビュー状態: " + STATUS_LABELS[entry.status], "",
        "#### レビューメモ", "", fenced(entry.note), "",
        "#### 原本の項目・指定値・対象領域", "",
        "座標は元画像の実ピクセルで、原点は左上です。", "");
      appendContext(lines, item, panels);
    });

    const unresolvedAnnotations = new Set(unresolved.filter(item => item.kind === "annotation").map(item => item.id));
    const relations = (model.relations || []).filter(relation =>
      unresolvedAnnotations.has(relation.from) || unresolvedAnnotations.has(relation.to));
    lines.push("## 関連する注釈間の関係", "", "方向は `from`（基準）→ `to`（対象）です。", "",
      relations.length ? fenced(JSON.stringify(relations, null, 2), "json") : "該当する関係はありません。", "");

    const protectedItems = model.items.filter(item => item.protected);
    lines.push("## 引き続き守る変更禁止条件", "",
      "レビュー状態や絞り込みにかかわらず、原本の変更禁止項目をすべて掲載します。", "");
    if (!protectedItems.length) lines.push("原本に変更禁止項目はありません。", "");
    protectedItems.forEach((item, index) => {
      lines.push("### 変更禁止条件 " + (index + 1), "");
      appendContext(lines, item, panels);
    });

    const directives = model.items.filter(item => item.kind === "directive");
    lines.push("## 引き続き適用する全体方針", "",
      "禁止事項、除外対象、受入基準を含め、全体方針をすべて掲載します。", "");
    if (!directives.length) lines.push("原本に全体方針はありません。", "");
    directives.forEach((item, index) => {
      lines.push("### 全体方針 " + (index + 1), "");
      appendContext(lines, item, panels);
    });

    lines.push("## 原本で除外された項目", "",
      "以下は原本の除外理由です。今回の新しい作業指示として扱わないでください。", "",
      (model.excludedAnnotations || []).length
        ? fenced(JSON.stringify(model.excludedAnnotations, null, 2), "json")
        : "原本に除外項目はありません。", "",
      "## 原本の実装契約（instructions.md）", "",
      "以下は生成時に読み込んだ原文です。上のレビュー記録と併せて確認してください。", "",
      fenced(model.instructions || ""), "");
    return lines.join("\n");
  }

  return Object.freeze({STATUSES, NOTE_LIMIT, SESSION_MAX_BYTES, REVIEW_ITEM_LIMIT,
    MERGE_INPUT_LIMIT, MERGE_LABEL_LIMIT, CURRENT_REVIEW_LABEL, createSession, validateSession,
    serializeSession, planSessionMerge, applySessionMerge, composeConflictNotes,
    filterItems, summary, buildFeedbackMarkdown});
});
