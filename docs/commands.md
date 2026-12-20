# 読み取りコマンドと JSON

[README](../README.md) ・ [セットアップ](setup.md)

[消耗品](#status) ｜ [稼働状態](#live) ｜ [タンク](#tanks) ｜ [バッグと洗剤](#supplies) ｜ [清掃・交換通知](#reminders)

リポジトリのルートで `./bin/narwal-status コマンド名` を実行します。標準出力は 1 回につき JSON 1 件です。以下の例では模擬データを使います。

- `fetched_at` は Mac が応答を受け取った時刻（UTC）です。複数のコマンドを使う場合、取得時刻はそれぞれ異なります。
- 値が不明なら `null` を返します。明示的な `0` や `false` と区別してください。
- 最上位の `status` はデータの取得結果です。機器や部品の状態は個別の項目で確認します。

| 終了コード | 結果 | 読み方 |
| --- | --- | --- |
| 0 | `ok` / `partial` | コマンドごとの主要項目がそろった、または一部だけ取得できた |
| 1 | エラー | 標準エラーの `stage` と `error` を確認する。[認証エラーへの対処](setup.md#キーチェーンの確認) |
| 2 | `no_data` | 応答を取得したが、有効な値がない |

## status

`./bin/narwal-status status` は REST で消耗品一覧を取得します。引数なしでも同じです。**使用時間から見た交換・清掃の目安**を知りたいときに使います。今出ている通知は [reminders](#reminders) で確認します。

`parts` の各部品について、`maintenance.kind` で情報の種類を区別します。

| `kind` | 対象 | 判定内容 |
| --- | --- | --- |
| `replacement` | サイドブラシ、モップ、メインブラシ | 交換目安の使用時間に達したか |
| `cleaning` | 清掃トレイ | 清掃目安の使用時間に達したか |
| `guidance` | ダストバッグ、フィルター、センサーなど | 案内文のみ。数値があっても時期は判定しません |
| `null` | 分類できず、案内文もない部品 | 不明 |

サイドブラシの残り寿命が 75%、清掃トレイの清掃目安まであと 1 時間の例です。トレイには残り寿命がないので、取得結果は `partial` です。

```json
{
  "fetched_at": "2000-01-01T00:00:00Z",
  "status": "partial",
  "parts": [
    {
      "name": "Anti-tangle side brush",
      "usage_seconds": 135000,
      "total_seconds": 540000,
      "remaining_seconds": 405000,
      "remaining_hours": 112.5,
      "remaining_percent": 75,
      "maintenance": {
        "kind": "replacement",
        "guidance": null,
        "seconds_until_threshold": 405000,
        "threshold_reached": false,
        "reminder_active": null
      }
    },
    {
      "name": "Cleaning Tray",
      "usage_seconds": 104400,
      "total_seconds": 108000,
      "remaining_seconds": null,
      "remaining_hours": null,
      "remaining_percent": null,
      "maintenance": {
        "kind": "cleaning",
        "guidance": "Clean regularly.",
        "seconds_until_threshold": 3600,
        "threshold_reached": false,
        "reminder_active": null
      }
    }
  ]
}
```

- `guidance` は API の案内文（`subtitle`）です。英語で返る場合があります。部品名や案内文から時期を推測しません。
- `threshold_reached` は使用時間が基準以上なら `true`、未満なら `false` です。`seconds_until_threshold` は基準までの残り使用秒数で、到達後は 0 です。判定対象外、欠測、無効値の場合は両方とも `null` です。
- `reminder_active` はアプリでの通知状態です。消耗品一覧からは確認できないため常に `null` です。次回通知日時も算出しません。
- `name`、`usage_seconds`、`total_seconds` は部品名と API のカウンター値です。`remaining_seconds`、`remaining_hours`、`remaining_percent` は進捗表示が有効で秒数が有効な場合だけ算出します。清掃トレイの残り寿命は `null` のままです。

Freo アプリの「消耗品管理」と照合する場合、`remaining_percent` の小数点以下を切り上げます。JSON には丸める前の値を返します。

終了コード 0 は全件で部品名と残り寿命がそろう `ok`、または一部のみ取得できた `partial` です。清掃の目安や案内文だけでも `partial` になります。残り寿命・判定値・案内文がすべて得られない場合は 2（`no_data`）、失敗時は 1 で標準エラーに段階とエラー種別を返します。

## live

`./bin/narwal-status live` は MQTT で現在の稼働状態を 1 回照会し、応答を受け取ったら接続を閉じます。ドックで待機している場合の例です。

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
- 電池残量・充電状態・ドック接触・主タスクの 4 項目がそろうと `ok`、一部だけなら `partial`（いずれも終了コード 0）、有効な値のない応答は `no_data`（2）です。通信や解析に失敗すると、標準エラーに段階とエラー種別を返します（1）。MQTT の待ち時間は接続開始から最大 25 秒で、応答がなければ `{"error":"timeout","stage":"mqtt"}` です。過去の値は返しません。

## tanks

`./bin/narwal-status tanks` はステーションの清水・汚水タンクの状態を 1 回の MQTT 照会で取得します。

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

## supplies

`./bin/narwal-status supplies` は MQTT でステーションのダストバッグと洗剤類の状態を取得します。本体のダストボックスのお手入れ案内は [status](#status) で確認できます。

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

## reminders

`./bin/narwal-status reminders` は、日本アカウントで選択した 1 台に MQTT で 1 回だけ照会します。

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
