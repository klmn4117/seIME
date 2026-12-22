# seIME for Windows

seIMEは、[Meltype v1.8.0](https://github.com/meltype/Meltype/releases/tag/v1.8.0) をベースにした日英混在入力向けのIMEです。
かな漢字変換エンジンには [Mozc](https://github.com/google/mozc) を使用しています。
入力モードを切り替えずに書き進められ、変換と訂正の学習は端末内で行います。

## 動作環境

x64版のWindowsが対象です。64ビットのWindows PowerShellを使います。ZIPから導入する場合、Gitやコンパイラは不要です。

## ZIPからインストール（おすすめ）

1. [実行用ZIP（seIME-1.0.2-windows-x64.zip）をダウンロード](https://github.com/klmn4117/seIME/releases/download/v1.0.2-windows/seIME-1.0.2-windows-x64.zip)します。インストールに必要なダウンロードはこの1つだけです。
2. [リリース本文](https://github.com/klmn4117/seIME/releases/tag/v1.0.2-windows)のSHA-256と照合してから解凍します。解凍先はインストール後も残してください。
3. 解凍先の `seIME-windows-x64` フォルダーを64ビットのWindows PowerShellで開き、`.\Install-seIME.ps1` を実行します。登録にはWindowsの承認が必要です。Visual C++ランタイムが未導入の場合はMicrosoftから取得します。
4. `Start-seIME.cmd` を実行し、Windowsの入力ソース設定で seIME を選びます。

ダウンロード元とSHA-256を確認したZIPでもスクリプトが実行できない場合は、[PowerShellの実行ポリシー](https://learn.microsoft.com/ja-jp/powershell/module/microsoft.powershell.core/about/about_execution_policies)を確認してください。端末全体の設定変更は不要です。

## Gitからインストール

```powershell
git clone --single-branch --branch v1.0.2-windows https://github.com/klmn4117/seIME.git
cd seIME
.\Install-seIMEFromRelease.ps1
```

同じビルド済みZIPをダウンロード・検証して登録します。セットアップ完了時に表示されるフォルダーで `Start-seIME.cmd` を実行し、入力ソース設定で seIME を選びます。

## 旧版から更新

別の入力ソースに切り替え、旧seIMEを終了します。新しいZIPを別のフォルダーに展開し、新しいフォルダーで以下を実行します。

```powershell
.\Install-seIME.ps1 -PreviousPackage "C:\path\to\旧版のseIME-windows-x64"
```

新しいフォルダーの Start-seIME.cmd を起動し、使用中のアプリを開き直します。学習履歴は引き継がれます。

セットアップでは、現在のユーザーのスタートアップに seIME が登録されます。今すぐ使う場合は `Start-seIME.cmd` を実行してください。自動起動を無効にするには Windows のスタートアップ設定を使ってください。

## 基本操作

- **入力と確定**：日本語モードでは、`Space` を押さなくても入力しながらライブ変換されます。`Enter` で確定します。
- **再変換**：確定前に `Shift+Space` または矢印キーで候補選択に入ります。`←` `→` で再変換する箇所を移動し、`↑` `↓` で候補を選びます。
- **候補選択をやめる**：候補選択中に `Shift+Space` を押すと、確定せずに入力へ戻り、カーソルが末尾に移動します。
- **全角スペース**：日本語モードで未入力の時または確定後に `Shift+Space` を押すと全角スペースが入力されます。
- **英数入力**：seIMEを選択した状態で、半角/全角キーまたはCaps Lockキーを押すと、日本語入力と英数入力が切り替わります。

- **Windows Terminal**：コマンド入力欄では seIME による日本語変換を行いません。

## アンインストール

別の入力ソースに切り替えてからseIMEを終了します。管理者として開いた64ビットのWindows PowerShellで、セットアップ完了時に表示されたフォルダーへ移動して次を実行します。

```powershell
.\register-originalime-native-trial.ps1 -Unregister
```

自動起動を設定した場合は、通常のユーザーで `shell:startup` を開き、セットアップが作成した seIME のショートカットを削除してください。登録を解除しても、端末内の学習データは削除されません。

## ソースコード

v1.0.2の実行用ZIPに対応するソースとビルド手順は [v1.0.2-windows タグ](https://github.com/klmn4117/seIME/tree/v1.0.2-windows)にあります。リリースに GitHub が表示する `Source code (zip)` と `Source code (tar.gz)` は同じソースの別形式で、インストールには不要です。

## ライセンス

Meltypeを改変したseIMEのコードはGPL-3.0-or-laterです（2026年12月19日版）。[変更と著作権の通知](NOTICE.md)

[ライセンス](LICENSE) · [第三者ライセンス](THIRD-PARTY-NOTICES.md) · [初期語彙の出典](docs/SEIME_SEED_VOCABULARY.md)
