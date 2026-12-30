# Lorelia

AIと会話しながら、物語の登場人物のひとりを演じるための試作です。

## iPhone単体での動作検証

[TestFlightの準備と検証項目](ios/TESTFLIGHT.md)

「北門の夜」を題材に、iPhoneから直接ChatGPTに接続し、モデルを選んで日本語の物語を生成します。PCの常時起動や共有のAPIキーは不要です。実際の利用には対象アカウントと生成権限、インターネット接続が必要です。iOSでの実際の認可と生成は検証中です。

- SwiftUI / iOS 17.4以上。Xcode 26以降のMacで `cd ios && bash prepare.sh` を実行し、生成された `Lorelia.xcodeproj` を開きます。準備時にXcodeGen 2.49.1の配布物を取得し、SHA-256を確認します。
- GitHub ActionsでiPhoneシミュレーター上のテストと署名なしの実機向けビルドを行います。シミュレーターのテストで外部認証や生成は行いません。
- サインインはシステムの認証画面で行います。端末内のHTTP待受は認可中だけ開き、接続情報はこの端末のキーチェーンに保存します。
- 入力と会話の履歴、演技の指示は、送信に同意して送信したときにOpenAIへ渡ります。生成にはChatGPTの利用枠を使い、利用設定によってはクレジットが消費されます。この試作では会話をメモリ上にだけ保持し、最大10往復まで試せます。
- [Sign in with ChatGPT の認可手順](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)と[プラン利用時の生成仕様](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)を参照しています。
