# UI Change Request

## Goal
サインイン画面の余白とコピーを整える。ロゴと法務文言は変更しない。

Canvas: 2880 x 1800 (image pixels, origin top-left), scale 2.0x

## Summary
Changes: 3 (copy: 1, spacing: 1, style: 1)
Priority: high 1, medium 2
Constraints (do not change): 2
In plain terms: 3 changes requested across 3 kinds, with 2 protected areas that must not change.

## Changes

### A1 - Spacing
Instruction: サインインボタン上の余白を 8px から 24px に広げる。
Target: x=1712, y=920, w=816, h=112
Before: ヘルパーテキストとボタンが詰まっている。
After: ボタンの上に 24px の余白がある。
Delta: margin-top 8px -> 24px
Priority: High

### A2 - Copy
Instruction: ヘルパーテキストを「メールアドレスとパスワードを入力してください。」に置き換える。
Target: x=1712, y=864, w=816, h=44
Before: アカウントにサインインして続行します。
After: メールアドレスとパスワードを入力してください。
Priority: Medium

### A3 - Style
Instruction: 「Google で続行」ボタンの角丸を 4px から 12px にする。
Target: x=1712, y=1132, w=816, h=124
Before: 角丸 4px。
After: 角丸 12px。
Priority: Medium

## Do not change
- A4: ロゴの形・配色・余白は変更しない。 (reason: brand-lock)
- A5: フッターの法務文言はそのまま維持する。 (reason: legal-lock)