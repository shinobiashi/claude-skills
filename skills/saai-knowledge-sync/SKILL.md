---
name: saai-knowledge-sync
description: リポジトリの Markdown の原稿（kb/・faq/ と manifest.json）を、SAAI Knowledge（FAQ / ナレッジベースの WordPress プラグイン）のサイトへ登録・更新するスキル。原稿をブロックエディターのマークアップに変換し（kbtool.py。段落・見出し・リスト・表・コード・画像）、変わった項目だけを下書きで送り、サイトが返した ID と状態を対応表に書き戻す。カテゴリー（saai_category）の階層と並び、商品への紐づけ（SAAI Knowledge for WooCommerce）、FAQ の並び順の決まり、公開前のプレビュー、公開後の確認までを含む。URL を変えたときに、原稿の無い投稿（商品の説明など）に残った古いリンクを、1 回だけ出てくることを確かめて置き換えるスクリプト（replace-in-posts.js）も持つ。「ナレッジを登録して」「FAQ を作って登録して」「SAAI Knowledge に反映して」「readme の FAQ をサイトに載せて」「ナレッジの原稿を直したのでサイトも更新して」「docs/knowledge を同期して」「URL を変えたので商品の説明の古いリンクを直して」などと言われたら使う。
---

# saai-knowledge-sync — 原稿から SAAI Knowledge へ登録・更新する

販売サイトなどの SAAI Knowledge に載せる FAQ とナレッジベースを、**リポジトリの原稿を正**として管理する。
サイトの編集画面で直接書くと、readme や実装が変わったときにどこを直すのかが分からなくなる。原稿を直し、変換し、変わった分だけ送る。

```bash
K=~/.claude/skills/saai-knowledge-sync/scripts/kbtool.py
python3 -I "$K" check   docs/knowledge                      # 原稿の検査（front matter・書き方・スラッグの重複）
python3 -I "$K" payload docs/knowledge payload.json         # 送るもの（新規と、前回から変わったもの）
python3 -I "$K" payload docs/knowledge payload.json --all   # 全件を送り直す
python3 -I "$K" payload docs/knowledge payload.json --publish  # 下書きを公開にするだけ
python3 -I "$K" apply   docs/knowledge payload.json results.txt  # サイトが返した ID・状態を manifest.json へ
```

| ファイル | 役割 |
|---|---|
| `scripts/kbtool.py` | 原稿の検査、Markdown → ブロックのマークアップ、送るデータ（payload）の作成、対応表の更新 |
| `scripts/send-payload.js` | 管理画面のページで動かす。payload を受け取るファイル入力を足し、WordPress の REST API へ 1 件ずつ送る（エンドポイントはページの `wpApiSettings.root` から作る） |
| `scripts/read-results.js` | 送信の進み具合と結果（`file|id|status|same` の行）を読む |
| `scripts/replace-in-posts.js` | 管理画面のページで動かす。原稿の無い投稿の文字列（古いリンク）を探し（find）、1 回だけ出てくることを確かめて置き換え（replace。既定は dry-run）、結果と元の本文を読む（results） |
| `scripts/test-kbtool.sh` | kbtool.py のシナリオテスト（ネットワーク・ブラウザー不要） |
| `scripts/test-replace-in-posts.sh` | replace-in-posts.js のシナリオテスト（Playwright の Chromium。管理画面と REST は `page.route` の偽物。`PLAYWRIGHT_DIR` で playwright の場所を変えられる） |

## 前提を確かめる

- サイトに **SAAI Knowledge** が入っている（投稿タイプ `saai_faq`・`saai_kb`・`saai_glossary`、タクソノミー `saai_category`）。商品に紐づけるなら **SAAI Knowledge for WooCommerce** も。WordPress.com の連携があれば `wpcom-content-types-list` で見える。
- 既にある内容を先に見る（`wpcom-content-items-list` を `status: any` で、`wpcom-content-terms-list` で `saai_category`）。同じ内容を別の場所（固定ページ、古いナレッジの投稿タイプ）に書いていないかも見て、重なるものは写さずリンクする。
- 書く内容の元を決める。プラグインなら **readme.txt（機能説明・FAQ）と、画面の訳語（`.po`）**。readme に無い動きを足さない。画面のラベルは訳語をそのまま使う（自分で訳さない）。

## 原稿の置き方

```
docs/knowledge/
  README.md        どこから書いたか・書き方・反映の手順（リポジトリごとに書く）
  manifest.json    カテゴリーのターム ID、ファイルごとの投稿 ID・状態・ハッシュ
  kb/01-install.md ナレッジの記事（saai_kb）。1 ファイル 1 記事
  faq/xxx.md       FAQ（saai_faq）。1 ファイル 1 問。title が質問、本文が回答
```

front matter:

```
---
type: kb
slug: myplugin-install
title: インストールとライセンスの有効化
category: myplugin-getting-started
order: 10
products: [188]
source: readme.txt (Installation)
---
```

この形をそのまま写して使う（値の後ろに `#` のコメントを書くと、値の一部として読まれて `check` が止める）。

| キー | 書くこと |
|---|---|
| `type` | `kb` か `faq`（フォルダーと同じ） |
| `slug` | 半角の英小文字・数字・ハイフン。必ず書く（日本語のタイトルから作らせない） |
| `title` | 記事の題名。FAQ は質問 |
| `category` | `saai_category` のスラッグ。複数は `[a, b]` |
| `order` | 並び順（小さいほど前） |
| `products` | 紐づける商品 ID。無ければ行ごと省く |
| `source` | 元にした箇所 |

本文は Markdown の一部だけ: 段落（1 段落 1 行）、`##`・`###`、`- ` と `1. `（入れ子なし）、表（見出し行と `|---|`）、```` ``` ````、文中の `` `code` ``・`**太字**`・`[文字](URL)`。それ以外は `check` が止める。
**ナレッジの記事には `##` が要る**（右の目次は `core/heading` から作られる。無いと目次が空になる）。FAQ の回答には見出しを使わない。

`manifest.json` の形（初回は `items` を空にして作る）:

```json
{
  "site": "https://example.com",
  "product_id": 188,
  "taxonomy": "saai_category",
  "categories": {
    "myplugin": {"id": 370, "name": "My Plugin", "parent": null, "saai_order": 10},
    "myplugin-getting-started": {"id": 372, "name": "導入", "parent": "myplugin", "saai_order": 10}
  },
  "faq_date_base": "2026-12-01T12:00:00",
  "timezone": "Asia/Tokyo",
  "items": {}
}
```

### 画像（設定画面のスクリーンショットなど）

1. 画像を撮る。設定画面は、ローカルの開発サイト（サイトの言語を原稿の表記と同じにしたもの）を Playwright で開き、パネルの要素だけを撮ると、管理バーや通知が入らない。OFF の機能を撮るときは、その機能を有効にするスイッチだけを画面上で ON にする（保存しない）。「パネルの最初のスイッチを ON にする」と機械的に書くと、関係のない設定まで ON の画像になり、読んだ人がそのとおりに設定する（jp4wc-pro の「ご依頼主情報」で起き、公開後に撮り直した。撮り直したら、保存済みの値と画像を照らす）。**公開する前に、上げるファイルそのものを 1 枚ずつ見る**（撮り直したら見直す）: API キー・Webhook の URL・メールアドレス・開発環境だけの警告が写っていないか、ブラウザーの部品（日付の入力・ファイル選択）が別の言語になっていないか。
2. サイトのメディアライブラリに上げる（画像は公開してよいもの。有料の zip とは違う）。管理画面の `media-new.php` のファイル入力に `file_upload` でまとめて渡せる。上げた後、REST の `/wp/v2/media?search=<接頭辞>` で ID と URL を読む。
3. 画像のファイルは原稿のフォルダーの `images/` に置き、`manifest.json` の `media`（`"images/<ファイル>": {"id": …, "url": …}`）に ID と URL を書く（`kbtool.py` はこのキーを読まない。上げ直さないための記録）。
4. 原稿には 1 行に 1 つ、`![説明](https://…/uploads/….png)` と書く。説明（alt）は必須。段落の中には書けない。
5. 最初の 1 本だけ送り、実際のページで色・幅・目次を見てから残りを送る。

`kbtool.py` は画像ブロックにデュオトーンの解除（`"style":{"color":{"duotone":"unset"}}`）を付ける。テーマが画像ブロックにデュオトーンをかけているサイトでは、付けないとスクリーンショットの色が変わる（wc4jp-pro.work ではオレンジ色になり、公開済みの記事で気づいた）。

## 並びと表示の決まり（SAAI Knowledge 1.0.x）

- **カテゴリー**: ナレッジのサイドバーは `saai_category` の階層そのまま。FAQ の一覧は、各 FAQ の「表示順で最初のカテゴリー」ごとにまとめる。並びはタームのメタ `saai_order`（小さいほど前）、同じなら名前。製品ごとに親を 1 つ作り、その下に機能ごとの子を作ると、サイドバーは製品 › 機能 › 記事になり、FAQ は機能ごとにまとまる。項目には子だけを付ける。
- **ナレッジの並び**は `menu_order`（`order` がそのまま入る）。
- **FAQ の並びは公開日時の新しい順**（`saai_faq` は `menu_order` を持たない）。`faq_date_base` から `order` 分だけ前の日時を付けるので、`order` が小さいほど先頭になる。`faq_date_base` は過去の日時にする（未来だと予約投稿になる。未来なら `payload` が止める）。日時はサイトのタイムゾーンで書き、`timezone` にその名前を書いておくと、そのタイムゾーンの今と比べる（無ければこのコンピューターの時刻と比べる）。
- **商品への紐づけ**はメタ `saai_linked_products`（商品 ID の配列。1 値 1 行）。公開すると、商品ページに「FAQ」タブ（紐づけた FAQ が全部アコーディオンで出る）と「関連ドキュメント」（ナレッジの一覧）が加わる。**公開は商品ページも変える**と利用者に伝える。
- **用語集（`saai_glossary`）は、頼まれるまで作らない**。登録した用語が、サイトの投稿・固定ページ・ナレッジ・FAQ の本文で自動リンクになる（サイト全体に効く）。

## 手順

### 1. カテゴリーを作る（初回・機能を足したとき）

WordPress.com の連携なら `wpcom-content-terms-create`（`taxonomy: saai_category`、`slug`、`parent`、`meta: {"saai_order": 10}`）。返った ID を `manifest.json` の `categories` に書く。空のカテゴリーは、項目を公開するまで訪問者には出ない。

### 2. 原稿を書いて検査する

`check` が 0 problems になるまで直す。1 件だけ先に下書きで送り、読み直して、本文・スラッグ・カテゴリー・紐づけが保存されることを確かめてから残りを書くと、手戻りが少ない。

### 3. 送る

`payload` で送るデータを作る。新規は必ず下書きになり、既存の項目は状態を変えずに中身だけ更新する。

**少ないとき（1〜3 件）**は連携の `wpcom-content-items-create` / `update` で 1 件ずつ送れる（`saai_category` はターム ID の配列、`meta.saai_linked_products`、`saai_kb` は `menu_order`、`saai_faq` は `date`）。本文は payload の `content` をそのまま渡す。

**まとめて送るとき**は、ログイン済みの管理画面のページから REST API へ送る（本文を手で写さないので、原稿と一字も違わない）:

1. Claude in Chrome で、そのサイトの管理画面（たとえば FAQ の一覧）を開く。ログインしていなければ、利用者にログインを頼む（パスワードは入力しない）。
2. `send-payload.js` の step 1 を `javascript_tool` で実行する（ファイル入力が足される）。
3. `find` で "knowledge payload file" の入力を探し、`file_upload` で `payload.json` を渡す。
4. step 2 を実行する（`started` が返る）。1 つのページから送れる payload は 1 つで、送り終えた後でも step 2 は二度目を断る（新規の項目がもう一度作られるため）。別の payload（公開など）を送るときは、結果を保存してからページを読み込み直し、step 1 からやり直す。
5. `read-results.js` を、`done` が true になるまで間をあけて実行する。下書きの作成は 1 件 2 秒、公開は 1 件 2〜3 秒かかる。
6. `failed` が空で、`changedByTheSite` が空であることを確かめる。`lines` を `results.txt` に保存し、`apply docs/knowledge payload.json results.txt` で `manifest.json` に書き戻す。`apply` は、ハッシュとスラッグを送った payload から取る（送った後に直した原稿は、次の `payload` でもう一度送られる。`NOTE … changed since the payload was made` と出る）。

### 4. プレビューで確かめてから公開する

下書きのプレビュー（`/?post_type=saai_kb&p=<ID>&preview=true`）で、サイドバーのツリー、右の目次、リスト・表・コードの見え方を確かめる。公開は、利用者に内容を見てもらってから: `payload --publish` → 手順 3 と同じ送り方（ページを読み込み直してから）→ `apply`（公開の payload を渡す）。下書きを送った後に直した原稿があると、`--publish` は止まる（公開は状態しか送らないので、古い下書きが公開される）。先に `payload`（`--publish` なし）で送り直す。

### 5. 公開後に確かめる

- `/faq/`: カテゴリーごとのまとまりと、その中の順番（`wpcom-rendered-page-get` の見出しの並びで分かる。`FAQPage` の JSON-LD も出る）
- `/kb/` と記事 1 本、商品ページ（「FAQ」タブと「関連ドキュメント」）
- `wpcom-rendered-page-get` が 403 を返しても、訪問者に 403 とは限らない。`curl` にブラウザーの User-Agent を付けて確かめる

### 6. 原稿と `manifest.json` をコミットする

`*.md` と `docs/` の下だけの変更なので、ドキュメントの更新として扱える（リポジトリの決まりに従う）。

## 原稿の無い投稿のリンクを直す（URL を変えたとき）

ナレッジの一覧の URL を変えたり、古い固定ページを転送に切り替えたりすると、原稿の無い投稿に古いリンクが残る（WooCommerce の商品の説明・短い説明、固定ページ、投稿など）。
原稿のある項目は、原稿を直して `payload` で送る。原稿の無い投稿は `scripts/replace-in-posts.js` で、ログイン済みの管理画面のページから直す。
本文はページの中で読んで置き換えるので、Claude が本文を写さない（連携の `wpcom-content-items-update` に本文を渡すと、一字違いが入りうる）。
`unfiltered_html` の権限を持つユーザー（シングルサイトの管理者）でログインする。持たないユーザー（マルチサイトのサイト管理者、`DISALLOW_UNFILTERED_HTML` のサイト）では、保存のときに本文全体が kses を通り、計画に無い iframe や script まで削られるので、dry-run の時点で投稿を飛ばす。

ファイルは 3 つの節（`// ---- find ----`・`// ---- replace ----`・`// ---- results ----`）に分かれている。節の行から次の節の行の手前までを `javascript_tool` で実行し、書き換えるのは節の先頭の設定（`NEEDLE`・`PLAN` など）だけにする。
どの節も、処理をページの中で始めて最大 `WAIT_MS`（25 秒）待つ。終わらなければ `done: false` が返るので、`results` 節を `done` が true になるまで実行する。

1. **探す（find）**: `NEEDLE` に古い文字列（例: `wc4jp-pro.work/kb/`）を書く。`TYPES` が `null` なら、REST に出ている投稿タイプをすべて探す（下書き・非公開・予約投稿も）。返った `hits` の `key`（`product/123` の形）が、計画のキーになる。
   - `errors` に出たタイプは探せていない（0 件ではない）。`noContent` に出たタイプは本文を読めていない。
   - `elsewhere` は、サイトの検索には当たったが、本文・抜粋・タイトルにそのままの文字列が無い投稿（大文字と小文字の違いなど）。
   - `notSearched` のタイプ（メディア・メニューの項目・テンプレート・テンプレートパーツ）は探していない。メニューの画面とサイトエディターで見る。メタ（商品のメタにリンクを持つ拡張など）も探していない（WordPress の検索が見るのはタイトル・抜粋・本文だけ）。
   - 次の文字列は断る。それらを含まない一部で探す（日本語のスラッグは `%e3…` の形で保存されていることがあるので、その手前のパスで探す）。
     - 空白・`"`・`,`・`+` を含むもの、`-` で始まるもの: WordPress の検索が語に分けたり、除外したりする。
     - `%xx`・`\`・`<` を含むもの: REST が検索の文字列を作り替える（`sanitize_text_field` が `%xx` を取り除き、`<` があるとタグも取り除く。WP_Query がバックスラッシュを取る）。別の文字列で探して、黙って 0 件になる。
     - `&`・`<`・`>`・`--` を含むもの: ブロックの属性（コメントの JSON）はこれらを `\u0026`・`\u003c`・`\u003e`・`\u002d\u002d` として保存するので、そこにある写し（ナビゲーションのリンクの URL など）を数えられない。
   - タイトルの中の文字列（`title` の回数）は replace では直さない。管理画面で直す。
2. **計画を書く**: `PLAN = { "product/123": [ [ "古い文字列", "新しい文字列" ] ] }`。古い文字列は、その投稿の本文と抜粋を合わせて**ちょうど 1 回だけ**出てくるものにする（`https://…/kb/install/` のように行き先ごとに書く）。本文と抜粋の両方にある文字列は、3 つ目に `"content"` か `"excerpt"` を書くと、そのフィールドの中だけで数える。回数は置き換える前の本文で数え、組どうしの範囲が重なると断る。
   同じ URL を属性と HTML の両方に持つブロック（ファイルのブロックの `"href":"…"` と `href="…"` など）は 2 回と数えるので、前後の文字を含めて 2 つの組に分ける。
3. **dry-run（`APPLY = false`、既定）**: 何も送らない。組ごとに、置き換える前（`was`）と後（`now`）の前後 40 字、**リンクの文字（`linkText`）**、行き先（`hrefBefore` → `hrefAfter`）が返る。
   - リンクの文字と新しい行き先が合っているかを人が見る。行き先だけを変えると、文字が合わなくなることがある（2026-12-04 の作業では、「API の設定方法」というリンクの行き先がライセンスキーの有効化の記事になった）。
   - 新しい URL が開くことを、送る前に `curl -sI -A '<ブラウザーの User-Agent>' <URL>` で確かめる。
   - `skipped` の投稿は送られない（理由は `reasons`）。回数が 0 回・2 回以上の組を 1 つでも含む投稿は、まるごと飛ばす。
   - `leftAfter` は、置き換えた後に古い文字列が残る数。0 でなければ、新しい文字列が古い文字列を含んでいるか、組どうしで行き先を入れ替えている。
4. **送る**: dry-run の結果を利用者に見せ、了承を得てから、同じ `PLAN` のまま `APPLY = true` にして実行する。
   - 同じページで同じ計画の dry-run をして、その結果を読んでいないと断る（`done: false` だったときは、`results` 節で読んでから）。
   - 送るのは、dry-run が見せた投稿だけ。送る直前に読み直し、本文か抜粋が dry-run のときと一字でも違えば飛ばす（dry-run をやり直す）。
   - 1 回の dry-run で送れるのは 1 回だけ。もう一度送るときは dry-run からやり直す（新しい文字列が古い文字列を含む計画や、入れ替えの計画を、見ないまま二重にかけないため）。
   - 送るのは変わったフィールド（`content`・`excerpt`）だけで、状態は送らない。
5. **確かめる**: `lines` の `key|http|状態|same|left` を見る。HTTP が 200、状態が変わっていない（変わると `publish>draft` の形）、`same` が true（返った本文が送ったものと一字も違わない）、`left`（古い文字列の残り）が 0。`failed`・`statusChanged`・`changedByTheSite`・`stillFound` が空であることも確かめる。
6. **元の本文を控える**: `results` 節を `SHOW = 'originals'` で実行し、返った JSON をそのまま scratchpad のファイル（`originals.json`）に保存して、写し違いが無いことを確かめる。apply がまだ送っている間は `done: false` が返る（途中までの控えは返さない）ので、終わるまで実行し直す。全部が 1 回の答えに収まらないときは、`KEY` で 1 件ずつ取る。
   ```bash
   python3 -I -c 'import json,hashlib,sys; [print(o["apply"], o["key"], o["field"], len(o["text"].encode())==o["bytes"] and hashlib.sha256(o["text"].encode()).hexdigest()==o["sha256"]) for o in json.load(open(sys.argv[1]))]' originals.json
   ```
   各項目の `apply` は、このページで何回目の apply の控えか。同じ投稿を 2 回送ると 2 つ並び、番号の小さいものほど古い（最初の apply の控えが、手を入れる前の本文）。
   リビジョンを持たない投稿タイプ（商品など）では、これが元に戻す手がかりになる。戻すときは、まず組を逆にした計画（`[ 新しい, 古い ]`）で dry-run → apply する（新しい文字列が 1 回だけなら、これで戻る）。ページを読み込み直すと、結果と元の本文は消える。控えを取るまで読み込み直さない。
7. **もう一度探す**: find を同じ `NEEDLE` で実行し、`hits` が 0 件（残すと決めたものを除く）で `errors` が空であることを確かめる。公開ページは、キャッシュを避けるクエリ文字列（`?nocache=<時刻>`）を付けて確かめる（付けないと、エッジキャッシュに残った古いページを見る）。

## 落とし穴

- **`javascript_tool` は 45 秒で打ち切られる**。37 件を 1 回の `await` で送ると途中で戻ってくるが、ページの中の処理は続いている。打ち切られても**やり直さず**、REST で件数を数えるか `read-results.js` で結果を待つ（2026-12-02、jp4wc-pro の初回）。`send-payload.js` はこのため、送信を待たずに戻る。
- `javascript_tool` の出力は、`a=b&c=d` の形や `3.5.1` のような文字列を「Cookie」「JWT」と見て伏せることがある。結果は `=` を使わない形で返し、版数は `split('.')` して確かめる。`replace-in-posts.js` の `was`・`now`・元の本文は HTML なので `=` を含む（伏せられるかはまだ確かめていない）。前後の文字が伏せられたら、`linkText`・`hrefBefore`・`hrefAfter` で確かめるか、利用者に編集画面で見てもらう。元の本文は sha256 で照合できる。
- `javascript_tool` で `await` を書けるのは、トップレベルと async の関数の中だけ。結果を待つ処理を async でない関数の中に `await` 付きで書くと SyntaxError になり、何も送られない（2026-12-04、商品の説明のリンクを直したとき。やり直しで済んだ）。`replace-in-posts.js` の節は `await ( async () => { … } )();` の形のまま実行する。
- 送った本文と返った本文は、生の文字列のまま比べる（改行・空白・エンティティをそろえない）。2026-12-04 に直した商品の説明 2 件は、1 件がブロックのコメントの無いクラシックの HTML で改行が `\n`、もう 1 件がブロックのマークアップで改行が `\r\n` だった。そろえて比べると、サイトが改行を変えても `same` が true になる。
- プレビュー（`/?post_type=…&p=<ID>&preview=true`）はパスが `/` なので、Jetpack Boost の LCP の最適化がトップページの分を当てることがあるとみられる。wc4jp-pro.work では、記事の最初の画像が `resize=864,651`（トップページの LCP 画像は `870,654`）で切り抜かれ、白い四角に見えた（公開済みの PRO の記事の画像には当たっていなかった）。画像の色と幅は、`img` の `src` を元のファイルに差し替えて確かめる（2026-12-05、JP4WC 無料版のナレッジ）。
- サイトは、ナレッジと FAQ の本文でもショートコードを実行する（コードブロックの中も、リンクの `href` や画像の `src` のような引用符付きの属性の中も）。`kbtool.py` は本文とこれらの属性の `[` を `&#91;` にして送る（エディターのコードブロックが保存するのと同じ形。ブラウザーは属性の `&#91;` を `[` として読む）。これが無かったころは、`` `[jp4wc_law]` `` と書いた説明の場所に、ショートコードの出力（入力されていない項目のお知らせ）が出た（2026-12-06、固定ページで気づき、原稿も直した）。変換を変えても原稿のハッシュは変わらないので、送り直すときは `payload --all` で作り、送る項目だけを残す。
- 下書きに `date` を付けておくと、公開してもその日時のままになる（FAQ の並びが崩れない）。
- `saai_faq`・`saai_kb` は Jetpack の共有ボタンには対応するが、SNS への自動投稿とメール購読の配信の対象ではない（公開しても告知は飛ばない）。別の投稿タイプへ広げるときは確かめる。
- サイトが本文を書き換えたとき（`same` が false）は、`apply` が止まる。権限の低いユーザーで送ると kses がタグを落とす。管理者で送る。
- `javascript_tool` で要素を足すスニペットは、ページの読み込みが終わってから実行する。`navigate` の直後だと `document.body` が null で失敗する（もう一度実行すればよい）。
- 原稿のファイルを消したら、サイトの投稿をゴミ箱に入れてから `manifest.json` の行を消す（`payload` が「ファイルが無い」と知らせる）。スラッグを変えると URL が変わる。
