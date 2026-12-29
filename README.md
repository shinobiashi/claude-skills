# claude-skills — Shinobiashi / SAAI 共有 Claude Code スキル

WordPress / WooCommerce プラグイン開発で使う Claude Code スキルの**元本リポジトリ**。
`~/.claude/skills/` はこのリポジトリのビルド出力として扱い、直接編集しない。

## Claude Code のスキルとは

スキルは、Claude Code に特定の作業の進め方を教える手順書のパッケージ。1 つのスキルが 1 つのディレクトリで、
中心になるのは `SKILL.md` というファイル。

```
skills/<スキル名>/
├── SKILL.md        # 必須。frontmatter（name・description）と本文の手順
├── references/     # 任意。本文から必要なときだけ読む詳細資料
└── scripts/        # 任意。手順の中で実行するスクリプト
```

`SKILL.md` の先頭には YAML の frontmatter を書く。

```yaml
---
name: start-task
description: 「issue 作成 → ブランチ作成 → コミット → プッシュ → PR 作成」を一気通貫で行うタスク開始/完了フロー。…「issueを立ててPRまで」「この変更をPRにして」「タスクを開始して」などと言われたら使う。
---
```

- `name`: スキル名。`/start-task` のようにスラッシュコマンドとしても呼び出せる。
- `description`: 何をするスキルで、どんなときに使うか。Claude はこれを読んで使うかどうかを判断するので、
  依頼のときに実際に使われそうな言い回しも入れておく。

### 読み込まれ方

1. Claude Code は起動時に、各スキルの `name` と `description` だけを読み込む。本文は読まないので、
   スキルの数が多くても会話の文脈をほとんど使わない。
2. 依頼の内容が `description` に合うと、Claude がそのスキルの `SKILL.md` の本文を読み込み、書かれた手順に従って作業する。
   ユーザーが `/<スキル名>` で明示的に呼び出すこともできる。
3. `references/` の資料や `scripts/` のスクリプトは、本文の指示に従って必要になったときだけ読み込み・実行される。

### 置き場所

| 置き場所 | 効く範囲 |
|---|---|
| `~/.claude/skills/<スキル名>/` | そのユーザーのすべてのプロジェクト（個人スキル） |
| `<リポジトリ>/.claude/skills/<スキル名>/` | そのリポジトリだけ（プロジェクトスキル。git でチームと共有できる） |

このリポジトリのスキルは、`install.sh` で `~/.claude/skills/` に個人スキルとして配置する。

### CLAUDE.md との使い分け

`CLAUDE.md` は毎回のセッションの冒頭で全文が読み込まれるので、常に守る規約を短く書く場所。
スキルは必要になったときだけ本文が読み込まれるので、長い手順書やリファレンスを置いても普段の文脈を圧迫しない。

このリポジトリ自身の開発の決まりも、この使い分けで分けてある。どの作業でも守るものは `CLAUDE.md`、開発サイクル（`dev-cycle` との差分）は
プロジェクトスキルの `.claude/skills/skill-cycle/SKILL.md`、スクリプトとテストの書き方・品質チェック・レビューとゲートの決まりは
その `references/` に置く。`skills/` の下ではないので、`install.sh` は `skill-cycle` を配置しない。

## インストール / 更新

```bash
git clone https://github.com/shinobiashi/claude-skills.git ~/Dev/claude-skills
cd ~/Dev/claude-skills
bash install.sh              # 全スキルを ~/.claude/skills/ に配置（既存は上書き）
bash install.sh dev-cycle review-loop   # 名前を渡したものだけ（いくつでも）
bash install.sh --check      # 配置済みコピーとの差分を検出（変更なし）
bash install.sh --check dev-cycle       # 名前を渡したものだけを比べる
```

引数はすべて読んでから調べる。知らないオプションか、`skills/` の下に無い名前（打ち間違い・`..` のようなパス・大文字小文字だけが違う名前・`.` で始まる名前）が 1 つでもあれば、何も配置・比較せずにそのすべてを出して exit 1 で止まる（`-h` も、ほかの引数がすべて正しいときだけ使い方を出す）。`--` の後はすべて名前として読む。
配置・比較するスキル（名前を渡せばその名前、渡さなければ `skills/` の全スキル）の配置先（`~/.claude/skills/<名前>`）がシンボリックリンクのときも、`rsync --delete` がリンク先を書き換えるので、何も配置・比較せずにそのリンクと消すための `rm` の行を出して exit 1 で止まる。
`~/.claude/skills/` 自体はリンクでよいが、このリポジトリの `skills/` を指すときは止まる（各スキルを自分自身に写すことになり、rsync が無いと先に消してしまう）。`skills/` の中のディレクトリを指すときも止まる（各スキルを `skills/` の中へ写し、rsync はほかのスキルと同じ名前のディレクトリを置き換える）。`skills/` のスキル（リンクを解いた実際の場所）と配置先のコピーの、一方がもう一方の中にあるときも止まる（`skills/alpha` が配置先のコピーやその中、配置先そのものへのリンクのとき。スキルを配置先のファイルと一緒に消すか、コピーをスキルの中へ書くことになる）。`--check` は配置先を作らない。
`install.sh` を変えたら `bash test-install.sh` と `bash test-install-grid.sh` を流す（どちらも一時ディレクトリの中で動き、`~/.claude/skills/` には触れない）。`test-install-grid.sh` は、スキルの置き方（自分のディレクトリ・配置先のコピーやその中・別のスキルのコピーの中・配置先そのもの・外へのリンク）× 配置先の綴り × rsync の有無 × 選ぶスキル × 配置か `--check` の 432 場面で、どのスキルのファイルも配置先の利用者のファイルも壊さないことと、止まるべき場面でだけ止まることを確かめる。
スキルのシェルスクリプトを変えたら `bash shellcheck-diff.sh <スキル名>...` で、shellcheck の指摘が変更前（`origin/main` との merge-base）より増えていないことを確かめる（増えていれば exit 1。このスクリプトも配置されない）。
`*.md` のコマンドを足す・直すときは `python3 placeholder-diff.py` で、シェルのコードブロックの中で単一引用符の外にあるプレースホルダー（`<…>`。バッククォートの中のものも）が変更前より増えていないことを確かめる（増えていれば、その行を挙げて exit 1。`--list <ファイル>...` は、比べずに今ある分を挙げる。このスクリプトも配置されない）。
すべてのテストは `bash test-all.sh` で流す（トップの `test-*.sh` と `skills/*/scripts/test-*.sh` を並列に流し、結果の行の件数と `ok`・`FAIL` の行数が合うかも確かめる。合わなければ exit 1）。`bash test-all.sh <スキル名>...` でそのスキルだけ、`--matrix` で普段の bash・python3 と、`/bin/bash`・`/usr/bin/python3` の両方で流す。最後に、測ったコミットと未コミットの変更の有無を出す。
`--all-checks` を付けると、テストの後に、`shellcheck-diff.sh`・`placeholder-diff.py`・`git diff --check`・Python の構文も調べて、1 つの結果にまとめる（どれかが落ちれば exit 1。旧版は `origin/main` との merge-base で、`--base <ref>` で変えられる）。
テストを足したら `bash suite-diff.sh <修正前のコミット> <スキル名> [<test-x.sh>...]` で、今のテストを旧版のスキルに当て、旧版でだけ落ちる判定を挙げる（1 件以上あり、今の版ですべて通れば exit 0。このスクリプトも配置されない）。

更新後は Claude Code を再起動する。プロジェクト固有のスキル（例: `spw-*`）は各リポジトリの `.claude/skills/` に置き、ここには入れない。

## 変更のルール

1. スキルの編集はこのリポジトリで行い、`bash install.sh` で配置する。`~/.claude/skills/` の配置済みコピーは直接編集しない。
   `install.sh` が `rsync --delete` で上書きするので、そこでの変更はリポジトリに届かず、次の配置で消える。
   ほかのリポジトリでスキルを実行していて不具合を見つけたときも、`~/Dev/claude-skills/skills/<スキル名>/` を直して
   `bash install.sh <スキル名>` で配置する。
2. バージョンや「最終確認」日付を含む記述を直したら、`CHANGELOG.md` に 1 行残す。
3. `wp-*` の一部は [WordPress/agent-skills](https://github.com/WordPress/agent-skills) からの取り込みに WooCommerce 向けの加筆を重ねたもの。上流を取り込むときは `cp` で上書きせず差分を手でマージする。
4. 各プロジェクトの `.claude/skills/` に共有スキルのコピーを置かない（2026-09 以前のコピーは古いので削除する）。

### 配置済みコピーへの書き込みを止めるガード

2026-09-19〜10-16 に、配置済みコピーを直接直してソースとずれる事故が少なくとも 13 回起きた。どれもほかのリポジトリのセッションで、
スキルのスクリプトを実行している途中に、手元にある配置済みのパスをそのまま直していた。これを防ぐため、各自の `~/.claude/` に
次の 2 つを置いている（このリポジトリには含めていない）。

| 置き場所 | 役割 |
|---|---|
| `~/.claude/hooks/guard-installed-skills.py`（`~/.claude/settings.json` の PreToolUse に登録） | このリポジトリにあるスキルの配置済みコピーへの書き込みを拒否し、直すべきソースのパスと `install.sh <スキル名>` を返す。対象は Edit / Write と、Bash のリダイレクト・`sed -i`・`cp` / `rsync` / `mv` の行き先・`rm` など。書き込み先をコマンドから読み取れないもの（`xargs`・`while read`・Python などのスクリプト）は確認を求める。読み取り・スクリプトの実行・`install.sh` は止めない。テストは同じディレクトリの `test-guard-installed-skills.sh` |
| `~/.claude/CLAUDE.md` の共通ルール | 上のルール 1 を、どのリポジトリのセッションにも最初から読ませる |

配置済みコピーで一時的に試したいときは、`~/.claude/settings.json` からこのフックの登録を外す。

### drift を見つけたとき（再同期）

`bash install.sh --check` が `[DRIFT]` を出したら、`bash install.sh` を実行する前にどちらが新しいかを確かめる。
配置済みコピーの方が新しいまま `install.sh` を実行すると、その変更は消える。

1. `git fetch` して、手元の `main` が `origin/main` より遅れていないかを見る。配置済みコピーが `origin/main` と同じなら、
   別のセッションの変更を手元に取り込んでいないだけなので、`git pull --ff-only` で解消する
2. 配置済みコピーにしか無い変更なら、`diff -ru skills/<スキル名> ~/.claude/skills/<スキル名>` で中身を確かめてソースへ写し、
   そのスキルのテストを流す
3. `CHANGELOG.md` の Fixed に「drift の再同期」として、いつ・何を取り込んだかを残し、
   `chore: resync installed-side edits of <スキル名> into the source` でコミットする
4. `bash install.sh --check` で `[ok]` に戻ったことを確かめる

## スキル一覧

### 開発環境

| スキル | 用途 |
|---|---|
| [`dev-env`](skills/dev-env/SKILL.md) | ローカル開発環境のポート台帳を一元管理するスキル。wp-env を使う各リポジトリに 10 ポートずつの「スロット」を割り当て、Word… |
| [`docker-cleanup`](skills/docker-cleanup/SKILL.md) | リポジトリごとに Docker の残り（wp-env のテスト側のデータ、同じ設定ファイルの 2 つ目の環境、worktree や一時コピーから起動した環境、使い捨てのテスト用 DB、使われていないイメージ）を棚卸しし、承認したものだけを名前を指定して消す。その後マシン全体を見て、由来の分からないものを「これは何？」と証拠付きで示し、答えを台帳に残す。棚卸しと分類は、読むだけで何も消さないスクリプト |
| [`wc-studio-prod-copy`](skills/wc-studio-prod-copy/SKILL.md) | 本番の WooCommerce サイトを WordPress Studio に取り込み（テーマを除く DB・uploads・plugins）、WP-Cron・Action Scheduler・SMTP 送信・外部 HTTP を止めたうえで顧客データを匿名化する。取り込む前に置く安全策の mu-plugin、個人情報の洗い出し、匿名化（HPOS と旧来の注文）、許可していないメールアドレスが残っていれば失敗する走査（関門）付き |

### WooCommerce 開発

| スキル | 用途 |
|---|---|
| [`wc-development`](skills/wc-development/SKILL.md) | WooCommerce extension development skill covering HPOS, payment gateways, Blocks/StoreAPI… |
| [`wc-block-development`](skills/wc-block-development/SKILL.md) | Use when developing WooCommerce-specific Gutenberg blocks: frontend blocks using WC data… |
| [`wc-action-scheduler`](skills/wc-action-scheduler/SKILL.md) | Use when a WooCommerce extension needs deferred, recurring, or batch background work wit… |
| [`wc-wp-env`](skills/wc-wp-env/SKILL.md) | WooCommerce 拡張プラグインのリポジトリに wp-env のローカル開発環境を「構築」するスキル。.wp-env.json を書くだけでなく、他リポジトリと衝突しないポートの割り当て、同梱プラグ… |
| [`wc-email-editor`](skills/wc-email-editor/SKILL.md) | WooCommerce のブロックメールエディタ 2 パッケージ（Composer `woocommerce/email-editor`、npm `@woocommerce/email-editor`）を自前プラグインに同梱して使う手順。投稿タイプ登録・エディタ画面・レンダリング・差し込みタグ・webpack / Strauss・WC 本体との共存 |
| [`ssm-provider`](skills/ssm-provider/SKILL.md) | Signal Mail for WooCommerce の配信プロバイダ（コア Resend / 有料アドオン Brevo・SES・Mailgun）の実装手順。契約・retryable 規則・Webhook 正規化・必須テスト・アドオン骨格・Webhook 署名スクリプト |
| [`saai-admin-react`](skills/saai-admin-react/SKILL.md) | Use when building or extending a WordPress / WooCommerce admin page in React the SAAI wa… |
| [`payjp-v2-woocommerce`](skills/payjp-v2-woocommerce/SKILL.md) | Use when developing WooCommerce payment gateway plugins using PAY.JP v2 API: credit card… |
| [`wc-am-internal-license`](skills/wc-am-internal-license/SKILL.md) | WooCommerce API Manager のクライアントを同梱する自社の有料プラグインに、社内ライセンスの mu-plugin を生成する。wp-config.php の定数の社内用キーで自動で有効化し、キーの入力・未有効化の通知なしで更新を受け取る。生成と wp-env での確認のスクリプト付き |
| [`wc-am-register-version`](skills/wc-am-register-version/SKILL.md) | WooCommerce API Manager の商品に新しい版を登録する（zip を `woocommerce_uploads/` へ、ダウンロードファイルの差し替え、「ライセンス管理」のバージョンと最終更新日）。Claude in Chrome で管理画面を操作する。読み取り・入力・確認のスニペット付き |
| [`saai-knowledge-sync`](skills/saai-knowledge-sync/SKILL.md) | リポジトリの Markdown の原稿を、SAAI Knowledge（FAQ / ナレッジベース）のサイトへ登録・更新する。ブロックへの変換、変わった項目だけの送信、ID の対応表（manifest.json）の更新、並び順と商品への紐づけの決まり。URL を変えたときに、原稿の無い投稿（商品の説明など）の古いリンクを 1 回だけ出てくることを確かめて置き換えるスクリプトも。変換スクリプトとテスト付き |

### WooCommerce.com Marketplace

| スキル | 用途 |
|---|---|
| [`woo-marketplace-extension`](skills/woo-marketplace-extension/SKILL.md) | WooCommerce.com Marketplace向け有料プラグイン開発のためのスキル。プラグインのスキャフォールド、ファイル構造、必須ヘッダー、 HPOS互換、Block… |
| [`woo-marketplace-qit`](skills/woo-marketplace-qit/SKILL.md) | WooCommerce.com Marketplace向けプラグインの品質テストスキル。QIT（Quality Insights Toolkit）の全テストスイート （Acti… |
| [`woo-marketplace-submission`](skills/woo-marketplace-submission/SKILL.md) | WooCommerce.com Marketplaceへのプラグイン提出から審査通過、リリース後の継続運用までをカバーするスキル。 Vendor Dashboard の Sub… |
| [`woo-marketplace-content`](skills/woo-marketplace-content/SKILL.md) | WooCommerce.com Marketplace向け製品ページ・ドキュメント・FAQなどの販売用コンテンツを作成するスキル。 製品ページ（名前、短い説明、長い説明、メディ… |
| [`woo-marketplace-pricing`](skills/woo-marketplace-pricing/SKILL.md) | WooCommerce.com Marketplaceで販売するプラグインの価格設定を提案するスキル。 プラグインの機能カテゴリ・複雑度・ターゲット市場をヒアリングし、マーケッ… |

### WordPress 開発（WordPress/agent-skills 由来。ローカルで WC 向けに加筆済み）

| スキル | 用途 |
|---|---|
| [`wp-plugin-development`](skills/wp-plugin-development/SKILL.md) | Use when developing WordPress plugins: architecture and hooks, activation/deactivation/u… |
| [`wp-rest-api`](skills/wp-rest-api/SKILL.md) | Use when building, extending, or debugging WordPress REST API endpoints/routes: register… |
| [`wp-block-development`](skills/wp-block-development/SKILL.md) | Use when developing WordPress (Gutenberg) blocks: block.json metadata, register_block_ty… |
| [`wp-interactivity-api`](skills/wp-interactivity-api/SKILL.md) | Use when building or debugging WordPress Interactivity API features (data-wp-* directive… |
| [`wp-abilities-api`](skills/wp-abilities-api/SKILL.md) | Use when working with the WordPress Abilities API (wp_register_ability, wp_register_abil… |
| [`wp-performance`](skills/wp-performance/SKILL.md) | Use when investigating or improving WordPress performance (backend-only agent): profilin… |
| [`wp-wpcli-and-ops`](skills/wp-wpcli-and-ops/SKILL.md) | Use when working with WP-CLI (wp) for WordPress operations: safe search-replace, db expo… |
| [`wp-phpstan`](skills/wp-phpstan/SKILL.md) | Use when configuring, running, or fixing PHPStan static analysis in WordPress projects (… |
| [`wp-playground`](skills/wp-playground/SKILL.md) | Use as the WordPress Playground routing wrapper for ambiguous Playground work, local CLI… |
| [`blueprint`](skills/blueprint/SKILL.md) | Use when the deliverable is WordPress Playground Blueprint JSON or a Blueprint bundle, i… |
| [`wp-plugin-directory-guidelines`](skills/wp-plugin-directory-guidelines/SKILL.md) | Use when reviewing WordPress plugins for GPL compliance, checking license headers or com… |

### 品質・テスト・CI・リリース

| スキル | 用途 |
|---|---|
| [`wp-phpcs`](skills/wp-phpcs/SKILL.md) | Use when setting up, configuring, or running PHP_CodeSniffer (PHPCS/PHPCBF) in WordPress… |
| [`wp-phpunit`](skills/wp-phpunit/SKILL.md) | Use when setting up, writing, or fixing PHPUnit tests for WordPress plugins: phpunit.xml… |
| [`wp-e2e-playwright`](skills/wp-e2e-playwright/SKILL.md) | Use when setting up or writing Playwright end-to-end tests for WordPress plugins and Woo… |
| [`wp-github-actions`](skills/wp-github-actions/SKILL.md) | Use when setting up or updating GitHub Actions CI/CD workflows for WordPress plugins: PH… |
| [`wp-security-check`](skills/wp-security-check/SKILL.md) | Use for security audits of WordPress plugins: nonce validation, capability checks, input… |
| [`wp-i18n`](skills/wp-i18n/SKILL.md) | Use when setting up internationalization (i18n/l10n) for WordPress plugins or themes: te… |
| [`wp-org-release`](skills/wp-org-release/SKILL.md) | Use when publishing or releasing a WordPress plugin to the WordPress.org plugin director… |
| [`release-bump`](skills/release-bump/SKILL.md) | タグ push で wp.org へ自動デプロイするプラグインの「バージョン bump PR → 後から入った fix PR の changelog 追記 → マージ前チェック → タグ push」。`@since` を巻き込まない版数の書き換え、前タグ以降の PR と changelog の突き合わせ、タグを本流だけに push。モノレポ（`plugins/<slug>/`）と接頭辞付きのタグ（`v`・`pro-v`）にも対応… |
| [`psi-measure`](skills/psi-measure/SKILL.md) | PageSpeed Insights（pagespeed.web.dev）を Claude in Chrome で複数回（既定 3 回）計測し、モバイル・デスクトップのスコアと LCP・FCP・TBT・CLS・Speed Index の中央値を表にする。改善前との比較、中央値の回のレポートへのリンク、ばらつきの警告、LCP の内訳と残っている指摘の取得。抽出用 JS と集計スクリプト付き |
| [`jetpack-boost-css-check`](skills/jetpack-boost-css-check/SKILL.md) | Jetpack Boost を有効にせずに、本番で Boost が出す CSS の並びを確かめる。ローカルの無効な Boost の CSS 連結と Critical CSS の非同期化にページを WP-CLI で通して描画し（DB への書き込みは巻き戻す）、`<link>`・`<style>` を順に並べて「B は A より後」「非同期にならない」などを判定する。本番の DB の複製で Jetpack を有効にできないとき用 |
| [`wporg-screenshots`](skills/wporg-screenshots/SKILL.md) | wordpress.org の readme 用スクリーンショット（`.wordpress-org/screenshot-N.png`）を wp-env の tests サイトで Playwright を使って撮り直す。readme のキャプションと枚数を照合し、外部 API のモック・データの準備・片付けはプロジェクトの `.claude/wporg-screenshots/` のフックに任せる… |
| [`wp-visual-diff`](skills/wp-visual-diff/SKILL.md) | WordPress サイトの見た目をコードの変更前後で比べる。変更前の版に一時的に差し替えて計測し（失敗・Ctrl-C でも必ず元に戻し、未コミットの変更は消さない）、Playwright で全 `<img>` の位置・サイズ・ページの高さ・スクリーンショットを記録して差を出す。404 ページ・読み込めない画像・差し替えが効いていない状態を見分ける |

### 開発ワークフロー

| スキル | 用途 |
|---|---|
| [`dev-cycle`](skills/dev-cycle/SKILL.md) | WordPress / WooCommerce プラグイン開発向けの開発サイクル司令塔。「計画(plan mode)→ ブランチ作成 → 実装 → review-loop → … |
| [`review-loop`](skills/review-loop/SKILL.md) | 重大度ベースの終了条件を持つ収束型コードレビューループを実行するスキル。 「レビューして」「review-loop」「再レビュー」「レビューを回して」「マージ前チェック」 など… |
| [`backlog-issue`](skills/backlog-issue/SKILL.md) | `docs/review-backlog.md` の行（review-loop・dev-cycle が「今回は直さない」とした指摘）から GitHub issue を立て、「起票状況」を番号に書き戻す。未起票の一覧、重複の検索、コードでの確かめ直し、本文の確認まで。表の読み書きは、同じ ID の行が何行あっても取り違えないスクリプト |
| [`start-task`](skills/start-task/SKILL.md) | 「issue 作成 → ブランチ作成 → コミット → プッシュ → PR 作成」を一気通貫で行うタスク開始/完了フロー。ワーキングツリーに変更がある状態なら PR まで、変更… |
| [`check-pr`](skills/check-pr/SKILL.md) | 指定した PR の head を scratchpad の worktree に取得し、PHPCS / PHPStan / PHPUnit の 3 点チェックを実行して結果を報… |
| [`ci-triage`](skills/ci-triage/SKILL.md) | GitHub Actions の CI 失敗を「コード起因」か「インフラ起因（課金・ランナー・ ワークフロー設定・キャッシュ）」かに切り分けるスキル。失敗ジョブの所要時間と ス… |
| [`dependabot-batch`](skills/dependabot-batch/SKILL.md) | Dependabot の PR をまとめて捌く。不安定テストと実害の切り分け、CI で走らなかったステップのローカル実行、有効ルールの差分確認（ツールの major が緑のまま検出力を失っていないか）、マージ順のシミュレーション、全部入りの確認までを通す… |
| [`fix-copilot-review`](skills/fix-copilot-review/SKILL.md) | Fetch unresolved PR review comments from any bot reviewer — GitHub Copilot, Codex (chatg… |
| [`post-merge`](skills/post-merge/SKILL.md) | PRがマージされた後の後始末を行う。デフォルトブランチの最新化、マージ済みローカルブランチとworktreeの片付け、今回の学びをCLAUDE.mdへ蒸留＋剪定、繰り返しパター… |
| [`todo-progress`](skills/todo-progress/SKILL.md) | TODO.md などのチェックリストを節ごとに数え、`--check` で進捗サマリーの表（「完了 / 全体」「割合%」）と照らす。PR を作る前の進捗の数え直しに、どのリポジトリでも同じスクリプトを使う |
| [`adr`](skills/adr/SKILL.md) | ADR（Architecture Decision Record）を起票・更新・Supersede するスキル。 「ADR を起票して」「ADR-000X を書いて」「この設計… |

### ドキュメント

| スキル | 用途 |
|---|---|
| [`md-to-docx-manual`](skills/md-to-docx-manual/SKILL.md) | 複数の Markdown ファイルを、画像を埋め込んだまま1つの docx にまとめるスキル。生成した docx は Google ドライブにアップロードするとそのまま Goo… |

### 動画制作

| スキル | 用途 |
|---|---|
| [`narration-recorder`](skills/narration-recorder/SKILL.md) | 解説動画のナレーションを、台本の 1 文ずつブラウザーで録音する。この Mac の中だけで動く録音用ページ（スペースキーで録音、聞き直し、録り直し、全体の長さの見込み）、声の部分だけの切り出し、テイクの点検（欠け・途切れ・音割れ・声の大きさや速さの外れ値）、場面ごとの結合と 1 文ごとの秒数（画面収録をナレーションの長さに合わせるためのもの） |
| [`video-youtube`](skills/video-youtube/SKILL.md) | 説明動画の YouTube 用の素材を作る。場面ごとのクリップの長さと 1 文ごとの秒数（`narration-recorder` の `beats.json`）から、字幕（SRT。英語 42 文字・日本語 21 文字の 2 行まで）とチャプターの時刻を出す。概要欄・タイトルなどの原稿は、文字数・残ったプレースホルダー・動画を作り直して古くなったチャプターの時刻を貼る前に点検する。原稿のひな形と公開前のチェックリスト付き |

## 動作確認済み環境（2026-09-09）

WordPress 7.1 / WooCommerce 11.1.0 / PHP 8.3 / @wordpress/scripts 34 / WPCS 3.4.1 + PHPCS 3.13 / PHPUnit 9.6（WP テストスイート）/ Action Scheduler 4.1 / qit-cli 1.3.1 / Plugin Check 2.1.0
