---
name: dev-cycle
description: >
  WordPress / WooCommerce プラグイン開発向けの開発サイクル司令塔。「計画(plan mode)→ ブランチ作成 →
  実装 → review-loop → push・PR 作成 → CI 待ち → Codex/Copilot ゲート(bot ごとに最大3ラウンド)→
  最終報告」を1コマンドで通す。`sequential` を付けると Codex → Copilot → Codex … と1体ずつ順番にゲートを回す
  (既定は同時依頼)。
  「dev-cycle」「次の開発を進めて」「Phase N を実装して PR まで」「サイクルを再開して」「G2-3 を直して」
  などと言われたら使う。人間の判断が必要な場面(計画の承認・各ゲートラウンドの commit 判断・想定外の
  事象)では必ず停止して確認し、勝手に重要な判断をしない。
---

# /dev-cycle — 計画から Codex/Copilot ゲートまでの開発サイクル

既存スキル `review-loop`(PR 前レビュー)を組み込み、`start-task` / `fix-copilot-review` と同じ
規約・コマンドで push・PR 作成・レビュー対応を行う司令塔。人間の判断が入るゲートは次の3種類で、
**いずれも AskUserQuestion で停止し、返答があるまで先に進まない**。

| ゲート | タイミング | 何を判断してもらうか |
|---|---|---|
| 計画承認 | Step 1 | 実装計画(ExitPlanMode) |
| 確認ゲート | Step 7 の各ラウンド | bot 指摘への修正を commit/push してよいか。保留分の追加修正 |
| 想定外事象 | いつでも | 「人間に確認する条件」に該当した時の進め方 |

## プロジェクト設定の読み取り

このスキルはリポジトリ固有の値をハードコードしない。Step 0 でリポジトリ直下の `CLAUDE.md`
(および `.claude/` 配下の補足)を読み、以下を決める。CLAUDE.md に記載が無い項目は既定値を使う。

| 項目 | CLAUDE.md から読む内容 | 既定値 |
|---|---|---|
| 品質チェック | lint / 静的解析 / テスト / ビルドのコマンド一式 | `composer lint` → `composer analyze` → `composer test` → `npm run build`(`composer.json` / `package.json` の scripts に存在するものだけ) |
| ブランチ命名 | ブランチ名の規則 | `feat/<短い説明>` |
| 計画ドキュメント | フェーズ・TODO の定義(例: `docs/ROADMAP.md`、`docs/TODO.md`) | 無ければタスク概要のみで計画する |
| 設計ドキュメント | 設計・要件(例: `docs/ARCHITECTURE.md`、`docs/REQUIREMENTS.md`、`docs/ADR/`、`docs/DESIGN.md`) | 無ければ CLAUDE.md 本文を設計の根拠とする |
| 絶対ルール | 「絶対に守るルール」「設計上の不変条件」「やってはいけないこと」等の節 | CLAUDE.md の禁止事項全般 |
| レビュー基準 | `docs/review-criteria.md` | `review-loop` スキルの重大度定義 |
| PR 本文 | PR 本文に書く項目 | 「対応フェーズ / 変更概要 / テスト内容 / 設計ドキュメントからの逸脱(あれば)」 |
| ローカル環境 | 実装前に必要な環境(wp-env / docker compose / nvm 等) | 特に無し |
| ローカルのデータ | ローカルサイトが本番の複製か(`wc-studio-prod-copy` スキルで作ったもの)、その安全策と決済のテストモード | 特に無し |
| 見た目の確認 | 表示に関わる変更を比べるページ・画面幅・ローカルの URL(`wp-visual-diff` スキル)、同梱する翻訳の言語 | 記載が無く、変更が表示に関わる(Step 2-5 の対象。テーマ・テンプレート・CSS・ブロックや画像の出力・画面に出る文言・翻訳など)ときは、Step 1 の計画で対象ページを提案する。翻訳(`languages/` の `.mo`・JS 用の JSON など)を同梱するリポジトリでは、その言語での表示も見る(Step 2-5) |
| CI | CI の有無(「CI は無い」等の記載) | Step 0 で判定する(下の「CI・docs の無いリポジトリ」) |
| 記録の置き場所 | dev-cycle・review-loop の記録(`dev-cycle.md`・`R*.md`・`G*.md`)を置く場所、またはリポジトリに置かない旨 | `docs/` があれば `docs/reviews/<ブランチ>/`、無ければ `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>/`(本文では `.git/dev-cycle/` と略す。linked worktree では `.git` がファイルなので、場所は必ずこのコマンドで解決する) |

以下、「品質チェック」はこの表で決めたコマンド一式を順に実行し、すべて成功することを指す。
「記録ディレクトリ」は「記録の置き場所」で決めた場所を指す。記録の置き場所が `docs/` の下でないときは、本文の `docs/reviews/<ブランチ>/`・
`docs/review-backlog.md` を記録ディレクトリに、`docs/review-baseline.md` を
`$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/review-baseline.md`(ブランチをまたいで使う)に読み替える。
`docs/` の無いリポジトリに、記録のためだけに `docs/` を作らない(次の Step 0 が `docs/` を見つけて置き場所が変わってしまう)。

## CI・docs の無いリポジトリ

スキル集・個人用ツールなど、GitHub Actions も `docs/` も持たないリポジトリでも同じ流れで回す。Step 0 で次の 2 つを決め、
状態ファイルの先頭に書く(`- CI: なし` / `- 記録: <git common dir の絶対パス>/dev-cycle/<ブランチ>/(リポジトリに置かない)`。
「記録:」の行は `resume` で以後の記録ディレクトリとして読むので、略さず絶対パスで書く)。

**CI の有無**: CLAUDE.md に記載があればそれに従う。無ければ、リポジトリ自身の workflow(`.github/workflows/` の下)が 0 本のとき
「CI なし」とする。`total_count` は使わない: GitHub が自分で登録する dynamic な workflow(Copilot のコードレビューは一度動くと
`dynamic/agents/copilot-pull-request-reviewer` として載る。Dependabot・Pages も同様)が数に入り、dev-cycle を一度回したリポジトリは
常に「あり」になる。ただし Actions 以外の CI は check として出るので、直近にマージされた PR があれば `gh pr checks` も見て、
check が 1 件でもあれば「CI あり」に戻す(Copilot のレビューは check に出ない)。

```bash
gh api "repos/{owner}/{repo}/actions/workflows?per_page=100" \
  --jq '[.workflows[] | select(.path | startswith(".github/workflows/"))] | length'   # 0 なら CI なしの候補
N=$(gh pr list --state merged --limit 1 --json number --jq '.[0].number // empty')
[ -n "$N" ] && gh pr checks "$N"                                                     # check があれば CI あり
```

迷ったら「CI あり」として進め、Step 5 の `CI=none` で判断する(スクリプトは、リポジトリ自身の workflow が無いことも伝える)。

**記録ディレクトリ**: CLAUDE.md に指定があればそれ、無ければ `docs/` の有無で決める。`docs/` が無いときは
`D="$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>"` に作る。

| ステップ | CI なし | 記録をリポジトリに置かない |
|---|---|---|
| Step 0・2 | 品質チェックがそのまま品質ゲートになる。CLAUDE.md に無ければ、テスト・lint を探して計画で示す | 状態ファイルを記録ディレクトリに作る |
| Step 3 | — | review-loop に記録ディレクトリを渡す(backlog も同じ場所。baseline はブランチをまたぐので `.git/dev-cycle/review-baseline.md`) |
| Step 4 | — | PR 本文に review-loop のサマリと、backlog に送った指摘(「今回は直さない指摘」)を書く。`R*.md` への参照は書かない |
| Step 5 | 飛ばす(待つ CI が無い) | — |
| Step 6 | `--wait-ci` を付けない | — |
| Step 7 | CI の結果の代わりに、品質チェックの結果をラウンド報告とサマリコメントに書く | `G<n>.md`・backlog は記録ディレクトリに書き、backlog に足した指摘は PR 本文にも足す(Step 7-7 の `gate-round.sh publish --body`)。記録用 `docs:` コミットはしないので、次の依頼の `T` は修正の push の `T`。**修正が無く push も無かったラウンドの後は HEAD が変わらない**ので、依頼の直前に `T` を取り直す(Step 7-8) |
| Step 8 | 1 の待ちは同じ `--ci-only --since`。`EXIT=3`・`CI=none` で終わるのが正常(Step 8-1)。最終報告の「CI」の行は「なし(品質チェックのみ)」 | `final-report.md` を記録ディレクトリに書き、同じ内容を PR に 1 件のコメントとして投稿する(コミットの代わり) |

`.git/dev-cycle/` は共通の git ディレクトリの下なので、worktree からも同じ場所になる。追跡されず、セッションをまたいでも
残るので `resume` に使える。scratchpad はセッションごとに消えるので記録ディレクトリにしない。Codex・Copilot は
`.git/` を読めないので、重複指摘を避けるための情報(保留の理由・backlog)は PR 本文とラウンドのコメントに書く。

## 引数

順不同・省略可。

- **タスクの概要**(日本語可。例: `Phase 2 Step3〜5 UI`)— 新規開始。計画ドキュメントの節番号や
  フェーズ名で指定してよい。省略時は計画ドキュメントの推奨順から次の対象を提案し、ユーザーに確認して
  から始める(計画ドキュメントが無ければタスク概要の入力を求める)
- `resume` — 現在のブランチの状態ファイル(後述)から中断箇所を再開する
- `fix <ID>...`(例: `fix G1-2 G2-1`)— 最終報告後に、保留にした指摘を人間の判断で修正する
- `auto-commit` — Step 7 の確認ゲートを飛ばし、各ラウンドの修正を自動で commit/push する。
  **デフォルトは確認ゲートあり**。ユーザーが明示した時のみ使う
- `sequential` — Codex と Copilot を同じラウンドで同時に依頼せず、**1 体ずつ順番に**回す
  (Codex → Copilot → Codex → … 各 bot 最大 3 回)。前の bot の修正が入った HEAD を次の bot がレビューする。
  詳細は「順番実行」節。**デフォルトは同時依頼**

## 前提: commit / push / PR 作成の権限

グローバル CLAUDE.md の「明示的な指示があるまで commit/push しない」ルールに対し、
**ユーザーが現在のセッションでこのスキルを起動したことをもって次の操作の明示的な指示とみなす**
(`start-task` と同じ扱い):

- Step 2 の実装コミット、Step 3 の review-loop 内コミット、Step 4 の初回 push と PR 作成
- Step 7 で**確認ゲートを通過した後**の commit/push、および Step 7・8 の記録用 `docs:` コミット
  (記録をリポジトリに置かない場合は、その代わりの Step 8 の最終報告コメント・`fix` の追記コメントと、自分が作った PR の本文の更新)
- Step 7 で確認ゲートを通過して push した後の、Step 7-4 で測り直した結果での、自分が作った PR の本文の「テスト内容」の更新(Step 7-7)

逆に、以下は起動をもってしても許可されない(「絶対にしないこと」参照)。上記に列挙されていない
commit/push/PR 操作が必要になった場合は、勝手に行わず AskUserQuestion で確認する。
レビュー・説明・報告は日本語、コード・コミットメッセージは英語。

## 絶対にしないこと

- PR のマージ(`gh pr merge`)。マージは常に人間が行う
- `main` への push、force push、履歴の書き換え(`rebase`/`reset --hard`/`commit --amend` で push 済み
  コミットを変える)、ブランチ削除
- 確認ゲートを飛ばして commit/push する(`auto-commit` 指定時を除く)
- 修正していないレビュースレッドを Resolve する(保留分は理由を返信して**未解決のまま残す**)
- 同じ bot へ 4 回目のレビュー依頼をする
- 設計ドキュメント(ARCHITECTURE / ADR / DESIGN 等)をユーザーの合意なく書き換える
- 「後で報告すればよい」と判断して確認をスキップする。迷ったら止まる

## 人間に確認する条件(該当したら必ず AskUserQuestion で停止)

状況・選択肢・推奨案を示し、返答があるまで進めない。選択肢には必ず「ここで中断」を含める。

計画・実装中:
- 設計ドキュメント / 計画ドキュメントと矛盾する、または計画に無い変更が必要になった
- main にマージ済みの DB スキーマ・マイグレーションを変更しないと実現できない
- CLAUDE.md の絶対ルールの解釈に踏み込む設計判断が必要
- 依存関係の追加・更新(`composer.json` / `package.json`)、環境設定ファイル(`.env.example`・
  `.wp-env.json` 等)の変更、新しい外部サービス呼び出し
- 品質チェックが2回の修正でも green にならない
- CLAUDE.md が実装前提として要求するツール・環境が未導入

review-loop / PR:
- review-loop が R3 でも APPROVE にならない(review-loop 自身が停止する。その報告を引き継ぐ)
- 作業ツリーにタスクと無関係な差分がある / リモートが無い / PR が既に存在する
- CI が red で、ローカルの品質チェックでは再現しない、または原因が非自明
- main が進んでコンフリクトする、rebase が必要

ゲートラウンド:
- bot が 15 分待っても応答しない(`request-gate-review.sh` が exit 1。`--wait-only` で待ち直す / 待たずに進める /
  中断)。**「応答しない」は「これ以上指摘が無い」と同義ではない**(Codex・Copilot とも push から数時間経ってから
  応答した実績がある)。「待たずに進める」を選んだ場合も、最終報告で後日 `fix-copilot-review` による再確認を案内する
- Copilot の依頼が登録されない(同スクリプトが exit 2。ユーザーが UI から手動で依頼して `--wait-only` で待つ /
  待たずに進める / 中断。Step 6 参照)
- 指摘の仕分けで迷う: 修正すると設計や絶対ルールの解釈に踏み込む、修正範囲が大きい
  (目安: 変更ファイル 5 超・新規テーブル・公開 API の契約変更)、妥当かどうか判断しきれない
- 人間のレビュアー(bot 以外)のコメントが PR に付いた(対象に含めるか)
- 依頼が 3 回に達した後に Medium 以上の指摘が届いた、または最終報告の push の後に Critical / High の指摘が届いた(Step 8)

その他:
- `gh` の認証切れ・API レート制限・ローカル環境(wp-env / Docker 等)の停止など環境側の障害
- このスキルに書かれていない状況全般

## 状態ファイルとレジューム

記録ディレクトリの `dev-cycle.md`(既定 `docs/reviews/<ブランチ名>/dev-cycle.md`)に進行状況を記録し、各ステップ完了時に更新する。
`resume` 指定時、または引数なしで feat ブランチ上で起動された時はこのファイルを読んで再開する。
ファイルが無い feat ブランチ上で起動された場合は「このブランチで dev-cycle を始めるか」を確認する。

```markdown
# dev-cycle 状態: feat/example-feature
- CI: あり(CI なしなら「なし(品質チェックのみ)」)
- 記録: docs/reviews/feat/example-feature/(または /path/to/repo/.git/dev-cycle/feat/example-feature/(リポジトリに置かない)。絶対パスで書く)
- タスク: <タスク概要>
- 開始: 2026-09-06
- PR: #12 https://github.com/<owner>/<repo>/pull/12(未作成なら「未作成」)
- 現在のステップ: 7(ゲート G2・確認ゲート待ち)
- Copilot: 依頼 2 回 / 未収束
- Codex: 依頼 1 回 / 収束(G1 で新規指摘なし)
- 次のターン: Copilot 3 回目(`sequential` の時のみ)

## ログ
| 日時(JST) | ステップ | 内容 |
|---|---|---|
| 2026-09-06 10:05 | 1 | 計画承認 |
| 2026-09-06 11:40 | 2 | 実装コミット 3 件、品質チェック green |
```

**ログの行は `gate-round.sh log` で足し、時刻を手で書かない**(モデルが推測で書いた時刻を、1 本の PR で 2 回直した)。
今の JST の時刻を付けた 1 行を `## ログ` の表の最後に入れ、書いた行を出力する:

```bash
bash '<Base directory for this skill>/scripts/gate-round.sh' log '<状態ファイル>' '<ステップ>' '<内容>'
```

- `<…>` を値に置き換えるときは単一引用符を残し、値の中の `'` は `'\''` と書く(二重引用符にすると、内容のバッククォートの中がコマンドとして実行される)。
  内容は 1 行。`|` はスクリプトが `\|` にするので、自分でエスケープしない
- 先頭の項目(「現在のステップ」「PR」など)は、これまでどおり手で直す。両方を変えるときは、項目を直してから `log` を流す
- 新しい状態ファイルには、表の見出しと `|---|---|---|` の行だけを書き、最初の行から `log` で足す
- 付くのは記録した時刻。前に起きたことを後から書くときは、起きた時刻を記憶や推測で書かず、次から取って内容に入れる(取れなければ、時刻を書かない):
  - コミット: `TZ=JST-9 git log -1 --date=format-local:'%Y-%m-%d %H:%M' --format='%h %cd' '<sha>'`(JST)
  - push: `gate-round.sh push` が出力した `T`。レビュー: `submitted_at`。どちらも UTC なので、末尾の `Z` ごと写す
- exit 0 なら行は書かれている。それ以外で終わったら、何も書かれていない。`gate-round:` の行が挙げた所(表の途中の空行、表の直後の文など)を直して流し直す。時刻を手で書いて済ませない。
  見出しが `日時(JST)` でない表は、前からある行の時刻が JST かを確かめてから見出しを直す(UTC の行があれば、見出しだけを変えない)

## 手順

### Step 0. 起動チェック

```bash
git status --short && git branch --show-current
[ -f .nvmrc ] && { node -v; cat .nvmrc; }
```

- リポジトリの `CLAUDE.md` を読み、「プロジェクト設定の読み取り」の表を埋める
- 作業ツリーに差分があれば内容を確認する。タスクと無関係な差分は「人間に確認する条件」
- `.nvmrc` があり `node -v` と一致しない場合、以降の Bash 呼び出しはすべて
  `export PATH=~/.nvm/versions/node/v<.nvmrc の版>/bin:$PATH` を先頭に付ける(シェル状態は
  呼び出し間で保持されない。不一致のままだと `npm install` が optionalDependencies を無言でスキップする)
- CLAUDE.md がローカル環境(wp-env / docker compose 等)を要求していれば起動状態を確認し、動いて
  いなければ起動する。失敗したら停止して報告
- CLAUDE.md がローカルを本番の複製と書いていれば、安全策(WP-Cron・外部への通信・SMTP 送信を止めるもの)が有効で、
  決済がテストモードであることを確かめる。無効なら止まって確認する(ローカルでの購入や管理画面の操作が、実在の顧客や本物の決済に届きうるため)。
  取り込み直すときの手順は `wc-studio-prod-copy` スキル
- CLAUDE.md がモデル運用(例: opusplan = plan mode は Opus、実行は Sonnet)を指定しており、現在の
  モデルがそれに沿っていない場合は1行で伝え、続行してよいか確認する
- **CI の有無と記録ディレクトリを決める**(「CI・docs の無いリポジトリ」)。`resume` / `fix` のときは、まず記録ディレクトリの
  候補で状態ファイルを探す: CLAUDE.md が記録の置き場所を指定していればそこ、次に `docs/reviews/<ブランチ>/`、
  `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/<ブランチ>/` の順(linked worktree では `.git` がファイルなので、
  相対パスの `.git/dev-cycle/` では見つからない)。見つかった状態ファイルの「記録:」の行が、以後の記録ディレクトリになる
- 引数と現在ブランチから「新規 / resume / fix」を判定する

### Step 1. 計画(ゲート: 計画承認)

1. EnterPlanMode で plan mode に入る
2. 計画ドキュメントの該当フェーズ・節、設計ドキュメントの関連節、CLAUDE.md の絶対ルールを読む
3. 計画に含めるもの: 対象スコープ(計画ドキュメントの項目番号)、ブランチ名(ブランチ命名規則に従う)、
   変更するファイル、追加するテスト、完了条件、**設計ドキュメントからの逸脱候補と要判断事項**
   (あれば必ず明示)
4. ExitPlanMode で承認を待つ。承認されるまで実装に入らない。差し戻されたら計画を直して再提示する

### Step 2. ブランチ作成と実装

```bash
git switch main && git pull
git switch -c <ブランチ名>    # ブランチ命名規則に従う(既定: feat/<slug>)
```

1. 状態ファイル `<記録ディレクトリ>/dev-cycle.md` を作成する(先頭に CI の有無と記録の置き場所を書く。ログの行は、最初の 1 行から
   `gate-round.sh log` で足す。「状態ファイルとレジューム」)。新規開始なのに
   記録ディレクトリ(`docs/` の下でないもの。CLAUDE.md で指定した場所を含む)が既にある(同じ名前のブランチで以前に回した)ときは、
   中身を `archive/<日時>/` に移してから始める。
   残したままだと、review-loop が古い `R*.md` を見て R2 から始めたり「完了済み」と答えたりする
2. 承認された計画どおりに実装する。計画外の変更が必要になったら「人間に確認する条件」に従い停止する
3. 品質チェックを green にする(2回の修正で無理なら停止)
4. 論理単位ごとに commit する(Conventional Commits・英語・`git add <path>` で明示的に追加。
   `git add -A` は使わない)。review-loop は未コミット差分もスナップショットで扱えるが、各ラウンドの対象と修正を
   commit 単位で追えるように、**実装は commit 済みの状態で Step 3 へ進む**
   - **コミットの前に `git diff --cached --stat` でインデックスの中身を確かめる**。普通の `git commit` では、載っているのが、そのコミットに
     入れるつもりのものだけであることを見る(`git commit -- <path>...` で一部だけをコミットするときは、下の項目の確かめ方による)。
     `git commit` はインデックスの全体を記録するので、`git add <path>` でファイルを明示しても、先に stage した変更
     (`git rm` の削除、前に `git add` した別のファイル)は同じコミットに入る(2026-12-13、先に `git rm` した削除が、マイグレーションだけの
     はずの 1 つ目のコミットに入り、テストの通らない中間のコミットができた)。`git add -A` を避けるだけでは防げない。
     出力を読んでからコミットする(`git add … && git commit` のように 1 回の呼び出しでつながない)。コミットが成功したら、push の前にも
     `git show --stat --format= HEAD` で記録されたものを見る(失敗したときの `git show` は前のコミットを出す。`git commit -- <path>` は
     作業ツリーの版を記録するので、index の stat と違うことがある)
   - 入れたくない stage 済みの変更は `git restore --staged <path>` で外す(`git rm` の削除は、stage されていない削除に戻る)。
     後のコミットに回す削除は、`git rm` でなく `rm` で消しておき、そのコミットで `git add <path>` する
   - stage した変更を残したまま一部だけをコミットするなら `git commit -- <path>...`(渡したパスだけを記録し、ほかの stage した変更は
     インデックスに残す)。このときの `git diff --cached --stat` には、残しておくほかの stage した変更も並ぶので、それでは確かめない。
     渡すパスの中身は `git diff HEAD --stat -- <path>...` で見る(コミットされるものと同じ出力になる)。
     渡したパスは作業ツリーの今の中身で記録される(`git add -p` で分けた stage は効かない)。未追跡のファイルは先に `git add` する
     (ファイルのパスで渡すと `pathspec … did not match` で止まるが、ディレクトリ・glob で渡すと、その下の未追跡のファイルは何も言わずに
     落ち、exit 0 でコミットされる)。改名(`git mv`)は元と先の両方のパスを渡す(先だけでは追加だけが入り、元の削除がインデックスに残る)
   - merge の途中では `git commit -- <path>` は使えない(git が `cannot do a partial commit during a merge` で断る)。merge のコミットに
     別の変更を入れないよう、衝突の解決のほかは stage せず、別の修正は merge のコミットの後に回す。merge が触れたパス(衝突中のパスを含む)に
     `git restore --staged` を当てない: index が自分の側の版に戻り、merge で入る変更がそのコミットから黙って落ちる(衝突中のパスは、
     自分の側で解決したことになる)。merge の途中の `git diff --cached --stat` には、merge で入る変更も並ぶ
5. **見た目の確認**(変更が表示に関わるとき。対象はテーマ・テンプレート・CSS・JS・ブロックや画像の出力・画面に出る文言・msgid・
   翻訳ファイルの変更で、Step 3・Step 7-4 の「Step 2-5 の対象」もこれを指す): commit の後に、次の 3 つを行う
   (Step 3・Step 7-4 でやり直すときも、この 3 つ)。
   - **変更前後の比較**: `wp-visual-diff` スキルで、変更前(`swap-run.sh --ref <ベースブランチ>`)と変更後を、
     プロジェクト設定の「見た目の確認」のページ・画面幅で比べる(`swap-run.sh` は未コミットの変更を既定で拒否する)。
     `compare.py` が exit 0、または差が意図したもの・既知のもの(`sizes="auto"`、同じ状態を 2 回測っても出るぶれ)であることを確かめ、
     スクリーンショットも目で見る。exit 2(404・読み込めない画像・ページの食い違い)は測る前提の誤りなので、直してから測り直す。
     ログインの要る画面(管理画面)は `measure.js` がログインしないので測れない。既存の E2E と同じログインをした Playwright の
     スクリーンショットを、変更前は `swap-run.sh --ref <ベースブランチ> -- <撮るコマンド>` の下で撮って前後を見比べ、その旨を結果に書く
   - **同梱の言語での表示**: 翻訳を同梱するプロジェクトでは、その言語でも画面を開き、変えた文言が訳で出ることをスクリーンショットで
     確かめる(`wp-visual-diff` は言語を切り替えないので、別に見る)。msgid と同梱の翻訳(`.mo`・JS 用の JSON)のキーがずれていると、
     元の言語のまま出る
   - **変えた画面の既存の E2E**: 変えた画面に既存の E2E があれば、品質チェックに入っていなくても流す。新しく足した spec だけで済ませない
   - **記録**: 結果(ページ・画面幅・exit・差の内容、訳の出方、E2E の件数)は、測ったコミット(sha)と一緒に状態ファイルに書く。
     測ったコミットから HEAD までに Step 2-5 の対象の変更が無ければ、そのコミットで作ったビルドが**最終のビルド**
     (後のコミットが PHP のロジックやテストだけなら、測り直さなくても最終のビルドの結果として書ける)。PR 本文の「テスト内容」(Step 4)と
     最終報告の「品質ゲート」には、最終のビルドで測った結果を、測ったコミットと一緒に書く(Step 3・Step 7-4 で測り直したら、その結果)

### Step 3. review-loop(PR 前レビュー)

`review-loop` スキルを起動する。次の点を上書きする:

- review-loop 内では **push しない**(初回 push は Step 4 で行う)。commit は review-loop の規約どおり行う
  (本スキル起動により commit は許可済み)
- R3 で APPROVE にならなかった場合は review-loop の報告をそのまま引き継いで**停止**する
  (設計レベルの問題の可能性。人間の判断)
- 記録ディレクトリが `docs/` の下でなければ、それを review-loop に渡す(`R*.md`・backlog はそこに置き、baseline は
  `$(git rev-parse --path-format=absolute --git-common-dir)/dev-cycle/review-baseline.md` を使う。ブランチをまたいで許容項目を引き継ぐため)

**review-loop の後の測り直し**: review-loop の修正が Step 2-5 の対象に及んだら、Step 4 の push の前に、review-loop の最後の
コミットでビルド(品質チェックのビルドと、翻訳ファイルの生成)を作り直し、Step 2-5 の 3 つ(変更前後の比較・同梱の言語での表示・
変えた画面の既存の E2E)をやり直す。及んだかは、Step 2-5 で測ったコミット(測っていなければ、R1.md に書いた R1 の対象の HEAD)からの
差分を `git diff <そのコミット>` で中身まで読んで決める(パスだけでは決めない。PHP の変更も画面の文字列・msgid に及ぶことがある)。
Step 2-5 を行っていなければ、ここで行う。新しく足した spec だけを流し直して済ませない。
作り直しで追跡しているファイル(コミットしたビルド・`.mo`・JSON)に差分が出た(review-loop の修正が作り直しを忘れていた)とき、
または 3 つのどれかが落ちたときは、測った結果を記録せずに止まり、AskUserQuestion で確認する(直してコミットしてから測り直す / ここで中断)。
Step 2 で測った結果は修正の前のビルドのものなので、PR 本文・最終報告には使わない(Japanized-for-WooCommerce PR #418、
2026-12-15: R1 で文言 2 件の msgid と訳を差し替えた後に新しい spec だけを流し、撮影と既存の E2E は R1 の前のビルドのまま
「確認済み」と書いた。最終報告の前に気づいて測り直し、結果は同じだったが、msgid と翻訳 JSON のキーがずれていれば、
元の言語のまま出る画面を確認済みと報告していた)。

### Step 4. push と PR 作成

`start-task` の規約に従う。issue を作成するかは CLAUDE.md の運用に従う(指定が無ければ作成しない)。
レビュー bot の起動もここでは行わない(CI 通過後に Step 6 で行う。CI なしなら push の直後でよい)。

```bash
G=<Base directory for this skill>/scripts/gate-round.sh
"$G" push                    # 初回 push。`HEAD=<sha>` と `T=<UTC 時刻>` を出力する
gh pr create --base main --title "<type>: <summary>" --body-file <本文ファイル>
```

**初回 push も `gate-round.sh push` で行い、出力された `T` を控える**(`-u`/upstream 設定も面倒を見る)。
Step 6 の `--since` に渡す値はすべてこの出力から取る(Step 6 の警告を参照)。

PR 本文(日本語)は「プロジェクト設定の読み取り」で決めた項目(既定: 「対応フェーズ / 変更概要 /
テスト内容 / 設計ドキュメントからの逸脱(あれば)」)に、review-loop のサマリ(ラウンド数・修正数・
backlog 数と `docs/reviews/<ブランチ>/R*.md` への参照)を加える。記録をリポジトリに置かない場合は参照の代わりに、
backlog に送った指摘を「今回は直さない指摘」として本文に並べる(bot は `.git/` の記録を読めない)。「テスト内容」には、
最終のビルドで測った結果(Step 3 で測り直したら、その結果)を、測ったコミットと一緒に書く。末尾にシステムプロンプト指定の
署名を付ける。PR 番号と URL を状態ファイルに記録する(ログの行は `gate-round.sh log`)。

### Step 5. CI 待ち

**CI なしのリポジトリでは、このステップを飛ばす**(Step 6 も `--wait-ci` を付けない)。品質チェックの green が
品質ゲートで、ラウンド報告・サマリコメント・最終報告には CI の代わりにその結果を書く。

依頼しない CI 待ち(最終ラウンドの修正の後、記録用 `docs:` コミットの後)は、本スキル同梱の
`scripts/request-gate-review.sh` の `--ci-only` で待つ(最終報告の前と後は `--since` も付け、Copilot の自動レビューまで待つ。Step 8)。Bash `run_in_background`(前面の `sleep` は使えない。完了時に1回通知が来る)、
timeout は `--ci-timeout`(既定 2,700 秒)+ 1 分で **2800000ms**(`--since` を付けるときは Step 8 の値)。出力はファイルに書き出し、終了コードを取ってから読む:

```bash
R=<Base directory for this skill>/scripts/request-gate-review.sh
"$R" <N> --ci-only > <ログ> 2>&1; echo "EXIT=$?" >> <ログ>
```

PR の現在の head の **workflow run を sha で**追い(queued の run も数える)、すべて完了して green なら `CI=passed` と `DONE` で exit 0、
red・取消・run も check も現れない・`--ci-timeout` 超過・待つ間の head の移動は exit 3(何も依頼しない。Step 6 の `--wait-ci` と同じ判定)。
**手書きの until ループに戻さない**: wcpdf-jp-v1 PR #33 では `gh run list --commit` に短い sha を渡し(完全な sha にしか一致しない)、
とっくに green の CI を待ち続けた。

Step 6 の依頼の直前の CI 待ちは、`--wait-ci` で依頼とまとめる(下記。CI が green になってから依頼し、red なら何も依頼せずに exit 3 で返る)。

- green → Step 6(または最終ラウンド後なら Step 8)
- red → `gh run view <run-id> --log-failed` で原因を確認し、ローカルで品質チェックを実行する。
  ローカルで再現し軽微(lint・format・型)なら修正して **Step 7 の確認ゲート**を通してから
  commit/push する。再現しない・原因が非自明なら停止して確認する(`ci-triage` スキルが使える)

### Step 6. bot へのレビュー依頼と待ち

`sequential` 指定時は本節の同時依頼ではなく、下の「順番実行」節に従う。

対象は「未収束 かつ 依頼回数 < 3」の bot のみ。**push 直前**の UTC 時刻 `T` を `--since` で渡す。

> **`T` は必ず `scripts/gate-round.sh push` の出力から取る**(初回 push も含む。Step 4 参照)。例外は、push の無いラウンドの後に
> 同じ HEAD へ再依頼するときだけ(Step 7-8「修正も push も無かったラウンドの後の `T`」)。
> あとから `git log` で作り直そうとすると取り違えやすい——`--date=format:%Y-%m-%dT%H:%M:%SZ` は
> **コミット自身のタイムゾーンのまま**整形して末尾に `Z` を付けるだけなので、JST のコミットは
> 9時間先の「UTC」になる(`format-local:` でないと UTC にならない)。実際にこれで `T` が未来になり、
> `gate-threads.sh list/status` が新規指摘を1件も返さなかったことがある(当時は応答の判定が `commit_id` だけだったので、
> 応答は検出され**スレッドだけが 0 件**という気づきにくい形で出た)。いまはレビューも `T` 以降の提出だけを応答と数えるので、
> `T` が未来だと応答も検出されず **TIMEOUT** になる。TIMEOUT が続くときは `T` を疑う。手で作る場合は `TZ=UTC git log -1 --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd`。

依頼と待ちは本スキル同梱の `scripts/request-gate-review.sh` で行う
(手書きの `gh` ループに戻さない。理由は後述):

```bash
R=<Base directory for this skill>/scripts/request-gate-review.sh

"$R" <N> --since <T>                        # Copilot 依頼 + 両 bot の応答待ち(Codex は push 時の自動レビューを待つ)
"$R" <N> --since <T> --request-codex        # Codex の自動レビューが無いリポジトリ: "@codex review" も投稿する
"$R" <N> --since <T> --copilot-only         # Codex が収束済み
"$R" <N> --since <T> --codex-only           # Copilot が収束済み
"$R" <N> --since <T> --wait-only [--copilot-only]   # 依頼せず待つだけ(exit 2 の後にユーザーが UI から依頼した時、exit 1 の後に待ち直す時)
"$R" <N> --since <T> --wait-ci [...]        # 先に PR の CI の完了を待ち、green の時だけ依頼する(Step 5 の待ちを兼ねる)
"$R" <N> --ci-only                         # CI の完了だけを待つ。何も依頼せず、bot も待たない(Step 5)
"$R" '<N>' --ci-only --since '<T>'          # CI の後、T 以降の Copilot のレビューを、どのコミットへのものでも待つ。依頼はしない(Step 8)
```

Codex の自動レビュー(push で自動起動する設定)が有効かどうかは CLAUDE.md の記載や過去 PR の
コメントで判断する(有効なリポジトリで `@codex review` を投稿しても「Codex アカウントを接続して」
という案内が返るだけ)。

Bash `run_in_background`、**timeout 1800000ms**(依頼と登録確認が最大約 5 分 + 応答待ち最大 `--timeout`
〔既定 900 秒〕+ Copilot の追加レビューの待ち `--copilot-settle`〔既定 300 秒〕≒ 最悪 1,500 秒。短いと `DONE` /
終了コードを出す前にスクリプトが殺される)。`--wait-ci` を付けるときは
`--ci-timeout`(既定 2,700 秒)も足して **5400000ms**。出力は `| tail` などに
流さずファイルに書き出し、終了コードを取ってから読む(パイプに流すと終了コードが失われる)。

スクリプトがやること:

- 依頼は待つ前にまとめて出す。Codex(`--request-codex` 時の "@codex review" 投稿。失敗したら 10 秒後に 1 回だけ
  再試行し、それでも失敗なら Codex は待たない)→ Copilot の順
- **Copilot への依頼は GitHub が文書化した方法だけを使う**: まず `gh pr edit <N> --add-reviewer @copilot`
  (gh 2.88 以降。Web UI と同じ GraphQL mutation)、登録が確認できなければ REST の
  `POST pulls/<N>/requested_reviewers` に `copilot-pull-request-reviewer[bot]`。以前の REST `reviewers[]=Copilot`
  は文書化されていない値で、2026-09-21 頃から 201 を返しながら 6 回に 1 回程度しか登録されなかった
  (jp4wc-rakusync PR #4〜#11: timeline に `review_requested` が出ず、pending にもならず、レビューも来ない。
  同じ PR への UI からの依頼は毎回登録された)。omotegae-project で「登録確認は通らないがレビューは届く」と
  記録した件も、timeline には依頼イベントがあり登録自体はされていた — 遅すぎたのは確認手段(60 秒の pending
  一覧・timeline)であって、確認をやめる根拠ではない
- **登録は必ず確認してから待つ**(確認せずに待つと、未登録の依頼 1 回ごとに `--timeout` の 15 分を失う)。
  証拠は 3 系統のどれか: pending reviewer 一覧に Copilot が現れる(GraphQL `reviewRequests` と REST
  `requested_reviewers` の両方を見る。依頼前に不在だった場合のみ有効)/ timeline の `review_requested` イベント
  (依頼時刻以降。timeline API は数分遅れることがあるので単独では頼らない)/ 現 HEAD への Copilot レビュー到着。
  方法ごとに最大 90 秒、その後も最初の依頼から合計 5 分までは証拠を待ち(timeline の遅延と、レビュー本体の
  到着を拾う)、それでも無ければ **exit 2**。以前のように 15 分待ってから諦めない。実 PR(jp4wc-rakusync #12、
  2026-09-24)では `gh pr edit` の依頼が 0 秒で pending 一覧に現れ、2 分後にレビューが届いた
- 応答の判定は **review の `commit_id` が現 HEAD と一致し、かつ `T` 以降に提出されたか**で行う(両 bot とも
  1 時間以上遅れて、古い push へのレビューを今ラウンド中に投稿することがある。提出時刻も見るのは、同じ HEAD へ
  再依頼したときに前のラウンドのレビューを応答と数えないため。新しい HEAD では `T` が push の前なので影響しない)。Codex は加えて
  `issues/<N>/comments` の `T` 以降のコメント(指摘なしの "Didn't find any major issues")と、PR 本文への `T` 以降の 👍
  (Codex が説明している「指摘なし」の印)も応答と見なす。**「Codex Review Summary」コメント**
  (`<!-- codex-pull-request-review-summary -->`)は応答と見なさない。PR ごとに 1 件で、Codex が動き出した時点で
  「🔄 Running」として作られ、本当の応答の数秒後に「✅ Completed」へ書き換えられる状態表示だから(以前は応答と数えたため、
  PR で最初の依頼のときに実行中のまま待ちを終えていた。saai-pi4t PR #5・#6、2026-10-06)。その状態は待ちの各行に
  `codex-summary=Running@<sha>` の形で出し、時間切れの時は「まだ実行中なので `--wait-only` で待ち直す」か
  「Completed なのに応答が見つからない」かを伝える。実行中のときは何分前から Running かも出し、60 分を超えて
  いれば「待たずに進めてよい。その場合は次の push の直前に `gate-threads.sh status <N> <T>` を取り直す」と出す
- **全 bot が応答しても、Copilot の最後のレビューから `--copilot-settle` 秒(既定 300)は同じ HEAD への追加の
  レビューを待つ**。Copilot は同じ HEAD に数分おいて 2 本目のレビュー(新しい指摘つき)を出すことがあり、
  最初の 1 本で待ちを終えると取りこぼす(Japanized-for-WooCommerce PR #281・#282、2026-10-23。3〜4 分後)。
  追加のレビューが来たら `another Copilot review of <sha> arrived (N in all)` と出して待ち直す。Codex を待って
  いる時間もこの窓に数えるので、Codex が後から応答するラウンドでは余計にかからない。`--copilot-settle 0` で無効
- `--since` を渡さないと `T` が「今」になり、CI 待ちの間や PR 作成時に届いた自動レビューが、応答としても数えられず
  (TIMEOUT になる)、Step 7 の `gate-threads.sh list <N> <T>` でも「この push 以前」として除外される。`--wait-only` で
  待ち直すときも同じ `T` を渡す
- `--wait-ci` の時は依頼より前に、現 HEAD の sha の **workflow run**(`gh api repos/…/actions/runs?head_sha=`)を
  20 秒ごとに見て、すべて完了するまで待つ(最大 `--ci-timeout` 秒。既定 2,700 秒 = 15 分の CI にランナー待ちが乗っても
  足りる値)。run は push が登録された瞬間から queued として見えるので、ランナー待ちを「CI が始まっていない」と
  誤読しない(`gh pr checks` はジョブが始まるまで「no checks」と言う。saai-signal-mail PR #8 では 20 分の queued を
  それで取り逃した)。その sha の run が 1 つも無い repo(Actions 以外の CI)では `gh pr checks` に切り替える。
  失敗・取消の run が 1 つでも出たら残りを待たずに **exit 3**(何も依頼しない)で、失敗したジョブ名と、セットアップで
  死んだとき(ランナー・ネットワーク・イメージビルド)の `gh run rerun <id> --failed` を出す。180 秒たっても run も check も
  現れない時も exit 3(`CI=none`)。PR が base と衝突していると GitHub は `pull_request` の workflow を走らせないので、その時は衝突だと出す
  (`CI=none` を「docs だけのコミットだから」と読まない。epsilon-for-woocommerce PR #19 では最後の記録用コミットの `CI=none` をそう読み、衝突に気づかなかった)。待っている間に PR の head が変わったら `CI=head-moved` の exit 3(新しい head で
  やり直す)。push の直後で PR の head がまだ前のコミットのときは、チェックアウトが PR のブランチにいて HEAD が push 済みで、
  PR の head がその祖先なら、最大 60 秒 PR が追いつくのを待ってから始める(以前は前のコミットの green を見て `head-moved` で止まった。
  jp4wc-pro PR #86 の最後の記録用コミット)。60 秒で追いつかなければ、その旨を出して PR の head のまま進む。jp4wc-rakusync PR #14 では依頼の前の CI 待ちの until ループを 1 PR で 5 回、saai-signal-mail PR #8 では
  6 回手書きしていた
- 最後に bot ごとの状態行 `COPILOT=responded|timeout|unregistered|not-waited` /
  `CODEX=responded|timeout|request-failed|not-waited` と `CI=passed|failed|none|timeout|head-moved|not-waited` を出し、成功時だけ `DONE` を出す。同時依頼で片方だけ
  応答した時は、この行で応答した bot を見分ける(終了コードだけで判断しない)

終了コード: `0` 待った bot がすべて現 HEAD に応答 / `1` TIMEOUT(依頼は登録されたが `--timeout` 内に応答が無い)/
`2` 依頼が出せなかった・登録されなかった(Copilot: 2 方法とも 5 分以内に確認できず。Codex: "@codex review" を
投稿できず)。`2` は他に待つ bot が無ければ約 5 分で返る(同時依頼で他方を待っている時は、その待ちの後に返る)。
`3`(`--wait-ci` の時だけ)CI が green にならなかった: run / check の失敗・取消(`CI=failed`)、run も check も現れない(`CI=none`)、
`--ci-timeout` 内に終わらない(`CI=timeout`)、待っている間に head が変わった(`CI=head-moved`)。何も依頼していないので依頼回数に
数えない。`failed` は出力の失敗ジョブを見て Step 5 の red の手順に(セットアップで死んだジョブなら `gh run rerun <id> --failed` の
あと同じ依頼をやり直す)、`none` / `timeout` は「人間に確認する条件」(CI が非自明な状態)に、`head-moved` は新しい head で
依頼し直す。

**exit 2(Copilot 未登録)の時**は「人間に確認する条件」で次の選択肢を出す:
(a) ユーザーが PR 画面の Reviewers から Copilot を手動で依頼し、Claude は `"$R" <N> --wait-only --since <T>`
(Copilot のターンなら `--copilot-only` も)で待つ〔推奨。UI からの依頼はこれまで毎回登録された〕/
(b) この bot を待たずに進める(「未確認」として記録)/ (c) 中断。手動依頼も依頼回数に数える(同じ HEAD への
1 回の依頼)。手動依頼の後にスクリプトで依頼し直さない(二重依頼になる。待つのは `--wait-only`)。
スクリプトが `could not be confirmed`(GitHub への問い合わせが失敗して確かめられなかった)と出したときは、登録されている
かもしれないので、(a) の前に PR を見る。Reviewers で Copilot がレビュー待ち(Awaiting requested review)になっているか、現 HEAD への
Copilot のレビューが `T` 以降に届いていれば、手で依頼せず `--wait-only` で待つだけにする。2 ラウンド目以降は、前のラウンドでレビューした Copilot が
Reviewers に載り続け、同じ HEAD への再依頼では前のラウンドのレビューも残っているので、どちらも登録の証拠にならない。

TIMEOUT(exit 1)なら「人間に確認する条件」(`--wait-only` で待ち直す / 待たずに進める / 中断)。**TIMEOUT は
「bot が使えない/指摘を出し尽くした」ことを意味しない**(応答が Step 6 の待ち時間より遅れているだけの
可能性が高い)。推奨は、Codex の Running が 60 分未満なら「待ち直す」、60 分を超えていれば(スクリプトがそう出す)
「待たずに進める」。Codex は 1 本のレビューに 1 時間 46 分かかったことがある(Japanized-for-WooCommerce PR #282 G2。
15 分 × 2 回の待ち直しでも届かず、ユーザー判断で進めた後、次の push の 1 分前に「指摘なし」が届いた)。
待たずに進めたときは、遅れて届く指摘を取りこぼさないよう、**次の push の直前に** `gate-threads.sh status <N> <その回の T>` を
取り直す(届いていれば、そのラウンドの指摘として仕分ける。次のラウンドの `T` は push の直前なので、その前に届いた
指摘は次の `list` に出ない)。3 ラウンドに達して先へ進む場合、状態ファイルと最終報告には「収束」ではなく
「未確認(bot 側は時間差で応答している可能性が高い)」と記録し、最終報告の「次にできること」で
`fix-copilot-review` による後日の再確認を必ず案内する。
依頼した事実を状態ファイルの「依頼 n 回」に加算する。

### Step 7. ゲートラウンド G<n>(ゲート: 確認ゲート)

ラウンド番号 n は Step 6 の依頼回数(両 bot 共通。`sequential` 時は通しのターン番号)。記録は `<記録ディレクトリ>/G<n>.md`。

**1. 未解決スレッドと Copilot レビュー本文の取得**(REST は resolved 状態を返さないため GraphQL。
`fix-copilot-review` スキル同梱の `gate-threads.sh` が問い合わせ・返信・Resolve をまとめて持っているので
手書きしない。返信・Resolve・PR コメントの本文は必ずファイルか stdin で渡す):

```bash
S=~/.claude/skills/fix-copilot-review/scripts/gate-threads.sh

"$S" list '<N>' '<T>'             # 今回の新規指摘だけを TSV(thread_id / author / path / line / url / Copilot の重大度)で
"$S" show '<THREAD_ID>'         # 1 件の本文を読む
"$S" status '<N>' '<T>'           # bot ごとの件数 + T 以降の Copilot レビュー本文の件数(現 HEAD / ほかのコミット。収束判定用)
"$S" bodies '<N>' '<T>'           # T 以降の Copilot レビュー本文(URL / 判定見出し / 指摘ごとの重大度 / Suppressed comments)
"$S" done  '<N>' '<THREAD_ID>' reply.md   # 修正した指摘: 返信してから Resolve
"$S" reply '<N>' '<THREAD_ID>' reply.md   # 保留した指摘: 返信のみ(Resolve しない)
```

- `<…>` を値に置き換えるときは単一引用符を残し、値の中の `'` は `'\''` と書く
- `<T>` は Step 6 で `--since` に渡した push 直前の時刻。`list` は「最初のコメントが `T` 以降
  (包含)の未解決スレッド」= 今回の新規指摘に絞り、ページングは最後まで辿る。author が bot
  (GraphQL の login は `copilot-pull-request-reviewer` / `chatgpt-codex-connector`)のものに
  `G<n>-<k>` の ID を振る(bot 名を併記)
- **Copilot はスレッドを立てずにレビュー本文だけで指摘することがある**(`### 🔵 Needs a closer look` /
  `### 🟡 Changes recommended` の見出し文と `Suppressed comments (N)`。`Comments generated: 0 new`
  でも本文に指摘が残る)。`status` の `copilot review bodies (head, since)` が `with findings` 1 件以上
  なら `bodies` で本文を読み、スレッドと同じく `G<n>-<k>` を振って仕分ける。返信先スレッドが無いので
  対応結果は PR のラウンドサマリコメントと `G<n>.md` に書く(Resolve 対象も無い)
- **Copilot は、依頼していない push にもレビューすることがある**。修正のコミットへのレビューは、記録用 `docs:` コミットなど
  次の push の後に届くと、現 HEAD へのものではなくなる(saai-knowledge PR #122)。`status` の
  `copilot review bodies (other commits, since)` の行も見て、`with findings` が 1 件以上なら `bodies` で `(not head)` の付いた本文を読み、
  そのラウンドの指摘として仕分ける。今のコードで直っているものは「既に対応済み」にする。push の後に同じ `T` で `status` を取ると
  (7 の `publish --since` の最後の表示も)、そのラウンドで判定し終えたレビューもこの行に入る。`bodies` の見出しの ID で、判定済みかを見分ける
- 前ラウンドで保留にした未解決スレッドは対象外(判断済み)。人間が ID で指示した時だけ対象に戻す
- 人間のレビュアーのコメントがあれば「人間に確認する条件」
- **確認ゲートの前に `status` をもう一度取る**。修正と品質チェックの間に、`--copilot-settle` の窓より遅れて
  Copilot の追加レビューが届くことがある。件数が増えていれば、その指摘もこのラウンドで仕分ける

**2. 収束判定**: 新規指摘が 0 件の bot は**収束**とし、以降その bot には依頼しない。Copilot は
「新規スレッド 0 件」だけでは収束にしない — `status` の本文件数が、現 HEAD の行とほかのコミットの行の両方で
`with findings` 0 件(または本文を読んで既出・対応済みの指摘しか無い)ことを合わせて確認する。
新規指摘を**すべて保留にした**(修正が 1 件も無かった)bot も、新規指摘があった以上は**未収束**。「直すものが
無かった」は収束ではない(8 を参照)。

**3. 仕分け**(レビュー基準(「プロジェクト設定の読み取り」参照)の重大度で自分で再判定する。
bot の重大度を鵜呑みにしない。該当ファイルと周辺コードを読み、指摘が妥当か検証してから決める。
Copilot の重大度(`list` の末尾の列、`bodies` の `[High]` など)が自分の判定と違うときは、ラウンド報告と `G<n>.md` の重大度に
`Low(Copilot: High)` のように両方を書く):

| 区分 | 条件 | 扱い |
|---|---|---|
| 修正 | Critical / High / Medium で妥当 | このラウンドで修正 |
| 保留 | Low、差分範囲外、誤検知、既に対応済み、baseline(`docs/review-baseline.md` など)の許容項目 | 修正しない。理由をスレッドに返信、未解決のまま残す、backlog(`docs/review-backlog.md` など)に追記。記録をリポジトリに置かない場合は PR 本文の「今回は直さない指摘」にも足す(7 の `publish --body`) |
| 人間確認 | 「人間に確認する条件」のゲートラウンド項目に該当 | AskUserQuestion で1件ずつ(修正する / 保留 / 中断) |

**4. 修正**: 指摘の趣旨に対する最小限の変更。品質チェックを green にする(2回で無理なら停止)。
修正が Step 2-5 の対象に及ぶときは、Step 2-5 の 3 つ(変更前後の比較・同梱の言語での表示・変えた画面の既存の E2E)を、
修正の入ったビルドでやり直す。測る前に、品質チェックのビルドと翻訳ファイルの生成を作り直す(msgid を変えた修正を、古い `.mo`・JSON の
まま測らない。作り直しで出た追跡しているファイルの差分は、修正と一緒にコミットする)。確認ゲートの前で修正が未コミットなら
`swap-run.sh --allow-dirty`。結果は測ったコミット
(未コミットの修正で測ったなら、その修正のコミット)と一緒に、push の後の 7 でサマリコメントと PR 本文の「テスト内容」に反映する。
最終報告の「品質ゲート」には最後に測った結果を使う。
修正がコアロジック層(Domain/Services 相当、プロジェクトの構成による)に及ぶ場合、そのプロジェクトに
不変条件やアーキテクチャ規約を機械的にチェックするスキル・スクリプトがあれば commit 前に軽く流す
(レビュー指摘の修正自体が新しい規約違反を持ち込み、次のラウンドで指摘され返すことがある)。無ければ
この手順はスキップしてよい。

**5. 確認ゲート(停止)**: 作業ツリーに修正を残したまま、下記「ラウンド報告」を出して AskUserQuestion:

- 「commit & push して続行」(推奨)
- 「保留の指摘を追加で修正してから続行」→ 指定された ID を修正して 4 へ戻る
- 「ここで中断(作業ツリーに残す)」→ 状態ファイルを更新して終了。再開は `/dev-cycle resume`

ユーザーが自分でファイルを編集してから「続行」と言う場合がある。続行時は必ず `git status` と
`git diff --stat` を取り直し、品質チェックを再実行してから commit する。ラウンド報告の後に加わった変更が Step 2-5 の対象に
及んでいれば、4 で測ったかどうかにかかわらず、Step 2-5 の 3 つを 4 と同じ手順で行う(4 の修正が表示に関わらず測っていなくても、
ユーザーが文言を直したなら測る。測っていない状態に、そのコミットの sha を付けない)。
`auto-commit` 指定時のみこのゲートを飛ばす(ラウンド報告は出す)。

**6. commit と push**:

```bash
git add <path>...
git diff --cached --stat    # 入れるつもりのファイルだけが載っているか(Step 2-4)
```

```bash
git commit -m "fix: <summary>" -m "<問題のシナリオ 2〜3 行。対応した指摘 ID: G1-2, G1-3>" ... &&
  git show --stat --format= HEAD    # 記録されたファイル
```

```bash
git push origin <ブランチ>
```

3 つのブロックは別々の呼び出しで実行し、出力を読んでから次へ進む(ブロックどうしを `&&` でつながない)。2 つ目のブロックの中の `&&` は、
コミットが失敗したときに `git show` が前の HEAD を出して、確かめたように見えるのを防ぐため。
コミットの前のインデックスの確かめ方と、一部だけをコミットする方法は Step 2-4 のとおり(記録用 `docs:` コミット・Step 8 のコミットも同じ)。
論理的に独立した修正はコミットを分ける。push 後に `G<n>.md`(下記フォーマット)と状態ファイル(ログの行は `gate-round.sh log`)を
更新し、`docs: record dev-cycle gate round <n>` として commit・push する。記録をリポジトリに置かない場合は、
更新するだけでコミットしない(次の依頼の `T` は修正の push の `T`)。

`gate-round.sh publish` は PR の head が push に追いつくのを最長 60 秒待つので、push の直後に続けて実行してよい
(以前は GitHub 側の数秒の遅れで「local HEAD is not the PR head」と拒まれていた)。
push は `git push` の代わりに `scripts/gate-round.sh push` で行うと、push 直前の UTC 時刻 `T` を取り、
push が成功した時だけ `HEAD=<sha>` と `T=<時刻>` を出力する。この `T` を次の bot の `--since` と
`gate-threads.sh list` に使う(push の後に取った `T` や前ラウンドの `T` を流用すると、指摘の取りこぼしや
重複が起きる)。記録用 `docs:` コミットの push も同じスクリプトで行い、その `T` を次の依頼に使う。
送るのは常に HEAD で、ブランチ名は送り先(リモートの同じ名前のブランチ)を決めるだけ。場面ごとに:

- **そのブランチにいる**(名前を省いたときを含む): `-u` 付きで送る。最初の push ならリモートにブランチを作る。
  `push.default=upstream` でも upstream へは送らない(以前は送り、`origin/main` を追うブランチは `main` へ届いた)
- **detached の worktree**(PR のブランチが別の worktree にあるとき): `gate-round.sh push <ブランチ>` と名前を渡す。HEAD を
  リモートのそのブランチへ早送りで送り、ローカルの同じ名前のブランチは動かさない。この場面に限り、リモートに無い名前は断る
  (打ち間違いで新しいブランチを作らない。以前はローカルのその名前のブランチを送り、HEAD の新しいコミットを送らないまま、
  exit 0 で `HEAD=`・`T=` を出した)
- **別のブランチにいる**: 渡したブランチが HEAD と同じコミットのときだけ送る。違えば両方の sha を出して止まる
  (以前は渡したブランチを送り、`HEAD=` にはいまいるブランチのコミットを出した)

名前に refspec は渡せない(`:` を含む名前、`+`・`refs/` で始まる名前は断る。以前は `push HEAD:main` が main へ届き、
`push +<ブランチ>` が force push になった)。ローカルのブランチは git の ref の一覧から探す(大文字小文字だけ違う名前は別のブランチ。
macOS で分解した形で打った名前は、ローカルにそのブランチがあれば、git が持つ合成済みの名前として扱い、PR の検査もその名前で行う)。
main / master の push は拒否する。PR がマージ済み・クローズ済みのブランチへの push も拒否する(マージの後に
push したコミットは base に届かない。Japanized-for-WooCommerce PR #222 では、マージの 2 分後に push した記録用
コミットが取り残され、main へ cherry-pick し直した)。拒否されたら、未マージのコミットを別の PR か(docs だけなら)
base への直接コミットで入れる。意図的な時だけ `--allow-closed-pr`。

**7. GitHub への反映**(push 後にのみ行う):

- 修正したスレッド: 何をどう直したかとコミット sha を返信し、GraphQL `resolveReviewThread` で Resolve
- 保留スレッド: 理由を返信し、**Resolve しない**
- PR にラウンドのサマリコメント(対応スレッドへのリンク `.../pull/<N>#discussion_r<databaseId>`、
  コミット sha、修正内容、テスト結果、保留とその理由)を `gh pr comment` で投稿
- 4 で Step 2-5 の 3 つを測り直したとき: PR 本文の「テスト内容」を、その結果と測ったコミットに直す(下の `publish --body`)
- 記録をリポジトリに置かない場合に、保留にした指摘を backlog に足したとき: PR 本文の「今回は直さない指摘」にも足す(同じく `--body`)

```bash
gh api graphql -f query='mutation { resolveReviewThread(input: {threadId: "<THREAD_ID>"}) { thread { id isResolved } } }'
```

返信・Resolve・サマリコメントと PR 本文の差し替えは `scripts/gate-round.sh publish` で一括に行える(返信・サマリ・PR 本文は
ファイルで渡す):

```bash
G=<Base directory for this skill>/scripts/gate-round.sh
"$G" publish <N> --summary summary.md \
  --done <THREAD_ID>=reply.md \
  --hold <THREAD_ID>=reply.md \
  --body body.md \
  --since <T>
```

- `--done`(何本でも): 修正した指摘。返信してから Resolve する
- `--hold`(何本でも): 保留した指摘。返信のみで Resolve しない
- `--body`(PR 本文を直すラウンドだけ): サマリコメントの後に、PR 本文をファイルで差し替えて読み戻し、ファイルと照合する。末尾の改行の
  違いだけは無視し(GitHub は送った本文を末尾の改行ごと保ち、`gh … --jq .body` がもう 1 つ足す)、ほかが違えば違う行を出して exit 1。
  本文のファイルは GitHub の今の本文(`gh pr view <N> --json body --jq .body > body.md`)を直して作る(GitHub の画面で直された本文を、
  古いファイルで上書きしない)。照合で分かるのは、送ったものが GitHub に残ったかまで。ファイルを書く段階で起きた化けは捕まえないので、
  書いたファイルは送る前に読んで確かめる
- ラウンドの外(Step 8 の後、件数の訂正など)で本文だけを直すときは `"$G" body <N> body.md`(照合は `--body` と同じ。PR の head は見ない)
- `--since`: 最後に未解決スレッドの状況を表示し、ラウンドが「未解決 0」で終わったかを目で確認できる
- 全ファイルを検証してから投稿し、ローカル HEAD が PR の head と違えば拒否する(未 push の sha を
  「修正済み」として案内しないため。意図的な時だけ `--allow-unpushed`)
- 途中で失敗した時は投稿済みの一覧を出すので、再実行は残りの指摘だけにする(全件を渡すと二重に返信する)。本文の差し替えで
  失敗した時は `publish` を流し直さず、出力された `body` の行で本文だけをやり直す(差し替えは何度しても害がない)
- `--dry-run` で実行内容だけ確認できる

**8. 次へ**: 両 bot が収束、または両 bot の依頼回数が 3 に達していれば Step 8(「未収束(同じ HEAD へは依頼できない)」で
対象から外した bot は、ここでは終わったものとして数える)。それ以外は Step 5 へ
戻り、CI green 後に未収束 bot へ再依頼する(Step 6)。3 回目の依頼に対する修正は push して CI を
待つが、**再依頼はしない**。`sequential` 時は、次にどの bot へ依頼するかを「順番実行」節で決める。

**修正も push も無かったラウンドの後の `T`**: 記録用 `docs:` コミットをしない(記録をリポジトリに置かない)と、HEAD は前のラウンドの
まま。その HEAD へ再依頼するときは、次の順に進める。

1. 前の `T` で `gate-threads.sh status <N> <前の T>` を取り直す。前のラウンドの後に遅れて届いた指摘(Copilot の 2 本目のレビュー、
   打ち切った bot の応答)は、新しい `T` では拾えないので、ここで前のラウンドの指摘として仕分ける
2. 依頼の直前に `T=$(date -u +%Y-%m-%dT%H:%M:%SZ)` を取り直し、`--since` と `gate-threads.sh` に渡す。古い `T` のままだと、
   前のラウンドのレビューを応答と数え、前のラウンドで保留にしたスレッドも新規指摘として混ざる(スクリプトは `T` より前に
   提出されたレビューを数えないので、新しい `T` なら前のラウンドのレビューは応答にならない)
3. Codex が push で自動レビューするリポジトリでは、同じ HEAD に Codex を起こす手段が無い(`@codex review` は接続の案内が返るだけ)。
   Codex は「未収束(同じ HEAD へは依頼できない)」として記録し、Step 6 の対象から外す。Copilot が対象(未収束かつ依頼回数 < 3)なら
   `--copilot-only` で依頼する。対象の bot が残らなければ依頼せず Step 8 へ進む(後で push があれば、Codex は自動レビューで戻ってくる)

**修正の無いラウンドでもゲートを終えない**: 新規指摘をすべて保留にして修正が無かったラウンドでも、その bot は
未収束なので、依頼回数が 3 未満なら Step 5 へ戻って再依頼する。「コードが変わっていないので同じ指摘が返るだけ」と
判断して Step 8 へ進まない。同じ HEAD を飛ばすのは `sequential` 専用の規則で、既定の同時依頼には無い。bot は
依頼のたびにコード全体を見直すので、同じコードでも新しい指摘が出る(Japanized-for-WooCommerce PR #222: 修正なしの
G2 で止めた後、ユーザーの指示で依頼した G3 で、Copilot が同じコードに「Previously missed」として新規 2 件を出し、
Codex はそこで初めて指摘 0 件 = 収束になった)。再依頼せずに終えたい事情がある時は、AskUserQuestion で
「再依頼する(推奨)/ ここでゲートを終える」を確認し、終えた場合は最終報告の状態を「未収束(ユーザー判断で終了)」と書く。

`G<n>.md` のフォーマット:

```markdown
# ゲートラウンド G<n>
- 対象 HEAD: <sha>(依頼時刻 <T>)
- Copilot: 新規 <k> 件 / Codex: 新規 <k> 件(または「依頼せず(収束済み)」)

## 指摘
### [G1-1][Copilot][High][src/Services/Example.php:42]
指摘の要旨(1〜3 行)/ 判定: 修正 / 保留 / 人間確認→修正
**対応:** 1 行(コミット sha または保留理由)/ スレッド: <url>

## 収束判定
| bot | 依頼回数 | 新規指摘 | 状態 |
|---|---|---|---|
修正後HEAD: <sha>
```

### Step 8. 最終報告と停止

1. **最終報告を書く前に、まだ読んでいないレビューを読む**。Copilot は、依頼していない push(記録用 `docs:` コミットを含む)にも
   レビューを出す。saai-knowledge PR #123 では、両 bot が収束した後の記録の push に指摘が付き、読まなければ「収束」と報告していた。
   - **待つ**(最後の push の後に、Copilot のレビューをまだ待っていないとき)。`<T>` は最後のラウンドの `T`(Step 6 で `--since` に渡した値):
     ```bash
     bash '<Base directory for this skill>/scripts/request-gate-review.sh' '<N>' --ci-only --since '<T>' > '<ログ>' 2>&1; echo "EXIT=$?" >> '<ログ>'
     ```
     Bash `run_in_background`、timeout は **4600000ms**。CI が green になるか、CI が現れなければ(`CI=none`)、最後に新しいレビューを見てから
     `--copilot-settle` 秒(既定 300)待つ。その後も、依頼されたのに届いていないレビューがあれば(レビュー待ちの一覧と timeline で見る)、`--timeout`(既定 900 秒)まで待つ(その間に届けば、
     さらに `--copilot-settle` 秒)。終了コードは CI の結果だけなので、`EXIT=0` でも `COPILOT-AUTO=` の行を読む:
     - `<n> reviews, <m> with findings`: `T` 以降の全部で、仕分け済みのものも入る(URL の ID で見分ける)
     - 末尾に `, still pending`・`, pending unknown`: まだ届く見込みがある。1 回だけ流し直し、それでも同じなら、Copilot を「未確認」として
       最終報告に書いて進む
     - `unread`: 読めなかった。0 件ではない。stderr の理由を直して流し直す
     - `not-waited`: CI が red・時間切れ・head の移動で待たなかった。CI の扱いは Step 5・6
     - `EXIT=3` で `CI=none` のときも、レビューは待って読んである。CI なしのリポジトリでは、これが正常(CI が現れないのを 180 秒
       確かめてから待つ)。CI のあるリポジトリでは、先にレビューを仕分け、CI の扱いは Step 6 のとおり確認する
     - CI なしのリポジトリでも `--wait-only --copilot-only` に替えない。今の HEAD へのレビューしか数えないので、前のコミットへの
       レビューを取りこぼす
   - **読む**: どちらの場合も(待たなかったときも)、`gate-threads.sh` の `status`・`list`・`bodies` を同じ `<T>` で取り直す。
     `COPILOT-AUTO=` が数えるのはレビュー本文の指摘だけで、スレッドと Codex の分は入らない
   - **仕分ける**: 新しい指摘は、最後のラウンドの指摘として続きの `G<n>-<k>` を振り、Step 7-3 で仕分けて、`G<n>.md` の
     「## G<n> の後に届いたレビュー」に書く。記録そのものについての指摘(記録どうしの食い違い、「依頼中で未収束」のようなゲートの状態)は、
     コードへの指摘ではないので、収束を取り消さない(Step 8 で読むレビューだけの決まり。依頼したラウンドでは Step 7-2 のとおり)。食い違いは最終報告のコミットで直し、状態を述べただけのものは保留にする
   - **コードへの新しい指摘があれば、その bot を未収束に戻す**。依頼が 3 回未満なら Step 7-4 から続け、Step 5 に戻って再依頼する。
     依頼していないレビューは、依頼回数に数えない。3 回に達していれば、Medium 以上は AskUserQuestion で確認し(直す / 保留にして終える /
     中断。`auto-commit` でも確認する)、Low は保留にする。直したら、再依頼せずに、この 1 をもう一度行う
2. `<記録ディレクトリ>/final-report.md` に下記「最終報告」を書き、状態ファイルを「完了」(push するなら「完了(最終報告の push へのレビューは、PR の最終報告の後のコメントを参照)」)に更新し(ログの行は `gate-round.sh log`)、
   `docs: record dev-cycle final report` として commit・push する。記録をリポジトリに置かない場合はコミットせず、
   同じ内容を `gh pr comment <N> --body-file <final-report.md>` で PR に 1 件投稿する(PR 本文の件数・状態も古ければ
   `gate-round.sh body <N> <FILE>` で直す。Step 7-7)
3. 最終報告を push したときは、1 と同じコマンドと `<T>` で待って読む。**ここで届いた指摘のために記録を直す push はしない**(push するとまた
   レビューが来て、終わらない)。続きの `G<n>-<k>` を振り、スレッドには理由を返信し(Resolve しない)、まとめを PR に 1 件コメントする(0 件のときも、読んだ範囲を書く)。
   コードへの Critical / High の指摘だけは、AskUserQuestion で確認する(`fix <ID>` の手順で直す / 報告だけにする / ここで中断)
4. 同じ内容と、3 で届いた指摘をユーザーに報告して**停止**する。マージはしない

### `fix <ID>...`(最終報告後の人間判断による修正)

1. 状態ファイルと `G*.md`(無ければ、PR の最終報告の後のコメント。Step 8-3)から指定 ID のスレッドを特定する(未解決であること)。
   スレッドの無い本文の指摘は、レビューの URL で特定する
2. Step 7 の 4 → 5(確認ゲート)→ 6 → 7 を実行する。bot への再依頼はしない
   (再レビューを望む場合はユーザーが判断して指示する。頼まれたら、`gh pr edit` を手で打たず、Step 6 の `request-gate-review.sh` で依頼する。
   登録されたことを確かめるため)
3. `final-report.md` の「修正しなかった指摘」から該当 ID を「修正した指摘」へ移し(Step 7-4 で測り直したら「品質ゲート」もその結果と
   測ったコミットに直す)、commit・push する。記録をリポジトリに置かない場合は、
   記録ディレクトリの `final-report.md` を直し、何を直したか(ID・コミット sha)を PR に 1 件のコメントで追記する(Step 8 のコメントは書き換えない)。PR 本文の「今回は直さない指摘」や
   件数が古くなったら `gate-round.sh body <N> <FILE>` で直す

保留分を1件ずつ対話的に見直したい場合は `/fix-copilot-review <N>` も使える(bot 由来の未解決スレッドを
すべて対象にし、対応不要と判断したものを AskUserQuestion で確認する)。

## 順番実行(`sequential` 指定時)

既定の同時依頼は、1 ラウンドで両 bot に依頼して両方の指摘をまとめて直す。同じ箇所を別々に指摘されて二重に
直しがちで、後から来た bot は直る前のコードを見ている。`sequential` は **1 体ずつ、前の bot の修正が入った HEAD を
次の bot に見せる**。Step 6〜8 の同時依頼をこの流れに置き換える(Step 0〜5・8 と「絶対にしないこと」「人間に確認する条件」は
そのまま有効)。

**順序**: Codex → Copilot → Codex → Copilot → Codex → Copilot(各 bot 最大 3 回、合計最大 6 ターン)。

**1 ターン** = 1 体の bot に対する「Step 5 CI 待ち → Step 6 依頼・待ち → Step 7 仕分け・修正・確認ゲート・
commit/push・GitHub への反映」。**ターンが完結してから次のターンに進み、他の bot への依頼を先に出さない。**

- **依頼はそのターンの bot だけ**:
  ```bash
  "$R" <N> --since <T> --codex-only --request-codex --wait-ci   # Codex のターン(--request-codex は Codex が push で自動レビューしないリポジトリ用)
  "$R" <N> --since <T> --copilot-only --wait-ci                 # Copilot のターン
  ```
  `--wait-ci` を付けると、前のターンの修正 push の CI 待ち(Step 5)もこの 1 回の呼び出しで済む
  Bash は Step 6 と同じく `run_in_background`・timeout 5400000ms(`--wait-ci` 込み)。**CI なしのリポジトリでは `--wait-ci` を外し**、
  timeout は 1800000ms
- **`<T>`** は、現在の HEAD を作った直近の push の直前時刻(`gate-round.sh push` が出力する)。前のターンで修正が無く push も無かったなら、前のターンの `<T>` のまま
- **対象スレッドの絞り込み**: `gate-threads.sh list` / `status` は全 bot のスレッドを返す。そのターンの bot の author
  (Codex: `chatgpt-codex-connector`、Copilot: `copilot-pull-request-reviewer`)だけを対象にする。`bodies` は Copilot のターンに読む。
  ただし Codex のターンでも、`status` の 2 つの `copilot review bodies` の行のどちらかに未判定のレビューがあれば、本文とそのスレッドを読み、
  そのターンの指摘として仕分ける(push に付く自動のレビューなど。次の push で `<T>` が変わると出なくなる)。
  他の bot が前のターンで保留にして未解決のまま残したスレッドは判断済みなので対象外
- **記録**: ターン番号 n は通しの連番(G1 = 1 ターン目)。`G<n>.md` の見出しの下に `- bot: Codex(2 回目)` のように書く。
  指摘 ID は `G<n>-<k>`。状態ファイルには各 bot の依頼回数と「次のターン」を書く
- **次のターンの bot** は順序で次の bot。ただし次のいずれかなら飛ばして、その次の bot にする:
  - 収束済み(新規指摘が 0 件だった)
  - 依頼回数が 3 に達した
  - その bot が最後にレビューした HEAD から変わっていない(同じ HEAD への再依頼は同じ指摘を返すだけ)
- **終了**: 飛ばされずに残る bot がいなくなったら Step 8 へ。片方の bot だけが残った場合は、その bot が
  CI 待ちを挟みながら続けてターンを取る。最後のターンの修正は push して CI を待つが、再依頼はしない(既定と同じ)
- **確認ゲート**(Step 7-5)は既定と同じくターンごと。`auto-commit` で飛ばせる
- **TIMEOUT(exit 1)・Copilot の依頼が登録されない場合(exit 2)**の扱いは Step 6 と同じ。exit 2 でユーザーが手動で
  依頼したら `"$R" <N> --since <T> --wait-only --copilot-only` で待つ。「待たずに進める」を選んだ時は、
  その bot を「未確認」として記録し、依頼回数には数えたまま次のターンへ進む

## 報告フォーマット

### ラウンド報告(確認ゲートで提示)

```markdown
## G<n> ラウンド報告(commit 前・作業ツリーに修正あり)
- Copilot: 新規 <k> 件(修正 a / 保留 b / 人間確認 c)/ Codex: 同上 / 収束: <bot 名 or なし>
- 品質チェック: green(PHPUnit <n> 件)

### 修正した指摘(未コミット)
| ID | bot | 重大度 | 内容 | 変更ファイル |
### 修正しなかった指摘
| ID | bot | 重大度 | 理由 | スレッド |
```

### 最終報告

```markdown
# dev-cycle 最終報告: <ブランチ>
## 開発内容
- タスク / PR #<N> <url> / 承認された計画の要約 / コミット一覧(sha・メッセージ)
- 設計ドキュメントからの逸脱(あれば。要判断として残したものを含む)
## review-loop(PR 前)
| ラウンド | 指摘 | 修正 | backlog |
## Codex / Copilot ゲート
| ラウンド | bot | 新規指摘 | 修正 | 保留 | 状態 |
(状態は「収束」(新規指摘が実際に 0 件だった)、「上限」(3 回目の依頼でも新規指摘があった)、
「未収束(ユーザー判断で終了)」(Step 7-8)、「未収束(同じ HEAD へは依頼できない)」(Step 7-8。push で自動レビューする Codex に、
修正の無いラウンドの後は依頼できない)、「未確認」(TIMEOUT で打ち切った。bot が指摘を
出し尽くしたわけではなく、応答が待ち時間より遅れているだけの可能性が高い)を区別する)
### 修正した指摘
| ID | bot | 重大度 | 内容 | コミット | スレッド |
### 修正しなかった指摘(PR 上で未解決のまま残してある)
| ID | bot | 重大度 | 理由 | スレッド |
## 品質ゲート
(見た目は最終のビルド〔Step 2-5 の「記録」〕で測った結果を、品質チェックは最後にコードを変えたコミットで流した結果を、
測ったコミットと一緒に書く。前のビルドで測った結果を「確認済み」と書かない)
- CI: <run url> green(CI なしなら「なし(品質チェックのみ)」)/ 品質チェック: green(PHPUnit <n> 件)
- 見た目: Step 2-5 の 3 つ。`wp-visual-diff` の結果(ページ × 画面幅、exit、差の内容と判断)・同梱の言語での表示(訳の出方)・
  変えた画面の既存の E2E(件数)と、測ったコミット。表示に関わらない変更なら「対象外」
## 次にできること(人間の判断)
- 保留分の修正: `/dev-cycle fix G1-2 G2-1` または `/fix-copilot-review <N>`
- 状態が「未確認」の bot があれば: 数時間後(別セッションでもよい)に `/fix-copilot-review <N>`
  を実行し、遅れて届いた指摘が無いか確認することを推奨(「収束」した bot は再確認不要)
- backlog に送った指摘の issue 化: `/backlog-issue <ID>`(ID を省くと未起票の一覧から選ぶ)
- マージ(GitHub 上で人間が行う)→ マージ後は `/post-merge`
- このリポジトリの Docker の残り(テスト用の DB、worktree から起動した環境)の片付け: `/post-merge` の後に `/docker-cleanup`
```

## 注意事項

- 各ステップの開始前に状態ファイルを読み直し、完了後に更新する(ログの時刻は手で書かず、`gate-round.sh log` で足す)。長時間の待ちの後は
  `git status` / `git branch --show-current` / `gh pr view <N> --json state,headRefName` で
  前提(ブランチ・PR が変わっていないか)を再確認してから続ける
- 待ちは必ず Bash `run_in_background` の until ループで行い、前面の `sleep` や無限ループは使わない
- 実装は計画ドキュメントのフェーズ順・推奨順に従い、フェーズを跨いだ先回り実装をしない
- 修正は指摘の趣旨に対する最小限にとどめ、不要なファイル変更をしない
- `docs/review-baseline.md` / `docs/review-backlog.md` / `docs/reviews/<ブランチ>/R*.md` は
  Codex / Copilot が重複指摘を避けるために読むため、各ラウンドで最新に保つ。記録をリポジトリに置かない場合、
  bot はそれを読めないので、保留の理由はスレッドの返信とラウンドのサマリコメントに、backlog は PR 本文に書く
