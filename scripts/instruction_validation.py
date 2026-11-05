"""書き出しJSONから確認できる、構造化された指示の不足を検査する。

既存の整合性検査に合格したpayloadだけを受け取る。ファイルや画像は開かず、
文章の意味、Markdownとの一致、Visual Preflight全体の完了は判定しない。
規則と互換性の境界は docs/audits/2026-11-05-instruction-validation.md を参照。
"""


SUPPORTED_ANNOTATION_TYPES = frozenset((
    "layout", "spacing", "copy", "style", "move", "resize", "add", "remove",
    "replace", "constraint", "behavior", "note",
))


def inspect_instructions(payload, *, mode, emit):
    """検査済みの出力データを読み、新しい診断と検査件数を返す。

    emit(code, path, message, severity) は呼び出し側の診断上限・表示規約を使う。
    warningCount/errorCountは省略前の総数。診断リストを別に蓄積しないため、
    入力順で線形走査し、検査による追加メモリを件数に比例して増やさない。
    """
    summary = dict(checkVersion="1.0", completed=True, passed=True,
                   checkedAnnotations=0, checkedCorrespondences=0,
                   warningCount=0, errorCount=0)

    def report(code, path, message, severity="warning"):
        summary["warningCount" if severity == "warning" else "errorCount"] += 1
        summary["passed"] = False
        emit(code, path, message, severity)

    for index, annotation in enumerate(payload["annotations"]):
        summary["checkedAnnotations"] += 1
        path = f"annotations.json.annotations[{index}]"
        identifier = annotation["id"]
        annotation_type = annotation["type"]

        if not annotation["instruction"].strip():
            description = ("Describe what must stay unchanged."
                           if annotation.get("doNotChange", False)
                           else "Add instruction text describing the requested change or context.")
            report("empty_instruction", path + ".instruction",
                   f"Annotation {identifier!r} has no instruction text. {description}")

        if (not any(field in annotation for field in ("rect", "beforeRect", "afterRect"))
                and not annotation.get("variantRects")):
            report("orphan_annotation", path,
                   f"Annotation {identifier!r} has no source region; add a rectangle identifying its location.")

        if annotation_type not in SUPPORTED_ANNOTATION_TYPES:
            report("unsupported_instruction_type", path + ".type",
                   f"Annotation {identifier!r} uses unsupported type {annotation_type!r}; "
                   "type-specific required fields could not be checked.")
        elif annotation_type == "move" and mode == "single":
            # beforeAfter は beforeRect/afterRect で移動を表す。single専用の
            # destinationを他モードへ新しく要求しない（spec07との互換性）。
            if "destinationRect" not in annotation and "destinationAnchor" not in annotation:
                report("missing_move_destination", path,
                       f"Annotation {identifier!r} is a single-image move without a destination; "
                       "add destinationRect or destinationAnchor. A moveDelta alone is not a destination.")
        elif annotation_type in ("copy", "replace"):
            if not annotation.get("before", "").strip() and not annotation.get("after", "").strip():
                report("missing_change_text", path,
                       f"Annotation {identifier!r} is {annotation_type!r} without before or after text; "
                       "provide at least one of them.")
        elif annotation_type == "behavior":
            if not annotation.get("behaviorSpec", {}).get("action", "").strip():
                report("missing_behavior_action", path + ".behaviorSpec.action",
                       f"Annotation {identifier!r} has no behavior action; "
                       "describe the intended result in behaviorSpec.action.")
        elif annotation_type == "constraint" and annotation.get("doNotChange") is not True:
            report("constraint_flag_mismatch", path + ".doNotChange",
                   f"Annotation {identifier!r} has type constraint but doNotChange is not true; "
                   "set doNotChange to true or correct the annotation type.")

    for index, correspondence in enumerate(payload.get("correspondences", [])):
        summary["checkedCorrespondences"] += 1
        if not correspondence["instruction"].strip():
            report("empty_correspondence_instruction",
                   f"annotations.json.correspondences[{index}].instruction",
                   f"Correspondence {correspondence['id']!r} has no instruction text; "
                   "describe how the target should relate to the reference image.", "error")

    return summary
