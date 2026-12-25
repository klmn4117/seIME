# seIME for macOS

seIMEは、[Meltype v1.8.0](https://github.com/meltype/Meltype/releases/tag/v1.8.0) をベースにした日英混在入力向けのIMEです。
かな漢字変換エンジンには [Mozc](https://github.com/google/mozc) を使用しています。
入力モードを切り替えずに書き進められ、変換と訂正の学習は端末内で行います。

## 動作環境

Appleシリコン搭載のMacが対象です。ビルド対象はmacOS 14以降で、実機ではmacOS 27で確認しています。初回は Python 3.9 以降、AppleのCommand Line Tools、インターネット接続、数GBの空き容量が必要です。

## インストール

1. [macOS版のソースZIPをダウンロード](https://github.com/klmn4117/seIME/archive/refs/tags/v1.0.3-macos.zip)し、解凍します。
2. ターミナルで解凍したフォルダーに移動し、次を実行します。

```sh
bash setup.sh --install
```

スクリプトが必要な依存部品を取得し、seIMEをこのMacでビルドしてインストールします。次回のログインからseIMEの変換エンジンが自動で起動します。入力ソースの切り替えは手動です。Command Line Toolsが未導入なら、先に `xcode-select --install` を実行してください。既存の `seIME.app` は上書きされません。更新する場合は入力ソースを一度「ABC」に切り替え、`~/Library/Input Methods/seIME.app` を別の場所に移してからセットアップを実行してください。学習履歴は別に保存されているため、アプリを移しても残ります。

Gitを使う場合は、ZIPの代わりに同じバージョンを取得できます。

```sh
git clone --depth 1 --branch v1.0.3-macos https://github.com/klmn4117/seIME.git
cd seIME
bash setup.sh --install
```

### v1.0.2からの自動起動設定の修正

v1.0.2でログイン後に入力キー表示や再変換候補のウィンドウが表示されない場合は、v1.0.3のソースを取得し、そのフォルダーで次を実行してください。

```sh
bash setup.sh --repair-login-start
```

アプリ本体を置き換えずに自動起動設定のみを更新します。入力を確定してからログアウトし、再ログインすると新しい起動設定が反映されます。学習履歴は保持されます。

## 入力を切り替える

1. システム設定 → キーボード → テキスト入力の「編集」→「＋」→「日本語」で **seIME** を追加します。
2. プライバシーとセキュリティ → アクセシビリティ（macOS 27では「デバイスの制御とデータへのアクセス」）で **seIME** を許可します。一覧になければ「＋」から `~/Library/Input Methods/seIME.app` を追加します。
3. 入力メニューで seIME を選びます。

## 基本操作

- **入力と確定**：日本語モードでは、`Space` を押さなくても入力しながらライブ変換されます。`Enter` で確定します。
- **再変換**：確定前に `Shift+Space` または矢印キーで候補選択に入ります。`←` `→` で再変換する箇所を移動し、`↑` `↓` で候補を選びます。
- **候補選択をやめる**：候補選択中に `Shift+Space` を押すと、確定せずに入力へ戻り、カーソルが末尾に移動します。
- **全角スペース**：日本語モードで未入力の時または確定後に `Shift+Space` を押すと全角スペースが入力されます。
- **英数入力**：macOSの入力メニューから「ABC」に切り替えます。日本語入力に戻るときは「seIME」を選びます。macOS標準の「ターミナル」では、seIMEを選んでいても変換せず入力をそのまま渡します。

## アンインストール

別の入力ソースに切り替えてから、入力ソース一覧で seIME を削除し、`~/Library/Input Methods/seIME.app` を取り除きます。自動起動の設定ファイル `~/Library/LaunchAgents/io.github.klmn4117.inputmethod.seIME.login.plist` も削除します。アプリを削除しても、端末内の学習データは削除されません。

## ライセンス

Meltypeを改変したseIMEのコードはGPL-3.0-or-laterです（2026年12月19日版）。[変更と著作権の通知](NOTICE.md)

[ライセンス](LICENSE) · [第三者ライセンス](THIRD-PARTY-NOTICES.md) · [初期語彙の出典](docs/SEIME_SEED_VOCABULARY.md)
