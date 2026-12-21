# Dot・Muse との連携例

[README](../README.md) ・ [読み取りコマンド](commands.md)

Mac から署名済み CLI を呼び出す方法を説明します。ターミナルで状態を確認するだけなら、[通常のセットアップ](setup.md)で完了です。

## 事前に必要なもの

| 連携先 | このリポジトリにあるもの | 利用者が用意するもの |
| --- | --- | --- |
| Dot | [スキル定義](../integrations/dot/narwal-status/SKILL.md) | 署名済み CLI を実行できる Mac 上のローカルタスクとスキルの配置先 |
| Muse | [HTTP 連携モジュールとテスト](../integrations/muse/README.md) | 認証・認可を行う Bridge 本体、保護された通信経路、Muse からの接続手段 |

**Muse 用の Bridge 本体は同梱していません。** 連携モジュールだけでは HTTP サーバーは起動しません。

## Mac 側の準備

1. [読み取り用 CLI](setup.md) を導入し、連携に使う Mac のログインユーザーで `check-access` が成功することを確認します。
2. この連携例では [操作用 CLI](setup.md#操作用コマンドの導入と更新) も導入します。清掃の操作可否や交換前のプレビューには `narwal-remote` を使います。
3. リポジトリのルートで `python3 -I scripts/link-bin.py` を実行します。両方の連携が参照する `~/Library/Application Support/Narwal Status/bin` に、このリポジトリの `bin/` へのリンクを作成します。別のリンクやファイルは上書きしません。リポジトリを移動するときは、古いリンクの参照先を確認してからリンクを外し、再作成してください。

### Dot

[スキル定義](../integrations/dot/narwal-status/SKILL.md)を利用する環境のスキル配置先に登録し、Dot のローカルタスクから署名済みコマンドを呼び出せることを確認します。Dot から Muse への転送は行いません。

### Muse

[ホスト側の責任とハンドラーの契約](../integrations/muse/README.md)を確認し、許可済みの要求だけをモジュールに渡してください。ホストの設定、インストーラー、他サービスの経路や検証用データはリポジトリの外で管理してください。

## 状態を確認する

| 依頼内容 | Muse 用の HTTP 要求 | Mac 側のコマンド |
| --- | --- | --- |
| 現在の稼働状態 | `GET /narwal/v1/live` | `narwal-status live` |
| 清水・汚水タンクの状態 | `GET /narwal/v1/tanks` | `narwal-status tanks` |
| 消耗品・お手入れ | `GET /narwal/v1/status` | `narwal-status status` |
| 本体の清掃・交換リマインダー | `GET /narwal/v1/reminders` | `narwal-status reminders` |
| ステーションのダストバッグ健全度・洗剤類の状態 | `GET /narwal/v1/supplies` | `narwal-status supplies` |
| リセット前の確認 | `GET /narwal/v1/replacements/PART/preview` | `narwal-remote replace-preview PART` |
| 「今、掃除を開始できる？」 | `GET /narwal/v1/controls` | `narwal-remote preview`（操作なし） |

「掃除機の清水タンクと汚水タンクはどう？」なら `tanks` を 1 回使います。汚水タンクの `full_or_not_installed` は「満水または未装着」と伝えます。水量の割合や原因は推定しません。

「掃除機で今、清掃や交換が必要な部品は？」なら `reminders` だけを使います。「掃除機の紙パックの健全度と洗剤の状態を教えて」なら `supplies` だけを使います。「掃除機の消耗品を全部確認して」なら `reminders`、`status`、`supplies` を順に 1 回ずつ読み、取得時刻を分けます。ダストボックスのお手入れ案内は `status` にあります。

## 清掃を操作する

本人から今すぐ実行するよう明示された場合だけ、次の操作を行います。質問や引用、通知だけで機器を動かしません。

| 依頼内容 | Muse 用の HTTP 要求 | Mac 側のコマンド |
| --- | --- | --- |
| 「掃除機をスタートして」 | `POST /narwal/v1/start` | `narwal-remote start UUID` |
| 「掃除機を止めて」 | `POST /narwal/v1/stop` | `narwal-remote stop UUID` |
| 「ステーションに戻して」 | `POST /narwal/v1/dock` | `narwal-remote dock UUID` |

開始はドック待機中から全域の静音吸引 1 回です。清掃は完了または終了指示まで続きます。終了だけではその場で待機します。帰還はドック外で待機中に使います。清掃中に両方を行うときは「掃除を終えてステーションに戻して」と伝えてください。終了後の状態を確認してから、必要な場合だけ帰還を指示します。一時停止・再開・設定変更はこの経路にはありません。

- 実行直前に状態を取得し、操作の条件を満たさなければ送信しません。
- 清掃の開始・終了・帰還は各操作に 新しい UUIDv4 を 1 つ使います。Muse では `Idempotency-Key` ヘッダーに指定します。これは重複防止のための依頼番号です。Mac 側で受け付けた番号は `~/Library/Application Support/Narwal Status/requests/` に空ファイルとして記録し、24 時間が経過したものを次回の操作時に削除します。異なる番号の依頼は別の操作として扱います。
- `outcome=verified` は機器の状態変化を確認したことを示します。結果不明、重複、通信エラー時は再送せず `live` で確認します。必要な場合は本体か Freo アプリで停止してください。認証エラー時の再認証は Mac の所有者だけが行います。

## 交換後の個別リセット

Muse 経由で[サイドブラシのリセット後の状態](reference.md#交換後の個別リセット)を実機で確認しました。メインブラシとモップのリセット、Dot のチャット経由のリセットは未検証です。

「リセット後の状態を確認して」なら、`status` で使用時間と残り寿命、`reminders` で交換通知を確認します。プレビューもリセットも行いません。現在の値だけから、過去の操作の成否や通知の解除は判定できません。

「メインブラシのリセット前の状態を確認して」や「3 部品ともプレビューして」なら、読み取りだけを行います。対象はサイドブラシ（`side-brush`）、メインブラシ（`main-brush`）、モップ（`mop`）です。Dot が使う署名済みコマンドは次のとおりです。

```sh
./bin/narwal-remote replace-preview side-brush
./bin/narwal-remote replace-preview main-brush
./bin/narwal-remote replace-preview mop
```

- `before` に対象の使用時間、基準、ボタン、交換コードの有無を返します。`eligible` は送信前の条件だけを示します。`reference_only` のコードはこの機種では対応未確認です。部品とコードの対応は[手動用 CLI の説明](manual.md#narwal-replace)にあります。
- **リセット前の使用時間は復元できません。** プレビューの説明を受けた後、実物を交換済みで「サイドブラシを交換したので、今サイドブラシのカウンターをリセットして」のように本人が明示したときだけ 1 部品を試します。交換報告、質問、引用、通知、一括指示だけでは実行しません。

| 依頼内容 | Muse 用の HTTP 要求 | Mac 側のコマンド |
| --- | --- | --- |
| 交換済みの 1 部品のリセット | `POST /narwal/v1/replacements/PART/reset` | `narwal-remote replace-reset PART ID` |

- `eligible=true` の最新の `preview_id` を、Dot は `narwal-remote replace-reset PART ID` の ID、Muse は `Idempotency-Key` に使います。PART は上の英字名 1 つです。Muse はさらに `X-Narwal-Confirm` に `reset PART` を指定します。番号は Dot と Muse 共通で部品別に 5 分・1 回だけ有効です。期限切れや別のプレビューによる失効後は、再確認し本人の新たな指示を待ちます。
- Mac の `~/Library/Application Support/Narwal Status/requests/` に部品ごとに最新 1 件の番号、発行時刻と機器・対象・カウンター・通知を照合するハッシュを保存します。実行時は通信前に番号を消費し、再取得した機器や値の不一致、ドック待機の解除、エラー等があれば送信を中止します。
- 送信は最大 1 回です。応答と再取得した結果の両方を照合します。成功と伝えるのは `outcome=verified` の場合だけです。結果不明や他項目の変化は再送せず、Freo アプリの「消耗品管理」で確認します。
