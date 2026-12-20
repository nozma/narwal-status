# narwal-status

日本アカウントの Freo Z10（無印）向けの非公式 CLI です。`narwal-status` は実行時にだけ稼働状態、消耗品やタンクの情報を読み取ります。Dot・Muse からの清掃操作と交換後の個別リセットには別の `narwal-remote` を使います。macOS 13 以上、Swift 5.9 以上を使います。外部パッケージは不要です。

## 普段の使い方

```sh
# リポジトリのルートで実行
./bin/narwal-status status     # 消耗品とお手入れ案内（REST、引数なしでも同じ）
./bin/narwal-status live       # 現在の電池残量・充電・稼働状態（MQTT）
./bin/narwal-status tanks      # ステーションの清水・汚水タンクの状態（MQTT）
./bin/narwal-status supplies   # ステーションのダストバッグ健全度・洗剤の状態（MQTT）
./bin/narwal-status reminders  # 本体が現在報告している清掃・交換リマインダー（MQTT）
```

`status`、引数なし、`live`、`tanks`、`supplies`、`reminders` の実行ではキーチェーンの確認画面を出しません。許可が必要なら通信前に終了し、標準エラーに `{"error":"authorization_required","stage":"keychain"}` を返します。**状態の取得だけでパスワード入力を求められた場合はキャンセルしてください。**

| コマンド | 動作 | 操作が必要な場合 |
| --- | --- | --- |
| `./bin/narwal-status check-access` | 通信せず保存済みの項目を読めるか確認 | 成功時は `{"authorized":true}`。自動で再認証しません |
| `./bin/narwal-status authorize` | 既存の項目へのアクセスを対話的に確認。通信なし | `authorization_required` のとき、Mac のターミナルで自分で実行 |
| `./bin/narwal-status setup` | 初回登録または登録内容の更新。通信なし | `setup_required` のとき、またはアカウントや機器を変更したとき |

- `authorize` を自分で実行した直後に、要求元が **narwal-reader**、対象が **narwal-status** の場合に限り、継続利用するには「常に許可」を選びます。「許可」だけでは今回限りです。別プロセスで `check-access` を実行して確認します。キーチェーンがロック中なら、先に Mac 側でロックを解除します。
- `setup` では所有する無印 Z10 のアプリ表示名、日本アカウントのメールアドレス、パスワードを順に非表示で入力します。自分の 1 台しか登録していない場合だけ表示名を省略できます。共有機は指定しないでください。機種・所有者の自動判定はありません。
- 認証情報はユーザーのキーチェーンの `narwal-status`（アカウント `jp`）に保存します。引数・チャットには入れないでください。トークンは実行中だけ保持します。

## Dot と Muse からの確認・操作

Dot 用の[スキル定義](integrations/dot/narwal-status/SKILL.md)と Muse 用の[HTTP モジュール](integrations/muse/README.md)を提供します。利用者は実行環境を別途準備してください。Muse には認証と操作ごとの認可を行う Bridge が必要です。Bridge 本体や環境別の設定は同梱していません。

読み取り・操作用の署名済み CLI を導入後、リポジトリのルートで `python3 -I scripts/link-bin.py` を実行します。リポジトリ外の `~/Library/Application Support/Narwal Status/bin` からこのリポジトリの `bin/` へのリンクを作成します。別のリンクやファイルは上書きしません。リポジトリを移動した場合はリンク先を確認し、古いリンクを外してから再実行してください。

| 依頼内容 | Muse 用の HTTP 要求 | 実行内容 |
| --- | --- | --- |
| 現在の稼働状態 | `GET /narwal/v1/live` | `narwal-status live` |
| 清水・汚水タンクの状態 | `GET /narwal/v1/tanks` | `narwal-status tanks` |
| 消耗品・お手入れ | `GET /narwal/v1/status` | `narwal-status status` |
| 本体の清掃・交換リマインダー | `GET /narwal/v1/reminders` | `narwal-status reminders` |
| ステーションのダストバッグ健全度・洗剤類の状態 | `GET /narwal/v1/supplies` | `narwal-status supplies` |
| リセット前の確認 | `GET /narwal/v1/replacements/PART/preview` | `narwal-remote replace-preview PART` |
| 交換済みの 1 部品のリセット | `POST /narwal/v1/replacements/PART/reset` | `narwal-remote replace-reset PART ID` |
| 「今、掃除を開始できる？」 | `GET /narwal/v1/controls` | `narwal-remote preview`（操作なし） |
| 「掃除機をスタートして」 | `POST /narwal/v1/start` | `narwal-remote start UUID` |
| 「掃除機を止めて」 | `POST /narwal/v1/stop` | `narwal-remote stop UUID` |
| 「ステーションに戻して」 | `POST /narwal/v1/dock` | `narwal-remote dock UUID` |

「掃除機の清水タンクと汚水タンクはどう？」なら `tanks` を 1 回使います。汚水タンクの `full_or_not_installed` は「満水または未装着」と伝えます。水量の割合や原因は推定しません。

「掃除機で今、清掃や交換が必要な部品は？」なら `reminders` だけを使います。「掃除機の紙パックの健全度と洗剤の状態を教えて」なら `supplies` だけを使います。「掃除機の消耗品を全部確認して」なら `reminders`、`status`、`supplies` を順に 1 回ずつ読み、取得時刻を分けます。ダストボックスのお手入れ案内は `status` にあります。

開始はドック待機中から全域の静音吸引 1 回です。清掃は完了または終了指示まで続きます。終了だけではその場で待機します。帰還はドック外で待機中に使います。清掃中に両方を行うときは「掃除を終えてステーションに戻して」と伝えてください。終了後の状態を確認してから、必要な場合だけ帰還を指示します。一時停止・再開・設定変更はこの経路にはありません。

- 状態の質問や引用・通知だけでは操作しない運用です。実行直前に現在の状態を読み、開始・終了・帰還それぞれの条件に合わなければ送信しません。
- 清掃の開始・終了・帰還は各操作に UUIDv4 を 1 つ使います。これは重複防止のための依頼番号です。Mac 側で受け付けた番号は `~/Library/Application Support/Narwal Status/requests/` に空ファイルとして記録し、24 時間が経過したものを次回の操作時に削除します。異なる番号の依頼は別の操作として扱います。
- `outcome=verified` は機器の状態変化を確認したことを示します。結果不明、重複、通信エラー時は再送せず `live` で確認します。必要な場合は本体か Freo アプリで停止してください。認証エラー時の再認証は Mac の所有者だけが行います。
- [Muse Bridge の接続仕様とテスト](integrations/muse/README.md)

### Dot・Muse で交換後のカウンターを確認・リセットする

「メインブラシのリセット前の状態を確認して」や「3 部品ともプレビューして」なら、読み取りだけを行います。対象はサイドブラシ（`side-brush`）、メインブラシ（`main-brush`）、モップ（`mop`）です。Dot が使う署名済みコマンドは次のとおりです。

```sh
./bin/narwal-remote replace-preview side-brush
./bin/narwal-remote replace-preview main-brush
./bin/narwal-remote replace-preview mop
```

- `before` に対象の使用時間、基準、ボタン、交換コードの有無を返します。`eligible` は送信前の条件だけを示します。`reference_only` のコードはこの機種では対応未確認です。部品とコードの対応、照合項目は下の手動用 CLI と同じです。
- **リセットは実機未検証で、使用時間の復元はできません。** プレビューの説明を受けた後、実物を交換済みで「サイドブラシを交換したので、今サイドブラシのカウンターをリセットして」のように本人が明示したときだけ 1 部品を試します。交換報告、質問、引用、通知、一括指示だけでは実行しません。
- `eligible=true` の最新の `preview_id` を、Dot は `narwal-remote replace-reset PART ID` の ID、Muse は `Idempotency-Key` に使います。PART は上の英字名 1 つです。Muse はさらに `X-Narwal-Confirm` に `reset PART` を指定します。番号は Dot と Muse 共通で部品別に 5 分・1 回だけ有効です。期限切れや別のプレビューによる失効後は、再確認し本人の新たな指示を待ちます。
- Mac の `~/Library/Application Support/Narwal Status/requests/` に部品ごとに最新 1 件の番号、発行時刻と機器・対象・カウンター・通知を照合するハッシュを保存します。実行時は通信前に番号を消費し、再取得した機器や値の不一致、ドック待機の解除、エラー等があれば送信を中止します。
- 送信は最大 1 回です。応答と再取得した結果の両方を照合します。成功と伝えるのは `outcome=verified` の場合だけです。結果不明や他項目の変化は再送せず、Freo アプリの「消耗品管理」で確認します。

## 初回インストールと更新

固定署名の準備は Mac ごとに 1 回だけ行います。すでに専用の署名用 ID がある場合は 1 行目を省略します。

```sh
/usr/bin/python3 -I scripts/create-signing-identity.py
./scripts/install.sh
./bin/narwal-status check-access
```

- 署名用 ID は `Narwal Status Local Signing` です。Mac 標準の OpenSSL で署名専用の自己署名証明書（5 年）を生成し、秘密鍵をエクスポート不可でユーザーのキーチェーンに取り込みます。システムの信頼設定は変更しません。
- **ビルド時の署名許可**は上のアカウント許可と別です。インストール中に `codesign` が専用の署名鍵を使う場合は「許可」で進められます。「常に許可」は不要です。鍵名が `Imported Private Key` と表示される場合があります。この汎用名や表示回数だけで判断せず、署名を開始した覚えがない場合や対象が不明な場合は許可しないでください。普段の実行には署名鍵を使いません。
- 通常の更新は `./scripts/install.sh` です。署名を検証し、変更のない成果物は再署名しません。普段の状態確認には `bin/` を使います。
- `narwal-status` では `bin/narwal-reader` だけがキーチェーンの読み取りと REST・MQTT 通信を担当し、各コマンドに必要な部品データや状態値と取得時刻だけを CLI に渡します。常駐しません。CLI は起動前に両方の署名と識別子、署名証明書の一致を検証します。
- 通常の更新では既存の reader を維持します。読み取り側や通信形式の変更を反映するときだけ `./scripts/install.sh --update-reader` を使い、`check-access` で確認します。reader を置き換えた場合は再度 `authorize` が必要になることがあります。
- `swift test` は認証・通信・署名鍵を使わずに実行できます。既存のログインキーチェーンで対話を抑止するため、macOS の非推奨 API を限定的に使っています。ビルド時に警告が出ます。抑止に失敗したら読み取りを中止します。
- CLI のソース変更後、更新前に `./scripts/verify-rebuild.sh` を実行すると、再ビルドと署名を行い、更新前後の `check-access` と両方の実行ファイルのハッシュを確認します。通信はしません。CLI のハッシュが変わらない場合は検証未成立で終了コード 2 です。

一時的なキーチェーン項目を使った試験では、同じ自己署名証明書と識別子でも読み取り側のコードが変わると非対話の読み取りが拒否されました。

### 操作用コマンドの導入・更新

読み取り用 CLI の導入後、操作を有効にするときだけ Mac の所有者が次を実行します。

```sh
./scripts/install.sh --remote-only
./bin/narwal-remote check-access
```

読み取り側は更新しません。操作用コマンドが `authorization_required` を返したときは、Mac のターミナルで `./bin/narwal-remote authorize` を実行し、要求元が **narwal-remote**、対象が **narwal-status** の場合のみ、継続利用には「常に許可」を選びます。`check-access` と `./bin/narwal-remote preview` で操作せず確認できます。通常実行で認証ダイアログは開きません。

操作コマンドは同じログインユーザーの権限を持つプログラムから利用できます。操作を一時的に無効にするには bin/narwal-remote の実行権限を外します。すでに始まった清掃の終了には本体かアプリを使ってください。

## 現在の稼働状態を読む `live`

**消耗品専用の旧版から更新するときは、今回だけ `./scripts/install.sh --update-reader` で両方を更新**し、`./bin/narwal-status check-access` で許可を確認します。アカウントの再登録は不要です。

実行ごとに対象の 1 台に基本状態を 1 回照会し、応答を受け取ったら接続を閉じます。ドックで待機している場合の出力例です。以下の JSON の日時と測定値にはサンプルを使っています。

```json
{
  "fetched_at": "2000-01-01T00:00:00Z",
  "status": "ok",
  "battery_percent": 92,
  "charging_status": "not_charging",
  "station_contact": "docked",
  "task": "idle",
  "idle_status": "low_power_in_station",
  "paused": null
}
```

- `fetched_at` は Mac が応答を受け取った時刻（UTC）です。残量、充電状態、ドック接触、主タスクは独立しています。残量 100% でも `charging_status` は実際の応答から決めます。`not_charging` は充電していない状態、`full` は満充電の通知です。
- `task` は主タスクです。`idle` は待機中、`vacuuming` は吸引、`mopping` は水拭き、`returning_to_dock` は帰還を表します。`idle_status` は待機中の詳細、`paused` は明示された一時停止フラグです。欠測、未対応の値、範囲外の残量は `null` です。進捗や残り時間は取得しません。
- 主要 4 項目がそろうと `ok`、一部だけなら `partial`（いずれも終了コード 0）、有効な値のない応答は `no_data`（2）です。通信や解析に失敗すると、標準エラーに段階とエラー種別を返します（1）。MQTT の待ち時間は接続開始から最大 25 秒で、応答がなければ `{"error":"timeout","stage":"mqtt"}` です。過去の値は返しません。

## 清水・汚水タンクの状態を読む `tanks`

`./bin/narwal-status tanks` はステーションの清水・汚水タンクの状態を 1 回の MQTT 照会で取得します。旧版から更新する場合は `./scripts/install.sh --update-reader` を実行し、`./bin/narwal-status check-access` で読み取り許可を確認してください。

出力例です（模擬データ）。

```json
{
  "fetched_at": "2000-01-01T00:00:10Z",
  "status": "ok",
  "clean_water_tank": {"code": 1, "status": "normal"},
  "dirty_water_tank": {"code": 1, "status": "normal"}
}
```

| 本体の `code` | 清水 `clean_water_tank.status` | 汚水 `dirty_water_tank.status` |
| --- | --- | --- |
| 1 | `normal` 正常 | `normal` 正常 |
| 2 | `empty` 空 | `full_or_not_installed` 満水または未装着 |
| 3 | `not_installed` 未装着 | `abnormal` 異常 |
| 4 | `abnormal` 異常 | `null` 不明 |

**汚水タンクのコード 2 では、満水と未装着を区別できません。** 必要ならタンクの装着と水量の両方を確認してください。CLI は補足コードや別のタンクの状態から原因を推定しません。水量の割合も算出しません。

- `fetched_at` は応答の受信時刻（UTC）です。タンクの状態が欠測なら `code` と `status` はともに `null` です。明示された 0 や未対応の番号は `code` に残し、状態名は `null` にします。
- 最上位の `status` は取得結果です。両方の状態を読めたら `ok`、片方だけなら `partial`（いずれも終了コード 0）、どちらも不明なら `no_data`（2）です。通信・解析エラーは終了コード 1 です。`ok` はタンクの正常性を表しません。
- 実機で確認したのは両方のコード 1 です。他の状態は [有志実装のコード定義](https://github.com/jverret1989/Narwal-Cloud/blob/a03ba04cb5ba798e467ecd729f18f6fe3d18c6f7/live_protocol.py#L177-L178) に基づき、模擬応答で確認しています。`swift test --filter TankTests` は認証や実機通信なしで実行できます。

## ダストバッグと洗剤の状態を読む `supplies`

旧版からの更新時は `./scripts/install.sh --update-reader` で読み取り用の 2 本を更新し、`./bin/narwal-status check-access` で許可を確認します。以降は `./bin/narwal-status supplies` で対象機の基本状態を 1 回だけ照会します。`live` と `status` の JSON は従来どおりです。

出力例です（模擬データ）。

```json
{
  "fetched_at": "2000-01-01T00:00:20Z",
  "status": "ok",
  "station_dust_bag": {"status": "installed", "health_score": 83},
  "detergent": {"status": "installed_not_empty", "remaining_percent": null},
  "heavy_duty_detergent": {"status": "not_installed", "remaining_percent": null},
  "wood_floor_maintenance_solution": {"status": null, "remaining_percent": null}
}
```

| 項目 | 読み方 |
| --- | --- |
| `station_dust_bag` | ステーション側のバッグ。装着済み `installed`、交換推奨 `replacement_suggested`、未装着 `not_installed`、異常 `abnormal`。装着済み・交換推奨のときだけ、0〜100 の健全度スコアを表示します。空き容量や交換までの日数は不明です。交換推奨は本体の状態コードで判定します。 |
| `detergent` | 通常洗剤。装着済みで空ではない `installed_not_empty`、未装着 `not_installed`、空 `empty`、残りわずか `running_low`、使用していない `not_in_use`。残量率は取得できず常に `null` です。 |
| `heavy_duty_detergent` | 強力洗剤。通常洗剤と同じ状態のうち `not_in_use` を除く 4 種類です。未装着・状態不明・欠測時の残量率は `null` です。 |
| `wood_floor_maintenance_solution` | フローリング用メンテナンス液。基本状態のフィールド 38 との対応が未確認のため、状態・残量率ともに `null` です。 |

**実機で確認した点**　通常洗剤と強力洗剤の状態コード 1 は、それぞれ異なる意味を持ちます。強力洗剤が未装着でも残量欄に数値が返るため、未装着時は残量を表示しません。

**実機で未確認の点**　強力洗剤を装着したときの残量精度、バッグの交換推奨、洗剤の空・残りわずかは未検証です。強力洗剤の `remaining_percent` は本体が明示した値のうち、`installed_not_empty` で 1〜100、`running_low` で 1〜99、`empty` で 0 の場合のみ採用します。これは矛盾する値を除くための CLI 側の条件です。状態から残量を計算しません。

`fetched_at` は応答の受信時刻（UTC）です。バッグと洗剤 2 種の状態、および上記の条件で表示対象になる数値がそろえば `ok`、一部のみなら `partial`（いずれも終了コード 0）です。3 種の状態を 1 つも判定できなければ `no_data`（2）、通信・解析エラーは 1 です。未知の状態は `null` です。

認証なしのテストは `swift test --filter SupplyTests` で実行できます。模擬応答と、欠測・異常値・未対応コードを検証します。

## 清掃・交換リマインダーを読む `reminders`

`./bin/narwal-status reminders` は、日本アカウントで選択した 1 台に MQTT で 1 回だけ照会します。旧版からの更新には `./scripts/install.sh --update-reader` を使い、`./bin/narwal-status check-access` で許可を確認してください。

出力例です（模擬データ）。

```json
{
  "fetched_at": "2000-01-01T00:00:30Z",
  "status": "ok",
  "cleaning": [],
  "replacement": [{"code": 3, "name": "Anti-tangle side brush"}]
}
```

- `cleaning` は清掃・点検対象（`maintainItems`）、`replacement` は交換対象（`replaceItems`）です。`fetched_at` は応答を受信した時刻（UTC）です。
- 2 つの一覧では同じ番号でも意味が異なります。実機の交換対象と REST の交換目安を照合できたのは、交換コード 3 のサイドブラシだけです。たとえば清掃側で 3 が返ったら `{"code":3,"name":null}` と表示します。未確認の番号も順序・重複を保って返します。
- 全件の名前が確認済みなら `ok`、未確認の番号を含めば `partial` です。どちらも終了コードは 0 です。有効な消耗品情報の中に対象がなければ空配列を返し、両方が空でも `ok` です。消耗品情報そのものが欠落した場合や不正な応答、機器エラー、通信失敗では標準エラーに理由を返して終了します（1）。
- 一覧で分かるのは現在本体が報告した対象だけです。個々の部品の通知対応、Freo アプリの既読状態、次回通知時刻は判定しません。`status` の使用時間や残り寿命から通知を補うこともありません。既読化・リセットは行いません。

認証・実機通信なしで `swift test --filter ReminderTests` を実行できます。模擬応答、未確認の番号、空の一覧、破損したデータを検証します。

## 消耗品を読む `status`

標準出力に JSON を 1 件返します。`fetched_at` は Mac が応答を受け取った時刻（UTC）です。`parts` の各部品について、`maintenance.kind` で情報の種類を区別します。

| `kind` | 対象 | 判定内容 |
| --- | --- | --- |
| `replacement` | サイドブラシ、モップ、メインブラシ | 交換目安の使用時間に達したか |
| `cleaning` | 清掃トレイ | 清掃目安の使用時間に達したか |
| `guidance` | ダストバッグ、フィルター、センサーなど | 案内文のみ。数値があっても時期は判定しません |
| `null` | 分類できず、案内文もない部品 | 不明 |

清掃トレイで基準まで残り 1 時間の場合の `maintenance` の例です（模擬値）。

```json
{
  "kind": "cleaning",
  "guidance": "Clean regularly.",
  "seconds_until_threshold": 3600,
  "threshold_reached": false,
  "reminder_active": null
}
```

- `guidance` は API の案内文（`subtitle`）です。英語で返る場合があります。部品名や案内文から時期を推測しません。
- `threshold_reached` は使用時間が基準以上なら `true`、未満なら `false` です。`seconds_until_threshold` は基準までの残り使用秒数で、到達後は 0 です。判定対象外、欠測、無効値の場合は両方とも `null` です。
- `reminder_active` はアプリでの通知状態です。消耗品一覧からは確認できないため常に `null` です。次回通知日時も算出しません。
- 従来の `name`、`usage_seconds`、`total_seconds` は部品名と API のカウンター値です。`remaining_seconds`、`remaining_hours`、`remaining_percent` は進捗表示が有効で秒数が有効な場合だけ算出します。清掃トレイの残り寿命は `null` のままです。

終了コード 0 は全件で部品名と残り寿命がそろう `ok`、または一部のみ取得できた `partial` です。清掃の目安や案内文だけでも `partial` になります。残り寿命・判定値・案内文がすべて得られない場合は 2（`no_data`）、失敗時は 1 で標準エラーに段階とエラー種別を返します。

## 手動で清掃を操作する `narwal-control`

Mac のターミナルで使う実験用コマンドです。`bin/` の読み取り用 CLI、Dot のスキル、Muse Bridge からは呼び出しません。リポジトリのルートでビルドします。

```sh
swift build -c release --product narwal-control
.build/release/narwal-control --help
```

**実際に掃除機が動きます。** ダストボックスの装着と周囲の安全を確認し、試運転中は本体を見守ってください。手動コマンドの実行直後に、要求元が `narwal-control`、対象が `narwal-status` の場合だけ「許可」（今回のみ）を選びます。署名鍵の許可は不要です。

| コマンド | 動作 |
| --- | --- |
| `.build/release/narwal-control start` | 現在のマップ全体を静音で吸引、1 回がけ。清掃はコマンド終了後も続きます。水拭きは行いません |
| `.build/release/narwal-control pause` | 清掃を一時停止 |
| `.build/release/narwal-control resume` | 一時停止中の清掃を再開 |
| `.build/release/narwal-control stop` | 清掃タスクを終了。実機ではその場で待機しました |
| `.build/release/narwal-control dock` | ドック外で待機中の機器を帰還させる |
| `.build/release/narwal-control test-cycle` | 短い吸引試験。開始後に終了を指示し、ドック外で待機した場合だけ帰還を指示。すでに帰還中なら接続を待ちます |

開始前に、本人の対象機がドックで待機中で、バッテリー残量が 20% 以上あり、基本状態から現在のマップ番号が得られることを確認します。20% はこのツールで設定した下限です。機器エラー、おやすみモード、並行作業などを検知した場合も開始しません。地図データ、部屋一覧、履歴は取得せず、マップ番号は出力しません。

各操作の送信は 1 回です。結果の JSON に `actions`（応答と結果コード）、`observations`（UTC の取得日時と状態）、`outcome` を返します。終了コード 0 は状態変化を確認、1 は事前確認の失敗や要求の拒否、2 は確認未完了です。試運転は `stopped_and_docked` で吸引・終了指示・ドック待機まで確認済みです。

試運転では、開始後に応答が途切れた場合も終了を試みます。終了後も清掃中の応答が続くときに限り、一時停止を 1 回試みます。通信断やプロセスの強制終了時には停止・帰還を保証できません。**確認できない場合は操作を連打せず、本体か Freo アプリで状態を確認し、必要に応じて停止してください。**

参考にした有志実装は [清掃タスクの形式](https://github.com/sjmotew/NarwalIntegration/blob/33d35833f0135d8279c235ac93380962e299c856/docs/PROTOCOL.md#L281-L312)、[操作と終了後の帰還判定](https://github.com/jverret1989/Narwal-Cloud/blob/a03ba04cb5ba798e467ecd729f18f6fe3d18c6f7/live.py#L917-L950)、[状態の定義](https://github.com/nadavbau/narwal-integration/blob/01fda8680f6af9fa6fd90542051b5750a78e7d2c/custom_components/narwal/narwal_client/schema.py#L472-L501) です。

## 手動で交換した部品を 1 件ずつリセットする `narwal-replace`

Mac のターミナルで使う実験用コマンドです。この対話用コマンドは通常のインストールに含めません。Dot・Muse は上記の署名済みコマンドを使います。**3 部品とも実際のリセットは未検証です。**

```sh
swift build -c release --product narwal-replace
.build/release/narwal-replace preview side-brush
```

`preview` は読み取り専用です。キーチェーンの確認が出たら、実行直後に要求元が `narwal-replace`、対象が `narwal-status` と確認できた場合だけ「許可」（今回のみ）を選びます。署名鍵の許可や再登録は不要です。

| 引数 | 部品 | MQTT 交換コード | `replacement_code_basis` |
| --- | --- | --- | --- |
| `side-brush` | サイドブラシ | 3 | `z10_reminder`（実機の交換通知と照合済み） |
| `main-brush` | メインブラシ | 5 | `reference_only`（有志実装に基づく候補） |
| `mop` | モップ | 2 | `reference_only`（同上） |

- `before` に REST の使用秒数・基準秒数・リセットボタンの有効状態と、MQTT の交換一覧に指定コードがあるかを返します。取得時刻は UTC です。`eligible` は現時点で送信前の条件を満たすかを示します。交換の必要性やリセットの成功は判定しません。
- **実際に部品を交換し、使用時間を消してよい場合だけ** `.build/release/narwal-replace reset <部品の引数>` を使います。端末に出た部品名と使用時間を確認し、表示された `reset <部品の引数>` をそのまま入力します。その他の入力で中止します。交換通知がない早期交換にも対応します。
- 同じ 1 台で対象の名前・種類・進捗表示・ボタン、正の使用秒数、他の 2 部品のカウンター、ドック待機を確認します。入力後に再取得し、条件を失った場合やカウンター・通知一覧に変化があれば送信しません。同時に複数の `reset` は実行できません。
- 送信先は MQTT の `consumable/reset_consumable_info` です。`replaceItems` に指定の 1 件だけを入れます。清掃用の `maintainItems`、任意の番号、一括指定には対応しません。応答がなくても再送せず、約 3 秒待って交換・清掃一覧と REST のカウンターをそれぞれ 1 回読み直します。
- `counter_reset` は同じ基準で使用秒数が正の値から明示的な 0 に戻ったか、`reminder_cleared` は元の交換一覧から対象コードが消えたかです。判定不能な値や、もともと通知がない場合の解除結果は `null` です。`matched_response` は対応する応答を受信したかだけを表します。
- 終了コード 0 はプレビュー成功（`eligible=false` を含む）、または応答あり・カウンターのゼロ復帰・交換一覧からの対象不在・他項目の変化なしを確認できた場合（`verified`）です。1 は送信前の失敗や中止、2 は送信を試みた後の確認不足や他項目の変化です。**結果が不明なら再実行せず、Freo アプリの「消耗品管理」で対象の残り寿命、交換通知、ほかの部品の表示を確認してください。**

`swift test --filter ReplacementTests` は認証・実機通信なしで、3 部品の送信内容、誤指定・状態変化による中止、送信後の照合を検証します。参考にした有志実装は [交換コードの定義](https://github.com/chliny/ha-narwal/blob/e05a9c1a3b2cd373231913658896d108a48a4d16/custom_components/narwal/narwal_client/const.py#L81-L87) と [交換対象の指定方法](https://github.com/chliny/ha-narwal/blob/e05a9c1a3b2cd373231913658896d108a48a4d16/custom_components/narwal/narwal_client/client.py#L1170-L1190) です。

## ダストボックス清掃後の手動検証

実験用の `narwal-dust-bin` は Mac のターミナルからだけ使います。通常のインストール対象には含めません。Dot のスキルと Muse Bridge からダストボックスの清掃済み操作はできません。

```sh
swift build -c release --product narwal-dust-bin
.build/release/narwal-dust-bin check
```

`check` は確認だけです。専用プログラムでキーチェーンを読むため、実行直後に要求元が `narwal-dust-bin`、対象が `narwal-status` の場合だけ「許可」（今回のみ）を選びます。署名鍵の許可やアカウントの再登録は不要です。

**実際にダストボックス本体を清掃した後**に、リマインダーを解除したい場合だけ `.build/release/narwal-dust-bin reset` を実行します。通知が出ていない場合や使用秒数が 0 の場合も、内部のカウントが変わる可能性があります。

- 日本アカウントの対象 1 台に固定し、REST で確認済みの `Dust Bin`（`type=101`、`item_type=1`）が一意で、MQTT で待機中と確認できた場合だけ送信します。
- MQTT の `consumable/get_consumable_info` で対象一覧を読みます。`reset` の送信先は `consumable/reset_consumable_info` で、指定は清掃対象の `DUST_BOX` 1 件だけです。フィルターやダストバッグ、交換対象、全件リセットは指定できません。応答が途切れても再送しません。
- `before` と `after` で本体の清掃対象リストとクラウドの使用秒数を比較します。`matched_response` は対応する応答を受信したかを示します。`reminder_cleared` は対象リストから消えたか、`counter_reset` は正の使用秒数が 0 に戻ったかを示します。もともと対象外、0 秒、または再取得に失敗した場合は該当する判定が `null` です。アプリ上の既読状態や非公開のカウンターは判定できません。
- 終了コード 0 は読み取り成功、または両方の変化を確認できた場合です。1 は実行前の失敗や待機状態を確認できない場合、2 は実行後に効果を確定できない場合や他の項目にも変化があった場合です。**2 でも要求が届いている可能性があります。自動で再実行しないでください。**

参考にした有志実装は [清掃対象と交換対象の定義](https://github.com/nadavbau/narwal-integration/blob/01fda8680f6af9fa6fd90542051b5750a78e7d2c/custom_components/narwal/narwal_client/schema.py#L788-L789) と [清掃済みの指定方法](https://github.com/cvette/narwal-ha/blob/ef6c0729c405a37070b24b4bdb1ae93739baa059/custom_components/narwal_local/protocol/models.py#L372-L391) です。

## 実機での確認範囲

日本向け Freo Z10（無印）で以下を確認しました。個別の測定日時や清掃の記録は掲載していません。

- 読み取り用 CLI のフロントエンドだけを再ビルドした場合、既存 reader の非対話アクセスを維持できました。reader 自体の更新時は再許可が必要になる場合があります。
- REST で消耗品、MQTT で稼働状態、タンク、洗剤類、清掃・交換リマインダーを取得できました。未確認のコードと状態は各コマンドの説明に記載しています。
- 手動コマンド、Dot 用の署名済みコマンド、Muse で 3 部品のプレビューに成功しました。Dot のチャット経由の交換プレビューと、実機での 3 部品のリセットは未検証です。
- 手動の短時間試験と Muse の実機試験で、清掃開始・終了・帰還を確認しました。Dot のチャットでは操作可否の確認までです。一時停止・再開は模擬テストのみで、全域清掃の完走は未検証です。
- ダストボックスの清掃済み操作は対応する応答を受信しました。操作前から通知なし・使用時間ゼロだったため、カウンターと通知への効果は未確認です。

### 消耗品の判定

- 実機で確認した `type`、`item_type`、進捗表示の組み合わせだけを時期判定の対象にしています。
- 交換対象の残り割合は、`remaining_percent` の小数点以下を切り上げると Freo アプリの「消耗品管理」と一致しました。JSON は丸める前の値です。
- 清掃トレイは、アプリでリマインダーを解除した前後で使用時間がゼロに戻りました。基準到達と通知発生が同時かは未確認です。

## 通信範囲と参考実装

[Narwal-Cloud v0.28.1 の設定](https://github.com/jverret1989/Narwal-Cloud/blob/a03ba04cb5ba798e467ecd729f18f6fe3d18c6f7/const.py) と [REST 処理](https://github.com/jverret1989/Narwal-Cloud/blob/a03ba04cb5ba798e467ecd729f18f6fe3d18c6f7/cloud.py) を参照しています。参考実装の互換性一覧では Z10 シリーズは未検証です。

通常は `jp-idass.narwaltech.com` でメール認証し、`jp-app.narwaltech.com` で機器一覧を読みます。自動再試行、リダイレクト、他地域への切り替えはありません。ログインに失敗した場合のみ、アカウントと地域を確認のうえ、`status`、`live`、`tanks`、`supplies`、`reminders` に `--app-login` を付けて別の日本向け認証先を明示的に選べます。

- `status` は対象 1 台の消耗品一覧だけを追加で読みます。
- `live`、`tanks`、`supplies`、`reminders` は日本向けの接続先照会（`country=JP`）で確認した `us-01.mqtt.narwaltech.com` に限り、TLS で MQTT 5 に接続します（8883 番）。接続先が変わった場合は `unexpected_endpoint` で停止します。
- `live`、`tanks`、`supplies` は `status/get_device_base_status`、`reminders` は `consumable/get_consumable_info` に読み取り要求を送ります。対象機の該当トピックの `/response` だけを購読し、今回の要求に識別子が一致する応答だけを採用します。`narwal-status` では保存済みメッセージの利用、掃除機の操作、設定変更、カウンターのリセット、間取り・履歴の取得は行いません。

MQTT は [Narwal-Cloud の基本状態照会](https://github.com/jverret1989/Narwal-Cloud/blob/a03ba04cb5ba798e467ecd729f18f6fe3d18c6f7/live.py) と [応答の読み取り](https://github.com/jverret1989/Narwal-Cloud/blob/a03ba04cb5ba798e467ecd729f18f6fe3d18c6f7/live_protocol.py)、[narwal-integration の状態コード定義](https://github.com/nadavbau/narwal-integration/blob/01fda8680f6af9fa6fd90542051b5750a78e7d2c/custom_components/narwal/narwal_client/schema.py#L816-L849) を参照しました。
