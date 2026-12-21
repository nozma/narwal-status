# 手動操作とお手入れ

[README](../README.md) ・ [セットアップ](setup.md) ・ [実機での確認範囲](reference.md)

実機を動かしたり、カウンターを変更したりする実験用コマンドです。Mac のターミナルで、リポジトリのルートから実行してください。通常のインストールには含まれません。

| 目的 | 使うコマンド | 変更しないで確認する方法 |
| --- | --- | --- |
| [清掃の開始・終了・帰還](#narwal-control) | `narwal-control` | [現在の稼働状態を読む](commands.md#live) |
| [交換後のカウンターリセット](#narwal-replace) | `narwal-replace` | `preview` |
| [ダストボックスの清掃済み操作](#narwal-dust-bin) | `narwal-dust-bin` | `check` |

## narwal-control

清掃を手動で操作します。読み取り用 CLI、Dot のスキル、Muse Bridge からこの対話用コマンドを呼び出すことはありません。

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

## narwal-replace

サイドブラシ、メインブラシ、モップの交換後に 1 部品ずつ使用時間をリセットするためのコマンドです。**手動 CLI で実機確認したのは 3 部品のプレビューまでです。**

[Dot・Muse での手順](integrations.md#交換後の個別リセット)は別のコマンドを使います。Muse 経由では[サイドブラシのリセット後の状態](reference.md#交換後の個別リセット)を実機で確認しました。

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

## narwal-dust-bin

ダストボックス本体の清掃後に使います。Dot と Muse からは実行できません。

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
