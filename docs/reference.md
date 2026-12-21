# 実機での確認範囲と通信仕様

[README](../README.md) ・ [読み取りコマンド](commands.md) ・ [手動操作](manual.md)

## 実機での確認範囲

日本向け Freo Z10（無印）での確認結果です。Dot と Muse の結果は、Mac 側の連携環境を別途構築した状態でのものです。

- 読み取り用 CLI のフロントエンドだけを再ビルドした場合、既存 reader の非対話アクセスを維持できました。reader 自体の更新時は再許可が必要になる場合があります。
- REST で消耗品、MQTT で稼働状態、タンク、洗剤類、清掃・交換リマインダーを取得できました。未確認のコードと状態は[読み取りコマンド](commands.md)の各項目に記載しています。
- 手動の短時間試験と Muse の実機試験で、清掃開始・終了・帰還を確認しました。Dot のチャットでは操作可否の確認までです。一時停止・再開は模擬テストのみで、全域清掃の完走は未検証です。
- ダストボックスの清掃済み操作は対応する応答を受信しました。操作前から通知なし・使用時間ゼロだったため、カウンターと通知への効果は未確認です。

### 交換後の個別リセット

| 操作 | 実機で確認済み | 実機未検証 |
| --- | --- | --- |
| プレビュー | 手動 CLI、Dot 用の署名済み CLI、Muse で 3 部品すべて | Dot のチャット経由 |
| リセット | Muse 経由のサイドブラシ | メインブラシとモップの全経路、手動 CLI と Dot のチャット経由のサイドブラシ |

サイドブラシの交換・リセット後に、[消耗品情報](commands.md#status)（REST）で使用時間がゼロに戻り、残り時間が交換の基準時間と一致したことを確認しました。[交換通知](commands.md#reminders)（MQTT）の一覧にもサイドブラシ（コード 3）はありませんでした。

この事後確認だけでは、実行時の応答や通知が消えたタイミングは分かりません。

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

各コマンドの参考実装は[タンクの状態](commands.md#tanks)と[手動操作](manual.md)の該当箇所に記載しています。ライセンスと著作権表示は [THIRD_PARTY_NOTICES.txt](../THIRD_PARTY_NOTICES.txt) を参照してください。
