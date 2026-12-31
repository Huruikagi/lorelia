# iPhone実機での検証

通常の「iOS checks」は署名情報を必要としない。署名・検証・内部テストへの送信は、管理者がmainから手動で開始する別のワークフローに分けている。

## 事前設定

1. Apple Developerで明示的なBundle ID `com.huruikagi.lorelia` を登録。利用可能な **Apple Distribution** 証明書と秘密鍵を用意し、このIDと証明書を指定した [App Store Connect用プロファイル](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/) を作る。Macアプリ向けのDeveloper ID Applicationは使えない。
2. [App Store ConnectでiOSのAppレコードを作成](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)。名前は利用可能なものを選び、同じBundle IDを指定する。登録の前に使用するチームを確認する。
3. GitHub ActionsのEnvironment `ios-signing` はデプロイをmainに限定し、次の名前でEnvironment Secretsを登録する。証明書、プロファイル、秘密鍵をリポジトリやIssuesに置かない。

| 項目 | 内容 |
|---|---|
| IOS_P12 | Apple Distribution証明書と秘密鍵のパスワード付きPKCS#12をBase64化 |
| IOS_P12_PASSWORD | そのパスワード |
| IOS_PROFILE | このアプリの.mobileprovisionをBase64化 |
| APPLE_API_KEY | App Store ConnectチームAPIキーのKey ID |
| APPLE_API_ISSUER | 同じチームのIssuer ID |
| APPLE_API_KEY_CONTENT | チームAPIキーの.p8ファイルのテキスト。Base64変換は不要 |

最後の3項目はApple側の検証時から使用。APIキーはそのチームの他のアプリにも影響し得る。用途と権限を確認し、保護された環境でだけ扱う。

## 手動実行

GitHub Actionsの「iOS signing and TestFlight」を選ぶ。実行前にmainのコミットとiOS checksを確認する。

macOSの割り当てに失敗した場合、手動実行時に `intel` をオンにすると標準のIntel Mac（macos-26-intel）を利用できる。通常のiOS checksも手動実行時に同じランナーを選べる。どちらもiPhone向けのビルドを生成する。

- `sign` はアーカイブ、署名済みIPAの書き出し、ローカル署名確認まで。サーバーへ送信しない。
- `validate` はAppleでの検証まで。ビルドをTestFlightに登録しない。
- `upload` は検証成功後、内部テスト専用のビルドを送信する。[TestFlightの内部テストグループ](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)から処理済みのビルドを選ぶ。輸出コンプライアンス等の質問が表示された場合は内容を確認して回答する。ストア審査提出や一般公開の処理はない。

各実行でビルド番号を更新。署名済みアプリや秘密情報はActionsの公開成果物に残さない。アップロード中に通信エラーがあった場合は、再送の前にApple側の処理状態を確認する。

## 実機で確かめること

- PCを停止してiPhoneだけで起動。モバイル回線で認可し、アプリに復帰してモデルが選べるか確認する。
- 最初の認可をキャンセルした場合に再試行できるか、許可前に会話が送られないか確認する。
- 一言やプリセットから設定案を生成する。題名と人物を手で直して保存し、再起動で確認する。AIの修正案を一度断り、別の案を採用する。「本編を始める」まで本文が生成されないことを確認する。
- 冒頭で編集した設定が反映され、重要な決断をユーザーに残すかを確認する。冒頭は0往復で、自由入力に続く初回の応答で1往復になる。初動・完了時間・入出力トークン数を記録する。
- 通信中断・画面ロックを試し、途中の本文が履歴に入らないことを確認。アプリの再起動で接続を復元できるか、切断後に再認可できるか確認する。
- 「オートセーブ済み」と往復数を確認してからアプリを終了し、機内モードで再起動する。前の入力と本文を読めることを確認し、通信を戻してモデルを再取得し、続きを送る。中止した場合は再起動後も往復数が増えていないことを確認する。
- 同一アカウントで再接続すると会話が復元されることを確認する。別の世界を作っても元の世界に戻れるか確認する。「設定をコピー」で役を交換し、元の設定と進行が変わらないか確認する。
- しおりから手動セーブし、次の場面で設定を変えてからロードする。保存当時の設定と本文が復元され、ほかの世界に影響しないか確認する。削除はテスト用の世界でのみ試す。
- 作り込みごとの設定の量と生成中のヒントを確認する。候補を選んで編集できるか、再生成の中止で元の本文が残るか、演技の設定で確認を選ぶと矛盾の指摘で話が進まないかを試す。
- 記録するのは検証段階、成否、OS、端末、表示された一般的なエラーと計測値に限る。認可後のURL、メール、トークンをログやスクリーンショットに残さない。
