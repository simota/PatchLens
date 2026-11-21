/* UI for the generated, self-contained review page. No data leaves this page. */
(function () {
  "use strict";

  function start() {
    const core = window.PatchLensReview;
    if (!core) throw new Error("レビュー用の処理を読み込めませんでした。");
    const model = JSON.parse(document.getElementById("review-data").textContent);
    let session = core.createSession(model);
    let entries = new Map(session.items.map(entry => [entry.key, entry]));
    const items = new Map(model.items.map(item => [item.key, item]));
    const panels = new Map(model.panels.map(panel => [panel.id, panel]));
    const statusLabels = {unreviewed: "未確認", reviewed: "確認済み", needsChanges: "要対応", question: "質問"};
    const kindLabels = {annotation: "注釈", correspondence: "画像間の対応", directive: "全体方針"};
    const typeLabels = {layout: "配置", spacing: "余白", copy: "文言", style: "見た目", move: "移動",
      resize: "サイズ", add: "追加", remove: "削除", replace: "置き換え", constraint: "変更禁止",
      behavior: "動作", note: "補足"};
    const priorityLabels = {high: "高", medium: "中", low: "低"};
    const modeLabels = {single: "単一画像", beforeAfter: "Before / After", variants: "複数の版"};
    const svgNS = "http://www.w3.org/2000/svg";
    const pageSize = 60;
    const filterIds = {query: "search-input", kind: "kind-filter", type: "type-filter",
      priority: "priority-filter", panelId: "panel-filter", status: "status-filter", protection: "protection-filter"};
    let selectedKey = model.items.length ? model.items[0].key : null;
    let selectedPanel = "overview";
    let zoomToTarget = false;
    let dirty = false;
    let revision = 0;
    let limit = pageSize;
    let filtered = [];
    let listTimer;
    let validationTimer;
    let saveProblem = "";
    let savedDescription = "レビューはJSONに保存して再開できます。";
    let mergePlan = null;
    let mergeRevision = 0;
    let mergeIndex = new Map();
    let mergeResolutions = Object.create(null);
    let mergeDrafts = new Map();
    let mergePosition = 0;
    let mergeAutoItems = [];
    let mergeAutoLimit = pageSize;

    const $ = id => document.getElementById(id);
    function element(tag, className, text) {
      const value = document.createElement(tag);
      if (className) value.className = className;
      if (text !== undefined) value.textContent = text;
      return value;
    }
    function asText(value) {
      return typeof value === "string" ? value : value === undefined || value === null ? "" : JSON.stringify(value);
    }
    function labelFrom(table, key) {
      return Object.prototype.hasOwnProperty.call(table, key) ? table[key] : asText(key);
    }
    function clip(value, length) {
      const text = asText(value);
      return text.length > length ? text.slice(0, length) + "…" : text;
    }
    function panelLabel(id) {
      const panel = panels.get(id);
      if (!panel) return id;
      return panel.id.startsWith("variant:") ? panel.label + " [" + panel.id.slice(8) + "]" : panel.label;
    }
    function addOption(select, value, label) {
      const option = element("option", "", label);
      option.value = value;
      select.append(option);
    }
    function message(text, error) {
      const box = $("app-message");
      box.textContent = text;
      box.classList.toggle("error", Boolean(error));
      box.setAttribute("role", error ? "alert" : "status");
      box.hidden = false;
    }
    function readFilters() {
      return Object.fromEntries(Object.entries(filterIds).map(([name, id]) => [name, $(id).value]));
    }
    function clearFilters() {
      for (const id of Object.values(filterIds)) $(id).value = "";
      limit = pageSize;
      window.clearTimeout(listTimer);
    }
    function updateSaveState() {
      const state = $("save-state");
      state.classList.toggle("dirty", dirty);
      state.textContent = dirty ? (saveProblem ? "未保存 · " + saveProblem : "未保存のレビューがあります。") : savedDescription;
    }
    function markDirty() {
      dirty = true;
      revision += 1;
      updateSaveState();
      window.clearTimeout(validationTimer);
      validationTimer = window.setTimeout(() => {
        try { core.serializeSession(session); saveProblem = ""; }
        catch (error) { saveProblem = error.message; }
        updateSaveState();
      }, 300);
    }
    function renderSummary() {
      const counts = core.summary(session);
      const fragment = document.createDocumentFragment();
      for (const status of core.STATUSES) {
        const pill = element("div", "summary-pill " + status);
        pill.append(element("span", "", statusLabels[status]), element("strong", "", String(counts[status])));
        fragment.append(pill);
      }
      $("summary-counts").replaceChildren(fragment);
      $("export-feedback").textContent = "指摘をMarkdownに (" + counts.unresolved + ")";
      $("export-feedback").disabled = counts.unresolved === 0;
      $("export-feedback").title = "絞り込みに関係なく、要対応・質問の全項目を出力します。";
      $("next-unreviewed").disabled = counts.unreviewed === 0;
      updateSaveState();
    }
    function renderList() {
      const previousFocus = document.activeElement && document.activeElement.closest("#item-list button[data-item-key]");
      const focusKey = previousFocus ? previousFocus.dataset.itemKey : null;
      const options = readFilters();
      filtered = core.filterItems(model, options, session);
      const fragment = document.createDocumentFragment();
      let nextFocus = null;
      for (const item of filtered.slice(0, limit)) {
        const entry = entries.get(item.key);
        const button = element("button", "result-button");
        button.type = "button";
        button.dataset.itemKey = item.key;
        if (item.key === selectedKey) button.setAttribute("aria-current", "true");
        const topline = element("span", "result-topline");
        topline.append(element("span", "item-id", item.id), element("span", "state-badge " + entry.status, statusLabels[entry.status]));
        const meta = element("span", "result-meta");
        meta.append(element("span", "", labelFrom(kindLabels, item.kind)), element("span", "", labelFrom(typeLabels, item.type)));
        if (item.protected) meta.append(element("span", "badge protected", "変更禁止"));
        if (item.priority) meta.append(element("span", "", "優先度 " + labelFrom(priorityLabels, item.priority)));
        if (entry.note) meta.append(element("span", "", "メモあり"));
        button.append(topline, element("span", "result-snippet", clip(item.instruction || "（指示文なし）", 240)), meta);
        const row = element("li");
        row.append(button);
        fragment.append(row);
        if (item.key === focusKey) nextFocus = button;
      }
      $("item-list").replaceChildren(fragment);
      $("result-count").textContent = filtered.length + " / " + model.items.length + "件";
      $("empty-results").hidden = filtered.length !== 0;
      $("more-results").hidden = filtered.length <= limit;
      $("more-results").textContent = "さらに表示（残り " + Math.max(0, filtered.length - limit) + "件）";
      $("selection-outside-filter").hidden = !selectedKey || filtered.some(item => item.key === selectedKey);
      const extra = [options.kind, options.type, options.panelId, options.protection].filter(Boolean).length;
      $("extra-filter-count").textContent = extra ? "· " + extra + "条件" : "";
      if (nextFocus) nextFocus.focus({preventScroll: true});
    }
    function delayedList() {
      window.clearTimeout(listTimer);
      listTimer = window.setTimeout(renderList, 150);
    }
    function targetInfo(target) {
      const panel = panels.get(target.panelId);
      const rect = target.rect;
      if (!panel) return {valid: false, reason: "対象画像の情報がないため、元の座標を確認してください。"};
      if (!panel.src) return {valid: false, reason: panel.unavailableReason || "元画像が同梱されていません。"};
      if (!rect || ![rect.x, rect.y, rect.width, rect.height, panel.width, panel.height].every(Number.isFinite)) {
        return {valid: false, reason: "画像上に表示できる座標情報がありません。"};
      }
      if (rect.width <= 0 || rect.height <= 0 || rect.x < 0 || rect.y < 0 || panel.width <= 0 || panel.height <= 0 ||
          rect.x + rect.width > panel.width || rect.y + rect.height > panel.height) {
        return {valid: false, reason: "この矩形は画像内に収まらないか、面積がありません。原値を保ち、重ね描画しません。"};
      }
      return {valid: true, reason: ""};
    }
    function setImageAttribute(name, value) {
      $("screenshot-image").setAttribute(name, String(value));
    }
    function renderVariantInstruction(item) {
      const overrides = item && item.data && Array.isArray(item.data.variantInstructions) ? item.data.variantInstructions : [];
      const key = selectedPanel.startsWith("variant:") ? selectedPanel.slice(8) : null;
      const instruction = key === null ? null : overrides.find(value => value && value.variantKey === key && typeof value.instruction === "string");
      $("variant-instruction").hidden = !instruction;
      $("variant-instruction-heading").textContent = instruction ? panelLabel(selectedPanel) + " への指示" : "この版への指示";
      $("variant-instruction-text").textContent = instruction ? instruction.instruction || "（この版の指示文は空です。原文を確認してください。）" : "";
    }
    function renderViewer() {
      const item = items.get(selectedKey);
      renderVariantInstruction(item);
      const panel = panels.get(selectedPanel);
      const isSource = selectedPanel !== "overview" && Boolean(panel && panel.src);
      const image = isSource ? panel : model.overview;
      if (!image || typeof image.src !== "string" || !image.src.startsWith("data:image/png;base64,")) {
        throw new Error("埋め込まれたPNGを表示できません。");
      }
      const targets = item ? item.targets.filter(target => target.panelId === selectedPanel) : [];
      const validTargets = isSource ? targets.filter(target => targetInfo(target).valid) : [];
      if (!validTargets.length) zoomToTarget = false;
      let view = {x: 0, y: 0, width: image.width, height: image.height};
      if (zoomToTarget) {
        const left = Math.min(...validTargets.map(target => target.rect.x));
        const top = Math.min(...validTargets.map(target => target.rect.y));
        const right = Math.max(...validTargets.map(target => target.rect.x + target.rect.width));
        const bottom = Math.max(...validTargets.map(target => target.rect.y + target.rect.height));
        const padding = Math.max(24, Math.max(right - left, bottom - top) * .24);
        const x = Math.max(0, left - padding);
        const y = Math.max(0, top - padding);
        view = {x, y, width: Math.min(image.width, right + padding) - x, height: Math.min(image.height, bottom + padding) - y};
      }
      const canvas = $("image-canvas");
      canvas.setAttribute("viewBox", [view.x, view.y, view.width, view.height].join(" "));
      canvas.setAttribute("width", String(view.width));
      canvas.setAttribute("height", String(view.height));
      setImageAttribute("href", image.src);
      setImageAttribute("width", image.width);
      setImageAttribute("height", image.height);
      const overlays = document.createDocumentFragment();
      validTargets.forEach((target, index) => {
        const rect = document.createElementNS(svgNS, "rect");
        rect.setAttribute("class", "target-highlight" + (index ? " secondary" : ""));
        for (const field of ["x", "y", "width", "height"]) rect.setAttribute(field, String(target.rect[field]));
        const label = document.createElementNS(svgNS, "title");
        label.textContent = item.id + " · " + target.label;
        rect.append(label);
        overlays.append(rect);
      });
      $("target-overlays").replaceChildren(overlays);
      $("image-panel").value = selectedPanel;
      $("fit-image").setAttribute("aria-pressed", String(!zoomToTarget));
      $("focus-region").setAttribute("aria-pressed", String(zoomToTarget));
      $("focus-region").disabled = validTargets.length === 0;
      const notice = $("viewer-notice");
      let text;
      if (selectedPanel !== "overview" && !isSource) {
        text = (panel ? panel.unavailableReason : "この画像の対応情報がありません。") + " 全体図を表示しています。座標は重ね描画していません。";
      } else if (!isSource) {
        text = "注釈IDを含む書き出し全体図です。元画像とは座標系が異なるため、対象領域を重ね描画しません。";
      } else if (!targets.length) {
        text = "この画像に対応する選択項目の領域はありません。対象画像または項目を切り替えてください。";
      } else if (!validTargets.length) {
        text = "選択項目の領域を画像内に表示できません。下の対象領域で、元の座標と理由を確認してください。";
      } else {
        text = "元画像の実ピクセル座標で、" + item.id + " の対象領域を示しています。";
        if (validTargets.length < targets.length) text += " 一部の領域は画像内に収まらず、重ね描画していません。";
      }
      notice.textContent = text;
      notice.classList.toggle("attention", selectedPanel !== "overview" && (!isSource || targets.length > validTargets.length));
      const title = isSource ? panelLabel(selectedPanel) : "全体図 · annotated.png";
      $("image-title").textContent = title;
      $("image-description").textContent = text;
      $("image-caption").textContent = title + " · " + image.width + " × " + image.height + " px" +
        (zoomToTarget ? " · 選択領域を拡大" : "") + (validTargets.length > 1 ? " · 実線：最初の領域 / 破線：続く領域" : "");
    }
    function revealTarget(target) {
      if (!panels.has(target.panelId)) return;
      selectedPanel = target.panelId;
      zoomToTarget = targetInfo(target).valid;
      renderViewer();
      const heading = $("viewer-heading");
      heading.tabIndex = -1;
      heading.focus({preventScroll: true});
      heading.scrollIntoView({block: "nearest"});
    }
    function annotationLink(id) {
      const key = "annotation:" + id;
      if (!items.has(key)) return element("span", "", asText(id));
      const button = element("button", "text-button", asText(id));
      button.type = "button";
      button.dataset.itemKey = key;
      button.dataset.reveal = "true";
      return button;
    }
    function relationRow(relation) {
      const row = element("div", "relation-row");
      const links = element("div", "relation-links");
      links.append(element("span", "", asText(relation.id)), annotationLink(relation.from), element("span", "", "→"), annotationLink(relation.to));
      const details = [relation.relation, relation.axis, relation.value, relation.note].filter(value => value !== undefined && value !== null && value !== "").map(asText);
      row.append(links, element("p", "relation-text", details.join(" · ")));
      return row;
    }
    function updateNoteCount() {
      const length = Array.from($("review-note").value).length;
      const invalid = length > core.NOTE_LIMIT;
      $("note-count").textContent = length.toLocaleString("ja-JP") + " / " + core.NOTE_LIMIT.toLocaleString("ja-JP") + "文字";
      $("note-count").classList.toggle("invalid", invalid);
      $("review-note").setAttribute("aria-invalid", String(invalid));
    }
    function renderDetail() {
      const item = items.get(selectedKey);
      $("item-detail-content").hidden = !item;
      $("empty-detail").hidden = Boolean(item);
      $("selected-heading").textContent = item ? item.id : "項目を選択";
      $("selected-kind").textContent = item ? labelFrom(kindLabels, item.kind) : "";
      $("selected-kind").hidden = !item;
      if (!item) return;
      const entry = entries.get(item.key);
      const badges = document.createDocumentFragment();
      if (item.protected) badges.append(element("span", "badge protected", "変更禁止"));
      badges.append(element("span", "badge", labelFrom(typeLabels, item.type)));
      if (item.priority) badges.append(element("span", "badge", "優先度 " + labelFrom(priorityLabels, item.priority)));
      $("selected-badges").replaceChildren(badges);
      $("selected-instruction").textContent = item.instruction || "（指示文なし。原文と構造化情報を確認してください。）";
      const fields = element("dl", "detail-fields");
      for (const field of item.fields) {
        fields.append(element("dt", "", field.label), element("dd", "", field.value));
      }
      $("selected-fields").replaceChildren(fields);
      const targets = document.createDocumentFragment();
      targets.append(element("h3", "", "対象領域"));
      if (!item.targets.length) targets.append(element("p", "coordinate-text", "この項目に画像と対応づいた矩形はありません。適用範囲と元の構造化情報を確認してください。"));
      for (const target of item.targets) {
        const info = targetInfo(target);
        const row = element("div", "target-entry");
        const heading = element("div", "target-heading");
        heading.append(element("span", "", target.label + " · " + panelLabel(target.panelId)));
        if (panels.has(target.panelId)) {
          const button = element("button", "text-button", info.valid ? "領域を表示" : "画像を確認");
          button.type = "button";
          button.addEventListener("click", () => revealTarget(target));
          heading.append(button);
        }
        const rect = target.rect || {};
        row.append(heading, element("p", "coordinate-text", "x: " + asText(rect.x) + " / y: " + asText(rect.y) +
          " / 幅: " + asText(rect.width) + " / 高さ: " + asText(rect.height) + " px（画像左上が原点）"));
        if (!info.valid) row.append(element("p", "target-reason", info.reason));
        targets.append(row);
      }
      $("target-list").replaceChildren(targets);
      const relations = model.relations.filter(relation => item.kind === "annotation" && (relation.from === item.id || relation.to === item.id));
      const related = $("selected-relations");
      related.replaceChildren();
      if (relations.length) {
        related.append(element("h3", "", "関連する注釈 · 基準 → 対象 (" + relations.length + ")"));
        appendPagedRows(related, relations, relationRow);
      }
      $("review-status").value = entry.status;
      $("review-note").value = entry.note;
      $("selected-json").textContent = JSON.stringify(item.data, null, 2);
      updateNoteCount();
    }
    function selectItem(key, options) {
      const item = items.get(key);
      if (!item) return;
      const settings = options || {};
      if (settings.reveal) clearFilters();
      selectedKey = key;
      zoomToTarget = false;
      const filteredPanel = $("panel-filter").value;
      if (settings.movePanel !== false && filteredPanel && panels.has(filteredPanel) && item.panelIds.includes(filteredPanel)) {
        selectedPanel = filteredPanel;
      } else if (settings.movePanel !== false && item.targets.length) {
        const retained = item.targets.find(target => target.panelId === selectedPanel);
        const available = item.targets.find(target => panels.has(target.panelId) && panels.get(target.panelId).src);
        const fallback = item.targets.find(target => panels.has(target.panelId));
        const target = retained || available || fallback;
        selectedPanel = target ? target.panelId : "overview";
      }
      const visible = core.filterItems(model, readFilters(), session);
      const index = visible.findIndex(candidate => candidate.key === key);
      if (index >= limit) limit = Math.ceil((index + 1) / pageSize) * pageSize;
      renderDetail();
      renderViewer();
      renderList();
      if (settings.focus) {
        $("selected-detail").focus({preventScroll: true});
        $("selected-detail").scrollIntoView({block: "nearest"});
      }
    }
    function goToUnreviewed() {
      const current = model.items.findIndex(item => item.key === selectedKey);
      for (let offset = 1; offset <= model.items.length; offset += 1) {
        const item = model.items[(current + offset + model.items.length) % model.items.length];
        if (entries.get(item.key).status === "unreviewed") {
          selectItem(item.key, {reveal: true, focus: true});
          message(item.id + " · 未確認の項目を表示しました。", false);
          return;
        }
      }
      renderList();
      message("未確認の項目はありません。要対応・質問の項目を確認し、レビューJSONを保存してください。", false);
    }
    function downloadText(filename, text, mimeType) {
      const blob = new Blob([text], {type: mimeType});
      const url = URL.createObjectURL(blob);
      try {
        const anchor = element("a");
        anchor.href = url;
        anchor.download = filename;
        anchor.hidden = true;
        document.body.append(anchor);
        anchor.click();
        anchor.remove();
      } finally {
        window.setTimeout(() => URL.revokeObjectURL(url), 2000);
      }
    }
    function saveReview() {
      try {
        const text = core.serializeSession(session);
        downloadText("patchlens-review.json", text, "application/json;charset=utf-8");
        dirty = false;
        saveProblem = "";
        savedDescription = "この内容のレビューJSONを出力済みです。";
        updateSaveState();
        message("レビューJSONのダウンロードを開始しました。保存先のファイルを確認してください。再開するときは、このページの「JSONを読み込む」を使います。", false);
      } catch (error) {
        saveProblem = error.message;
        updateSaveState();
        message("レビューを保存できません。" + error.message + " 入力内容はこのページに保持しています。メモを短くして、もう一度保存してください。", true);
      }
    }
    async function readReviewFile(file) {
      if (file.size > core.SESSION_MAX_BYTES) throw new Error("レビューJSONは4 MiB以内のファイルを選択してください。");
      let buffer;
      try { buffer = await file.arrayBuffer(); }
      catch (_) { throw new Error("レビューJSONを読み取れません。ファイルを選び直してください。"); }
      if (buffer.byteLength > core.SESSION_MAX_BYTES) throw new Error("レビューJSONは4 MiB以内のファイルを選択してください。");
      let text;
      try { text = new TextDecoder("utf-8", {fatal: true}).decode(buffer); }
      catch (_) { throw new Error("UTF-8のテキストを読み込めません。保存したレビューJSONを選んでください。"); }
      let value;
      try { value = JSON.parse(text); }
      catch (_) { throw new Error("有効なJSONを読み込めません。保存したレビューJSONを選んでください。"); }
      return core.validateSession(value, model);
    }
    async function importReview(file) {
      if (!file) return;
      const startRevision = revision;
      $("load-review").disabled = true;
      $("merge-review").disabled = true;
      $("load-review").textContent = "読み込み中…";
      try {
        const imported = await readReviewFile(file);
        const changedDuringRead = revision !== startRevision;
        const explanation = changedDuringRead ? "ファイルの読み込み中にレビューが更新されました。" : "レビューJSONの内容を確認しました。";
        if (!window.confirm(explanation + "\n現在のレビュー状態とメモを、読み込んだ内容に置き換えますか？")) {
          message("読み込みを取り消しました。現在のレビューを保持しています。", false);
          return;
        }
        session = imported;
        entries = new Map(session.items.map(entry => [entry.key, entry]));
        revision += 1;
        dirty = false;
        saveProblem = "";
        savedDescription = "レビューJSONから再開しました。";
        renderDetail();
        renderSummary();
        renderList();
        message("レビューJSONを読み込みました。同じ書き出しの状態とメモを復元しました。", false);
      } catch (error) {
        message("レビューJSONを読み込めません。" + error.message + " 現在のレビューは変更していません。", true);
      } finally {
        $("load-review").disabled = false;
        $("merge-review").disabled = false;
        $("load-review").textContent = "JSONを読み込む";
        $("review-import").value = "";
      }
    }
    function mergeMessage(text) {
      $("merge-message").textContent = text;
      $("merge-message").hidden = !text;
    }
    function mergeChoiceIsValid(key) {
      const choice = mergeResolutions[key];
      if (!choice) return false;
      if (Number.isInteger(choice.candidate)) return Boolean(mergeIndex.get(key).candidates[choice.candidate]);
      if (!core.STATUSES.includes(choice.status) || typeof choice.note !== "string") return false;
      const characters = Array.from(choice.note);
      return characters.length <= core.NOTE_LIMIT && !characters.some(character => {
        const value = character.codePointAt(0);
        return value >= 0xd800 && value <= 0xdfff;
      });
    }
    function renderMergeProgress() {
      if (!mergePlan) return;
      const remaining = mergePlan.conflicts.filter(key => !mergeChoiceIsValid(key)).length;
      $("merge-progress").textContent = remaining ? "内容を選択してください · 残り " + remaining + "件" :
        mergePlan.conflicts.length ? "すべての競合の内容を選択しました。" : "異なる意見の競合はありません。内容を確認して適用してください。";
      $("merge-apply").disabled = remaining !== 0;
      $("merge-next-unresolved").disabled = remaining === 0;
    }
    function renderMergeAutoItems() {
      const fragment = document.createDocumentFragment();
      for (const item of mergeAutoItems.slice(0, mergeAutoLimit)) {
        const candidate = item.candidates[0];
        const original = items.get(item.key);
        const row = element("li");
        row.tabIndex = 0;
        row.append(element("strong", "", original.id + " · " + labelFrom(kindLabels, original.kind) + " · " + statusLabels[candidate.status]));
        row.append(element("span", "merge-source", " — " + candidate.sources.join(" / ")));
        row.append(element("p", "merge-item-instruction", original.instruction || "（指示文なし）"));
        row.append(element("pre", "", candidate.note || "（メモなし）"));
        fragment.append(row);
      }
      $("merge-auto-list").replaceChildren(fragment);
      $("merge-auto-heading").textContent = "競合せずに取り込む記録 · " + mergeAutoItems.length + "件";
      $("merge-auto-details").hidden = mergeAutoItems.length === 0;
      $("merge-auto-more").hidden = mergeAutoItems.length <= mergeAutoLimit;
      $("merge-auto-more").textContent = "さらに表示（残り " + Math.max(0, mergeAutoItems.length - mergeAutoLimit) + "件）";
    }
    function updateMergeCustom() {
      if (!mergePlan || !$("merge-custom-choice").checked) return;
      const key = mergePlan.conflicts[mergePosition];
      const value = {status: $("merge-custom-status").value, note: $("merge-custom-note").value};
      mergeDrafts.set(key, value);
      mergeResolutions[key] = value;
      const length = Array.from(value.note).length;
      const invalid = length > core.NOTE_LIMIT;
      $("merge-note-count").textContent = length + " / " + core.NOTE_LIMIT + "文字" + (invalid ? " · メモを短くしてください。" : "");
      $("merge-note-count").classList.toggle("invalid", invalid);
      $("merge-custom-note").setAttribute("aria-invalid", String(invalid));
      renderMergeProgress();
    }
    function renderMergeConflict(focus) {
      if (!mergePlan) return;
      const key = mergePlan.conflicts[mergePosition];
      $("merge-conflict-section").hidden = !key;
      if (!key) { renderMergeProgress(); return; }
      const item = mergeIndex.get(key);
      const original = items.get(key);
      const choice = mergeResolutions[key];
      $("merge-item-heading").textContent = original.id + " · " + labelFrom(kindLabels, original.kind);
      $("merge-item-instruction").textContent = original.instruction || "（指示文なし）";
      $("merge-position").textContent = (mergePosition + 1) + " / " + mergePlan.conflicts.length + "件";
      const fragment = document.createDocumentFragment();
      item.candidates.forEach((candidate, index) => {
        const card = element("div", "merge-option");
        const label = element("label");
        const radio = element("input");
        radio.type = "radio";
        radio.name = "merge-choice";
        radio.value = String(index);
        radio.dataset.mergeCandidate = String(index);
        radio.checked = Boolean(choice && choice.candidate === index);
        label.append(radio, element("span", "merge-source", candidate.sources.join(" / ") + " · " + statusLabels[candidate.status]));
        const note = element("pre", "", candidate.note || "（メモなし）");
        note.tabIndex = 0;
        card.append(label, note);
        fragment.append(card);
      });
      $("merge-candidates").replaceChildren(fragment);
      const custom = Boolean(choice && !Number.isInteger(choice.candidate));
      $("merge-custom-choice").checked = custom;
      $("merge-custom-fields").hidden = !custom;
      const draft = mergeDrafts.get(key) || {status: "", note: ""};
      $("merge-custom-status").value = draft.status;
      $("merge-custom-note").value = draft.note;
      $("merge-previous").disabled = mergePosition === 0;
      $("merge-next").disabled = mergePosition === mergePlan.conflicts.length - 1;
      if (custom) updateMergeCustom(); else renderMergeProgress();
      if (focus) $("merge-item-heading").focus({preventScroll: true});
    }
    function closeMerge() {
      mergePlan = null;
      mergeIndex = new Map();
      mergeResolutions = Object.create(null);
      mergeDrafts = new Map();
      mergeAutoItems = [];
      $("merge-dialog").close();
      $("merge-candidates").replaceChildren();
      $("merge-auto-list").replaceChildren();
      $("merge-custom-note").value = "";
      $("merge-review").disabled = false;
      $("load-review").disabled = false;
      $("merge-review").focus({preventScroll: true});
    }
    function cancelMerge() {
      if (!mergePlan) return;
      closeMerge();
      message("統合を取り消しました。現在のレビューを保持しています。", false);
    }
    function reviewFileLabel(file, index) {
      // Filenames are display labels only. Never treat them as paths or HTML.
      const name = Array.from(file.name || "review.json", character => {
        const value = character.codePointAt(0);
        return value < 0x20 || (value >= 0x7f && value <= 0x9f) ||
          (value >= 0xd800 && value <= 0xdfff) || (value >= 0x2028 && value <= 0x202e) ||
          (value >= 0x2066 && value <= 0x2069) ? " " : character;
      }).slice(0, 105).join("").trim();
      return (index + 1) + ": " + (name || "review.json");
    }
    async function importMerge(files) {
      if (!files.length || mergePlan) return;
      $("merge-review").disabled = true;
      $("load-review").disabled = true;
      $("merge-review").textContent = "読み込み中…";
      try {
        if (files.length > core.MERGE_INPUT_LIMIT) throw new Error("一度に統合できるJSONは" + core.MERGE_INPUT_LIMIT + "ファイルまでです。");
        if (files.reduce((sum, file) => sum + file.size, 0) > 16 * 1024 * 1024) throw new Error("選択するJSONの合計は16 MiB以内にしてください。");
        const incoming = [];
        for (let index = 0; index < files.length; index += 1) {
          incoming.push({label: reviewFileLabel(files[index], index), session: await readReviewFile(files[index])});
        }
        // Use the latest edits after all asynchronous reads. The modal then makes
        // the rest of the page inert; a revision guard still protects application.
        const plan = core.planSessionMerge(model, session, incoming);
        mergePlan = plan;
        mergeRevision = revision;
        mergeIndex = new Map(plan.items.map(item => [item.key, item]));
        mergeResolutions = Object.create(null);
        mergeDrafts = new Map();
        mergePosition = 0;
        mergeAutoLimit = pageSize;
        mergeAutoItems = plan.items.filter(item => {
          const candidate = item.candidates[0];
          const current = entries.get(item.key);
          return !item.conflict && candidate && (current.status !== candidate.status || current.note !== candidate.note);
        });
        $("merge-summary").textContent = plan.counts.incoming + "ファイル · 競合せず取り込み " + plan.counts.added +
          "件 · 内容の選択が必要 " + plan.counts.conflicts + "件 · 現在の内容を維持 " + plan.counts.unchanged + "件";
        $("merge-auto-details").open = plan.conflicts.length === 0;
        mergeMessage("");
        renderMergeAutoItems();
        renderMergeConflict(false);
        $("merge-dialog").showModal();
        $("merge-heading").focus();
      } catch (error) {
        if (mergePlan) closeMerge();
        message("レビューを統合できません。" + error.message + " 現在のレビューは変更していません。", true);
      } finally {
        $("merge-review").disabled = Boolean(mergePlan);
        $("load-review").disabled = Boolean(mergePlan);
        $("merge-review").textContent = "別のレビューと統合";
        $("review-merge-input").value = "";
      }
    }
    function applyMerge() {
      if (!mergePlan) return;
      try {
        if (revision !== mergeRevision) throw new Error("確認中に現在のレビューが変更されました。取り消してファイルを選び直してください。");
        const merged = core.applySessionMerge(mergePlan, mergeResolutions, model);
        const changed = merged.items.some(entry => {
          const previous = entries.get(entry.key);
          return previous.status !== entry.status || previous.note !== entry.note;
        });
        if (changed) {
          session = merged;
          entries = new Map(session.items.map(entry => [entry.key, entry]));
          saveProblem = "";
          markDirty();
        }
        closeMerge();
        renderDetail();
        renderSummary();
        renderList();
        message(changed ? "レビューを統合しました。レビューJSONを保存し、要対応・質問は指摘Markdownで返却できます。" :
          "すべて現在と同じ記録でした。レビューの変更はありません。", false);
      } catch (error) {
        mergeMessage("統合を適用できません。" + error.message + " 現在のレビューは変更していません。");
      }
    }
    function exportFeedback() {
      try {
        const markdown = core.buildFeedbackMarkdown(model, session);
        downloadText("patchlens-feedback.md", markdown, "text/markdown;charset=utf-8");
        message("指摘のMarkdownを出力しました。要対応・質問の全項目、保護条件、全体方針を含みます。作業の再開用にはレビューJSONも保存してください。", false);
      } catch (error) {
        const missing = session.items.find(entry => (entry.status === "needsChanges" || entry.status === "question") && !entry.note.trim());
        if (missing) {
          selectItem(missing.key, {reveal: true, focus: true});
          $("review-note").focus();
        }
        message("指摘を書き出せません。" + error.message + " レビュー内容は保持しています。", true);
      }
    }
    function reviewAndNext() {
      const entry = entries.get(selectedKey);
      if (!entry) return;
      if (Array.from(entry.note).length > core.NOTE_LIMIT) {
        message("メモを" + core.NOTE_LIMIT + "文字以内にしてから次へ進んでください。入力内容は保持しています。", true);
        $("review-note").focus();
        return;
      }
      entry.status = "reviewed";
      $("review-status").value = entry.status;
      markDirty();
      renderSummary();
      goToUnreviewed();
    }
    function lazySection(detailsId, fill) {
      const details = $(detailsId);
      let filled = false;
      details.addEventListener("toggle", () => {
        if (details.open && !filled) { fill(); filled = true; }
      });
    }
    function fillContextItems(container, values, emptyText) {
      if (!values.length) { container.append(element("p", "context-empty", emptyText)); return; }
      appendPagedRows(container, values, item => {
        const button = element("button", "context-item");
        button.type = "button";
        button.dataset.itemKey = item.key;
        button.dataset.reveal = "true";
        button.append(element("strong", "", item.id), element("span", "", clip(item.instruction || "（指示文なし）", 600)));
        return button;
      });
    }
    function appendPagedRows(container, values, makeRow) {
      let shown = 0;
      const more = element("button", "text-button");
      more.type = "button";
      function appendPage() {
        const restoreFocus = document.activeElement === more;
        more.remove();
        const end = Math.min(shown + 100, values.length);
        let firstAdded = null;
        for (const item of values.slice(shown, end)) {
          const row = makeRow(item);
          if (!firstAdded) firstAdded = row;
          container.append(row);
        }
        shown = end;
        if (shown < values.length) {
          more.textContent = "さらに表示（残り " + (values.length - shown) + "件）";
          container.append(more);
        }
        if (restoreFocus && firstAdded) {
          if (!firstAdded.matches("button, a, input, select, textarea")) firstAdded.tabIndex = -1;
          firstAdded.focus({preventScroll: true});
          firstAdded.scrollIntoView({block: "nearest"});
        }
      }
      more.addEventListener("click", appendPage);
      appendPage();
    }
    function renderContext() {
      const protectedItems = model.items.filter(item => item.protected);
      const directives = model.items.filter(item => item.kind === "directive");
      $("protected-count").textContent = String(protectedItems.length);
      $("directive-count").textContent = String(directives.length);
      $("relations-count").textContent = String(model.relations.length);
      $("excluded-count").textContent = String(model.excludedAnnotations.length);
      lazySection("protected-context", () => fillContextItems($("protected-list"), protectedItems, "この書き出しに変更禁止の注釈はありません。"));
      lazySection("directive-context", () => fillContextItems($("directive-list"), directives, "全体方針は指定されていません。"));
      lazySection("relations-context", () => {
        if (!model.relations.length) $("relations-list").append(element("p", "context-empty", "注釈間の関係は指定されていません。"));
        else {
          $("relations-list").append(element("p", "context-note", "矢印は、基準となる注釈 → 対象の注釈を表します。"));
          appendPagedRows($("relations-list"), model.relations, relationRow);
        }
      });
      lazySection("excluded-context", () => {
        if (!model.excludedAnnotations.length) $("excluded-list").append(element("p", "context-empty", "除外された項目はありません。"));
        appendPagedRows($("excluded-list"), model.excludedAnnotations, item => {
          const row = element("div", "context-item");
          row.append(element("strong", "", item.id), element("span", "", asText(item.reason)));
          return row;
        });
      });
      lazySection("original-context", () => { $("original-instructions").textContent = model.instructions; });
      const truthLabels = {intent: "実装意図", geometry: "対象座標", visual: "画面の参照"};
      for (const [key, label] of Object.entries(truthLabels)) {
        $("source-of-truth").append(element("dt", "", label), element("dd", "", asText(model.sourceOfTruth[key])));
      }
      $("bundle-fingerprint").textContent = model.bundleFingerprint;
      $("generation-warnings").hidden = !model.warnings.length;
      $("warning-count").textContent = "(" + model.warnings.length + ")";
      for (const warning of model.warnings) {
        $("warning-list").append(element("li", "", warning.message + " · " + warning.path));
      }
    }

    $("project-title").textContent = model.screenName || "PatchLens Review";
    $("project-goal").textContent = model.goal;
    $("project-goal").hidden = !model.goal;
    const screenHints = Array.isArray(model.codeHints) ? model.codeHints : [];
    $("project-code-hints").textContent = screenHints.length
      ? "コード上の手がかり: " + screenHints.map(hint => hint.kind + " " + hint.value).join(" · ") : "";
    $("project-code-hints").hidden = !screenHints.length;
    $("mode-badge").textContent = labelFrom(modeLabels, model.mode);
    const priorities = [...new Set(model.items.map(item => item.priority).filter(Boolean))];
    priorities.sort((a, b) => ["high", "medium", "low"].indexOf(a) - ["high", "medium", "low"].indexOf(b));
    for (const value of priorities) addOption($("priority-filter"), value, labelFrom(priorityLabels, value));
    const types = [...new Set(model.items.map(item => item.type).filter(Boolean))];
    for (const value of types) addOption($("type-filter"), value, labelFrom(typeLabels, value));
    for (const panel of model.panels) {
      addOption($("panel-filter"), panel.id, panelLabel(panel.id));
      addOption($("image-panel"), panel.id, panelLabel(panel.id) + (panel.src ? "" : " · 元画像なし"));
    }
    for (const [name, id] of Object.entries(filterIds)) {
      $(id).addEventListener(name === "query" ? "input" : "change", () => {
        limit = pageSize;
        if (name === "query") delayedList(); else renderList();
      });
    }
    $("clear-filters").addEventListener("click", () => { clearFilters(); renderList(); $("search-input").focus(); });
    $("more-results").addEventListener("click", () => {
      const restoreFocus = document.activeElement === $("more-results");
      const previousLimit = limit;
      limit += pageSize;
      renderList();
      if (restoreFocus) {
        const button = $("item-list").querySelectorAll("button[data-item-key]")[previousLimit];
        if (button) button.focus();
      }
    });
    document.addEventListener("click", event => {
      const button = event.target.closest("button[data-item-key]");
      if (button) selectItem(button.dataset.itemKey, {reveal: button.dataset.reveal === "true", focus: button.dataset.reveal === "true"});
    });
    $("item-list").addEventListener("keydown", event => {
      if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
      const buttons = Array.from($("item-list").querySelectorAll("button[data-item-key]"));
      const index = buttons.indexOf(document.activeElement);
      if (index < 0) return;
      const next = event.key === "Home" ? 0 : event.key === "End" ? buttons.length - 1 :
        Math.max(0, Math.min(buttons.length - 1, index + (event.key === "ArrowDown" ? 1 : -1)));
      event.preventDefault();
      buttons[next].focus();
    });
    $("next-unreviewed").addEventListener("click", goToUnreviewed);
    $("image-panel").addEventListener("change", () => { selectedPanel = $("image-panel").value; zoomToTarget = false; renderViewer(); });
    $("fit-image").addEventListener("click", () => { zoomToTarget = false; renderViewer(); });
    $("focus-region").addEventListener("click", () => { zoomToTarget = true; renderViewer(); });
    $("review-status").addEventListener("change", () => {
      const entry = entries.get(selectedKey);
      if (!entry) return;
      entry.status = $("review-status").value;
      markDirty();
      renderSummary();
      renderList();
    });
    $("review-note").addEventListener("input", () => {
      const entry = entries.get(selectedKey);
      if (!entry) return;
      entry.note = $("review-note").value;
      markDirty();
      updateNoteCount();
      delayedList();
    });
    $("review-and-next").addEventListener("click", reviewAndNext);
    $("save-review").addEventListener("click", saveReview);
    $("load-review").addEventListener("click", () => $("review-import").click());
    $("review-import").addEventListener("change", () => importReview($("review-import").files[0]));
    $("merge-review").addEventListener("click", () => $("review-merge-input").click());
    $("review-merge-input").addEventListener("change", () => importMerge(Array.from($("review-merge-input").files)));
    $("merge-cancel").addEventListener("click", cancelMerge);
    $("merge-close").addEventListener("click", cancelMerge);
    $("merge-dialog").addEventListener("cancel", event => { event.preventDefault(); cancelMerge(); });
    $("merge-dialog").addEventListener("close", () => { if (mergePlan) cancelMerge(); });
    $("merge-apply").addEventListener("click", applyMerge);
    $("merge-candidates").addEventListener("change", event => {
      if (!mergePlan || event.target.dataset.mergeCandidate === undefined) return;
      const candidate = Number(event.target.dataset.mergeCandidate);
      mergeResolutions[mergePlan.conflicts[mergePosition]] = {candidate};
      $("merge-custom-fields").hidden = true;
      mergeMessage("");
      renderMergeProgress();
    });
    $("merge-custom-choice").addEventListener("change", () => {
      $("merge-custom-fields").hidden = !$("merge-custom-choice").checked;
      updateMergeCustom();
      $("merge-custom-status").focus();
    });
    $("merge-custom-status").addEventListener("change", updateMergeCustom);
    $("merge-custom-note").addEventListener("input", updateMergeCustom);
    $("merge-combine-notes").addEventListener("click", () => {
      if (!mergePlan) return;
      try {
        const item = mergeIndex.get(mergePlan.conflicts[mergePosition]);
        const combined = core.composeConflictNotes(item);
        const previous = $("merge-custom-note").value;
        const next = previous.includes(combined) ? previous : previous ? previous + "\n\n" + combined : combined;
        if (Array.from(next).length > core.NOTE_LIMIT) {
          throw new Error("追記するとメモが" + core.NOTE_LIMIT + "文字を超えます。入力中のメモは保持しています。");
        }
        $("merge-custom-note").value = next;
        updateMergeCustom();
        mergeMessage("");
        $("merge-custom-status").focus();
      } catch (error) { mergeMessage(error.message + " 元のメモを確認し、残す内容を入力してください。"); }
    });
    $("merge-previous").addEventListener("click", () => { mergePosition -= 1; mergeMessage(""); renderMergeConflict(true); });
    $("merge-next").addEventListener("click", () => { mergePosition += 1; mergeMessage(""); renderMergeConflict(true); });
    $("merge-next-unresolved").addEventListener("click", () => {
      if (!mergePlan) return;
      for (let offset = 1; offset <= mergePlan.conflicts.length; offset += 1) {
        const position = (mergePosition + offset) % mergePlan.conflicts.length;
        if (!mergeChoiceIsValid(mergePlan.conflicts[position])) {
          mergePosition = position;
          mergeMessage("");
          renderMergeConflict(true);
          break;
        }
      }
    });
    $("merge-auto-more").addEventListener("click", () => {
      const oldLimit = mergeAutoLimit;
      mergeAutoLimit += pageSize;
      renderMergeAutoItems();
      const firstAdded = $("merge-auto-list").children[oldLimit];
      if (firstAdded) firstAdded.focus();
    });
    $("export-feedback").addEventListener("click", exportFeedback);
    document.addEventListener("keydown", event => {
      if (event.isComposing) return;
      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "s") {
        event.preventDefault();
        if (mergePlan) mergeMessage("統合を適用してからレビューJSONを保存してください。");
        else saveReview();
        return;
      }
      if (mergePlan) return;
      const tag = document.activeElement ? document.activeElement.tagName : "";
      if (event.key === "/" && !["INPUT", "TEXTAREA", "SELECT"].includes(tag) && !event.ctrlKey && !event.metaKey && !event.altKey) {
        event.preventDefault();
        $("search-input").focus();
      }
      if (event.key === "Escape" && document.activeElement === $("search-input")) {
        $("search-input").value = "";
        renderList();
      }
    });
    window.addEventListener("beforeunload", event => {
      if (dirty || mergePlan) { event.preventDefault(); event.returnValue = ""; }
    });
    renderContext();
    renderSummary();
    renderDetail();
    renderViewer();
    renderList();
  }

  try { start(); }
  catch (error) {
    const box = document.getElementById("app-message");
    if (box) {
      box.hidden = false;
      box.classList.add("error");
      box.setAttribute("role", "alert");
      box.textContent = "レビュー画面を開始できません。" + error.message + " 元の書き出しファイルで内容を確認してください。";
    }
    for (const id of ["save-review", "load-review", "merge-review", "export-feedback"]) {
      const button = document.getElementById(id);
      if (button) button.disabled = true;
    }
  }
})();
