# seIME (シーム)｜日英混在入力

seIMEは、[Meltype v1.8.0](https://github.com/meltype/Meltype/releases/tag/v1.8.0) をベースにした日英混在入力向けのIMEです。
かな漢字変換エンジンには [Mozc](https://github.com/google/mozc) を使用しています。

<br>

## seIMEの特徴

- **専門用語が混じっても、入力モードはそのまま。** <br>
  「softmin関数」や「mainブランチにmergeする」のように、分野特有の英語が日本語の文中に出てきても、`Space`キーを押したり入力モードを切り替えたりせずにライブ変換できます。

- **同じ文脈で、同じ誤変換を繰り返しにくい。** <br>
  ユーザーが明示的に訂正した候補には強い重みを付け、軽量のTransformerで似ていると判断された文脈では訂正後の候補を優先します。変換と学習は端末内で行います。

- **ターミナルではコマンドを英字のまま入力。** <br>
  動作確認したWindows・macOSのターミナルでは、入力ソースを切り替え忘れてもコマンドが意図せず変換されません。

<br>

## リリース

- [Windows版（x64）](https://github.com/klmn4117/seIME/releases/tag/v1.0.2-windows)
- [macOS版（Appleシリコン）](https://github.com/klmn4117/seIME/releases/tag/v1.0.2-macos)

## 対応OS

- [Windows（x64）](https://github.com/klmn4117/seIME/tree/windows)
- [macOS（Appleシリコン）](https://github.com/klmn4117/seIME/tree/macos)
