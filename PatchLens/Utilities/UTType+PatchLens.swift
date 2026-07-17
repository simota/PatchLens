import UniformTypeIdentifiers

extension UTType {
    /// `.patchlens` プロジェクトパッケージの独自タイプ。Info.plist の
    /// UTExportedTypeDeclarations（`com.apple.package` 準拠）に対応する。
    /// Open/Save パネルでパッケージを単一ファイルとして扱うために使う。
    static var patchLensProject: UTType {
        UTType(exportedAs: "com.patchlens.project")
    }
}
