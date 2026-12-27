---
name: wc-am-internal-license
description: WooCommerce API Manager のクライアント（wc-am-client.php 2.x）を同梱する自社の有料プラグインに、「社内ライセンス」の mu-plugin を生成するスキル。wp-config.php の定数に置いた社内用アカウントのユーザーライセンスキー（旧称 Master API Key）で販売サイトに自動で有効化するので、画面でライセンスキーを入れなくても、未有効化の通知や「Auto-updates unavailable.」が出ず、顧客と同じ経路で更新が届く。商品 ID・販売サイトの URL などはプラグインの `new WC_AM_Client_X_Y_Z(...)` から読み取り、wp-env での確認（販売サイトのモックで 11 の場面）までスクリプトで行う。wp-config.php を触れない・触りたくないサイト向けに、定数だけを定義する「キーのファイル」（別の mu-plugin）の雛形も出せる。「ライセンスキー無しで使えるように」「社内用ライセンスの mu-plugin」「自社・管理先のサイトでキーを入れずに更新したい」「ライセンスの警告を消したい」「wc-am-internal-license」などと言われたら使う。
---

# wc-am-internal-license — 社内ライセンスの mu-plugin を生成する

自社・管理先のサイトで自社の有料プラグインを使うとき、サイトごとにライセンスキーを入力・管理しなくても済むようにする。
生成する mu-plugin は 1 ファイルで、WC AM クライアントのコードは変えない。クライアントが読む option を差し替える。

```bash
S=~/.claude/skills/wc-am-internal-license/scripts
python3 -I "$S/generate.py" --plugin-dir . --product-id 190 --out tools/mu-plugins/jp4wc-pro-internal-license.php
python3 -I "$S/generate.py" --plugin-dir . --product-id 190 --out tools/mu-plugins/jp4wc-pro-internal-license.php --check   # テンプレートとの差
```

## なぜキーが要るのか（キー無しでは更新は取れない）

- 販売サイトの API Manager は、**有効化済みのキーと instance の組にだけ**、更新の `package`（ダウンロード URL）を返す。キーが無い・未有効化の
  instance・期限後は空文字になる（cart-bridge-jp で API Manager 3.6.0・3.8.1 を実測した。`~/Dev/cart-bridge-jp/docs/03-design-decisions.md` の R3-8c）。
  クライアント側の細工だけで「キー無しでダウンロード」はできない
- そこで、販売サイトに社内用の顧客アカウントを作って製品の 0 円の注文を入れ、そのアカウントの **ユーザーライセンスキー**を各サイトの
  `wp-config.php` の定数（またはキーのファイル）に置く。mu-plugin はそのキーでサイトを有効化し、キーを画面・DB に出さない
- ユーザーライセンスキーは、API Manager が顧客アカウントごとに 1 つ発行し、そのアカウントが購入したすべての製品の有効化に使えるキー。
  API Manager 3.8 で表示名が変わった（旧称 **Master API Key**。英語の画面では User license key、内部の名前は今も `master_api_key`）。
  注文ごとの「プロダクトライセンスキー」でもその製品には使えるが、同じ定数を販売サイトの他の製品と共有するならユーザーライセンスキーにする

## 使えるプラグインの条件

| 条件 | 外れたとき |
| --- | --- |
| WC AM クライアント 2.x（`WC_AM_Client_X_Y_Z`）を、プラグインとして（`'plugin'`）作っている | テーマは対象外。generate.py が止める。名前空間の中の完全修飾名（`new \WC_AM_Client_2_12_2(`。wcpdf-jp-v1）も読む。コメント・文字列・HTML の中の呼び出し（コメントアウトした古い呼び出しなど）は読まない。引数の間のコメントと名前付き引数（PHP 8）は読む |
| クライアントに渡す商品 ID が `null` か整数のリテラル（`0`・`00` は `null` と同じ。先頭が 0 の数字は PHP と同じく 8 進で読む: `0177` は 127） | `null` なら `--product-id` が必須（顧客が設定画面で入れる値。API Manager の商品 ID）。クライアントに親 ID（3 番目の引数）を渡している製品は可変商品なので、社内用の注文で買った**バリエーションの ID** を渡す。親 ID を渡すと generate.py が止める（下の「商品 ID」）。ただし止めるのは親 ID が数字（整数か、引用符付きの数字。引用符なしの `0274` は 8 進で 188、引用符付きの `'0274'` は 274）のときだけで、定数（wcpdf-jp-v1 の `LICENSE_PRODUCT_ID`）は読まない（要約に `not read` と出る）。可変商品から単純商品に変えた商品（wcpdf-jp-v1 の 10442）は、親 ID と同じ商品 ID が正しい（親 ID が数字なら `--allow-parent-id` を付ける） |
| 商品 ID が `null` のときは、メインファイルの中で `__FILE__` を渡してクライアントを作っている | 違えば generate.py が止める（クライアントは渡されたファイルのフォルダ名で option を作るので、下位のファイルからだと名前が変わる） |
| 販売サイトの URL が https の文字列リテラル | 定数などで渡しているなら `--api-url` |
| ソフトウェア名が英数字と ` ._()&+-` だけ | 違えば `--title` |
| `$custom_menu` を渡していない、または `menu_slug` を文字列で書いている | 読めなければ `--settings-page` にそのメニューのスラッグ |

generate.py は、メインのプラグインファイル（`Plugin Name:` のある最上位の PHP）を先に、無ければ他の PHP（`vendor/`・`tests/` などは除く）を探す。
プラグインのフォルダ名（サイトでのパス）は `--plugin-dir` のフォルダ名を使う。配布 zip のフォルダ名が違うなら `--slug`。

## 手順

### 1. 販売サイトで準備する（リポジトリの外。ユーザーが行う）

- 社内用の顧客アカウントを作り、対象の製品の 0 円の注文を作る
- **定期購入（WooCommerce Subscriptions）の製品は、ストアで購入して作る**（100% 割引のクーポン。割引の種類は「定期購入の割引率（%）」にして更新も 0 円にし、
  使用制限で社内アカウントのメールアドレスに絞る）。API Manager は定期購入の製品のライセンスを、定期購入の**親注文**（または切り替えの注文）が完了したときにだけ作る
  （3.8.1 の `WC_AM_Order::update_wc_subscription_order()` が `wcs_get_subscriptions_for_order()` で探し、その既定は親注文と切り替えの注文だけ。注文の側の処理は定期購入の品目を飛ばす）。
  管理画面で手作りした注文や定期購入には親注文が無いので、ライセンスがいつまでもできず、有効化は「No licensing resources exist」
  （日本語の販売サイトでは「ライセンスリソースが存在しません」）で断られる。キーと顧客が合っていても同じ（キーが違えば先に「顧客アカウントが存在しません」）。
  注文の画面の「ライセンス管理」に商品 ID とアクティベーション数（`0 / N`）が出ていれば準備できている。「この注文にはライセンスリソースがありません。」ならできていない
  （jp4wc-pro で、手作りの定期購入 #10449 の更新注文がこの状態だった。2026-11-19 にストアで買い直した注文でライセンスができ、shop.okatora.co.jp が有効化した）
- その注文の有効化数と期限を、使うサイトの数と期間に足りるようにする（**サイトごとに有効化を 1 つ使う**。有効化数は商品の設定 × 数量）
- 有効化が断られたら、販売サイトの WooCommerce → ステータス → ログの `wc-am-api-error-log` で、届いた要求の `wc_am_action`・`product_id`・`object`（サイト）と
  エラーを確かめられる（要求の中身にキーも書かれるので、読むときは `api_key` の行を除く）。mu-plugin は失敗すると、設定が同じなら 1 時間は試し直さない。
  販売サイトを直した後は、最長 1 時間待ってから管理画面を開く
- ユーザーライセンスキーを控える。キーはリポジトリ・チャット・issue に書かない。販売サイトで見られる場所（API Manager 3.8.1 のソースで確認）:

  | 場所 | 表示 |
  | --- | --- |
  | 管理画面のユーザー → 社内用アカウントを編集 | 「ライセンスキー」欄の「ユーザーライセンスキー：」。生成・置き換え・無効化もここ |
  | 管理画面の WooCommerce → 注文 → 社内用の 0 円の注文 | 「ライセンス管理」ボックスの上の「ユーザーライセンスキー：」 |
  | 社内用アカウントでログインしたマイアカウント（`/my-account/api-keys/`） | いちばん上の表 |

  「APIマネージャー → 構成 → ライセンスキー → 有効なタイプ」が「プロダクトライセンスキー」だけだと、注文画面とマイアカウントには出ない
  （既定は「ユーザライセンスキー」）。ソースではこの設定は表示の切り替えで、API の照合では読んでいないが、実測はしていない。
  3.8 より前の API Manager では表示名が「Master API Key」のことがある

### 2. 生成する

```bash
python3 -I "$S/generate.py" --plugin-dir . [--product-id N] --out tools/mu-plugins/<slug>-internal-license.php
```

出力の要約（client・plugin file・product ID・API URL・key constant・settings page）を見て、商品 ID と定数の名前をユーザーに確かめる。

**商品 ID**: API Manager は、注文のライセンス（API リソース）を**買った商品の ID** で持ち、要求の `product_id` と完全に一致するものだけを使う。
可変商品（定期購入の月間・年間など）では、それはバリエーションの ID で、親の ID ではない。親の ID で有効化すると「No licensing resources exist」
（日本語の販売サイトでは「ライセンスリソースが存在しません。マイアカウントにログインして…」）で断られる
（API Manager 3.6.0〜3.9.1 のソースの文言。「No API resources exist」は 2.x の文言で、今の版には無い）。API Manager 3.8.1 には親 ID
（`parent_product_id`）からバリエーションをたどる処理もあるが、最後に `product_id` の一致で絞り直す（`get_active_api_resources_by_product_id()`）ので、
親 ID では見つからない。同梱のクライアントが送るのは `product_parent_id` という別の名前なので、その処理も働かない。
社内用の注文がどのバリエーションかは、販売サイトの注文の画面（商品名の後ろのバリエーション名、「ライセンス管理」の商品 ID）で確かめる。
商品 ID が `null` で、クライアントに親 ID を数字で渡している製品では、`--product-id` に同じ値を渡すと generate.py が止める（要約には `the client's parent product ID is N` と出る）。可変商品から単純商品に変えて親 ID と同じ ID が正しい商品は `--allow-parent-id` で通す。親 ID が定数などで読めないときは止めず、要約に `…, not read` と出るので、販売サイトで可変商品かどうかを確かめる。
jp4wc-pro は商品 188 が可変の定期購入（189 = 月間、190 = 年間）で、最初に 188 で作ったファイルが本番（shop.okatora.co.jp）でこのエラーになった。
wp-env のモックは可変商品を再現しないので、商品 ID の誤りは verify-wp-env.sh では見つからない。
定数の名前は既定で販売サイトのホストから作る（`wc4jp-pro.work` → `WC4JP_PRO_INTERNAL_API_KEY`。同じ販売サイトの製品は同じ定数を共有する）。
生成したファイルは `php -l` を通してから書く。

wp-config.php を編集しないサイトがあるなら、`--key-file FILE` でキーのファイルも出す（`--check` と一緒でもよい）。

```bash
python3 -I "$S/generate.py" --plugin-dir . [--product-id N] --out tools/mu-plugins/<slug>-internal-license.php --check --key-file <リポジトリの外>/<slug>-internal-license-key.php
```

- 中身は `if ( ! defined( '<定数>' ) ) { define( '<定数>', '' ); }` だけの mu-plugin。キーは空で出すので、ユーザーがエディタで貼る。
  スクリプトにもチャットにもキーを渡さない
- 書き先は**リポジトリの外の新しいファイル**だけ。`--plugin-dir` の中と、既にあるファイル（キーを貼った後かもしれない）は止める（exit 2）
- キーが空のままなら、本体の mu-plugin は定数が無いのと同じく何もしない。`wp-config.php` に定数があれば、そちらが勝つ

### 3. リポジトリに置く（コード扱い。ブランチと PR で）

- 置き場所は `tools/mu-plugins/`。`.distignore` に `/tools/` を足し、配布 zip に入れない
- `phpcs.xml` の `WordPress.Files.FileName.InvalidClassFileName` に `<exclude-pattern>/tools/mu-plugins/[^/]+-internal-license\.php$</exclude-pattern>` を足す
  （ファイル名は製品名、クラス名はテンプレートの版なので一致しない）。製品の接頭辞を `PrefixAllGlobals` で検査しているなら、
  `WordPress.NamingConventions.PrefixAllGlobals.NonPrefixedClassFound` にも同じ除外を足す（クラスは製品共通の `AW_WC_AM_Internal_License_<版>`）。
  PHPCS は sniff ごとの `exclude-pattern` を絶対パスへの正規表現として当て、`type="relative"` も効かない（PHPCS 3.13 の `File.php`）ので、
  リポジトリの直下には固定できない。そこで生成するファイルの名前まで書く。アンカーの無い `tools/mu-plugins/` だと、パスにその文字列を含む場所に
  clone したとき本体全体の検査が外れ（wcpdf-jp-v1 の review-loop R1-1）、`/tools/mu-plugins/[^/]+\.php$` でも、clone 先そのものが
  `tools/mu-plugins` なら直下のファイルが外れる（PHPCS 3.13.5 で実測。issue #14）。jp4wc-pro の `phpcs.xml` はまだアンカーが無く、
  wcpdf-jp-v1・v2 の `.phpcs.xml.dist` は `[^/]+\.php$` のまま
- `composer phpcs`・`phpcbf` の対象と `phpstan.neon` の `paths` に `tools/` を足し、CI で崩れないようにする
- 生成したファイルは手で直さない。直すならテンプレート（下の「テンプレートを直すとき」）

### 4. wp-env で確かめる

```bash
M=$(mktemp -d)
python3 -I "$S/generate.py" --plugin-dir . [--product-id N] --out tools/mu-plugins/<slug>-internal-license.php --check --verify-mock "$M/0-mock.php" --key-file "$M/key.php"
bash "$S/verify-wp-env.sh" --mu-plugin tools/mu-plugins/<slug>-internal-license.php --mock "$M/0-mock.php" --key-file "$M/key.php"
```

- wp-env の development サイトが起動している必要がある（`npx wp-env start`）。管理者は既定で `admin` / `password`（`--user`・`--password`）
- development の `wp-content/mu-plugins` が無いと「`--mu-dir … is not a directory`」で止まる（WordPress は無くても動くので、wp-env の既定では作られない）。
  エラーに出たパス（`~/.wp-env/<ハッシュ>/WordPress/wp-content/mu-plugins`）を `mkdir` してから回し、終わったら `rmdir` する（wcpdf-jp-v1）
- モック（`--verify-mock`）は、ダミーのキーで定数を定義し、販売サイトへの要求をすべて `pre_http_request` で答える一時 mu-plugin。**本物の販売サイトへは出ない**
- 場面は S0（mu-plugin 無し）・S1（有効化が通る。クライアント自身の要求も本物のキーを本文に載せて届き、URL にキーのある要求が 1 つも無い。
  クライアントと同じ形でも、別の商品 ID の要求と、同じホストの別の販売サイト宛ての要求は送り直さない。証明書の検証を切った要求も、検証をオンにして送り直す）・
  S2（「同じ instance で有効化済み」と断られ、状態確認で通す）・S3（キーが通らない）・
  S9（S3 の直後にキーを変える → 1 時間待たずに有効化する）・S10（有効化の要求がメッセージの無い `WP_Error` で失敗 → 成功と取り違えない）・
  S5（販売サイトが有効化を消して 1 日たった → 状態確認で気付いて有効化し直す）・S11（日次の状態確認が HTTP 503 → 有効化を残し、
  有効化し直さず、1 時間は聞き直さない）・S6（ログインしていない `admin-post.php` への要求では有効化しない）・
  S7（定数を後から読まれる mu-plugin で定義しても効く）・S4（定数が無い）。`--key-file` を渡すと、S7 はキーのファイルにダミーのキーを入れた写しで
  確かめ、S8（キーのファイルを空のまま置く → 何もしない）が増える。`--key-file` はキーが空のままのファイルだけを受け付ける
  （キーを貼ったファイルは exit 2。本物のキーを開発サイトへ写さない）。判定はサイトの言語に依らない印（設定画面へのリンク・自動更新の列・
  更新の行の `update-link`）と、このファイルの英語の文言で見る。クライアントの要求は、いつも `product_parent_id` を送ることで mu-plugin 自身の要求と見分ける
- 終わると（失敗・中断も）写したファイルと触った option・transient を消し、クライアントの option が前と同じかを確かめる。失敗したときは取得した HTML を残してパスを出す
- 実際の zip のダウンロードと更新はしない（package の URL はモックの偽物）。本物の更新は、本番サイトに置いた後に次の版で確かめる

### 5. サイトに置く

- `wp-content/mu-plugins/` にファイルを写し、`wp-config.php` に `define( '<定数>', '<ユーザーライセンスキー>' );` を足す
  （`/* That's all, stop editing! */`〔日本語版は「編集が必要なのはここまでです」〕の行より上）
- `wp-config.php` を編集できない・したくないサイトでは、手順 2 の `--key-file` で出したキーのファイルに、エディタでキーを貼って
  `wp-content/mu-plugins/` に置く（`wp-config.php` は触らない）。定数は `muplugins_loaded` で読むので、ファイル名の順は問わない。
  キーを貼ったファイルは、リポジトリにも配布物にも入れない。`wp-content` を git やデプロイツールで管理しているサイトでは、その管理対象から外す
  （入れるとキーがリポジトリに残る。外さないとデプロイでファイルが消える）。止めるときはこのファイルを消す
- 管理者が管理画面を 1 回開くと有効化される。プラグイン一覧の行に「Licensed with the internal key (mu-plugin)」が出ればよい
  （失敗するとプラグイン一覧と更新の画面にだけ理由を出し、1 時間おきに再試行する。キーを直したなら待たずに試す）
- 定期購入の製品なら、キーが効くのは定期購入が「有効」か「キャンセル待ち」の間だけ。「保留」になると API Manager は有効化を消す
  （`wc-am-subscription.php`。期限切れや My Account からの削除も同じ）。mu-plugin は 1 日 1 回の状態確認で気付き、有効化し直す。
  定期購入が戻っていなければ失敗の理由がプラグイン一覧に出る

### 6. 外すとき

- ファイルを消すと、通常のライセンスの動作（未有効化の通知など）に戻る。キーは DB に無いので残らない
- **販売サイト側の有効化は残る**。My Account の API Keys からそのサイトの有効化を外す
- このファイルの記録（option `<data_key>_internal_license`）は残っても害は無い。消すなら `wp option delete`

## 生成されるファイルの動き

| 目的 | 仕組み |
| --- | --- |
| キーを渡す | `pre_option_<data_key>` で `<data_key>_api_key` に**代わりの値**（`internal-license-mu-plugin`）を返す。`pre_update_option_` で DB に書かせない |
| クライアントの要求 | クライアントは要求の URL のクエリ文字列にキーを入れる（2.12.2 の作り）。URL はデバッグ用のプラグイン・プロキシ・アクセスログに残りうるので、本物のキーは渡さない。`pre_http_request`（優先度 1）で、販売サイトの `wc-api=wc-am-api` への代わりの値の要求を捕まえ、本物のキーとほかの値を POST の本文に載せて、転送しない設定で送り直す。証明書の検証は必ずオンにする（クライアントは `.test`・`*.wpengine.com` などステージングと見たホストで検証を切るが、送り直す要求には本物のキーが入る。1.2.2 で直した）。捕まえるのは、ホストとパスが API の URL と同じで、`product_id` がこのファイルの商品 ID の要求だけ（別の製品用に生成したファイルも同じ代わりの値を使うので、ホストだけで見ると他の製品の要求を自分のキーで送ってしまう。1.2.1 で直した）。何かの理由で捕まえられなくても、販売サイトに届くのは代わりの値だけ（失敗するだけ） |
| 未有効化の通知を出さない | `pre_option_<data_key>_activated` を `Activated` にする |
| 商品 ID を渡す（クライアントが `null` のとき） | `pre_option_wc_am_product_id_<slug>` で返し、書かせない |
| 定数を読む時点 | `muplugins_loaded`（すべての mu-plugin の後、クライアントを作る `init` の前）。`wp-config.php` でも別の mu-plugin でも定義できる |
| 有効化 | 管理者（`manage_options`）の `admin_init`（優先度 20。クライアントが instance を作った後。ログインしていない `admin-post.php` でも `admin_init` は走るので権限で絞る）で、キー・商品 ID・instance・サイトのアドレスの HMAC が前回の成功と違えば、販売サイトに `activate` を POST の本文で送る（転送しない・15 秒）。断られたら `status` で有効か確かめる。成功したら `update_plugins` を捨てる |
| 有効化の確認 | 前回の成功と同じでも、1 日たったら `status` で確かめる。販売サイトが有効化を消していれば（期限・定期購入の保留・My Account からの削除）有効化し直す。`status` が取れない（通信の失敗・200 以外・JSON でない）ときは消えたと見なさず、有効化を残して 1 時間後に確かめ直す |
| 失敗 | 理由（タグを除き 300 字まで。空になったら「The request failed without a reason.」。空文字は成功の印なので使わない）を記録し、記録の「有効化済み」を消して、1 時間の transient で再試行を止める。transient は失敗した設定の HMAC を持つので、キー・商品 ID・instance・アドレスが変われば待たずに試す。プラグイン一覧と更新の画面にだけ出す（`manage_options`） |
| 設定画面を閉じる | メニューから外し、直接開いたらプラグイン一覧へ転送する（入力欄に差し替えたキーが出るため） |
| 置いてあると分かるように | プラグイン一覧の行に「Licensed with the internal key (mu-plugin)」 |
| 何もしない条件 | 定数が無い・形が違う（`[A-Za-z0-9_-]{1,190}`）・販売サイトが https でない・マルチサイト |

`<data_key>` は `wc_am_client_` ＋（クライアントに渡す商品 ID、`null` ならプラグインのフォルダ名）を、クライアントと同じく小文字にして ` _&?-` を `_` にしたもの。

## 限界・注意

- 有効化も、送り直すクライアントの要求（`status`・`update`・`plugininformation`）も、パラメーターを POST の本文で送る。クライアント自身は
  URL のクエリで送るので、販売サイトの API Manager が本文の値を読むことは前提になる（モックは両方を受ける）。
  本物の販売サイト（wc4jp-pro.work）では、2026-11-19 に jp4wc-pro（shop.okatora.co.jp）で本文の値の `activate` が通り、
  2026-12-05 に wcpdf-jp-v2 のデモサイトで有効化と、送り直した `update` での更新のテストが通った
  （テンプレート 1.2.2。送り直す要求の URL に残るのは `wc-api` だけで、キーも商品 ID も本文にしか無い）。`status` と `plugininformation` は個別には確かめていない。
  キーが URL に出なくなったのは社内のキーだけで、顧客のキーで有効化したサイトのクライアントは今もクエリで送る（jp4wc-pro PR #19 の Codex 指摘）
- 有効化したサイトでは、プラグイン一覧の自動更新の列が「Auto-updates enabled」のラベルになる（クライアントの `auto_update_plugin` が true を返すため）。
  ただしクライアントはこのフィルターと更新の確認を `is_admin()` のときだけ登録し、バックグラウンドの自動更新は cron で動くので、
  実際に自動で更新される可能性は低い（コードを読んだ判断。実測していない）。キーを有効化した顧客のサイトと同じ
- `<data_key>_activated` には書き込みを止めていない（クライアントが `Deactivated` などを書く）。秘密の値ではなく、mu-plugin を外した後の本当の状態になる
- DB を複製したサイト（本番から作ったステージングなど）は instance が同じなので、同じ有効化を共有する（アドレスが違うので有効化を送り直すが、「有効化済み」→状態確認で通る）
- マルチサイトは対象外で、置いても何もしない（記録がサイトごとの option、更新の情報がネットワークで 1 つ。wp-env では確かめられないので、
  `is_multisite()` のガードは test-generate.sh が文字列で見るだけ）
- 通知と行の文言は翻訳しない（英語のまま）。社内用で配布物に入らず、テンプレートは製品をまたいで共通なので、製品の `.po` に入れると
  配布しないファイルの文字列を配ることになる。verify-wp-env.sh もこの英語の文言を判定に使う（jp4wc-pro PR #19 の Copilot 指摘で判断）
- 顧客のキーで有効化済みのサイトに置くと、こちらのキーが優先される。顧客の有効化は販売サイトに残るので、先に無効化してもらう
- クライアントの版を上げたら（`WC_AM_Client_2_12_2` → 次の版）、`--check` と wp-env の確認をやり直す。option の名前は 2.x で同じだが、作りが変わりうる

## テンプレートを直すとき

1. `templates/internal-license.php`（と、必要なら `templates/verify-mock.php`）を直し、`scripts/generate.py` の `TEMPLATE_VERSION` を上げる
   （クラス名 `AW_WC_AM_Internal_License_<版>` が変わり、版の違うファイルが同じサイトで並んでも衝突しない）。
   キーのファイル（`templates/internal-license-key.php`）はクラスを持たず、リポジトリにも置かないので、直しても版は上げなくてよい。
   ただし `define( '<定数>', '' );` の行の形は `verify-wp-env.sh` と `test-generate.sh` が探すので変えない
2. `bash scripts/test-generate.sh`（生成のシナリオテスト）
3. 使っているリポジトリで `generate.py ... --check` が差を出すので、生成し直して `verify-wp-env.sh` を流し、PR にする

## generate.py の `code_only` を直すとき

`code_only` は PHP のコメント・文字列・heredoc を手で読むので、直すたびに 1 段奥の読み違いが出やすい（PR #60 では 3 ラウンド続いた）。
直したら、`test-generate.sh` に加えて `compare-code-only.py` を流し、PHP 自身の読み（`token_get_all`）と比べる。PHP 8.0 以上が要る。
直すのは配置先（`~/.claude/skills/`）ではなく claude-skills の作業ツリーなので、スクリプトもそこのものを流す（隣の `generate.py` を読む）。

```bash
S='<claude-skills の作業ツリー>/skills/wc-am-internal-license/scripts'
python3 -I "$S/compare-code-only.py" combos --old '<直す前の generate.py>'                   # 読み違えやすい部品の総当たり
python3 -I "$S/compare-code-only.py" combos --random 30000 --old '<直す前の generate.py>'    # 部品 3〜4 個の無作為
python3 -I "$S/compare-code-only.py" files '<プラグインのディレクトリ>' --old '<直す前の generate.py>'   # 実物の .php
```

値の中の `'` は `'\''` と書く。exit 0 だけが「比べたものはすべて PHP と同じ」。1 は直した版に違うところがある（`broken` は直した版で壊れた分。
比べられなかったものが別にあっても 1 で、その名前も出る）、2 は違いは見つからないが比べきれていない（PHP が無い、比べたものが 0 件、読めないファイルがあるなど）。新しい構文や直した読み違いは、スクリプトの部品の表
（`PIECES`）に足してから流す。読み違えると分かっていて直していない形は `--help` にある（表に足すと、今の版で差が出る）。

## 使っているリポジトリ

| リポジトリ | ファイル | 商品 ID | 定数 |
| --- | --- | --- | --- |
| jp4wc-pro | `tools/mu-plugins/jp4wc-pro-internal-license.php` | 190（社内用の注文の「年間」のバリエーション。クライアントには `null` と親 ID 188） | `WC4JP_PRO_INTERNAL_API_KEY` |
| wcpdf-jp-v1 | `tools/mu-plugins/wcpdf-jp-v1-internal-license.php` | 10442（単純商品。作った時点は可変商品で、クライアントには `null` と親 ID の定数 `LICENSE_PRODUCT_ID`〔10442〕。ソフトウェア名が関数〔`plugin_name()`〕なので `--title`） | `WC4JP_PRO_INTERNAL_API_KEY` |
| wcpdf-jp-v2 | `tools/mu-plugins/wcpdf-jp-v2-internal-license.php` | 10566（可変商品 10564 の「無制限」のバリエーション〔10565 は 2 サイト〕。クライアントには `null` と親 ID の定数 `LICENSE_PRODUCT_ID`〔10564〕なので generate.py は 10564 を止めない。販売サイトの公開の Store API `wp-json/wc/store/v1/products/<親 ID>` の `type`・`variations` で確かめた。ソフトウェア名が関数〔`plugin_name()`〕なので `--title`。v1 の生成物を同じ `mu-plugins/` に置いても verify-wp-env.sh が PASS〔同じ版のクラスは名前の順で v1 のファイルが定義する。v1 は wp-env に入れていないので、確かめたのはクラスの共有と v2 が邪魔されないことで、2 つが同時に有効化する形ではない〕。2026-12-05 にデモサイトで、社内用アカウントの 0 円の注文と、定数を `wp-config.php` ではなくキーのファイルで渡した形で、本物の販売サイトが 10566 で有効化し、更新も届いた） | `WC4JP_PRO_INTERNAL_API_KEY` |
