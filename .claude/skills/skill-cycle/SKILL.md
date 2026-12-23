---
name: skill-cycle
description: >
  claude-skills リポジトリ（共有スキルの元本）専用の開発サイクル。`dev-cycle` を、このリポジトリの条件
  （CI と docs/ が無い、PR の作業は一時ディレクトリの worktree、Codex は依頼・Copilot は待つだけ、配置はマージの後）で
  回すための差分だけを書いたもの。このリポジトリで「issue #N を進めて」「skill-cycle」「dev-cycle」「スキルを直して PR まで」
  「ゲートラウンドを回して」「サイクルを再開して」と言われたら使う。
---

# /skill-cycle — claude-skills の開発サイクル

`dev-cycle` スキルの手順（Step 0〜8、承認と確認のゲート、「絶対にしないこと」、引数、報告の形）をそのまま使い、
下の差分だけを当てる。食い違うときはこのファイルと `CLAUDE.md` を優先する。`dev-cycle` の本文はここに写さない。
まだ読み込んでいなければ、先に `dev-cycle` を Skill ツールで起動する（引数はそのまま渡す）。

## いつ、どの参照ファイルを読むか

`references/` のファイルは自動では読み込まれない。文脈が圧縮されると読んだ内容も残らないので、その後は読み直す。

| ステップ | 読むファイル |
|---|---|
| Step 1・2（スクリプト・テスト・SKILL.md のコマンドを書くとき） | `references/writing-scripts.md` |
| Step 2 の品質チェック、Step 3・7 の修正の後 | `references/quality-checks.md` |
| Step 3（自分のレビューと、独立サブエージェント） | 変更に関わる参照ファイルのすべて |
| Step 4〜8（PR 本文・ゲート・報告） | `references/review-and-gates.md` |

独立サブエージェントに参照ファイルは届かない。プロンプトに worktree の中の絶対パスを書いて読ませ、`CLAUDE.md` の決まりと同じ重みの
レビュー観点にする。

## 使わないもの

- CI 待ち（Step 5、`--wait-ci`・`--ci-only`）。CI の代わりに品質チェックの結果を書く
- 見た目の確認・同梱の言語での表示・E2E（Step 2-5、Step 3・7-4 の測り直し）。最終報告の「見た目」は「対象外」
- 記録用の `docs:` コミット。記録は `.git/dev-cycle/<ブランチ>/` に置く
- ローカル環境・`.nvmrc` の確認（どちらも無い）

## Step 0・2: 作業ツリー

`dev-cycle` の `git switch main && git pull`・`git switch -c` の代わりに、`main` に触れず worktree を作る。

```bash
git fetch origin
git worktree list                 # 前の PR の分が残っていないか
W=<scratchpad の絶対パス>/<名前>
git worktree add --no-track -b <ブランチ> "$W" origin/main
```

- ブランチ名は `<type>/<短い説明>`（`fix/install-remaining-behaviors`、`feat/backlog-issue` など）
- Bash の作業ディレクトリは呼び出しのたびに `main` の側へ戻ることがある。git・テスト・`gate-round.sh` を呼ぶ行は、毎回
  `cd "<worktree の絶対パス>" && …` で始める（戻ったまま流すと `main` を見る）
- 状態ファイルに「作業ツリー: <絶対パス>」の行を足す。`resume` でそのパスが無ければ、`git worktree prune` の後に
  `git worktree add "$W" <ブランチ>` で作り直す

## Step 2・3・7: 品質チェック

コミットしてから、最終の HEAD で流す。出力は作業ツリーの外のファイルに書く。

```bash
cd "$W" && bash test-all.sh --matrix > <ログ> 2>&1; echo "EXIT=$?"      # 最後の commit: の行まで読む
cd "$W" && bash shellcheck-diff.sh <変えたスキル>...                     # スキルの *.sh を変えたとき
```

- 足したテストは旧版にも当て、足した守りには変異を当てる（どちらも `references/quality-checks.md`）
- review-loop とゲートの修正の後は、変異の一覧を最終の HEAD で流し直す
- `CHANGELOG.md` の `[Unreleased]` に書く。新しいスキルは `README.md` の一覧にも足す

## Step 4: PR

review-loop の APPROVE の後、`gate-round.sh push` → `gh pr create`。Copilot は PR を作った時点で依頼済みになる。
本文に入れるもの: 変更概要 / issue の案から変えた点 / テスト内容（測ったコミットと件数） / review-loop の要約 /
今回は直さない指摘 / マージ後に確認する項目（あれば）。

## Step 6・7: ゲート

Codex は依頼し、Copilot は待つだけにする。2 つを別々の Bash（`run_in_background`、timeout 1800000ms）で並べ、それぞれの `EXIT=` と
`CODEX=`・`COPILOT=` の行を読む。

```bash
R=~/.claude/skills/dev-cycle/scripts/request-gate-review.sh
"$R" <N> --since <T> --codex-only --request-codex > <ログ 1> 2>&1; echo "EXIT=$?" >> <ログ 1>
"$R" <N> --since <T> --wait-only --copilot-only  > <ログ 2> 2>&1; echo "EXIT=$?" >> <ログ 2>
```

| 場面 | Codex（未収束のとき） | Copilot（未収束のとき） |
|---|---|---|
| G1 | `--codex-only --request-codex` | `--wait-only --copilot-only` |
| G2 以降（前のラウンドで push した） | 同じ | 同じ |
| G2 以降（push していない。`T` を取り直す） | 同じ | `--copilot-only`（自動では付かないので依頼する） |

- push に付いた自動のレビューも、Copilot の 1 回に数える（上限は 3 回）
- 修正を push するラウンドは、順に: 修正 → 品質チェック → コミット → PR 本文の件数を直す（`gate-round.sh body <N> <FILE>`）→
  `gate-round.sh push` → `gate-round.sh publish`。自動のレビューは push の数秒後に始まり、その時の本文を読む
- 上限の後の push にも自動のレビューは付く。依頼はしないが、最終報告の前に `gate-threads.sh status <N> <T>` を見て、
  届いていれば仕分ける
- `sequential` でも、Copilot のターンは上の表のとおり

## Step 8 とその後

- 件数・変異の結果は、最終の HEAD の出力から数え直して PR 本文と最終報告に書く
- 最終報告は PR のコメントに 1 件。マージはしない
- 配置（`bash install.sh <スキル>`）はマージの後に `post-merge` で行う。レビュー中は配置しないので、ゲートのスクリプトも
  配置済みの版が動く
- `.claude/skills/skill-cycle/` は `install.sh` の対象ではない。マージして `main` を pull すれば、そのまま使える
