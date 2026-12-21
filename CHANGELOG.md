# Changelog

このリポジトリのスキルに対する変更履歴。形式は [Keep a Changelog](https://keepachangelog.com/ja/1.0.0/)。

## [Unreleased]

### Added
- `video-youtube`: 新規（issue #19）。ナレーション付きの説明動画を YouTube に上げるための素材（字幕・チャプター・概要欄など）を作り、貼る前に点検する。`scripts/youtube.cjs` のサブコマンドは 3 つ（Node と ffprobe だけで動き、通信しない）。
  `srt` は、場面ごとの完成クリップ（`NN.mp4`）の長さと `narration-recorder` の `NN.beats.json` から字幕を作る。クリップの側で順に数えるので、ナレーションの無い場面があっても後ろの時刻がずれない。
  1 キューは 2 行まで、1 行は半角 42 桁（英語 42 文字・日本語 21 文字。`--line` で変えられる）。入らない文はピリオド・コンマ・接続詞（日本語は「。」「、」・助詞の後）で分け、時間を文字の幅で按分する。
  日本語は文字の種類で分け、片仮名の語・英数字の並びの中では切らず、行頭・行末の禁則を守る。略語（`e.g.`・`Inc.`）のピリオドでは文を分けず、2 語の製品名・数と単位・括弧の中はなるべく切らない（`Intl.Segmenter` は「プ|リ|ペイ|ド」のように語の中で切るので使わない）。
  `gap` の無い beats は 0 として扱い、数でない秒数・空の文・場面より長いナレーション（古いクリップ）は、場所を出して止まる。声の後に 2 秒を超える間がある場面は NOTE で出す（別の録音や別の言語の beats に気づける）。書き出す前に全キューの時刻・行数・幅を調べ、1 つでも外れれば何も書かない。
  `chapters` は、クリップの実測の長さから `0:00 見出し` の一覧を出し、YouTube の条件（0:00 始まり・3 つ以上・各 10 秒以上）を調べる。台本にあるのにクリップの無い場面と、番号の飛びも知らせる。`--video` で、結合で最後に足された秒数を測る。
  `check` は、原稿の `text` ブロックだけを読み、タイトル・概要欄・タグ・ハッシュタグの上限、`<` `>`、残ったプレースホルダー、Markdown のリンク、チャプターの条件を調べる。`--scenes`（と `--video`）で、動画を作り直した後の古いチャプターの時刻を見つける。
  SKILL.md に公開前のチェックリスト、言語別の違い、YouTube の上限（2026-12-15 に公式ページで確認。出典の URL 付き）を書き、`references/` に原稿のひな形（英語・日本語）を置いた。
  saai-points-wallet の総まとめ動画（英語・日本語）の素材を手で作ったときの手順と `tools/srt.cjs` から作った。同じ動画に当てて、英語の字幕は、公開用のものと文の時刻が同じで、違いは 3 文の分け方と 7 キューの行の折り方だけ（どれも文の切れ目・コンマの後・接続詞の前に移った）、チャプターは 2 言語とも手で書いた一覧と同じになることを確かめた。
  `scripts/test-youtube.sh` はシナリオテスト 353 件（偽の `ffprobe`。bash 3.2 でも通る）
- `wp-org-release`（1.2.0）: `scripts/plugin-check-zip.sh` を追加（issue #1）。配布 zip に wordpress.org の Plugin Check を掛け、見つかったものを種類・コードごとに数える（ERROR があれば exit 1）。
  cart-bridge-jp の `bin/plugin-check-zip.sh`（artisanworkshop/cart-bridge-jp#141）を一般化したもの。`--zip` は必須で、`--build <コマンド>` で先に作れる（zip を書き直さなかったビルドは断り、古い zip を検査しない）。
  スラッグは zip の唯一の最上位ディレクトリ（`--slug` は一致を確かめる）。`<slug>/<slug>.php` の決め打ちをやめ、`Plugin Name:` ヘッダーを持つ最上位の PHP を探す。
  展開先は wp-env の install path（10.x は `install-path`、11.x は `status --json`）の `WordPress/`（`--env tests-cli` は `tests-WordPress/`）直下の実行ごとのディレクトリで、コンテナからは `/var/www/html` の下に見える（プロジェクトのマッピングに頼らない）。見えない構成（`core` のローカル指定など）は別のメッセージで止める。
  `--ignore-codes` は既定で無し、指定したら必ず表示する。`--` の後は検査を選ぶ引数（`--checks=`・`--categories=`・`--include-experimental`・`--mode=`）だけを通す許可リストにした（Plugin Check 2.2.0 で増えた `--use-pcpignore` のように、結果を隠す引数が増えても素通りしない。`--ai` も断る）。
  `Success:` の行は本文が翻訳されうるので前方一致で読み、`--ignore-codes` で全部消えたときの `[]` も 0 件として読む（JSON は 1 つだけ。2 つ以上あると件数を読み違えて ERROR を見落とした。review-loop R1）。シンボリックリンクは展開の前に zip の一覧で断る（macOS の unzip は絶対パスへのリンクで展開自体に失敗する）。
  同じ名前・大文字小文字だけが違う名前の項目も断り、展開した数を一覧と比べる。unzip は標準入力を `/dev/null` にして呼ぶ（上書きの確認が `$(...)` の中で見えないまま端末の入力を待った。R1）。
  `wp plugin get`（版の取得）と `wp plugin check` の stderr は同じファイルに受け、どちらかが警告を出したら止める（版の取得の警告が見られていなかった。Copilot G1）。
  Plugin Check は 1.6.0 以上（strict-json。古い版では、実行の失敗より先にその旨で止まる）、`--categories` は 2.2.0 以上（それより前は未知のカテゴリーでチェックが 0 件になる）。
  `npx wp-env run` と `--build` のコマンドは裏で起動して `wait` で待ち、INT・TERM・HUP ではすぐにホスト側の子孫まで（`ps` でたどって）止めて片付ける（コンテナの中で走り始めたコマンドは止まらず自分で終わり、結果は作業ディレクトリと一緒に捨てられる。実物で確認）（別のプロセスグループに置くと、`/dev/tty` を読む・`stty`・ページャーを使うビルドが見えないまま止まった。R2）（前面で待つと、コンテナの中の検査が終わるまで trap が走らなかった。R1）。出力を `| head` に流して読む側が先に終わったとき（SIGPIPE）も片付ける（実物で作業ディレクトリが残った）。
  SKILL.md の提出前チェックリスト・Step 2b・`references/review-checklist.md` の Plugin Check の項目をこのスクリプトの案内にし、手順・落とし穴・止まったときの読み方を「3b) Run Plugin Check on the ZIP」に書いた。
  `scripts/test-plugin-check-zip.sh` は偽の `npx`（wp-env）と `wp` で動くシナリオテスト 123 件（bash 3.2 でも通る）。wcpdf-jp-v2 の wp-env（11.17・Plugin Check 2.2.0）で実際に動かした
- `review-loop`: `scripts/mutate-commit-check.sh` を追加（issue #4）。`mutate-check.sh` のコミット版で、作業ツリーではなくコミットを読む検査（`git archive` で作る配布 ZIP など）に使う。
  変異を一時 index の上で組み立て（`read-tree` → `update-index --add` → `write-tree` → `commit-tree -p <base>`）、ブランチを動かさないコミットオブジェクトの sha を `--test-cmd` の `{sha}` に入れて走らせる。
  作業ツリー・index・HEAD・ref・タグには触れず、前後で HEAD・ref・index・`git status` を比べる（違えば検査のコマンドが変えたものとして WORK TREE CHANGED、exit 2）。
  変異は `--put`・`--replace`・`--delete-matching`・`--remove`（ディレクトリも）・`--symlink`・`--chmod` を書いた順に組み合わせる（パスはコミットの中のパス。`--replace`・`--delete-matching` は作業ツリーでなくコミットの中のファイルを読み、行末は `mutate-check.sh` と同じく保つ）。
  内容は `hash-object --no-filters` で書いたまま入れる（`core.autocrlf` で CRLF の変異が LF に戻らない）。変異ごとと最後のツリーで no-op を断る（`update-index` は無いパスの `--force-remove`・同じモードの `--chmod` を exit 0 で終える）。
  `{sha}` の無い `--test-cmd` は断る。判定は `--expect-exit`（無ければ 1〜125 を捕捉。126・127・128 以上は何も判定しない）と `--expect` で、終了コードは `mutate-check.sh` と同じ。`--dry-run` は sha と `git diff --stat --summary` だけを出す。
  `--chmod` は `update-index --chmod` を使わず、項目のモードだけを書き換える（`read-tree` で作った一時 index の項目は stat の情報が無く、`--chmod` が作業ツリーのファイルを読み直して、未コミットの中身がコミットに混ざった。review-loop R1）。
  値を取るオプションの空の値（`--expect-exit ''` など）は断る。`--expect` の照合は出力に NUL があっても行として読む（`grep -a`）。
  一時 index（`GIT_INDEX_FILE`）は検査のコマンドに渡さない。作者が設定されていなければ固定の名前で書き、`commit.gpgSign` があっても署名しない。
  wcpdf-jp-v1・v2 で手で組んでいた手順（v2 PR #5 の 15 件）から作った。手で組んだとき、`--add` を忘れて HEAD と同じツリーのコミットができ、検査が PASS して「捕まらない」と読んだ件（2 件）と、
  変異を `git checkout` で戻すスクリプトが未コミットの修正を巻き戻した件を、スクリプトで起きないようにした。`scripts/test-mutate-commit-check.sh` はシナリオテスト 122 件（bash 3.2・Python 3.9 でも通る）
- `saai-knowledge-sync`: 新規。リポジトリの Markdown の原稿（`kb/`・`faq/` と `manifest.json`）を、SAAI Knowledge のサイトへ登録・更新する。
  `scripts/kbtool.py` は原稿を検査し（front matter、スラッグの重複、使えない書き方、ナレッジの見出しの有無、NBSP）、ブロックエディターのマークアップ（段落・見出し・リスト・表・コード・画像）に変換し、
  `manifest.json` と比べて新規と変わった項目だけの送信データを作り（新規は下書き。`--all` で全件、`--publish` で下書きの公開だけ）、サイトが返した ID・状態を書き戻す。
  ハッシュとスラッグは送信データに入れておき、`apply` はそこから取る（送った後に直した原稿の今のハッシュを書くと、直した分が次の送信から漏れる）。
  `--publish` は、下書きを送った後に直した原稿があれば止まる（公開は状態しか送らないので、古い下書きが公開される）。
  `faq_date_base` が未来なら止まる（FAQ が予約投稿になる。`manifest.json` の `timezone` があればサイトのタイムゾーンで比べる）。入れ子のリストは `check` が止める。
  FAQ は公開日時の新しい順に並ぶので、`order` を日時にする。`scripts/send-payload.js`・`read-results.js` は、ログイン済みの管理画面のページから REST API へ送るためのもの
  （`javascript_tool` の 45 秒の打ち切りを避けるため、送信を待たずに戻り、結果は後から読む。エンドポイントはページの `wpApiSettings.root` から作る。
  1 つのページから送るのは 1 回だけで、送り終えた後でも二度目は断る。新規の項目がもう一度作られるため）。`scripts/test-kbtool.sh` はシナリオテスト 90 件。
  画像は 1 行に 1 つ `![説明](https://…)` と書く（先にサイトのメディアへ上げる。説明の無い画像・https でない URL・段落の中の画像は `check` が止める）。
  画像ブロックにはデュオトーンの解除（`"duotone":"unset"`）を付ける。テーマが画像ブロックにデュオトーンをかけているサイトでは、付けないと設定画面のスクリーンショットの色が変わる（wc4jp-pro.work ではオレンジ色になった）。
  SKILL.md に、スクリーンショットを撮って上げる手順と、撮影のときに機能のスイッチ以外を切り替えない注意を足した（切り替えた画像を 1 枚公開し、撮り直した）。
  jp4wc-pro のナレッジ 9 本・FAQ 28 本を wc4jp-pro.work に登録したときの手順から作った（2026-12-02）。
  落とし穴に、下書きのプレビューでは Jetpack Boost がトップページの LCP の切り抜きを最初の画像に当てているとみられる件を足した（JP4WC 無料版のナレッジで、画像が白い四角に見えた。2026-12-05）。
  本文の `[` を `&#91;` にして送るようにした（リンクの URL と画像の URL も）。サイトはコードブロックの中でも、引用符付きの属性の中でもショートコードを実行するので、`[jp4wc_law]` の説明の場所にショートコードの出力が出た（2026-12-06）。`test-kbtool.sh` に 8 件足した。
  `scripts/replace-in-posts.js` を足した（issue #24）。URL を変えたときに、原稿の無い投稿（商品の説明・短い説明、固定ページなど）に残った古いリンクを、管理画面のページから置き換える（本文はページの中で読んで置き換え、Claude が写さない）。
  find は REST に出ている投稿タイプを下書き・非公開も含めて探し（ページ送りあり）、本文・抜粋・タイトルごとの回数と前後の文字を返す。探さなかったタイプ（メニュー・テンプレートなど）と、失敗したタイプは別に返す（0 件と見なさない）。
  REST の検索が作り替える文字列（`%xx`・`\`・`<`）と、ブロックの属性で `\u0026` などになる `&`・`<`・`>`・`--` を含む文字列は断る（黙って 0 件になるため）。本文は raw だけを要求する（`content` をまるごと要求すると 1 件ごとに `the_content` が走る）。
  replace は既定が dry-run で、組ごとに前後の文字・リンクの文字・行き先を返す。古い文字列が本文と抜粋を合わせて 1 回だけでない組を 1 つでも含む投稿は、送らずに飛ばして理由を返す。
  置き換えは位置で組み立てる（`String.replace` だと新しい文字列の `$&` が展開される）。apply は、同じページで同じ計画の dry-run を済ませ、その結果を読んだ後でないと断る。
  送るのは dry-run が見せた投稿だけで、送る直前に読み直して、dry-run のときと一字でも違う投稿は飛ばす。1 回の dry-run で送れるのは 1 回だけ（新しい文字列が古い文字列を含む計画を、見ないまま二重にかけないため）。
  `unfiltered_html` を持たないユーザーでは、保存のときに本文全体が kses を通るので、dry-run の時点で飛ばす。
  送った後は投稿ごとに HTTP・状態・`same`（改行をそろえずに比べる）・古い文字列の残りの件数を返し、置き換える前の本文を、何回目の apply かの番号・バイト数・sha256 付きで返す。
  `scripts/test-replace-in-posts.sh` は Playwright の Chromium で動かすシナリオテスト 96 件（管理画面と REST は `page.route` の偽物。`\r\n` の本文と、ブロックのコメントの無い本文を含む）。
  2026-12-04 に wc4jp-pro.work の `/kb/` を `/docs/` に変えたとき、商品の説明 2 件をその場で書いたコードで直した手順から作った。実際のサイトではまだ動かしていない。
- `wc-am-register-version`: 新規。WooCommerce API Manager の商品に新しい版を登録する。zip は商品の画面のファイル選択から上げ（`woocommerce_uploads/` に入る。メディアライブラリに置くと URL から誰でも取れる）、
  ダウンロードファイルを先に差し替えて読み直し、最後に「ライセンス管理」タブのバージョンと最終更新日を変える（逆の順だと、新しい版を案内して古い zip を配る）。
  `scripts/read-product.js`（今の登録を読む）・`set-variation-files.js`（可変商品）・`set-simple-file.js`（単純商品）・`set-version.js`（入力だけ。保存は画面のボタン）・`verify.js`（保存後の読み直しと、zip の URL が外から取れないことの確認。ログイン無しの GET で先頭の 1 バイトを取りにいく）。
  読み取りの 2 本は API Manager 3.9.1 の実際の商品画面で動かした。入力の 2 本（バリエーションと版数）は、同じ日に手で実行した操作を写したもので、ファイルのままでは実行していない。
  REST はページの `wpApiSettings.root` から URL を作り、バリエーションは全ページを読む（100 件ずつ）。入力は、パネルに全部のバリエーションが出ていないとき（15 件ずつ出る）と、
  `NEW_URL` がこのサイトの `woocommerce_uploads/` の下でないときに、何も変えずに断る。ダウンロード ID の無い行は書き換えない（新しいダウンロードとして保存され、お客様の権限が古いファイルに残るため）。`verify.js` は保存済みのファイルを REST で全件確かめる（単純商品も）。
  これらと `set-simple-file.js` は、WooCommerce 11.3 のテンプレートから作った画面と偽の REST で確かめた（実際の商品ではまだ動かしていない）。
- `narration-recorder`: 新規。解説動画のナレーションを、台本の 1 文ずつブラウザーで録音する。`scripts/server.cjs` と `index.html` は録音用ページ
  （127.0.0.1 だけで待ち受け、このページ以外〔ほかのサイト・別のホスト名・同じ PC の別のポートで動くページ〕からの要求は拒否する。スペースキーで録音の開始と停止、聞き直し、マイクの選択、
  録った速さから見た全体の長さの見込みと目安・上限との比較。台本が変わった文は、古いテイクの長さではなく新しい文の見込みで数える。録音しているあいだに台本のその文が書き換わったテイクは保存しない。
  保存の後にページを読み直し終えるまでは、次の録音を始めない。録音しているあいだは、前のテイクを再生しない）。`scripts/takes.cjs` は、テイクからキーを押した音と前後の無音を切り落として保存し
  （前のテイクは `old/`。同じ秒に重なっても上書きしない。録ったままは `raw/`。読めないファイルが届いたときや、切り出しで ffmpeg が失敗したとき、書き込めないときは、何も変えずに今のテイクを残す。新しいファイルはすべて書いてから置き換える）、`check` で欠け・途切れ・音割れ・文の中の長い間・
  声の大きさや速さの外れ値・録ったあとで台本が変わった文に印を付け（台本が変わった文は中央値に入れない）、`join` で場面ごとにつないで音声 1 ファイルと `beats.json`（1 文ごとの秒数。つないだファイルの中の位置からミリ秒の単位で出し、丸めの誤差を積み上げない）を作る。
  台本は Markdown（`## 2. 見出し` の下の `> ` の行が 1 文）か JSON（グループは書いたとおりの名前で選ぶ。大文字と小文字だけが違う `id` は断る）。読む文が無い台本ではページを起動しない。日本語は字数、英語は語数で長さを見積もり、
  両方が混ざる台本では速さの見込みと `check` の速さの比較を字・語ごとに分ける。
  キーを押して 0.5 秒以内に読み始めたテイクでは、キーの音が消えきる前に声が始まり、無音で区切れない。音が小さくなっていく形
  （最初の 0.1 秒が大きく、10 dB 以上下がってから上がり直す）から見分けて、その谷で切る。`retrim` は録ったままのテイクから切り出し直す。
  `scripts/test-recorder.sh` はシナリオテスト 97 件（合成した音声。ネットワーク不要）。
  動画講座の制作で 20 本ほど使ってきた録音用ページを、特定の講座に依らない形にしたもの（2026-12-02）。同じ日に 55 文の録音で使い、
  16 文でキーの音が切れていなかったことから、上の見分け方と `retrim` を足した（切り出し直しで 55 文すべてのキーの音が切れた。聞いての確認は録音した本人が行う）。
- `wc-studio-prod-copy`: 新規。本番の WooCommerce サイトを WordPress Studio のローカルサイトに取り込み（`site_pull` の `sqls,uploads,plugins`。
  リポジトリへのシンボリックリンクのテーマを書き換えないよう themes を、ホスティング会社固有のキャッシュ用ファイルを持ち込まないよう contents を外す）、顧客データを匿名化する。
  `assets/local-prod-copy-safety.php` は取り込む前に置く mu-plugin で、ローカル（環境が local/development かつ localhost・*.local・*.test）でだけ動き、
  `DISABLE_WP_CRON` と `pre_get_ready_cron_jobs`（`wp-cron.php` を直接叩かれた場合も）で WP-Cron を、Action Scheduler の非同期実行を止め、
  `option_active_plugins` で SMTP 系のプラグインを読み込まず（Studio がメールを手元に保存する）、外部への HTTP を止める（`LOCAL_PROD_COPY_*` の定数で調整）。
  `scripts/anonymize.php` は顧客（管理者は残す）・HPOS の注文と住所と住所の検索用インデックス・旧来の注文（posts テーブル）・注文の明細のメタ（設定したキー）・注文メモ（削除）・
  顧客の未承認・スパム・ゴミ箱のコメント（削除）・承認済みのレビューの投稿者（本文は本番で公開済みなので残す）・設定したコメントのメタ・
  顧客の集計表・ダウンロード権限・セッションやメールログやジョブ・Jetpack のお問い合わせの送信・領収書 PDF を、直接クエリで書き換える（API で保存すると連携のフックが動くため）。
  ローカルでなければ拒否し、管理者の権限を持つアカウントが 1 つも無ければ拒否し（全員がログインできなくなるため。この拒否は実行しては確かめていない）、
  書き込みが 1 つでも失敗したら全部を巻き戻して失敗し（`Done` と出さない）、
  `dry-run` はトランザクションで巻き戻し、SQLite なら最後に `secure_delete` と VACUUM。サイト固有のメタキーは設定 JSON で足す（`assets/anonymize-config.example.json`）。
  `scripts/scan-pii.sh` が関門で、DB ファイル（-wal も）・SQL の控え・ログを走査し、許可していないメールアドレス・領収書 PDF・読めない圧縮ファイル（直接指定しても）があれば exit 1（表示はドメインだけ）、
  読めないファイル（権限・`strings` の失敗）や一覧できないディレクトリがあれば exit 2（「何も無い」と見なさない）。アドレスの前の部分はアドレスに使える文字（`=` など）をすべて含めて読む。
  見つけられるのはメールアドレスだけで、規則に無いキーの氏名・電話・住所は通るので、手順では洗い出しの「要確認」のキーをすべて判断することを必須にした。
  許可はドメイン単位とアドレス単位（管理者の個人アドレスがフリーメールでも、ドメインごとは許可しない）。`strings` が隣の列のバイトを後ろにくっつけた英字（`example.comz`）は通し、
  ドットが続くもの（`testcompany.jp`）は別のドメインとして失敗にする。許可したアドレスの前に文字がくっついたものは、隣の列の値か、そのアドレスで終わる別のアドレス
  （`shop@` に対する `myshop@`）か区別できないので失敗にして別の行に出し、`find-string.php` で管理者・店舗の行だと確かめたら `--allow-glued-address` で通す
  （PR #5 の Copilot の指摘。当初は前後どちらにくっついたものも通していた）。
  `scripts/pii-inventory.php` は個人情報らしいのに規則に無いメタキー、注文の明細のメタのうち `_` で始まらないキーすべて（アドオンは顧客の入力を表示名のキーで保存するため）、
  顧客のコメントのメタのキー、走査の許可リスト（管理者・店舗のアドレス）を、`scripts/find-string.php` は文字列の在りかを出す。
  取り込んだ後に決済をテストモードにする手順も入れた（安全策は SDK が独自に行う通信を止められないため。PAY.JP は `payjp_settings` の `test_mode` を真にし、
  使われるキーが `sk_test_` になることを確かめる。ほかの決済プラグインは未確認）。
  WP-CLI の `eval-file` は `--` 付きの引数を自分のオプションと見なすので、スクリプトの引数は `config=`・`dry-run` の形にした。
  背景: okatora-shop で本番からテーマ以外を Studio に取り込んだとき、安全策を入れる前に WP-Cron が起動しており（`doing_cron` が取り込みの 1 分後）、
  最初の匿名化で `_wc_email_verified_wp` が漏れて走査だけが見つけた（いずれもユーザー指示で仕組み化）。
  検証: Studio（SQLite）上の本番の複製（WooCommerce 11・HPOS）で、合成のマーカー行（顧客・HPOS の注文と住所・cart-bridge-jp の配送 JSON・旧来の注文・注文メモ・レビュー・
  規則に無いメタキー）を直接入れ、`dry-run` が巻き戻すこと、規則にあるものが消えること、規則に無いキーを走査が見つけて `find-string.php` が場所を示すこと、
  設定に足して再実行すると走査が通ることを確かめた（マーカーは後で削除）。安全策の mu-plugin も同じローカルに一時的に置き、外部への HTTP が止まり
  自分のサイトへは届くこと、予約済みのイベントがあっても実行対象が 0 件になること、`LOCAL_PROD_COPY_UNLOAD_PLUGINS` のプラグインが読み込まれないこと、
  見た目が変わらないこと（`wp-visual-diff`）を確かめた。「安全策を置いてから取り込む」流れの通しと、MySQL（wp-env など）は未検証。
  PR #5 の 2 回目のレビュー対応で足したもの（書き込みの失敗で巻き戻す・注文の明細のメタ・未承認のコメントの削除・コメントのメタ・洗い出しの追加分）は、
  偽の `$wpdb` を使うテストでだけ確かめ、Studio の実際の DB では実行し直していない（以前は黙って失敗していた書き込みがあれば、これからはそこで止まる）。
  シナリオテスト 155 件（`scripts/test-lib.sh` 45・`test-anonymize.sh` 15・`test-inventory.sh` 12・`test-scan-pii.sh` 63・`test-safety-plugin.sh` 20。WordPress もネットワークも不要）。
  `test-anonymize.sh` は偽の `$wpdb` で書き込みを 1 つずつ失敗させ、95 か所のどれでも巻き戻して失敗すること（1 か所の確認を外すと、そこが名指しで落ちること）を確かめる。
  ローカルの判定（環境・ホスト）・`_wc_email_verified_wp` の規則・JSON の `if_nonempty`・似たドメイン・-wal・領収書 PDF・走査対象が無いときの扱い・
  許可アドレスの後ろに続く別ラベル・mu-plugin のローカル判定と WP-Cron と SMTP プラグインとワイルドカードの 13 か所は、壊すと名指しのテストが落ちることを確かめた。
  Copilot の指摘で足した 16 件（直接指定した圧縮ファイル・領収書、前にくっついた文字、ドメインの後ろに続く別ラベル）は、直す前の版で 14 件が落ち、
  残る 2 件のうち許可ドメインとの判定の順番は、入れ替えると落ちることを確かめた。
  2 回目のレビュー（Copilot・Codex）で足したテストは、直す前の版で `scan-pii.sh` 10 件中 8 件・`lib.php` 5 件中 5 件・`anonymize.php` 10 件中 5 件が落ちる
  （残りは、引用符で囲んだ許可アドレスを止めないこと、正常な実行と `dry-run` の確認）。
  3 回目のレビューで、`anonymize.php` が領収書・ログを消せないときに失敗する（DB は匿名化済みと伝え、残ったファイルを出す）、`pii-inventory.php` が許可リストを
  書けないときに失敗する（古い許可リストを使わせない）、`scan-pii.sh` が一覧できないサブディレクトリで exit 2 にする、を足した。`test-inventory.sh` は
  偽の WordPress で `pii-inventory.php` を実際に実行する（明細のメタ・コメントの洗い出しもここで初めて動かした）。足したテスト 21 件のうち 9 件が直す前の版で落ちる。
  HPOS の `wc_orders` の列名を `customer_ip_address`・`customer_user_agent` にという指摘は、表の定義が `ip_address`・`user_agent` なので変えていない。
  TLD の後ろの数字を読むという指摘も、匿名化済みの HPOS の行（`billing_email` の直後が日時の列）が失敗するようになるので変えず、それを守るテストを足した
- `wp-visual-diff`: 新規。WordPress サイトの見た目をコードの変更前後で比べる。`scripts/measure.js` が Playwright で各ページ × 各画面幅を開いて最後までスクロールし、
  HTTP の状態・WordPress の 404 テンプレートかどうか・全 `<img>` の位置とサイズ・読み込めなかった画像・ページの高さ・DOM の指紋（img の属性と CSS）・全体のスクリーンショットを記録する
  （Playwright は引数・`PLAYWRIGHT_PATH`・通常の require・`~/Dev/*/node_modules` の順に探す。見つからない・Chromium が起動しないときは exit 2。
  ページキャッシュを避けるクエリを付ける。`networkidle` は WordPress で終わらないことがあるので `load` の後に待つ）。
  `scripts/swap-run.sh` は git の版と違うファイルを、コマンドの実行中だけその版に戻し、終わったら（失敗・Ctrl-C・TERM でも）バイト単位で元に戻して照合する。
  未コミットの変更は既定で拒否し、`--allow-dirty` なら控えて戻す。合わなければ控えを残して exit 3、シグナルでは実行中のコマンドも止める。
  シンボリックリンクは拒否し（`cp -p` と `git show` では通常のファイルになって戻る）、差し替えに失敗したら（ディスクがいっぱいなど）元に戻してコマンドを実行せずに exit 2。
  ファイル名は NUL 区切りで読み（`日本語.php` を git がエスケープして返し、差し替わらないまま変更後を測っていた）、タブ・改行を含む名前は拒否する。
  `.gitignore` 済みのファイル（ビルド結果・`node_modules`）は差し替えず、警告に出す（変更前の計測でも作業ツリーのビルドが読まれる）。
  `scripts/compare.py` は exit 0 差なし / 1 差あり（ページ・画像・行の範囲と重なる画像）/ 2 比べられない（ページの食い違い・別のサイト〔`base`〕や別の DPR の計測・同じページ名で前後の URL（`vdiff` を除く）が違う・
  リダイレクトで前後の行き先（`finalUrl`。クエリも含む。古い計測は `finalPath`）が違う・
  HTTP 400 以上・404 テンプレート・読み込めない画像・`--no-pixels` なしでスクリーンショットが無い）/
  3 DOM が前後で同じ（差し替えが効いていない・ページキャッシュの疑い。`--allow-same-dom` で許す）。
  シンボリックリンク・差し替えの失敗・`finalPath`・スクリーンショットの扱いは PR #5 の Copilot の指摘で、URL の比較は Codex の指摘で足した
  （当初はそれぞれ、リンクを通常のファイルで戻す・半端な状態のまま計測する・別のページ同士を比べる・画素を比べずに「差なし」とする、
  `/?p=12` と `/?p=13` のように行き先のパスが同じ別ページを比べる、だった）。
  背景: okatora-shop の PR #9 で、`git show main:<file> > <file>` と `git checkout --` を手で繰り返して変更前を測り（未コミットの変更を消す手順）、
  下書きの商品（404 ページ）を「商品詳細」として、uploads が空で画像が 404 のページ同士を比べて「見た目は変わっていない」と報告していた（ユーザーの指摘を受けて仕組み化）。
  シナリオテスト 86 件（`scripts/test-swap-run.sh` 48・`test-compare.sh` 38。ネットワーク不要）。未コミットの変更の拒否・戻した後の照合・INT と TERM で実行中のコマンドを止めること・
  読み込めない画像と 404 テンプレートでの停止・同じ DOM の判定の 7 か所は、壊すと名指しのテストが落ちることを確かめた
  （TERM のトラップを外しても EXIT のトラップがファイルを戻すため、最初のテストは見逃していた。子のコマンドが起動するのを待ってからシグナルを送り、止まったかを見る形に直した）。
  Copilot と Codex の指摘で足した 16 件は、直す前の版で 12 件が落ちる（残る 4 件は、失敗・拒否の後にファイルが戻って `git status` が変わらないことと、
  `vdiff` だけの違いでは止めないことの確認。差し替えの失敗は、`show` だけ失敗する偽の `git` で起こす）。
  2 回目のレビュー（Copilot・Codex）で足した 15 件は、直す前の版で 10 件が落ちる（残りは、名前を拒否した後や警告の後もファイルが戻ること、
  `vdiff` とクエリの順番だけが違う URL を止めないことの確認）。`measure.js` の `finalUrl` は構文の確認（`node --check`）だけで、ブラウザーでは測り直していない。
  配置した版を okatora-shop のローカル（本番と同じデータ）で、PR #9 の前のコミットと main の間で通しで使った。差し替えた 2 ファイルが戻り、`git status` も変わらないことを確かめた。
  このとき、画素の差をグレースケールにしてからしきい値を当てていたため、明るさがほとんど変わらない色の差（縮小した写真で最大 49）を「差なし」としていた不具合が見つかった。
  チャンネルごとの最大の差で判定するように直し、直す前の版で落ちるテストを足した。直した版は、スマホ幅のトップで `sizes="auto"` により選ばれる画像が変わった竹輪タイルだけを、
  変更による差として示した。/shop/ と商品詳細の文字（「〜」の周り）の数ピクセルの差は、変更前を 2 回測っても同じ場所に出る、測るたびのぶれだった。
  そこで、画像と重ならない小さな差に注記を付け、手順書に同じ状態を 2 回測って見分ける手順を足した
- `review-loop`: `scripts/mutate-batch.py` を追加。変異の一覧（JSON）を受け取り、1 件ごとに `mutate-check.sh` を呼ぶ（復元・復元の検証・no-op の拒否・判定はそのまま）。
  OLD・NEW は一時ファイル経由の `--replace-file` で渡すので、複数行でもシェルの引用符に悩まない。各件は `replace`（[OLD, NEW]）か `delete_matching`（Python の正規表現）で、
  各件には `name`・`file`・`test_cmd`・`expect`・`only`・`allow_errors`・`failure_line`・`allow_dirty` を書ける。トップに書けるのは `file`・`test_cmd`・`failure_line`・`allow_dirty` だけで、
  全件の既定になる（各件の値が優先。トップの値の型は、全件が上書きしていても確かめる。ほかのキーをトップに書くと JSON の誤りとして断る）。`only` は `expect` が無ければ JSON の誤りとして断る（`mutate-check.sh` が断るため）。
  OLD がファイルに 0 回（古くなった件）・2 回以上（重なる位置も数える。`mutate-check.sh` は最初の 1 か所だけ変える）の件は ERROR にして、残りの件は続ける。
  数えるときは `mutate-check.sh` と同じく改行を `\n` にそろえる（CRLF のファイルでも `\n` で書いた OLD が当たる）。JSON の文字列に UTF-8 にできないもの（`\ud800` など）があれば JSON の誤りとして断る。
  1 件ごとにファイルを件の前の控えとバイト単位で比べ、違えば書き戻して止まる（書き戻せなければそう言って止まる）。このスクリプト自身が 1 件の途中で失敗したときは、比べたうえでその件を ERROR にして続ける。
  Ctrl-C は子の trap に任せて待ち、走っている件が戻してから exit 130 で止まる（`subprocess.run` は KeyboardInterrupt で子を殺し、変異が残る）。
  Ctrl-C・SIGTERM がこちらにだけ届いたときは、走っている件の判定（CAUGHT・NOT CAUGHT）を残してから止まる。1 件ごとに CAUGHT・NOT CAUGHT・ERROR の 1 行、最後に件数と捕まらなかった件の名前を出す。
  ASCII しか出せない出力先でも、日本語の名前や出力はエスケープして出す（例外で止まらない）。
  終了コード: 0 全件 CAUGHT / 1 捕まらない件あり / 2 ERROR の件・書き戻し・JSON の誤り（1 より優先）/ 130 Ctrl-C / 143 SIGTERM。`--dry-run`（全件がまだ当たるか）・`--verbose`。
  シナリオテスト 99 件（`scripts/test-mutate-batch.sh`。使い捨てのリポジトリと偽のランナーで、本物の `mutate-check.sh` を呼ぶ。
  書き戻し・書き戻せない場合・回と回の間の Ctrl-C・SIGTERM・`mutate-check.sh` へ渡す引数は偽の `mutate-check.sh` で、Ctrl-C はプロセスグループへの SIGINT で確かめる）。Python 3.9・3.14 で通る。
  本体の 23 か所（古い OLD・あいまいな OLD・書き戻し・シグナル・ERROR の優先・`--dry-run`・判定の行・未知のキー・既定の引き継ぎ・複数行の OLD・`only` と `expect` など）は、
  このスクリプト自身で壊して、どれも `test-mutate-batch.sh` が落ちることを確かめた（各件に `expect` は付けていないので、どのテストが落ちたかまでは見ていない。
  初めに残った 2 か所〔回と回の間の Ctrl-C、複数行の OLD の 2 行目以降〕はテストを足した）。
  レビュー（R1）で、壊しても落ちない所（`mutate-check.sh` の exit 2・引数の受け渡し・各件の値の優先・トップの未知のキー・SIGTERM・型の検査・読めないファイル・書き戻せない場合）と、
  上の CRLF・UTF-8 にできない文字列・途中の例外・シグナルの後の NOT CAUGHT の不具合が見つかり、直してテストを足した。
  足したテストが見る 25 か所はこのスクリプト自身で壊し、どれも `expect` に名指ししたテストが落ちることを確かめた。
  CRLF・UTF-8 にできない文字列・途中の例外・書き戻せない場合・シグナルの後の NOT CAUGHT のテスト 9 件は、直す前の版で落ちることも確かめた（書き戻せないと、直す前は例外で exit 1 になっていた）。
  Copilot のゲート（G1）で、ASCII の出力先での表示・全件が上書きするトップの既定値の型・重なる OLD の数え方を直し、どれも直す前の版で落ちるテストを足した。
  G2 で、シグナルハンドラーから出力を外した（書き込みの途中に届くと reentrant call で落ち、走っていた件の判定を失うため。止まる旨は本流から出す）。
  `SKILL.md` の「ミューテーション検証」に使い方を足した。`mutate-check.sh` は変えていない。
  受け入れの確認: jp4wc-pro の `trunk` で、PR #120 の G1〜G3 の変異 15 個（手書きのループで確かめたもの）を流し、15 個とも CAUGHT、作業ツリーはきれいなまま。
  背景: jp4wc-pro PR #120 で、変異をまとめて試す使い捨ての Python のループを 6 回書いた。うち 2 回は、古くなった 1 件の `assert` で止まって後ろの件が走らなかった
  （post-merge の手順 6 で提案し、ユーザーの指示で実装）。
- `wp-i18n`: `scripts/po-remove-entry.py` を追加（1.2.0）。`po-add-entry.py` と対になるスクリプトで、コードを消した PR でその文字列を `.pot` と各 `.po` から手で消し、`.mo` を作り直す。
  文字列がまだ使われていれば消さない。PHP の gettext 呼び出しは `git grep` で探す（`vendor/`・`node_modules/`・`test(s)/` を除くのは `make-pot` と同じ）。
  PHP の行でない参照（ビルドした JS・`block.json`・プラグインヘッダー）は、参照先のファイルに文字列が残っていないかを見る（JSON のエスケープも見る）。
  参照先のファイルが無いときは、注記で `--source-root` を案内する（`.pot` の参照がプラグインのサブディレクトリ基準のとき）。
  検査に `git grep` を使うので、git の外では `--allow-used` が要る。
  種類の違う呼び出しは、別のエントリーとして注記だけにする。`_x()` が context の無いエントリーの文字列を使う場合と、`__()` が context の付いたエントリーの文字列を使う場合で、
  呼び出しから 4 行以内にその context の文字列が無い `_x()` も同じに扱う。
  消すのは各エントリーの行と、その後の空行 1 行だけで、折り返し・改行コード・末尾の改行の無さは変えない。空行なしで 2 件が続くブロックは拒否する。
  作り直した `.mo` を古い `.mo` とエントリーごとに比べ、消した文字列のほかに違いがあれば何も書かない（未翻訳・fuzzy のエントリーは、もともと `.mo` に無い）。
  エントリーが無いファイルには手を付けない（`.pot` を済ませた後の 2 つ目の言語）。どのファイルにも無い msgid は打ち間違いとみて拒否し、
  別の context や `#~` にだけある場合はそう伝える。`--po` は何度でも指定でき、それぞれの `.mo` を作り直す。
  `.mo` の無い `.po` には作らない。JS が使っていた文字列なら `make-json` を案内する。
  パーサー・`.mo` の読み出し・gettext 呼び出しの検索は `scripts/po_common.py` に移し、両方のスクリプトで共有する。
  `po-add-entry.py` の動きは変えていない（既存のテスト 60 件がそのまま通る）。どちらのスクリプトも `__pycache__` を作らない（`sys.dont_write_bytecode`）。
  シナリオテスト 74 件（`scripts/test-po-remove-entry.sh`）。次の 24 か所は、壊すと名指しのテストが落ちることを確かめた。
  `po-remove-entry.py` の 20 か所: 使用中の判定・参照先のファイル・無い参照先の注記・git の外の `--source-root`・context の区別（4 か所）・2 件のブロック・打ち間違い・
  後の空行・末尾の空行・末尾の改行・`.mo` の違い・未翻訳の数・`#~` の案内・`.l10n.php` の注記・JSON の注記・`.mo` が無い場合・`__pycache__`。
  `po_common.py` の 4 か所: 除外するディレクトリ・`msgid` の数え方・`mo_drift()` の削除側と追加側（追加側は add のテストで確かめた）。
  初版にあった「最後のエントリーの前の空行を消す」分岐は、末尾の空行を取り除く処理と重なっていて、壊しても何も落ちなかったので削除した。
  JP4WC #348 の手作業（6b28945。PayPal のお知らせの 4 件）を再現し、`.pot`・`.po`・`.mo` がバイト単位で一致した。
  コードを削除前（8997804）に戻すと、`esc_html_e()` の行を名指しして拒否する。
  2 つのテストの SC2046・SC2319（`check "…" $(…; echo $?)` の書き方による警告）は、ファイルの先頭で理由を書いて無効にし、`shellcheck -x skills/wp-i18n/scripts/*.sh` が通るようにした。
  背景: JP4WC の #280 と #348 で、同じ手作業（`.pot`・`.po` から手で消す → `msgfmt` → `msgunfmt` で前後を比べる）を繰り返した（post-merge の手順 6 で提案し、ユーザーの指示で実装）。
- `psi-measure`: 新規。PageSpeed Insights を Claude in Chrome で複数回（既定 3 回）計測し、モバイル・デスクトップのスコアと各指標の中央値を表にする。
  PSI の API はキー無しだと共有の 1 日の上限ですぐ失敗するので、ブラウザー版（pagespeed.web.dev）だけを使う。
  `scripts/extract-report.js` は結果画面で両方のレポートのスコアと 5 指標がそろうまで待ち、1 回分を短い JSON 1 行で返す（`javascript_tool` の結果が約 1,000 文字で切れること、
  クエリ文字列を含む結果がブロックされること、REPL に定数が残ることを避ける形にした。両方のレポートが読めた回は、画面のほかの場所にエラーらしい行があってもエラーにしない）。
  途中まで描画されたレポートでは待ちを終えない（値が欠けたままエラーにならず、同じタブで取り直した行は同じ `reportPath` なので重複として捨てられるため）。
  上限（40 秒）までにそろわなければ `timed out … waiting for: <フォームファクター>` のエラーにし、SKILL.md には、行を追記せず `navigate` し直さずに同じタブで実行し直す手順を書いた。
  上限は、`javascript_tool` が 1 回 45 秒で打ち切ることに合わせた（最初の版は 150 秒待つ作りで、2026-11-26 の okatora-shop の 1 回目で評価ごと失敗し、`browser_batch` の残りも止まった。
  最後の待ちは残り時間までに縮め、40 秒を超えない）。PSI が「`<URL>` を解決できません。URL が有効かどうかを確認してください。」と返した回は、すぐにエラーとして返す
  （2026-11-26 の anchor-base-ec ではサイトが正常に応答していても出た。英語の UI での文言は未確認で、その場合は `timed out` で終わる）。
  `capturedAt` は PSI がレポートを作った日時を秒まで返す（日本語の UI は `2026/12/15 11:52:16`、英語の UI は `Report from Dec 15, 2026, 11:52:16 AM`）。
  英語の UI では、最初の版は Lighthouse の `Captured at …`（分まで）を返していた（issue #15。2026-12-15 に英語の UI で確かめて分かった）。
  対応するのは日本語と英語の UI だけで、小数点がカンマの UI（`1,1 s` を 11 秒と読む）では、計測の URL と中央値の回のリンクに `&hl=en` を付けて開くよう SKILL.md と 2 つの抽出スクリプトの冒頭に書いた。
  計測日時は、実画面で見た行の形（`<日時> に作成したレポート`・`Report from <日付>`）に行頭から一致させ、ページ内のほかの日時を取らない（R1。直した版を 2026-12-15 に英語・日本語の実際のレポートで動かした）。
  その行が無いときは Lighthouse の `Captured at …` を返し、集計スクリプトは日本語の `Captured at 2026年12月15日 11:52 JST` も分まで読む。
  `scripts/extract-details.js` は LCP の内訳と、合格していない監査の一覧を返す。内訳は表の行数で名前を付ける（画像の LCP は 4 つ、読み込みの無いテキストの LCP は
  TTFB と描画の遅れの 2 つ。それ以外の行数は名前を付けずに `lcpRows` で返す）。LCP 要素の HTML からはクエリ文字列を取り除く（`srcset` の分も）。
  `scripts/psi-median.py` は下側の中央値・中央値の回のレポートへのリンク・スコアの幅の警告・重複とエラーの回の除外・`--baseline` での改善前との差を出す。
  エラーの回は先に除き、重複の判定にも使わない（`timed out` の回を同じタブで取り直すと、成功した回が同じ `reportPath` になるため）。
  読めなかった指標（null）があると、その指標の中央値が何回のうち何回の値から出たかを警告し、`--format json` の `metricRuns` にも指標ごとの回数を入れる。
  `reportPath` が違っても 12 個の値（両方のスコアと 5 指標）がすべて前に残した回と同じで、`capturedAt` から 60 秒以上離れていると確かめられない回（差が 60 秒未満、どちらかが null・読めない、分までで差が 1 分）は、
  PSI が結果を使い回したとみて除外する（anchor-base-ec で 2026-11-25・26 に 1 回ずつ起きた。26 日の回は `reportPath` が新しく、重複の判定では拾えなかった）。
  60 秒は観測した間隔から決めた。26 日の使い回し（待ちを入れずに始めた回）の `capturedAt` は前の回の 42 秒後で、独立の回どうしは実データ（anchor-base-ec の issue #2・#4・#9 の生データ）で 80 秒以上離れていた。
  値が同じでも 60 秒以上離れていれば、別の計測として数えて警告だけ出す（表示の値は丸められているので、速くて安定したサイトでは独立した回でも 12 個がそろい、
  除外すると測り足しが終わらない）。40 秒待ったあとの使い回しも 60 秒以上離れるので、除外されず警告だけになる。SKILL.md に、警告が出たときに
  ほかの回どうしの値のばらつきで測り直すかを決める見分け方を書いた。「離れている」と言うのは、両方の `capturedAt` が読めて 60 秒以上離れていると確かめられたときだけで、
  分までの日時（日本語の秒の無い形、以前の英語の `Captured at …`）は差が 1 分だと 1〜119 秒のどれか分からないので、読めない日時と同じく除外し、確かめられない旨の警告を出す
  （issue #15。以前は秒まで読めない日時を文字列の一致で比べていて、分をまたぐ使い回しを除外できず、警告も「離れている」と書いていた）。
  数値でない値がある回（片方のフォームファクターしか無い、指標が読めず null）は判定しない。
  `--baseline` に使える回が無い（空・すべてエラー）ときは exit 1 にする。`--format json` でも幅の警告を `warnings` と標準エラー出力に出し、`--spread` を効かせる。
  差の列は丸めてから符号を付け、`-0.0 s`・`-0.000` を出さない（`+0.0 s`）。スコアが浮動小数でも `--baseline` で止まらない（以前は `:+d` で Traceback）。どれも issue #15。
  手順には、2 回目から navigate の前に約 40 秒の待ちを入れることと、`javascript_tool` が 1 回 45 秒で打ち切られることを書いた
  （26 日の観測から。直後に始めた回は使い回され、待ちを入れた 2 回〔85 秒以上と 40 秒〕は新しい結果だった。40 秒で足りたと確かめたのは 1 回だけ）。
  シナリオテスト 135 件（`scripts/test-psi-median.sh`）。中央値・重複・エラー・幅の警告・使い回しの除外・片方だけの回を判定しないこと・重複を使い回しより先に判定することの 7 か所に加え、
  幅と回数の境界（幅がちょうど `--spread` の値、ちょうど 3 回）・基準側の警告の接頭辞・CLS の差の符号・60 秒の境界・`capturedAt` が無い回・読めない形式の比べ方・比べる相手が直前に残した回であること・読めなかった指標の警告も、
  壊すと名指しのテストが落ちることを確かめた。2026-11-26 の使い回しの行を含む実データ 4 行（値と `capturedAt` はそのまま、パスは example-com に置き換えてテストに入れた）でも、
  使い回しの 1 行だけが除外され、中央値は手で除外したときと同じ（83 / 98）になる。
  issue #15 で足した判定（距離の絶対値・分の精度の下限と上限・秒と分の混在〔どちらの並びも〕・12 時間制〔正午と午前 0 時〕・AM/PM の前の U+202F・知らない月名・日本語の `Captured at`・読めない日時の除外と警告の文言・負のゼロ・浮動小数のスコア・
  空の基準の exit 1・JSON の幅の警告と `--spread`・抽出スクリプトの計測日時の行の選び方〔3 つの行それぞれの行頭・行の形・ページ内のほかの日時〕）も、壊すと名指しのテストが落ちることを確かめた（32 件）。
  `scripts/test-extract.sh`（45 件）は、2 つの抽出スクリプトを作り物の DOM で node だけで動かす（値の読み取り〔日本語・英語の単位、桁区切り、CLS〕、エラー画面ですぐ返ること、
  待ちが上限を超えないこと、後から描画されたレポートを読むこと、途中まで描画されたレポートを待ち続け、そろわなければエラーにすること、LCP の内訳の行数、クエリ文字列の除去、両方のレポートが読めた回をエラーにしないこと、出力の切り詰め）。これらも壊すと名指しのテストが落ちることを確かめた。
  抽出スクリプトは、anchor-base-ec の本番トップで日本語 UI のレポートに対して実際に動かして確かめた（内訳の行数による名前付け・クエリ文字列の除去・待ちの上限の切り詰め・
  両方読めた回をエラーにしないこと・スコアと 5 指標がそろうまで待つことは、そのあとに直したもので、作り物の DOM でだけ確かめた）。
  2026-12-15 には英語の UI（`&hl=en`、example.com）で、テキストの LCP の 2 行の表、`timed out`（上限を 1 秒にした写しで起こした）の後に同じタブで実行し直すと同じ `reportPath` の完全な行が返ること、
  `report not rendered yet` の後に `extract-report.js` で待てば `extract-details.js` が読めること（SKILL.md の手順 5 に書いた）を確かめた。途中まで描画されたレポートは、1〜2 秒ごとに見ても現れなかった。
  1 回の `browser_batch` には 1 回分だけを入れる（3 回分〔約 4 分〕を入れたら「did not respond in time」で 3 回分とも返らなかった）。返らなかったときはタブに残った最後のレポートから 1 行を取り戻せる。
  背景: anchor-base-ec の PSI 改善（issue #6）で、3 回計測して中央値を出す作業を手で繰り返していた（ユーザー指示）
- `jetpack-boost-css-check`: 新規。Jetpack Boost をローカルで有効にせずに、本番で Boost が出す CSS の並びを確かめる。
  `scripts/render.php` は WP-CLI の `eval` で WordPress の中で動き（Studio の WP-CLI はサイトの外のファイルを読めないので `eval-file` は使わない）、
  無効な Boost の autoloader と minify のヘルパーを読み込み、`$wp_styles` を `Concatenate_CSS` に差し替え、`Display_Critical_CSS` の非同期化と
  Critical CSS の出力を Boost と同じフックに掛けてから、指定したページを `template-loader.php` で描画する。プラグインが無効だと無い `jetpack_boost_ds_get()` は、
  除外リスト（`--css-excludes`、既定は Boost の既定値）だけを返す代わりの関数で補う。Boost は連結のパスを option に書き、
  読み込んだ Boost の Jetpack autoloader は WordPress の `shutdown` アクションで、無効な Boost を含むプラグインのパスを transient に書く。
  そのため、Boost を読み込んでからプロセスの終わりまでを 1 つのトランザクションにまとめ、`shutdown` アクションより後に動く PHP の shutdown 関数で巻き戻す
  （描画の直後に巻き戻すと、autoloader の書き込みがコミットされた。MySQL の DDL など、巻き戻せないものは SKILL.md の「再現しないもの」に書いた）。
  リダイレクト・`exit`・致命的なエラーは shutdown で拾って exit 2 にし（リダイレクトは行き先を、`exit`・致命的なエラーは PHP のエラーと出力の最後を表示する。
  WordPress が途中までのページを先に出すので、エラーの印は改行してから出す）、Boost が有効なサイトでは描画しない。
  `START TRANSACTION` が失敗したら `shutdown` アクションを外して（何も書かない）Boost を読み込まずに、`ROLLBACK` が失敗したら（ページの後でも）エラーにする。`run.sh` はページの後で WP-CLI が失敗した
  （0 以外で終わった）ときもページを使わずに exit 2 にし、ページの外の出力を表示する。Critical CSS は、`Display_Critical_CSS::HEAD_PRIORITY` があればその優先度で、
  無ければ Boost 4.7 と同じ 0 で `wp_head` に掛ける（4.7 の `Critical_CSS`・`Cloud_CSS` は 0、新しい版は定数で 7）。
  描画中にテーマやプラグインが開いたままにした出力バッファー（HTML のフィルターなど）は、ページを取り出す前に自分のバッファーへ流し込む。
  `--path` には同じサイト（ホストとポートが同じ。スキームは問わない）の URL も渡せ（パスとクエリにする。別のサイトは exit 2）、リダイレクトのエラーは行き先を描画するための `--path` を表示する。
  `scripts/run.sh` が入口で、設定は base64 の JSON で渡し（引用符で壊れない）、HTML を取り出して `scripts/head-report.py` に渡す。
  `head-report.py` は `<link rel=stylesheet>`・`<style>` を文書の順に、場所・`<noscript>`・`async`（`media="not all"` と `data-media`）・`concat`
  （`/_jb_static/`・`/boost-cache/static/`）の印つきで並べ、`--present`・`--absent`・`--after A:B`（B は A より後）・`--async`・`--not-async` を判定する（id はワイルドカード可）。
  exit 0 合格 / 1 不合格 / 2 描画できない。
  背景: anchor-base-ec PR #13 でテーマの CSS を `<link>` から `<style>` に変えたとき、本番の DB の複製で Jetpack を有効にできない（Identity Crisis）ので、
  同じ処理を `studio wp eval` に手で書いて確かめた（ユーザー指示でスキル化）。
  検証: Studio（Boost 4.7.0・WordPress 7.1.5・SQLite）の anchor-base-ec で、トップ・ショップ・`--no-critical`・`--no-concat`・`--css-excludes`・
  リダイレクト（空のカートのチェックアウト）・404 を描画し、連結のパスの option が増えないこと（巻き戻し）を確かめた。MySQL（wp-env）と Boost 4.8 以降は未検証。
  `shutdown` アクションの書き込みの巻き戻しとエラーの表示は、スタブ（`test-render.sh`）でだけ確かめた（実際のサイトでは未確認）。
  シナリオテスト 161 件（`test-head-report.sh` 41・`test-run.sh` 52・`test-render.sh` 68）。`test-head-report.sh` と `test-run.sh` は偽の WP-CLI と HTML の雛形で動く。
  `test-render.sh` は `render.php` を実際に動かす（`run.sh` が作るコードを偽の WP-CLI が php で実行し、偽の `$wpdb` が SQL を順に記録する。
  WordPress のフックと `shutdown` アクション・テンプレート・Boost はスタブ。php が無ければ飛ばす）。トランザクションが描画より前に始まり、
  `shutdown` アクションの書き込みより後に巻き戻ること（成功・リダイレクト・`exit`・致命的なエラー・クラスの無い Boost）、Boost が有効・無いときはトランザクションを始めず描画もしないこと、
  `START TRANSACTION`・`ROLLBACK` の失敗、`shutdown` アクションでの致命的なエラー、Critical CSS の優先度（定数の有無）、開いたままの出力バッファー、URL の `--path`・リダイレクトの `--path` の表示、
  除外リストの代わりの関数、リクエストの組み立て、エラーの印が行の頭に出ることを確かめる。
  `<noscript>` の扱い・非同期の判定（`media="not all"` と `data-media` のそれぞれ）・`--after` の比べ方（最後の A と最初の B）・`--not-async` の `<noscript>` の写し・
  エラーの表示・終わりの印の確認・`<?php` の除去・除外リストの既定・`--cwd`・404 の警告、`render.php` の 28 か所（`START TRANSACTION`・`ROLLBACK` の削除、
  描画の直後の巻き戻し、Boost が有効かの確認の削除、autoloader の読み込みより後の `START TRANSACTION`、エラーの前の改行、`START TRANSACTION`・`ROLLBACK` の結果の
  見落とし（`false` と 0 の取り違えを含む）、優先度の決め打ちなど）、`run.sh` の 11 か所（エラーの表示 10・`--help` 1）は、壊すと名指しのテストが落ちることを確かめた
- `dependabot-batch`: 新規。Dependabot の PR をまとめて捌く。CI の色だけでは判断できないところ（緑のまま検出力が落ちる、赤でも更新が原因ではない、
  最初の失敗の先が見えない、人が手を入れた PR は Dependabot がリベースしない）に答えてから、マージの順番を渡す。リポジトリ固有の知識は持たず、
  各リポジトリの `docs/`・`CLAUDE.md`・`.github/dependabot.yml` のコメントを読む。`scripts/inventory.py` が `gh pr checks` に出ない情報（再実行で緑に
  なった PR と失敗したテスト名、複数の PR に共通の失敗、失敗で届かなかったステップ、条件で飛ばされたステップ、PR で起動しないワークフロー、
  更新した Action のステップが動いたか〔実行が確認できたものだけを「動いた」とし、ジョブごと飛ばされたものは未証明として出す〕、
  `needs:` で始まらなかったジョブ、人のコミットの有無、30 日超の PR、ビルドツールの major）を PR ごとに並べる。`update-type` はタイトルの推測ではなく Dependabot の
  コミット本文から読む。`scripts/run-steps.sh` が CI のステップを失敗しても最後まで流し（`--repeat N --load` で不安定さを測る。CPU の負荷は、スクリプトが
  強制終了されても見張りのプロセスが止める）、`scripts/rules-diff.py` が ESLint・Stylelint の実効設定、PHPCS の sniff、PHPStan のパラメータ、tsconfig、Jest・Playwright・PHPUnit の一覧、
  `*.asset.php` の依存を 2 つの木で比べる（`wp-scripts` が同梱の設定で動いている場合はそれを読み、`CONFIG SOURCE` / `NOT READ` として出す。Jest・Playwright は npm スクリプトが渡す
  `--config` を読み、無ければ `wp-scripts` の同梱の設定に切り替える。プローブの失敗と、package.json が使っているのに設定が見つからないことは差分なしと読まない。
  Stylelint の `defaultSeverity` と TypeScript の strict 系のチェックが外れたことは `WEAKENED` として出す）。`scripts/merge-sim.sh` が `git merge-tree` と `git commit-tree` だけで順番にマージした結果を試す（ワーキングツリーもブランチも
  変えない。`--plan` で base と単独で衝突する PR・衝突する組・推奨順・番号順。`--method squash` はスタックした PR の衝突を出す）。`references/` に検出力の確認（わざと誤りを入れる）と
  ロックファイルの衝突の解き方を置いた。saai-inventory の PR #43〜#55 の実データで再現を確かめた: `inventory.py` は #44・#52 の再実行前の失敗（同じ
  `PoList` のテスト）、#53・#54 で届かなかったステップ、#47 の `upload-artifact` が動いていないことを出す。`merge-sim.sh` は番号順で #49・#53・#54 が
  衝突し（実際に衝突した 3 本）、推奨順なら手作業が無く、squash だと #54 が衝突することを出す。`rules-diff.py` は Dependabot の生のコミット `a183ef2` で
  `.eslintrc.js` が読まれていないこと・text domain の `allowedTextDomain` が消えたこと・Jest が無いことを出し、修正後の `1022f71` ではそれらが消える。
  PHPCS は #49 で 307 → 308、減った sniff は 0（当時の結果と同じ）。`run-steps.sh` は `a183ef2` で CI が届かなかった `test:unit` の失敗も出す。
  シナリオテスト 329 件（`scripts/test-*.sh`。ネットワーク不要）。主要な 10 の振る舞いは、壊すと名指しのテストが落ちることを確かめた。
  文脈を持たない別のエージェントに、#59・#60 で手順を読み通してもらい（GitHub への書き込みなし）、出た問題を直した: 依存を入れ忘れた `SKIPPED` が exit 0 だった
  （設定ファイルがあるのにツールが無ければ `FAILED`）、E2E ヘルパーの major を確かめる経路が無かった（`major (test env)` と Playwright のプローブ）、§8 の tip が
  番号順を指していた、PR 本文の changelog が途中で切れて間の major が見えない、ビルド出力の丸ごとの比較が無かった、など。
  再現の途中で `merge-sim.sh` の 2 件を直した: `grep -q` が閉じたパイプを `pipefail` が失敗と読み、人のコミットが入った PR を Dependabot のものと判定して
  いた（リベースされない PR を「リベースされる」と案内することになる）。衝突が無い順番でも「衝突した PR は tip に含まれない」と注記していた。
  PR 前のセルフレビュー（独立したエージェント）で High 2 件・Medium 10 件を直した: ジョブごと飛ばされたジョブの Action を「動いた」と判定していた、ビルドツールの major が
  出荷物の確認に回らなかった、`on: [push, pull_request]` の 2 本目の run が赤を隠していた、`wp-scripts` の同梱設定で動く Jest・Playwright と未ビルドが
  `SKIPPED` だった、base と単独で衝突する PR が組の衝突として出ていた、`git merge-tree` のエラーを衝突と読んでいた、`composer update --lock` が
  lock の版を変えない、など。検証のラウンド（R2）でも、`@babel/*` がビルドツールに一致しない正規表現、npm スクリプトが渡す `--config` を
  無視して同梱の設定を比べる、同じ concurrency グループで取り消された run を赤と数える、などを直した。追加したテストは、修正前のスクリプトでは
  すべて落ちることを確かめた。PR のレビュー（Copilot・Codex）では、Jest・Playwright の設定を base だけで決めていた、複数行のステップを
  `bash -e` なしで流して途中の失敗が PASS になる、lint のスクリプトが渡す `--config` を読まずに既定の設定を比べる、素の `jest` で
  `jest-unit.config.js` を優先する、`tsc -p` で渡す project を読まない、同じ名前のステップが別のジョブで動くと Action を「動いた」と
  判定する、などを直した。
  背景: saai-inventory の 2026-11-05 のバッチ（ユーザー指示）
- `wc-am-internal-license`: 新規。WooCommerce API Manager のクライアント（wc-am-client.php 2.x）を同梱する自社の有料プラグインに、
  社内ライセンスの mu-plugin を生成する。wp-config.php の定数の社内用アカウントのユーザーライセンスキー（API Manager 3.8 からの
  表示名。旧称 Master API Key。SKILL.md に販売サイトで見られる場所の表）を、クライアントが読む option（キー・有効化の状態・
  商品 ID）へ `pre_option_` で渡し（`pre_update_option_` で DB には書かせない）、管理者の管理画面の読み込みで販売サイトに有効化する
  （POST の本文・転送しない。「同じ instance で有効化済み」は状態確認で通す。1 日 1 回状態を確かめ、期限・定期購入の保留・My Account での
  削除で消えていれば有効化し直す。失敗は 1 時間あけて再試行し、プラグイン一覧と更新の画面にだけ出す）。定数は `muplugins_loaded` で読むので、
  wp-config.php を編集できないホストでは別の mu-plugin で定義してもよい。ライセンスの設定画面は閉じる。
  `scripts/generate.py` がプラグインの `new WC_AM_Client_X_Y_Z(...)` から商品 ID・販売サイトの URL・ソフトウェア名・カスタムメニューを読み、
  `templates/internal-license.php` を埋めて `php -l` を通す（`--check` でテンプレートとの差、`--verify-mock` で確認用のモック。商品 ID が
  `null` でメインファイルの `__FILE__` 以外からクライアントを作るプラグインは、option の名前が変わるので止める）。`scripts/verify-wp-env.sh` が
  wp-env の development サイトで、販売サイトのモックに対して 8 つの場面（mu-plugin 無し・有効化が通る・有効化済みと断られる・キーが通らない・
  販売サイトが有効化を消した・ログインしていない admin-post.php・後から読まれる mu-plugin の定数・定数が無い）を確かめ、終わると置いたものと
  触った option を消す。シナリオテスト 64 件（`scripts/test-generate.sh`）。生成のガード 3 つと mu-plugin の 2 か所（転送の禁止・設定画面の転送）は、
  壊すと名指しのテストが落ちることを確かめた。jp4wc-pro（商品 ID 188。クライアントには `null`）で 36 件の確認が pass。
  review-loop R1（jp4wc-pro PR の前のセルフレビュー）で、有効化の再確認・管理者への限定・定数を読む時点・generate.py の `__FILE__` の確認を足した。
  背景: キー無しでは販売サイトが更新の package を返さない（cart-bridge-jp の API Manager の実測）ので、社内用の 0 円の注文のキーで
  有効化する形にした。jp4wc-pro issue #18（ユーザー指示）。
  wp-config.php を触りたくないサイト向けに、`generate.py --key-file FILE` でキーのファイル（`templates/internal-license-key.php`。
  定数を `if ( ! defined() )` で空のまま定義するだけの mu-plugin。キーはユーザーがエディタで貼る）を出せるようにした。
  `--plugin-dir` の中と既にあるファイル（キーを貼った後かもしれない）には書かない。`verify-wp-env.sh --key-file` で S7 をそのファイルで確かめ、
  S8（空のまま置く → 何もしない）を足した。キーを貼ったファイルは受け付けない。シナリオテスト 64 → 81 件（空のキー・wp-config.php の定数が
  勝つことを php で読み込んで確認）。3 つのガード（`defined` の確認・既存ファイル・`--plugin-dir` の中）は、外すと名指しのテストが落ちることを
  確かめた。jp4wc-pro の wp-env で 39 件 pass（ユーザー指示）。
- `dev-cycle`: `request-gate-review.sh --ci-only [--ci-timeout SECONDS]`。`--wait-ci` と同じ CI 待ち（現 HEAD の sha の workflow run を
  20 秒ごと、run が無ければ `gh pr checks`）だけをして、何も依頼せず bot も待たない。green なら `CI=passed` と `DONE` で exit 0、
  red・取消・run も check も現れない・`--ci-timeout` 超過・head の移動は exit 3。`--copilot-only`・`--codex-only`・`--request-codex`・
  `--wait-only` と一緒なら exit 64。SKILL.md の Step 5（最終ラウンドの後と Step 8 の記録の後の CI 待ち）を、手書きの until ループから
  これに置き換えた。きっかけは wcpdf-jp-v1 PR #33（2026-10-18）: 手書きのループが `gh run list --commit` に短い sha を渡し
  （完全な sha にしか一致しない）、とっくに green の CI を待ち続けた。シナリオテスト 133 → 161 件。
  配置済みコピーを先に直してしまったので、ソースへ写して `install.sh --check` で `[ok]` を確かめた
- `wporg-screenshots`: 新規。wordpress.org の readme に載せるスクリーンショットを、wp-env の tests サイトで Playwright（ヘッドレスの
  Chrome）を使って撮り直す。`scripts/capture.sh`（`shoot` / `status` / `cleanup`）が、readme の `== Screenshots ==` のキャプションと枚数を
  照合し、build → tests サイトの準備 → 撮影 → 片付けを行う。撮る画面はプロジェクトの `.claude/wporg-screenshots/shots.json` に書く
  （`scripts/config.cjs` が検証し、知らないキーも誤りにする）。外部 API のモック・データの準備・片付けは、同じディレクトリの任意のフック
  （`mu-plugin.php`・`setup.php`・`teardown.php`）が行う。フックは tests サイトの `mu-plugins/wporg-screenshots-hooks/`（`.htaccess` で HTTP は 403）へ
  写して `wp eval-file` で実行するので、wp-env のマウントに依存しない。mu-plugin は目印つきの包みから読み込む。終わるとき（失敗・中断も）は
  teardown を走らせてからモックを外し、teardown が失敗したら全部残して止まる（setup が残したもので本物の API へ出ないように）。
  ログイン Cookie は capture.sh が作り、一時ディレクトリだけに置く。setup が出す `KEY=value` は、`shots.json` の `{KEY}`（パス・localStorage）に入る。
  一時ディレクトリに全部撮れてから出力先へ写し、余った番号・別の形式の画像は警告だけする。`plugin_dir` でモノレポ、`format` で jpg にも対応した。
  シナリオテスト 53 件（`scripts/test-capture.sh`。偽の `npx`〔wp-env〕・`curl`・撮影で、順序・片付け・拒否を確かめる。wp-env もブラウザも要らない）。
  macOS の bash 3.2 と Ubuntu の bash 5.2・Node 18 で pass。ガード 13 個は、それぞれ壊すと名指しのテストが落ちることを確かめた。
  そのうち 2 つは初めは検出できなかったので、テストを強めた（作業の残りがあるときに何も実行しないこと、フックの `.htaccess`）。
  cart-bridge-jp の設定（Pro を無効にし、Color Me Shop API をフィクスチャへ向けるモック・偽のトークン・dry-run の準備）で 5 画面を撮った。
  移す前のプロジェクトスキルで同じ時点に撮った画像と、5 枚ともバイト単位で同じだった。
  背景: cart-bridge-jp のプロジェクトスキル（PR #112）を、どのプラグインでも使える部分と、プラグインごとの設定・フックに分けた
  （wordpress.org 用のスクリーンショットを持つ手元のリポジトリは 6 つ。ユーザー指示）。
- `todo-progress`: 新規。TODO.md などのチェックリストを節（`## `）ごとに数え、`--check` でファイル先頭の進捗サマリーの表
  （「完了 / 全体」「割合%」）と照らす `scripts/todo-progress.sh`。表のラベルは節の見出しか見出しの先頭（「Phase 1」は
  「Phase 10 — …」に当てない）で、太字・リンク・3 桁区切りを許す。ずれた行・表に行の無い節・合計の行の欠けで exit 1、
  照らせる表が無ければ exit 2。コードブロックの中は数えず、割合は切り捨て。awk は `LC_ALL=C` で動かす（macOS の awk は
  UTF-8 のロケールで、マルチバイト文字の 1 バイトにパターンを当てると「towc: multibyte conversion failure」で止まる）。
  busybox の awk の癖（`[^\]]` の括弧式が空白を含む文字列で外れる、未設定の値を変数に写すと文字列で比べる）も避けた。
  シナリオテスト 44 件（`scripts/test-todo-progress.sh`）。macOS の awk（bash 3.2 でも）・mawk・busybox の awk で pass。
  背景: wcpdf-jp-v1 で TODO.md の付録 B の awk を PR ごとに貼って数えていたのを、どのリポジトリでも同じスクリプトで
  数えて照らせるようにした（ユーザー指示）。
- `wp-i18n`: `scripts/po-add-entry.py` を追加（1.1.0）。機能 PR の中で、新しい PHP の文字列 1 件だけを `.pot` / `.po` に
  手で足し、`.mo` を作り直す。`msgmerge --update` は古い `.pot` に合わせて廃止済みの項目を消し、`.po` 全体を折り返し直すので、
  1 件の追加が 1000 行超の差分になる。参照行は `git grep` で gettext 呼び出しの第 1 引数から探す（`vendor/`・`node_modules/`・
  `test(s)/` を除くのは `make-pot` と同じ。`__(` だけの行は呼び出しの行）。差し込む位置は、同じソースファイルで参照行が直前の項目の隣。
  書式は各ファイルに合わせる（WP-CLI の `.pot` は折り返さず `#:` を 1 行ずつ。折り返された `.po` は `msgcat --width=79`。Poedit の
  折り返しと一致することを JP4WC の `.po` で確認）。`#, php-format` は WP-CLI と同じ正規表現で判定（JP4WC の `.pot` 558 件で一致）し、
  訳のプレースホルダーを `msgfmt --check-format` で確かめる。作り直した `.mo` を古い `.mo` と項目ごとに比べ、新しい 1 件以外の
  違いがあれば何も書かない（古い `.mo` がこの `.po` から作られていない）。隣に `.l10n.php` があれば作り直すよう伝える。
  シナリオテスト 60 件（`scripts/test-po-add-entry.sh`）。JP4WC #243 の手作業（7ac097d）を再現し、`.pot` と `.mo` が一致した。
  背景: #241・#243 で同じ手作業（`.pot`・`.po` へ 1 件ずつ追加 → `msgfmt` → `msgunfmt` で前後の差分を確認）を繰り返した
  （post-merge の手順 6 で提案 → ユーザー指示で実装）。
- `release-bump`: 新規。タグ push で wp.org へ自動デプロイするプラグインのリリース作業を 5 つのモードに分けた司令塔:
  `start <ver>`（`release/<ver>` を切って版数ファイルを書き換え、前タグ以降の PR から changelog を起草し、本流へ push して bump PR を作る）、
  `add [<PR>...]`（bump PR を開いた後にマージされた fix PR の changelog 行を release ブランチへ追記）、`check`（版数の不一致・
  changelog の見出し・参照されていない PR・main からの遅れ・POT 再生成の要否）、`sync`（main を release ブランチへ merge。
  rebase + force push はしない）、`tag <ver>`（v 無しのタグを本流だけへ push。必ず AskUserQuestion の後）。
  `scripts/release-bump.sh` が機械的な部分を担う: 現行版数を持つ行を「書き換える行（保存先）」と「触らない行（言及）」に分類し、
  `@since` docblock と changelog 見出しは対象外、`npm version --ignore-scripts` で package.json / package-lock.json、
  `gh pr list` の `mergeCommit` を前タグとの祖先関係で絞り込んで changelog の `#<PR>` / `#<issue>` 参照と突き合わせる。
  シナリオテスト 78 件（`scripts/test-release-bump.sh`、bash 3.2 / BSD awk で動く）。初回の実運用（JP4WC #229 への
  `add 230`）で、`CLAUDE.md` の版数を含む行をすべて保存先と見ていたため「since 2.9.17」という落とし穴の文まで
  次の bump で書き換わるところだった不具合を見つけ、`Version:` の宣言行だけに絞った。
  背景: Japanized-for-WooCommerce 2.9.17 の bump PR #229 を開いた後に #228・#230 がマージされ、changelog 行を 2 回とも手で
  追記することになった（post-merge の手順 6 で提案 → ユーザー指示で実装）。2026-07-08 に提案した `/release-bump` と統合。
- `ssm-provider`: 新規。Signal Mail for WooCommerce（`saai-signal-mail`）の配信プロバイダを実装・レビューする手順。
  `ProviderInterface` の契約の写し、`SendResult` の retryable 規則、Webhook 検証と `DeliveryEvent` 正規化、`discover_settings()`
  （ADR-0009）、必須 PHPUnit 13 項目と `pre_http_request` モックの雛形、有料アドオンの骨格、`scripts/sign-webhook.php`
  （Svix / 生 HMAC / 無署名で fixture に署名し、`--url` で wp-env へ再生）。コアと Brevo 等のアドオン（別リポジトリ）の両方で使うため共有側に置く。
- `wc-email-editor`: 新規。`woocommerce/email-editor`（PHP 2.18.0）と `@woocommerce/email-editor`（JS 2.5.0）を自前プラグインに
  同梱する手順。3 フィルター（`woocommerce_email_editor_post_types` / `woocommerce_is_email_editor_page` / `replace_editor`）と
  `Assets_Manager` → `initializeEditor()` の統合レシピ、`Renderer::render()` と差し込みタグ、webpack（`@wordpress/ui` と
  `@wordpress/global-styles-engine` は同梱、`__i18n_text_domain__`）と Strauss（`EmailEditor\` と `EmailEditorVendor\` の両方を接頭辞化）、
  WC 本体のブロックメールエディタが有効なときに同梱版を起動しない共存ルール。2026-10-07 に WooCommerce monorepo trunk と
  Packagist / npm で確認。背景: saai-signal-mail ROADMAP U4（SPIKE-1 / PR-17 / PR-18）。
- `wc-block-development`: `references/checkout-payment-method-totals.md` を追加（1.0.0 → 1.1.0）。支払い方法に依存する
  手数料・割引を Checkout Block で扱うときの手引き。WooCommerce 9.8 以降はブロック自身が支払い方法の変更を約 1.5 秒後に
  `PUT /wc/store/v1/checkout?__experimental_calc_totals=true` で送り、`chosen_payment_method` を保存して再計算した
  カートを返す。独自のセッションキーを `extensionCartUpdate` で更新する旧来の方式は、合計の再計算に 1.2 秒以上かかる
  サーバーでこのリクエストと競合する（互いに保存前の値で計算し、セッションは 1 行まとめて上書きされる）。推奨パターン
  （`chosen_payment_method` を読む、注文確定 POST はリクエストの `payment_method` を `rest_request_before_callbacks` で
  先に捕まえる）、版ごとの挙動（9.8 / 10.9 / 11.1.2 のタグで確認）、遅いサーバーの再現方法、Playwright での確かめ方を載せた。
  SKILL.md の用途・参照先・Failure modes にも反映。
  背景: jp4wc-pro #6 の調査で、Checkout Block の代引き手数料が支払い方法の切替に追従しない原因が無料版の独自キー
  `jp4wc_gateway_id` だと分かった（Japanized-for-WooCommerce #215）。
- `wp-playground`: `references/cli.md` の Failure modes に、日本語など英語以外のサイトで REST リクエストが本文 `Internal Server Error` だけの 500 になる件を追加。`WP_DEBUG` 有効時にコアが REST の応答へ付ける
  `X-WP-DeprecatedFunction` / `X-WP-DeprecatedParam` / `X-WP-DoingItWrong` の値が `__()` で翻訳されて非 ASCII になり、
  Node の HTTP サーバーが `ERR_INVALID_CHAR` で拒否する（PHP の error log には何も出ず、CLI の標準出力にだけ出る）。
  テスト用 mu-plugin で `rest_api_init`（優先度 999）に `rest_handle_*` を外す回避策を載せた。
  背景: okatora-shop PR #2 の検証で、PDF Invoices の `wcpdf_get_invoice()`（非推奨）を REST から呼んだら 500 になった。
- `dev-env`: `ports.js ps [--all]`。Docker Desktop がコンテナをまとめて表示するグループ名（wp-env のインスタンス名 =
  `~/.wp-env/` の下のディレクトリ名。旧形式の MD5、または @wordpress/env 11 系の `wp-env-<dir>-<hash8>`）から、
  リポジトリ・スロット・公開ポートを引く。両方の名前を設定ファイルのパスから計算して照合し、合わなければ
  WordPress コンテナのマウント元（`/host_mnt` を除く）で探す。スロット外のポートは `not on slot NN`、`--all` は
  停止中と持ち主の無いディレクトリも出す。シナリオテストを 64 → 75 件に（`DEV_ENV_DOCKER` で docker を差し替え）。
- `dev-env`: `scripts/verify-ports.sh`。起動中の wp-env が台帳のスロットで応答し、ほかのプロセスが割り込んでいないかを
  確かめる: コンテナの公開ポートとスロットの一致、`127.0.0.1` と `localhost` の両方での到達、`/wp-admin/` の転送先、
  `siteurl`、REST（`?rest_route=` だけなら WARN）、待ち受けプロセス（`lsof +c 0`）。4 リポジトリの移行で手書きした
  確認を 4 回繰り返したため切り出した。docker / curl / npx を `DEV_ENV_*` で差し替えるシナリオテスト
  `test-verify-ports.sh`（40 件）。SKILL.md の新規・移行手順と wc-wp-env の手順 6 から呼ぶ。
- `dev-env`: ローカル開発環境のポート台帳を一元管理する新スキル。wp-env を使う各リポジトリに 10 ポートの「スロット」
  （`10000 + NN×10`。+0/+1 が development/tests の WordPress、+2/+3 が phpMyAdmin、+4〜+9 は予備。08 は 10080 が
  ブラウザに拒否されるため欠番）を割り当て、8881〜8999 を WordPress Studio 専用として wp-env から外す。
  - 台帳 `ports.json` に `~/Dev` の 32 リポジトリを登録（現役の cart-bridge-jp / saai-points-wallet / saai-knowledge /
    saai-inventory を 01〜04、残りは名前順に 05〜33）。各リポジトリの `.wp-env.json` は次の起動時に順次移行する。
  - `scripts/ports.js`: `list` / `get` / `assign`（空きスロットへ登録。台帳の空きに加え、未登録リポジトリの設定・
    Studio のサイト・LISTEN 中のプロセスが使うスロットも飛ばす。インストール済みコピーへの書込みは拒否）/
    `check`（全リポジトリの `.wp-env.json` と `.wp-env.override.json` を wp-env と同じ優先順位で解釈し、
    `ok` / `pending` / `ERROR` / `missing` を判定。Studio の `~/.studio/cli.json` と `lsof` も照合）。
    シナリオテスト `scripts/test-ports.sh`（59 件）。
  - 背景（2026-10-01 の調査）: Studio が 16 サイトで 8881〜8896 を使い、wp-env の 8888〜8896 とほぼ全部重なっていた。
    25 リポジトリがポート未指定（8888/8889）、gitignore 済みの override や環境変数で決めたポートは
    `find-free-ports.js` から見えず、cart-bridge-jp（8895）と saai-ten4wc（testsPort 8895）が重複。
    jp4wc-pro / payjp-for-wc の phpMyAdmin が Xdebug の 9003 を、saai-blocks-for-wc は development と tests で
    同じ 9001 を使っていた（起動が失敗する設定）。Studio のサイトが IPv6 の `[::1]` で待ち受けると、
    wp-env は起動に成功したままブラウザの `localhost` が Studio 側へ繋がる（cart-bridge-jp R3-0j）。
- `review-loop`: `mutate-check.sh --allow-dirty`。未コミットの変更があるファイルでも変異検証できる（「前提」章で commit が
  許可されていない R2 や、dev-cycle の確認ゲート前の修正）。
  - 復元の検証は、実行前の控えとの 1 バイト単位の比較（`cmp`）だけになり、未コミットの変更はそのまま残る。
  - no-op の検出も控えとの比較で行い、dry-run の差分は変異の分だけを出す。
  - 強制終了されると `git checkout` では戻せないため、控えの場所を最初に stderr へ出す。
  - 既定（付けない時）は従来どおり clean なファイルに限り、`git diff` でも検証する。拒否時のメッセージで `--allow-dirty` を案内する。
  - 背景: omotegae-project PR #81 で、確認ゲート前の修正を試すために退避→変異→復元を 2 回手書きし、
    控えの置き場所を取り違えて復元に一度失敗した。
  - `--help` はファイル冒頭のコメント全体を出すようにした（行番号の固定をやめた）。シナリオテストを 38 → 55 件に。
- `review-loop`: `mutate-check.sh` が、変異がガードではなくコードを壊した実行（PHP の Parse error・
  `Class "…" not found`・`Call to undefined function`、JS の SyntaxError・ReferenceError）を BROKEN（exit 1）にする。
  `--expect` のテストが落ちていても捕捉と数えない（jp4wc-rakusync P1-S12 で、`use` の無いクラスへの差し替えが全テストを
  落として CAUGHT と読んだ）。`--allow-errors` で解除。`--expect` 以外のテストも落ちたら WARNING と件数を出し、
  `--only` でそれを失敗（NOT CAUGHT CLEANLY）にする。シナリオテストを 27 → 38 件に
- `review-loop`: 配置側（`~/.claude/skills/`）にだけあった `scripts/mutate-check.sh` / `test-mutate-check.sh` と
  SKILL.md の「ミューテーション検証」節を元本に取り込んだ（`install.sh` の `rsync --delete` で消えないように）
- `dev-cycle`: `request-gate-review.sh --wait-ci [--ci-timeout SECONDS]`。依頼の前に PR の現 HEAD の check が
  すべて終わるのを待ち（`gh pr checks --json name,bucket` を 20 秒ごと。既定 480 秒）、green の時だけ依頼する。
  fail / cancel は残りを待たずに、check が 180 秒現れない時・時間切れの時も、何も依頼せず exit 3（`CI=failed|none|timeout`）。
  状態行に `CI=` を追加。jp4wc-rakusync PR #14 で 1 PR に 5 回手書きした「CI 待ち → 依頼」のループを置き換える。
  `--wait-ci` を付けなければ従来どおりで、他プロジェクトへの影響なし
- `dev-cycle`: 引数 `sequential`（任意）を追加。Codex と Copilot を同じラウンドで同時に依頼する既定の流れに対し、
  Codex → Copilot → Codex → … と 1 体ずつ順番に回し、前の bot の修正が入った HEAD を次の bot にレビューさせる
  （各 bot 最大 3 回。収束済み・上限到達・HEAD 不変の bot は飛ばす）。既定は従来どおり同時依頼で、他プロジェクトへの影響なし。
  `request-gate-review.sh` の既存の `--codex-only` / `--copilot-only` を使うのでスクリプトの変更は無い。
- `wc-wp-env`: WooCommerce 拡張のリポジトリに wp-env 環境を「構築」する新スキル（jp4wc-rakusync の
  Phase 0 と saai-points-wallet の `bin/wp-env-setup.sh` を汎用化）。`scripts/find-free-ports.js` が
  兄弟リポジトリの `.wp-env.json` と LISTEN 中のポートから衝突しない組を割り当て、
  `templates/wp-env-setup.sh` が店舗を冪等に初期構築し（HPOS・日本/JPY・決済・送料・サンプルデータ。
  ホストから呼ばれたら自身をコンテナ内で 1 回だけ再実行する）、`scripts/verify-env.sh` が完了条件
  （HTTP 応答・プラグイン有効化・`debug.log` の Fatal・プロビジョニング・HPOS）を判定する。
  使い捨てプラグインで構築→検証→撤去まで実測（@wordpress/env 11.15.0 / WP 7.1.1 / WC 11.1.1）。
  実測で確定した事項を `references/troubleshooting.md` に記録: `Requires Plugins` を宣言したプラグインを
  WooCommerce より前に並べると `wp-env start` が exit 1 で環境ごと立ち上がらない／`wp plugin activate`
  だけで作った店舗は HPOS=no／`wp wc hpos enable --for-new-shop` はデータがあると失敗する／
  `wp-env destroy` は共有 Docker イメージまで消すので作り直しは `cleanup`／`env.tests` は 11.15 で
  非推奨だが `wp-phpunit`・`wp-e2e-playwright`・`woo-marketplace-qit` が `tests-cli` と 8889 を
  前提にしているため当面維持
- `dev-cycle`: `scripts/request-gate-review.sh`（saai-points-wallet の `spw-dev-cycle` で 3 ラウンドの
  bot ゲートを経て検証した版を汎用化）。Copilot の依頼登録を 3 系統の証拠（`requested_reviewers` の
  不在→出現、timeline の `review_requested`、現 HEAD へのレビュー到着）で最大 5 分確認し、両 bot の
  応答を提出時刻ではなく review の `commit_id` で判定する。`--request-codex` で "@codex review" も
  投稿できる。Step 6 の手書き `gh` ループを置き換え、外側 timeout を 1,800,000ms に変更
- `fix-copilot-review`: `gate-threads.sh bodies <PR> [SINCE]`（現 HEAD への Copilot レビュー本文を
  URL / 判定見出し / Suppressed comments 付きで表示）と `status` の本文件数行。Copilot がスレッドを
  立てず本文だけで指摘したレビューを、スレッドと同じ扱いで数えられる。`dev-cycle` の Step 7 も
  この 2 コマンドを使い、Copilot の収束判定に「本文の指摘 0 件」を加えた
- `fix-copilot-review` / `dev-cycle`（Fixed 相当）: `gh api --paginate` の出力を `jq -s` で結合してから
  集計（ページごとの JSON になる場合に `0\n1` のような値を数値比較して誤判定していた）。オブジェクトを
  返す端点（`requested_reviewers`）は平坦化しない。`SINCE` は包含比較（push と同一秒の応答を落とさない）、
  `body: null` のレビューで一覧が失敗しない、jq 欠如時は即終了
- `fix-copilot-review`: `scripts/gate-threads.sh`（`dev-cycle` で実績のあるスレッド一覧・返信・
  Resolve ヘルパーを移植）。返信本文を必ずファイル/stdin から渡すため `gh pr comment --body "..."`
  のシェルエスケープ事故を防ぎ、`done`/`reply` がスレッド ID 1 つから返信先と Resolve 先の両方を
  解決するため取り違えも防ぐ。50 件超のスレッドも自動でページングする
- `wp-phpunit`: `references/wp-testcase-patterns.md` に「不確実なコア挙動を使い捨てテストで実測する」
  手法の節を追加（実例: `WC_Product_Variable::get_price()` が親商品では `''` を返す、
  `DateTimeImmutable::getLastErrors()` が PHP 8.2+ で「報告なし」を空配列ではなく `false` で返す）
- `dev-cycle`: `scripts/gate-round.sh`（`push` / `publish`）を追加。
  ゲートラウンドの手入力だった末尾作業（push 直前の `T` の記録 → push → スレッドごとの返信と Resolve → サマリコメント → 未解決数の確認）
  を 1 本にまとめ、1 つの PR で 5 ラウンド続けて手で回した時に起きやすいずれを防ぐ。
  `push` は push が成功した時だけ `T=` を出力し、main / master の push を拒否する。
  `publish` は返信・サマリのファイルを全部検証してから投稿し、ローカル HEAD が PR の head と違えば（未 push の sha を「修正済み」と案内しないため）
  拒否、途中で失敗したら投稿済みの一覧を出す。`--dry-run` あり。bash 3.2（macOS 標準）
  で動くよう空配列を避け、偽の `gh` / `gate-threads.sh` で 32 ケースを確認する `scripts/test-gate-round.sh` を同梱。
  既存のスクリプトと手順（`gate-threads.sh`、`request-gate-review.sh`、手書きの `git push`）はそのまま使える（追加のみ）

### Fixed
- `release-bump`: `release-bump.sh` の awk をすべて `LC_ALL=C` で動かす（issue #56。PR #55 の R1-X1）。
  macOS の awk は UTF-8 のロケール（`en_US.UTF-8`・`C.UTF-8`）で、UTF-8 として正しくないバイトのある文字列に正規表現の照合・`tolower`・正規表現を区切りにした `split`・`gsub` を使うと止まる（exit 2。`tolower` は `illegal byte sequence`、ほかは `towc: multibyte conversion failure`。`index`・`substr`・`NF`・`==` は止まらない）。
  `readme.txt` に Latin-1 のバイトが 1 つあると、旧版は次のように動いた（実測）。`prs` は最新の塊を読む awk が止まり（失敗は `|| true` で消える）、バイトのある行から後ろの `#N` を参照なし（ref=no）と読んだ（同じ行でバイトより前の `#N` も。バイトが `== Changelog ==` より前なら全部）。
  `check` は同じ理由で参照のある PR を MISSING と出し、バイトが最新の見出しより前にあると見出しも無いと読んで、`tag` も見出しが無いとして断った。節の語数の行は、バイトがどこにあっても出さなかった（awk のエラーは stderr に出るが、`check` は失敗として扱わない）。
  `add-entries` は awk のエラーで止まった。`detect` は、バイトが最新の見出しより前にあると `HEADING_STYLE=` を空で出し、版数を含む行にあると保存先を 1 行も出さずに止まった。タグ名にバイトがあると、`detect`・`prs`・`check`（`--since` なし）が前のタグを探す awk で止まった（macOS は loose ref に書けないが、clone の書く packed-refs には入る）。
  `bump` は、最新の見出しより前のバイトでは見出しの形を読む awk で、版数を含む行のバイトでは保存先を分ける awk で止まった（何も書かない）。古い塊にだけバイトがあると、版数を書き換えた後に見出しを差し込む awk で止まり、見出しの無いまま版数だけが上がった。
  issue に挙がった 4 か所（保存先の分類・最新の塊・最新の見出し・Changelog の節）だけを直すと、版数を含む行のバイトでも書きかけで止まるようになる（実測）ので、12 か所すべてに 1 つずつ付けた（`export` はしない。git・gh・npm のロケールは変えない）。
  正規表現を使わない 3 か所（`plugin_dir_candidates`・`rewrite_line`・`check` の保存先の抽出）は止まらないが、後から足す awk も同じにするため付けた。保存先の分類の `バージョン(:|：)` は、C のロケールでもバイト列の選択肢として働く。
  `scripts/test-release-bump.sh` に、各サブコマンドを `en_US.UTF-8` で不正なバイトのある readme・タグ名に当てる場面と、全角コロンの保存先の場面を足した（15 件。旧版では全角コロンの 1 件を除く 14 件が落ちる）。`has` は `$OUT` を `LC_ALL=C` で読む。シナリオテスト 160 件（bash 3.2 でも通る）。
  `check` の翻訳呼び出しの判定（`git diff | grep -cE '^\+.*…'` と `git log -G`）も、UTF-8 のロケールでは呼び出しより前に不正なバイトのある行を数えないが、awk ではないので直していない
- `review-loop`: `mutate-check.sh` が、端末のエスケープで始まる失敗の見出しを拾わず、捕まえた変異を NOT CAUGHT BY THE NAMED TEST（exit 1）と出していたのを直した（issue #66）。
  失敗の見出しは行頭に固定した `FAILURE_LINE`（`^[[:space:]]*…`）で拾うので、見出しが CSI のエスケープで始まると当たらず、`--- failing tests ---` の一覧も出なかった。`--only` のときは、エスケープの付いた他のテストの失敗も見えなかった。
  Playwright 1.59.1 で測ると、`line` レポーターは出力が端末でなくても失敗の前に `ESC[1A ESC[2K` を書き、`FORCE_COLOR=1` では `list` レポーターの見出しも色のエスケープで始まる。拾えたのは、色の無い `list` だけだった。
  テストの後に、出力から CSI（`ESC [`・パラメーター・中間・終端のバイト）を `LC_ALL=C sed` で除いた写しを作り、失敗の見出しと BROKEN の行はそこから拾う（一覧と BROKEN の引用も、除いた後の行になる）。
  UTF-8 のロケールの BSD sed は、パターンのバイトの範囲を `invalid character range` で断るか（en_US.UTF-8）、範囲は受け付けて UTF-8 でないバイトで `illegal byte sequence` で止まる（C.UTF-8）ので、`LC_ALL=C` を付ける。sed が失敗したときは「一致なし」と読まず、理由の行を出して exit 2 にする（ファイルは戻した後）。
  `mutate-batch.py` を通したときも、同じ件は NOT CAUGHT と数えられていた。SKILL.md の「失敗の見出し」に Playwright（`1) [chromium] › file:line › name`）とエスケープの扱いを書いた。
  `test-mutate-check.sh` に、`line` の形・数字以外の CSI（`?` の付いた引数・`:` 区切りの色・中間のバイト）・色の付いた見出し 2 件（`--only` あり・なし）・色の付いた BROKEN の行・UTF-8 のロケール（en_US.UTF-8・C.UTF-8）と不正なバイト・sed の失敗の場面を足して 164 件、`test-mutate-batch.sh` に `line` の形の場面を足して 188 件（旧版ではそれぞれ 11 件・1 件が落ちる。bash 3.2 でも、`color.diff=always` の git でも通る）。直した版を実際の Playwright（`line`、`list` と `FORCE_COLOR=1`）の spec に当て、CAUGHT になることを確かめた
- `install.sh`: 配置先のスキル（`~/.claude/skills/<名前>`）がシンボリックリンクなら、何も配置・比較せずに止まる（issue #58）。
  これまでは `rsync -a --delete "skills/<名前>/" "<配置先>/<名前>/"` がリンクをたどり（行き先の末尾の `/` の有無によらない。macOS の openrsync で確認）、リンク先の中身をスキルで置き換え、スキルに無いファイルを消していた（exit 0。手で試すために別の作業ツリーへ `ln -s` していると、その作業ツリーのファイルが消える）。
  `--check` もリンクをたどって比べ、リンクであることを言わずに `[ok]` を出していた。壊れたリンクでは `mkdir` のエラーで途中終了し、前の名前のスキルはもう配置されていた。
  選んだスキル（名前なしなら全スキル）の項目を、配置・比較の前にまとめて調べ、リンクがあればそのパスとリンク先、消すための `rm <パス>` をすべて stderr に出して exit 1 にする（名前の検査と同じ形）。配置先のディレクトリ自体がリンクなのと、選んでいないスキル・リポジトリに無いスキルのリンクは今までどおり。
  `test-install.sh` に、リンクの場面（後ろの名前がリンク・名前なし・2 つ・壊れたリンク・ファイルへのリンク・`--check`・メッセージが stderr だけに出ること・クォートの要るパスで案内の `rm` の行がリンクだけを消すこと・選んでいないリンク・リンクの配置先）を足して 246 件（旧版では 56 件が落ちる。bash 3.2 でも通る）
- `narration-recorder`: テイクの頭の短い語を切り落とさない（issue #20。PR #16 の Codex の指摘）。
  頭で捨てるのを「録音の最初の 20 ms から続く 0.1 秒以下の音」だけにし（0.05 秒に満たない切れ目では途切れたと数えない。語の途中の切れ目で、語の前半を捨てた。Copilot G1）、声の始まりは 80 Hz のハイパスをかけたレベルで探す（高い雑音の横の低い声はハイパスの後のレベルに出ないことがあるので、ハイパスの前のレベルで 0.15 秒を超えて続く音が先にあれば、そちらを採る。録音の始まりから続く音は、始まりの波〔実際の 110 本で最長 0.56 秒〕と区別するため、0.7 秒を超えて続くときだけ声と数える。Copilot G2・G3）。以前は 0.35 秒までに始まる 0.45 秒未満の塊と、減っていく形の音を「キーの音」として捨てていた。
  実際のテイク 110 本を測ると、捨てていたのはキーの音ではなく、録音の始まりに毎回入る直流のずれ（3〜12 ms 目に約 -0.027 の段差、時定数 約 0.19 秒。声の大きさが 11 dB 違う 2 回の録音で、どちらも -32 dB）だった。キーの音が録れているかどうかに関係なく、早く読み始めた語も一緒に落ちえた。
  同じテイクの声を 0.06〜0.3 秒で始まるようにずらして比べると、最初の音を切るのは 110 本中 31〜34 本（その波を重ねると 16〜29 本）から 0 本になった（波を重ねて 0.06 秒で始まる 1 本だけ 0.04 秒欠け、`check` の印が付く）。録ったままのテイクの切り出しは 100 本が 0.02 秒以内で同じ。
  切り始めは必ず 0.02 秒より後にし（段差が雑音になる）、頭の余白が 0.05 秒に満たないテイクには、頭の音を捨てたときも `check` の `voice starts at the very start` を付ける（捨てた音が 0.04 秒を超え、0.3 秒以内に声が続くときも。音節の終わりだったかもしれない）。`retrim` の「key press cut at」は無くした。
  声と見なさずに声の前で切った短い音（0.06 秒未満の音と、低い 0.15 秒以下の音）は、`check` の新しい印 `short sound before the voice was cut off (a word?)` で知らせる（実際の 110 本では 2 本に付く。残った音が 0.15 秒以下のものだけで、止めるキーの音しか残っていないかもしれないテイクにも付く。Copilot G2・G3）。
  低い音の横で声が小さいとき、終わりを早く切ることがあったのも直した（終わりは、ハイパスの前と後の遅いほう）。末尾で「止めるキーの音」として捨てるのは、声だと言い切れる、それより長い音が前にあるときだけにした（0.35 秒より前に始まる 0.45 秒未満の音は物音かもしれないので数えない。頭に残した物音の後の、1 語だけの短い文を捨てない。review-loop R1、Codex G1）。
  以前の版で頭の語が欠けたテイクは、`raw/` が残っていれば `retrim` で戻せる（`check` では見つけられない）。
  `scripts/test-recorder.sh` に 49 件を足し（146 件）、キーの音の代わりだった 300 Hz の音を、測った波の形に置き換えた
- `wc-am-internal-license`: `generate.py` がクライアントの呼び出しをコードの部分だけから読む（issue #14。PR #7 の review-loop の Low 6 件）。
  コメントアウトした古い呼び出しが上にあると、その商品 ID・販売サイトの URL で mu-plugin を書いて exit 0 だった。各ファイルの、インラインの HTML・コメント・文字列・heredoc を空白にした写しで探し、`new` は単語として一致させる（`renew` を読まない）。文字列の `{$...}` の中はコードとして読み、入れ子にした文字列・コメント・heredoc を PHP と同じ所で終える（heredoc のラベルは PHP と同じく非 ASCII の文字も名前として読む。`"{$a["it's"]}"` のアポストロフィで後ろのコードを文字列と読まない。`token_get_all` から作った写しと 154,563 ファイルで比べて差は 0 件。`{$...}` のコードは文字列ごと空白にする）。
  引数の間のコメント（カンマや `'` を含むもの）を読み飛ばし、名前付き引数（PHP 8）はクライアントの仮引数名で対応させる（以前はどちらも「not created for a plugin」などの的外れなエラーだった）。知らない名前・同じ引数の二重渡し・名前付きの後の位置の引数は、その理由で止める。
  引用符なしの整数リテラルを PHP と同じに読む（先頭が 0 なら 8 進）。商品 ID の `0177`（クライアントには 127）を 177 で書いて exit 0 だった件と、親 ID の `0274`（188）で `--product-id 188` を止めなかった件を直した。`0188`（PHP では構文エラー）は「not read」、商品 ID の `00` は `0` と同じく商品 ID なしとして読み、8 進で読んだときは要約とエラーにそう書く。
  親 ID が読めないときの「pass the variation ID」は、商品 ID が `null` の製品にだけ出す（商品 ID がリテラルの製品は渡せる値が無い）。
  親 ID のエラーと SKILL.md の API Manager の文言を「No licensing resources exist」にそろえた（3.6.0〜3.9.1 のソースで確認。「No API resources exist」は 2.x の文言）。
  SKILL.md の PHPCS の除外を `/tools/mu-plugins/[^/]+-internal-license\.php$` にした（PHPCS は sniff ごとの除外を絶対パスに当て、`type="relative"` も効かないので、clone 先そのものが `tools/mu-plugins` だと `[^/]+\.php$` は本体のファイルまで外した。PHPCS 3.13.5 で実測）。
  生成物は変わらない（テンプレートの版は 1.2.2 のまま）。`test-generate.sh` は 206 件（Python 3.9 でも通る）
- `install.sh`: 名前をいくつ渡しても最後の 1 本しか配置しなかったのを直し、渡した名前をすべて配置する（issue #54。PR #51 の post-merge で 11 本を 1 回で渡し、10 本が何も言わずに飛ばされ exit 0 だった）。同じ名前は 1 回だけ、渡した順に配置する。
  `skills/` の直下に無い名前（打ち間違い）は `[skip]` で exit 0 にせず、何も配置・比較する前に、該当する名前をすべて出して exit 1 で止まる。
  空・`.`・`..`・`/` を含む名前も同じく断る（末尾の `/` は 1 つだけ外して読む。シェルの補完の `dev-cycle/` は今までどおり通る）（旧版の `[ -d skills/<名前> ]` だけの検査では `..` が通り、`rsync --delete` が `~/.claude` をリポジトリの中身で上書きする。`.` と `/` は `~/.claude/skills/` 全体への `--delete` になり、リポジトリに無いスキルを消す。どれも旧版をテストの一時ディレクトリで動かして確かめた。空の名前は旧版では全スキルの配置になっていた）。`-` で始まる知らない引数（`--chek` など）も名前として扱わず exit 1。
  `--check` に名前を渡したときは、その名前だけを比べ、「Installed but not in this repo」の一覧は出さない（全体を比べたときだけの情報のため）。名前なしの `--check` は変わらない。
  `--help` はヘッダーの行番号を決め打ちせず、先頭のコメントの塊を出す。`test-install.sh`（リポジトリ直下）は一時ディレクトリの偽のリポジトリと配置先で動くシナリオテスト 146 件（bash 3.2 でも通る）
- `wc-am-internal-license`・`wc-wp-env`・`release-bump`・`dev-cycle` のスクリプトと review-loop のテスト: 判定の `| grep -q` を here-string にする（issue #52。PR #51 の R1-X1・R1-X3・R2-1 と、issue #49 の範囲外として残した 9 か所）。
  `verify-wp-env.sh` の「鍵が DB に無い」は、option ごとに 1 行の出力を読む否定の判定で、パイプのままだと鍵があっても ok と出うる。
  「URL に鍵のある要求が無い」は 1 行の JSON（`wp option get --format=json`）を読むので、JSON の後に出力が続くときだけ同じことが起きる。
  `release-bump.sh` の `referenced_in`（changelog の塊に `#N` があるか）と bump の「`Version:` ヘッダーが書き換えの対象にあるか」、`gate-round.sh` の「PR が開いているか」（` OPEN$`）、`wp-env-setup.sh` の配送ゾーンの有無も同じ形だった。
  この 6 か所は外のコマンドの出力を読むので `LC_ALL=C` も付けた（macOS の grep は UTF-8 のロケールで、不正なバイトを含む行の鍵と `#12` を見落とした）。
  ただし release-bump は、その前の awk（`newest_block_at`・`classify_lines`）が UTF-8 のロケールで不正なバイトに当たると止まるので、`#N` の見落としは grep だけでは直らない（この項目の範囲外）。
  6 か所の行を旧版・新版のまま切り出し、1 行目で一致して後ろに 70〜280 KB の行が続く入力を渡すと、旧版は 200 回すべて読み違え（鍵があるのに ok、参照の見落とし、開いた PR や対象のヘッダーがあるのに止まる、ゾーンがあるのに作り直す）、新版は 0 回。
  改行の無い 1 行だけの出力では、grep が最後まで読むので旧版でも起きない。
  `wp-env-setup.sh` の行は wp-env の cli コンテナ（bash 5.3・busybox の grep）でも流し、本物の `wp wc shipping_zone list` の出力でゾーンを見つけること、`wp` が何も出さずに失敗したときは作る側へ入ること（旧版と同じ）を確かめた。
  ゾーンを出してから `wp` が失敗したときは、旧版は作り直し、新版は作らない。
  否定の判定は、守っているガードを外すと落ちることを確かめた。`verify-wp-env.sh` は wcpdf-jp-v2 の wp-env で、mu-plugin の写しが自分の要求の URL に鍵を載せると「URL に鍵」が（有効化の判定と一緒に）、鍵を `wc_am_client_…` の option に書くと「DB に鍵」だけが FAIL になった（変異無しでは 54 件すべて ok）。
  review-loop は `mutate-check.sh` で、`snapshot.sh diff` を R1 の親から取ると「R1's own change is not repeated」が、`mutate-commit-check.sh` が作業ツリーのファイルを入れると「the uncommitted text is not in the mutated commit」が、一時 index を本物の index の写しから始めると「the staged content is not in the mutated commit」が落ちた。
  review-loop の 9 か所のうち、テストの中の `check.sh`（heredoc）の 1 か所は `pipefail` の無い別のプロセスで走るので読み違えは起きず、形をそろえるためだけに直した。
  直さない同じ形: `release-bump.sh` の `is_semver` などの 5 か所（短い 1 つの値を 1 回の write で書き終える）と、`test-mutate-check.sh` の `--test-cmd` に渡す文字列の中（`pipefail` の無い `bash -c`）。
  テストの件数と ok の一覧は前後で同じ（snapshot 35・mutate-commit-check 136〔bash 3.2 でも〕・release-bump 145・gate-round 52・wc-am-internal-license の generate 102）。
  `verify-wp-env.sh` と `wp-env-setup.sh` の行を流す自動テストは無い（`test-generate.sh` は `generate.py` のテスト）ので、上の wp-env とコンテナで確かめた。shellcheck の指摘も増えていない
- テスト（`dependabot-batch`・`dev-env`・`psi-measure`・`release-bump`・`saai-knowledge-sync`・`todo-progress`・`wc-am-internal-license`・`wc-studio-prod-copy`・`wp-i18n`・`wp-visual-diff`・`wporg-screenshots`）: 判定の `grep -q` に、出力をパイプではなく here-string で渡す（issue #49。18 ファイル）。
  `set -o pipefail` の下で `printf '%s\n' "$OUT" | grep -q` と書くと、grep が最初の一致でパイプを閉じたとき書き手が SIGPIPE で死に、一致を不一致と読む（`has` は落ち、`hasnt` は出てはいけない行があっても通る）。
  `has`・`hasnt`・`expect_has`・`expect_not` と、同じファイルの中の行内の判定（`$OUT`・`$E`・`$d`・`$line` を書き手にしたもの）、`calls`・`entry`・`mo_keys` を書き手にした判定（wporg-screenshots の `called`、wp-i18n の `mo_has` など）を直した。
  bash 5.3（macOS）で先頭の行に一致させると、1 本だけ流したときは約 64 KB から毎回のように壊れる（32 KB までは 200 回中 0 回、64 KB で 199 回）。
  それより小さくても、負荷の下ではまれに壊れる（2 KB の出力を 8 本並べて流すと 12,000 回中 14 回。1 本だけなら 3,000 回中 0 回）。この PR の確認でも、旧版の psi-measure を 2 本並べて流したとき、1.2 KB の出力にある行を `has` が 1 回「無い」と読んだ。
  今のスイートの判定が受け取る出力は最大 13 KB で、否定の判定にもある（wc-studio-prod-copy の anonymize の `^SUCCESS`）。まれな取りこぼしと素通りを消し、出力が大きくなったときにも備える。
  `wp-org-release` の `grep -c … | grep -qx 1` と `jetpack-boost-css-check` の `tail -n 1 | grep -q` は、書き手が短い 1 行を 1 回で書き終えるので直さない。
  review-loop の `test-snapshot.sh`・`test-mutate-commit-check.sh` の 9 か所（`snapshot.sh diff`・`git show`・`git cat-file blob` の出力と `echo "$out"` を読む）と、`test-*.sh` でないスクリプトの同じ形は issue #49 の範囲外とし、issue #52 で直した（上の項目）
- `jetpack-boost-css-check`: 描画と判定の残り（issue #13 の 10 件。PR #10 のレビューで直さなかった Low）。
  https のサイトは、WP-CLI の `--url` 無しでは描画せずに exit 2 にし、`--wp "wp --url=<home>"` を案内する（Boost は読み込まず、何も書かない）。
  `--url` が無いと WordPress は URL を http で作り、Boost の連結はスキームまで `site_url()` と同じ URL だけを取るので、`/wp-includes/` の相対 src のコア CSS（`wp-block-library` など）が連結から外れた（Studio で `--url` ありと比べて確認）。
  描画の途中で `$_SERVER['HTTPS']` を立てる直し方は、読み込みの間に作った http の URL と食い違い、WooCommerce・ブロックの CSS まで連結から外れたので採らない。
  `QUERY_STRING` は WP-CLI の `--url` と同じく設定する。有効な Boost は、メインファイルが最初に定義する `JETPACK_BOOST_VERSION` でも見分ける（minify のヘルパーの関数だけに頼らない。ヘルパーの置き場所や読み込み方が変わっても見落とさない）。
  `$wp_styles` の差し替えと Critical CSS のフックを `WP::main()` の前に移した。フックは Boost と同じく `wp` アクション（優先度 10）の中で掛ける（後から掛けていたので、ほかのプラグインが `wp` で足す `style_loader_tag` のフィルターとの順序が逆になった）。
  `status:` は `status_header` フィルターで、ページが最後に設定したステータスを出す（`is_404()` だけを見ていたので、403・503 も 200 と出た）。`run.sh` は 200 以外を警告する。
  `run.sh` は WP-CLI の出力を `LC_ALL=C` で読む。UTF-8 のロケールでは、macOS の `awk`・`sed`・`cut` が UTF-8 として正しくないバイトで止まり、ページの後の ROLLBACK の失敗を見落として exit 0 になった（`cut` だけではなかった）。
  ページは「最初の開始の印から最後の終わりの印まで」とし、情報行と status はページの外だけから読む（本文の `@@JBCC status=404` の行で 404 の警告が出た。本文に終わりの印の行があると exit 2 になった）。
  本文の `@@JBCC error=` の行で exit 2 になる件は、PR #10 の c2e4fb3 で直っていたので、回帰テストだけを足した。
  `head-report.py` は `media` を大文字小文字・空白を問わず `not all` と比べる。CSS が 1 つも無いページでも、判定がすべて `--absent` なら警告を出して判定する。
  `test-render.sh` は php が無いと `SKIPPED` を出して exit 77 で終わる（exit 0 で合格に見えた）。SKILL.md に、wp-env の例が未検証であることを書いた。
  3 本のテストの判定は、出力をパイプではなく here-string で渡す（`set -o pipefail` の下で `grep -q` が先にパイプを閉じると、書き手が SIGPIPE で死に、一致を不一致と読む。出力が 300 KB では 200 回すべて取りこぼした）。
  シナリオテストは `test-head-report.sh` 49 件、`test-run.sh` 84 件、`test-render.sh` 90 件（bash 3.2・Python 3.9 でも通る）
- `review-loop`: `mutate-commit-check.sh` の残り（issue #44 の 8 件。PR #43 のレビューで直さなかった指摘）。
  `.git/` の下に書くのをオブジェクトだけにした。前後の確認の `git status` を `--no-optional-locks` で走らせる（更新した stat の情報を `.git/index` に書き戻していた）。
  一時 index は `core.splitIndex` を切って書く（`core.splitIndex=true` のリポジトリで、書くたびに `.git/sharedindex.<sha>` が残っていた）。
  前後の確認で index の skip-worktree・assume-unchanged のフラグも比べる（`ls-files -v`）。
  `git status` に出ているファイル（変更のあるもの・未追跡のもの）は中身も比べる（`cksum`、リンクは行き先）。それらは、さらに書き換えても status の行が変わらない。
  `touch` だけなら変化と見なさない。このため、検査のコマンドが ignore されていない未追跡のファイルを書き換えると WORK TREE CHANGED（exit 2）になる。
  `--expect` に一致した行は NUL を落としてから受け取る（bash 4.4 以降が `ignored null byte in input` の警告を出していた）。
  no-op の確認の理由のコメントを、今の書き方（`--cacheinfo`）に合わせた。`commit.gpgSign` のテストの名前を「設定されていてもコミットを書ける」にした（git 2.54 の `commit-tree` は読まない）。
  `mutate-check.sh` の失敗の見出しと BROKEN の行も `grep -a` で読み、NUL を落とす。テストの出力に NUL があると、grep が `Binary file … matches` だけを返していた（GNU grep 3.5 以降は何も返さない）。
  そのため、捕まえた変異が NOT CAUGHT BY THE NAMED TEST になり、壊れた実行が BROKEN にならなかった。
  テストは `test-mutate-commit-check.sh` が 122 件から 136 件、`test-mutate-check.sh` が 145 件から 150 件。
- `review-loop`: `mutate-check.sh`・`mutate-batch.py` の残り（issue #37 の 8 件、issue #12 の 13 件。PR #8・#36 のレビューで直さなかった指摘）。
  `mutate-check.sh` は、ファイルを元の改行のまま読み書きする。照合は、今までどおり改行を `\n` にそろえて行う。
  CRLF のファイルが変異の間 LF になっていた。どの行にも当たらない `--delete-matching` も書き直していたので、no-op の拒否が効かず NOT CAUGHT と出ていた。
  UTF-8 でないファイルと、Python で読めない正規表現は、トレースバックの代わりに 1 行の理由で止まる。
  シグナル（INT・TERM・HUP）で止まったときは、復元の前に `stopped by SIG…` の行を出す（`mutate-batch.py` は `--- running: … ---` を ERROR の理由にしていた）。
  テストが控えを消していたときは、もう無い控えを「kept at」と案内せず、ファイルが git の版に戻っているかで言い分ける。
  git が追跡していないファイルは `--allow-dirty` なしでは断る（控えとだけ比べて「working tree clean」と出していた）。
  復元の確認で index も見る（テストが `git rm --cached` すると、ステージした削除を残したまま「working tree clean」と判定を出していた）。`--replace` の OLD も `--replace-file` と同じく改行をそろえて照合する。
  git のコマンドは、どれもファイル名を文字どおりに読む（関数で包む。issue の案の export では、テストのコマンドの git の glob まで変わる）。
  `mutate-batch.py` の変更:
  - STOPPED に添える RESTORE FAILED の行を「bytes … are back」の形に限る
  - 強制終了の後に控えを「not needed」と言う前に、mode（件の前に取っておく）と git の報告を確かめる
  - 書き戻しの行に、`mutate-check.sh` を殺したシグナルの名前を出す
  - 書き戻しで止まるときも、それまでの件の集計を出す。書き戻せなかったときは、件の前のバイト列を一時ディレクトリに残して名指す
  - `MUTATE_CHECK_TEST_CMD` があれば `test_cmd` の無い件も走らせる
  - SIGHUP も Ctrl-C と同じく待つ（何も言わずに 129 で終わっていた）。`nohup` で無視されている SIGHUP は無視のまま
  - こちらにだけ届いたシグナルから 2 秒たっても件が走っていれば、早く止める方法を出す（`kill -TERM <pid> && pkill -TERM -P <pid>`。bash は待っているテストが終わるまで trap を走らせないので、両方に送る）
  - 1 行でない名前と、重複した名前を断る

  シナリオテスト: `test-mutate-check.sh` に 24 件、`test-mutate-batch.sh` に 29 件を足した。
  - `--help`・usage・名前の切り詰め・`run()` が子を待つこと・単独の `\r` のテストも足した
  - 書き戻しで止まるときに「集計が出ない」ことを固定していた確認は、反転させた

- `dev-cycle`: `request-gate-review.sh` とテストの残り（issue #21。PR #17 のレビューの 7 件）。
  テストの `cmd | grep -q`（pipefail の下では、grep が最初の一致で閉じたパイプへの SIGPIPE で一致を不一致と読む。bash 5.3 で 2000 回中 2 回）を here-string に替えた（`test-request-gate-review.sh` の `has`・`called`・`polled`・`iso_t` と、`test-gate-round.sh` の同じ形）。
  今の版と旧版（`2c55e8f^1`・`50beb5b^`）に当て、`ok`・`FAIL` の一覧が前後で同じことを確かめた。
  応答待ちは、時計に加えて、ポーリングの間に寝た秒数でも `--timeout` に達したら終わる（本物の `sleep` では時計が先に着くので、動きは変わらない）。偽の `sleep` のテストでポーリングの回数が機械の速さで変わっていた
  （`--timeout 2` の場面のほか、`--timeout 5` で 30〜40 回目の問い合わせのレビューを待つ 2 場面も、実時間の空回りで通っていた）。1 回の待ちの長さは時計の残りで切るので、回数が決まるのは `--timeout` が 60 秒の倍数のときで、ポーリングや待ちの回数を数える場面はそうした値を使う。テストは 91 秒から 50 秒になった。
  依頼前の pending の読み込みは、失敗したら 3 秒おいて 3 回まで読む（1 回の失敗で「不明」になり、300 秒の確認と REST での再依頼に回っていた）。
  待ち直しの案内（probe の失敗・Codex の Running での時間切れ）を、Copilot の未登録の案内と同じく、その回の待つ範囲のフラグ（`--copilot-only`・`--codex-only`）を付けたコマンドで出す
  （どちらが応答済みかでは決めない。Codex が Copilot の settle の窓の途中で時間切れになったとき、`--codex-only` だと窓の残りを捨てる。未登録の Copilot は手で依頼して待つ対象なので範囲に含める）。
  `--copilot-settle 0` でも出る「2 本目のレビューを見落としたかもしれない」は残した（Codex を待つ間は 2 本目を知らせるので、失敗した probe は知らせるはずのものを隠している。理由をコメントに書いた）。
  SKILL.md の状態行の一覧に `CI=head-moved` を足した。実際の `gh` の失敗（認証切れ・レート制限）での確かめは、次に起きたときに行う。
  シナリオテスト: `test-request-gate-review.sh` に 27 件（ポーリングの回数、pending の読み直し、待ち直しのコマンドの範囲〔未登録の Copilot を含む〕、`--copilot-settle 0` で Codex を待つ間の失敗）。
- `review-loop`: `mutate-batch.py`・`mutate-check.sh` の残り（issue #35。PR #34 のレビューの Low 8 件）。
  `mutate-check.sh` は控えの場所を出す行（`the pre-run copy of … is …`）を `--allow-dirty` のときしか出さず、clean なファイルで強制終了（SIGKILL）されると、
  batch は書き戻したと言うだけで作業ディレクトリを案内なしに残していた。clean なファイルでも出すようにした（`--quiet` では出さない。git にも元の版があると書き、`git checkout` は書かない。git が追跡していないファイルは clean の確認を通るが git に版が無いので、`--allow-dirty` と同じ「the only way back」の文言で、`--quiet` でも出す。追跡しているかは名前を文字どおりに照らす〔`GIT_LITERAL_PATHSPECS=1`。pathspec として読むと、追跡していない `[ab].php` が追跡している `a.php` に当たる〕）。
  この行は走らせる前に出すので、batch は ERROR の理由にしない（TERM で止まって復元できた件などで、理由が控えのパスになっていた）。シグナルで死んだ件の理由は `killed by signal 9 (SIGKILL)` と出す。
  復元の後・後始末の前に強制終了されると、ファイルは元のままで控えだけが残り、batch は何も言わなかった。判定を出さずに終わった件では、ファイルが元のままでも控えの行と、
  控えをどうするか（消してよい・比べる・確かめる）を出して続ける。読めない控えを「holds other bytes」と出していたのは「読めない」と分けた。
  Ctrl-C で止めた件は、テストが mode を変えていても「the file is as before」とだけ出していたので、`mutate-check.sh` の RESTORE FAILED の行を理由に添える。
  テストの `cmd | grep -q`（pipefail の下では一致を不一致と読みうる）を here-string に替えた（今の版と 4d0f9d5 で、`ok`・`FAIL` の一覧が前後で同じことを確かめた）。
  SKILL.md の句点と、`mutate-check.sh` のコメント（2 つの行をまとめて「強制終了のとき」と書いていた）も直した。
  シナリオテスト: `test-mutate-batch.sh` に 16 件（clean なファイルの強制終了、TERM の理由、復元の後の強制終了〔`allow_dirty`・clean・控えが変わった・読めない〕、
  書き戻した後の読めない控え、mode を変えたテストへの Ctrl-C、`--verbose` で控えの行が stdout と stderr に 1 回ずつ出ること）、
  `test-mutate-check.sh` に 9 件（clean なファイルの控えの行、`--quiet` のとき、git が追跡していないファイル〔`--quiet` のときとそうでないとき、glob の文字を含む名前〕、stage した場合）。旧版（main）で 13 件落ちる（batch 9 件・check 4 件）。
  旧版で落ちない確認（`--verbose` の 2 回、stage した場合、件ごとに戻す終了コード、判定を出した件を見ないこと）は、外すと落ちることを `mutate-batch.py` で確かめた
- `review-loop`: `mutate-batch.py` の控えの案内の残り（issue #33。PR #32 の review-loop R1 の 11 件）。
  `allow_dirty` の件で `mutate-check.sh` が強制終了（SIGKILL）されると、控えの場所は走らせる前に出す `the pre-run copy of … is …` の行にしか無く、batch はそれを `--verbose` のときしか出さなかった
  （#31 と同じ症状。書き戻せないと `recover it by hand` とだけ出て、未コミットの内容がその控えにしか無いことが分からず、書き戻せたときは作業ディレクトリが案内なしに残った）。
  RESTORE FAILED の行が無いときはこの行を出すようにした。どちらの行も `mutate-check.sh` が書く形のまま照合し、名指しした控えが `pre-run/` の中に実在するときだけ出す（ほかの `mutate-check.sh: ` の行は出さない）。
  書き戻せたときは、消してよい一時ディレクトリ（`pre-run/` の 1 つ上）のパスも出す。控えの中身が書き戻した内容と違うとき（件の始まりにファイルが書き換わった）は、
  その書き換えが控えにしか無いので、消してよいとは言わずに比べるよう伝える。
  `mutate-check.sh` は、バイト列は戻っていて `git diff --quiet` だけが失敗するとき（テストが mode を変えた・変異したファイルを `git add` した）も「copy it back by hand」と出し、作業ディレクトリを残していた。
  控えはファイルと同じ中身なので消し、バイト列は戻っていると出すようにした（exit 2 のまま。`git checkout` は、ステージされた変異を戻してしまうので勧めない）。
  Ctrl-C の後の `stopping after the running entry has restored its file` は、復元に失敗したときも出ていたので `interrupted; no further entry starts.` にした。
  `--verbose` のときに控えの行が 2 回出る件は直していない（stdout をファイルに流しても控えの場所が画面に残るように。理由をコメントに書いた）。
  シナリオテスト: `test-mutate-batch.sh` に 22 件（強制終了で書き戻せる場合・書き戻せない場合・サブディレクトリのファイル・控えを取る直前にファイルが変わった場合、
  実在しない控え・`pre-run/` の外のファイル・別のファイル名や別の末尾の行・無関係な行を出さないこと、控えを調べられないときもトレースバックで落ちないこと、前の件の行を引き継がないこと、行が stderr に出ること）、
  `test-mutate-check.sh` に 2 件（mode だけが変わる場合）。テストで読み取り専用にしていたファイルはディレクトリに替えた（root では書き込めてしまうため）。
  旧版で 13 件落ちる（batch 11 件〔うち 4 件は文言を変えた既存の確認〕と check 2 件）。新しいガード 14 か所は、外すと落ちることを `mutate-batch.py` で確かめた
- `review-loop`: `mutate-batch.py` を通すと、`mutate-check.sh` が復元に失敗して残した控えの場所（RESTORE FAILED の行）が、`--verbose` を付けたときしか出なかった（issue #31。PR #30 の review-loop R1-X1）。
  件の後にファイルが元と違ったときの分岐は自分の控えで書き戻すことだけを扱い、`mutate-check.sh` の出力を見ていなかった。batch も書き戻せないと `recover it by hand` と出るだけで、
  `allow_dirty` の件では未コミットの内容が `mutate-check.sh` の控えにしか無いのに、その場所が出なかった。書き戻せたときは、控えの一時ディレクトリが案内なしに残った。
  その分岐で RESTORE FAILED の行を stderr に出し、書き戻せなければその控えから戻すよう、書き戻せたら控えは消してよいと続けるようにした（行が無いときの文言は変えていない）。
  シナリオテスト: `test-mutate-batch.sh` に 11 件（2 回目の `cp` から失敗する偽の `cp` で書き戻せる場合、テストがファイルを読み取り専用にして書き戻せない場合〔`allow_dirty` の控えが未コミットの内容まで一致すること〕、
  バイト列は戻って `git diff --quiet` だけが失敗する場合、控えが無いときに案内しないこと。旧版で 4 件落ちる）
- `review-loop`: `mutate-check.sh` で復元に失敗すると（RESTORE FAILED、exit 2）、EXIT の trap が控えごと作業ディレクトリを消していた（issue #29。PR #28 の review-loop R1-X1）。
  メッセージは手で戻すよう言い、`--allow-dirty` では控えの場所を「the only way back」と出していたのに、終わった時点で控えはもう無く、未コミットの内容を失った。INT・TERM で止めたときも同じだった。
  作業ディレクトリは復元を確かめられたときだけ消し、確かめられなければ残して、RESTORE FAILED の 1 行に控えの場所を出すようにした（`mutate-batch.py` がこの行を ERROR の理由に読むのは、バイト列は戻って `git diff --quiet` だけが失敗したとき。ファイルが戻っていないときは、上の issue #31 の修正から、止まる前にこの行を出す）。
  INT・TERM の trap の後に EXIT の trap がもう一度呼ぶので、後始末は 1 回だけにし、後始末の間は INT・TERM を無視するようにした（bash 5 では、復元の最中に届いた 2 回目のシグナルで、控えの場所を出す前に終わっていた）。
  シナリオテスト: `test-mutate-check.sh` に 16 件（2 回目の `cp` から失敗する偽の `cp` で、clean なファイル・`--allow-dirty`・dry-run・TERM で止めたとき・復元の最中の 2 回目の TERM と INT。復元できたときと TERM で止めたときに、ファイルが戻り作業ディレクトリが消えること。旧版で 10 件落ちる）
- `review-loop`: `mutate-check.sh` が、`grep -E` で読めない `--expect`・`--failure-line`（`'hides ('` など）を「一致なし」と読んでいた（issue #27。PR #23 の review-loop R1-X1）。
  テストを最後まで走らせてから、狙いのテストが落ちていても NOT CAUGHT BY THE NAMED TEST（exit 1）と出し、`--failure-line` が読めないときは失敗の行を 1 つも拾えなかった。
  `mutate-batch.py` を通すと、その件は NOT CAUGHT と数えられた。2 つのパターンを、判定と同じ `grep -E -e` で控えを取る前に確かめ、読めなければ exit 2 で止まるようにした（`mutate-batch.py` では ERROR になる）。
  シナリオテスト: `test-mutate-check.sh` に 6 件（旧版で 4 件落ちる）、`test-mutate-batch.sh` に 3 件（旧版で 2 件落ちる）
- `review-loop`: `mutate-check.sh` の `--file` が `-` で始まる（`-guard.php`）と、`basename`・`cp` がオプションと読んで失敗し、控えが無いまま変異を当て、復元にも失敗して RESTORE FAILED（exit 2）で終わり、変異したファイルが作業ツリーに残っていた（issue #26。PR #23 の review-loop R1-X2）。
  `mutate-batch.py` は `"file"` をそのまま渡すので同じだった（batch が書き戻して exit 2 で止まった）。ファイルを受け取るコマンド（`basename`・`cp`・`cmp`・`diff`）にすべて `--` を付けた（`cmp` と復元の `cp` は BSD では壊れないが、GNU ではオプションを並べ替えるので壊れる）。
  控えが取れなければ（取った控えがファイルと一致しなければ）、変異を当てる前に exit 2 で止まるようにした。
  あわせて、対象の名前が `out.txt` のとき、控えとテストの出力（作業ディレクトリの `out.txt`）が同じパスになっていたのを直した（控えは `pre-run/` の下に置く）。テストの出力が控えを上書きし、復元がそれをファイルに書いていた。`--allow-dirty` では「byte-identical」「CAUGHT」と出たまま未コミットの変更を失い、付けなければ RESTORE FAILED になった。
  シナリオテスト: `test-mutate-check.sh` に 20 件（`-` で始まるファイルの CAUGHT・復元・`--allow-dirty` の `diff` の経路、控えが取れないときと控えがファイルと一致しないときに変異もテストもしないこと、`out.txt`。旧版で 17 件落ちる）、`test-mutate-batch.sh` に 3 件（旧版で 2 件落ちる）
- `review-loop`: `mutate-check.sh` が、`-` で始まる `--expect`・`--failure-line` を `grep` のオプションと読んでいた（issue #22）。パターンを `-e` なしで渡していたので、`grep` が使い方のエラー（exit 2）で終わり、それが「一致なし」として扱われていた。
  狙いのテストが落ちていても NOT CAUGHT BY THE NAMED TEST（exit 1）と出て、`--only` の NOT CAUGHT CLEANLY と WARNING はほかの失敗を見落とし、
  Go の `--- FAIL:` のような `--failure-line` では失敗の行を 1 つも拾えなかった。このリポジトリの `test-*.sh` の名前（`--only: ...`）で実際に起き、PR #18 の K5 が NOT CAUGHT と出た。
  `mutate-batch.py` は `"expect"`・`"failure_line"` をそのまま渡すので同じだった（スクリプトの修正で直る）。パターンを渡す `grep` にすべて `-e` を付けた。
  シナリオテスト: `test-mutate-check.sh` に 8 件（`-` で始まるテスト名の CAUGHT・WARNING・`--only`、Go 形式の `--failure-line`。旧版で 7 件落ちる）、`test-mutate-batch.sh` に 3 件（旧版で 2 件落ちる）
- `dev-cycle`: `request-gate-review.sh` の GitHub への問い合わせ（probe）の失敗の扱いの残り（issue #11。PR #6 の review-loop の Low 4 件）。
  失敗を 0 と読む `probe_count` をやめ、呼び出し側ごとに扱いを決めた（`probe_raw` は失敗で `F` を返す）。
  出力が数字でも、`gh` が失敗で終わったら失敗とする（HTTP エラーでも `gh` は JSON の本文を stdout に出し、式がそれを 0 にしうる。今は混ぜた stderr の行が jq の解析を壊すので偶然 `F` になっていた。PR #17 の Copilot の指摘）。
  依頼の前に pending の一覧が読めなかったときは「不在」でなく「不明」とし、依頼の後に見えた pending（前回の残りの依頼）を「不在→出現」の確認と取り違えないようにした
  （以前は偽の確認のまま待ちに入った）。ほかで確かめられなければ一覧を読み直し、Copilot が載っていれば既に pending だったときと同じく待ち、載っていなければ exit 2。
  確認の poll と応答の待ちは失敗を「今回は無し」として待ち続けるが、諦める直前の回に失敗があれば、見落としたかもしれないもの（登録された依頼・応答・2 本目の Copilot レビュー）を
  標準エラー出力に出す（exit 2 は `could not be confirmed` と「手で依頼する前に PR を見て、Copilot がレビュー待ちか、`T` 以降に head へのレビューが届いていれば `--wait-only` だけ」の案内。2 ラウンド目以降は前のラウンドでレビューした Copilot が Reviewers に載り続け、同じ HEAD への再依頼では前のラウンドのレビューも残るので、どちらも数えない。TIMEOUT は「`--wait-only` で待ち直す」）。
  失敗の数は最後に答えた probe より後だけを数える（PR #6 の `settle_failed` は 0 に戻らず、問い合わせが回復して 2 本目のレビューを数えた後も「見落としたかもしれない」と出ていた）。
  終了コードと状態行は変えない。SKILL.md の exit 2 の節に `could not be confirmed` のときの手順を足し、スクリプト冒頭の経緯に PR #6 の件を足した。
  シナリオテストを 75 件足し、既存の assert 2 件の文言を書き換えた（旧版で落ちるのは、書き換えた 2 件を含めて 29 件。どれも出力の文言の assert で、終了コードと状態行の assert は旧版でも通る）。
  偽の `gh` に、timeline・issue comments・reactions・GraphQL と REST の pending の一覧を、それぞれ任意の回で失敗させるノブと、失敗を `gh` 自身の HTTP エラーの形（JSON の本文と exit 1）にするノブを足した
- `wc-am-internal-license`: 可変商品の製品に親の商品 ID で mu-plugin を作れてしまい、販売サイトで有効化できなかった。API Manager は注文のライセンスを
  買ったバリエーションの ID で持ち、`product_id` の完全一致で探す（3.8.1。親 ID の `parent_product_id` からたどる処理も最後に `product_id` で絞り直す。
  同梱のクライアントは `product_parent_id` という別の名前で送るので、その処理も働かない）。jp4wc-pro は商品 188 が可変の定期購入（189 = 月間・190 = 年間）で、
  188 で作ったファイルは本番（shop.okatora.co.jp）で「ライセンスリソースが存在しません」と断られた。wp-env のモックは可変商品を再現しないので、
  verify-wp-env.sh では見つからなかった。`generate.py` は、クライアントに親 ID を渡している製品で `--product-id` に同じ値を渡すと止め（exit 2）、
  要約に親 ID を出す。SKILL.md に「可変商品はバリエーションの ID を渡す」と確かめ方を書き、jp4wc-pro の例を 190 にした。
  test-generate.sh に親 ID を断る場面を足した（86 件）。テンプレートは変えていないので、生成物の版は 1.2.2 のまま。
  review-loop で、引用符付きの数字の親 ID（クライアントは `is_numeric()` で受ける）も同じく止め、定数などで読めない親 ID は要約に `not read` と出すようにした。
  可変商品から単純商品に変えて親 ID と同じ ID が正しい商品のために `--allow-parent-id` を足した（エラー文で案内する）。SKILL.md の「止める」は商品 ID が `null` の製品に限ると書き直した。
  test-generate.sh は 102 件（足した 11 件のうち 6 件は直す前の版で落ちる。残りは null の親 ID・リテラルの商品 ID の要約など、元から正しい挙動を固定するもの）
  190 にしても断られた原因は、販売サイトの社内用の定期購入を管理画面で手作りし、親注文が無かったこと。API Manager は定期購入の製品のライセンスを
  親注文（または切り替えの注文）の完了でしか作らない（`wcs_get_subscriptions_for_order()` の既定）。SKILL.md の「販売サイトで準備する」に、
  定期購入の製品はストアで 100% 割引のクーポンを使って買うこと、「ライセンス管理」の見方、`wc-am-api-error-log` の読み方、1 時間の再試行待ちを書いた。
  ストアで買い直した注文でライセンスができ、shop.okatora.co.jp が有効化して 3.3.1 の更新が「更新してください」になった（2026-11-19）
- `wc-am-internal-license`: 名前空間のあるプラグインで、`generate.py` がクライアントの呼び出しを見つけられなかった（「no `new WC_AM_Client_X_Y_Z(` call found」）。
  名前空間の中ではグローバルのクラスを完全修飾名（`new \WC_AM_Client_2_12_2(`）で書くが、探す正規表現が `\` を許していなかった。wcpdf-jp-v1 で見つかった。
  `\` を許し、test-generate.sh に名前空間のプラグインの場面（ソフトウェア名が関数なので `--title` が要ることも）を足した（91 件）。
  SKILL.md の条件の表に、完全修飾名を読むこと、親 ID の検査は数字（整数のリテラルか引用符付きの数字）だけを見ること（可変商品から単純商品に変えた商品は親 ID と同じ ID が正しい。そのときは `--allow-parent-id`）を書き、
  「使っているリポジトリ」に wcpdf-jp-v1 を足した。テンプレートは変えていないので、生成物の版は 1.2.2 のまま。
  wp-env の development に `wp-content/mu-plugins` が無いと `verify-wp-env.sh` が止まることも手順 4 に書いた（作ってから回し、終わったら消す。wcpdf-jp-v1 で 54 件 PASS）。
  手順 3 の PHPCS の除外を、アンカー付きの `/tools/mu-plugins/[^/]+\.php$` に直した（`exclude-pattern` は絶対パスへの正規表現で、アンカーが無いと
  パスに `/tools/mu-plugins/` を含む場所の clone で本体全体の検査が外れる。wcpdf-jp-v1 の review-loop R1-1）。接頭辞を検査する製品向けに
  `PrefixAllGlobals.NonPrefixedClassFound` の除外も書いた。jp4wc-pro の `phpcs.xml` はまだアンカーが無い
- `dev-cycle`: `request-gate-review.sh` が、両 bot の応答を見た後の `--copilot-settle` の待ちの間に GitHub への問い合わせが一時的に失敗すると（`probe_count` は失敗を 0 と読む）、その回を「未応答」に戻し、締め切り（`--timeout`）を過ぎていれば「timed out」・exit 1 で抜けていた（最後の行は `COPILOT=responded` / `CODEX=responded` のまま。jp4wc-pro PR #98 G1: マシンのスリープで待ちが締め切りを越えた後、jq の `Invalid numeric literal` が 4 回続いた）。一度見た応答は保持する。ただし `--copilot-settle` の待ちの間に Copilot の問い合わせが失敗した回があれば、同じ HEAD への 2 本目の Copilot レビューを見落としたかもしれないと標準エラー出力に出す（exit 0・`DONE` は変えない。Step 7 の確認ゲートの前に `gate-threads.sh status` を取り直す手順で拾う。review-loop R1-1）。`probe_count` は失敗を 0 と読むままにし、失敗を見分ける `probe_raw` を足した。シナリオテスト 3 場面（10 件。応答の保持の 7 件と警告の 2 件は旧版で落ちる）
- `release-bump`: `check` が readme.txt の各セクションの語数を見ていなかった。WordPress.org は changelog と FAQ を 5,000 語、それ以外のセクションを
  2,500 語で切って表示し、コミッターだけに見える取り込み警告を出す。Japanized for WooCommerce 3.1.0 は changelog が 5,822 語あり、公開後に
  "The Changelog section is too long and was truncated." の警告が出た。2.9.10 の途中から後ろと「Earlier versions」のリンクは表示されなかった。
  プラグインページは Stable tag の readme から作られるので、気づいたときには次のタグまで直せない。
  `check` の手順 2b で readme パーサー（`plugin-directory/readme/class-parser.php` の `trim_length()`）と同じ数え方で語数を数えるようにした。
  見出しは `==` か `##`（`###` は除く）、別名（`frequently_asked_questions` → faq など）、知らない見出しは Description に足す、Upgrade Notice は無制限。
  上限の 90%（changelog なら 4,500 語）を超えると `WARN … near`、上限を超えると `WARN … past` を出す。5,000 語ちょうどは切られず 5,001 語から
  切られることを、パーサーと同じ `preg_split` で確かめた。3.1.0 の readme で 5,822 語（Python で数えた値と一致）、mawk でも同じ値になる。
  シナリオテスト 136 → 145 件。追加したテストのうち肯定の 8 件は、修正前のスクリプトで落ちることを確かめた
  （残る 1 件「Upgrade Notice は数えない」は、何も出ないことを確かめる否定のテスト）。
  背景: Japanized for WooCommerce 3.1.0 の公開後の警告（ユーザー指示 2026-11-16）
- `release-bump`: プラグインのディレクトリの下にある別のプラグインを、自分のコードとして数えていた。Japanized for WooCommerce 3.1.0 の `check` で、
  同じリポジトリのサーバー側のプラグイン `plugins/artws-security-hub/`（Text Domain `artws-security-hub`、配布物に入らない）の翻訳呼び出しが
  「POT を作り直した後に翻訳呼び出しを変えたコミットがある: 6ce0104」の WARN になり、それだけを変えた PR #332 が「changelog に載っていない」の MISSING に
  なった（`--skip 332` で通した）。`Plugin Name:` ヘッダーと自分と違う `Text Domain:` を持つ PHP があるディレクトリを別のプラグインとし、POT の判定・
  PR の分類（それだけを変えた PR は `outside`）・版数の書き換えの対象から外す（版数がたまたま同じでも、その `define( '..._VERSION' )` を書き換えない）。
  `Text Domain:` が同じか無い入れ子（同梱の mu-plugin のひな形など）は、自分の POT に入りうるので今までどおり数える。シナリオテストを 5 件足した（136 件）。
  直す前のスクリプトでは 5 件とも落ちることを確かめた
- `dev-cycle`: `request-gate-review.sh` が push の直後に PR の head を読むと、GitHub がまだ push を反映しておらず前のコミットが返ることがある。
  `--ci-only` はその前のコミットの green を見てから head を読み直し、`CI=head-moved` の exit 3 で止まっていた（jp4wc-pro PR #86、2026-11-14。
  最後の記録用コミット 4fdd17b の push の直後に 1292ad7 を読んだ。やり直しで通った）。bot の待ちでも、前のコミットへのレビューを探すことになる。
  チェックアウトが PR のブランチにいて、HEAD が push 済み（upstream と一致）で、PR の head がその祖先のときだけ、最大 60 秒（5 秒ごと）PR が
  追いつくのを待ってから始める。未 push のコミットがある・別のブランチにいる・PR の head がローカルに無い・すでに一致しているときは待たない
  （一致しているときは PR のブランチ名も問い合わせない）。60 秒で追いつかなければ、upstream が PR につながっていない可能性として stderr に出し、
  PR の head のまま進む（従来どおり）。シナリオテスト 203 → 226 件（一時リポジトリで 6 場面）。修正前は遅れの場面で `CI=head-moved` になり 8 件が
  落ちることを確かめ、待つ条件 4 つ・追いついた head の採用・`break`・上限の 7 か所を壊すと名指しのテストが落ちることを `mutate-check.sh` で
  確かめた。SKILL.md の Step 6 にも追記（ユーザー指示）。
- `release-bump`: `check` の翻訳呼び出しの数え方が、`__(` で行が終わる呼び出しを見落としていた。prettier は長い文字列を次の行に置くので、
  JS だけで文字列を足した PR では「.pot が変わっていない」の WARN が出なかった（Japanized-for-WooCommerce PR #330 の 2 件。この PR は自分で `.pot` を
  更新していたので実害は無かった）。`__(` の直後が行末でも呼び出しと数える。シナリオテストに単体・モノレポの 2 件を足し（131 件）、修正前は
  その 2 件だけが落ちることを確かめた。
- `dev-cycle`: `request-gate-review.sh` の `CI=none`(run も check も現れない)で PR の `mergeable` を見て、`CONFLICTING` なら衝突だと出すようにした。
  GitHub は base と衝突している PR に `pull_request` の workflow を走らせない。epsilon-for-woocommerce PR #19 では最後の記録用コミットの
  `CI=none` を `paths-ignore` のせいと読み、衝突に気づかないままマージ可能と報告した(同じ PR の docs だけのコミットには CI が走っていた)。
  シナリオテストを追加、SKILL.md の Step 6 にも追記(ユーザー指示)。
- `wporg-screenshots`: wp-env 11.17 で `capture.sh` が `wp-env install path is empty` で止まっていた。wp-env 11 は `install-path` コマンドを
  無くし（使い方を stderr に出して終了コード 0）、インストール先は `wp-env status` の `install path:` の行に出す。`install-path` が絶対パスを
  返さないときは `wp-env status --json` の `installPath` から読むようにした（テキストの行より書式の変化に強い。saai-signal-mail の
  `bin/phpunit-mysql8.sh` と同じ読み方。どちらも名指ししなければ従来どおり止まる）。シナリオテスト 53 → 55 件（`--json` から読む・
  どちらにも無いと止まる。前者は `installPath` の読み取りを壊すと落ちることを確かめた）。saai-signal-mail PR-28 の撮影で発覚。
- `wporg-screenshots`: ブロックエディタの画面（`post.php?…&action=edit`）が `page.waitForLoadState: Timeout 30000ms exceeded` で撮れなかった。
  エディタの権限確認の OPTIONS（`/wp/v2/settings` ほか）が Playwright では完了せず、`networkidle` に届かない（サーバーは即答している）。
  ショットに任意の `settle_ms`（0〜60000）を足し、指定したショットは `networkidle` の代わりに `wait_for` の後でその時間だけ待つ。
  `config.cjs` が整数かを検査する。シナリオテスト 55 → 57 件。saai-signal-mail PR-28 の撮影で発覚。
- `review-loop`: `snapshot.sh diff R1 R2 -- <パス>` が何も出さなかった。オプションと `--` 以降をまとめて 2 つのコミットの前に
  渡していたので、`git diff -- <パス> R1 R2` になり、R1・R2 もパスとして読まれていた。オプションは 2 つのコミットの前、`--` からは
  後ろに渡すようにした（shinobiashi-ai PR #29 の review-loop で、R2 の差分をパスで絞ろうとして空振りした）。シナリオテスト 32 → 35 件
  （3 件は修正前に落ちることを確かめた。macOS の bash 3.2 でも通る）
- `release-bump`: 版の見出しを readme.txt の `== Changelog ==` の中だけで探すようにした。bump の前に `== Upgrade Notice ==` へ
  `= 3.0.0 =` を書いておいた JP4WC 3.0.0 で、`bump` が「changelog の見出しが既にある」と止まり、しかもその判定が版数の書き換えの
  後にあったので、版数だけ書き換えた状態が残った。同じ取り違えで、changelog の見出しが無くても `check` は `OK heading`、`tag` は
  前提検査を通していた（Release の本文が空になる。デプロイ workflow の awk は最初の `= x.y.z ` から読むので、Upgrade Notice が
  changelog より後ろにある限り本文には混ざらない）。`add-entries` も、changelog に見出しが無いと Upgrade Notice の下へ書いた。
  `bump` は見出しの重複を版数の書き換えより前に確かめる。シナリオテストに 7 件（新しい版の Upgrade Notice がある readme）を足し、
  直す前のスクリプトでは 7 件とも落ちることを確かめた（129 件）
- `wc-email-editor`: saai-signal-mail の SPIKE-1 / PR-17（2026-10-24、PHP 2.19.0 / JS 2.5.1、WooCommerce 10.0.6 / 11.2.1 で
  本体のブロックメールエディタ on / off）の実測に合わせて直した。§5 の共存ルールは、本体のフィーチャーフラグで判定する案をやめ、
  `init` 9 にフックテーブル（プレフィックス無しの `Bootstrap`、他プラグインのプレフィックス版）と
  `woocommerce_email_editor_initialized` の回数で決める「1 リクエスト 1 エンジン」に置き換えた（2 つ起動すると重複登録ではなく
  `init` の TypeError。名前を特定できないコピーは使わず通知。本体のコピーの互換はクラス名ではなくコンテナのインスタンスで判定し、
  WC 10.0.6 は `Assets_Manager` が無く非互換）。§3 のテスト送信: `displaySendEmailButton: false` が隠すのはヘッダーのボタンだけで、
  Preview メニューの「Send a test email」は無条件に描かれるので、`SendPreview` をビルド時に差し替え、REST を優先度 10 で拒否する形に。
  build-config: `requestToExternal` が同梱すべき 3 パッケージに `undefined`（既定の外部化に落ちる）を返していた誤りを `false` に、
  `requestToHandle` も同様。スタイルのソースを `style.scss` にしない・パッケージの CSS は相対パスで読む、make-pot の 2 段目
  （`--include` + `--merge`）、`--no-dev` で原本が `vendor/` に戻る件の配布スクリプトの検査（版の照合、classmap、
  `autoload_aliases.php`）を追加。integration-recipe: アダプター（`decide()` / `usable()` / `get()` / `cls()`）、`replace_editor` が
  3 回適用される件のゲート、post-new.php の判定、フォールバックの直接登録、プレビュー送信の拒否。rendering-and-personalization:
  動いているコピーのクラスで差し込みタグを登録する（本体のコピーが動いているときプレフィックス版の型宣言は TypeError になる、
  という推論。PR-18 で確かめる）。PHPUnit で本体エディタ on のとき WC がテストのトランザクションを `COMMIT` する件と、その回避も追加。
  背景: CLAUDE.md §9-5 / ADR-0010 と §5 が矛盾していた（post-merge、ユーザー指示）。
- `wc-am-internal-license`: テンプレート 1.2.2（クラス `AW_WC_AM_Internal_License_1_2_2`）。jp4wc-pro PR #19 の 3 回目の Codex の指摘（P2）を直した。
  同梱のクライアント（wc-am-client.php 2.12.2）は、ステージングと見たホスト（`.test`・`.local`・`.dev`、`*.wpengine.com`、`staging.` など）で
  `sslverify` を `false` にする。`send_client_request()` はその引数のまま本物のキーを入れて送り直していたので、そうしたサイトでは販売サイトの
  証明書を確かめずにキーを送っていた。送り直す要求は `sslverify` を必ず `true` にする（mu-plugin 自身の有効化・状態確認は、もともと既定の検証が
  かかる）。`verify-wp-env.sh` の S1 に、検証を切ったクライアントの要求が検証をオンにして届くことを足し（54 件 pass）、モックのログに
  `sslverify` を足した。その 1 行を外す変異で、足した確認だけが落ちることを `mutate-check.sh --only` で確かめた
- `wc-am-internal-license`: テンプレート 1.2.1（クラス `AW_WC_AM_Internal_License_1_2_1`）。jp4wc-pro PR #19 の 2 回目の Codex の指摘（P2）を直した。
  生成したファイルはどれもクライアントに同じ代わりの値を渡すのに、`send_client_request()` はホストだけで要求を見ていた。同じ販売サイトの
  2 つの製品にそれぞれ置くと、先に読み込まれた方が他方の `status`・`update` の要求を自分のキーで送る。捕まえるのは、ホストとパスが API の
  URL と同じ（末尾のスラッシュの有無は問わない。クライアントは URL を渡されたまま使う）で、`product_id` がこのファイルの商品 ID の要求だけにした。
  `verify-wp-env.sh` の S1 に、クライアントと同じ形の「別の商品 ID」「同じホストの別のパス」の要求が代わりの値のままモックに届くことを
  足した（53 件 pass）。それぞれの条件を外す変異で、対応する確認だけが落ちることを `mutate-check.sh --only` で確かめた。1.2.0 の
  ファイルが 1 つでも残っていると、そのファイルが他の製品の要求を取るので、同じ販売サイトの製品を 2 つ以上入れているサイトでは全部 1.2.1 で生成し直す
- `wc-am-internal-license`: テンプレート 1.2.0（クラス `AW_WC_AM_Internal_License_1_2_0`）。jp4wc-pro PR #19 の Codex の指摘（P2）を直した。
  同梱のクライアントは `status`・`update`・`plugininformation` の要求で、キーを URL のクエリ文字列に入れる。社内のキーは管理先のサイトで
  共有するので、デバッグ用のプラグイン（Query Monitor の HTTP の一覧など）・プロキシ・アクセスログに残ると、設定画面を閉じてキーを
  見せない作りが崩れる。クライアントには代わりの値（`internal-license-mu-plugin`）を渡し、`pre_http_request`（優先度 1）でその要求を
  捕まえて、本物のキーを POST の本文に載せ、転送しない設定で送り直す。URL に残るのは代わりの値だけで、捕まえ損ねても販売サイトには
  代わりの値しか届かない（失敗するだけ）。`pre_http_request` の中で書き換えるだけでは、後の優先度で URL を記録するツールに元の URL が
  残るため、この形にした。モックは前のフィルターが答えた要求を数えないようにし、クライアントの要求を `product_parent_id` で見分ける。
  `verify-wp-env.sh` の S1 に、クライアントの要求が本物のキーを本文に載せて届くこと・URL にキーのある要求が無いことを足した（51 件 pass）。
  代わりの値をやめる・転送を許す・送り直しのフィルターを外す変異で、足した確認が落ちることを `mutate-check.sh` で確かめた
  （ユーザー指示）
- `wc-am-internal-license`: テンプレート 1.1.0（クラス `AW_WC_AM_Internal_License_1_1_0`）。jp4wc-pro PR #19 の Copilot の指摘 4 件を直した
  （いずれもセルフレビューで Low として backlog にしていたもの）。メッセージの無い `WP_Error` やタグだけの理由が空文字になり、有効化の成功と
  取り違えていた（`clean()` は空を返さない）。再試行の transient が失敗した設定と結び付いておらず、キーを直しても最大 1 時間試さなかった
  （transient に設定の HMAC を持たせる）。日次の `status` が通信の失敗・200 以外・JSON でないときも「有効化が消えた」と見なし、有効化し直して
  最大 45 秒待たせていた（`is_active()` を三値にし、取れないときは有効化を残して 1 時間後に聞き直す）。マルチサイトでは何もしないと書きながら
  ガードが無かった（`boot()` に `is_multisite()`）。モックに 2 本目のキーと `empty_error`・`status_down` を足し、`verify-wp-env.sh` に
  S9（失敗の直後にキーを変える）・S10（空の `WP_Error`）・S11（日次の確認が 503）を足した（jp4wc-pro で 49 件 pass）。直した 3 か所
  （T1・T3・T4）は、戻すとそれぞれ S10・S9・S11 だけが落ちることを `mutate-check.sh --only` で確かめた。マルチサイトは wp-env で
  確かめられないので test-generate.sh が文字列で見る（82 件）。翻訳関数を通していない文言（同じく Copilot の指摘）は、社内用で配布物に入らず
  テンプレートが製品をまたいで共通なので、翻訳しない判断を SKILL.md の「限界・注意」に書いた（ユーザー指示）
- `release-bump`: `detect` の判定漏れ 3 種と、`check` の POT 判定の誤りを直した。jp4wc-pro 3.2.0 の bump（PR #13）で
  CLAUDE.md の「現バージョン: x.y.z」、`new WC_AM_Client_2_12_2( __FILE__, null, 188, 'x.y.z', ... )` の版数引数、メインクラスの
  docblock `@version x.y.z` が MENTION（または一覧外）になり、手で書き換えた。`@version` は Copilot の指摘で気づいて直したが、
  その修正は PR のマージ後に push したため取り込まれず、追補 PR #14 が要った。
  CLAUDE.md は `バージョン:` / `バージョン：` の宣言行も CARRIER にした。`WC_AM_Client*(` の呼び出し行では、
  引用符で囲んだ版数を CARRIER にした。`@version` は、同じ PHP ファイルに別の CARRIER（プラグインヘッダー、
  `$version`、`VERSION` 定数）があるときだけ CARRIER にした。それ以外のファイルの `@version` は、クラス自身の版数が
  たまたま同じなだけなので、これまでどおり一覧に出さない。
  `check` の POT 判定は `<remote>/<default>` を見ていたため、release ブランチで POT を作り直しても
  「no .pot change」と警告していた。HEAD で判定するようにし、作り直したコミットの後に翻訳呼び出しを変えたコミットが
  なければ `OK`、あればその sha を `WARN` に並べる。手元の 31 リポジトリで修正前後の `detect` を比べ、変わったのは
  jp4wc-pro の 3 行、wc4jp-gmo-pg（2 チェックアウト）の `WC_AM_Client` 行、Paygent の `class-wc-gateway-paygent.php`
  の `@version`（毎リリース一緒に上げてきた行）だけだった。シナリオテスト 87 件（新しい 10 件は修正前のスクリプトで失敗）。
- drift の再同期（`dev-cycle`）: 2026-10-12 に installed 側（`~/.claude/skills/`）だけを直接編集していた変更をソースへ
  取り込んだ（`install.sh --check` で検出。下の 2026-09-22〜24 の再同期と同じ事故）。ソースにしか無い変更は無く、
  installed 側はソースに次の修正を足したものだった。
  - `request-gate-review.sh --wait-ci` が head の sha の workflow run（`gh api repos/…/actions/runs?head_sha=`）を待つ。
    push の登録直後から queued として見えるので、ランナー待ちを「CI が始まっていない」と読まない（saai-signal-mail PR #8 で
    20 分の queued を `gh pr checks` の「no checks」で取り逃した）。run の無い repo だけ `gh pr checks` に切り替える。
    `--ci-timeout` の既定を 480 秒から 2,700 秒にした。失敗した run のジョブ名と `gh run rerun <id> --failed` を出す。
    待っている間に head が動いたら `CI=head-moved` の exit 3 にした
  - `gate-round.sh publish` が、PR の head が push に追いつくのを最長 60 秒待つ（saai-signal-mail PR #2 で、push 直後の
    publish が 3 回とも「local HEAD is not the PR head」で拒まれた）
  - SKILL.md の Step 6 / 7 の timeout（`--wait-ci` 込みで 5400000ms）と説明を更新した
  - テストはソース上で test-request-gate-review 133 件、test-gate-round 52 件がすべて pass した
- `woo-marketplace-submission` / `woo-marketplace-extension`: `changelog.txt` の例の見出しが WordPress.org の readme.txt 風
  （`= 1.0.0 - 2026-06-01 =`）になっていた。WooCommerce.com の公式書式は `YYYY-MM-DD - version x.y.z`（日付が先）で、
  書式違いは「The `changelog.txt` file provided does not match the expected format」としてアップロード拒否の理由になる。
  saai-knowledge PR #75（有料版の申請前準備）で例をそのまま写した changelog と検証スクリプトを作り、PR 前レビューで発覚した。
  両スキルの例を公式書式に直し、公式ページへのリンクと、公式に列挙されているエントリタイプ（`Added` / `Fixed` / `Changed` /
  `Remove` などの別名を含む）を追記した。
- `dev-cycle`: `gate-round.sh push` が、PR がマージ済み・クローズ済みのブランチにもそのまま push していた。マージの後に
  push したコミットは base に届かず取り残される（Japanized-for-WooCommerce PR #222 で、マージの 2 分後に push した記録用
  コミットを main へ cherry-pick し直した）。push の前に `gh pr list --head <branch> --state all` で PR を引き、PR があって
  開いているものが 1 つも無ければ拒否する（`--allow-closed-pr` で上書き）。PR がまだ無い初回 push は通し、`gh` が答えられない
  時は警告して続行する。あわせて `help` の表示を、行番号の決め打ちからヘッダーコメントの終わりまでに変えた。
  シナリオテストを 32 → 46 件に（マージ済み・クローズ済みで拒否、dry-run でも拒否、同名ブランチの新しい PR が開いていれば通す、
  `gh` の失敗で続行、`--allow-closed-pr`、help の範囲）。
- `dev-cycle`: `request-gate-review.sh` が Codex の「Codex Review Summary」コメント（`<!-- codex-pull-request-review-summary -->`）を
  応答と数え、PR で最初の依頼のときに Codex が実行中（🔄 Running）のまま `CODEX=responded` を返していた。要約コメントは PR ごとに
  1 件の状態表示で、本当の応答（レビュー・「指摘なし」のコメント）の数秒後に ✅ Completed へ書き換えられる。応答の数から外し、
  待ちの各行に `codex-summary=<状態>@<sha>` を出し、時間切れの時は「まだ実行中なので `--wait-only` で待ち直す」か「Completed なのに
  応答が見つからない」かを伝える。あわせて、Codex が説明している「指摘なし」の印である PR 本文への 👍（`T` 以降）を応答に数える。
  シナリオテストを 94 → 107 件に（Running のまま時間切れ、Running の後にレビュー、Completed だけ、別コミットの要約、👍 の新旧）。
  saai-pi4t の PR #5・#6 で発生（要約コメントの編集履歴で Running の実際の文面を確認）。
- `dev-env`: `verify-ports.sh` が @wordpress/env 11.16.0 の環境で必ず「no running WordPress container … (instance '?')」で
  FAIL していた。11.16.0 には `wp-env install-path` が無く（何も出力せず exit 0）、インスタンス名を引けなかったため。
  `install-path` が空なら `wp-env status --json` の `installPath` から引く。シナリオテストを 40 → 47 件に（status からの解決、
  どちらも空、JSON でない出力）。jp4wc-pro の wp-env 再構築（PR #5）で発見し、実機の 11.16.0 で FAIL 無しを確認。
- `dev-env`: `test-ports.sh` の assign のシナリオが、実機で待ち受け中のポートに左右されていた（スロット 11 の wp-env を
  起動していると「10110 is used by squatter」ではなく「listening now (com.docker.backend)」になり 1 件失敗する）。
  assign の 3 回の実行に空の `DEV_ENV_LSOF_OUTPUT` を渡して、実機の状態から切り離した。
- `dev-env`: `ports.js check` が Docker Desktop の待ち受け（`com.docker.backend`）を「コンテナ以外のプロセス」と誤って
  WARN にしていた。`lsof` は既定でコマンド名を 9 文字（`com.docke`）に切り詰めるため、`docker` の一致判定に掛からなかった。
  `lsof +c 0` で全体を取り、判定も `docke` で行う。4 リポジトリを同時に起動した実機の照合で発見。
  テスト用に `DEV_ENV_LSOF_OUTPUT`（lsof 出力のファイル）で実コマンドを差し替えられるようにし、シナリオを 59 → 64 件に。
- `review-loop`: `mutate-check.sh` が Jest のファイル単位の要約行 `FAIL <パス>` を失敗したテストの見出しとして数えていたため、
  狙ったテストだけが落ちても `--only` が「NOT CAUGHT CLEANLY」と誤判定していた。`FAIL` の行はテスト名を含む Vitest 形式
  （`FAIL  file > suite > name`）だけを数える。シナリオテストに実際の Jest の出力形式と Vitest の他テスト失敗を追加（55 → 60 件）。
  背景: cart-bridge-jp PR #87 の Jest 導入時に、`--only` を外して失敗一覧を目で確かめる回避をしていた。
- 配置側（`~/.claude/skills/`）にだけあった 2026-09-24 の編集を元本に取り込んだ（`install.sh` の `rsync --delete` で消えないように）:
  - `dev-cycle`: 初回 push も `gate-round.sh push` で行い、出力の `T` を `--since` に使う。`git log --date=format:` で `T` を作ると
    コミットのタイムゾーンのまま `Z` が付き、JST では 9 時間先になって `gate-threads.sh list/status` が 0 件を返すため
  - `fix-copilot-review`: Copilot の新形式の本文（`<!-- ccr-overview-v2 -->`）に対応。スレッドの無い新規指摘の
    `Previously missed (N)` を本文指摘として評価し、`gate-threads.sh` の `has_findings` に数える。承認系の見出しの下でも入りうる。
    `bodies` はパスに混ざるゼロ幅スペース（U+200B）を除く
  - `post-merge`: ローカルの default に未 push のコミットがあり origin が先へ進んだ時の扱い（内容が origin に含まれていれば
    `git pull --rebase`、含まれなければ確認）と、蒸留を default へ直接コミットしたら次の作業ブランチを切る前に push すること
- `review-loop`: `mutate-check.sh --expect` が Vitest / Jest の失敗見出し（`× name`・`FAIL  file > … > name`・
  `✕ name`・`● Suite › name`）を読めず、捕捉できていても「NOT CAUGHT BY THE NAMED TEST」になっていた（既定は PHPUnit の
  `1) Name` だけだった）。既定の `--failure-line` に加え、シナリオテストを 22 → 27 件に（ロケール C でも通る）。
  jp4wc-rakusync P1-S11（PR #23）で 3 回手で確かめ直した。あわせてテストの `cd` に `|| exit 2`（shellcheck SC2164）
- `dev-cycle`: `scripts/request-gate-review.sh` の Copilot 依頼が登録されない問題。REST の `reviewers[]=Copilot`
  （GitHub が文書化していない値）が 2026-09-21 頃から 201 を返しながら 6 回に 1 回程度しか登録されず
  （jp4wc-rakusync PR #4〜#11。timeline に `review_requested` が出ず、pending にもならず、レビューも来ない。
  同じ PR への Web UI からの依頼は毎回登録された）、未登録のまま 15 分待って exit 2 になっていた。依頼を文書化された
  `gh pr edit <N> --add-reviewer @copilot`（gh 2.88+。Web UI と同じ GraphQL mutation）→ REST
  `copilot-pull-request-reviewer[bot]` の順に改め、登録確認（GraphQL `reviewRequests` と REST `requested_reviewers` の
  pending 一覧・timeline イベント・現 HEAD へのレビュー）を方法ごとに 90 秒、最初の依頼から合計 5 分まで行ってから
  exit 2 にする。2026-09-23 に installed 側で「登録確認は診断のみで待ちを止めない」に変えた版は omotegae-project の
  記録（登録確認が通らないのにレビューが届く）を根拠にしていたが、その PR の timeline には依頼イベントがあり、
  遅かったのは確認手段（60 秒の pending 一覧・数分遅れる timeline）だった。`--wait-only`（UI からの手動依頼の後や
  TIMEOUT 後に待つだけ）、bot ごとの状態行 `COPILOT=` / `CODEX=`（同時依頼で片方だけ応答した時に見分ける）、
  `@codex review` の投稿失敗時の再試行 1 回と「投稿できなければ待たない」を追加。偽の `gh` / `sleep` で
  64 ケースを確認する `scripts/test-request-gate-review.sh` を同梱。SKILL.md の Step 6・順番実行・
  「人間に確認する条件」を更新（exit 2 の選択肢の先頭は「ユーザーが UI から依頼 → `--wait-only` で待つ」）。
  使い捨ての jp4wc-rakusync PR #12 で検証: `gh pr edit` の依頼が 0 秒で pending 一覧に現れ、timeline にも即時に
  `review_requested` が残り、2 分後にレビューが届いて exit 0
- drift の再同期: 2026-09-22〜24 に installed 側（`~/.claude/skills/`）だけを直接編集していた 3 スキルをソースへ
  取り込んだ（`install.sh --check` で検出。`review-loop`・`post-merge` に続く同じ事故）。`dev-cycle`（SKILL.md・
  request-gate-review.sh。上の修正の土台）、`fix-copilot-review`（`gate-threads.sh bodies` が File summaries 表の
  セルに `**Moderate (1 vote):**` 等の重大度付きで書かれた指摘を落とさない。表セルにしか指摘が無い回があった）、
  `wp-org-release`（1.1.0: 審査への応答手順 Step 2b と、提出フォームの説明の無い "Additional Information" 欄の正体
  〔`class-upload-handler.php` で監査ログに残る Upload Comment。通知は飛ばない〕）
- `review-loop`: ソース側に反映されていなかった「R1/R2 で独立サブエージェントを併用する」手順を
  取り込み、`~/.claude/skills/review-loop/SKILL.md`（installed）と再同期。installed 側が
  2026-09-12 頃に直接手編集されソースより進んでいたため、`install.sh` を実行すると
  この手順が失われる drift 状態になっていた（`install.sh --check` で検出）
- `woo-marketplace-extension`: 「メニュー配置」節が「WooCommerce サブメニュー」と「WooCommerce
  Settings タブ」のどちらも単に "OK" とだけ示しており、**設定画面は Settings タブに置かなければ
  ならず、サブメニューは設定を伴わないデータ管理画面専用**という公式 UX Guidelines の区別を
  読み手に伝えられていなかった（実プラグインの実装で見落とし、審査前に手動で発覚）。設定画面用の
  例を `WC_Settings_Page` + `woocommerce_get_settings_pages`（現行 API。旧来の
  `woocommerce_settings_tabs_array` だけの例はタブ表示のみで保存処理が無いため非推奨として残した）
  に差し替え、NG 例と「やってはいけないこと」の1行を追加。あわせて、`WC_Settings_Page` は
  WooCommerce が `WC_Admin_Settings::get_settings_pages()` の中（呼ばれるのは `admin_init` /
  `rest_api_init` / 設定画面の `load-*` フックなど、いずれも `plugins_loaded` より後。WC 11.1 のソースで
  確認）でしか `include_once` しないため `plugins_loaded` 等の早い
  タイミングで直接 `new` すると本番でも fatal する落とし穴（DI コンテナのシングルトン解決で踏みやすい）
  と、その回避策（`woocommerce_get_settings_pages` フィルタのコールバック本体の中で初めて `new` する）
  を明記した

### Changed
- `post-merge`: 手順 1 に、変更がデフォルトブランチに届いたかを確かめる手順を追加（`baseRefName` も読み、`git merge-base --is-ancestor <mergeCommit.oid> origin/<default>` で見る）。
  別の PR のブランチに積んだ PR は、`MERGED` でも下のブランチに入っただけのことがある。届いていなければ PR の作り直しを提案し、届くまで両方のブランチを消さない。
  背景: wcpdf-jp-v2 の PR #43（`Tested up to` の更新）が、下の PR #42 が `main` に入った 17 秒後に #42 のブランチへマージされ、`main` に届いていなかった（post-merge の手順 6 で提案 → ユーザー指示で実装）。
- `wc-am-internal-license`: 「限界・注意」の、販売サイトの API Manager が POST の本文の値を読むかを「本物の販売サイトでは未実測」としていた記述を、確かめた結果に直した。
  2026-11-19 に jp4wc-pro（shop.okatora.co.jp）で本文の値の `activate` が通っていたのに書き直していなかった。2026-12-05 に wcpdf-jp-v2 のデモサイト（テンプレート 1.2.2・商品 10566）で、
  wc4jp-pro.work が本文の値で有効化し、送り直した `update` での更新のテストも通った（送り直す要求の URL に残るのは `wc-api` だけ）。`status`・`plugininformation` は個別には確かめていないと書いた。
  「使っているリポジトリ」の wcpdf-jp-v2 の行に、0 円の注文と、定数をキーのファイルで渡した形で有効化と更新が通ったことを足した。テンプレートは変えていない
- `dev-cycle`: `wp-visual-diff`・`wc-studio-prod-copy` を組み込んだ。プロジェクト設定の表に「見た目の確認」（比べるページ・画面幅・ローカルの URL）と
  「ローカルのデータ」（本番の複製か）を足し、Step 0 でローカルが本番の複製なら安全策と決済のテストモードを確かめ（無効なら止まる）、
  Step 2 で表示に関わる変更なら commit の後に変更前後を比べる（exit 2 は前提の誤りとして測り直す。結果は状態ファイルと PR 本文に書く）。
  ゲートラウンドの修正が表示に関わるときもやり直し、最終報告の「品質ゲート」に「見た目」の行を足した。
  背景: okatora-shop の PR #9 で、見た目の確認を手順に沿わず手で行い、404 ページや画像の読めないページを比べていた（ユーザー指示で組み込み）
- `wc-am-internal-license`: 「使っているリポジトリ」に wcpdf-jp-v2（商品 10566）を足した。クライアントに親 ID を定数（`LICENSE_PRODUCT_ID` = 10564）で渡す製品で、
  10564 が可変商品の親（バリエーション 10565・10566）だったので、issue に書いた 10564 のままだと販売サイトで断られるところだった（generate.py は定数の親 ID を読まないので止めない）。
  販売サイトの公開の Store API（`wp-json/wc/store/v1/products/<ID>` の `type`・`variations`）で確かめられることを表に書いた。テンプレートは変えていない（1.2.2）。
  verify-wp-env.sh は v2 だけで 54 件、v1 の生成物と同じ `mu-plugins/` に置いた回でも PASS（同じ版のクラスは名前の順で v1 のファイルが定義する。
  v1 は wp-env に入れていないので v1 のインスタンスは何もせず、2 つが同時に有効化する形は確かめていない）
- `dev-cycle`: GitHub Actions も `docs/` も無いリポジトリ（スキル集・個人用ツール）でも同じ流れで回せるようにした。Step 0 で「CI の有無」と
  「記録ディレクトリ」を決める（CLAUDE.md の記載が優先）。CI の有無はリポジトリ自身の workflow（`.github/workflows/` の下）の数で判定し、
  直近にマージされた PR に check があれば「あり」に戻す（`total_count` は使わない。Copilot のコードレビューは一度動くと dynamic な workflow として
  数に入る）。CI なしなら Step 5 を飛ばし、Step 6 と順番実行で `--wait-ci` を付けず、品質チェックを品質ゲートとして報告する。`docs/` が無ければ
  記録（`dev-cycle.md`・`G*.md`・`final-report.md`・backlog）を `.git/dev-cycle/<ブランチ>/`（実体は `git rev-parse --path-format=absolute --git-common-dir` の下。linked worktree でも同じ場所）に置く（追跡されず、セッションをまたいで残るので
  `resume` が効く。baseline はブランチをまたいで使うので `.git/dev-cycle/review-baseline.md`）。記録用 `docs:` コミットはせず、最終報告と `fix` の結果は
  PR へのコメントで、backlog は PR 本文で残す（bot は `.git/` を読めない）。修正も push も無かったラウンドの後は HEAD が変わらないので、同じ HEAD への
  再依頼の直前に `T` を取り直す。`request-gate-review.sh` は、(1) 応答と数えるレビューを `T` 以降に提出されたものに絞り（同じ HEAD への再依頼で、
  前のラウンドのレビューを応答と数えない）、(2) CI の run から dynamic な run（Copilot のコードレビューなど）を除き（CI の無いリポジトリで
  Copilot の run を「CI passed」と読まない）、(3) `CI=none` で止まったときにリポジトリ自身の workflow が無ければ `--wait-ci` を外すよう案内する。
  テスト 186 → 203 件。新しい判定を確かめる 7 件は、修正前のスクリプトで落ちる。残りの 10 件は、次の 3 点を固定する。push の後・スクリプトの起動前に
  届いたレビューを取りこぼさないこと、workflows API のエラーを「workflow が無い」と読まないこと、workflow のあるリポジトリで「CI なし」と
  案内しないこと（とその補助のアサーション）。PR 前のセルフレビュー（独立エージェント）で、`total_count` の判定と
  同じ HEAD への再依頼の 2 件（High）と、`docs/` 前提が残った箇所などを直した。背景: claude-skills PR #2 で、CI 待ちを飛ばすことと記録の
  置き場所を毎回手で判断した（ユーザー指示）
- `review-loop`: 記録の置き場所を「プロジェクト設定の読み取り」に足した。`dev-cycle` から渡された場所、無ければ `docs/` の有無で
  `docs/reviews/<ブランチ>/` か `.git/dev-cycle/<ブランチ>/`（baseline は `.git/dev-cycle/review-baseline.md`）を使う。`docs/` の無いリポジトリに
  記録のためだけに `docs/` を作らない
- `post-merge`: 手順 4 に、`dev-cycle` がリポジトリの外に置いた記録（`.git/dev-cycle/<ブランチ>/`）の削除の提案を足した。残すと、同じ名前の
  ブランチを作り直したときに review-loop が古い `R*.md` を読む
- `dependabot-batch`: §2 の判定に「兄弟の更新待ち」を追加した。単独では毎回落ちるが、同じ系統の更新が先に入ると通る PR で、共有の依存が
  古いままの兄弟に引き止められて二重に入っているもの。見分け方（`node_modules` のコピーを数える）と、`merge-sim.sh` の tip にその PR の
  `package.json` の変更を当ててリベース後の状態を作る確かめ方を書いた。§6 に、そうした PR の修正は兄弟のマージと Dependabot のリベースの
  後に push すること（先に push するとリベースが止まり、ロックファイルを手で作り直すことになる）、§7 にその PR を兄弟の後に回すことを足した。
  背景: saai-inventory の 2026-11-08 のバッチ（#62〜#64）。`@wordpress/components` 44 の #64 は `@wordpress/private-apis` の二重化で Jest が
  起動しなかった。data・api-fetch の major（#62・#63）の後の状態を作るとコピーは 1 つにまとまり、その先の失敗（ESM だけで配布される依存）も
  リベースの前に見つかった。修正はリベース後に push し、マージまで手作業の衝突は出なかった（ユーザー指示）
- `wp-org-release`（1.1.1）: 提出前チェックリスト（`references/review-checklist.md`）に「ビルド生成物（minified JS / CSS）を
  ソース抜きで zip に入れるなら、readme にリポジトリ・ビルドツール・再生成コマンド・`src -> build` の対応・バンドル内の第三者
  パッケージを書く」を追加。却下理由 9 として本文には既にあったが、チェックリストに無かったため saai-signal-mail の 1.0.0 の readme
  （`assets/src/` を除外して `assets/build/*.js` を同梱）がこの節を欠いたまま提出直前まで進んだ（2026-11-03、PR #41 で追加）
- `dev-cycle`: `request-gate-review.sh` が Copilot の同じ HEAD への追加のレビューを待つようになった。
  - **何が起きていたか**: Copilot は同じ HEAD に、数分おいて新しい指摘つきの 2 本目のレビューを出すことがある
    （Japanized-for-WooCommerce PR #281・#282、2026-10-23。3〜4 分後）。待ちが最初の 1 本で終わるため、2 本目は
    仕分けの前に件数を取り直して初めて気づいていた。
  - **追加の待ち**: 全 bot が応答した後も、Copilot の最後のレビューから `--copilot-settle` 秒（既定 300、`0` で無効）は
    待つ。追加のレビューが来たら `another Copilot review of <sha> arrived (N in all)` と出して、窓をやり直す。
    窓は sleep の回数で数え、Codex を待っている時間も数えるので、Codex が後から応答するラウンドでは余計にかからない。
  - **Codex の時間切れの案内**: 何分前から Running かを出し、60 分を超えていれば「待たずに進めてよい。次の push の
    直前に `gate-threads.sh status <PR> <T>` を取り直す」と出す。PR #282 の G2 では Codex が 1 時間 46 分かかり、
    15 分 × 2 回の待ち直しでも届かず、次の push の 1 分前に「指摘なし」が届いた。
  - **SKILL.md**: Step 6 のタイムアウトの目安（最悪 1,500 秒）、TIMEOUT 時の推奨（Running 60 分未満なら待ち直す・超えたら
    進める。進めたら次の push の直前に status を取り直す）、Step 7 の「確認ゲートの前に `status` をもう一度取る」を書き足した。
  - **テスト**: シナリオテスト 161 → 182 件。追加の待ち・窓のやり直し・Codex の待ちとの重なり・60 分の閾値は、外すと
    名指しのテストが落ちることを確かめた。
- `release-bump`: プラグインがリポジトリ直下に無いモノレポと、接頭辞付きのタグに対応した。グローバルオプション
  `--plugin <dir>`（env `RELEASE_BUMP_PLUGIN_DIR`）で、プラグインのディレクトリを指定する。省略すると直下を探し、無ければ
  readme.txt とプラグインのファイルを持つ 1〜2 階層下のディレクトリが 1 つだけのときそこを使う（2 つ以上なら止まる）。
  指定したディレクトリの中だけを、版数の書き換え・readme.txt・package.json（npm はそのディレクトリで実行）・POT の判定の
  対象にする。ルート直下のファイルは MENTION として見せるだけで、ほかのディレクトリは探さない。PR は、そのディレクトリに
  ファイルが 1 つも無ければ新しい種類 `outside` になる。
  `--tag-prefix <p>`（env `RELEASE_BUMP_TAG_PREFIX`）を付けると、タグは `<p><x.y.z>` になり、前タグもその形だけから選ぶ
  （無料版の `v*` と Pro の `pro-v*` を分ける）。既定は今までどおり接頭辞無し。
  changelog の見出しは最新の見出しの形に合わせ、日付の無い readme（`= x.y.z =`）では日付を書かない。`check` もこの形を OK とする。
  `bump` は、プラグインヘッダーの `Version:` 行が CARRIER に無ければ何も書かずに止まる。`git grep` は追跡しているファイルしか
  読まないので、まだコミットしていないプラグインでは、版数を 1 つも書き換えずに changelog だけ足して DONE と出していた。
  `detect` にも同じ警告を出した。相対パスで呼んだ `--help` は、スクリプトがリポジトリのルートへ移ってから自分を読むため
  失敗していたので、移る前に自分の絶対パスを控えるようにした。シナリオテストは 122 件（モノレポ 33 件・未追跡 2 件を追加）で、macOS の bash 3.2 と
  Ubuntu の bash 5.2・mawk で pass。新しいガード 12 個は、それぞれ壊すと名指しのテストが落ちることを確かめた。
  手元の 50 リポジトリで修正前後の `detect` を比べた。直下にプラグインがある 30 件は、CARRIER・MENTION・前タグなどの行が同じだった。
  旧版が止まっていた 20 件のうち、cart-bridge-jp は `plugins/cart-bridge-jp/` を見つけて通るようになった。batchbill-for-wc
  （プラグインのファイルが未追跡）は exit 0 になり、上の警告が出る（`bump` は止まる）。saai-knowledge は 2 つのプラグインを
  持つので `--plugin` を求める。残りの 17 件はプラグインのリポジトリではない。cart-bridge-jp では、1.0.1 の bump の前の
  コミットで `bump` を流した。
  プラグインのファイルと changelog の節は、手で書き換えた PR #146 の最初のコミットと同じになった（違いは手で足した
  Upgrade Notice だけ）。
  背景: cart-bridge-jp は無料版と Pro を `plugins/` の下に置くモノレポで、タグは `v*`（Pro は `pro-v*`）。1.0.1 を
  手で bump した（post-merge の手順 6 で提案 → ユーザー指示で実装）。
- `post-merge`: 手順 3 に「マージコミットの CI run が実行中のうちは `<default>` へ push しない」を追加し、手順 5 の push を
  その run の完了後にした。workflow の `concurrency` が `cancel-in-progress: true` で `group` が `github.ref` 単位だと、蒸留コミットの
  push がマージコミットの run を途中で cancel する（saai-signal-mail PR #6 で 10 ジョブ success のあと E2E だけ `cancelled`）。
  `grep -A2 '^concurrency' .github/workflows/*.yml` で確かめ、該当すれば commit まで済ませて背景の watch の完了を待つ。先に push
  してしまったら、新しい HEAD の run を sha で引いて報告する（docs だけのコミットなら同じコードの検証になる）。
- `review-loop`: 各ラウンドの対象を作業ツリーのスナップショットとして記録する `scripts/snapshot.sh` を追加し、R1〜R3 の差分の
  取り方を HEAD 起点からスナップショット起点に変えた。`save R<n>` は未コミット差分と未追跡ファイルを含む作業ツリーを、HEAD を親にした
  コミットとして `refs/review-loop/<branch>/R<n>` に記録する（HEAD・index・ブランチ・ファイルは変えない）。R1 は
  `git diff <base>...refs/review-loop/<branch>/R1`、R2 は `snapshot.sh diff R1 R2` で取る。commit せずに次ラウンドへ進んでも
  前ラウンドの修正だけが取れ、未追跡の新規ファイルも漏れない。シナリオテスト 32 件（`scripts/test-snapshot.sh`）。
  背景: paidy-wc PR #40 で R1 を未コミット差分 + 未追跡の新規スクリプトで始め、R1 の修正も同じ作業ツリーに入ったため、
  R2 の「R1 の修正差分」を保存しておいた patch から作り直すことになった（`git archive` は `export-ignore` の `.claude/`・`docs/` を
  黙って落とした。post-merge の手順 6 で提案 → ユーザー指示で実装）。`dev-cycle` の「review-loop は `git diff main...HEAD` を
  対象にする」という理由の記述も合わせて直した。
- `dev-cycle`: Step 7 の収束判定と終了条件を明記。新規指摘をすべて保留にして修正が無かったラウンドでも、新規指摘があった bot は
  未収束なので、依頼回数が 3 未満なら再依頼する（同じ HEAD を飛ばすのは `sequential` 専用の規則）。再依頼せずに終える時は
  AskUserQuestion で確認し、最終報告の状態に「未収束（ユーザー判断で終了）」と書く。状態の区別に「上限」（3 回目の依頼でも
  新規指摘があった）も追加。背景: Japanized-for-WooCommerce PR #222 で修正なしの G2 の後にゲートを終えたが、ユーザーの指示で
  依頼した G3 で Copilot が同じコードに新規 2 件（「Previously missed」）を出し、Codex はそこで初めて収束した。
- `wc-block-development` / `wc-development`: 確認済みバージョンを WooCommerce 11.1.2（2026-09-22）・WordPress 7.1.2 に
  更新（確認日 2026-10-06。11.2.0 は RC）。`wc-development` の `references/blocks-integration.md` に「支払い方法に依存する
  合計」の節を追加し、`extensionCartUpdate` で独自の支払い方法キーを持たないよう注意書きを入れた。
- `post-merge`: 手順 3「マージ後に確認する項目を拾う」を追加（以降の手順は 4〜7 に繰り下げ）。PR 本文の未チェックの項目
  （`- [ ]`）を抜き出し、マージコミットの CI・手元・確認不能の 3 つに分けて扱う。CI は `mergeCommit.oid` の sha で引き
  （`gh run list --branch <default>` が古い run だけを返したことがある）、実行中ならバックグラウンドで待つ。
  あわせて手順 1・2 に、現在のブランチの PR が未マージだった場合の扱い（直近にマージされた PR を対象にし、作業ブランチから
  離れずに `git fetch origin <default>:<default>` で最新化する）を追記。引数に PR 番号も取れるようにした。
  背景: jp4wc-pro の PR #5 で「PR では走らない E2E をマージ後に確認する」を後始末で拾う必要があり、PR #3 の後始末は
  PR #5 のブランチ上で実行された。
- `wc-wp-env`: `@wordpress/scripts` と `@wordpress/env` 11.x の peer 衝突を手順とハマりどころに追記（troubleshooting §10）。
  `@wordpress/scripts` 30.x は `@wordpress/env ^10` を optional peer に持ち、`^11` を足すと `npm install` は通るのに
  `npm ci` だけが ERESOLVE で落ちる（jp4wc-pro PR #5 の CI で発覚）。手順 4 は `@wordpress/env@^11` と版を明示して
  `npm ci --dry-run` を通し、手順 6 の検証にも加えた。回避は `package.json` の `overrides`。§9 に、11.16.0 では
  `wp-env install-path` が無いことと、`@php-wasm/*` の EBADENGINE 警告（Node 20）を追記。
- `dev-env` / `wc-wp-env`: 4 リポジトリの移行（PR マージ後）で踏んだ点を移行手順に追記。(1) 他のマシン・クローンに残る
  `.wp-env.override.json` が新しいポートを上書きするので、プロジェクトの環境手順に確認を書く（cart-bridge-jp PR #94）。
  (2) `@wordpress/e2e-test-utils-playwright` は `baseURL` ではなく `WP_BASE_URL`（既定 8889）から REST のルートを引くため、
  `playwright test` を直接呼ぶリポジトリでは設定ファイルで設定する（saai-knowledge PR #66）。(3) PR で走らない E2E は
  マージ後に `gh workflow run` で確かめる。
- `wc-wp-env`: ポートの割り当てを dev-env の台帳（`../dev-env/scripts/ports.js`）に切り替え、
  `scripts/find-free-ports.js` を削除。`.wp-env.json` のテンプレートのポートはプレースホルダーに。
  `WP_ENV_PORT` / `WP_ENV_TESTS_PORT` での上書きを案内しないように（CI も `.wp-env.json` のポートで起動する）。
  `references/troubleshooting.md` §5 を Studio との衝突（IPv6 で黙って繋がる件を含む）に合わせて更新。
- `post-merge`: 手順 6 の `/rename`・`/export` の提案に補足を追加。(1) どちらもユーザー個人の参照用で
  あり、手順 4 のリポジトリへの知見蒸留とは目的が違うこと、`/export` の生ログはローカル環境の情報
  （鍵ファイル名・パス等）を含みうるためリポジトリへ自動保存しないこと、(2) `/rename` はスキルから
  実行できないが名付けは代行し、`/rename <名前案>` をそのまま貼れる形で提示すること。
  なお当初 installed 側（`~/.claude/skills/post-merge/`）へ直接編集してしまい drift を作ったため、
  同じ内容をソースへ移植して再同期した（`review-loop` の 2026-09-12 の件と同じ事故。
  スキル実行時に表示される "Base directory" が installed 側を指すので編集先を誤認しやすい）
- `post-merge`: 手順 3・4 に 3 点を追記。(1) squash / rebase マージのブランチは `--merged` に出ず
  `git branch -d` が "not fully merged" で拒否されるため、PR が `MERGED`・ブランチ先端と本流のツリーが同一・
  未 push のコミットが無い、の 3 点をすべて確認してから承認を取って `-D` を提案する、(2) リモートブランチは
  GitHub の自動削除で既に無いことが多いので、`git push origin --delete` の前に `git ls-remote --heads` で
  存在を確認する、(3) リポジトリに `.claude/rules/*.md` がある場合は領域固有の落とし穴をそちらへ追記し、
  CLAUDE.md を再び肥大化させない。なおこれも installed 側へ直接編集して drift を作った後にソースへ移植した
  （直前の項目と同じ事故の再発）
- `fix-copilot-review`: スレッドの Resolve と PR への対応サマリコメント投稿を上記
  `gate-threads.sh` 経由に統一（手順 6・7）。従来は Resolve の GraphQL mutation だけが例示され、
  スレッドへの返信手段そのものが明文化されていなかった
- `dev-cycle`: ゲートラウンドの TIMEOUT を「bot が指摘を出し尽くした」ではなく「応答が待ち時間より
  遅れているだけの可能性が高い」と明記（Codex・Copilot とも push から数時間かかった応答実績あり）。
  3 ラウンドで打ち切って先へ進む場合、状態は「収束」ではなく「未確認」と記録し、最終報告で
  `fix-copilot-review` による後日の再確認を案内するよう変更。修正がコアロジック層に及ぶ場合、
  プロジェクト固有の機械的な不変条件チェックを commit 前に流す手順も追加（レビュー指摘の修正自体が
  新しい規約違反を持ち込み、次のラウンドで指摘され返す事例があったため）
- `fix-copilot-review`: 同様に、修正がコアロジック層に及ぶ場合はプロジェクト固有の機械的チェックを
  commit 前に流す手順を追加
- `fix-copilot-review`: Copilot の review 本文も指摘の取得元に追加。判定見出しが `Needs a closer look` のとき Copilot はインラインコメントを投稿せず（`Comments generated: 0 new`）、指摘を本文の `Suppressed comments`（`Previously missed` 含む）に畳むため、従来の `reviewThreads` だけの取得では取り逃がしていた。手順 2 を「2a スレッド / 2b レビュー本文 / 2c 早期終了判定」に分け、終了条件を「未解決スレッド 0 件 かつ 本文指摘 0 件」に変更。本文指摘は `B<k>` の連番で扱い、Resolve 対象が無いため対応サマリコメントに処理結果を必ず残す（再レビュー時の重複判断防止）。判定が `Needs a closer look` で指摘も無い場合は「人間の確認を求めている」として総評文を提示する
- バージョン表記を 2026-09-09 時点に更新（WP 7.1 / WC 11.1.0、WPCS 3.4.1 + PHPCS 3.13.5、Playwright 1.63 / e2e-utils 1.54、`Tested up to: 7.1`、GitHub Actions を checkout@v7 / setup-node@v7 / cache@v6 / upload-artifact@v7 に）: `wp-github-actions`、`wp-phpcs`、`wp-e2e-playwright`、`wp-phpunit`、`wp-phpstan`、`wp-rest-api`、`wp-plugin-development`、`wp-wpcli-and-ops`、`wp-block-development`、`wp-abilities-api`、`wc-block-development`、`wp-org-release`、`payjp-v2-woocommerce`、`woo-marketplace-qit`（CI 例）
- `wp-abilities-api`: WordPress/agent-skills trunk（d87ee69）の更新を取り込み。`references/php-registration.md` を新 API 形（`execute_callback`、必須 `permission_callback`、`meta.annotations`、`meta.mcp.public`、ID は `plugin/verb-noun`）に置換し、参照 7 本（domain-vs-projection、grouping-heuristic、shared-core-service、plugin-family-patterns、error-code-vocabulary、input-schema-gotchas、delegate-helper-pattern）を追加。ローカル加筆（6.9 でコア入り、JS パッケージ 2 種）は維持

## 2026-09-09 — 初回統合

### Added
- リポジトリ新設。`~/.claude/skills/` に散在していた 37 スキルを `skills/` に集約し、`install.sh`（`--check` で差分検出）を追加
- 新規: `adr`（ADR 起票・Supersede）、`wc-action-scheduler`（Action Scheduler 4.1 の API・チャンク処理・PHPUnit）、`saai-admin-react`（SAAI 流 React 管理画面）
- 汎用化して追加: `dev-cycle`、`check-pr`、`ci-triage`（各プロジェクト固有版から固有名を除去し、コマンドは CLAUDE.md / composer.json から読む）
- WordPress/agent-skills（trunk d87ee69, 2026-08-16）から `wp-plugin-directory-guidelines`、`wp-playground`、`blueprint` を取り込み

### Changed
- `wc-development`、`woo-marketplace-extension` / `-submission` / `-qit` / `-content` / `-pricing`、`wp-security-check`: 各プロジェクトに分岐していた版を日本語系（saai-knowledge / saai-ten4wc）をベースに統合し、payjp-for-wc 系の事実（QIT 自動テスト、価格ルール、商標、SaaS Billing API、HPOS sync-on-read、Fulfillments API、PCI DSS 4.0.1）を移植。公式ドキュメントで再確認し、WP 7.1 / WC 11.1.0 / qit-cli 1.3.1 / Plugin Check 2.1.0 / WPCS 3.4.1 に更新
- `woo-marketplace-qit`: Plugin Check を「任意」、PHPStan を「推奨」に（公式の提出時必須リストに基づく）。CLI フラグを `--plugin` / `--test-package` に修正
- `woo-marketplace-pricing`: 価格表を公開 API で再検証。「マーケットプレイスを安くする」戦略は公式ルール（シングルサイト価格と揃える）と矛盾するため削除。`scripts/analyze_competitors.sh` を API ベースに置換
- `review-loop`: APPROVE 条件を「R1 の Critical/High/Medium 全解消 かつ 新規 Critical/High ゼロ」に強化。CLAUDE.md の絶対ルールを第一級のレビュー観点に

### Removed
- `~/.claude/commands/wp-security-check.md`（9 行の旧コマンド）は同名スキルに統合

## 2026-05-22 — saai-blocks-for-wc バンドル（前身）

- `wc-block-development`、`wp-i18n`、`wp-org-release`、`wp-phpcs`、`wp-phpunit`、`wp-github-actions`、`wp-e2e-playwright` 1.0.0 を `saai-blocks-for-wc/.claude/skills/` に `install.sh` 付きで配置（本リポジトリの前身）
