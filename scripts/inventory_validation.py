"""manifest に未記載の共有フォルダ内 entry を、内容を開かずに検出する。

呼び出し元が既存の整合性検査に合格させた manifest と、開いた root directory
descriptor を渡す。README.md は暗黙の宣言。directory 宣言は内容を包括するため
ここでは再列挙せず、明示 file 宣言の親だけを追加で走査する。
機密情報、画像のマスク完了、宣言 directory 内の余分な内容は判定しない。
"""

import os
import stat


MAX_INVENTORY_ENTRIES = 10000
MAX_INVENTORY_DEPTH = 64


class _InventoryLimit(Exception):
    def __init__(self, path, message):
        self.path, self.message = path, message


def _declaration_tree(files):
    # None は宣言済み file/directory。dict は明示 file のために走査する親。
    # directory が先に宣言されていれば、その配下の個別宣言で範囲を狭めない。
    tree = {"README.md": None}
    nodes = 1
    for item in files:
        name = item["name"].rstrip("/")
        # 巨大な path を split して大量の要素を確保する前に深さを制限する。
        if name.count("/") >= MAX_INVENTORY_DEPTH:
            raise _InventoryLimit("manifest.json.files", "Inventory declarations exceed the 64-component path depth limit.")
        parts = name.split("/")
        parent = tree
        for index, component in enumerate(parts):
            if component not in parent:
                if nodes >= MAX_INVENTORY_ENTRIES:
                    raise _InventoryLimit("manifest.json.files", "Inventory declarations exceed the 10,000 path-node limit.")
                nodes += 1
                parent[component] = {}
            if index == len(parts) - 1:
                parent[component] = None
            elif parent[component] is None:
                break
            else:
                parent = parent[component]
    return tree


def inspect_inventory(root_fd, files, *, emit):
    """限定した共有範囲の照合結果を返す。root_fd は呼び出し元が閉じる。

    emit(code, path, message, severity) は診断を記録できた場合 True、省略した
    場合 False を返す。既存の issue_limit error を利用し、省略があれば
    completed=False にする。上限内で走査は続け、未記載件数は省略前の総数を返す。
    checkedDirectories/checkedEntries は列挙に成功して照合した範囲の件数。
    列挙失敗・上限到達中の directory の不定な部分集合は照合しない。
    """
    summary = dict(checkVersion="1.0", completed=True, passed=True,
                   checkedDirectories=0, checkedEntries=0, unlistedEntries=0,
                   warningCount=0, errorCount=0)
    entries_seen = 0
    diagnostic_limited = False

    def report(code, path, message, severity="error", *, incomplete=False):
        nonlocal diagnostic_limited
        summary["warningCount" if severity == "warning" else "errorCount"] += 1
        if incomplete:
            summary["completed"] = False
        if not emit(code, path, message, severity) and not diagnostic_limited:
            # Validator は省略開始時に issue_limit(error) を一度だけ追加する。
            diagnostic_limited = True
            summary["completed"] = False
            summary["errorCount"] += 1

    def walk(directory_fd, declared, prefix):
        nonlocal entries_seen
        names = []
        try:
            with os.scandir(directory_fd) as entries:
                for entry in entries:
                    if entries_seen >= MAX_INVENTORY_ENTRIES:
                        raise _InventoryLimit(prefix or ".", "Inventory scan exceeds the 10,000 directory-entry limit; this directory was not checked.")
                    entries_seen += 1
                    names.append(entry.name)
        except OSError as error:
            report("inventory_incomplete", prefix or ".",
                   f"Cannot list directory entries ({error.strerror or type(error).__name__}).",
                   incomplete=True)
            return
        summary["checkedDirectories"] += 1
        summary["checkedEntries"] += len(names)
        for name in sorted(names):
            location = f"{prefix}/{name}" if prefix else name
            if name not in declared:
                # 名前だけを見る。未知 file/link/FIFO の stat・open や、未知 dir
                # への再帰は不要であり、内容やリンク先へはアクセスしない。
                summary["unlistedEntries"] += 1
                report("unlisted_entry", location,
                       "Entry is not declared in manifest.json.files; review it before sharing this folder.",
                       "warning")
            elif declared[name] is not None:
                try:
                    info = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
                    if stat.S_ISLNK(info.st_mode):
                        report("inventory_incomplete", location,
                               "A required parent directory is a symbolic link; its contents were not inspected.",
                               incomplete=True)
                        continue
                    if not stat.S_ISDIR(info.st_mode):
                        report("inventory_incomplete", location,
                               "A required parent is not a directory; its contents were not inspected.",
                               incomplete=True)
                        continue
                    child_fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK,
                                       dir_fd=directory_fd)
                except OSError as error:
                    report("inventory_incomplete", location,
                           f"Cannot open a required parent directory without following links ({error.strerror or type(error).__name__}).",
                           incomplete=True)
                    continue
                try:
                    walk(child_fd, declared[name], location)
                finally:
                    os.close(child_fd)

    try:
        tree = _declaration_tree(files)
        walk(root_fd, tree, "")
    except _InventoryLimit as error:
        report("resource_limit", error.path, error.message, incomplete=True)
    summary["passed"] = summary["completed"] and summary["warningCount"] == 0 and summary["errorCount"] == 0
    return summary
