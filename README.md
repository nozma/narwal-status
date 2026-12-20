# narwal-status

**Narwal Freo Z10（無印・日本向け）** の状態を確認する非公式の macOS CLI です。コマンドを実行したときだけ、日本アカウントに登録した自分の 1 台から消耗品や稼働状態を読み取り、JSON で返します。

## はじめに

macOS 13 以上と Swift 5.9 以上が必要です。初めて使う場合は [セットアップ](docs/setup.md) に沿って、コード署名とキーチェーンへの登録を済ませてください。CLI 単体での確認に Dot や Muse は不要です。

たとえば、バッテリー残量や充電状態を確認するには、リポジトリのルートで次のコマンドを実行します。

```sh
./bin/narwal-status live
```

## 読み取りコマンド

| 確認したいこと | コマンド | 出力例 |
| --- | --- | --- |
| 消耗品の残り寿命・お手入れの目安 | `./bin/narwal-status status` | [消耗品](docs/commands.md#status) |
| バッテリー残量・充電・稼働状態 | `./bin/narwal-status live` | [稼働状態](docs/commands.md#live) |
| 清水・汚水タンクの状態 | `./bin/narwal-status tanks` | [タンク](docs/commands.md#tanks) |
| ダストバッグの健全度・洗剤の状態 | `./bin/narwal-status supplies` | [バッグと洗剤](docs/commands.md#supplies) |
| 本体が現在報告している清掃・交換通知 | `./bin/narwal-status reminders` | [リマインダー](docs/commands.md#reminders) |

引数を省略すると `status` を実行します。取得できない値は `null` です。通常の読み取り中にパスワードを求められたらキャンセルし、[キーチェーンの確認手順](docs/setup.md#キーチェーンの確認)を参照してください。

## 詳しい使い方

- [読み取り結果の見方](docs/commands.md) — JSON の項目、判定条件、終了コード
- [手動操作](docs/manual.md) — 清掃の開始・終了・帰還、部品交換後のリセット。操作用の別コマンドを使います。
- [Dot・Muse との連携例](docs/integrations.md) — Muse は別途、認証とアクセス制御を備えた Bridge が必要です。
- [実機での確認範囲と通信仕様](docs/reference.md) — 確認済みの機能、未検証の操作、参考実装

認証情報や実機がなくても `swift test` でテストできます。[公開前の点検](docs/privacy.md)も参照してください。
