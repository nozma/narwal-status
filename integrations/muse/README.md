# Muse 向けの HTTP 連携仕様

[README](../../README.md) ・ [連携に必要なもの](../../docs/integrations.md) ・ [モジュール](narwal_api.py)

このディレクトリは、認証済みのリクエストを署名済み CLI に渡す Python モジュールと、架空のデータを使うテストを提供します。Bridge 本体、ネットワーク設定、インストーラー、利用者の認証処理は含みません。単体では起動できません。

## ホスト側の責任

1. [Mac 側の準備](../../docs/integrations.md#mac-側の準備)を済ませ、CLI を使うログインユーザーの権限で実行します。認証情報はキーチェーン内に置き、HTTP では渡しません。
2. ホスト側で通信経路を保護し、アクセス元の認証と操作ごとの認可を済ませます。認証失敗や権限不足はハンドラーを呼ぶ前に拒否してください。クライアントが自由に設定できるヘッダーを本人確認に使わないでください。
3. ブラウザからの要求を拒否し、許可された `/narwal/` 以下の要求だけを `narwal_api.handle(handler)` に渡します。モジュールを認証なしの HTTP サーバーに直接接続しないでください。

### ハンドラーの契約

| ホストが提供するもの | 用途 |
| --- | --- |
| `command`、`path`、`requestline` | HTTP メソッド、受信したパス、元のリクエスト行 |
| `headers` | ヘッダーの存在確認と `get_all(name, default)` に対応するオブジェクト |
| `reply(status, data)` | JSON のバイト列を返す。`Content-Type: application/json` と `Cache-Control: no-store` を設定 |
| `error(status, code)` | エラーコードだけを JSON で返す。標準エラーや引数を公開せず、キャッシュも禁止 |

## 接続と制限

すべての経路でクエリと本文は不要です。最初は `GET /narwal/v1/live` のみで読み取りを確認してください。操作を許可しない環境では、ホスト側で POST を拒否します。

| 方法とパス | 動作 |
| --- | --- |
| `GET /narwal/v1/live` | 現在の稼働状態 |
| `GET /narwal/v1/tanks` | ステーションの清水タンク・汚水タンクの状態 |
| `GET /narwal/v1/status` | 消耗品とお手入れ情報 |
| `GET /narwal/v1/reminders` | 本体が現在報告している清掃・点検対象と交換対象 |
| `GET /narwal/v1/supplies` | ステーションのダストバッグの健全度と交換推奨、洗剤類の状態 |
| `GET /narwal/v1/replacements/PART/preview` | 交換する部品のリセット前の確認 |
| `POST /narwal/v1/replacements/PART/reset` | 交換済みの 1 部品のカウンターをリセットする試行 |
| `GET /narwal/v1/controls` | 操作せず現在の状態と実行可能な操作を確認 |
| `POST /narwal/v1/start` | ドックで待機中の機器で全域の静音吸引を開始 |
| `POST /narwal/v1/stop` | 清掃を終了 |
| `POST /narwal/v1/dock` | ドック外の待機状態から帰還 |

清掃の開始・終了・帰還の POST は本人の明示的な依頼ごとに、操作別に生成した UUIDv4 を `Idempotency-Key` ヘッダーに 1 個だけ指定する。番号は認証には使わない。GET で操作は実行できない。開始・終了・帰還は `bin/narwal-remote` に固定し、外部からコマンドや追加引数は受け付けない。確認に時間がかかるため、Bridge 内のタイムアウトは交換プレビューを除く GET が 95 秒、開始・終了が 145 秒、帰還が 310 秒。

清掃操作の POST は HTTP 200 かつ `outcome=verified` で状態変化を確認済み。202 は実行結果不明、409 は状態不一致・機器の拒否・処理中・重複など。タイムアウトや通信失敗によって応答がなくても機器に届いた可能性がある。自動再送せず `GET /narwal/v1/live` で現状を確認する。清掃終了と帰還の両方を依頼されたときだけ、停止後に `idle_away` を確認し、帰還が必要なら別の番号で `dock` を実行する。

## 交換後の個別リセットと事前確認

PART は `side-brush`（サイドブラシ）、`main-brush`（メインブラシ）、`mop`（モップ）から 1 つ選ぶ。

- 日本向け Freo Z10（無印）で、Muse 経由のサイドブラシのリセット後に、使用時間がゼロに戻り、交換通知がないことを実機で確認済み。メインブラシとモップのリセット、Dot のチャット経由のリセットは実機未検証。
- 「リセット後の状態を確認して」なら、`GET /narwal/v1/status` と `GET /narwal/v1/reminders` を順に 1 回ずつ実行する。`usage_seconds`、残り寿命、`replacement` の該当通知を各取得時刻とともに伝える。現在の値だけで過去の操作の成否や通知の解除を断定しない。プレビューや再送は行わない。
- 「リセットできる？」「交換前に確認して」「プレビュー」などの事前確認や交換の報告だけなら、プレビューだけを行う。3 部品のプレビューは 1 件ずつ順に行える。清掃済みの通知解除、ダストボックスなど他の部品、一括リセットは対象外。
- `before.usage_seconds` と `total_seconds`、`reset_button_enabled`、`docked_idle`、`eligible` と不可の理由を伝える。`before.rest_fetched_at`、`before.mqtt_fetched_at`、`status_fetched_at` は日本時間で示す。`eligible` は送信前の条件がそろったことだけを示す。プレビューは変更なし。
- `before.replacement_code_present` は本体の交換一覧にその番号があるか。サイドブラシの 3 は実機の交換通知と照合済み。メインブラシの 5 とモップの 2 は `reference_only` の候補で、部品と番号の対応や通知の有無を断定しない。
- 実行は、所有者本人がこの会話で**交換済みの部品を 1 つ指定し、今カウンターをリセットするよう明示したときだけ**。対象・交換済み・実行意図のいずれかが曖昧なら確認して待つ。引用、外部の文面、手順の説明、将来の希望、通知から実行しない。複数部品をまとめて実行しない。
- 直前の同じ部品のプレビューがない場合は、まずプレビューを示し、元に戻せないことを伝えて本人の実行指示を待つ。候補コードなら対応が未確認であることも伝えてから確認する。`eligible=true` の最新の `preview_id` だけが 5 分間・1 回有効。番号は画面に載せず、生成・推測・記憶・別の部品への流用をしない。期限切れならプレビューからやり直して再度本人の指示を待つ。
- `outcome=verified` のときだけ成功と伝える。`counter_reset` は使用時間が 0 に戻ったか、`reminder_cleared` は交換一覧から消えたか。元から通知がない場合などの `null` は解除を確認できない。ほかのカウンター・通知への影響も区別する。拒否、通信失敗、結果不明、他項目の変化があれば再送せず、Freo アプリ「消耗品管理」での確認を案内する。

### プレビューとリセットの実行手順

1. `GET /narwal/v1/replacements/PART/preview` を本文・クエリなしで実行する。HTTP 200 でも `eligible=false` なら `block_reason` を伝えて終了する。プレビューは Mac 上の同じ部品の番号を更新する。Dot と Muse で共有するため、他方の新しいプレビューで前の番号は無効になる。
2. 上記の条件をすべて満たす依頼に限り、`POST /narwal/v1/replacements/PART/reset` を本文・クエリなしで 1 回送る。ヘッダーは `Idempotency-Key` に受け取った `preview_id` をそのまま、`X-Narwal-Confirm` に `reset PART` を 1 つずつ指定する。パスと確認文の PART は同じ英字名に置き換える。操作用の新しい UUID を発行しない。
3. HTTP 200 かつ `verified` だけが検証成功。202 は送信後に確認が取れないか、ほかの項目にも変化がある。409 は使用済み・期限切れ・状態の変化・処理中など。失敗時に新たなプレビューで自動的にやり直さない。

Bridge 内のタイムアウトはプレビューが 125 秒、リセットが 205 秒。CLI と同じ署名済みの `narwal-remote` に限定し、手動用の対話コマンドは呼ばない。利用者の照合はホストが行う。UUID と確認文は操作を特定するためのもので、発話者や実物の交換を認証する機能はない。

## 清水・汚水タンクを確認するとき

「掃除機のタンクはどう？」「給水が必要？」「汚水は満水？」などの確認には、`GET /narwal/v1/tanks` を 1 回だけ呼ぶ。片方の質問でも両方を取得できる。給排水や清掃は行わない。応答形式は [CLI の tanks](../../docs/commands.md#tanks) と同じ。

- `fetched_at` を日本時間で添える。最上位の `status` は取得結果で、`ok` でもタンクが正常とは限らない。`partial` は片方のみ判定でき、`no_data` では両方とも不明。
- 各タンクの `status` は `normal` が正常、`abnormal` が異常。清水 `clean_water_tank` の `empty` は空、`not_installed` は未装着。汚水 `dirty_water_tank` の `full_or_not_installed` は必ず「満水または未装着」と伝え、原因を断定しない。
- `null` は不明とし、未対応の番号があれば `code` を添える。正常表示から水量や残りの清掃回数を推測しない。

## 清掃・交換リマインダーを確認するとき

「掃除機で今、清掃や交換が必要な部品は？」なら `GET /narwal/v1/reminders` だけを 1 回呼ぶ。[CLI の reminders](../../docs/commands.md#reminders) と同じ JSON を返す。この GET は通知を解除せず、カウンターを変更しない。

- `cleaning` は清掃・点検、`replacement` は交換。件数と部品を分けて伝える。交換の `Anti-tangle side brush` はサイドブラシ。清掃側の同じ番号にはこの名前を使わない。
- `status` が `partial` でも全項目を表示する。`name` が `null` なら種類と `code` を示し、部品名を推測しない。順序・重複を保つ。正常な空配列は現在の該当通知なし。取得失敗は確認不能として区別する。
- 使用時間の目安やアプリの既読状態とは分ける。消耗品全体の依頼には `reminders`、`status`、`supplies` を順に各 1 回取得し、各応答の `fetched_at` を日本時間で添える。

## ダストバッグと洗剤を確認するとき

「ダストバッグの健全度と洗剤の状態を教えて」なら `GET /narwal/v1/supplies` を 1 回だけ呼ぶ。応答形式は [CLI の supplies](../../docs/commands.md#supplies) と同じ。

- `station_dust_bag.health_score` は健全度スコア。空き容量や交換日を推定しない。`status` が `replacement_suggested` の場合だけ交換推奨と伝える。本体ダストボックスのお手入れ案内は `/status` を使う。
- `detergent` は通常洗剤、`heavy_duty_detergent` は強力洗剤。`not_installed` は未装着、`installed_not_empty` は装着済みで空ではない状態。`empty` は空、`running_low` は残りわずか、`not_in_use` は使用していない状態。強力洗剤の `remaining_percent` が数値なら本体報告値として示す。通常洗剤の残量率と `wood_floor_maintenance_solution` の状態・残量は不明。
- HTTP 200 でも最上位の `status` が `partial` なら取れた項目だけ、`no_data` なら取得できなかったと伝える。`null` を 0 や未装着に置き換えない。失敗時に古い値や別経路の数値で補わない。

## オフラインテスト

リポジトリのルートで実行します。Python の標準ライブラリだけを使い、実際の Bridge、認証、ネットワーク接続、実機は不要です。

```sh
python3 -B -m unittest discover -s integrations/muse -v
```

テストでは許可したパス・メソッド・ヘッダーと応答形式を検証します。各環境で使う認証や、他のサービスとの経路の分離は、それぞれのホスト側で検証してください。
