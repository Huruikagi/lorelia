# Lorelia

AIと会話しながら、物語の登場人物のひとりを演じるための試作です。

## iPhone単体での動作検証

[TestFlightの準備と検証項目](ios/TESTFLIGHT.md)

「北門の夜」を題材に、iPhoneから直接ChatGPTに接続し、モデルを選んで日本語の物語を生成します。PCの常時起動や共有のAPIキーは不要です。生成には対象アカウントと生成権限、インターネット接続が必要です。

- サインインはシステムの認証画面で行います。端末内のHTTP待受は認可中だけ開き、接続情報はこの端末のキーチェーンに保存します。
- 入力と保存済みの会話履歴、演技の指示は、同意して送信したときにOpenAIへ渡ります。生成にはChatGPTの利用枠を使い、利用設定によってはクレジットが消費されます。
- [Sign in with ChatGPT の認可手順](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)と[プラン利用時の生成仕様](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)を参照しています。

## Phase 1 での保存と再開

- 生成が完了したら、入力と本文を一緒にこのiPhoneのSQLiteに保存します。下書きと生成途中の本文は保存しません。保存機能がなかった旧版の会話は引き継げません。
- 現在はアカウントごとに1つの物語を最大10往復まで試せます。再起動すると、モデルの取得に先立って前回の会話を表示します。上限に達した後も読み返せます。
- 「切断」後も本文は端末に残ります。同じアカウントで再接続して再開できます。「やり直す」で消去を確定すると、そのアカウントの物語を元に戻せません。保存先はバックアップ対象から除外しており、端末間の同期はありません。

## 開発

- Rustの安定版をrustupで用意します。WindowsではMSVCのC++ビルドツールも必要です。ルートで `cargo test --locked --lib` を実行すると、共通ロジックの保存・復元・次の送信内容を検証できます。Windowsの画面は未実装です。
- iOS 17.4以上が対象です。Xcode 26以降のMacで `cd ios && bash prepare.sh` を実行し、生成された `Lorelia.xcodeproj` を開きます。Rust変更後も準備を再実行します。UniFFIでSwift用のコードを生成し、実機とMacのCPUに合わせたシミュレーター用の静的ライブラリを構築します。XcodeGen 2.49.1の配布物は取得時にSHA-256を確認します。
- GitHub ActionsでWindowsのRustテスト、iPhoneシミュレーターのテスト、署名なしの実機向けビルドを行います。シミュレーターのテストで外部認証や生成は行いません。
