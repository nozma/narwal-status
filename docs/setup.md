# セットアップと更新

[README](../README.md) に戻る

macOS 13 以上と Swift 5.9 以上が必要です。初回の署名用 ID の作成には Python 3 を使います。外部の Swift パッケージは不要です。日本アカウントと所有する Freo Z10（無印）を用意し、リポジトリのルートで実行してください。

## 初回のセットアップ

### 1. 読み取り用 CLI をインストールする

署名用の ID は Mac ごとに 1 回作成します。すでに `Narwal Status Local Signing` がある場合は 1 行目を省略してください。

```sh
/usr/bin/python3 -I scripts/create-signing-identity.py
./scripts/install.sh
```

- 署名用 ID は `Narwal Status Local Signing` です。Mac 標準の OpenSSL で署名専用の自己署名証明書（5 年）を生成し、秘密鍵をエクスポート不可でユーザーのキーチェーンに取り込みます。システムの信頼設定は変更しません。
- **ビルド時の署名許可**は Narwal アカウントへのアクセス許可とは別です。インストール中に `codesign` が専用の署名鍵を使う場合は「許可」で進められます。「常に許可」は不要です。鍵名が `Imported Private Key` と表示される場合があります。この汎用名や表示回数だけで判断せず、署名を開始した覚えがない場合や対象が不明な場合は許可しないでください。普段の実行には署名鍵を使いません。

### 2. アカウントを登録する

```sh
./bin/narwal-status setup
./bin/narwal-status check-access
```

- `setup` では所有する無印 Z10 のアプリ表示名、日本アカウントのメールアドレス、パスワードを順に非表示で入力します。自分の 1 台しか登録していない場合だけ表示名を省略できます。機種と所有者を事前に確認し、共有機は指定しないでください。
- 認証情報はユーザーのキーチェーンの `narwal-status`（アカウント `jp`）に保存します。引数・チャットには入れないでください。トークンは実行中だけ保持します。

### 3. 読み取りを試す

`check-access` が `{"authorized":true}` を返したら、次のコマンドで消耗品を取得します。ここで初めて Narwal に接続します。

```sh
./bin/narwal-status status
```

`parts` に部品ごとの使用時間や残り寿命が入ります。案内文だけの部品があると `partial` になることがあります。[出力の読み方](commands.md#status)も参照してください。

## キーチェーンの確認

`status`、引数なし、`live`、`tanks`、`supplies`、`reminders` の実行ではキーチェーンの確認画面を出しません。許可が必要なら通信前に終了し、標準エラーに `{"error":"authorization_required","stage":"keychain"}` を返します。**状態の取得だけでパスワード入力を求められた場合はキャンセルしてください。**

| コマンド | 動作 | 操作が必要な場合 |
| --- | --- | --- |
| `./bin/narwal-status check-access` | 通信せず保存済みの項目を読めるか確認 | 成功時は `{"authorized":true}`。自動で再認証しません |
| `./bin/narwal-status authorize` | 既存の項目へのアクセスを対話的に確認。通信なし | `authorization_required` のとき、Mac のターミナルで自分で実行 |
| `./bin/narwal-status setup` | 初回登録または登録内容の更新。通信なし | `setup_required` のとき、またはアカウントや機器を変更したとき |

`authorize` を自分で実行した直後に、要求元が **narwal-reader**、対象が **narwal-status** の場合に限り、継続利用するには「常に許可」を選びます。「許可」だけでは今回限りです。別プロセスで `check-access` を実行して確認します。キーチェーンがロック中なら、先に Mac 側でロックを解除します。

## 更新

- 通常の更新は `./scripts/install.sh` です。署名を検証し、変更のない成果物は再署名しません。普段の状態確認には `bin/` を使います。
- `narwal-status` では `bin/narwal-reader` だけがキーチェーンの読み取りと REST・MQTT 通信を担当し、各コマンドに必要な部品データや状態値と取得時刻だけを CLI に渡します。常駐しません。CLI は起動前に両方の署名と識別子、署名証明書の一致を検証します。
- 通常の更新では既存の reader を維持します。消耗品専用の旧版から更新するときや、読み取り側・通信形式の変更を反映するときは `./scripts/install.sh --update-reader` を使い、`check-access` で確認します。reader を置き換えた場合は再度 `authorize` が必要になることがあります。

一時的なキーチェーン項目を使った試験では、同じ自己署名証明書と識別子でも読み取り側のコードが変わると非対話の読み取りが拒否されました。

## 操作用コマンドの導入と更新

[Dot・Muse との連携例](integrations.md)で使う `narwal-remote` の導入手順です。`narwal-status` で状態を読むだけなら、ここから先の操作は不要です。

読み取り用 CLI の導入後、操作を有効にするときだけ Mac の所有者が次を実行します。

```sh
./scripts/install.sh --remote-only
./bin/narwal-remote check-access
```

読み取り側は更新しません。操作用コマンドが `authorization_required` を返したときは、Mac のターミナルで `./bin/narwal-remote authorize` を実行し、要求元が **narwal-remote**、対象が **narwal-status** の場合のみ、継続利用には「常に許可」を選びます。`check-access` と `./bin/narwal-remote preview` で操作せず確認できます。通常実行で認証ダイアログは開きません。

操作には Mac のログインユーザーの権限を使います。同じユーザーで動く他のプログラムも操作コマンドを実行できます。発話が操作の依頼かどうかの判断は Dot と Muse が行います。リモート操作を一時的に無効にするには `bin/narwal-remote` の実行権限を外します。すでに始まった清掃の終了には本体かアプリを使ってください。

## 開発時の確認

- `swift test` は認証・通信・署名鍵を使わずに実行できます。既存のログインキーチェーンで対話を抑止するため、macOS の非推奨 API を限定的に使っています。ビルド時に警告が出ます。抑止に失敗したら読み取りを中止します。
- CLI のソース変更後、更新前に `./scripts/verify-rebuild.sh` を実行すると、再ビルドと署名を行い、更新前後の `check-access` と両方の実行ファイルのハッシュを確認します。通信はしません。CLI のハッシュが変わらない場合は検証未成立で終了コード 2 です。
